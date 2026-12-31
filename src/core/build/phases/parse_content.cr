# Phase: ParseContent — frontmatter parsing (sequential/parallel)
#
# Handles parsing content files: reading files, extracting frontmatter,
# building page metadata, filtering drafts/expired pages, linking
# navigation, building subsections, collecting assets, and populating
# taxonomies.

module Hwaro::Core::Build::Phases::ParseContent
  private def execute_parse_content_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    profiler.start_phase("ParseContent")
    result = @lifecycle.run_phase(Lifecycle::Phase::ParseContent, ctx) do
      Logger.status_phase("parse")
      parse_content_default(ctx)
    end
    profiler.end_phase
    return result if result != Lifecycle::HookResult::Continue

    # Match term files before claiming URLs: matched indexes become headless.
    if config = ctx.config
      mark_term_metadata(ctx.sections, match_term_files(ctx.pages, ctx.sections, config))
    end

    if ctx.options.cache && !ctx.options.serve_mode && !ctx.options.streaming? &&
       (cache = @cache) && cache.empty_rebuild_reason && (site = @site) && auto_summary_read?(site, ctx.all_pages)
      outputs = ctx.all_pages.count { |page| page.render && !page.synthesized? }
      cache.reserve_render_entries(outputs)
      @reserved_render_tables = Phases::Render::RenderTables.new(ctx.all_pages.size, outputs)
    end

    # Translations, versions, navigation and backlinks all see the same
    # writers here. Share one dry run locally, never across lifecycle hooks.
    unwritten = output_losers(ctx.all_pages, @reserved_render_tables)
    if config
      @translation_key_collisions.clear
      warn_translation_key_collisions(Content::Multilingual.link_translations!(ctx.all_pages, config, unwritten))
      Content::Versions.link!(ctx.all_pages, config, unwritten)
    end

    # Build subsections first (needed for flat navigation ordering)
    build_subsections(ctx)
    # Link lower/higher page navigation
    link_page_navigation(ctx, unwritten)
    collect_assets(ctx)
    populate_taxonomies(ctx)

    # Render <!-- more --> summaries with the body's pipeline now that every
    # page's URL is final (internal-link resolution) — and before Transform,
    # which bakes summary_html into Crinja page values.
    if (site = @site) && (templates = @templates)
      # A full build reports each ambiguous wikilink again; serve rebuilds don't.
      @wikilink_warnings.clear
      refresh_wikilink_index(ctx.all_pages, site)
      # A summary shortcode reads the site's pages (`get_page`,
      # `get_section(...).pages`) like the body's does, and Transform
      # publishes them only after this pass: publish them now, or the cold
      # build's summaries print what serve's (post-Transform) ones don't.
      # Transform reassigns the same arrays.
      site.pages = ctx.pages
      site.sections = ctx.sections
      site.build_lookup_index
      # Pages linking to each page (`[content] backlinks`), which a summary
      # shortcode can print, as serve's re-rendered summaries do.
      compute_backlinks(site, unwritten) if site.config.backlinks
      # The image hooks have not run yet: rerender_image_summaries redoes
      # the summaries they change once the resize map is filled.
      # Copy-mode summaries can link to any page's Markdown. Render them
      # after the output plan has decided which copies can be published.
      unless markdown_source_copy?
        render_page_summaries(ctx.all_pages, site, templates, ctx.options.highlight && site.config.highlight.enabled, images_ready: false,
          cache: ctx.options.serve_mode ? nil : @cache)
      end
      # The shortcode contexts above cached page values (every page, through
      # the globals, and each page's neighbours) as they stand now — before
      # Transform and the BeforeRender hooks fill fields such as `image`
      # (og:auto_image). Render must build its own.
      @cache_manager.clear("page_crinja_value", "section_pages_crinja", "section_assets_crinja",
        "series_crinja", "ancestors_crinja", "related_posts_crinja", reset_stats: false)
    end

    Lifecycle::HookResult::Continue
  end

  # Warn about each collision not reported since the last full build, and
  # remember the current set: a serve relink that keeps a collision says
  # nothing, one that introduces it (or brings it back) warns once.
  private def warn_translation_key_collisions(collisions : Array(Content::Multilingual::KeyCollision)) : Nil
    current = Set({String, String}).new
    collisions.each do |c|
      pair = {c.loser.path, c.winner.path}
      current << pair
      next if @translation_key_collisions.includes?(pair)
      Logger.warn "content/#{c.loser.path}: translation_key #{c.key.inspect} is already used by the '#{c.code}' page content/#{c.winner.path} — this page is not linked as a translation."
    end
    @translation_key_collisions = current
  end

  # Render each page's `<!-- more -->` summary through the same sub-pipeline
  # as the body: shortcodes → configured Markdown (extensions, safe mode,
  # emoji) → placeholder replacement → internal-link resolution. Rendering
  # the raw chunk with bare Markdown.render leaked literal `{{ … }}` syntax
  # into list pages / feeds / meta descriptions and silently dropped
  # tables, footnotes, and emoji the body renders fine.
  #
  # Runs single-fiber between the parse fan-out and Transform. Site
  # relationships (taxonomies, related posts) are not assembled yet, so a
  # summary shortcode that queries them sees pre-Transform state — fine for
  # the presentational shortcodes summaries realistically contain.
  # `link_targets` is the page set internal `@/` links may point at —
  # defaults to `pages`, which is correct for the full build (all pages) but
  # must be passed explicitly by incremental callers that re-render only a
  # subset.
  #
  # `global_vars` is a compute-once optimization for callers that already
  # hold them (run_rerender). When nil, they are built from `site` once, on
  # the first summary shortcode that needs them.
  #
  # `images_ready` is false only before the BeforeRender `image:resize`
  # hook has filled the resize map: `<img>` then get no srcset/dimensions
  # (rerender_image_summaries redoes those pages). `rerender` keeps the
  # warnings an earlier pass of this build already printed.
  # The link tail of a summary: `@/` links (strict mode must see summary links
  # too: a `render: false` page never reaches the body render pass, yet its
  # summary ships inside every listing that embeds `{{ p.summary }}`), then
  # relative links rooted at the page — listings and other pages print the
  # summary too, so a bundle's `![](photo.jpg)` must not resolve against
  # THEIR URL, and a `#frag` link to a heading past the marker must name the
  # page, not the listing.
  private def finish_summary_html(html : String, page : Models::Page, site : Models::Site, pages_by_path : Hash(String, Models::Page), images_ready : Bool) : String
    html = resolve_internal_links(html, pages_by_path, page, site)
    html = Content::Processors::InternalLinkResolver.absolutize_links(html, page.url, document_relative_only: true)
    html = Content::Processors::InternalLinkResolver.anchor_links_to_page(html, page.url)
    html = Content::Processors::InternalLinkResolver.prefix_root_relative_links(html, site.config.base_url, site.config.base_path,
      pass_link_routes(site, pages_by_path))
    html = apply_responsive_images(html, page, site.config) if images_ready
    close_open_elements(html)
  end

  private def render_page_summaries(
    pages : Array(Models::Page),
    site : Models::Site,
    templates : Hash(String, String),
    use_highlight : Bool,
    link_targets : Array(Models::Page) = pages,
    global_vars : Hash(String, Crinja::Value)? = nil,
    images_ready : Bool = true,
    rerender : Bool = false,
    readers_pass : Bool = false,
    cache : Cache? = nil,
  )
    md_config = site.config.markdown
    pages_by_path : Hash(String, Models::Page)? = nil
    # Built once, on the first summary that needs it.
    link_map = -> do
      map = pages_by_path
      unless map
        map = {} of String => Models::Page
        link_targets.each { |p| map[p.path] ||= p }
        pages_by_path = map = Content::Processors::InternalLinkResolver.add_default_language_aliases(map, site.config)
      end
      map
    end
    # Pages whose summary_html this pass (re)assigns. The shortcode-context
    # build below caches the page's own Crinja value BEFORE the assignment,
    # so without invalidation every `{{ p.summary }}` in a listing would
    # render that poisoned nil-summary value (the raw markdown chunk) for
    # the rest of the build.
    recomputed_paths = [] of String
    globals_memo = global_vars
    globals = -> do
      memo = globals_memo
      memo ? memo : (globals_memo = build_global_vars(site))
    end
    # The excerpt is a second markdown render of every page, so it is only
    # computed when something can print it. When that answer changed since
    # the excerpts were last computed (a serve edit added the first reader),
    # the pages outside this call were computed under the other answer:
    # redo theirs too. Only the excerpt depends on the answer, and it reports
    # no links, so this is safe for any page in the set.
    auto_read = auto_summary_read?(site, link_targets)

    # Snapshot before assigning summaries so a shortcode reading another
    # page sees the same values in either order. Body-only shortcodes need
    # no snapshot when the automatic excerpt is skipped. Keep potential
    # markers for hook-supplied pages that still need extract_summary.
    if global_vars.nil? && pages.any? { |p| summary_source?(p, auto_read) && summary_shortcodes?(p) }
      globals.call
    end
    capacity = pages.size if auto_read && !@context.try(&.options.streaming?)
    excerpts = cache.try(&.excerpt_cache(capacity))
    if !(previous = @auto_summary_read).nil? && previous != auto_read
      covered = pages.map(&.path).to_set
      link_targets.each do |page|
        next if covered.includes?(page.path) || page.summary || page.extract_summary
        recomputed_paths << page.path if assign_auto_summary(page, site, templates, globals, auto_read)
      end
    end
    @auto_summary_read = auto_read

    pages.each do |page|
      # The body render shares the set, so each warning prints once per page.
      page.warned_messages.clear unless rerender
      Logger.dedupe_warnings(page.warned_messages) do
        recomputed_paths << page.path if recount_included_words(page, site)
        # parse_single_page already extracted the chunk into page.summary;
        # extract_summary is only a fallback for hook-based parse paths that
        # skipped it (it re-scans the whole raw_content, so don't repeat it).
        summary_md = page.summary || page.extract_summary
        unless summary_md
          # No marker: the automatic body excerpt, unless a description
          # already provides the summary (precedence: marker > description >
          # excerpt). Recorded in recomputed_paths for the same cache reason.
          recomputed_paths << page.path if assign_auto_summary(page, site, templates, globals, auto_read, excerpts)
          next
        end
        # The marker wins: drop an excerpt a serve rerender left on this
        # page object before the marker was added.
        page.auto_summary = nil
        page.summary_truncated = false

        shortcode_results = {} of String => String
        summary_md = complete_summary_chunk(summary_md, page.raw_content, md_config.footnotes)
        summary_md = expand_includes(summary_md, page, site)
        processed = if content_may_contain_shortcodes?(summary_md)
                      context = build_template_variables(page, site, "", "", "", global_vars: globals.call)
                      context[ShortcodeProcessor::GLOSSARY_SUMMARY_CONTEXT] = Crinja::Value.new(true)
                      process_shortcodes_jinja(summary_md, templates, context, shortcode_results)
                    else
                      summary_md
                    end
        processed = rewrite_wikilinks(processed, page, site)

        # The body's render hooks too: the summary is the body's opening HTML.
        hooks = Content::Processors::RenderHooks.registry.try { |reg| build_hook_render_context(reg, page, site, nil, nil) }
        html, _ = Processor::Markdown.render(processed, use_highlight, md_config.safe, md_config.lazy_loading, md_config.emoji, markdown_config: md_config, hooks: hooks, collect_toc: false)
        html = replace_shortcode_placeholders(html, shortcode_results)

        page.summary_html = finish_summary_html(html, page, site, link_map.call, images_ready)
        recomputed_paths << page.path
      rescue ex
        # A broken shortcode in a summary must not abort the whole parse
        # phase — fall back to plain-Markdown rendering (same config flags,
        # critically including safe mode). Still resolve `@/` links: body
        # render never sees render:false summaries, and strict mode would
        # otherwise miss broken links that ship in listings. An include
        # failure on a rendered page is the body render's to report (once).
        unless rerender || (page.render && ex.is_a?(Content::Processors::Includes::IncludeError))
          Logger.warn "Summary render failed for #{page.path} — falling back to plain Markdown: #{ex.message}"
        end
        fallback, _ = Processor::Markdown.render(rewrite_wikilinks(summary_md.to_s, page, site), use_highlight, md_config.safe, md_config.lazy_loading, md_config.emoji, markdown_config: md_config, collect_toc: false)
        page.summary_html = finish_summary_html(fallback, page, site, link_map.call, images_ready)
        recomputed_paths << page.path
      end
    end

    cache.try(&.record_excerpts(excerpts)) if excerpts

    # Drop Crinja values cached before the summaries above were assigned —
    # only the recomputed pages' entries, so incremental callers don't pay
    # an O(site) re-conversion on every save. Section lists embed those
    # page values wholesale, so they go too (rebuilt lazily on next use).
    unless recomputed_paths.empty?
      @crinja_cache_mutex.synchronize do
        recomputed_paths.each { |path| @page_crinja_value_cache.delete(path) }
        @section_pages_crinja_cache.clear
        @section_pages_url_index_cache.clear
      end
    end

    # A summary shortcode printing ANOTHER page's summary (or word count)
    # read the snapshot taken before this pass, where a summary recomputed
    # here was still empty. Redo those once against the summaries just
    # assigned — one level deep: a chain of such summaries is not resolved.
    return if readers_pass
    readers = pages.select { |p| summary_source?(p, auto_read) && summary_reads_page_summaries?(p, templates) }
    unless readers.empty?
      render_page_summaries(readers, site, templates, use_highlight, link_targets: link_targets,
        images_ready: images_ready, rerender: true, readers_pass: true)
    end
  end

  private def summary_source?(page : Models::Page, auto_read : Bool) : Bool
    (auto_read && !page.description) || !page.summary.nil? || Utils::ByteScan.includes?(page.raw_content, "<!--")
  end

  # The summary source (`<!-- more -->` chunk, else the body an excerpt is
  # cut from) may call a shortcode.
  private def summary_shortcodes?(page : Models::Page) : Bool
    content_may_contain_shortcodes?(page.summary || page.raw_content)
  end

  # The shortcodes in a page's summary source read a content-derived field
  # (`summary`, `word_count`, …) off another page — see relation_page_fields.
  private def summary_reads_page_summaries?(page : Models::Page, templates : Hash(String, String)) : Bool
    return false unless summary_shortcodes?(page)
    names = page_shortcode_templates(page)
    return false if names.empty? && @template_deps
    relation_page_fields(closure_blob(names, templates)).content_derived
  end

  # Redo the ParseContent summaries the BeforeRender image hooks change:
  # `<img>` that now get srcset/dimensions, and shortcodes whose
  # `resize_image()` returned the original URL before the resize map was
  # filled. Rebuilds the author lists that embedded the old summaries and
  # drops every Crinja value cached since. True when anything was redone,
  # so the caller rebuilds `global_vars`.
  private def rerender_image_summaries(
    pages : Array(Models::Page),
    site : Models::Site,
    templates : Hash(String, String),
    use_highlight : Bool,
    global_vars : Hash(String, Crinja::Value),
  ) : Bool
    image_cfg = site.config.image_processing
    srcset = image_cfg.enabled || image_cfg.dimensions
    resizes = templates.each_value.any?(&.includes?("resize_image"))
    return false unless srcset || resizes
    redo = pages.select do |page|
      next false unless html = page.summary_html
      (srcset && html.includes?("<img")) ||
        (resizes && page.summary.try { |chunk| content_may_contain_shortcodes?(chunk) })
    end
    return false if redo.empty?

    render_page_summaries(redo, site, templates, use_highlight,
      link_targets: pages, global_vars: global_vars, rerender: true)
    aggregate_site_authors(site)
    @crinja_cache_mutex.synchronize do
      @page_crinja_value_cache.clear
      @section_pages_crinja_cache.clear
      @section_pages_url_index_cache.clear
      @series_crinja_cache.clear
      @related_posts_crinja_cache.clear
    end
    true
  end

  # `page.word_count` / `reading_time` count the text the page renders, so a
  # page built from `include_md` / `include_code` / `![[note]]` counts what
  # they bring in (parse counted the call text only). A failing include keeps
  # the raw count; the body render reports it. True when the counts changed.
  private def recount_included_words(page : Models::Page, site : Models::Site) : Bool
    raw = page.raw_content
    expanded = begin
      expanded_raw_content(page, site)
    rescue Hwaro::HwaroError
      return false
    end
    return false if expanded.same?(raw)
    before = page.word_count
    page.calculate_word_count(expanded)
    page.calculate_reading_time
    page.word_count != before
  end

  # Automatic summary for a page with neither `<!-- more -->` nor a
  # description: run the body through the same shortcode → Markdown →
  # placeholder sub-pipeline the marker summary uses (so shortcode syntax,
  # math placeholders and footnote markers never leak), reduce the HTML to
  # prose (code, figures and headings dropped) and cut it to
  # `[content] summary_length`. Link resolution is skipped: only text
  # survives. Highlighting is off — code blocks are discarded anyway.
  #
  # Returns true when `page.auto_summary` changed (assigned, or cleared on
  # a page object that had one). A shortcode
  # failure here is not retried with a plain-Markdown pass the way the
  # marker path does: rendering the raw body would put `{{ … }}` syntax in
  # every listing, and the body pass will report the same error loudly.
  # Can anything print a page's automatic excerpt? The loaded templates
  # (SummaryReaders, plus the OG/Twitter tags that fall back to it —
  # `@templates_read_summary`, computed with the templates), or the built-in
  # RSS `<description>` and JSON Feed `summary` (Feeds.summary_for_feed; the
  # Atom writer prints none). Nothing else reads `auto_summary` /
  # `summary_truncated`. `pages` is the whole page set: `site.sections` is
  # only assigned in Transform, after the full build's summary pass.
  private def auto_summary_read?(site : Models::Site, pages : Array(Models::Page)) : Bool
    config = site.config
    return false unless config.summary.enabled?
    return true if @templates_read_summary
    return false if config.feeds.type.downcase == "atom"
    config.feeds.enabled || config.taxonomies.any?(&.feed) ||
      pages.any? { |page| page.is_a?(Models::Section) && page.generate_feeds }
  end

  private def assign_auto_summary(
    page : Models::Page,
    site : Models::Site,
    templates : Hash(String, String),
    globals : Proc(Hash(String, Crinja::Value)),
    read : Bool,
    excerpts : ExcerptCache? = nil,
  ) : Bool
    # `had` — a page object recomputed in place (serve rerender) whose
    # excerpt is now cleared must still drop its cached Crinja value.
    had = !page.auto_summary.nil?
    page.auto_summary = nil
    page.summary_truncated = false
    return had unless read
    return had if page.description
    raw = page.raw_content
    return had if raw.strip.empty?
    raw = begin
      expanded_raw_content(page, site)
    rescue ex : Content::Processors::Includes::IncludeError
      # The body render reports it; only a page that never renders warns.
      raise ex unless page.render
      return had
    end

    shortcodes = content_may_contain_shortcodes?(raw)
    # Cache only literal bodies. Includes, wikilinks and shortcodes can
    # change without a source edit and can read other pages' summaries.
    excerpt, truncated = if excerpts && !shortcodes && raw.same?(page.raw_content) && !@wikilink_index &&
                            page.render && !page.draft && !page.synthesized?
                           excerpts.fetch(raw) { render_auto_excerpt(raw, page, site, templates, globals, false) }
                         else
                           render_auto_excerpt(raw, page, site, templates, globals, shortcodes)
                         end
    return had if excerpt.empty?
    page.auto_summary = excerpt
    page.summary_truncated = truncated
    true
  rescue ex
    Logger.warn "Automatic summary skipped for #{page.path}: #{ex.message}"
    had || false # nil when the raise preceded the assignment above
  end

  private def render_auto_excerpt(raw, page, site, templates, globals, shortcodes : Bool) : Tuple(String, Bool)
    md_config = site.config.markdown
    shortcode_results = {} of String => String
    processed = if shortcodes
                  context = build_template_variables(page, site, "", "", "", global_vars: globals.call)
                  context[ShortcodeProcessor::GLOSSARY_SUMMARY_CONTEXT] = Crinja::Value.new(true)
                  process_shortcodes_jinja(raw, templates, context, shortcode_results)
                else
                  raw
                end
    # Only text survives, and the body render reports any broken link.
    processed = rewrite_wikilinks(processed, page, site, report: false)
    html, _ = Processor::Markdown.render(processed, false, md_config.safe, md_config.lazy_loading, md_config.emoji, markdown_config: md_config, collect_toc: false)
    html = replace_shortcode_placeholders(html, shortcode_results)

    text = Utils::TextUtils.excerpt_text(html)
    return {"", false} if text.empty?

    summary_cfg = site.config.summary
    Utils::TextUtils.truncate_collapsed_excerpt(text, summary_cfg.length, summary_cfg.ellipsis)
  end

  # Comments and script/style bodies are skipped; group 3 is a tag name.
  SUMMARY_TAG_RE     = /<!--.*?-->|<(script|style)\b.*?<\/\1\s*>|<(\/?)([a-zA-Z][\w-]*)[^>]*>/im
  VOID_HTML_ELEMENTS = Set{"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}

  # A marker inside a raw HTML block (`<details>` … `<!-- more -->` …
  # `</details>`) ends the summary inside that element: close what is still
  # open, as complete_summary_chunk does for a block shortcode, or the
  # unclosed tag swallows whatever a listing prints after the summary.
  private def close_open_elements(html : String) : String
    open = [] of String
    html.scan(SUMMARY_TAG_RE) do |m|
      next unless name = m[3]?
      next if m[0].ends_with?("/>")
      name = name.downcase
      if m[2].empty?
        open << name unless VOID_HTML_ELEMENTS.includes?(name)
      elsif at = open.rindex(name)
        open.truncate(0, at)
      end
    end
    return html if open.empty?
    String.build do |io|
      io << html
      open.reverse_each { |name| io << "</" << name << ">\n" }
    end
  end

  SUMMARY_LINK_DEFINITION_RE     = /\A {0,3}\[(?!\^)[^\]\n]+\]:[ \t]*\S/
  SUMMARY_FOOTNOTE_DEFINITION_RE = /\A {0,3}\[\^([^\]\s]+)\]:/
  SUMMARY_FOOTNOTE_REF_RE        = /\[\^([^\]\s]+)\](?!:)/

  # The summary chunk is rendered alone, but definitions normally sit at the
  # end of a post, after the marker. Append the link reference definitions
  # found there (outside fences) so `[text][ref]` still links, and drop
  # footnote references that have no definition inside the chunk — they
  # would ship as literal `[^1]` in every listing and feed. A chunk that is
  # already self-contained is returned untouched.
  private def complete_summary_chunk(chunk : String, raw : String, footnotes : Bool) : String
    rest_start = raw.byte_index(chunk)
    rest = rest_start ? raw.byte_slice(rest_start + chunk.bytesize) : ""
    definitions = [] of String
    if !rest.empty? && rest.includes?("]:")
      tracker = Content::Processors::FenceTracker.new
      rest.each_line(chomp: true) do |line|
        next if tracker.fence_line?(line)
        definitions << line if SUMMARY_LINK_DEFINITION_RE.matches?(line)
      end
    end
    chunk = strip_dangling_footnote_refs(chunk) if footnotes && chunk.includes?("[^")
    # A marker inside a block shortcode's body: close the block where the
    # summary ends, as the body would at its own `{% end %}`.
    chunk += "\n{% end %}" * blocks_open_across(chunk, rest)
    definitions.empty? ? chunk : "#{chunk}\n\n#{definitions.join('\n')}"
  end

  private def strip_dangling_footnote_refs(chunk : String) : String
    defined = Set(String).new
    chunk.each_line do |line|
      if match = SUMMARY_FOOTNOTE_DEFINITION_RE.match(line)
        defined << match[1]
      end
    end
    tracker = Content::Processors::FenceTracker.new
    String.build do |io|
      chunk.each_line(chomp: false) do |line|
        fenced = tracker.fence_line?(line)
        if !fenced && line.includes?("[^")
          # Refs inside inline code spans are literal text: blank the spans
          # out (byte offsets preserved) before looking.
          probe = Utils::CodeSpans.gsub(line) { |span, _| " " * span.bytesize }
          bytes = line.to_slice
          pos = 0
          probe.scan(SUMMARY_FOOTNOTE_REF_RE) do |match|
            next if defined.includes?(match[1])
            io.write bytes[pos, match.byte_begin(0) - pos]
            pos = match.byte_end(0)
          end
          io.write bytes[pos, bytes.size - pos]
        else
          io << line
        end
      end
    end
  end

  # Rebuild the `[[wikilink]]` lookup over `pages` (the published set).
  # Called wherever that set may have changed before content renders.
  private def refresh_wikilink_index(pages : Array(Models::Page), site : Models::Site) : Nil
    # A per-entry index reference pins an entire previous page lookup
    # for each expansion a partial rebuild never revisits. Retire the
    # expansions together before any worker reads the new index.
    if @wikilink_index || site.config.markdown.wikilinks
      @include_sources_mutex.synchronize { @expanded_raw_memo.clear }
    end
    unless site.config.markdown.wikilinks
      @wikilink_index = nil
      return
    end
    files = -> { published_embed_files(pages, site.config) }
    @wikilink_index = Content::Processors::Wikilinks::Index.new(pages, site.config.default_language, files, @wikilink_warnings)
  end

  # Every published non-page file an `![[embed]]` can name, as
  # `{relative path, URL, language}`: bundle assets of published pages,
  # `[content.files]` outside withheld bundles, and `static/`.
  private def published_embed_files(pages : Array(Models::Page), config : Models::Config) : Array(Content::Processors::Wikilinks::Index::FileEntry)
    files = [] of Content::Processors::Wikilinks::Index::FileEntry
    pages.each do |page|
      next if page.assets.empty?
      bundle = File.dirname(page.path)
      base = page.url.ends_with?('/') ? page.url : "#{page.url}/"
      page.assets.each do |asset|
        files << {asset, "#{base}#{asset.lchop("#{bundle}/")}", page.language} if publishable_source_file?(File.join("content", asset))
      end
    end
    if config.content_files.enabled? && Dir.exists?("content")
      # withheld_bundle_dirs reads site.pages, which Transform fills only
      # after the summaries this index serves.
      withheld = @content_index_dirs - pages.select(&.is_index).map { |p| File.dirname(p.path) }.to_set
      Dir.glob("content/**/*") do |file|
        rel = file.lchop("content/")
        next if withheld_content_file?(rel, withheld)
        files << {rel, "/#{rel}", nil} if config.content_files.publish?(rel) && publishable_source_file?(file)
      end
    end
    if Dir.exists?("static")
      Dir.glob("static/**/*") do |file|
        rel = file.lchop("static/")
        next if config.static.excluded?(rel) || config.sass_source?(rel)
        files << {rel, "/#{rel}", nil} if publishable_source_file?(file)
      end
    end
    files
  end

  # Whether the copiers would publish `path`: a regular file, or a symlink
  # resolving inside the project to one (their skip policy, minus the
  # warnings they already print). lstat first, so a symlink loop is skipped,
  # never followed.
  private def publishable_source_file?(path : String) : Bool
    lstat = File.info?(path, follow_symlinks: false)
    return false unless lstat
    return lstat.file? unless lstat.symlink?
    return false unless Utils::PathUtils.publishable_project_source?(path, Dir.current)
    File.info?(path, follow_symlinks: true).try(&.file?) || false
  rescue File::Error
    false
  end

  # `content` with its wikilinks rewritten for `page` (a no-op unless
  # `[markdown] wikilinks`). `report: true` routes unresolved links through
  # `[links] broken_internal`, like an unresolved `@/` link.
  private def rewrite_wikilinks(content : String, page : Models::Page, site : Models::Site, report : Bool = true) : String
    return content unless index = @wikilink_index
    strict = report && site.config.links.broken_internal == "error"
    misses = strict ? [] of {String, String} : nil
    md = site.config.markdown
    result = Content::Processors::Wikilinks.rewrite(content, page, index, md.safe, misses, warn: report, math: md.math)
    if misses && !misses.empty?
      @broken_links_mutex.synchronize do
        misses.each { |target, reason| @broken_internal_links << "#{page.path} → #{target} (#{reason})" }
      end
    end
    result
  end

  # `{{ include_code(…) }}` / `{{ include_md(…) }}`, plus an own-line
  # `![[note]]` / `![[note#Heading]]` under `[markdown] wikilinks`.
  INCLUDE_CALL_RE    = /\{\{-?\s*include_(code|md)\s*\((.*?)\)\s*-?\}\}/
  TRANSCLUDE_LINE_RE = /\A([ \t>]*)!\[\[([^\[\]\n]+)\]\][ \t]*\r?\n?\z/
  # What may precede a call alone on its line: indentation, blockquote
  # markers and one list marker. The spliced lines repeat it (the marker as
  # spaces), so an include stays inside its list item or quote.
  INCLUDE_PREFIX_RE = /\A[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?\z/
  LIST_MARKER_RE    = /[-*+]|\d{1,9}[.)]/

  # `content` with its include calls and transclusions replaced by the text
  # they name (see Content::Processors::Includes). Runs before shortcodes,
  # with the shortcode pass's own fence walk and code-span / `{% raw %}`
  # masks, so the spliced Markdown is processed as if written in place and
  # a call shown in code stays literal. One pass per line: spliced text is
  # never scanned again here (nested calls were expanded by the recursion
  # that produced it). Every file read is recorded as a render input
  # (`--cache`) and an include source (serve). `chain` lists what is being
  # expanded, outermost first: project-relative paths, `path#slug` for a
  # heading section.
  private def expand_includes(content : String, page : Models::Page, site : Models::Site, chain : Array(String)? = nil) : String
    transclude = !@wikilink_index.nil? && Utils::ByteScan.includes?(content, "![[")
    return content unless transclude || Utils::ByteScan.includes?(content, "include_")
    unless chain
      chain = [File.join("content", page.path)]
      # Per top-level expansion; nested calls always pass `chain`. On the
      # fiber because the recursion threads no other state, and one page is
      # expanded on one fiber without yielding to another page's expansion.
      Fiber.current.hwaro_include_splices = 0
      Fiber.current.hwaro_include_bytes = 0_i64
    end
    math = transclude && site.config.markdown.math
    map_shortcode_chunks(content) do |chunk|
      # Fences inside a block-shortcode body are masked before code spans:
      # a span may start on a fence line and hide it from the fence walk.
      spans = [] of String
      masked, spans = mask_inline_code(mask_body_fences(chunk, spans), spans)
      masked = mask_raw_blocks(masked, spans)
      # A commented-out include stays literal, as a commented-out shortcode
      # does: an included file's own comments (`<!-- #region -->`) ended the
      # author's comment early.
      masked = mask_html_comments(masked, spans)
      # With `[markdown] math`, math is stashed out first, as the wikilink
      # walk does, so an embed inside display math stays literal.
      expanded = if math && masked.includes?('$')
                   Content::Processors::MarkdownExtensions.protect_math(masked) do |stashed, sources|
                     expand_include_lines(stashed, sources, spans, transclude, page, site, chain)
                   end
                 else
                   expand_include_lines(masked, [] of String, spans, transclude, page, site, chain)
                 end
      unmask_inline_code(expanded, spans)
    end
  end

  # The line pass of `expand_includes` over one masked chunk (math stashed
  # as `math_sources` when on; include calls see the math restored).
  private def expand_include_lines(text : String, math_sources : Array(String), spans : Array(String), transclude : Bool,
                                   page : Models::Page, site : Models::Site, chain : Array(String)) : String
    # What the wikilink rewrite leaves alone: raw HTML blocks (and code).
    verbatim_lines = Content::Processors::FenceTracker.new
    String.build(text.bytesize) do |io|
      text.each_line(chomp: false) do |line|
        verbatim = verbatim_lines.fence_line?(line) || verbatim_lines.html_block_line?
        if transclude && !verbatim && (m = TRANSCLUDE_LINE_RE.match(line)) &&
           (spliced = transclusion(m[2], m[1], page, site, chain))
          io << spliced
          io << '\n' if line.ends_with?('\n')
        else
          line = Content::Processors::MarkdownExtensions.restore_math(line, math_sources) unless math_sources.empty?
          io << expand_include_calls(line, spans, page, site, chain)
        end
      end
    end
  end

  # One masked line with its `include_*` calls replaced.
  private def expand_include_calls(line : String, spans : Array(String), page : Models::Page, site : Models::Site, chain : Array(String)) : String
    return line unless line.includes?("include_")
    line.gsub(INCLUDE_CALL_RE) do |call, md|
      # A project's own `templates/shortcodes/include_*.html` wins, as it
      # does over every built-in; the shortcode pass renders it.
      next call if @templates.try(&.has_key?("shortcodes/include_#{md[1]}"))
      prefix = INCLUDE_PREFIX_RE.matches?(md.pre_match) ? md.pre_match : nil
      own_line = prefix && md.post_match.blank?
      args = parse_shortcode_args_jinja(unmask_inline_code(md[2], spans))
      text = begin
        spliced = md[1] == "code" ? include_code_text(args, site) : include_md_text(args, page, site, chain)
        count_include_bytes(chain.last, spliced.count('\n').to_i64 * prefix.bytesize) if prefix
        spliced
      rescue ex : Content::Processors::Includes::Error
        raise Content::Processors::Includes::IncludeError.new("#{unmask_inline_code(call, spans)} in #{chain.last}: #{ex.message}")
      end
      text = text.rstrip('\n') if own_line || md[1] == "md"
      text = "\n#{text}" if md[1] == "code" && !own_line
      prefix ? text.gsub('\n', "\n#{prefix.gsub(LIST_MARKER_RE) { |marker| " " * marker.size }}") : text
    end
  end

  # The page's raw content with includes and transclusions expanded,
  # memoised per build (see @expanded_raw_memo). Raises like
  # expand_includes; a failure is not memoised, so the render re-raises it.
  private def expanded_raw_content(page : Models::Page, site : Models::Site) : String
    raw = page.raw_content
    index = @wikilink_index
    unless Utils::ByteScan.includes?(raw, "include_") || (index && Utils::ByteScan.includes?(raw, "![["))
      return raw
    end
    @include_sources_mutex.synchronize do
      memo = @expanded_raw_memo[page.path]?
      return memo[1] if memo && memo[0].same?(raw)
    end
    expanded = expand_includes(raw, page, site)
    warn_duplicate_labels(page, expanded) unless expanded == raw
    @include_sources_mutex.synchronize { @expanded_raw_memo[page.path] = {raw, expanded} }
    expanded
  end

  LABEL_DEF_RE = /\A {0,3}\[(\^?[^\]\s][^\]]*)\]:/

  # Footnote labels and link reference labels are document-global, and
  # includes splice raw text, so two notes (or a note and the page) that use
  # `[^1]` or `[ref]` collide: one definition wins for all. Said once per
  # page and label; each definition is only counted outside code fences.
  private def warn_duplicate_labels(page : Models::Page, expanded : String) : Nil
    counts = {} of String => Int32
    tracker = Content::Processors::FenceTracker.new
    expanded.each_line do |line|
      next if tracker.fence_line?(line)
      next unless md = LABEL_DEF_RE.match(line)
      counts[md[1].downcase] = (counts[md[1].downcase]? || 0) + 1
    end
    counts.each do |label, count|
      next if count < 2
      next unless @wikilink_warnings.first?(page.path, "[#{label}]:")
      Logger.warn "'#{page.path}': [#{label}] is defined #{count} times once its includes and transclusions are spliced in; one definition is used for every reference."
    end
  end

  # What a per-page scan reads (shortcodes used, `@/` targets, wikilinks):
  # the raw content, plus its include-expanded form when that differs, so
  # what an included file brings in counts for the includer. A failing
  # include scans as raw; the render reports it.
  private def page_scan_texts(page : Models::Page) : Array(String)
    raw = page.raw_content
    return [raw] unless site = @site
    expanded = begin
      expanded_raw_content(page, site)
    rescue Hwaro::HwaroError
      raw
    end
    expanded == raw ? [raw] : [raw, expanded]
  end

  private def include_code_text(args : Hash(String, String), site : Models::Site) : String
    relative = include_relative_path(args)
    text = read_include(relative)
    text = Content::Processors::Includes.region(text, args["region"], markdown: false) if args["region"]?
    text = Content::Processors::Includes.lines(text, args["lines"]) if args["lines"]?
    count_include_bytes(relative, text.bytesize)
    lang = args["lang"]? || begin
      lexer = Content::Processors::Includes.language_for(relative)
      # highlight.js reads the class, and does not know every lexer's name.
      site.config.highlight.server? ? lexer : Content::Processors::Includes.hljs_language(lexer)
    end
    Content::Processors::Includes.fenced(Content::Processors::Includes.dedent(text), lang, args)
  end

  private def include_md_text(args : Hash(String, String), page : Models::Page, site : Models::Site, chain : Array(String)) : String
    relative = include_relative_path(args)
    check_include_chain(relative, chain)
    text = Content::Processors::Includes.strip_front_matter(read_include(relative))
    text = Content::Processors::Includes.region(text, args["region"], markdown: true) if args["region"]?
    count_include_bytes(relative, text.bytesize)
    expand_includes(text, page, site, chain + [relative])
  end

  # The `path` argument (or the first positional one).
  private def include_relative_path(args : Hash(String, String)) : String
    Content::Processors::Includes.relative_path(args["path"]? || args["_0"]? || "")
  end

  # The file's text, recorded as a dependency when it was read or is
  # missing (a page rendered while it is missing changes once it appears).
  # A refused path is never recorded: watching one inside the output would
  # be a serve rebuild loop.
  private def read_include(relative : String) : String
    raw = Content::Processors::Includes.read(relative, include_output_dir)
    # A few lines of a large file cost the page little, but each call reads
    # all of it.
    count_include_bytes(relative, raw.bytesize // 50)
    record_include_source(relative, Digest::MD5.hexdigest(raw))
    Content::Processors::Includes.clean(raw)
  rescue ex : Content::Processors::Includes::MissingFile
    record_include_source(relative)
    raise ex
  end

  private def count_include_bytes(relative : String, size : Int) : Nil
    limit = Content::Processors::Includes::MAX_SPLICE_BYTES
    return if (Fiber.current.hwaro_include_bytes += size) <= limit
    raise Content::Processors::Includes::Error.new("includes bring more than #{limit // 1_000_000} MB into the page at #{relative}")
  end

  private def check_include_chain(relative : String, chain : Array(String)) : Nil
    if (Fiber.current.hwaro_include_splices += 1) > Content::Processors::Includes::MAX_SPLICES
      raise Content::Processors::Includes::Error.new("include limit (#{Content::Processors::Includes::MAX_SPLICES} per page) exceeded at #{relative}")
    end
    if chain.includes?(relative)
      raise Content::Processors::Includes::Error.new("include cycle: #{(chain + [relative]).join(" → ")}")
    end
    if chain.size > Content::Processors::Includes::MAX_DEPTH
      raise Content::Processors::Includes::Error.new("include depth limit (#{Content::Processors::Includes::MAX_DEPTH}) exceeded: #{(chain + [relative]).join(" → ")}")
    end
  end

  # The resolved page's Markdown (or its `#Heading` section) for an
  # own-line `![[inner]]`, wrapped in a `.transclusion` div; nil leaves the
  # line to the wikilink rewrite (an image or file embed, an unresolved
  # target — reported there — or a heading the page does not have). The
  # cycle check is per section, so a note may embed its own other heading.
  private def transclusion(inner : String, prefix : String, page : Models::Page, site : Models::Site, chain : Array(String)) : String?
    return unless index = @wikilink_index
    link = Content::Processors::Wikilinks.parse(inner, true)
    # Not `link.file?`: a note named `v1.2 plan` or `2026.10.05` has an
    # "extension" too, and an attachment (`doc.pdf`) resolves to no page here.
    return if link.nil? || link.target.empty? || link.image?
    return unless target = index.resolve(link.target, page)
    relative = File.join("content", target.path)
    record_include_source(relative)
    body = Content::Processors::Includes.clean(target.raw_content)
    key = relative
    if heading = link.heading
      unless body = Content::Processors::Includes.heading_section(body, heading)
        if @wikilink_warnings.first?(page.path, inner)
          Logger.warn "Transclusion '![[#{inner}]]' in '#{page.path}': '#{target.path}' has no heading '#{heading}'; rendering a link."
        end
        return
      end
      key = "#{relative}##{Utils::TextUtils.slugify(heading)}"
    end
    begin
      check_include_chain(key, chain)
      count_include_bytes(key, body.bytesize + body.count('\n').to_i64 * prefix.bytesize)
    rescue ex : Content::Processors::Includes::Error
      raise Content::Processors::Includes::IncludeError.new("![[#{inner}]] in #{chain.last}: #{ex.message}")
    end
    body = expand_includes(body, page, site, chain + [key]).rstrip('\n')
    source = HTML.escape(site.config.with_base_path(target.url))
    # The closing blank line ends the `</div>` HTML block, so the next line
    # is Markdown again (otherwise it is raw HTML, dropped under `safe`).
    # The wrapper is hwaro's markup, marked like the extensions' so `safe`
    # keeps it: unmarked, safe mode dropped the opening tag but kept the
    # `</div>`, which then closed an enclosing container or admonition
    # instead (mis-nested tags).
    opener = Content::Processors::MarkdownExtensions.trust(%(<div class="transclusion" data-source="#{source}">), site.config.markdown.safe)
    %(#{opener}\n\n#{body}\n\n</div>\n).gsub('\n', "\n#{prefix}").insert(0, prefix)
  end

  private def include_output_dir : String?
    @context.try(&.options.output_dir)
  end

  private def record_include_source(relative : String, digest : String? = nil) : Nil
    Content::Processors::TemplateEngine.record_file_read(relative)
    @include_sources_mutex.synchronize { @include_sources[relative] = digest }
  end

  # Default parsing when no hooks are registered.
  # File reads and frontmatter parsing are parallelized using fibers to
  # overlap I/O waits across many files.  Each fiber operates on a
  # distinct Page object so there are no data races.
  private def parse_content_default(ctx : Lifecycle::BuildContext)
    pages = ctx.all_pages
    parallel = ctx.options.parallel && pages.size > 1

    # An empty cache will hash every published source. Hash the exact
    # bytes already in memory instead of reopening each file during render.
    # A warm build still takes the cheap stamp-only path for stable files.
    cold_cache = ctx.options.cache && !@cache.try(&.empty_rebuild_reason).nil?
    if parallel
      parse_content_parallel(pages, cold_cache)
    else
      parse_content_sequential(pages, cold_cache)
    end

    # Apply section [cascade] defaults to descendants before draft/expiry
    # filtering so cascaded `draft` participates in the filters, and before
    # populate_taxonomies so cascaded tags/taxonomies are aggregated.
    # Sections the AfterReadContent hook already filtered out (draft/expired
    # _index files) still cascade to their descendants — include them.
    apply_cascades(ctx.all_pages, ctx.sections + ctx.excluded_cascade_sections)

    # [[content.schema]] after cascade (cascaded values count as present).
    # Only pages that survive the filters below fail the build.
    schema_violations = apply_content_schemas(ctx.pages, ctx.options.parallel)

    # Single-pass filtering: remove parse-failed, draft, and expired pages.
    # Combines multiple reject! calls into one pass per array to avoid
    # repeated traversals, and calls invalidate_all_pages_cache at most once.
    include_drafts = ctx.options.drafts
    filter_expired = !ctx.options.include_expired
    filter_future = !ctx.options.include_future
    now = ctx.options.publication_time

    # Warn about pages expiring soon (before filtering). all_pages so
    # section `_index` files with an `expires` date warn too.
    if filter_expired
      ctx.all_pages.each do |p|
        if exp = p.expires
          if exp > now && exp - now <= 7.days
            Logger.warn "Page '#{p.path}' expires on #{exp.to_s("%Y-%m-%d")} (within 7 days)"
          end
        end
      end
    end

    pages_before = ctx.pages.size
    sections_before = ctx.sections.size
    failed_count = 0
    draft_count = 0
    expired_count = 0
    future_count = 0

    # Stamp the publication window on every page before filtering: pages
    # admitted via --include-future / --include-expired keep unpublished=true
    # so sitemap/feeds/search/llms and generated listings can exclude them,
    # mirroring the --drafts contract (preview renders, artifacts don't leak).
    filter = ->(p : Models::Page) do
      p.refresh_unpublished!(now)
      if p.parse_failed
        failed_count += 1
        true
      elsif !include_drafts && p.draft
        draft_count += 1
        true
      elsif filter_expired && (p.expires.try { |e| e <= now } || false)
        expired_count += 1
        true
      elsif filter_future && (p.date.try { |d| d > now } || false)
        future_count += 1
        true
      else
        false
      end
    end

    ctx.pages.reject!(&filter)
    ctx.sections.reject!(&filter)

    total_removed = (pages_before - ctx.pages.size) + (sections_before - ctx.sections.size)
    if total_removed > 0
      ctx.invalidate_all_pages_cache
    end

    # Deferred date-token permalink errors: only pages that survived the
    # filters above can publish a URL, so only they can fail the build.
    raise_on_permalink_errors!(ctx.pages)
    unless schema_violations.empty?
      published = ctx.pages.map { |p| File.join("content", p.path) }.to_set
      Content::FrontMatterSchema.raise_if_any!(schema_violations.select { |v| published.includes?(v.file) })
    end

    # The skipped total feeds the receipt's "parse … N skipped" emphasis; the
    # per-reason breakdown stays available under --verbose. Parse errors remain
    # a warning regardless, since they signal broken content.
    ctx.stats.pages_skipped = draft_count + future_count + expired_count
    Logger.warn "  #{failed_count} page(s) skipped due to parse errors." if failed_count > 0
    if ctx.options.verbose
      Logger.info "  #{draft_count} page(s) skipped (draft) — excluded from sitemap, feeds & search by default." if draft_count > 0
      Logger.info "  #{future_count} page(s) skipped (future-dated)." if future_count > 0
      Logger.info "  Excluded #{expired_count} expired page#{"s" if expired_count > 1}" if expired_count > 0
    end

    # Show included draft content paths when --drafts flag is used
    if include_drafts
      draft_pages = ctx.all_pages.select(&.draft)
      if draft_pages.size > 0
        max_url_len = draft_pages.max_of(&.url.size)
        pad = {max_url_len, 24}.max
        Logger.info "Including #{draft_pages.size} draft(s):"
        draft_pages.each do |p|
          Logger.info "  #{p.url.ljust(pad)} <- content/#{p.path}"
        end
      end
    end
  end

  # Content::Taxonomies.match_term_metadata over the pages that will publish:
  # a page that loses its URL to another (a dry run of the render phase's
  # claims, which run later) puts no term page up. A matched file is
  # headless and claims nothing; an unmatched one publishes and claims its
  # URL — and may beat the only page carrying some other term — so the
  # claims and the match are iterated until they agree.
  protected def match_term_files(pages : Array(Models::Page), sections : Array(Models::Section), config : Models::Config) : Hash(String, Content::Taxonomies::TermFile)
    matches = {} of String => Content::Taxonomies::TermFile
    candidates, others = sections.partition { |s| Content::Taxonomies.term_metadata_path?(s.path, config) }
    return matches if candidates.empty?
    # Capped at four rounds. Chained collisions between term files and
    # pages are what take more than two.
    4.times do
      writers = (pages + others + candidates.reject { |s| matches.has_key?(s.path) }).as(Array(Models::Page))
      losers = output_losers(writers)
      found = Content::Taxonomies.match_term_metadata(losers.empty? ? pages : pages.reject { |p| losers.includes?(p.path) }, sections, config)
      break if found == matches
      matches = found
    end
    matches
  end

  # Make each `content/<taxonomy>/<slug>/_index.md` that matched a generated
  # term page (Content::Taxonomies.match_term_metadata) headless: the term
  # page carries its values, and only the term page publishes the URL. Its
  # URL becomes the term page's, so its aliases and `get_section` point
  # there. A section no term page takes is left exactly as parsed.
  protected def mark_term_metadata(sections : Array(Models::Section), matches : Hash(String, Content::Taxonomies::TermFile)) : Nil
    return if matches.empty?
    sections.each do |section|
      next unless file = matches[section.path]?
      section.render = false
      section.term_page_url = file.url
      if winner = file.shadowed_by
        Logger.warn "content/#{section.path} is ignored: content/#{winner} already describes the term page #{file.url}. Remove one of them."
        next
      end
      section.term_metadata = true
      unless section.url == file.url
        section.url = file.url
        section.permalink = nil
      end
      if section.front_matter_keys.includes?("template")
        Logger.warn "content/#{section.path}: `template` is ignored — a taxonomy term page renders with taxonomy_term.html (or taxonomy.html, page.html)."
      end
      dropped = section.front_matter_keys.select { |key| TERM_PAGE_IGNORED_KEYS.includes?(key) }
      unless dropped.empty?
        Logger.warn "content/#{section.path}: #{dropped.map { |key| "`#{key}`" }.join(", ")} #{dropped.size == 1 ? "does" : "do"} not apply to a taxonomy term page — it takes title, description, image, extra and aliases from this file; set sitemap, pagination and feeds on the taxonomy in [[taxonomies]]."
      end
    end
  end

  # Section front-matter keys that govern a section's own page output, which
  # a matched term file no longer has (Content::Taxonomies#render_taxonomy_term
  # reads only title/description/image/extra/aliases and the body). `template`
  # has its own warning above. `sort_by`/`reverse` are not here: they still
  # order the ordinary pages nested in the term directory (`section.pages`,
  # prev/next).
  private TERM_PAGE_IGNORED_KEYS = Set{
    "in_sitemap", "in_search_index", "paginate", "paginate_by", "paginate_path",
    "pagination_enabled", "generate_feeds", "redirect_to", "render",
  }

  # Template lookups are keyed by extension-stripped names ("section", not
  # "section.html"), but users coming from Zola write `template = "section.html"`
  # in frontmatter. Strip the known template extensions here so both spellings
  # resolve to the same template.
  private def normalize_template_name(name : String?) : String?
    name.try(&.sub(Builder::TEMPLATE_EXTENSION_REGEX, ""))
  end

  # Shared read-only within a parse pass. Incremental parses compute a
  # fresh pair so a config reload never leaves stale schema keys.
  private def front_matter_keys
    config = @config
    {config.try { |c| Content::FrontMatterSchema.declared_keys(c) },
     config.try { |c| Content::FrontMatterSchema.taxonomy_names(c).to_set }}
  end

  # Parse a single page: read file, parse frontmatter, assign properties
  private def parse_single_page(page : Models::Page, keys = front_matter_keys, *, cold_cache : Bool = false, checksum = Utils::DigestUtils::Reusable(Digest::MD5).new, buffer : IO::Memory? = nil)
    page.cold_source_digest = nil
    source_path = File.join("content", page.path)
    if synthesis = page.synthesis
      # A `[[content.generate]]` page has no disk file: its source document
      # was composed at read time (see Models::Page::Synthesis). Everything
      # below — front matter, dates, taxonomies, draft/expiry filtering,
      # URL resolution — runs on it unchanged, which is the whole design.
      raw_content = synthesis.markdown
    else
      # Stat before reading to catch edits between the stamp and the
      # read. Use the same probe to detect missing sources.
      now_ms = Time.utc.to_unix_ms
      info = File.info?(source_path, follow_symlinks: false)
      linked = info.try(&.symlink?)
      info = File.info?(source_path) if linked
      unless info
        # A dangling symlink (or a file deleted mid-rebuild) must be filtered
        # like any parse failure. Returning silently left a ghost page with
        # url "" whose output path resolves to <output>/index.html — silently
        # clobbering the homepage, nondeterministically under parallel render.
        page.parse_failed = true
        Logger.warn "Failed to parse #{page.path}: source file missing (deleted mid-build or dangling symlink)"
        return
      end

      # Reuse the pre-read size as a capacity hint instead of asking the
      # open file for its size again. Always read to EOF if a save raced us.
      raw_content = Utils::FileSafe.read_source(source_path, info, buffer)
      mtime_ms = info.modification_time.to_unix_ms
      # Must equal Cache#compute_file_hash of the same bytes.
      if linked || !Cache.stable_mtime?(mtime_ms, now_ms)
        digest = checksum.start.update(raw_content).hexfinal
      elsif cold_cache
        page.cold_source_digest = checksum.start.update(raw_content).hexfinal
      end
      page.source_read = {mtime_ms, info.size.to_i64, digest}
    end
    data = Processor::Markdown.parse(raw_content, source_path, keys[0], keys[1])

    # A serve incremental re-parse works on the LIVE page object, and
    # `og_image:generate` (a BeforeRender hook the incremental paths never
    # run) previously stored the auto-OG image URL on it. Resetting
    # page.image from front matter alone erased the og:image meta from the
    # edited page for the rest of the session. Preserve the auto-assigned
    # URL when the front matter still declares no image; the OG file itself
    # is refreshed by regenerate_seo_surfaces after the re-render (or on
    # request under lazy serve mode). On a cold build pages are fresh
    # (page.image nil), so this is a no-op there. A front-matter image the
    # edit just added still wins.
    previous_image = page.image
    previous_url = page.url
    previous_title = page.title

    page.title = data[:title]
    page.description = data[:description]
    page.image = data[:image]
    # A page just set `render = false` gets none: a full build never
    # generates one for it, and no file would answer the URL.
    if data[:image].nil? && data[:render] && (prev = previous_image)
      if (cfg = @config) && cfg.og.auto_image.enabled && Content::Seo::OgImage.auto_assigned?(prev, cfg.og.auto_image)
        page.image = prev
      end
    end
    page.raw_content = data[:content]
    page.draft = data[:draft]
    page.unlisted = data[:unlisted] && !page.is_a?(Models::Section)
    if data[:unlisted] && page.is_a?(Models::Section)
      Logger.warn "#{source_path}: 'unlisted' applies to regular pages only. Use [cascade] to unlist child pages."
    end
    page.template = normalize_template_name(data[:template])
    page.in_sitemap = data[:in_sitemap]
    page.toc = data[:toc]
    page.date = data[:date]
    page.updated = data[:updated]
    page.render = data[:render]
    page.slug = data[:slug]
    page.custom_path = data[:custom_path]
    page.aliases = site_relative_aliases(data[:aliases], page.path)
    page.tags = data[:tags]
    page.taxonomies = data[:taxonomies]
    page.menus = data[:menus]
    page.front_matter_keys = data[:front_matter_keys]
    page.taxonomy_name = nil
    page.taxonomy_term = nil
    page.term_page_url = nil
    page.term_metadata = false

    # New fields assignment
    page.authors = data[:authors]
    page.extra = data[:extra]
    if synthesis = page.synthesis
      # Publish the WHOLE source record to templates as `page.extra.item` —
      # a single_template can read any record field without the
      # [[content.generate]] rule having to map each one into front matter.
      page.extra["item"] = ContentGenerate.item_to_extra(synthesis.item)
    end
    page.in_search_index = data[:in_search_index]
    page.insert_anchor_links = data[:insert_anchor_links]
    page.weight = data[:weight]

    # Expiry support
    page.expires = data[:expires]

    # Series support
    page.series = data[:series]
    page.series_weight = data[:series_weight]

    # Redirect support — applies to both regular pages and sections
    page.redirect_to = data[:redirect_to]
    page.translation_key = data[:translation_key]

    # `[git]` metadata + date fallbacks. Must run before calculate_page_url
    # so a `[permalinks]` date token can resolve from a git-derived `date`.
    apply_git_info(page)

    # Calculate word count and reading time
    page.calculate_word_count
    page.calculate_reading_time

    # Extract the <!-- more --> summary chunk (raw markdown) onto the model.
    # Rendering to HTML happens in render_page_summaries after the parse
    # fan-out — it needs every page's final URL (internal links) and the
    # body's full pipeline (shortcodes, markdown extensions, emoji), none of
    # which are available while pages are still being parsed in parallel.
    #
    # Cleared first: a serve incremental re-parse works on the LIVE page, and
    # extract_summary keeps whatever chunk is already set when the body has
    # no marker — so deleting `<!-- more -->` left the old marker summary
    # (and its rendered HTML) in every listing until restart.
    page.summary = nil
    page.summary_html = nil
    page.extract_summary

    if page.is_a?(Models::Section)
      page.transparent = data[:transparent]
      page.generate_feeds = data[:generate_feeds]
      page.paginate = data[:paginate]
      page.pagination_enabled = data[:pagination_enabled]
      page.sort_by = data[:sort_by]
      page.reverse = data[:reverse]
      page.page_template = normalize_template_name(data[:page_template])
      page.paginate_path = data[:paginate_path]
      page.cascade = data[:cascade]
    elsif !data[:cascade].empty?
      Logger.warn "#{page.path}: [cascade] is only honored on section _index files — ignored."
    end

    # Calculate URL
    calculate_page_url(page)

    # The preserved auto-OG URL above is named after the page URL. A slug or
    # path edit moved the page, and the image regenerated after this
    # re-render lives under the new name: re-derive it now, or the page's
    # og:image kept pointing at the old, deleted file. The root page has no
    # URL to name it after, so its image is named after its title instead.
    moved = page.url != previous_url || (page.title != previous_title && page.url.strip('/').empty?)
    if (img = page.image) && img == previous_image && moved && (cfg = @config)
      ai = cfg.og.auto_image
      if ai.enabled && Content::Seo::OgImage.auto_assigned?(img, ai)
        page.image = "/#{ai.output_dir}/#{Content::Seo::OgImage.slug_for(page, {} of String => String)}#{File.extname(img)}"
      end
    end
  end

  # Attach the page's commit metadata (see Builder#@git_info) and fill the
  # `updated`/`date` gaps front matter left, per `[git] use_lastmod` /
  # `use_date`. Always resets `page.git` first: the serve re-parse works on
  # the live page object, and a feature toggled off mid-session must not
  # leave the previous build's value behind. Front matter always wins — a
  # fallback only applies to a field the file did not set. Synthesized
  # (`[[content.generate]]`) pages have no source file and never match.
  private def apply_git_info(page : Models::Page)
    page.git = nil
    return unless info_map = @git_info
    return if page.synthesized?
    return unless info = info_map[GitInfo.key(page.path)]?

    page.git = info
    git_config = @config.try(&.git)
    return unless git_config
    page.updated = info.lastmod if git_config.use_lastmod && page.updated.nil?
    page.date = info.first_commit if git_config.use_date && page.date.nil?
  end

  private def parse_content_sequential(pages : Array(Models::Page), cold_cache : Bool = false)
    keys = front_matter_keys
    checksum = Utils::DigestUtils::Reusable(Digest::MD5).new
    buffer = IO::Memory.new
    pages.each do |page|
      parse_single_page(page, keys, cold_cache: cold_cache, checksum: checksum, buffer: buffer)
    rescue ex : Hwaro::HwaroError
      # Classified frontmatter errors (HWARO_E_CONTENT) must abort the
      # build so scripts and CI see a stable exit code, rather than
      # silently skipping the offending page.
      raise ex
    rescue ex
      page.parse_failed = true
      Logger.warn "Failed to parse #{page.path}: #{ex.message}"
    end
  end

  # Parallel file reading + frontmatter parsing using fibers.
  # Each fiber works on a distinct Page object so mutations are safe.
  # File.read yields the fiber, allowing other fibers to proceed with
  # their I/O — this overlaps disk reads and significantly reduces
  # wall-clock time for large numbers of content files.
  private def parse_content_parallel(pages : Array(Models::Page), cold_cache : Bool = false)
    config = ParallelConfig.new(enabled: true)
    worker_count = config.calculate_workers(pages.size)

    # Track the first classified frontmatter error seen by any worker so
    # the build can abort deterministically after draining the queue.
    classified_error : Hwaro::HwaroError? = nil
    classified_idx = Int32::MAX
    error_mutex = Mutex.new

    keys = front_matter_keys
    checksums = Array.new(worker_count) { Utils::DigestUtils::Reusable(Digest::MD5).new }
    buffers = Array.new(worker_count) { IO::Memory.new }
    ParallelHelper.each_indexed(pages, worker_count) do |page, worker_id, idx|
      parse_single_page(page, keys, cold_cache: cold_cache, checksum: checksums[worker_id], buffer: buffers[worker_id])
    rescue ex : Hwaro::HwaroError
      # The failing page that comes first in content order, not the first to
      # finish: with several broken files the one reported (and its exit
      # code) must not depend on scheduling.
      error_mutex.synchronize do
        if idx < classified_idx
          classified_idx = idx
          classified_error = ex
        end
      end
      page.parse_failed = true
    rescue ex
      page.parse_failed = true
      Logger.warn "Failed to parse #{page.path}: #{ex.message}"
    end

    # Surface the first classified frontmatter error now that all workers
    # have drained. We prefer this over re-raising inside the worker fiber
    # so the build aborts predictably after the parallel phase completes.
    if err = classified_error
      raise err
    end
  end

  # Front-matter keys a section [cascade] may set on descendants. URL-affecting
  # keys (slug, path, aliases) are excluded: URLs are computed during parsing,
  # before cascades apply, so cascading them would silently not affect URLs.
  CASCADABLE_KEYS = Set{
    "template", "draft", "render", "toc", "insert_anchor_links",
    "in_sitemap", "in_search_index", "unlisted", "tags", "taxonomies", "authors", "extra",
  }

  # Apply section [cascade] tables to descendant pages and sections.
  # Deeper cascades override shallower ones; a page's own front matter
  # (tracked via front_matter_keys) always wins.
  private def apply_cascades(all_pages : Array(Models::Page), sections : Array(Models::Section))
    cascade_map = build_cascade_map(sections)
    # Keep the pre-filter map for incremental passes: sections filtered out
    # later (draft/expired _index) still cascade to their descendants, and
    # reusing the map avoids re-warning about non-cascadable keys per save.
    @cascade_map = cascade_map
    return if cascade_map.empty?

    all_pages.each do |page|
      apply_cascade_to(page, cascade_map)
    end
  end

  # Validate regular pages against `[[content.schema]]` and fill the
  # defaults of their missing fields. Returns every violation, in page
  # order. The check (a source re-read and front-matter parse per page) is
  # pure and fans out; defaults are applied afterwards, on this fiber.
  private def apply_content_schemas(pages : Array(Models::Page), parallel : Bool) : Array(Content::FrontMatterSchema::Violation)
    violations = [] of Content::FrontMatterSchema::Violation
    config = @config
    return violations if config.nil? || config.content_schema.empty?
    cascade_map = @cascade_map || build_cascade_map([] of Models::Section)
    taxonomies = Content::FrontMatterSchema.taxonomy_names(config)
    author_ids = Content::FrontMatterSchema.author_ids(config.content_schema) { @site.try(&.data["authors"]?) }
    # ParallelHelper.map drops an item whose block raises, so the block
    # never raises: a failure is carried out and re-raised here instead of
    # leaving that page silently unchecked.
    checked = ParallelHelper.map(pages.reject(&.parse_failed), parallel) do |page|
      result = begin
        content_schema_result(page, config, cascade_map, taxonomies, author_ids)
      rescue ex
        ex
      end
      {page, result}
    end
    checked.each do |page, result|
      raise result if result.is_a?(Exception)
      violations.concat(apply_schema_result(page, result, taxonomies)) if result
    end
    violations
  end

  # Check one page and apply its defaults (the serve incremental path).
  protected def apply_content_schema(page : Models::Page, config : Models::Config, cascade_map : Hash(Tuple(String, String), Hash(String, Models::ExtraValue))) : Array(Content::FrontMatterSchema::Violation)
    return [] of Content::FrontMatterSchema::Violation if config.content_schema.empty?
    taxonomies = Content::FrontMatterSchema.taxonomy_names(config)
    author_ids = Content::FrontMatterSchema.author_ids(config.content_schema) { @site.try(&.data["authors"]?) }
    result = content_schema_result(page, config, cascade_map, taxonomies, author_ids)
    result ? apply_schema_result(page, result, taxonomies) : [] of Content::FrontMatterSchema::Violation
  end

  # nil when the page is a section or matches no schema.
  private def content_schema_result(page : Models::Page, config : Models::Config, cascade_map : Hash(Tuple(String, String), Hash(String, Models::ExtraValue)), taxonomies : Array(String), author_ids : Set(String)?) : Content::FrontMatterSchema::Result?
    return if page.is_a?(Models::Section)
    return unless rule = Content::FrontMatterSchema.rule_for(config, page.section)
    source_path = File.join("content", page.path)
    source = page.synthesis.try(&.markdown) || File.read(source_path)
    Content::FrontMatterSchema.check(rule, source_path, source, page.extra, merged_cascade_for(page, cascade_map),
      locate: !page.synthesized?, taxonomies: taxonomies, author_ids: author_ids)
  end

  private def apply_schema_result(page : Models::Page, result : Content::FrontMatterSchema::Result, taxonomies : Array(String)) : Array(Content::FrontMatterSchema::Violation)
    result.defaults.each { |name, value| apply_schema_default(page, name, value, taxonomies) }
    result.violations
  end

  # The typed property for a known field (the set
  # `ContentSchemaField::DEFAULTABLE_KNOWN` allows), else `page.extra`.
  private def apply_schema_default(page : Models::Page, name : String, value : Models::SchemaValue, taxonomies : Array(String))
    extra_value = value.is_a?(Time) ? value.to_s : value
    if name.starts_with?("extra.") || !Content::FrontMatterSchema::KNOWN_KEYS.includes?(name)
      key = name.lchop("extra.")
      page.extra[key] = extra_value
      # hwaro new writes a bare default array as top-level front matter.
      # A build applies the same terms to a page missing that field.
      if key == name && taxonomies.includes?(name) && (terms = extra_value.as?(Array(String) | Array(Models::ExtraValue)))
        page.taxonomies.put_if_absent(name, Processor::Markdown.taxonomy_terms(terms, name))
      end
      return
    end

    case name
    when "description"         then extra_value.as?(String).try { |v| page.description = v }
    when "image"               then extra_value.as?(String).try { |v| page.image = v }
    when "template"            then extra_value.as?(String).try { |v| page.template = normalize_template_name(v) }
    when "series"              then extra_value.as?(String).try { |v| page.series = v }
    when "render"              then extra_value.as?(Bool).try { |b| page.render = b }
    when "toc"                 then extra_value.as?(Bool).try { |b| page.toc = b }
    when "insert_anchor_links" then extra_value.as?(Bool).try { |b| page.insert_anchor_links = b }
    when "unlisted"            then extra_value.as?(Bool).try { |b| page.unlisted = b }
    when "in_sitemap"          then extra_value.as?(Bool).try { |b| page.in_sitemap = b }
    when "in_search_index"     then extra_value.as?(Bool).try { |b| page.in_search_index = b }
    when "weight"              then extra_value.as?(Int64).try { |i| page.weight = i.clamp(Int32::MIN.to_i64, Int32::MAX.to_i64).to_i32 }
    when "series_weight"       then extra_value.as?(Int64).try { |i| page.series_weight = i.clamp(Int32::MIN.to_i64, Int32::MAX.to_i64).to_i32 }
    when "authors"
      # Like a cascade: authors/tags given through [taxonomies] are present.
      Processor::Markdown.cascade_string_array(extra_value).try { |a| page.authors = a } if page.authors.empty?
    when "tags"
      if page.tags.empty? && (tags = Processor::Markdown.cascade_string_array(extra_value))
        page.tags = tags
        page.taxonomies["tags"] = tags unless tags.empty?
      end
    when "updated"
      page.updated = value.as?(Time) || extra_value.as?(String).try { |s| Utils::DateUtils.parse_content_date(s) }
    end
  end

  # Build {directory, language} => validated cascade map from sections.
  # Public: the schema tools (doctor, `tool validate`) resolve cascades
  # through it too.
  def build_cascade_map(sections : Array(Models::Section)) : Hash(Tuple(String, String), Hash(String, Models::ExtraValue))
    map = {} of Tuple(String, String) => Hash(String, Models::ExtraValue)
    sections.each do |section|
      next if section.cascade.empty?

      validated = {} of String => Models::ExtraValue
      section.cascade.each do |key, value|
        if CASCADABLE_KEYS.includes?(key)
          validated[key] = value
        else
          Logger.warn "#{section.path}: cascade key '#{key}' is not cascadable — ignored. Cascadable keys: #{CASCADABLE_KEYS.join(", ")}"
        end
      end
      next if validated.empty?

      dir = Path[section.path].dirname.to_s
      dir = "" if dir == "."
      map[{dir, effective_cascade_language(section)}] = validated
    end
    map
  end

  # Merge ancestor cascades (root → leaf) for `page` and apply the values the
  # page did not set itself. Also stamps `page.cascade_fingerprint` so the
  # build cache invalidates descendants when a parent cascade changes.
  # Public for doctor, which resolves cascaded taxonomy terms the same way.
  def apply_cascade_to(page : Models::Page, cascade_map : Hash(Tuple(String, String), Hash(String, Models::ExtraValue)))
    merged = merged_cascade_for(page, cascade_map)
    page.cascade_fingerprint = merged.empty? ? "" : cascade_fingerprint(merged)
    return if merged.empty?

    merged.each do |key, value|
      case key
      when "extra", "taxonomies"
        # Table keys merge per-subkey even when the page declares its own
        # table — page subkeys win, cascaded subkeys fill the gaps.
      else
        next if page.front_matter_keys.includes?(key)
      end

      case key
      when "template"
        if name = value.as?(String)
          page.template = normalize_template_name(name)
        end
      when "draft"
        value.as?(Bool).try { |b| page.draft = b }
      when "render"
        value.as?(Bool).try { |b| page.render = b }
      when "toc"
        value.as?(Bool).try { |b| page.toc = b }
      when "insert_anchor_links"
        value.as?(Bool).try { |b| page.insert_anchor_links = b }
      when "unlisted"
        value.as?(Bool).try { |b| page.unlisted = b } unless page.is_a?(Models::Section)
      when "in_sitemap"
        value.as?(Bool).try { |b| page.in_sitemap = b }
      when "in_search_index"
        value.as?(Bool).try { |b| page.in_search_index = b }
      when "tags"
        # Skip when the page already has tags from a [taxonomies] table —
        # front_matter_keys only guards the top-level `tags` key.
        if (tags = Processor::Markdown.cascade_string_array(value)) && page.tags.empty?
          page.tags = tags
          page.taxonomies["tags"] = tags unless tags.empty?
        end
      when "taxonomies"
        if taxonomies = value.as?(Hash(String, Models::ExtraValue))
          taxonomies.each do |taxonomy_name, terms|
            next if page.taxonomies.has_key?(taxonomy_name)
            # tags/authors also live on dedicated properties, and a top-level
            # `authors` key is never mirrored into page.taxonomies — without
            # these guards a cascaded [cascade.taxonomies] entry would shadow
            # the page's own values in taxonomy aggregation (taxonomy_values
            # prefers the hash). An explicitly declared key wins even when
            # its value is an empty array.
            if taxonomy_name == "tags"
              next if !page.tags.empty? || page.front_matter_keys.includes?("tags")
            elsif taxonomy_name == "authors"
              next if !page.authors.empty? || page.front_matter_keys.includes?("authors")
            end
            next unless term_list = Processor::Markdown.cascade_string_array(terms)
            page.taxonomies[taxonomy_name] = term_list
            page.tags = term_list if taxonomy_name == "tags"
            page.authors = term_list if taxonomy_name == "authors"
          end
        end
      when "authors"
        if (authors = Processor::Markdown.cascade_string_array(value)) && page.authors.empty?
          page.authors = authors
        end
      when "extra"
        if extra = value.as?(Hash(String, Models::ExtraValue))
          extra.each do |extra_key, extra_value|
            page.extra[extra_key] = extra_value unless page.extra.has_key?(extra_key)
          end
        end
      end
    end
  end

  # Collect cascades from the page's ancestor directories, shallowest first,
  # restricted to sections in the same language tree.
  def merged_cascade_for(page : Models::Page, cascade_map : Hash(Tuple(String, String), Hash(String, Models::ExtraValue))) : Hash(String, Models::ExtraValue)
    merged = {} of String => Models::ExtraValue
    each_ancestor_cascade(page, cascade_map) { |_, cascade| merged.merge!(cascade) }
    merged
  end

  private def each_ancestor_cascade(
    page : Models::Page, cascade_map : Hash(Tuple(String, String), Hash(String, Models::ExtraValue)),
    & : String, Hash(String, Models::ExtraValue) ->
  ) : Nil
    dir = Path[page.path].dirname.to_s
    dir = "" if dir == "."

    chain = [""]
    unless dir.empty?
      acc = ""
      dir.split('/').each do |part|
        acc = acc.empty? ? part : "#{acc}/#{part}"
        chain << acc
      end
    end
    # A section's own cascade applies solely to its descendants.
    chain.pop if page.is_a?(Models::Section)

    language = effective_cascade_language(page)
    chain.each do |ancestor_dir|
      if cascade = cascade_map[{ancestor_dir, language}]?
        yield ancestor_dir, cascade
      end
    end
  end

  # Pages in the default language may carry nil or the default code —
  # normalize so cascade matching doesn't depend on which form a page got.
  private def effective_cascade_language(page : Models::Page) : String
    page.language || @config.try(&.default_language) || ""
  end

  # An alias names an incoming path ON THIS SITE — the build writes a redirect
  # stub at it — so anything carrying a URL scheme, or an authority
  # (`//host/path`), is not something this build can publish.
  #
  # Both used to be treated as plain path text: `aliases = ["http://x.com/y"]`
  # created the directory `public/http:/x.com/y/`, and `["//x.com/"]` created
  # `public/x.com/`. Nonsense output on POSIX, and a hard build failure on
  # Windows, where `:` is not a legal path character. Dropped here rather than
  # at write time so `compute_output_url_winners` and `generate_aliases` see
  # the same list — a value filtered in only one of them would still claim an
  # output URL, or warn about colliding with a stub nothing ever writes.
  # The predicate lives in Utils::PathUtils so the tools that mirror the
  # build's alias handling (`tool export`, `tool platform`) cannot drift.

  private def site_relative_aliases(aliases : Array(String), page_path : String) : Array(String)
    return aliases unless aliases.any? { |a| Utils::PathUtils.unpublishable_alias(a) }
    aliases.reject do |a|
      next false unless reason = Utils::PathUtils.unpublishable_alias(a)
      Logger.warn "Skipping alias #{a.inspect} on #{page_path}: #{reason}."
      true
    end
  end

  # Stable fingerprint of a merged cascade for cache invalidation:
  # hash keys sorted recursively so insertion order never changes the digest.
  protected def cascade_fingerprint(merged : Hash(String, Models::ExtraValue)) : String
    digest = Digest::MD5.new
    fingerprint_cascade_value(digest, merged)
    digest.final.hexstring
  end

  private def fingerprint_cascade_value(digest : Digest::MD5, value : Models::ExtraValue | Hash(String, Models::ExtraValue))
    case value
    when Hash(String, Models::ExtraValue)
      digest.update("{")
      value.keys.sort!.each do |key|
        fingerprint_string(digest, key)
        digest.update("=")
        fingerprint_cascade_value(digest, value[key])
        digest.update(";")
      end
      digest.update("}")
    when Array(String)
      digest.update("[")
      value.each do |item|
        fingerprint_string(digest, item)
        digest.update(",")
      end
      digest.update("]")
    when Array(Models::ExtraValue)
      digest.update("[")
      value.each do |item|
        fingerprint_cascade_value(digest, item)
        digest.update(",")
      end
      digest.update("]")
    else
      digest.update(value.class.name)
      digest.update(":")
      fingerprint_string(digest, value.to_s)
    end
  end

  # Length-prefix strings so values containing the structural delimiters
  # (`=`, `;`, `,`) can't make two different cascades digest identically.
  private def fingerprint_string(digest : Digest::MD5, value : String)
    Utils::DigestUtils.update_length_prefixed(digest, value)
  end

  # Canonical URL computation is shared with PlatformConfig alias generation
  # via Utils::PermalinkResolver so build URLs and generated platform
  # redirects can never drift apart.
  #
  # Lenient on missing dates: this runs inside the parse fan-out, BEFORE
  # cascades apply and draft/expiry filtering runs, so whether the page
  # will publish at all isn't knowable yet. The error is parked on the
  # page and raised after filtering (raise_on_permalink_errors!) — a WIP
  # draft or headless data page must not abort every build over a URL it
  # never publishes.
  private def calculate_page_url(page : Models::Page)
    url, error = Utils::PermalinkResolver.resolve_url_lenient(
      page.path,
      @config,
      slug: page.slug,
      custom_path: page.custom_path,
      language: page.language,
      date: page.date,
      title: page.title,
      version: page.version,
    )
    page.url = url
    page.permalink_error = error
  end

  # Fails the build for every SURVIVING page whose permalink couldn't be
  # resolved (see calculate_page_url): filtered-out drafts/expired/future
  # pages and headless `render: false` pages write no output, so their
  # fallback URL is harmless; anything else would publish a URL that
  # ignores the configured pattern — that stays a hard error, aggregated
  # so one build surfaces every offender.
  private def raise_on_permalink_errors!(pages : Array(Models::Page))
    offenders = pages.compact_map { |p| p.permalink_error if p.render }
    return if offenders.empty?

    offenders.sort!.uniq!
    raise Hwaro::HwaroError.new(
      code: Hwaro::Errors::HWARO_E_CONTENT,
      message: offenders.join("\n"),
      hint: Utils::PermalinkResolver::DATE_TOKEN_HINT,
    )
  end
end
