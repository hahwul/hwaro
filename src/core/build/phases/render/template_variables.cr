# Render phase — per-page template variables.
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  private def neighbor_value(page : Models::Page?, default_lang : String, link_only : Bool = false) : Crinja::Value
    return Crinja::Value.new(nil) unless page
    if link_only && @page_collections.local?
      return Crinja::Value.new({
        Crinja::Value.new("title") => Crinja::Value.new(page.title),
        Crinja::Value.new("url")   => Crinja::Value.new(page.url),
      })
    end
    cached_page_crinja_value(page, default_lang, store: !@page_collections.local?)
  end

  # With no list to supply an existing page dictionary, build the fields
  # needed by a local navigation template directly. The first six are also
  # used by the flat bindings, even when the layout never reads page.date
  # etc. A field outside this subset uses the full listing conversion.
  private def local_navigation_page(fields : Array(String), links_only : Bool, page : Models::Page,
                                    default_lang : String, permalink : String) : Crinja::Dictionary?
    tags, authors, taxonomies = page_terms_crinja(page)
    object = Crinja::Dictionary.new(initial_capacity: fields.size + 6)
    object[Crinja::Value.new("date")] = Crinja::Value.new(page.date.try(&.to_s("%Y-%m-%d")) || "")
    object[Crinja::Value.new("tags")] = tags
    object[Crinja::Value.new("authors")] = authors
    object[Crinja::Value.new("translations")] = page_translations_crinja(page)
    object[Crinja::Value.new("assets")] = Crinja::Value.new(page.assets.map { |a| Crinja::Value.new(a) })
    object[Crinja::Value.new("summary")] = summary_crinja(page, template_autoescape?)
    fields.each do |field|
      value = case field
              when "date", "tags", "authors", "translations", "assets", "summary"
                next
              when "title"             then Crinja::Value.new(page.title)
              when "description"       then Crinja::Value.new(page.description || "")
              when "path"              then Crinja::Value.new(page.path)
              when "url"               then Crinja::Value.new(page.url)
              when "language"          then Crinja::Value.new(page.language || default_lang)
              when "section"           then Crinja::Value.new(page.section)
              when "image"             then Crinja::Value.new(page.image || "")
              when "weight"            then Crinja::Value.new(page.weight)
              when "word_count"        then Crinja::Value.new(page.word_count)
              when "reading_time"      then Crinja::Value.new(page.reading_time)
              when "summary_truncated" then Crinja::Value.new(page.summary_truncated)
              when "extra"             then page_extra_crinja(page)
              when "taxonomies"        then taxonomies
              when "permalink"         then Crinja::Value.new(permalink)
              when "lower"             then neighbor_value(page.lower, default_lang, links_only)
              when "higher"            then neighbor_value(page.higher, default_lang, links_only)
              else                          return
              end
      object[Crinja::Value.new(field)] = value
    end
    object
  end

  # A direct reader cannot iterate or serialize the current page. Copy
  # only the fields in its template closure, preserving absent keys. The
  # neighbors retain the complete listing shape unless only used as links.
  private def navigation_page_object(fields : Array(String), links_only : Bool, page : Models::Page, default_lang : String,
                                     cached_raw : Crinja::Dictionary, permalink : String) : Crinja::Dictionary
    object = Crinja::Dictionary.new(initial_capacity: fields.size)
    fields.each do |field|
      value = case field
              when "permalink" then Crinja::Value.new(permalink)
              when "lower"     then neighbor_value(page.lower, default_lang, links_only)
              when "higher"    then neighbor_value(page.higher, default_lang, links_only)
              else                  cached_raw[field]?
              end
      object[Crinja::Value.new(field)] = value if value
    end
    object
  end

  private def full_page_object(page : Models::Page, config : Models::Config, cached_raw : Crinja::Dictionary,
                               effective_url : String, permalink : String) : Crinja::Dictionary
    default_lang = config.default_language

    # Build ancestors array (cached per section+language — MEMBER pages in
    # the same section AND language share ancestors). The language is part of
    # the key because a multilingual section has per-language ancestors;
    # omitting it served whichever language rendered first to every language
    # (mirrors the section_pages cache key). Section-index pages bypass the
    # cache entirely: their ancestors EXCLUDE themselves (transform.cr) while
    # member pages' ancestors include the section, so sharing the key let the
    # first writer poison the other kind — a section listing itself in its
    # own breadcrumb, or members losing their parent. Each section renders
    # once, so building directly costs nothing.
    ancestors_cache_key = {page.section, page.language}
    ancestors_array = if page.is_a?(Models::Section)
                        build_ancestors_crinja(page)
                      elsif @crinja_caches_frozen
                        if cached = @ancestors_crinja_cache[ancestors_cache_key]?
                          @cache_manager.record_hit("ancestors_crinja")
                          cached
                        else
                          @cache_manager.record_miss("ancestors_crinja")
                          build_ancestors_crinja(page)
                        end
                      else
                        @crinja_cache_mutex.synchronize do
                          if cached = @ancestors_crinja_cache[ancestors_cache_key]?
                            @cache_manager.record_hit("ancestors_crinja")
                            next cached.as(Array(Crinja::Value))
                          end
                          @cache_manager.record_miss("ancestors_crinja")
                          arr = build_ancestors_crinja(page)
                          @ancestors_crinja_cache[ancestors_cache_key] = arr
                          arr
                        end
                      end

    # Page object with all properties
    page_obj = {
      Crinja::Value.new("path")         => Crinja::Value.new(page.path),
      Crinja::Value.new("title")        => Crinja::Value.new(page.title),
      Crinja::Value.new("description")  => Crinja::Value.new(page.description || ""),
      Crinja::Value.new("url")          => Crinja::Value.new(effective_url),
      Crinja::Value.new("section")      => Crinja::Value.new(page.section),
      Crinja::Value.new("date")         => cached_raw["date"],
      Crinja::Value.new("updated")      => cached_raw["updated"].as(Crinja::Value),
      Crinja::Value.new("image")        => Crinja::Value.new(page.image || ""),
      Crinja::Value.new("draft")        => Crinja::Value.new(page.draft),
      Crinja::Value.new("toc")          => Crinja::Value.new(page.toc),
      Crinja::Value.new("render")       => Crinja::Value.new(page.render),
      Crinja::Value.new("is_index")     => Crinja::Value.new(page.is_index),
      Crinja::Value.new("is_section")   => Crinja::Value.new(page.is_a?(Models::Section)),
      Crinja::Value.new("generated")    => Crinja::Value.new(page.generated),
      Crinja::Value.new("synthesized")  => Crinja::Value.new(page.synthesized?),
      Crinja::Value.new("in_sitemap")   => Crinja::Value.new(page.in_sitemap),
      Crinja::Value.new("language")     => Crinja::Value.new(page.language || default_lang),
      Crinja::Value.new("translations") => cached_raw["translations"],
      # New properties
      Crinja::Value.new("authors")           => cached_raw["authors"],
      Crinja::Value.new("tags")              => cached_raw["tags"],
      Crinja::Value.new("taxonomies")        => cached_raw["taxonomies"].as(Crinja::Value),
      Crinja::Value.new("assets")            => cached_raw["assets"],
      Crinja::Value.new("extra")             => cached_raw["extra"],
      Crinja::Value.new("summary")           => summary_crinja(page, config.templates.autoescape),
      Crinja::Value.new("summary_truncated") => Crinja::Value.new(page.summary_truncated),
      Crinja::Value.new("word_count")        => Crinja::Value.new(page.word_count),
      Crinja::Value.new("reading_time")      => Crinja::Value.new(page.reading_time),
      Crinja::Value.new("permalink")         => Crinja::Value.new(permalink),
      Crinja::Value.new("weight")            => Crinja::Value.new(page.weight),
      Crinja::Value.new("git")               => cached_raw["git"].as(Crinja::Value),
      Crinja::Value.new("source_url")        => cached_raw["source_url"].as(Crinja::Value),
      Crinja::Value.new("in_search_index")   => Crinja::Value.new(page.in_search_index),
      Crinja::Value.new("lower")             => neighbor_value(page.lower, default_lang),
      Crinja::Value.new("higher")            => neighbor_value(page.higher, default_lang),
      Crinja::Value.new("ancestors")         => Crinja::Value.new(ancestors_array),
      Crinja::Value.new("series")            => Crinja::Value.new(page.series || ""),
      Crinja::Value.new("series_index")      => Crinja::Value.new(page.series_index),
      Crinja::Value.new("series_pages")      => if page.series.nil? || page.series_index == 0
        # Mirror related_posts below: series-less pages (the default) must not
        # acquire the cache mutex just to hand back the same empty array. A
        # page left out of its series (series_index 0) reads no group either:
        # the shared list belongs to the members.
        Crinja::Value.new([] of Crinja::Value)
      elsif @crinja_caches_frozen
        if cached_series = series_group_key(page, default_lang).try { |k| @series_crinja_cache[k]? }
          @cache_manager.record_hit("series_crinja")
          cached_series
        else
          @cache_manager.record_miss("series_crinja")
          Crinja::Value.new(page.series_pages.map { |sp|
            cached_page_crinja_value(sp, default_lang)
          })
        end
      else
        @crinja_cache_mutex.synchronize do
          cached_series = series_group_key(page, default_lang).try { |k| @series_crinja_cache[k]? }
          if cached_series
            @cache_manager.record_hit("series_crinja")
            next cached_series
          end
          @cache_manager.record_miss("series_crinja")
          val = Crinja::Value.new(page.series_pages.map { |sp|
            cached_page_crinja_value(sp, default_lang)
          })
          series_group_key(page, default_lang).try { |k| @series_crinja_cache[k] = val }
          val
        end
      end,
      Crinja::Value.new("related_posts") => if page.related_posts.empty?
        # Mirror the early-return that `series_pages` does for series-less
        # pages. Sites without `[related]` enabled (the default) get an
        # empty list on every page, and acquiring the cache mutex 1000+
        # times to hand back the same empty array measurably hurts on big
        # builds.
        Crinja::Value.new([] of Crinja::Value)
      elsif @crinja_caches_frozen
        if cached = @related_posts_crinja_cache[page.path]?
          @cache_manager.record_hit("related_posts_crinja")
          cached
        else
          @cache_manager.record_miss("related_posts_crinja")
          Crinja::Value.new(page.related_posts.map { |rp|
            cached_page_crinja_value(rp, default_lang)
          })
        end
      else
        @crinja_cache_mutex.synchronize do
          if cached = @related_posts_crinja_cache[page.path]?
            @cache_manager.record_hit("related_posts_crinja")
            next cached
          end
          @cache_manager.record_miss("related_posts_crinja")
          val = Crinja::Value.new(page.related_posts.map { |rp|
            cached_page_crinja_value(rp, default_lang)
          })
          @related_posts_crinja_cache[page.path] = val
          val
        end
      end,
    }
    # Only with `[content] backlinks`, so templates of sites without it see
    # exactly the page object they always did.
    if config.backlinks
      page_obj[Crinja::Value.new("backlinks")] = Crinja::Value.new(page.backlinks.map { |bp| cached_page_crinja_value(bp, default_lang) })
    end
    if config.versions.enabled?
      page_obj[Crinja::Value.new("version")] = cached_raw["version"].as(Crinja::Value)
      page_obj[Crinja::Value.new("version_links")] = cached_raw["version_links"].as(Crinja::Value)
    end
    page_obj[Crinja::Value.new("unlisted")] = Crinja::Value.new(true) if page.unlisted
    cached_raw["translation_key"]?.try { |key| page_obj[Crinja::Value.new("translation_key")] = key.as(Crinja::Value) }
    page_obj
  end

  # Build template variables hash for Crinja
  private def build_template_variables(
    page : Models::Page,
    site : Models::Site,
    content : String,
    section_list : String,
    toc : String,
    toc_headers : Array(Models::TocHeader) = [] of Models::TocHeader,
    pagination : String = "",
    page_url_override : String? = nil,
    paginator : Content::Pagination::PaginatedPage? = nil,
    global_vars : Hash(String, Crinja::Value)? = nil,
    pagination_seo_links : String = "",
    features : Builder::TemplateVarFeatures? = nil,
    listing_env : Crinja? = nil,
  ) : Hash(String, Crinja::Value)
    config = site.config
    # Values hwaro renders to HTML are safe under `[templates] autoescape`.
    ae = config.templates.autoescape

    # The common page scope has 59 entries before metadata. A layout
    # reading only a few tags can still fit the 64-entry table. Unknown
    # closures keep the full set, including the structured SEO object.
    needs_seo = features.nil? || features.needs_seo
    needs_jsonld = features.nil? || features.needs_jsonld
    keys = features.try(&.metadata_keys)
    wide = keys ? keys.size > 5 : needs_seo
    vars = Hash(String, Crinja::Value).new(initial_capacity: wide ? 128 : 64)

    effective_url = page_url_override || page.url

    # Generate permalink only if not already set
    page.generate_permalink(config.base_url) unless page.permalink
    # A later pager (`/blog/page/2/`) is its own URL: its permalink follows
    # `page.url` (effective_url), not page 1's stored one.
    permalink = if effective_url == page.url
                  page.permalink || ""
                else
                  "#{config.base_url.rstrip('/')}#{Utils::PathUtils.root_relative(effective_url)}"
                end

    default_lang = config.default_language
    reuse_page = features && features.reuse_page_value && effective_url == page.url && ae == template_autoescape?
    if reuse_page && features && @page_collections.local? && (fields = features.navigation_fields)
      local_page = local_navigation_page(fields, features.neighbor_links_only, page, default_lang, permalink)
    end
    # Reuse cached Crinja values for dates and collections
    # Not for generated taxonomy pages: `/tags/x/` and `/ko/tags/x/` share
    # one path but not their term `_index.md` values (`extra`), and nothing
    # else reads them through the cache.
    # Without a site list, a value used only to render its own page should
    # die with this render. Reuse any entries already shared by a section.
    cached_raw = local_page || begin
      cached_page_val = if page.generated
                          build_page_crinja_value(page, default_lang)
                        else
                          cached_page_crinja_value(page, default_lang, store: !@page_collections.local?)
                        end
      cached_page_val.raw.as(Crinja::Dictionary)
    end
    date_crinja = cached_raw["date"].as(Crinja::Value)

    # Page variables (flat for convenience)
    vars["page_title"] = Crinja::Value.new(page.title)
    vars["page_description"] = Crinja::Value.new(page.description || config.description || "")
    vars["page_url"] = Crinja::Value.new(effective_url)
    vars["page_section"] = Crinja::Value.new(page.section)
    vars["page_date"] = date_crinja
    vars["page_image"] = Crinja::Value.new(page.image || config.og.default_image || "")
    # Source path, for resize_image's bundle-relative lookup (internal).
    vars["__page_path__"] = Crinja::Value.new(page.path)
    vars["taxonomy_name"] = Crinja::Value.new(page.taxonomy_name || "")
    vars["taxonomy_term"] = Crinja::Value.new(page.taxonomy_term || "")
    # A term page's authored `_index.md` body ("" without one); see
    # Content::Taxonomies.match_term_metadata.
    vars["term_content"] = Utils::CrinjaUtils.html_value(page.content, ae) if page.generated && page.taxonomy_term
    page_language = page.language || default_lang
    vars["page_language"] = Crinja::Value.new(page_language)

    # `lang_prefix` is `""` for the default language and `"/<code>"`
    # for every other configured language, so multilingual scaffold
    # templates can write links as `{{ base_url }}{{ lang_prefix }}/posts/`
    # and have them resolve correctly per locale (gh#524).
    lang_prefix = page_language != default_lang && config.multilingual? ? "/#{page_language}" : ""
    vars["lang_prefix"] = Crinja::Value.new(lang_prefix)

    # Versioned docs: `page_version` (the version NAME, read by get_menu to
    # pick the version-scoped menu set) and the global `versions` list,
    # whose root URLs carry this page's language prefix. Both exist only
    # when `[[versions.list]]` is configured.
    versions_enabled = config.versions.enabled?
    if versions_enabled
      vars["page_version"] = Crinja::Value.new(page.version.try(&.name))
      vars["versions"] = Content::Versions.versions_value(config, lang_prefix)
    end

    tags_crinja = cached_raw["tags"].as(Crinja::Value)
    authors_crinja = cached_raw["authors"].as(Crinja::Value)
    assets_crinja = cached_raw["assets"].as(Crinja::Value)
    translations_crinja = cached_raw["translations"].as(Crinja::Value)
    vars["page_translations"] = translations_crinja

    # The cached list value already holds the shared leaf fields. Do not
    # extend it in place: get_page and listing loops see that same object.
    # Later pagers and reading views need their own URL.
    local_only = @page_collections.local? && !features.nil?
    page_obj = if local_page
                 local_page
               elsif features && reuse_page
                 if fields = features.navigation_fields
                   navigation_page_object(fields, features.neighbor_links_only, page, default_lang, cached_raw, permalink)
                 else
                   cached_raw
                 end
               else
                 full_page_object(page, config, cached_raw, effective_url, permalink)
               end
    vars["page"] = Crinja::Value.new(page_obj)
    # Flat variables for new properties
    vars["page_summary"] = page_obj["summary"]? || cached_raw["summary"]
    vars["page_word_count"] = Crinja::Value.new(page.word_count)
    vars["page_reading_time"] = Crinja::Value.new(page.reading_time)
    vars["page_permalink"] = Crinja::Value.new(permalink)
    vars["page_authors"] = authors_crinja
    vars["page_tags"] = tags_crinja
    vars["page_weight"] = Crinja::Value.new(page.weight)

    # Site variables (flat for convenience)
    # NOTE: site_title, site_description, base_url are now in global_vars
    # (computed once in build_global_vars). We skip them here to avoid
    # redundant Crinja::Value allocations per page.

    # Section variables
    section_title = ""
    section_description = ""
    section_pages_array = nil
    current_section = ""
    # Whether a section context was resolved. Not `!current_section.empty?`:
    # the root `_index.md` is a real section whose name is "", and gating on
    # the name left the homepage's `section.pages` / `paginator.pages` empty
    # while `section.list` and `get_section` listed its pages.
    in_section = false

    # Section-specific variables
    subsections_array = nil
    section_assets_val = nil
    page_template_var = ""
    paginate_path_var = "page"
    redirect_to_var = ""

    if page.is_a?(Models::Section)
      # For section pages, use the page itself as the section data
      section_title = page.title
      section_description = page.description || ""
      current_section = page.section
      in_section = true

      # Section-specific properties
      page_template_var = page.page_template || ""
      paginate_path_var = page.paginate_path
      redirect_to_var = page.redirect_to || ""

      # Build subsections array. `Models::Section#pages` is NEVER populated
      # by the build pipeline (it stays []) — the live page list is the
      # per-section Crinja cache, the same source `get_section(...).pages`
      # uses in build_global_vars. Reading `sub.pages.size` here reported 0
      # for every subsection.
      # Weight-then-path, the order the prev/next chain walks subsections in
      # (compare_sections_by_weight); discovery order is glob order.
      # Each entry is the full Section object `get_section` returns (pages,
      # path, name, its own subsections, …), as documented: the four-key
      # stub left `sub.pages` empty in a nested nav.
      full_sections = (global_vars ||= build_global_vars(site))["__sections_by_key__"]?.try(&.raw)
      subsections_array = page.subsections.sort { |a, b| compare_sections_by_weight(a, b) }.map do |sub|
        if full_sections.is_a?(Hash) && (full = full_sections[sub.path]?)
          next full.as(Crinja::Value)
        end
        Crinja::Value.new({
          "title"       => Crinja::Value.new(sub.title),
          "description" => Crinja::Value.new(sub.description || ""),
          "url"         => Crinja::Value.new(sub.url),
          "pages_count" => Crinja::Value.new(cached_section_pages_crinja(sub.section, sub.language, site).size),
        })
      end

      # Use the page's assets as section assets
      section_assets_val = assets_crinja
    elsif !page.section.empty?
      # For regular pages, find the parent section via O(1) lookup
      section_page = site.section_for(page.section, page.language)
      if section_page
        section_title = section_page.title
        section_description = section_page.description || ""
        current_section = page.section
        in_section = true
        # Use cached section assets to avoid re-allocating per page
        section_assets_val = if @crinja_caches_frozen
                               if cached_arr = @section_assets_crinja_cache[page.section]?
                                 @cache_manager.record_hit("section_assets_crinja")
                                 Crinja::Value.new(cached_arr)
                               else
                                 @cache_manager.record_miss("section_assets_crinja")
                                 Crinja::Value.new(section_page.assets.map { |a| Crinja::Value.new(a) })
                               end
                             else
                               @crinja_cache_mutex.synchronize do
                                 if cached_arr = @section_assets_crinja_cache[page.section]?
                                   @cache_manager.record_hit("section_assets_crinja")
                                   next Crinja::Value.new(cached_arr).as(Crinja::Value)
                                 end
                                 @cache_manager.record_miss("section_assets_crinja")
                                 arr = section_page.assets.map { |a| Crinja::Value.new(a) }
                                 @section_assets_crinja_cache[page.section] = arr
                                 Crinja::Value.new(arr)
                               end
                             end
      end
    end

    # Even a one-page section has a paginator. Its entries are shared
    # with section.pages, and local layouts read neither collection.
    if in_section && !local_only
      if paginator
        # Paginated: convert paginator's page subset
        default_lang = config.default_language
        section_pages_array = paginator.pages.map { |p| page_to_crinja_list_value(p, default_lang) }
      elsif features && !features.needs_section_pages
        # The template's closure never reads `section.pages` or its count
        # (see Initialize#template_reads_section_pages?), so the O(section
        # size) minus-current copy below can never be observed — on a flat
        # N-page site it was the only super-linear per-page cost (N-1
        # element copies for every page). section_pages_array stays empty.
      else
        # Non-paginated: use per-section cache, then exclude current page.
        # Copy in bulk and tell the worker which slot was removed so it
        # can reuse rows of simple listings across sibling pages.
        all_section, url_index = cached_section_pages_with_index(current_section, page.language, site)
        skip_idx = url_index[page.url]?
        section_pages_array = if skip_idx
                                # Copy each retained range once. The cached array
                                # is read-only for the lifetime of this view.
                                source = Slice.new(all_section.to_unsafe, all_section.size, read_only: true)
                                arr = Array(Crinja::Value).new(source.size - 1)
                                arr.concat(source[0, skip_idx])
                                arr.concat(source[skip_idx + 1..])
                                listing_env.__section_pages = Crinja::SectionPages.new(arr, all_section, skip_idx) if listing_env
                                arr
                              else
                                # NOTE: This is the cached array from @section_pages_crinja_cache.
                                # Safe because downstream only wraps it in Crinja::Value (read-only).
                                # Do NOT mutate (sort!, push, delete, etc.) — it would corrupt the cache.
                                all_section
                              end
      end
    end
    section_pages_array ||= [] of Crinja::Value
    vars["section_title"] = Crinja::Value.new(section_title)
    vars["section_description"] = Crinja::Value.new(section_description)

    # Section object with structured access
    # - section.title, section.description, section.pages (for iteration)
    # - section.list (HTML string, same as section_list for convenience)
    list = Utils::CrinjaUtils.html_value(section_list, ae)
    section_obj = Crinja::Dictionary.new(initial_capacity: 10)
    section_obj[Crinja::Value.new("title")] = Crinja::Value.new(section_title)
    section_obj[Crinja::Value.new("description")] = Crinja::Value.new(section_description)
    section_obj[Crinja::Value.new("pages")] = Crinja::Value.new(section_pages_array)
    section_obj[Crinja::Value.new("pages_count")] = Crinja::Value.new(section_pages_array.size)
    section_obj[Crinja::Value.new("list")] = list
    section_obj[Crinja::Value.new("subsections")] = Crinja::Value.new(subsections_array || [] of Crinja::Value)
    section_obj[Crinja::Value.new("assets")] = section_assets_val || Crinja::Value.new([] of Crinja::Value)
    section_obj[Crinja::Value.new("page_template")] = Crinja::Value.new(page_template_var)
    section_obj[Crinja::Value.new("paginate_path")] = Crinja::Value.new(paginate_path_var)
    section_obj[Crinja::Value.new("redirect_to")] = Crinja::Value.new(redirect_to_var)
    vars["section"] = Crinja::Value.new(section_obj)

    # Content and layout variables
    vars["content"] = Utils::CrinjaUtils.html_value(content, ae)
    vars["section_list"] = list

    # TOC variables - both flat and structured access
    # - toc (HTML string for backward compatibility)
    # - toc_obj.html (same HTML in structured form)
    # - toc_obj.headers (array of structured header objects for custom rendering)
    vars["toc"] = Utils::CrinjaUtils.html_value(toc, ae)
    vars["toc_obj"] = toc_object(vars["toc"], toc_headers, ae)

    vars["pagination"] = Utils::CrinjaUtils.html_value(pagination, ae)
    vars["pagination_seo_links"] = Utils::CrinjaUtils.html_value(pagination_seo_links, ae)

    if paginator
      # Reuse section_pages_array already built above for paginator.pages
      paginator_obj = {
        Crinja::Value.new("paginate_by")   => Crinja::Value.new(paginator.per_page),
        Crinja::Value.new("base_url")      => Crinja::Value.new(paginator.base_url),
        Crinja::Value.new("number_pagers") => Crinja::Value.new(paginator.total_pages),
        Crinja::Value.new("first")         => Crinja::Value.new(paginator.first_url),
        Crinja::Value.new("last")          => Crinja::Value.new(paginator.last_url),
        Crinja::Value.new("previous")      => Crinja::Value.new(paginator.prev_url),
        Crinja::Value.new("next")          => Crinja::Value.new(paginator.next_url),
        Crinja::Value.new("pages")         => Crinja::Value.new(section_pages_array),
        Crinja::Value.new("current_index") => Crinja::Value.new(paginator.page_number),
        Crinja::Value.new("total_pages")   => Crinja::Value.new(paginator.total_pages),
      }
      vars["paginator"] = Crinja::Value.new(paginator_obj)

      # Structured pagination object for custom markup in themes
      # Allows: {{ pagination_obj.previous_url }}, {{ pagination_obj.current_page }}, etc.
      pagination_obj_hash = {
        Crinja::Value.new("html")         => vars["pagination"],
        Crinja::Value.new("previous_url") => Crinja::Value.new(paginator.has_prev ? (paginator.prev_url || "") : ""),
        Crinja::Value.new("next_url")     => Crinja::Value.new(paginator.has_next ? (paginator.next_url || "") : ""),
        Crinja::Value.new("first_url")    => Crinja::Value.new(paginator.first_url),
        Crinja::Value.new("last_url")     => Crinja::Value.new(paginator.last_url),
        Crinja::Value.new("current_page") => Crinja::Value.new(paginator.page_number),
        Crinja::Value.new("total_pages")  => Crinja::Value.new(paginator.total_pages),
        Crinja::Value.new("total_items")  => Crinja::Value.new(paginator.total_items),
        Crinja::Value.new("per_page")     => Crinja::Value.new(paginator.per_page),
        Crinja::Value.new("has_previous") => Crinja::Value.new(paginator.has_prev),
        Crinja::Value.new("has_next")     => Crinja::Value.new(paginator.has_next),
      }
      vars["pagination_obj"] = Crinja::Value.new(pagination_obj_hash)
    end

    # NOTE: highlight_css/js/tags and auto_includes_css/js are now in
    # global_vars (computed once in build_global_vars).

    # OG/Twitter tags (page-specific — depend on page title/description/url/image).
    og_type_override = og_type_for(page, effective_url) if needs_seo || needs_jsonld
    if needs_seo
      # Fall back to the site title when the page itself has no title — most
      # often the homepage, where authors deliberately leave `title = ""` so
      # the section/page heading doesn't duplicate the site name. Without
      # this fallback, og:title and twitter:title render as `content=""`,
      # which breaks link previews (gh issue list, fix #1).
      effective_og_title = page.title.empty? ? config.title : page.title

      # Use page.description if present, otherwise a plain-text rendering of
      # the `<!-- more -->` summary, finally fall back to site description.
      # `plain_summary` strips markup so raw markdown (headings, code fences,
      # literal newlines) never breaks the single-line meta attribute — using
      # `page.summary` directly here dumped the raw chunk into og/twitter
      # tags (gh#491). This gives social cards good per-post text without
      # requiring every author to write a description in frontmatter.
      effective_og_desc = page.description.presence || page.plain_summary || config.description

      combined = !keys || keys.includes?("og_all_tags")
      show_og = !keys || keys.includes?("og_tags")
      show_twitter = !keys || keys.includes?("twitter_tags")
      if combined || show_og
        og_tags = config.og.og_tags(effective_og_title, effective_og_desc, effective_url, page.social_image, config.base_url, og_type_override)
        vars["og_tags"] = Utils::CrinjaUtils.html_value(og_tags, ae) if show_og
      end
      if combined || show_twitter
        twitter_tags = config.og.twitter_tags(effective_og_title, effective_og_desc, page.social_image, config.base_url)
        vars["twitter_tags"] = Utils::CrinjaUtils.html_value(twitter_tags, ae) if show_twitter
      end
      if combined && og_tags && twitter_tags
        # Keep the same indent on subsequent lines of the joined block.
        og_all_tags = if og_tags.empty?
                        twitter_tags
                      elsif twitter_tags.empty?
                        og_tags
                      else
                        "#{og_tags}\n  #{twitter_tags}"
                      end
        vars["og_all_tags"] = Utils::CrinjaUtils.html_value(og_all_tags, ae)
      end

      # Canonical and Hreflang tags. Pass page_url_override so paginated pages
      # (page/2/ …) self-canonicalize instead of all pointing at page 1, keeping
      # canonical consistent with og:url and rel=prev/next.
      # Older docs versions canonicalize to their LATEST counterpart when it
      # exists (self otherwise) and, with `noindex_old`, carry a robots
      # noindex — appended to `canonical_tag` so every template that emits
      # the canonical gets it without a new variable. A paginated override
      # keeps self-canonicalizing (page/2/ of an old listing is not page/2/
      # of the new one).
      canonical_override = page_url_override
      # Section rendering passes its first page's own URL as an override
      # too; only a later pager (page/2/ …) really overrides.
      later_pager = !canonical_override.nil? && canonical_override != page.url
      noindex = false
      if versions_enabled && (page_version = page.version) && !page_version.latest
        if !later_pager && (latest_link = page.version_links.find { |l| l.latest && l.exists })
          canonical_override = latest_link.url
        end
        noindex = config.versions.noindex_old
      end
      if !keys || keys.includes?("canonical_tag")
        canonical_tag = Content::Seo::Tags.canonical_tag(page, config, canonical_override)
        canonical_tag = "#{canonical_tag}\n  #{Content::Seo::Tags::NOINDEX_TAG}" if noindex
        vars["canonical_tag"] = Utils::CrinjaUtils.html_value(canonical_tag, ae)
      end
      if !keys || keys.includes?("hreflang_tags")
        # The alternates are the translations' first pages, so a later pager
        # (which canonicalizes to itself) would name page 1 as its own
        # hreflang URL; it gets none.
        hreflang_tags = later_pager ? "" : Content::Seo::Tags.hreflang_tags(page, config)
        vars["hreflang_tags"] = Utils::CrinjaUtils.html_value(hreflang_tags, ae)
      end
      if !keys || keys.includes?("alternate_output_tags")
        # Sibling output-format alternate links (rel=alternate) — one per
        # enabled format (see `[outputs]`), empty when this page has none.
        vars["alternate_output_tags"] = Utils::CrinjaUtils.html_value(alternate_output_tags(page, config), ae)
      end
      if !keys || keys.includes?("seo")
        # Structured SEO object for custom meta tag markup
        canonical_url = Content::Seo::Tags.canonical_url(page, config, canonical_override)
        seo_image = config.og.resolve_image_url(page.social_image, config.base_url)
        seo_obj = Crinja::Dictionary.new(initial_capacity: versions_enabled ? 9 : 8)
        seo_obj[Crinja::Value.new("canonical_url")] = Crinja::Value.new(canonical_url)
        seo_obj[Crinja::Value.new("og_type")] = Crinja::Value.new(og_type_override || config.og.og_type)
        seo_obj[Crinja::Value.new("og_image")] = Crinja::Value.new(seo_image || "")
        seo_obj[Crinja::Value.new("twitter_card")] = Crinja::Value.new(config.og.twitter_card_for(seo_image))
        seo_obj[Crinja::Value.new("twitter_site")] = Crinja::Value.new(config.og.twitter_site || "")
        seo_obj[Crinja::Value.new("twitter_creator")] = Crinja::Value.new(config.og.twitter_creator || "")
        seo_obj[Crinja::Value.new("fb_app_id")] = Crinja::Value.new(config.og.fb_app_id || "")
        seo_obj[Crinja::Value.new("hreflang")] = translations_crinja
        seo_obj[Crinja::Value.new("noindex")] = Crinja::Value.new(noindex) if versions_enabled
        vars["seo"] = Crinja::Value.new(seo_obj)
      end
    end

    # JSON-LD structured data.
    #
    # The homepage is a WebSite, not an Article — and because the scaffold
    # homepage ships an empty title, emitting an Article there produced an
    # invalid empty `headline`. Use the WebSite schema for the homepage, and
    # for any other untitled page skip the Article entirely rather than emit
    # one with an empty headline.
    if needs_jsonld
      build_jsonld_vars(vars, page, site, config, page_url_override, og_type_override, keys)
    end

    # Merge global vars at the end.  Page-specific keys (written above)
    # take precedence because they were set first; merge! only adds keys
    # that don't already exist when we reverse the direction below.
    gv = global_vars || build_global_vars(site)
    if @lookup_only_targets && (lookup = gv["__pages_by_path__"]?.try(&.raw).as?(Models::PageIndex::Lookup))
      vars["__pages_by_path__"] = Crinja::Value.new(lookup.for_page(page, cached_page_val))
    end
    gv.each { |k, v| vars.put_if_absent(k, v) }
    if (by_lang = gv["__search_tags__"]?.try(&.raw)).is_a?(Hash) && (own = by_lang[page_language]?)
      vars["search_tags"] = own.as(Crinja::Value)
    end

    # Per-fence copy opt-in probe — NOTE: for pages WITH shortcodes this
    # hash is built as the shortcode pre-render context with content="",
    # so apply_template re-runs the probe against the FINAL rendered
    # content (see inject_per_fence_copy_runtime).
    inject_per_fence_copy_runtime(vars, config, content)

    vars
  end

  # Per-fence copy opt-in (`{copy=true}`) with the global `[highlight]
  # copy` default off: the site-wide `highlight_js` (computed once in
  # build_global_vars) ships no copy runtime, so a page whose rendered
  # body carries an opted-in block appends it here — after the global-vars
  # merge, so the page-level value wins. The probe can't false-positive on
  # fenced documentation examples: the escape pipeline turns their `"` into
  # `&quot;`. With the global flag ON the runtime is already in the global
  # vars. Idempotent: a hash that already carries the snippet (a prebuilt
  # vars hash reused across passes) is left untouched.
  private def inject_per_fence_copy_runtime(
    vars : Hash(String, Crinja::Value),
    config : Models::Config,
    content : String,
  ) : Nil
    return if !config.highlight.enabled || config.highlight.copy
    return unless content.includes?(%(data-copy="true"))
    snippet = Models::HighlightConfig::COPY_SNIPPET
    base_js = vars["highlight_js"]?.try(&.to_s) || ""
    return if base_js.includes?(snippet)
    js = base_js.empty? ? snippet : "#{base_js}\n#{snippet}"
    ae = config.templates.autoescape
    vars["highlight_js"] = Utils::CrinjaUtils.html_value(js, ae)
    base_css = vars["highlight_css"]?.try(&.to_s) || ""
    vars["highlight_tags"] = Utils::CrinjaUtils.html_value(base_css.empty? ? js : "#{base_css}\n#{js}", ae)
  end
end
