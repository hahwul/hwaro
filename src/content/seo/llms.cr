require "../../models/config"
require "../../models/page"
require "../../models/section"
require "../../utils/logger"
require "../discovery_pages"

module Hwaro
  module Content
    module Seo
      class Llms
        # The files the current config publishes — `llms.txt` and, when
        # enabled, `llms-full.txt` — claimed by the builder whether written or
        # skipped as unchanged (see Sitemap.published_outputs).
        def self.published_outputs(config : Models::Config, output_dir : String) : Array(String)
          outputs = [] of String
          return outputs unless config.llms.enabled
          outputs << File.join(output_dir, index_output_filename(config))
          outputs << File.join(output_dir, full_output_filename(config)) if config.llms.full_enabled
          outputs
        end

        def self.generate(config : Models::Config, pages : Array(Models::Page), output_dir : String, verbose : Bool = false, skip_if_unchanged : Bool = false)
          return unless config.llms.enabled

          if skip_if_unchanged
            filename = index_output_filename(config)
            # The probe must cover every file this generator writes: when
            # full output is enabled, a present llms.txt with a missing
            # llms-full.txt must NOT skip, or the full document is never
            # re-emitted on warm builds.
            full_present = !config.llms.full_enabled ||
                           File.exists?(File.join(output_dir, full_output_filename(config)))
            if File.exists?(File.join(output_dir, filename)) && full_present
              Logger.debug "  LLMs.txt unchanged (cache hit), skipping."
              return
            end
          end

          filename = index_output_filename(config)
          file_path = File.join(output_dir, filename)
          eligible = eligible_pages(pages, config)
          Hwaro::Utils::FileSafe.atomic_write(file_path) do |io|
            write_index(io, config, eligible)
          end
          Logger.action :create, file_path if verbose
          Logger.info "  Generated #{filename}" if verbose

          write_full(eligible, config, output_dir, verbose) if config.llms.full_enabled
        end

        # Resolve collisions before filtering raw content so a losing
        # page can never appear in the full export.
        private def self.eligible_pages(pages : Array(Models::Page), config : Models::Config) : Array(Models::Page)
          # Dedupe URL collisions to the page the build actually wrote
          # (path-sort-first winner, same rule as sitemap/search/feeds) so
          # the index never lists an unwritten loser.
          eligible = DiscoveryPages.dedupe_by_url!(pages.dup.select!(&.search_index_eligible?))
          # llms.txt describes the CURRENT docs: latest version only.
          eligible.select! { |p| config.versions.in_llms?(p) } if config.versions.enabled?
          eligible
        end

        # Build the llms.txt body per the proposed [llms.txt][1] format:
        #
        #     # Site Title
        #
        #     > Optional site description (blockquote)
        #
        #     Optional preamble (free-form, e.g. crawler instructions).
        #
        #     ## Section Name
        #
        #     - [Page Title](https://site/url): optional description
        #
        # Pages are grouped by `page.section`; standalone (root) pages
        # land under `## Pages`. Drafts, hidden pages, and `render=false`
        # pages are excluded — same filter the search index uses.
        #
        # [1]: https://llmstxt.org/
        private def self.write_index(str : IO, config : Models::Config, eligible : Array(Models::Page)) : Nil
          base_url = config.base_url.rstrip('/')
          plain_base = Utils::TextUtils.plain_url_part?(base_url)

          # Group by section, keyed by display heading. A section's heading
          # comes from its `_index.md`, which is the only page modeled as a
          # `Models::Section`. Key off the *type*, NOT `is_index`: a
          # page-bundle leaf (`foo/bar/index.md`) is also `is_index == true`,
          # so testing `is_index` here let an arbitrary leaf's title clobber
          # the section heading.
          #
          # A section's translations share its key; the default language's
          # title names the group. Last-wins let `_index.zh.md` (which sorts
          # after `_index.md`) retitle an English section in Chinese.
          headings = {} of String => String
          by_section = {} of String => Array(Models::Page)
          eligible.each do |p|
            # Fold section headings into their groups. The home page and
            # leaf bundles (Page, even when is_index) keep their own links.
            if p.is_a?(Models::Section) && !p.section.empty?
              next if p.untitled?
              default_lang = (p.language || config.default_language) == config.default_language
              headings[p.section] = p.title if default_lang || !headings.has_key?(p.section)
            else
              group = by_section[p.section] ||= [] of Models::Page
              group << p unless config.llms.full_enabled
            end
          end

          # Both writers use URL order. Decide headings and section order
          # first, since the original order breaks ties between translations.
          if config.llms.full_enabled
            eligible.sort! { |a, b| a.url <=> b.url }
            eligible.each do |page|
              next if page.is_a?(Models::Section) && !page.section.empty?
              by_section[page.section] << page
            end
          end

          str << "# " << (config.title.empty? ? "Site" : config.title) << "\n\n"

          desc = config.description.strip
          unless desc.empty?
            str << "> " << desc << "\n\n"
          end

          instructions = config.llms.instructions.strip
          unless instructions.empty?
            str << instructions << "\n\n"
          end

          # Stable, deterministic order: empty section ("Pages") first,
          # then the rest alphabetically. Mirrors how `site.sections`
          # surfaces in templates.
          # Keyed in NFC so an NFD-stored tree orders like an NFC one.
          section_keys = by_section.keys.sort_by! { |k| Utils::PathUtils.nfc(k) }
          section_keys.each do |section_name|
            heading = if section_name.empty?
                        "Pages"
                      else
                        headings[section_name]? || section_name.rpartition('/')[2].capitalize
                      end
            str << "## " << one_line(heading) << "\n\n"

            members = by_section[section_name]
            members.sort! { |a, b| a.url <=> b.url } unless config.llms.full_enabled
            members.each do |p|
              # The root index commonly has `title = ""` so its heading
              # falls through to the site title; without this fallback
              # the homepage rendered as `- [](url)` (no link label).
              raw_label = one_line(p.title.empty? ? config.title : p.title)
              str << "- ["
              write_label(str, raw_label)
              str << "]("
              if plain_base && Utils::TextUtils.plain_url_part?(p.url)
                str << base_url << p.url
              else
                # Escape the full path and any parentheses that could
                # terminate a Markdown destination early.
                link = Utils::TextUtils.encode_url_path(base_url.empty? ? p.url : base_url + p.url)
                write_destination(str, link)
              end
              str << ")"
              if d = p.description.try { |text| one_line(text) }
                str << ": " << d unless d.empty?
              end
              str << "\n"
            end
            str << "\n"
          end
        end

        private def self.write_destination(io : IO, link : String) : Nil
          bytes = link.to_slice
          unless bytes.index('('.ord.to_u8) || bytes.index(')'.ord.to_u8)
            io << link
            return
          end
          start = 0
          bytes.each_with_index do |byte, i|
            next unless byte == '('.ord || byte == ')'.ord
            io.write(bytes[start, i - start])
            io << (byte == '('.ord ? "%28" : "%29")
            start = i + 1
          end
          io.write(bytes[start..])
        end

        # Backslashes and brackets all need exactly one escape, including
        # adjacent ones. Copy the ordinary UTF-8 spans as a unit.
        private def self.write_label(io : IO, label : String) : Nil
          bytes = label.to_slice
          start = 0
          bytes.each_with_index do |byte, i|
            next unless byte == '\\'.ord || byte == '['.ord || byte == ']'.ord
            io.write(bytes[start, i - start])
            io << '\\'
            start = i
          end
          io.write(bytes[start..])
        end

        # A heading, link label or description is one Markdown line: a line
        # break in front matter text (a `"""` description) would otherwise
        # end the list item, or open a heading/list of its own.
        private def self.one_line(text : String) : String
          # The excerpt helper has a fast path for already-normalized
          # text. Preserve the existing regex semantics for Unicode spaces.
          return Utils::TextUtils.collapse_whitespace(text) if text.ascii_only?
          text.gsub(/\s+/, " ").strip
        end

        # Resolved output basename for llms.txt — shared by the writer, the
        # warm-build skip probe and `published_outputs`.
        private def self.index_output_filename(config : Models::Config) : String
          File.basename(config.llms.filename.empty? ? "llms.txt" : config.llms.filename)
        end

        # Resolved output basename for llms-full.txt — shared by the writer
        # and the warm-build skip probe so they can never drift.
        private def self.full_output_filename(config : Models::Config) : String
          filename = config.llms.full_filename
          filename = "llms-full.txt" if filename.empty?
          File.basename(filename)
        end

        def self.generate_full(pages : Array(Models::Page), config : Models::Config, output_dir : String, verbose : Bool = false)
          return unless config.llms.enabled
          return unless config.llms.full_enabled

          eligible = eligible_pages(pages, config)
          eligible.sort! { |a, b| a.url <=> b.url }
          write_full(eligible, config, output_dir, verbose)
        end

        private def self.write_full(pages : Array(Models::Page), config : Models::Config, output_dir : String, verbose : Bool)
          filename = full_output_filename(config)

          file_path = File.join(output_dir, filename)

          base_url = config.base_url
          base_url = base_url.rstrip('/') unless base_url.empty?
          plain_base = Utils::TextUtils.plain_url_part?(base_url)

          Hwaro::Utils::FileSafe.atomic_write(file_path) do |str|
            str << "# " << config.title << "\n"
            str << config.description << "\n" unless config.description.empty?
            str << "\n" unless config.description.empty?

            str << "Base URL: " << config.base_url << "\n" unless config.base_url.empty?

            instructions = config.llms.instructions
            unless instructions.empty?
              str << "\n"
              str << instructions
              str << "\n" unless instructions.ends_with?("\n")
            end

            pages.each do |page|
              next if page.raw_content.empty?
              str << "\n---\n\n"
              # Same fallback as the llms.txt index: a root index commonly
              # has `title = ""`.
              str << "Title: " << (page.title.empty? ? config.title : page.title) << "\n"

              url = page.url
              str << "URL: "
              if plain_base && Utils::TextUtils.plain_url_part?(url)
                str << base_url << url
              else
                str << Utils::TextUtils.encode_url_path(base_url.empty? ? url : base_url + url)
              end
              str << "\n"
              # A `[[content.generate]]` page has no file under content/;
              # name the data it was generated from instead.
              if synthesis = page.synthesis
                str << "Source: " << synthesis.origin << "\n"
              else
                # NFC like the page URLs (the file is read by its own spelling).
                str << "Source: content/" << Utils::PathUtils.nfc(page.path) << "\n"
              end

              if config.multilingual?
                lang = page.language || config.default_language
                str << "Language: " << lang << "\n"
              end

              str << "\n"
              str << page.raw_content
              str << "\n" unless page.raw_content.ends_with?("\n")
            end
          end
          Logger.action :create, file_path if verbose
          Logger.info "  Generated #{filename}" if verbose
        end
      end
    end
  end
end
