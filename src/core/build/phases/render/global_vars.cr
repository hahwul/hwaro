# Render phase — site-wide template variables.
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  # Public accessor so callers that render many pages through one Builder
  # (e.g. taxonomy generation) can compute the shared, site-wide template vars
  # ONCE and thread them into apply_template, instead of rebuilding the whole
  # set — iterating every page/section and re-hashing static assets — per page.
  # The Render phase's global template vars when this builder already computed
  # them (also reused by the Write phase's 404 page), otherwise built fresh.
  # NOTE: the render-phase vars honor the run's cache_busting option, which
  # the old fresh-Builder taxonomy path silently ignored (always true) —
  # taxonomy pages now match the rest of the build under --no-cache-busting.
  def render_global_vars_or_build(site : Models::Site, templates : Hash(String, String)? = nil) : Hash(String, Crinja::Value)
    if vars = @render_global_vars
      # Callers outside the analyzed template set can read any variable.
      return vars if templates && templates.same?(@templates)
      if @page_collections.indexed?
        if lookup = vars["__pages_by_path__"].raw.as?(Models::PageIndex::Values)
          return vars.merge({"__pages_by_path__" => Crinja::Value.new(lookup.dictionary)})
        end
        return vars
      end
      return global_template_vars(site, @render_cache_busting)
    end
    global_template_vars(site)
  end

  def global_template_vars(site : Models::Site, cache_busting : Bool = true) : Hash(String, Crinja::Value)
    build_global_vars(site, cache_busting)
  end

  # Content-relative bundle asset (a `page.assets` entry) → the root-relative
  # URL Write#process_assets copies it to, next to its page. `get_url(path=
  # asset)` resolves through this: the content path itself is only published
  # under a `[content.files]` allowlist, and a `slug`/`path`/language prefix
  # moves the page (and its assets) away from it. A translated bundle shares
  # its files; the default-language copy wins.
  private def bundle_asset_urls(site : Models::Site) : Hash(String, String)
    urls = {} of String => String
    {site.pages, site.sections}.each do |list|
      list.each do |p|
        next if p.assets.empty? || p.output_suppressed
        base = p.url.ends_with?('/') ? p.url : "#{p.url}/"
        bundle = "#{File.dirname(p.path)}/"
        p.assets.each do |asset|
          next if p.language && urls.has_key?(asset)
          urls[asset] = "#{base}#{Utils::PathUtils.nfc(asset.lchop(bundle))}"
        end
      end
    end
    urls
  end

  private def build_render_globals(site : Models::Site, cache_busting : Bool) : Hash(String, Crinja::Value)
    @render_cache_busting = cache_busting
    build_global_vars(site, cache_busting, collections: @page_collections, compact_index: @compact_page_index)
  end

  private def build_global_vars(site : Models::Site, cache_busting : Bool = true, *, collections : Builder::PageCollections = :indexed, compact_index : Bool = false) : Hash(String, Crinja::Value)
    config = site.config
    vars = {} of String => Crinja::Value

    # Hidden variables for get_page/get_section/get_taxonomy functions
    # These are prefixed with __ to indicate they're internal
    default_lang = config.default_language
    # Build section and taxonomy lists independently below. Neither needs
    # a second, site-wide index when the templates do not consult it.
    pages = collections.local? ? [] of Models::Page : site.pages
    values = Array(Crinja::Value).new(pages.size)
    unlisted = false
    pages.each do |page|
      values << cached_page_crinja_value(page, default_lang)
      unlisted ||= page.unlisted
    end
    # get_page can see unlisted pages. Normally the lookup and site.pages
    # share one array of existing page values, including their order.
    all_pages_array = if unlisted
                        listed = [] of Crinja::Value
                        pages.each_with_index { |page, i| listed << values[i] unless page.unlisted }
                        listed
                      else
                        values
                      end
    pages_by_path = if collections.indexed?
                      Models::PageIndex::Values.new(page_index_for(site), values)
                    end
    vars["__all_pages__"] = Crinja::Value.new(all_pages_array)
    targets = @lookup_only_targets if compact_index && collections.local?
    vars["__pages_by_path__"] = if targets
                                  index = page_index_for(site)
                                  # Keep only stable targets between edits. A computed path
                                  # can visit a different page on every single keystroke.
                                  targets.each do |target|
                                    index.resolve(target).try { |i| cached_page_crinja_value(site.pages[i], default_lang) }
                                  end
                                  lookup = Models::PageIndex::Lookup.new(index, site.pages) do |p|
                                    cached_page_crinja_value(p, default_lang, store: false)
                                  end
                                  Crinja::Value.new(lookup)
                                elsif compact_index && pages_by_path
                                  Crinja::Value.new(pages_by_path)
                                else
                                  Crinja::Value.new(pages_by_path.try(&.dictionary) || Crinja::Dictionary.new)
                                end
    vars["__bundle_asset_urls__"] = Crinja::Value.new(bundle_asset_urls(site).transform_values { |url| Crinja::Value.new(url) })

    all_sections_array = Array(Crinja::Value).new(site.sections.size)
    sections_by_key = Crinja::Dictionary.new
    sections_by_key_by_lang = {} of String => Crinja::Dictionary

    # `Section#pages` is the model property and is *not* populated by the
    # build pipeline — it stays `[]`. The live page list lives in
    # `site.pages_for_section(name, language)`. Compute the page array
    # once per section so get_section and section templates agree.
    # Keep each dictionary for the second pass that links its children.
    section_data_by_path = Hash(String, Crinja::Dictionary).new(initial_capacity: site.sections.size)

    site.sections.each do |s|
      # Reuse the sorted-per-sort_by cached list so `get_section(...).pages`
      # returns the same order as `section.pages` inside section templates —
      # the raw `pages_for_section` list is discovery-ordered, which made a
      # homepage "featured" loop disagree with the section listing.
      section_pages = collections.local? ? [] of Crinja::Value : cached_section_pages_crinja(s.section, s.language, site)
      hash = {
        Crinja::Value.new("path")               => Crinja::Value.new(s.path),
        Crinja::Value.new("name")               => Crinja::Value.new(s.section),
        Crinja::Value.new("top_level")          => Crinja::Value.new(!s.section.includes?("/")),
        Crinja::Value.new("title")              => Crinja::Value.new(s.title),
        Crinja::Value.new("description")        => Crinja::Value.new(s.description || ""),
        Crinja::Value.new("url")                => Crinja::Value.new(s.url),
        Crinja::Value.new("date")               => Crinja::Value.new(s.date.try(&.to_s("%Y-%m-%d")) || ""),
        Crinja::Value.new("draft")              => Crinja::Value.new(s.draft),
        Crinja::Value.new("is_index")           => Crinja::Value.new(s.is_index),
        Crinja::Value.new("language")           => Crinja::Value.new(s.language || default_lang),
        Crinja::Value.new("weight")             => Crinja::Value.new(s.weight),
        Crinja::Value.new("transparent")        => Crinja::Value.new(s.transparent),
        Crinja::Value.new("sort_by")            => Crinja::Value.new(s.sort_by || ""),
        Crinja::Value.new("reverse")            => Crinja::Value.new(s.reverse || false),
        Crinja::Value.new("paginate")           => Crinja::Value.new(s.paginate || 0),
        Crinja::Value.new("pagination_enabled") => Crinja::Value.new(s.pagination_enabled),
        Crinja::Value.new("pages")              => Crinja::Value.new(section_pages),
        Crinja::Value.new("pages_count")        => Crinja::Value.new(section_pages.size),
        Crinja::Value.new("assets")             => Crinja::Value.new(s.assets.map { |a| Crinja::Value.new(a) }),
        Crinja::Value.new("subsections")        => Crinja::Value.new([] of Crinja::Value),
      }
      hash[Crinja::Value.new("version")] = Content::Versions.page_version_value(s, config) if config.versions.enabled?
      s.translation_key.try { |key| hash[Crinja::Value.new("translation_key")] = Crinja::Value.new(key) }
      section_val = Crinja::Value.new(hash)
      section_data_by_path[s.path] = hash
      all_sections_array << section_val

      # Build O(1) lookup map for get_section() — match by path, name, and URL
      sections_by_key.put_if_absent(Crinja::Value.new(s.path), section_val)
      sections_by_key.put_if_absent(Crinja::Value.new(s.section), section_val) unless s.section.empty?
      sections_by_key.put_if_absent(Crinja::Value.new(s.url), section_val)

      language = s.language || default_lang
      language_map = sections_by_key_by_lang[language] ||= Crinja::Dictionary.new
      language_map.put_if_absent(Crinja::Value.new(s.path), section_val)
      language_map.put_if_absent(Crinja::Value.new(s.section), section_val) unless s.section.empty?
      language_map.put_if_absent(Crinja::Value.new(s.url), section_val)
    end

    # Second pass: link each section's `subsections` to its children so
    # `get_section("posts").subsections` returns the same data shape as
    # the parent. Iterates `site.sections` (not `site.pages`) because
    # only Section objects carry the `subsections` chain.
    site.sections.each do |s|
      next if s.subsections.empty?
      # The root `_index.md` (name "") links the top-level sections so the
      # homepage's own `section.subsections` lists them, but its entry here
      # also reports `top_level = true`: a recursive nav over the top-level
      # entries of `site.sections` would render the whole tree twice under
      # it. Global section data keeps the root without subsections.
      next if s.section.empty?
      data = section_data_by_path[s.path]?
      next unless data
      subs_array = data["subsections"].raw.as(Array)
      # Same weight-then-path order as the page's own `section.subsections`.
      s.subsections.sort { |a, b| compare_sections_by_weight(a, b) }.each do |child|
        if child_data = section_data_by_path[child.path]?
          subs_array << Crinja::Value.new(child_data)
        end
      end
    end

    vars["__all_sections__"] = Crinja::Value.new(all_sections_array)
    add_nfc_keys(sections_by_key)
    vars["__sections_by_key__"] = Crinja::Value.new(sections_by_key)
    sections_by_language = {} of String => Crinja::Value
    sections_by_key_by_lang.each do |language, sections|
      add_nfc_keys(sections)
      sections_by_language[language] = Crinja::Value.new(sections)
    end
    vars["__sections_by_key_by_lang__"] = Crinja::Value.new(sections_by_language)

    # Build taxonomies hash for get_taxonomy function. Term slugs are
    # disambiguated with the SAME helper the taxonomy generator uses, so a
    # collision (e.g. "C++"/"C#" → "c") yields unique slugs that match the
    # written term-page paths. __taxonomy_slugs__ exposes the term→slug map so
    # get_taxonomy_url() can resolve a single term without recomputing the map.
    multilingual = config.multilingual?
    taxonomies_hash = {} of String => Crinja::Value
    taxonomy_slugs = {} of String => Crinja::Value
    # {language => {taxonomy => {term => slug}}} for the LANGUAGE-PREFIXED term
    # pages (`/ko/tags/foo/`) the taxonomy generator writes for every non-default
    # language that enables the taxonomy. Without this, `get_taxonomy_url` on a
    # Korean page emitted the root `/tags/foo/` — which for a term that appears
    # only in Korean content was never written at all (a hard 404 on the built-in
    # blog scaffold's tag pills), and for a shared term pointed readers at the
    # English listing. Only populated for languages that actually enable the
    # taxonomy, so the lookup can never invent a page the generator skipped.
    taxonomy_lang_slugs = {} of String => Crinja::Value
    lang_taxonomy_names = {} of String => Array(String)
    if multilingual
      config.languages.each do |code, lang_cfg|
        next if code == default_lang
        next if lang_cfg.taxonomies.empty?
        lang_taxonomy_names[code] = lang_cfg.taxonomies
      end
    end
    # Accumulated as plain hashes and converted to Crinja::Value once at the end —
    # round-tripping through Crinja::Value per insert would re-wrap the inner hash
    # each time and keep only the last term.
    lang_slug_maps = {} of String => Hash(String, Hash(String, String))
    # A collision loser is never written and the generator keeps it off its
    # term page (Taxonomies.build_taxonomy_index): get_taxonomy must not
    # count it. Read here, not pruned from site.taxonomies, because every
    # serve pass re-claims the winners before building these vars.
    suppressed = site.pages.any?(&.output_suppressed)
    # A root term's `_index.md` adds its title/description to the term object.
    # (Content::Taxonomies.match_term_metadata), by term page URL.
    term_meta = site.sections.select(&.term_metadata).index_by(&.url)
    site.taxonomies.each do |name, terms|
      if suppressed
        terms = terms.transform_values(&.reject(&.output_suppressed)).reject! { |_, term_pages| term_pages.empty? }
      end
      # Disambiguate over the SAME term set the taxonomy generator uses to write
      # pages — build_taxonomy_index counts only non-draft, non-generated pages.
      # Under `--drafts`, the render-phase site.taxonomies (rebuild_taxonomies)
      # also carries draft-only terms; including them here would let a draft term
      # steal a base slug and shift a published term to a `-N` slug the generator
      # never wrote, breaking its get_taxonomy link. Normal builds are already
      # draft-free, so this filter is a no-op there.
      #
      # …and per output space, like the generator: the root map covers the
      # terms with a page in the root's language (every page on a
      # single-language site), each language map only that language's terms —
      # a term of another language never reserves a slug here.
      written_terms = ->(language : String?) do
        terms.compact_map do |term, term_pages|
          term if term_pages.any? do |p|
                    !p.draft && !p.generated && (language.nil? || (p.language || default_lang) == language)
                  end
        end
      end
      slug_map = Utils::TextUtils.disambiguated_slugs(written_terms.call(multilingual ? default_lang : nil))
      lang_slug_map_cache = {} of String => Hash(String, String)
      term_slug_values = {} of String => Crinja::Value
      # Term order matches the taxonomy's `terms_sort_by` as the ROOT index
      # page applies it: "name" = alphabetical (also the default for
      # unconfigured taxonomy names), "count" = page count descending,
      # name-ascending tiebreak. Counts here are site-wide (all languages);
      # every index page (the root one included, on a multilingual site)
      # sorts by its own language-filtered counts and may order differently
      # — get_taxonomy is a site-wide view (documented in functions.md).
      tax_cfg = config.taxonomies.find { |t| t.name == name }
      sorted_term_names = Utils::SortUtils.sort_term_names(terms.keys, tax_cfg.try(&.terms_sort_by) == "count") { |term| terms[term].size }
      terms_array = sorted_term_names.map do |term|
        term_pages = terms[term]
        # Global callers outside the template snapshot always get every
        # page. Slugs and counts are computed from the model in either case.
        term_pages_array = if collections.local? && !@templates_read_taxonomy_pages
                             [] of Crinja::Value
                           else
                             term_pages.map { |tp| cached_page_crinja_value(tp, default_lang) }
                           end
        # A ROOT term page (what get_taxonomy_url targets) is written only when
        # the term has a non-draft page in the default language; on a
        # multilingual site a term that exists only in a non-default language
        # gets no root page, so exposing its disambiguated `-N` slug would point
        # at a 404. Only publish disambiguated slugs for terms with a root page;
        # others fall back to safe_slugify (the pre-centralization behavior).
        has_root = term_pages.any? do |p|
          next false if p.draft || p.generated
          !multilingual || (p.language || default_lang) == default_lang
        end
        slug = (has_root ? slug_map[term]? : nil) || Utils::TextUtils.safe_slugify(term)
        term_slug_values[term] = Crinja::Value.new(slug) if has_root

        # Record the term under every non-default language that (a) enables this
        # taxonomy and (b) has a publishable page carrying the term — exactly the
        # two conditions under which generate_taxonomies_for_language writes
        # `/<lang>/<taxonomy>/<slug>/`. The generator disambiguates over the same
        # term set, so `slug_map[term]` is the slug it used.
        unless lang_taxonomy_names.empty?
          lang_taxonomy_names.each do |code, names|
            next unless names.includes?(name)
            next unless term_pages.any? do |p|
                          !p.draft && !p.generated && (p.language || default_lang) == code
                        end
            per_lang = lang_slug_maps[code] ||= {} of String => Hash(String, String)
            tax_map = per_lang[name] ||= {} of String => String
            lang_slugs = lang_slug_map_cache[code] ||= Utils::TextUtils.disambiguated_slugs(written_terms.call(code))
            tax_map[term] = lang_slugs[term]? || slug
          end
        end
        term_obj = {
          Crinja::Value.new("name")  => Crinja::Value.new(term),
          Crinja::Value.new("slug")  => Crinja::Value.new(slug),
          Crinja::Value.new("pages") => Crinja::Value.new(term_pages_array),
          Crinja::Value.new("count") => Crinja::Value.new(term_pages.size),
        }
        if has_root && !term_meta.empty? && (meta = term_meta["/#{name}/#{slug}/"]?)
          term_obj[Crinja::Value.new("title")] = Crinja::Value.new(meta.untitled? ? term : meta.title)
          term_obj[Crinja::Value.new("description")] = Crinja::Value.new(meta.description || "")
        end
        Crinja::Value.new(term_obj)
      end
      taxonomies_hash[name] = Crinja::Value.new({
        Crinja::Value.new("name")  => Crinja::Value.new(name),
        Crinja::Value.new("items") => Crinja::Value.new(terms_array),
      })
      taxonomy_slugs[name] = Crinja::Value.new(term_slug_values)
    end
    lang_slug_maps.each do |code, per_lang|
      tax_values = {} of String => Crinja::Value
      per_lang.each do |tax_name, term_slugs|
        term_values = {} of String => Crinja::Value
        term_slugs.each { |term, s| term_values[term] = Crinja::Value.new(s) }
        tax_values[tax_name] = Crinja::Value.new(term_values)
      end
      taxonomy_lang_slugs[code] = Crinja::Value.new(tax_values)
    end
    vars["__taxonomies__"] = Crinja::Value.new(taxonomies_hash)
    vars["__taxonomy_slugs__"] = Crinja::Value.new(taxonomy_slugs)
    vars["__taxonomy_lang_slugs__"] = Crinja::Value.new(taxonomy_lang_slugs)

    # Menus: config [[menus.*]]-declared entries + front-matter menus/menu
    # registrations, resolved into one tree per language. `__menus__` backs
    # `get_menu()` (template.cr), which picks the CURRENT page's language
    # with a default-language fallback; `site.menus` below is always the
    # default language's set (site_obj has no per-page language context).
    menus_by_lang = Content::Menus.build(config, site.pages, site.sections)
    menus_crinja = {} of String => Crinja::Value
    menus_by_lang.each do |lang, menus|
      lang_hash = {} of String => Crinja::Value
      menus.each do |menu_name, entries|
        lang_hash[menu_name] = Crinja::Value.new(entries.map { |e| menu_entry_to_crinja(e, config, pages_by_path) })
      end
      menus_crinja[lang] = Crinja::Value.new(lang_hash)
    end
    vars["__menus__"] = Crinja::Value.new(menus_crinja)

    # Per-version menu sets ({version name => {lang => menus}}) for pages
    # inside a `[[versions.list]]` directory — get_menu picks the set named
    # by `page_version`. Only built on versioned sites.
    if config.versions.enabled?
      menus_by_version = {} of String => Crinja::Value
      config.versions.list.each do |version|
        per_lang = {} of String => Crinja::Value
        Content::Menus.build(config, site.pages, site.sections, version).each do |lang, menus|
          lang_hash = {} of String => Crinja::Value
          menus.each do |menu_name, entries|
            lang_hash[menu_name] = Crinja::Value.new(entries.map { |e| menu_entry_to_crinja(e, config, pages_by_path) })
          end
          per_lang[lang] = Crinja::Value.new(lang_hash)
        end
        menus_by_version[version.name] = Crinja::Value.new(per_lang)
      end
      vars["__menus_v__"] = Crinja::Value.new(menus_by_version)
    end

    # Site object with full data
    site_obj = {
      "title"       => Crinja::Value.new(config.title),
      "description" => Crinja::Value.new(config.description || ""),
      "base_url"    => Crinja::Value.new(config.base_url),
      "pages"       => targets ? Crinja::Value.new(Models::PageIndex::Count.new(site.pages.count { |p| !p.unlisted })) : Crinja::Value.new(all_pages_array),
      "sections"    => Crinja::Value.new(all_sections_array),
      "taxonomies"  => Crinja::Value.new(taxonomies_hash),
      "data"        => Crinja::Value.new(site.data),
      "authors"     => Crinja::Value.new(site.authors),
      "menus"       => menus_crinja[default_lang]? || Crinja::Value.new({} of String => Crinja::Value),
    }
    vars["site"] = Crinja::Value.new(site_obj)

    # Site-wide constant variables — computed once, shared across all pages
    # (These were previously recomputed in build_template_variables for every page)
    vars["site_title"] = Crinja::Value.new(config.title)
    vars["site_description"] = Crinja::Value.new(config.description || "")
    vars["base_url"] = Crinja::Value.new(config.base_url)

    # Cache busting (content hash of local CSS/JS files)
    cache_bust = cache_busting ? compute_cache_bust(config) : ""
    sri_root = sri_root(config)

    # Tag snippets hwaro builds are HTML: safe under `[templates] autoescape`.
    ae = config.templates.autoescape

    # Highlight tags
    highlight_css = config.highlight.css_tag(cache_bust, sri_root, config.base_path)
    highlight_js = config.highlight.js_tag(cache_bust, sri_root, config.base_path)
    highlight_tags = highlight_js.empty? ? highlight_css : "#{highlight_css}\n#{highlight_js}"
    vars["highlight_css"] = Utils::CrinjaUtils.html_value(highlight_css, ae)
    vars["highlight_js"] = Utils::CrinjaUtils.html_value(highlight_js, ae)
    vars["highlight_tags"] = Utils::CrinjaUtils.html_value(highlight_tags, ae)

    # `use_cdn = false` emits <script src="/assets/js/highlight.min.js"> (+ css),
    # but Hwaro doesn't ship those files — if the user hasn't placed them under
    # static/assets/ the references 404 and highlighting silently breaks. Warn
    # once per build (build_global_vars runs once) so it isn't a silent footgun.
    warn_missing_local_highlight_assets(config)

    # Math (KaTeX/MathJax) and Mermaid renderer scripts. When `math = true`
    # or `mermaid = true` is set in config, the markdown processor emits the
    # right wrapper markup but without these script tags the browser sees
    # only literal TeX / DOT source. Templates can pull them in via
    # `{{ math_tags }}` and `{{ mermaid_tags }}`; the default header partials
    # include them so the feature flags work out of the box.
    vars["math_tags"] = Utils::CrinjaUtils.html_value(config.markdown.math_tags(config.csp.enabled), ae)
    vars["mermaid_tags"] = Utils::CrinjaUtils.html_value(config.markdown.mermaid_tags, ae)

    # PWA wiring. `[pwa] enabled = true` writes manifest.json + sw.js into
    # the output, but neither does anything until a page links the manifest
    # and registers the service worker. `{{ pwa_tags }}` carries both (plus
    # a theme-color meta); it resolves to "" while [pwa] is disabled, so
    # headers can include it unconditionally — same contract as math_tags.
    vars["pwa_tags"] = Utils::CrinjaUtils.html_value(pwa_tags(config), ae)

    # Built-in search UI (`[search] ui = true`): "" while off. The tags
    # carry per-language i18n strings, so a multilingual site keeps one
    # string per language and each page picks its own (template_variables).
    search_tags = Content::SearchUi.tags_by_language(config, @i18n_translations, cache_busting, sri_root)
    vars["search_tags"] = Utils::CrinjaUtils.html_value(search_tags[config.default_language]? || "", ae)
    if search_tags.size > 1
      vars["__search_tags__"] = Crinja::Value.new(search_tags.transform_values { |tags| Utils::CrinjaUtils.html_value(tags, ae) })
    end

    # Auto includes
    css = config.auto_includes.css_tags(config.base_url, cache_bust, sri_root, config.static)
    js = config.auto_includes.js_tags(config.base_url, cache_bust, sri_root, config.static)
    vars["auto_includes_css"] = Utils::CrinjaUtils.html_value(css, ae)
    vars["auto_includes_js"] = Utils::CrinjaUtils.html_value(js, ae)
    vars["auto_includes"] = Utils::CrinjaUtils.html_value(Models.join_tags(css, js), ae)

    # JSON-LD: site-wide WebSite and Organization schemas
    vars["jsonld_website"] = Utils::CrinjaUtils.html_value(Content::Seo::JsonLd.website(config), ae)
    vars["jsonld_organization"] = Utils::CrinjaUtils.html_value(Content::Seo::JsonLd.organization(config, config.og.default_image), ae)

    # Time-related variables (fixed per build, not per page)
    now = Time.local
    vars["current_year"] = Crinja::Value.new(now.year)
    vars["current_date"] = Crinja::Value.new(now.to_s("%Y-%m-%d"))
    vars["current_datetime"] = Crinja::Value.new(now.to_s("%Y-%m-%d %H:%M:%S"))

    # i18n translations (available to {{ "key" | t }} filter)
    unless @i18n_translations.empty?
      i18n_hash = {} of Crinja::Value => Crinja::Value
      @i18n_translations.each do |lang, entries|
        entries_hash = {} of Crinja::Value => Crinja::Value
        entries.each do |key, value|
          entries_hash[Crinja::Value.new(key)] = Crinja::Value.new(value)
        end
        i18n_hash[Crinja::Value.new(lang)] = Crinja::Value.new(entries_hash)
      end
      vars["_i18n_translations"] = Crinja::Value.new(i18n_hash)
    end
    vars["_i18n_default_language"] = Crinja::Value.new(config.default_language)

    vars
  end

  # `get_page`/`get_section` look a non-ASCII path up NFC-folded, as `@/`
  # links resolve (InternalLinkResolver.page_for): macOS and zip hand out
  # decomposed (NFD) file names while templates are typed precomposed, so
  # `get_page(path="posts/café.md")` missed a decomposed `café.md`. Index the
  # folded spelling of every key too; an exact key keeps its entry.
  private def add_nfc_keys(map : Crinja::Dictionary) : Nil
    # Defer insertion until iteration finishes. ASCII-only sites need
    # no snapshot, and exact keys still win over normalized aliases.
    aliases = [] of {String, Crinja::Value}
    map.each do |name, value|
      key = name.raw.as(String)
      next if key.ascii_only?
      folded = key.unicode_normalize(:nfc)
      aliases << {folded, value} unless folded == key
    end
    aliases.each { |key, value| map.put_if_absent(Crinja::Value.new(key), value) }
  end

  # Converts a resolved menu `Entry` (see `Content::Menus`) to the Crinja
  # hash templates iterate over: `{name, url, href, identifier, weight,
  # external, children, page}`. `href` is `with_base_path(url)` for internal
  # entries (so links work under a subpath deploy) and the untouched `url`
  # for external ones; `url` itself stays bare and root-relative so it's
  # directly comparable to `page.url` (see the `active_path` filter).
  # `page` resolves the entry's registering page/section via the SAME
  # `__pages_by_path__` map `get_page`/internal-link-resolution use — a
  # section's `_index.md` isn't in that map (it's page-only), so a menu
  # entry registered on a section resolves `page` to `nil`.
  private def menu_entry_to_crinja(entry : Content::Menus::Entry, config : Models::Config, pages_by_path : Models::PageIndex::Values?) : Crinja::Value
    page_value = entry.page_path.try { |pp| pages_by_path.try(&.[pp]?) }
    Crinja::Value.new({
      "name"       => Crinja::Value.new(entry.name),
      "url"        => Crinja::Value.new(entry.url),
      "href"       => Crinja::Value.new(entry.external ? entry.url : config.with_base_path(entry.url)),
      "identifier" => Crinja::Value.new(entry.identifier),
      "weight"     => Crinja::Value.new(entry.weight),
      "external"   => Crinja::Value.new(entry.external),
      "children"   => Crinja::Value.new(entry.children.map { |c| menu_entry_to_crinja(c, config, pages_by_path) }),
      "page"       => page_value || Crinja::Value.new(nil),
    })
  end
end
