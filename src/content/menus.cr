# Menu tree builder for Hwaro's first-class menu system.
#
# Three sources feed a named menu:
#   - config `[[menus.<name>]]` entries (and their per-language
#     `[[languages.<code>.menus.<name>]]` overrides)
#   - front-matter `menus`/`menu` registrations on pages/sections
#   - `[menus] auto_sections = "<name>"`: every top-level section
#
# `Menus.build` resolves both into `{language => {menu_name => [Entry, ...]}}`
# trees, ready for template exposure (`site.menus` / `get_menu()`, see
# `build_global_vars` in render.cr).

require "../models/config"
require "../models/page"
require "../models/section"
require "../utils/logger"
require "./processors/internal_link_resolver"

module Hwaro
  module Content
    module Menus
      # A single resolved menu item. `url` is a bare root-relative path (or
      # an untouched external URL) — comparable to `page.url` for the
      # `active_path` filter. Template exposure additionally computes `href`
      # (`config.with_base_path(url)`) so links work under a subpath deploy;
      # see `build_global_vars`.
      class Entry
        property name : String
        property url : String
        property identifier : String
        property weight : Int32
        property parent : String?
        property external : Bool
        property page_path : String?
        property children : Array(Entry)

        def initialize(
          @name : String,
          @url : String,
          @identifier : String,
          @weight : Int32,
          @parent : String?,
          @external : Bool,
          @page_path : String?,
          @children : Array(Entry) = [] of Entry,
        )
        end
      end

      # Builds the full set of menu trees for every language the site
      # declares (the default language plus every `[languages.*]` key).
      #
      # Deterministic by construction: config entries keep their file
      # declaration order, front-matter registrations are folded in
      # `path`-sorted order, and `assemble_tree` sorts every level by
      # `{weight, name, identifier}`.
      #
      # `version` scopes front-matter registrations on a versioned site
      # (`[[versions.list]]`): entries from unversioned pages always appear;
      # entries from versioned pages appear only in that version's menus
      # (`version` = that version) — and, for the unversioned menus
      # (`version` = nil), only the LATEST version's entries do, so a site
      # nav registered from `docs/v2/_index.md` shows up on the homepage
      # without its v1 twin next to it. Config `[[menus.*]]` entries are
      # static URLs and appear everywhere.
      def self.build(config : Models::Config, pages : Array(Models::Page), sections : Array(Models::Section), version : Models::VersionConfig? = nil) : Hash(String, Hash(String, Array(Entry)))
        default_lang = config.default_language
        languages = ([default_lang] + config.languages.keys.sort!).uniq
        # Keep automatic sections even without front-matter registrations.
        # All other pages without menus are invisible to every language.
        content = [] of Models::Page
        {pages, sections}.each do |items|
          items.each do |page|
            content << page if (page.render && !page.menus.empty?) || (config.menus_auto_sections && page.is_a?(Models::Section))
          end
        end
        if config.versions.enabled?
          content.select! do |p|
            if page_version = p.version
              version ? page_version.same?(version) : page_version.latest
            else
              true
            end
          end
        end

        content.sort_by!(&.path)
        result = {} of String => Hash(String, Array(Entry))
        languages.each do |lang|
          result[lang] = build_for_language(config, content, lang, default_lang, version)
        end
        result
      end

      # Builds every named menu for a single language.
      private def self.build_for_language(config : Models::Config, content : Array(Models::Page), lang : String, default_lang : String, version : Models::VersionConfig?) : Hash(String, Array(Entry))
        menu_defs = config.language(lang).try(&.menus) || config.menus

        # menu_name => flat candidate list, before tree assembly.
        flat = {} of String => Array(Entry)

        menu_defs.each do |menu_name, items|
          list = flat[menu_name] ||= [] of Entry
          items.each do |item|
            list << Entry.new(
              name: item.name,
              url: item.url,
              identifier: item.identifier,
              weight: item.weight,
              parent: item.parent,
              external: false, # resolved by normalize_urls!
              page_path: nil,
            )
          end
        end

        content.each do |p|
          next if p.menus.empty?
          # A headless page (`render = false`) is never written, so a menu
          # entry pointing at its URL would be a dead link.
          next unless p.render
          next unless (p.language || default_lang) == lang

          p.menus.each do |menu_name, reg|
            list = flat[menu_name] ||= [] of Entry
            name = reg.name || p.title
            list << Entry.new(
              name: name,
              url: p.url,
              identifier: reg.identifier || name,
              weight: reg.weight || 0,
              parent: reg.parent,
              external: false, # resolved by normalize_urls!
              page_path: p.path,
            )
          end
        end

        # Only materialize the menu when an entry was added: a missing key is
        # what lets `get_menu` fall back to the default language.
        if auto_menu = config.menus_auto_sections
          auto = auto_section_entries(flat[auto_menu]? || [] of Entry, content, lang, default_lang, version)
          (flat[auto_menu] ||= [] of Entry).concat(auto) unless auto.empty?
        end

        menus = {} of String => Array(Entry)
        flat.each do |menu_name, entries|
          normalize_urls!(entries)
          menus[menu_name] = assemble_tree(entries, menu_name)
        end
        menus
      end

      # `[menus] auto_sections`: every top-level section of `lang` joins
      # the menu (Hugo's `sectionPagesMenu`), keyed by its directory name. A
      # section listings would skip (draft, unpublished, headless,
      # transparent) or that bounces off-site is left out. An explicit entry
      # — config, or front matter — sharing the identifier wins, as does the
      # section's own front-matter registration into the same menu.
      # Returns the entries to add next to `existing`.
      #
      # Two sections can stand for one directory (an unversioned
      # `docs/_index.md` next to a `docs/1.0` version root). The one in the
      # menu set's own version wins — the version's root in its menus, the
      # unversioned section in the unversioned menus — whatever the version
      # directories are called; path order breaks any remaining tie.
      private def self.auto_section_entries(existing : Array(Entry), content : Array(Models::Page), lang : String, default_lang : String, version : Models::VersionConfig?) : Array(Entry)
        taken = existing.map(&.identifier).to_set
        registered = existing.compact_map(&.page_path).to_set
        entries = [] of Entry
        own, others = content.select(Models::Section).partition(&.version.same?(version))
        (own + others).each do |s|
          # NFC like the section URL, so an entry typed with this identifier
          # overrides the auto entry whatever form the directory is stored in.
          next unless dir = top_level_dir(s.section, s.version).try { |d| Utils::PathUtils.nfc(d) }
          next unless (s.language || default_lang) == lang
          next if s.excluded_from_listings? || s.transparent
          next if s.redirect_to.try { |r| external_url?(r) }
          next if registered.includes?(s.path)
          next unless taken.add?(dir)

          entries << Entry.new(
            name: s.title.presence || dir,
            url: s.url,
            identifier: dir,
            weight: s.weight,
            parent: nil,
            external: false, # resolved by normalize_urls!
            page_path: s.path,
          )
        end
        entries
      end

      # The top-level directory `dir` (a section's content directory)
      # stands for, or nil for the root and nested sections. A versioned
      # section is read through its version root, as visitors see it:
      # `docs/v2` → `docs`, `v2` → the root (nil), `v2/guide` → `guide`.
      # Shared by the menu build, the serve menu fingerprint and doctor.
      def self.top_level_dir(dir : String, version : Models::VersionConfig?) : String?
        if version
          rel = dir == version.path ? "" : (version.relative_path(dir) || dir)
          dir = {version.parent_dir, rel}.reject(&.empty?).join('/')
        end
        dir unless dir.empty? || dir.includes?('/')
      end

      # Normalizes each entry's `url` in place and flags `external`.
      # Root-relative (internal) URLs get a leading `/` and a trailing `/`
      # unless the last path segment contains a `.` (an extension, e.g.
      # `/feed.xml`, `/robots.txt`). Scheme-bearing and protocol-relative
      # URLs are left untouched — they aren't comparable to `page.url`.
      private def self.normalize_urls!(entries : Array(Entry))
        entries.each do |entry|
          url = entry.url
          # No url (a dropdown header that only groups children) stays "":
          # normalizing it to "/" linked the header to the homepage and made
          # `active_path` light it up there.
          next if url.empty?
          if external_url?(url)
            entry.external = true
            next
          end

          url = "/#{url}" unless url.starts_with?("/")
          # Don't force a trailing slash onto URLs carrying a query or
          # fragment (`/search?q=x`, `/#contact`) — appending `/` there
          # corrupts the link and breaks `active_path` matching.
          unless url.ends_with?("/") || url.includes?('?') || url.includes?('#')
            last_segment = url.split("/").last? || ""
            url = "#{url}/" unless last_segment.includes?(".")
          end
          entry.url = url
        end
      end

      # True for absolute scheme URLs (`http:`, `mailto:`, `tel:`, …) and
      # protocol-relative `//host`. A bare scheme like `mailto:` used to be
      # treated as an internal path and rewritten to `/mailto:…/`.
      private def self.external_url?(url : String) : Bool
        Processors::InternalLinkResolver.has_own_origin?(url)
      end

      # Assembles a flat entry list into a parent/child tree keyed by
      # `identifier`.
      #
      # - A duplicate identifier keeps the LAST declared entry (warns); the
      #   earlier one is dropped rather than shown twice under one identity.
      # - An entry whose `parent` references an identifier that doesn't
      #   exist (or would form a parent cycle) is promoted to the root
      #   rather than dropped or failing the build (warns).
      # - Every level is sorted by `{weight, name, identifier}` so output is
      #   reproducible across builds/workers.
      private def self.assemble_tree(entries : Array(Entry), menu_name : String) : Array(Entry)
        by_identifier = {} of String => Entry
        entries.each do |entry|
          if by_identifier.has_key?(entry.identifier)
            Logger.warn "Menu '#{menu_name}': duplicate identifier '#{entry.identifier}' — the last declaration wins."
          end
          by_identifier[entry.identifier] = entry
        end

        roots = [] of Entry
        by_identifier.each_value do |entry|
          parent_id = entry.parent
          if parent_id.nil? || parent_id.empty?
            roots << entry
            next
          end

          parent = by_identifier[parent_id]?
          if parent.nil?
            Logger.warn "Menu '#{menu_name}': entry '#{entry.identifier}' references unknown parent '#{parent_id}' — promoted to root."
            roots << entry
          elsif creates_cycle?(entry, parent, by_identifier)
            Logger.warn "Menu '#{menu_name}': entry '#{entry.identifier}' has a cyclic parent chain via '#{parent_id}' — promoted to root."
            roots << entry
          else
            parent.children << entry
          end
        end

        sort_tree!(roots)
        roots
      end

      # True when attaching `entry` under `starting_at` would create a
      # parent cycle (`starting_at`'s own ancestor chain loops back to
      # `entry`). Without this guard a 2-entry mutual-parent front-matter
      # typo would recurse forever in `sort_tree!`.
      private def self.creates_cycle?(entry : Entry, starting_at : Entry, by_identifier : Hash(String, Entry)) : Bool
        seen = Set{entry.identifier}
        current = starting_at
        loop do
          return true if seen.includes?(current.identifier)
          seen << current.identifier
          parent_id = current.parent
          return false unless parent_id
          next_current = by_identifier[parent_id]?
          return false unless next_current
          current = next_current
        end
      end

      private def self.sort_tree!(entries : Array(Entry))
        entries.sort_by! { |e| {e.weight, e.name, e.identifier} }
        entries.each { |e| sort_tree!(e.children) }
      end
    end
  end
end
