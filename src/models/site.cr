require "crinja"
require "./config"
require "./page"
require "./section"

module Hwaro
  module Models
    class Site
      property config : Config
      property pages : Array(Page)
      property sections : Array(Section)
      property taxonomies : Hash(String, Hash(String, Array(Page)))

      # New properties for data and authors
      property data : Hash(String, Crinja::Value)
      property authors : Hash(String, Crinja::Value)

      # Lookup indices for performance
      property pages_by_section : Hash(String, Array(Page))
      property sections_by_parent : Hash(String, Array(Section))
      # Keyed by (section path, language) so a multilingual site's per-language
      # `_index.<lang>.md` files don't collide — previously a single
      # `Hash(String, Section)` kept only the first-globbed language, making
      # section title/description/sort_by/page_template resolve to the wrong
      # language. Use `section_for(name, language)` to look up with fallback.
      property sections_by_name : Hash(Tuple(String, String?), Section)
      property pages_for_section_cache : Hash(Tuple(String, String?), Array(Page))
      @lookup_index_built : Bool = false
      @all_content_cache : Array(Page)?
      @home_languages_cache : Set(String?)?
      # Guards the lazy memo Hashes above: pages_for_section runs inside
      # parallel render fibers (render_section_with_pagination), and an
      # unsynchronized Hash insert there is undefined behavior under
      # -Dpreview_mt. Held only around cache reads/writes — not the compute —
      # so the transparent-section recursion can't self-deadlock; a racy
      # duplicate compute is harmless (both fibers store the same result).
      @memo_mutex : Mutex = Mutex.new

      def initialize(@config : Config)
        @pages = [] of Page
        @sections = [] of Section
        @taxonomies = {} of String => Hash(String, Array(Page))

        @data = {} of String => Crinja::Value
        @authors = {} of String => Crinja::Value

        @pages_by_section = {} of String => Array(Page)
        @sections_by_parent = {} of String => Array(Section)
        @sections_by_name = {} of Tuple(String, String?) => Section
        @pages_for_section_cache = {} of Tuple(String, String?) => Array(Page)
      end

      # Resolve a section by path for a given language, falling back to the
      # language-neutral (default-language) index when no language-specific
      # `_index.<lang>.md` exists, then to the configured default language.
      def section_for(name : String, language : String?) : Section?
        @sections_by_name[{name, language}]? ||
          @sections_by_name[{name, nil}]? ||
          @sections_by_name[{name, @config.default_language}]?
      end

      def all_content : Array(Page)
        @memo_mutex.synchronize do
          @all_content_cache ||= (pages + sections.map { |s| s.as(Page) }).sort_by!(&.path)
        end
      end

      # Does `language` have a written homepage (`/`, `/<lang>/`)? A partial
      # translation often has none, and its pages must not link `/<lang>/`.
      def home_language?(language : String?) : Bool
        homes = @memo_mutex.synchronize { @home_languages_cache }
        unless homes
          homes = Set(String?).new
          {@pages, @sections}.each do |list|
            list.each { |p| homes << p.language if p.home? && p.render && !p.draft }
          end
          @memo_mutex.synchronize { @home_languages_cache = homes }
        end
        homes.includes?(language)
      end

      # Content edits mutate the indexed objects in place. Keep their
      # path/section groupings but discard views affected by front matter.
      def refresh_listings
        @pages_for_section_cache.clear
        @home_languages_cache = nil
      end

      def build_lookup_index
        @pages_by_section.clear
        @sections_by_parent.clear
        @sections_by_name.clear
        refresh_listings
        @all_content_cache = nil

        @pages.each do |p|
          list = @pages_by_section[p.section]?
          unless list
            list = [] of Page
            @pages_by_section[p.section] = list
          end
          list << p
        end

        @sections.each do |s|
          # Index by (section name, language) for O(1) language-aware lookup
          @sections_by_name[{s.section, s.language}] ||= s

          # s.section is the section this object represents (e.g. "blog").
          # We want to index it by its PARENT section (e.g. "").
          current_section = s.section
          next if current_section.empty? # Root section has no parent

          parent_section = Path[current_section].parent.to_s
          parent_section = "" if parent_section == "."

          list = @sections_by_parent[parent_section]?
          unless list
            list = [] of Section
            @sections_by_parent[parent_section] = list
          end
          list << s
        end

        @lookup_index_built = true
      end

      # What a transparent subsection contributes to its parent's listing. A
      # headless transparent subsection keeps its own headless pages (see
      # `pages_for_section`), but once bubbled into a rendered parent they
      # would link a 404 again.
      private def bubbled(pages : Array(Page), keep_headless : Bool) : Array(Page)
        keep_headless ? pages : pages.select(&.render)
      end

      # Every listing (`section.pages`, `section_list`, pagination,
      # `get_section().pages`) reads this, so headless (`render = false`)
      # pages and non-transparent sections are left out here: they are never
      # written, and listing them linked a 404. A headless transparent
      # section still bubbles its rendered pages up — only its own index is
      # unwritten. `get_page` is a lookup, not a listing, and still sees them.
      #
      # Except in a section that is itself headless: nothing of it is ever
      # written, so nothing links a 404, and it is the "data section" pattern
      # (`team/_index.md` with `render = false` and a cascade, iterated through
      # `get_section(path="team/_index.md").pages`). Filtering there emptied it.
      #
      # A `redirect_to` stub page is left out everywhere: it is a bounce, not
      # content. A section with `redirect_to` stays, like any subsection.
      def pages_for_section(section_name : String, language : String?, items : Array(Page)? = nil, visited : Set(String)? = nil) : Array(Page)
        # Normalize section name: remove leading/trailing slashes and handle root
        normalized_name = section_name.strip.strip('/')

        # Guard against infinite recursion from circular transparent sections.
        # The Set is created lazily at the first recursive call (below) — the
        # top-level call was allocating one per invocation even on cache hits.
        if visited
          return [] of Page if visited.includes?(normalized_name)
          visited.add(normalized_name)
        end
        seen = visited

        if @lookup_index_built && items.nil?
          cache_key = {normalized_name, language}
          if cached = @memo_mutex.synchronize { @pages_for_section_cache[cache_key]? }
            return cached
          end

          result = [] of Page
          keep_headless = section_for(normalized_name, language).try { |sec| !sec.render } || false

          # 1. Add direct pages
          if pages = @pages_by_section[normalized_name]?
            pages.each do |p|
              result << p if p.language == language && (p.render || keep_headless) && !p.has_redirect? && !p.unlisted
            end
          end

          # 2. Add subsections (handling transparency). A version root
          # (`docs/v2`) is not a subsection of its unversioned parent
          # (`docs`) — listings never cross a version boundary.
          section_version = @config.versions.for_path(normalized_name)
          if subsections = @sections_by_parent[normalized_name]?
            subsections.each do |s|
              next unless s.language == language
              next unless s.version.same?(section_version)

              if s.transparent
                # Recursive bubble up: get pages from this sub-section
                # The subsection name matches the directory of the section file
                subsection_name = Path[s.path].dirname.to_s
                subsection_name = "" if subsection_name == "."

                seen ||= Set{normalized_name}
                result.concat(bubbled(pages_for_section(subsection_name, language, nil, seen), keep_headless))
              elsif s.render || keep_headless
                # Non-transparent sections are included as Section (Page) objects
                result << s
              end
            end
          end

          @memo_mutex.synchronize { @pages_for_section_cache[cache_key] = result }
          return result
        end

        result = [] of Page

        # Initial call: filter by language and collect all content to improve performance
        content_items = items || all_content.select { |p| p.language == language }
        section_version = @config.versions.for_path(normalized_name)
        keep_headless = content_items.any? do |p|
          next false if !p.is_a?(Section) || p.render
          dir = Path[p.path].dirname
          (dir == "." ? "" : dir) == normalized_name
        end

        content_items.each do |p|
          if p.is_a?(Section)
            # p.path is relative to content/ (e.g., "blog/_index.md" or "blog/archive/_index.md")
            p_dirname = Path[p.path].dirname
            p_dirname = "" if p_dirname == "."

            # Skip the section's own index page
            next if p_dirname == normalized_name

            # Check if this section is a direct child of the target section
            parent_dir = Path[p_dirname].parent.to_s
            parent_dir = "" if parent_dir == "."

            if parent_dir == normalized_name
              next unless p.version.same?(section_version)
              if p.transparent
                # Recursive bubble up: get pages from this sub-section
                seen ||= Set{normalized_name}
                result.concat(bubbled(pages_for_section(p_dirname, language, content_items, seen), keep_headless))
              elsif p.render || keep_headless
                # Non-transparent sections are included as Section (Page) objects
                result << p
              end
            end
          else
            # Regular Page (not a Section)
            # p.section is already normalized by the builder (e.g., "blog" or "blog/archive")
            if p.section == normalized_name && (p.render || keep_headless) && !p.has_redirect? && !p.unlisted
              result << p
            end
          end
        end

        result
      end
    end
  end
end
