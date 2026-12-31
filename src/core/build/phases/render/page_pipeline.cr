# Render phase — per-page pipeline (cache hydration, content render, template selection).
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  # Does a cache-hit page need to run the content pipeline?
  #
  # Search and feed generators can run on an all-hit build when an output
  # file is missing. Use their skip probes so they always receive rendered
  # content when regenerating. Taxonomy feeds and feed templates may also
  # trigger generation, and serve keeps the page set for future rebuilds.
  # Anchor validation collects links during this pass, even on all-hit builds.
  private def cached_content_needed?(ctx : Lifecycle::BuildContext, site : Models::Site) : Bool
    return true unless site.config.links.broken_anchors == "ignore"
    return true unless generate_outputs_unchanged?(ctx)
    return true if ctx.options.serve_mode || !site.config.outputs.print_sections.empty?
    return true if feeds_need_regeneration?
    return true if site.config.taxonomies.any?(&.feed)

    config = site.config
    output_dir = ctx.options.output_dir
    return true unless Content::Search.outputs_reusable?(config, output_dir)
    return false unless config.feeds.enabled || site.sections.any?(&.generate_feeds)

    Content::Seo::Feeds.reusable_outputs(ctx.all_pages, config, output_dir, warn_on_collision: false).nil?
  end

  # Does any Generate-phase output read `page.content` back?
  #
  # `--stream` releases each batch's rendered body to keep peak memory flat.
  # That is only sound when nothing downstream reads it: the search index and
  # every feed surface do, and their fallback is a markdown-only re-render of
  # `raw_content` — no shortcode expansion, no `@/` link resolution, no anchor
  # links, no base_path prefix, no responsive images. Releasing under those
  # consumers put raw `{% alert() %}` markup and `…/posts/x/@/posts/y.md`
  # links into search.json and rss.xml (the corruption #775 fixed for warm
  # `--cache` builds, on the one mode still doing it) while ALSO paying a
  # second full markdown pass per page for the fallback — slower AND wrong.
  #
  # Section feeds are driven by a section's own `generate_feeds`, outside
  # `[feeds] enabled`, and taxonomy feeds by `[[taxonomies]] feed`, so each
  # feed surface is checked separately. Language feeds ride on
  # `[feeds] enabled` and need no extra test.
  private def generated_outputs_read_content?(site : Models::Site) : Bool
    config = site.config
    return true if config.search.enabled || !config.outputs.print_sections.empty?
    return true if config.feeds.enabled
    return true if config.taxonomies.any?(&.feed)
    site.sections.any?(&.generate_feeds)
  end

  # Populate `page.content` for cache-hit pages on a warm `--cache` build.
  #
  # The render phase only runs `render_page` for pages whose cache entry is
  # stale, so cache hits reach the Generate phase with an empty `content`.
  # The search index and the feeds then fell back to a markdown-only render
  # of `raw_content` — no shortcode expansion, no `@/` link resolution, no
  # base_path prefix — and search.json / rss.xml carried raw `{% gal() %}`
  # markup for every cached page (`hwaro build --cache` twice on any site
  # with a block shortcode; also 4 pages of docs/). Running the same content
  # pipeline a render runs, minus the template + write, makes a warm build's
  # generated outputs byte-identical to a clean build's. Fans out across the
  # same per-worker Crinja envs the render uses; a failure hydrating one page
  # is logged and leaves that page on the old fallback rather than failing a
  # build whose page output already succeeded.
  private def hydrate_cached_page_content(
    pages : Array(Models::Page),
    site : Models::Site,
    templates : Hash(String, String),
    highlight : Bool,
    global_vars : Hash(String, Crinja::Value),
    parallel : Bool,
  ) : Nil
    pages = pages.select { |page| page.render && !page.has_redirect? }
    return if pages.empty?
    safe = site.config.markdown.safe

    hydrate = ->(page : Models::Page, env : Crinja?, cache : Hash(UInt64, Crinja::Template)?) do
      # Same reset `render_page` does: shortcode warnings are re-collected by
      # the content pass, so a page hydrated on every serve rebuild must not
      # accumulate duplicates.
      page.build_warnings.clear
      render_page_content(page, site, templates, highlight, safe, global_vars,
        crinja_env_override: env, template_cache_override: cache)
  rescue ex
    # Loud, not debug: the page's HTML is already correct (it was a cache
    # hit), but its search.json / feed entry now comes from the raw-markdown
    # fallback — the corruption this pass exists to prevent — and the build
    # still exits 0, so the log line is the only trace.
    Logger.warn "Could not re-render cached content for #{page.path}: #{ex.message}. Its search index and feed entries fall back to unprocessed markdown for this build; run without --cache to refresh them."
    end

    if parallel && pages.size > 1
      worker_count = render_worker_count(pages, site, templates, pages.size)
      worker_envs = Array.new(worker_count) { create_fresh_crinja_env }
      worker_caches = Array.new(worker_count) { {} of UInt64 => Crinja::Template }
      ParallelHelper.each_concurrently(pages, worker_count) do |page, worker_id|
        hydrate.call(page, worker_envs[worker_id], worker_caches[worker_id])
      end
    else
      pages.each { |page| hydrate.call(page, nil, nil) }
    end
  end

  # The content half of a page render: shortcodes → markdown → placeholder
  # restore → internal-link resolution → subpath prefix → responsive images.
  # Sets `page.content` and returns the HTML, the TOC headers and the template
  # variables the shortcode pass built (so `apply_template` can reuse them).
  #
  # Split out of `render_page` so `hydrate_cached_page_content` can produce
  # exactly what a real render produces for pages a warm `--cache` build
  # skips: the search index and the feeds read `page.content`, and their
  # markdown-only fallback (no shortcodes, no link resolution, no base_path)
  # shipped raw `{% shortcode %}` markup into search.json / rss.xml.
  # Resolve `html`'s `@/` links. Strict mode (broken_internal = "error")
  # collects misses locally, then folds them into the builder-wide list under
  # the mutex (render workers run concurrently); the aggregated error is
  # raised AFTER the fan-out so one bad link doesn't hide the others.
  private def resolve_internal_links(html : String, pages_by_path : Hash(String, Models::Page), page : Models::Page, site : Models::Site) : String
    # A domain-root deployment contributes no path to internal hrefs.
    base_url = site.config.base_path.empty? ? "" : site.config.base_url
    return Content::Processors::InternalLinkResolver.resolve(html, pages_by_path, page.path, base_url) unless site.config.links.broken_internal == "error"
    misses = [] of {String, String}
    html = Content::Processors::InternalLinkResolver.resolve(html, pages_by_path, page.path, base_url, misses: misses)
    unless misses.empty?
      @broken_links_mutex.synchronize do
        misses.each { |target, reason| @broken_internal_links << "#{page.path} → @/#{target} (#{reason})" }
      end
    end
    html
  end

  # The `route` prefix_root_relative_links judges a `<base_path>/…` content
  # link with (InternalLinkResolver.route_key form): every URL and alias of
  # `link_targets`, the files published beside them, and the generated pages
  # a hand-prefixed link most often names (the home and language homes,
  # every taxonomy page). nil unless an authored route lives under
  # `<base_path>/` itself (a `content/docs/` section under a `…/docs`
  # base_url), so every other site keeps today's reading of such a link
  # without walking its files. Once per pass, like pass_get_page_index.
  private def pass_link_routes(site : Models::Site, link_targets : Hash(String, Models::Page)) : Proc(String, Bool)?
    base_path = site.config.base_path
    return if base_path.empty?
    @page_template_hash_mutex.synchronize do
      memo = @link_routes
      return memo[1] if memo && memo[0].same?(link_targets)
      prefix = "#{base_path}/"
      # Most sites mounted under a base path have no content there.
      # Check the same canonical keys before allocating a set of every
      # route and a deduplicated array of pages for the file walk.
      overlap = link_targets.each_value.any? do |page|
        Content::Processors::InternalLinkResolver.route_key(page.url).starts_with?(prefix) ||
          page.aliases.any? { |a| Content::Processors::InternalLinkResolver.route_key(a).starts_with?(prefix) }
      end
      unless overlap || Dir.exists?(File.join("static", base_path)) || Dir.exists?(File.join("content", base_path))
        @link_routes = {link_targets, nil}
        return
      end

      pages = link_targets.values.uniq!
      routes = Set(String).new
      pages.each do |p|
        routes << Content::Processors::InternalLinkResolver.route_key(p.url)
        p.aliases.each { |a| routes << Content::Processors::InternalLinkResolver.route_key(a) }
      end
      published_embed_files(pages, site.config).each { |file| routes << Content::Processors::InternalLinkResolver.route_key(file[1]) }
      route = if routes.any?(&.starts_with?(prefix))
                homes = [""] + site.config.languages.keys.map { |code| "/#{code}" }
                generated = homes.flat_map { |home| site.config.taxonomies.map { |t| "#{home}/#{t.name}/" } }
                homes.each { |home| routes << "#{home}/" }
                ->(key : String) { routes.includes?(key) || generated.any? { |dir| key.starts_with?(dir) } }
              end
      @link_routes = {link_targets, route}
      route
    end
  end

  # TOC titles of headings holding a shortcode carry its placeholder (see
  # `Markdown#toc_title`): fill in the shortcode's output as text, as the
  # heading shows it.
  private def resolve_toc_shortcodes(headers : Array(Models::TocHeader), shortcode_results : Hash(String, String)) : Nil
    headers.each do |header|
      if Utils::ByteScan.includes?(header.title, "<!--HWARO-SHORTCODE-PLACEHOLDER-")
        header.title = Processor::Markdown.heading_text(replace_shortcode_placeholders(header.title, shortcode_results, text_only: true))
      end
      resolve_toc_shortcodes(header.children, shortcode_results)
    end
  end

  private def render_page_content(
    page : Models::Page,
    site : Models::Site,
    templates : Hash(String, String),
    highlight : Bool,
    safe : Bool,
    global_vars : Hash(String, Crinja::Value)?,
    crinja_env_override : Crinja? = nil,
    template_cache_override : Hash(UInt64, Crinja::Template)? = nil,
    profiler : Profiler? = nil,
    collect_toc : Bool = false,
  ) : {String, Array(Models::TocHeader), Hash(String, Crinja::Value)?}
    # Warnings the summary pass already printed for this page are not
    # repeated; the set is emptied for the next build.
    Logger.dedupe_warnings(page.warned_messages) do
      # Only build shortcode context and process shortcodes if content actually
      # contains shortcode syntax ({{ or {%).  This avoids the expensive
      # build_template_variables call for the majority of pages that have no
      # shortcodes.
      raw = expanded_raw_content(page, site)
      # Use accurate fence + inline-code aware pre-filter instead of naive includes?.
      # This is the main D2 optimization for the shortcode hot path (#562):
      # documentation pages full of example syntax no longer pay the cost of
      # build_template_variables + full shortcode processing.
      has_shortcodes = content_may_contain_shortcodes?(raw)
      warn_hugo_shortcode_syntax(raw, page.path) if Utils::ByteScan.includes?(raw, "{{<")
      shortcode_context : Hash(String, Crinja::Value)? = nil

      processed_content = if has_shortcodes
                            shortcode_results = {} of String => String
                            if !@shortcode_var_features.empty? && templates.same?(@templates)
                              features = @shortcode_var_features[determine_template(page, templates, site)]?
                            end
                            shortcode_context = build_template_variables(page, site, "", "", "", global_vars: global_vars, features: features)
                            # `warnings:` routes shortcode template errors into
                            # page.build_warnings so the serve error overlay can
                            # surface them (the render itself "succeeds").
                            process_shortcodes_jinja(raw, templates, shortcode_context, shortcode_results,
                              crinja_env_override: crinja_env_override, template_cache_override: template_cache_override,
                              warnings: page.build_warnings)
                          else
                            raw
                          end
      processed_content = rewrite_wikilinks(processed_content, page, site)

      lazy_loading = site.config.markdown.lazy_loading
      emoji = site.config.markdown.emoji

      # Render-hook context — nil (the zero-cost default) when no
      # templates/hooks/render-* template is configured, in which case
      # Processor::Markdown.render below constructs the exact same
      # HighlightingRenderer it always has.
      hooks_ctx = if reg = Content::Processors::RenderHooks.registry
                    build_hook_render_context(reg, page, site, crinja_env_override, template_cache_override)
                  end

      # Use anchor links if enabled: page front matter (tri-state) overrides
      # the site-wide `[markdown] insert_anchor_links` ("none"/"left"/"right";
      # "before"/"after" accepted as internal-style aliases). A page-level
      # `true` with config "none" keeps today's hard-coded "after" placement.
      md_config = site.config.markdown
      anchors_cfg = md_config.insert_anchor_links
      anchors_on = page.insert_anchor_links.nil? ? anchors_cfg != "none" : page.insert_anchor_links
      anchor_style = anchors_cfg.in?("left", "before") ? "before" : "after"
      md_start = profiler ? Time.instant : nil
      md_input_bytes = processed_content.bytesize.to_i64
      heading_labels = glossary_heading_labels(shortcode_results) if shortcode_results
      html_content, toc_headers = if anchors_on
                                    Processor::Markdown.render_with_anchors(processed_content, highlight, safe, anchor_style, lazy_loading, emoji,
                                      markdown_config: md_config, hooks: hooks_ctx, heading_labels: heading_labels, collect_toc: collect_toc)
                                  else
                                    Processor::Markdown.render(processed_content, highlight, safe, lazy_loading, emoji,
                                      markdown_config: md_config, hooks: hooks_ctx, heading_labels: heading_labels, collect_toc: collect_toc)
                                  end
      if profiler && md_start
        md_elapsed = (Time.instant - md_start).total_milliseconds
        profiler.record_markdown(page.path, md_input_bytes, md_elapsed)
      end

      # Replace shortcode placeholders with their rendered HTML content
      if shortcode_results && !shortcode_results.empty?
        html_content = replace_shortcode_placeholders(html_content, shortcode_results)
        resolve_toc_shortcodes(toc_headers, shortcode_results)
      end
      warn_unpublished_bundle_links(page, html_content)

      # Resolve internal @/ links to actual page URLs
      if pages_by_path = @pages_by_path
        collect_anchor_links(page, html_content, pages_by_path) unless site.config.links.broken_anchors == "ignore"
        html_content = resolve_internal_links(html_content, pages_by_path, page, site)
      end

      # Prefix plain root-relative content links (e.g. `[Posts](/posts/)`) with the
      # base_url path so they resolve under a subpath deploy. No-op on root deploys;
      # also keeps RSS `<content:encoded>` and the search index subpath-correct
      # because both reuse `page.content` set below.
      unless (base_path = site.config.base_path).empty?
        html_content = Content::Processors::InternalLinkResolver.prefix_root_relative_links(html_content, site.config.base_url, base_path,
          @pages_by_path.try { |map| pass_link_routes(site, map) })
      end

      # Make content images responsive: when image_processing generated width
      # variants for an <img>, add srcset/sizes so browsers pick an appropriate
      # size instead of always loading the full-resolution source.
      html_content = apply_responsive_images(html_content, page, site.config)

      # The template receives html_content directly. Keep the stored copy
      # for generators and section bodies (including taxonomy term_content).
      page.content = html_content if !@discard_page_bodies || page.is_a?(Models::Section)
      {html_content, toc_headers, shortcode_context}
    end
  ensure
    page.warned_messages.clear
  end

  # The bodies of term `_index.md` files (`Page#term_metadata`): headless, so
  # no page render writes them, yet each is its term page's `term_content`.
  # Rendered by the pass that renders pages — all of them on a full build,
  # only the ones a serve edit can have changed on a partial one — BEFORE its
  # `[links]` checks, so their `@/` links and anchors are reported (or fail
  # the build) like any page's. The taxonomy generator reads the result from
  # `page.content`, which keeps the last render between serve passes.
  private def render_term_bodies(
    sections : Array(Models::Section),
    site : Models::Site,
    templates : Hash(String, String),
    highlight : Bool,
    global_vars : Hash(String, Crinja::Value),
    parallel : Bool,
  ) : Nil
    pages = sections.select(&.term_metadata).map(&.as(Models::Page))
    return if pages.empty?
    safe = site.config.markdown.safe
    render = ->(page : Models::Page, env : Crinja?, cache : Hash(UInt64, Crinja::Template)?) do
      page.build_warnings.clear
      render_page_content(page, site, templates, highlight, safe, global_vars,
        crinja_env_override: env, template_cache_override: cache)
      nil
    end
    if parallel && pages.size > 1
      worker_count = render_worker_count(pages, site, templates, pages.size)
      worker_envs = Array.new(worker_count) { create_fresh_crinja_env }
      worker_caches = Array.new(worker_count) { {} of UInt64 => Crinja::Template }
      ParallelHelper.each_concurrently(pages, worker_count) do |page, worker_id|
        render.call(page, worker_envs[worker_id], worker_caches[worker_id])
      end
    else
      pages.each { |page| render.call(page, nil, nil) }
    end
  end

  # A term `_index.md`'s `aliases`: redirect stubs to its term page (the
  # section's URL is the term page's, see ParseContent#mark_term_metadata),
  # claimed as taxonomy outputs so a removed alias is pruned like a removed
  # term page. An alias another page or alias owns lost its claim in
  # compute_output_url_winners (which warned); one naming a taxonomy index
  # or term page this pass writes (`taxonomy_urls`), or a pager page of one
  # (N >= 2: page 1 is the URL itself, so nothing is written at `page/1/`),
  # is refused here.
  private TAXONOMY_PAGER_SUFFIX = /page\/(?:[2-9]|[1-9]\d+)\/\z/

  def write_term_aliases(page : Models::Section, site : Models::Site, output_dir : String, verbose : Bool, taxonomy_urls : Set(String)) : Nil
    return if page.aliases.empty?
    refused = term_alias_refusals(page, taxonomy_urls)
    clear_page_derived_outputs(page.path)
    generate_aliases(page, site, output_dir, verbose, except: refused)
    written = @page_derived_mutex.synchronize { @page_derived_outputs.delete(page.path) }
    written.try(&.each { |path| claim_generated_output(path) })
  end

  # The aliases of term file `page` that name a generated taxonomy page
  # (see above), each warned about once.
  private def term_alias_refusals(page : Models::Section, taxonomy_urls : Set(String)) : Set(String)
    refused = Set(String).new
    page.aliases.each do |a|
      norm = Utils::PathUtils.normalize_alias_url(a)
      # A taxonomy URL itself or one of its pager pages (`<url>page/N/`;
      # generated taxonomy pages keep the default paginate_path).
      pager_base = norm.sub(TAXONOMY_PAGER_SUFFIX, "")
      next if norm == page.url || !(taxonomy_urls.includes?(norm) || taxonomy_urls.includes?(pager_base)) || !refused.add?(norm)
      Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' collides with the generated taxonomy page '#{norm}' and is not written"
    end
    refused
  end

  private def render_page(
    page : Models::Page,
    site : Models::Site,
    templates : Hash(String, String),
    output_dir : String,
    minify : Bool,
    highlight : Bool = true,
    safe : Bool = false,
    verbose : Bool = false,
    global_vars : Hash(String, Crinja::Value)? = nil,
    crinja_env_override : Crinja? = nil,
    template_cache_override : Hash(UInt64, Crinja::Template)? = nil,
    error_overlay : Bool = false,
    profiler : Profiler? = nil,
    minify_cache : Utils::HtmlMinifier::TailCache? = nil,
  ) : String?
    return unless page.render

    # Clear warnings from previous renders (important for incremental rebuilds)
    page.build_warnings.clear
    # Same for the alias stubs / pagination pages this render is about to
    # record: a serve rebuild must replace the previous pass's list, not
    # append to it.
    clear_page_derived_outputs(page.path)

    # Handle redirect_to for pages AND sections
    if page.has_redirect?
      generate_redirect_page(page, site, output_dir, verbose)
      generate_aliases(page, site, output_dir, verbose)
      return
    end

    html_content, toc_headers, shortcode_context = render_page_content(page, site, templates, highlight, safe, global_vars,
      crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, profiler: profiler, collect_toc: page.toc)

    toc_html = toc_headers.empty? ? "" : generate_toc_html(toc_headers)

    template_name = determine_template(page, templates, site, warn: true)
    template_content = templates[template_name]? || templates["page"]?
    Logger.debug "Rendering #{page.path} (section=#{page.section.empty? ? "<root>" : page.section}, index=#{page.is_index}) using template '#{template_name}'" if verbose

    # Handle section pages with pagination (see `paginated_section?`).
    if paginated_section?(page, template_name)
      render_section_with_pagination(page.as(Models::Section), site, templates, template_content, output_dir, minify, html_content, toc_html, toc_headers, verbose, global_vars,
        crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, error_overlay: error_overlay,
        template_name: template_name)
    else
      section_list_html = ""

      # Borrow the worker buffer only for the last transformation before
      # write_output. Feeds and search keep their own page.content.
      buffer = (crinja_env_override || crinja_env).page_buffer if template_content && !error_overlay && !@privacy && !@html_stats
      final_html = if template_content
                     apply_template(template_content, html_content, page, site, section_list_html, toc_html, templates, toc_headers, global_vars: global_vars,
                       crinja_env_override: crinja_env_override, template_cache_override: template_cache_override,
                       prebuilt_vars: shortcode_context, template_name: template_name, output: minify ? nil : buffer)
                   else
                     no_template_fallback(page, html_content)
                   end

      if final_html.is_a?(Bytes)
        final_html = Utils::HtmlMinifier.scrub_nul(String.new(final_html)) if final_html.index(0_u8)
      else
        if error_overlay && !page.build_warnings.empty?
          final_html = inject_error_overlay(final_html, page.build_warnings)
        end

        # Scrubbed on BOTH paths, before the optional minify pass: a NUL that
        # reaches the page through a data-file value is invalid HTML text and is
        # what makes the minifier's `\x00`-delimited sentinels forgeable, but
        # scrubbing it only under --minify made the two build modes emit
        # different page bytes for the same source.
        final_html = minify ? Utils::HtmlMinifier.minify(final_html, buffer, minify_cache) : Utils::HtmlMinifier.scrub_nul(final_html)
      end

      write_output(page, output_dir, final_html, verbose)
    end

    # A collision loser must not write its sibling output-format files
    # (index.json, index.md, …) either — they live at the same claimed URL.
    unless collision_suppressed?(page, page.url)
      render_output_formats(page, site, templates, output_dir, html_content, toc_html, toc_headers, verbose, global_vars,
        crinja_env_override: crinja_env_override, template_cache_override: template_cache_override)
    end

    generate_aliases(page, site, output_dir, verbose)
    publish_markdown_source(page, output_dir, verbose)
    template_name
  end

  # Builds the per-page render-hook context: the same per-worker Crinja env
  # and compiled-template cache used for shortcodes/page templates
  # (`render_shortcode_jinja`/`apply_template`), so a hook template shares
  # cache warmth with everything else rendered on this page — just with its
  # own salted cache keys (see `RenderHooks::HookRenderContext`). Only
  # called when a registry exists (see the `if reg = ...` guard at the
  # call site), so this never runs on the no-hooks path.
  private def build_hook_render_context(
    registry : Content::Processors::RenderHooks::Registry,
    page : Models::Page,
    site : Models::Site,
    crinja_env_override : Crinja?,
    template_cache_override : Hash(UInt64, Crinja::Template)?,
  ) : Content::Processors::RenderHooks::HookRenderContext
    env = crinja_env_override || crinja_env
    cache = template_cache_override || @compiled_templates_cache
    cache_mutex = template_cache_override ? nil : @crinja_cache_mutex
    page_vars = Content::Processors::RenderHooks.page_vars(page, site.config)
    Content::Processors::RenderHooks::HookRenderContext.new(registry, env, cache, cache_mutex, page_vars,
      site.config.markdown.mermaid, site.config.markdown.admonitions, site.config.templates.autoescape)
  end

  # A bundle file `[content.files]` leaves out is never copied, so a link or
  # image naming it (`report.pdf`, `./report.pdf#page=2`) is dead. Only pages
  # whose bundle holds such a file (`Page#unpublished_assets`) look at their
  # HTML.
  private def warn_unpublished_bundle_links(page : Models::Page, html : String) : Nil
    return unless files = page.unpublished_assets
    files.each do |file|
      names = [file, HTML.escape(URI.encode_path(file))].uniq!.join('|') { |name| Regex.escape(name) }
      next unless html.matches?(/(?:href|src)="(?:\.\/)?(?:#{names})["?#]/)
      Logger.warn "#{page.path} links to #{file}, which the build does not publish: add its extension to [content.files] allow_extensions (or lift the disallow rule that matches it)"
    end
  end

  # Render-path fallback when a page/section has no template: warn, record a
  # dedup'd build warning, and return the raw HTML unchanged. (determine_template
  # has its own intentionally warn-once handling and is not routed through here.)
  private def no_template_fallback(page : Models::Page, html_content : String) : String
    msg = "No template found for #{page.path}. Using raw content."
    Logger.warn msg
    page.build_warnings << msg unless page.build_warnings.includes?(msg)
    html_content
  end

  # Does `page`, rendering with `template_name`, render as a section listing
  # with pager pages? A section that names its own template
  # (`template = "blogindex"`, or one cascaded in) and asks for pagination
  # itself (`paginate_by`, `pagination_enabled = true`) is a section all the
  # same — gating on the literal "section" silently dropped its
  # `section_list` and `paginator`. Only that explicit opt-in counts: a
  # custom template under the site-wide `[pagination]` default keeps listing
  # every page, as it always has. A root `_index.md` opts in the same way,
  # whether it renders with `template = "home"` or the `index` template: it
  # is a section, and leaving it out lost the `paginate` it set (and the
  # `paginator` its template reads). A section on the plain `page` fallback
  # is left alone.
  private def paginated_section?(page : Models::Page, template_name : String) : Bool
    page.is_a?(Models::Section) && !page.has_redirect? &&
      (template_name == "section" || page.template == "section" ||
        (template_name != "page" && (page.pagination_enabled == true || (page.paginate || 0) > 0)))
  end

  # Only `render_page` passes `warn: true`. Every other caller is a lookup
  # (worker sizing, incremental selection, cache fingerprints) and several
  # run before the render, which clears `build_warnings` first, so a warning
  # logged there would be printed a second time by the render itself.
  private def determine_template(
    page : Models::Page, templates : Hash(String, String), site : Models::Site, warn : Bool = false,
    trace : Array(TemplateCandidate)? = nil, template_source : String? = nil,
  ) : String
    if custom = page.template
      return custom if template_candidate?(custom, "template", templates, trace, template_source)
      msg = "Custom template '#{custom}' not found for #{page.path}. Falling back to default."
      if warn && !page.build_warnings.includes?(msg)
        Logger.warn "#{msg}"
        page.build_warnings << msg
      end
    end

    if page.is_a?(Models::Section)
      return "section" if template_candidate?("section", "section", templates, trace)
    end

    # A one-level page bundle can also have an empty section; only home?
    # identifies the site or language homepage.
    if page.home? && template_candidate?("index", "homepage", templates, trace)
      return "index"
    end

    unless page.is_a?(Models::Section)
      if (section = site.section_for(page.section, page.language)) && (name = section.page_template)
        source = File.join("content", section.path) if trace
        return name if template_candidate?(name, "page_template", templates, trace, source)
      end
    end

    template_candidate?("page", "fallback", templates, trace) if trace
    "page"
  end

  private def template_candidate?(
    name : String, reason : String, templates : Hash(String, String), trace : Array(TemplateCandidate)?,
    source : String? = nil,
  ) : Bool
    available = templates.has_key?(name)
    if trace
      path = @template_paths[name]? || File.join("templates", "#{name}.html")
      trace << TemplateCandidate.new(name, reason, path, available, source)
    end
    available
  end

  # Hugo-style `{{< name >}}` shortcodes aren't a Hwaro syntax — they'd
  # otherwise reach Markdown unchanged and ship as HTML-escaped literals
  # (`{{&lt; alert &gt;}}`) in the rendered page. The conversion depends on
  # whether the shortcode wraps a body: self-closing Hugo shortcodes
  # (`{{< youtube id="v" >}}`) map to the direct-call form `{{ youtube(id="v") }}`,
  # while paired ones (`{{< alert >}}…{{< /alert >}}`) map to the block form
  # `{% alert(…) %}…{% end %}`. Emitting `{% youtube(…) %}` for a self-closing
  # shortcode produces an unclosed block tag that still ships as literal text,
  # so the warning must show both forms. Warn once per page and list the
  # distinct shortcode names so the message is actionable in a `hwaro build`
  # log even with hundreds of pages.
  HUGO_SHORTCODE_RE = /\{\{<\s*\/?\s*([a-zA-Z_][\w\-]*)/

  private def warn_hugo_shortcode_syntax(raw : String, path : String) : Nil
    names = Set(String).new
    # Only `{{<` OUTSIDE fenced code blocks and inline code spans reaches
    # Markdown as live (escaped) text — fenced examples are the documented
    # way to SHOW Hugo syntax and must not warn. Reuse the same
    # FenceTracker + inline-code masking the shortcode pre-filter uses
    # (content_may_contain_shortcodes?) so the two can't disagree about
    # what is fenced.
    tracker = Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)
    raw.each_line(chomp: false) do |line|
      next if tracker.fence_line?(line)
      next unless line.includes?("{{<")
      scan_line = line.includes?('`') ? mask_inline_code(line)[0] : line
      scan_line.scan(HUGO_SHORTCODE_RE) { |m| names << m[1] }
    end
    return if names.empty?
    sorted = names.to_a.sort
    Logger.warn "Hugo-style shortcode syntax `{{< … >}}` is not supported and will render as literal text in #{path}. " \
                "Found: #{sorted.join(", ")}. Convert to Hwaro's Crinja syntax — self-closing: " \
                "`{{< name arg=\"v\" >}}` → `{{ name(arg=\"v\") }}`; with a body: " \
                "`{{< name arg=\"v\" >}}body{{< /name >}}` → `{% name(arg=\"v\") %}body{% end %}` (named closer `{% endname %}` recommended)."
  end
end
