require "file_utils"
require "html"
require "json"
require "uri"
require "crinja"
require "../../models/config"
require "../../models/page"
require "../../models/section"
require "../../utils/errors"
require "../../utils/logger"
require "../../utils/text_utils"
require "../../utils/sort_utils"
require "../../utils/path_utils"
require "../../utils/output_guard"
require "../discovery_pages"
require "../processors/markdown"
require "../processors/internal_link_resolver"

module Hwaro
  module Content
    module Seo
      class Feeds
        # Builder-provided template renderer for user feed overrides:
        # (template_source, context) -> rendered feed. Kept as a Proc so this
        # generator stays decoupled from the builder's Crinja plumbing — the
        # builder constructs it over a fresh env per call (the shared env is
        # not MT-safe and SEO tasks run in parallel fibers).
        alias Renderer = Proc(String, Hash(String, Crinja::Value), String)

        # User template keys that override the built-in feed output, per feed
        # type. `templates/rss.xml.jinja` loads under the key "rss.xml"
        # (template keys strip only the final template extension).
        FEED_TEMPLATE_KEYS = {"rss" => "rss.xml", "atom" => "atom.xml", "json" => "feed.json"}

        # `[feeds] type` values the writer knows, and the file each one
        # publishes when `filename` is left empty.
        DEFAULT_FILENAMES = {"rss" => "rss.xml", "atom" => "atom.xml", "json" => "feed.json"}

        # One feed this generator writes: the pages it lists, where it goes,
        # and the channel metadata `process_feed` needs.
        record FeedSpec,
          pages : Array(Models::Page),
          dir : String,
          custom_filename : String,
          title : String,
          base_path : String,
          language : String?,
          kind : String,
          section_url : String?,
          home_path : String? = nil

        # Every main, section and per-language feed file the current config
        # and page set publish. The builder claims these whether `generate`
        # wrote them or skipped as unchanged, so a warm `--cache` build (or a
        # serve rebuild) removes a feed an earlier config published: `[feeds]`
        # disabled, `generate_feeds` turned off on a section, a language's
        # `generate_feed` dropped, a renamed feed file. Planned by the same
        # `each_feed` the writer walks, so the two cannot drift. Taxonomy
        # feeds are claimed by the taxonomy generator.
        def self.published_outputs(pages : Array(Models::Page), config : Models::Config, output_dir : String, *, warn_on_collision : Bool = true) : Array(String)
          outputs = [] of String
          each_feed(pages, config, output_dir, warn_on_collision: warn_on_collision) do |feed|
            outputs << feed_output_file(feed, config)
          end
          outputs
        end

        # Used by both Generate and the Render phase's cache hydration.
        def self.reusable_outputs(pages : Array(Models::Page), config : Models::Config, output_dir : String, *, warn_on_collision : Bool = true) : Array(String)?
          outputs = published_outputs(pages, config, output_dir, warn_on_collision: warn_on_collision)
          outputs if outputs.all? { |path| File.file?(path) }
        end

        # Returns every feed file this build publishes: the ones written, or,
        # when skipped as unchanged, the ones already on disk
        # (`published_outputs`).
        def self.generate(pages : Array(Models::Page), config : Models::Config, output_dir : String, verbose : Bool = false, skip_if_unchanged : Bool = false, templates : Hash(String, String)? = nil, renderer : Renderer? = nil) : Array(String)
          if skip_if_unchanged && (published = reusable_outputs(pages, config, output_dir))
            Logger.debug "  Feeds unchanged (cache hit), skipping."
            return published
          end

          written = [] of String
          each_feed(pages, config, output_dir) do |feed|
            written << process_feed(feed.pages, config, feed.dir, feed.custom_filename, feed.title, feed.base_path, verbose, feed.language,
              templates: templates, renderer: renderer, kind: feed.kind, section_url: feed.section_url, home_path: feed.home_path)
          end
          written
        end

        # Walk every feed the config and page set call for, in write order.
        # Two feeds never share an output file: a section feed that resolves
        # to the file a main/language feed publishes (a ROOT `_index.md` with
        # `generate_feeds` lands on `/rss.xml`, `_index.ko.md` on
        # `/ko/rss.xml`) is dropped with a warning, because written second it
        # replaced the fuller site/language feed with a subset.
        private def self.each_feed(pages : Array(Models::Page), config : Models::Config, output_dir : String, *, warn_on_collision : Bool = true, & : FeedSpec ->) : Nil
          specs = [] of FeedSpec
          each_planned_feed(pages, config, output_dir) { |feed| specs << feed }

          claimed = Set(String).new
          specs.each do |feed|
            claimed << feed_output_file(feed, config) unless feed.kind == "section"
          end
          specs.each do |feed|
            if feed.kind == "section"
              file = feed_output_file(feed, config)
              unless claimed.add?(file)
                Logger.warn "Skipping the feed of section '#{feed.section_url}': #{file} is already published by another feed" if warn_on_collision
                next
              end
            end
            yield feed
          end
        end

        private def self.feed_output_file(feed : FeedSpec, config : Models::Config) : String
          File.join(feed.dir, safe_feed_filename(feed.custom_filename, config.feeds.type))
        end

        private def self.each_planned_feed(pages : Array(Models::Page), config : Models::Config, output_dir : String, & : FeedSpec ->) : Nil
          # `[versions] feeds = "latest"` (default): older versions publish
          # no feed entries and no section feeds; "all" restores every
          # version. Applied to the whole input so the main, section and
          # per-language feeds below all agree.
          pages = pages.select { |p| config.versions.in_feeds?(p) } if config.versions.enabled?

          # 1. Generate Main Site Feed
          if config.feeds.enabled
            # `output_suppressed`: the render phase declined to write this
            # page's file (another page owns it), so a feed entry pointing at
            # its URL is a dead link.
            site_pages = pages.select { |p| p.published_content? && !p.is_a?(Models::Section) }
            DiscoveryPages.dedupe_by_url!(site_pages)

            # Filter by section if configured for main feed
            filter_sections!(site_pages, config.feeds.sections)

            # When multilingual and default_language_only is true,
            # the main feed only contains default language pages.
            # When false, the main feed includes all languages (original behavior).
            if config.multilingual? && config.feeds.default_language_only
              default_lang = config.default_language
              site_pages.select! { |p|
                lang = p.language || default_lang
                lang == default_lang
              }
            end

            yield FeedSpec.new(site_pages, output_dir, config.feeds.filename, config.title, "", nil, "main", nil)
          end

          each_section_feed(pages, config, output_dir) { |feed| yield feed }

          # Generate language-specific feeds for non-default languages.
          # Global `[feeds] enabled = false` disables these too — per-language
          # `generate_feed` only opts OUT within a globally-enabled config.
          if config.feeds.enabled && config.multilingual?
            each_language_feed(pages, config, output_dir) { |feed| yield feed }
          end
        end

        private def self.filter_sections!(pages : Array(Models::Page), sections : Array(String)) : Nil
          return if sections.empty?
          prefixes = sections.map { |name| {name, "#{name}/"} }
          pages.select! do |page|
            prefixes.any? { |name, prefix| page.section == name || page.section.starts_with?(prefix) }
          end
        end

        private def self.each_section_feed(pages : Array(Models::Page), config : Models::Config, output_dir : String, & : FeedSpec ->) : Nil
          # Only a section that owns the output path may publish its feed.
          # A redirecting section still owns its path and its entries.
          sections = pages.compact_map do |page|
            page if page.is_a?(Models::Section) && page.generate_feeds && page.render && !page.draft && !page.unpublished && !page.output_suppressed
          end
          return if sections.empty?

          # Pre-group members only when there is a section feed to write.
          pages_by_section = {} of String => Array(Models::Page)
          pages.each do |p|
            next if !p.published_content? || p.is_a?(Models::Section)
            (pages_by_section[p.section] ||= [] of Models::Page) << p
          end

          # Sections by parent directory, for the transparent-subsection walk.
          sections_by_parent = {} of String => Array(Models::Section)
          pages.each do |p|
            next unless p.is_a?(Models::Section) && p.transparent
            next if p.section.empty?
            parent = (idx = p.section.rindex('/')) ? p.section[0, idx] : ""
            (sections_by_parent[parent] ||= [] of Models::Section) << p
          end

          sections.each do |page|
            section_pages = section_feed_pages(page, pages_by_section, sections_by_parent)

            # A section feed is a per-language surface: the section object
            # for each language carries that language's URL (e.g. /posts/
            # vs /ko/posts/), so its feed must not interleave other
            # languages. The default-language section feed follows the
            # same `default_language_only` rule as the main feed; a
            # non-default-language section feed only ever carries its own
            # language.
            if config.multilingual?
              default_lang = config.default_language
              section_lang = page.language || default_lang
              if section_lang == default_lang
                if config.feeds.default_language_only
                  section_pages.select! { |p| (p.language || default_lang) == default_lang }
                end
              else
                section_pages.select! { |p| p.language == section_lang }
              end
            end

            DiscoveryPages.dedupe_by_url!(section_pages)

            # Construct output path for section feed
            # e.g., output_dir/posts/rss.xml — sanitize + OutputGuard so a
            # custom_path of `../../outside` cannot escape the public tree
            # (HTML writers already guard; feed dirs used to skip).
            section_output_dir = feed_output_dir_for(output_dir, page.url)
            next unless section_output_dir

            feed_title = "#{config.title} - #{page.title}"

            yield FeedSpec.new(section_pages, section_output_dir, "", feed_title, page.url, feed_language(config, page.language), "section", page.url)
          end
        end

        # The section's own pages plus those bubbled up from `transparent`
        # subsections (recursively) — the same set Site#pages_for_section
        # lists in the section's `section.pages`, so the feed never omits
        # entries the section page shows. Subsections match on language and
        # version exactly like that listing.
        private def self.section_feed_pages(
          section : Models::Section,
          pages_by_section : Hash(String, Array(Models::Page)),
          sections_by_parent : Hash(String, Array(Models::Section)),
        ) : Array(Models::Page)
          result = pages_by_section[section.section]?.try(&.dup) || [] of Models::Page
          return result unless sections_by_parent.has_key?(section.section)
          visited = Set{section.section}
          queue = [section.section]
          while name = queue.shift?
            sections_by_parent[name]?.try &.each do |sub|
              next unless sub.language == section.language && sub.version.same?(section.version)
              next unless visited.add?(sub.section)
              pages_by_section[sub.section]?.try { |list| result.concat(list) }
              queue << sub.section
            end
          end
          result
        end

        # Generate per-language feeds for non-default languages.
        # Each language with generate_feed=true gets its own feed at /{lang}/rss.xml (or atom.xml).
        private def self.each_language_feed(pages : Array(Models::Page), config : Models::Config, output_dir : String, & : FeedSpec ->) : Nil
          default_lang = config.default_language

          config.languages.each do |lang_code, lang_config|
            # Skip the default language — it's already covered by the main feed
            next if lang_code == default_lang

            # Respect per-language generate_feed setting
            next unless lang_config.generate_feed

            # Filter pages for this language (single pass)
            lang_pages = pages.select { |p|
              p.published_content? && !p.is_a?(Models::Section) && p.language == lang_code
            }
            DiscoveryPages.dedupe_by_url!(lang_pages)

            # Apply section filter if configured on the main feed
            filter_sections!(lang_pages, config.feeds.sections)

            next if lang_pages.empty?

            # Build the output directory: output_dir/{lang}/
            lang_output_dir = feed_output_dir_for(output_dir, "/#{lang_code}/")
            next unless lang_output_dir

            # Build a language-specific feed title
            lang_name = lang_config.language_name
            feed_title = "#{config.title} (#{lang_name})"

            # base_path corresponds to the URL prefix for this language feed
            # e.g., "/ko/" so the self-referencing link becomes base_url/ko/rss.xml
            base_path = "/#{lang_code}/"
            # A language with pages but no homepage of its own has no
            # /{lang}/ page: the channel link points at the site root, as the
            # JSON-LD Home crumb does (Site#home_language?).
            has_home = pages.any? { |p| p.home? && p.render && !p.draft && p.language == lang_code }

            yield FeedSpec.new(lang_pages, lang_output_dir, "", feed_title, base_path, lang_code, "language", nil, has_home ? nil : "/")
          end
        end

        # For a short feed, keep only the leading entries in date/path
        # order. Bound shifts on reverse-ordered input by the small limit.
        private def self.newest_pages(pages : Array(Models::Page), limit : Int32) : Array(Models::Page)
          if 0 < limit <= 64 && pages.size > limit * 4
            top = Array(Models::Page).new(limit)
            pages.each do |page|
              if top.size == limit
                next if Utils::SortUtils.compare_by_date(page, top.last) >= 0
                top.pop
              end
              position = top.bsearch_index { |other| Utils::SortUtils.compare_by_date(page, other) < 0 }
              top.insert(position || top.size, page)
            end
            top
          else
            sorted = pages.sort { |a, b| Utils::SortUtils.compare_by_date(a, b) }
            sorted.truncate(0, limit) if 0 < limit < pages.size
            sorted
          end
        end

        def self.process_feed(
          pages : Array(Models::Page),
          config : Models::Config,
          output_dir : String,
          custom_filename : String,
          feed_title : String,
          base_path : String = "",
          verbose : Bool = false,
          language : String? = nil,
          templates : Hash(String, String)? = nil,
          renderer : Renderer? = nil,
          kind : String = "main",
          section_url : String? = nil,
          taxonomy : String? = nil,
          term : String? = nil,
          home_path : String? = nil,
          writer : Proc(String, String, Nil)? = nil,
        ) : String
          # Determine feed type and filename
          feed_type = config.feeds.type.downcase
          feed_type = "rss" unless DEFAULT_FILENAMES.has_key?(feed_type)

          # Basename only — nested components would desync the self URL from
          # the write path (basename at write, full string in build_feed_url).
          filename = safe_feed_filename(custom_filename, feed_type)

          pages = newest_pages(pages, config.feeds.limit)

          # Determine whether feed content will be plain text or HTML.
          # get_content_for_feed returns plain text when:
          # - full_content is false (uses description or 300-char summary)
          # - truncate > 0 (strips HTML and truncates)
          is_text = !config.feeds.full_content || config.feeds.truncate > 0

          # Generate feed content. A user template for the active feed type
          # (templates/rss.xml.jinja or atom.xml.jinja) overrides the built-in
          # output — the template file itself is the opt-in. When it's absent
          # the programmatic path below stays byte-identical to before.
          template_key = FEED_TEMPLATE_KEYS[feed_type]
          template_source = templates.try(&.[template_key]?)

          feed_content = if template_source && renderer
                           context = build_template_context(
                             pages, config, feed_type, filename, is_text, feed_title, base_path, language,
                             kind: kind, section_url: section_url, taxonomy: taxonomy, term: term, home_path: home_path,
                           )
                           render_feed_template(template_key, template_source, renderer, context)
                         else
                           case feed_type
                           when "atom"
                             generate_atom(pages, config, filename, is_text, feed_title, base_path, language, home_path)
                           when "json"
                             generate_json(pages, config, filename, is_text, feed_title, base_path, language, home_path)
                           else
                             # Custom writers receive an owned string. The
                             # normal RSS path can write one item at a time.
                             generate_rss(pages, config, filename, is_text, feed_title, base_path, language, home_path) if writer
                           end
                         end

          # Write feed file (filename is already basename-normalized above)
          # The directory is created here, by the writer: planning a feed
          # (`published_outputs`, `Builder#plan_urls`) touches no disk.
          Hwaro::Utils::FileSafe.mkdir_p(output_dir)
          feed_path = File.join(output_dir, filename)
          # `writer`: the caller's way to put the file down (the taxonomy
          # generator's skips the rename on a fresh tree).
          if feed_content.nil?
            Hwaro::Utils::FileSafe.atomic_write(feed_path) do |io|
              # A short latest-posts feed can fit in a fraction of the
              # default 32 KiB buffer. Scale it like small search shards.
              io.buffer_size = Math.min(io.buffer_size, 512 * pages.size.clamp(8, 64))
              write_rss(io, pages, config, filename, feed_title, base_path, language, home_path)
            end
          elsif writer
            writer.call(feed_path, feed_content)
          else
            Hwaro::Utils::FileSafe.atomic_write(feed_path, feed_content)
          end
          Logger.action :create, feed_path if verbose
          feed_path
        end

        # The language a feed declares (RSS `<language>`, Atom `xml:lang`,
        # JSON `language`): a non-default language's code. Default-language
        # feeds declare none, like the main site feed, so section and term
        # feeds under `/ko/` say `ko` exactly as `/ko/rss.xml` does.
        def self.feed_language(config : Models::Config, language : String?) : String?
          language if config.multilingual? && language && language != config.default_language
        end

        # Keep the page the build actually wrote when two pages collide on
        # one URL (path-sort-first winner, matching
        # render.cr#compute_output_url_winners). Used for main, section,
        # language, and taxonomy feeds so no surface advertises a loser.
        #
        # A page the build refused to write at all (`output_suppressed`: a
        # URL that traverses out of the output directory, a collision loser
        # already flagged upstream) is dropped first — its URL is unique, so
        # the URL dedupe alone let `/posts/../../escape/` into every section
        # and taxonomy feed while sitemap/search/llms correctly omitted it.
        def self.dedupe_by_output_url(pages : Array(Models::Page)) : Array(Models::Page)
          DiscoveryPages.dedupe_by_url!(pages.reject(&.output_suppressed))
        end

        # Config `feeds.filename` and empty custom names resolve to a single
        # basename under the feed's output directory.
        def self.safe_feed_filename(custom_filename : String, feed_type : String) : String
          if custom_filename.empty?
            DEFAULT_FILENAMES[feed_type.downcase]? || "rss.xml"
          else
            File.basename(custom_filename)
          end
        end

        # Safe subdirectory under `output_dir` for a section/lang/taxonomy
        # feed. Returns nil (and warns) when the URL escapes the public tree.
        def self.feed_output_dir_for(output_dir : String, url : String) : String?
          # Refuse-outright, like every other writer: a collapsed path would
          # put a section feed at the output root, over the site feed.
          segments, refused = Utils::PathUtils.split_safe_segments(url.lchop("/"))
          if refused
            Logger.warn "Skipping feed output outside output directory: #{url}"
            return
          end
          url_path = segments.join("/")
          candidate = url_path.empty? ? output_dir : File.join(output_dir, url_path)
          unless Utils::OutputGuard.within_output_dir?(candidate, output_dir)
            Logger.warn "Skipping feed output outside output directory: #{url}"
            return
          end
          candidate
        end

        # Render a user feed template, classifying any failure as a template
        # error (exit code 4) that names the offending key and the escape
        # hatch. Rendering happens at Generate time, far from the template's
        # edit, so a bare Crinja backtrace would be hard to attribute.
        private def self.render_feed_template(
          template_key : String,
          source : String,
          renderer : Renderer,
          context : Hash(String, Crinja::Value),
        ) : String
          renderer.call(source, context)
        rescue ex : Hwaro::HwaroError
          raise ex
        rescue ex
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_TEMPLATE,
            message: "Feed template '#{template_key}' failed to render: #{ex.message}",
            hint: "Check templates/#{template_key}.jinja; delete it to fall back to the built-in feed.",
          )
        end

        # Template context for user feed templates. Everything a feed body
        # needs is precomputed here with the same helpers the programmatic
        # generators use (URLs absolute + percent-encoded, dates normalized
        # and preformatted), so a template never has to re-derive feed
        # semantics — XML escaping via the `xml_escape` filter is the
        # template author's job.
        def self.build_template_context(
          pages : Array(Models::Page),
          config : Models::Config,
          feed_type : String,
          filename : String,
          is_text : Bool,
          feed_title : String,
          base_path : String,
          language : String?,
          *,
          kind : String,
          section_url : String?,
          taxonomy : String?,
          term : String?,
          home_path : String? = nil,
        ) : Hash(String, Crinja::Value)
          base_url, feed_url = build_feed_url(config, base_path, filename)
          home_url = feed_home_url(config, home_path || base_path)

          # Deterministic feed timestamp: newest content date across entries
          # (same rule as the Atom generator) so identical input renders
          # byte-identical output. Normalize BEFORE taking the max — the
          # timezone re-anchor can reorder instants (a date-only +09:00
          # midnight normalizes 9h forward), and the feed <updated> must
          # never be older than its newest entry's <updated>.
          newest = pages.each.compact_map { |p| (p.updated || p.date).try { |src| normalize_feed_time(src) } }.max?
          feed_updated = newest || Utils::SortUtils::FALLBACK_DATE
          feed_author = config.title.empty? ? feed_title : config.title

          # HTML fields are safe under `[templates] autoescape`: an XML feed
          # template escapes them on purpose (`| xml_escape`) or wraps them
          # in CDATA, as it always had to.
          autoescape = config.templates.autoescape
          html = ->(text : String) { Utils::CrinjaUtils.html_value(text, autoescape) }
          page_values = pages.map do |page|
            entry_src = page.updated || page.date
            entry_updated = entry_src ? normalize_feed_time(entry_src) : Utils::SortUtils::FALLBACK_DATE
            summary = summary_for_feed(page, config)
            # Full HTML is exposed even when the selected feed uses text.
            full_html = full_content_for_feed(page, config)
            content = if !config.feeds.full_content
                        summary
                      elsif config.feeds.truncate > 0
                        get_content_for_feed(page, config)
                      else
                        full_html
                      end
            Crinja.value({
              "title"           => page.title.empty? ? config.title : page.title,
              "url"             => page_full_url(page, base_url),
              "date"            => page.date,
              "updated"         => page.updated,
              "date_rfc822"     => page.date.try { |d| format_rfc822(d) },
              "date_rfc3339"    => page.date.try { |d| normalize_feed_time(d).to_rfc3339 },
              "updated_rfc3339" => entry_updated.to_rfc3339,
              "description"     => page.description,
              "summary"         => summary,
              "content"         => is_text ? content : html.call(content),
              "content_html"    => html.call(full_html),
              "content_is_html" => !is_text,
              "authors"         => page.authors,
              "image"           => page.social_image.try { |img| feed_image_url(img, base_url) },
              "categories"      => feed_categories(page),
              "section"         => page.section,
              "language"        => page.language,
            })
          end

          {
            "feed" => Crinja.value({
              "type"            => feed_type,
              "kind"            => kind,
              "title"           => feed_title,
              "description"     => config.description,
              "url"             => feed_url,
              "home_url"        => home_url,
              "base_url"        => base_url,
              "language"        => language,
              "updated"         => feed_updated,
              "updated_rfc3339" => feed_updated.to_rfc3339,
              "updated_rfc822"  => format_rfc822(feed_updated),
              "author"          => feed_author,
              "section_url"     => section_url,
              "taxonomy"        => taxonomy,
              "term"            => term,
            }),
            "pages" => Crinja::Value.new(page_values),
          } of String => Crinja::Value
        end

        # Build the self-referencing feed URL from config, base path, and filename.
        private def self.build_feed_url(config : Models::Config, base_path : String, filename : String) : {String, String}
          base_url = config.base_url.rstrip('/')
          # The writer uses a literal filename; encode it before appending
          # it to base_path, which is already a URL and may contain escapes.
          encoded_filename = URI.encode_path_segment(filename)
          feed_url_path = base_path.empty? ? encoded_filename : File.join(base_path, encoded_filename)
          # RSS/Atom require RFC 3986 URIs — percent-encode non-ASCII paths
          # (e.g. a taxonomy term feed under `/tags/한국어/`).
          feed_url = Utils::TextUtils.encode_url_path("#{base_url}/#{feed_url_path.lchop("/")}")
          {base_url, feed_url}
        end

        # The canonical HTML URL the feed represents — the site root for the
        # main feed, the section page for a section feed, or the language home
        # for a per-language feed (base_path is "/ko/" etc.). Used for the RSS
        # channel/Atom alternate <link> and as the Atom <id>, so every feed
        # points at the right page and carries a unique IRI (RFC 4287).
        private def self.feed_home_url(config : Models::Config, base_path : String) : String
          base_url = config.base_url.rstrip('/')
          # End with "/" so the channel <link> / Atom <id> match the homepage
          # canonical (base_url + "/") and the per-language branch below. When
          # base_url is empty this yields "/" rather than an empty (invalid)
          # <link> element.
          # A root section's base_path is "/", which strips to empty too.
          segment = base_path.strip("/")
          return "#{base_url}/" if segment.empty?
          Utils::TextUtils.encode_url_path("#{base_url}/#{segment}/")
        end

        # Absolutize feed-body links so RSS <content:encoded> / Atom <content>
        # render correctly in readers (which consume the HTML out of the page's
        # URL context). Falls back to the subpath-prefix pass when base_url is
        # empty (no host to absolutize against).
        private def self.absolutize_feed_html(html : String, page : Models::Page, config : Models::Config, full_url : String? = nil) : String
          base_url = config.base_url.rstrip('/')
          if base_url.empty?
            Processors::InternalLinkResolver.prefix_root_relative_links(html, config.base_url, config.base_path)
          else
            Processors::InternalLinkResolver.absolutize_links(html, full_url || page_full_url(page, base_url))
          end
        end

        # Build the full absolute URL for a page.
        private def self.page_full_url(page : Models::Page, base_url : String) : String
          path = page.url.starts_with?('/') ? page.url : "/#{page.url}"
          Utils::TextUtils.encode_url_path(base_url.empty? ? path : base_url + path)
        end

        # Convert a feed timestamp to UTC, but re-anchor a LOCAL-zone midnight
        # to UTC of the same wall-clock date. Date-only values (e.g. `date =
        # 2026-03-05`) are parsed as local midnight; a naive `.to_utc` on a
        # `+09:00` host pushes the calendar date back a day
        # (`2026-03-04T15:00:00Z`). Only the local zone, mirroring
        # FrontmatterWriter.serialize_time: an authored fixed-offset midnight
        # (`2026-03-05T00:00:00+09:00`) is a real instant, and re-anchoring it
        # published the entry nine hours late. Both RSS `<pubDate>` and Atom
        # `<updated>` route through here so the two feeds agree.
        private def self.normalize_feed_time(time : Time) : Time
          if time.location == Time::Location.local && !time.utc? &&
             time.hour == 0 && time.minute == 0 &&
             time.second == 0 && time.nanosecond == 0
            Time.utc(time.year, time.month, time.day)
          else
            begin
              time.to_utc
            rescue ArgumentError
              # The UTC instant of `0001-01-01T00:00:00+23:59` (or of a late
              # 9999 date west of UTC) is outside Time's range; `to_utc`
              # raised and took the whole build down. Clamp to the edge.
              time.year <= 1 ? Time.utc(1, 1, 1) : Time.utc(9999, 12, 31, 23, 59, 59)
            end
          end
        end

        # Format a Time as an RFC 822/2822 datetime suitable for RSS `<pubDate>`.
        # `Time#to_rfc2822` omits the leading zero on day-of-month, which some
        # readers reject; force `two_digit_day: true`.
        private def self.format_rfc822(time : Time) : String
          normalized = normalize_feed_time(time)
          String.build do |io|
            formatter = Time::Format::Formatter.new(normalized, io)
            formatter.rfc_2822(time_zone_gmt: false, two_digit_day: true)
          end
        end

        def self.generate_rss(
          pages : Array(Models::Page),
          config : Models::Config,
          filename : String,
          is_text : Bool,
          feed_title : String,
          base_path : String,
          language : String? = nil,
          home_path : String? = nil,
        ) : String
          String.build(500 + pages.size * 300) do |io|
            write_rss(io, pages, config, filename, feed_title, base_path, language, home_path)
          end
        end

        private def self.write_rss(
          str : IO,
          pages : Array(Models::Page),
          config : Models::Config,
          filename : String,
          feed_title : String,
          base_path : String,
          language : String?,
          home_path : String?,
        ) : Nil
          base_url, feed_url = build_feed_url(config, base_path, filename)
          full_content = config.feeds.full_content

          str << "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
          # Declare the `content:` namespace so we can emit
          # <content:encoded> alongside the summary <description>
          # (gh#526).
          str << "<rss version=\"2.0\" xmlns:atom=\"http://www.w3.org/2005/Atom\" xmlns:content=\"http://purl.org/rss/1.0/modules/content/\">\n"
          str << "  <channel>\n"
          str << "    <title>" << Utils::TextUtils.escape_xml(feed_title) << "</title>\n"
          str << "    <link>" << Utils::TextUtils.escape_xml(feed_home_url(config, home_path || base_path)) << "</link>\n"
          # The channel description is plain text, escaped once, as in Hugo
          # and Zola; only an item's description is read as HTML.
          str << "    <description>" << Utils::TextUtils.escape_xml(config.description) << "</description>\n"

          if language
            str << "    <language>" << Utils::TextUtils.escape_xml(language) << "</language>\n"
          end

          str << "    <atom:link href=\"" << Utils::TextUtils.escape_xml(feed_url) << "\" rel=\"self\" type=\"application/rss+xml\" />\n"

          pages.each do |page|
            str << "    <item>\n"
            # The root index commonly has an empty title; fall back to the site
            # title so the feed item is never `<title></title>` (mirrors llms.cr).
            item_title = page.title.empty? ? config.title : page.title
            str << "      <title>" << Utils::TextUtils.escape_xml(item_title) << "</title>\n"

            full_url = page_full_url(page, base_url)
            escaped_url = Utils::TextUtils.escape_xml(full_url)
            str << "      <link>" << escaped_url << "</link>\n"
            str << "      <guid>" << escaped_url << "</guid>\n"

            # `<description>` is meant to be a summary. Prefer the
            # frontmatter description, then the rendered `summary`,
            # then a truncated body (gh#526).
            # RSS readers decode the XML and then render the value as HTML,
            # so the plain-text summary is HTML-escaped before the XML pass.
            summary = summary_for_feed(page, config)
            str << "      <description>" << Utils::TextUtils.escape_xml(html_text(summary)) << "</description>\n"

            # Emit the body in `<content:encoded>` when the user opts
            # into full content (default). `feeds.truncate` applies here
            # too — it is documented as "truncate content to N characters
            # (0 = full content)" and the Atom generator already honors it
            # under full_content via get_content_for_feed, so RSS routes
            # through the same helper (truncated plain text when
            # truncate > 0, full absolutized HTML otherwise). CDATA so
            # consumers don't have to double-decode entities.
            if full_content
              encoded = get_content_for_feed(page, config, full_url)
              # truncate > 0 makes get_content_for_feed return
              # entity-DECODED plain text, but feed readers parse
              # <content:encoded> as HTML — re-escape it so a literal
              # `<` or `&` can't break rendering. The full-HTML path
              # (truncate = 0) must stay byte-identical.
              encoded = Utils::TextUtils.escape_xml(encoded) if config.feeds.truncate > 0
              unless encoded.empty?
                str << "      <content:encoded><![CDATA[" << escape_cdata(encoded) << "]]></content:encoded>\n"
              end
            end

            if pub_date = page.date
              str << "      <pubDate>" << format_rfc822(pub_date) << "</pubDate>\n"
            end

            # Frontmatter taxonomies (`tags`, `categories`, …) become
            # `<category>` elements (gh#526). RSS treats them as a
            # flat list, so we emit one per term across all
            # taxonomies. Tags first (matching the order most blogs
            # advertise), then any taxonomy values not already
            # represented.
            feed_categories(page).each do |term|
              str << "      <category>" << Utils::TextUtils.escape_xml(term) << "</category>\n"
            end

            str << "    </item>\n"
          end

          str << "  </channel>\n"
          str << "</rss>\n"
        end

        def self.generate_atom(
          pages : Array(Models::Page),
          config : Models::Config,
          filename : String,
          is_text : Bool,
          feed_title : String,
          base_path : String,
          language : String? = nil,
          home_path : String? = nil,
        ) : String
          base_url, feed_url = build_feed_url(config, base_path, filename)
          # `<id>` stays the feed's own IRI (unique per feed, need not resolve);
          # the alternate link must name a page that exists.
          home_url = feed_home_url(config, base_path)
          link_url = home_path ? feed_home_url(config, home_path) : home_url
          # Atom <updated> must be deterministic: derive it from the newest
          # content date (updated||date) across entries rather than the build
          # wall-clock, so two builds of identical input stay byte-identical.
          # Normalize BEFORE taking the max — the timezone re-anchor can
          # reorder instants (a date-only +09:00 midnight normalizes 9h
          # forward), and the feed <updated> must never be older than its
          # newest entry's <updated>. Falls back to the epoch sentinel when
          # no entry carries a date.
          newest = pages.each.compact_map { |p| (p.updated || p.date).try { |src| normalize_feed_time(src) } }.max?
          feed_updated = newest || Utils::SortUtils::FALLBACK_DATE
          # RFC 4287 §4.1.1: a feed MUST carry an author unless every entry
          # does. Emit a feed-level author unconditionally using the site title.
          feed_author = config.title.empty? ? feed_title : config.title

          String.build(500 + pages.size * 350) do |str|
            str << "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

            if language
              str << "<feed xmlns=\"http://www.w3.org/2005/Atom\" xml:lang=\"" << Utils::TextUtils.escape_xml(language) << "\">\n"
            else
              str << "<feed xmlns=\"http://www.w3.org/2005/Atom\">\n"
            end

            str << "  <title>" << Utils::TextUtils.escape_xml(feed_title) << "</title>\n"
            str << "  <link href=\"" << Utils::TextUtils.escape_xml(link_url) << "\" />\n"
            str << "  <link href=\"" << Utils::TextUtils.escape_xml(feed_url) << "\" rel=\"self\" />\n"
            str << "  <updated>"
            feed_updated.to_rfc3339(str)
            str << "</updated>\n"
            str << "  <id>" << Utils::TextUtils.escape_xml(home_url) << "</id>\n"

            unless feed_author.empty?
              str << "  <author><name>" << Utils::TextUtils.escape_xml(feed_author) << "</name></author>\n"
            end

            if !config.description.empty?
              str << "  <subtitle>" << Utils::TextUtils.escape_xml(config.description) << "</subtitle>\n"
            end

            pages.each do |page|
              str << "  <entry>\n"
              entry_title = page.title.empty? ? config.title : page.title
              str << "    <title>" << Utils::TextUtils.escape_xml(entry_title) << "</title>\n"

              full_url = page_full_url(page, base_url)
              escaped_url = Utils::TextUtils.escape_xml(full_url)
              str << "    <link href=\"" << escaped_url << "\" />\n"
              str << "    <id>" << escaped_url << "</id>\n"

              entry_src = page.updated || page.date
              entry_date = entry_src ? normalize_feed_time(entry_src) : Utils::SortUtils::FALLBACK_DATE
              str << "    <updated>"
              entry_date.to_rfc3339(str)
              str << "</updated>\n"

              # Per-entry authors (RFC 4287). Raw author ids; the feed-level
              # author above guarantees validity for entries that carry none.
              page.authors.each do |author|
                next if author.strip.empty?
                str << "    <author><name>" << Utils::TextUtils.escape_xml(author) << "</name></author>\n"
              end

              # Frontmatter taxonomies become Atom <category> elements,
              # mirroring the RSS feed's per-term <category> output (gh#526).
              feed_categories(page).each do |term|
                str << "    <category term=\"" << Utils::TextUtils.escape_xml(term) << "\" />\n"
              end

              content = get_content_for_feed(page, config, full_url)
              content_type = is_text ? "text" : "html"
              str << "    <content type=\"" << content_type << "\">"
              Utils::TextUtils.escape_xml(content, str)
              str << "</content>\n"

              str << "  </entry>\n"
            end

            str << "</feed>\n"
          end
        end

        # JSON Feed 1.1 (https://www.jsonfeed.org/version/1.1/). Same inputs
        # and helpers as the RSS/Atom writers: `summary` mirrors RSS
        # `<description>`, and the body follows Atom's `<content>` choice —
        # `content_html` for full HTML, `content_text` when `full_content` is
        # off or `truncate` > 0 (an item must carry one of the two).
        def self.generate_json(
          pages : Array(Models::Page),
          config : Models::Config,
          filename : String,
          is_text : Bool,
          feed_title : String,
          base_path : String,
          language : String? = nil,
          home_path : String? = nil,
        ) : String
          base_url, feed_url = build_feed_url(config, base_path, filename)
          content_key = is_text ? "content_text" : "content_html"

          String.build do |io|
            JSON.build(io, indent: "  ") do |j|
              j.object do
                j.field "version", "https://jsonfeed.org/version/1.1"
                j.field "title", feed_title
                j.field "home_page_url", feed_home_url(config, home_path || base_path)
                j.field "feed_url", feed_url
                j.field "description", config.description unless config.description.empty?
                j.field "language", language if language
                j.field "items" do
                  j.array do
                    pages.each do |page|
                      full_url = page_full_url(page, base_url)
                      j.object do
                        j.field "id", full_url
                        j.field "url", full_url
                        j.field "title", page.title.empty? ? config.title : page.title
                        summary = summary_for_feed(page, config)
                        j.field content_key, config.feeds.full_content ? get_content_for_feed(page, config, full_url) : summary
                        j.field "summary", summary unless summary.empty?
                        if image = page.social_image
                          j.field "image", feed_image_url(image, base_url)
                        end
                        page.date.try { |d| j.field "date_published", normalize_feed_time(d).to_rfc3339 }
                        page.updated.try { |d| j.field "date_modified", normalize_feed_time(d).to_rfc3339 }
                        if page.authors.any? { |name| !name.strip.empty? }
                          j.field "authors" do
                            j.array do
                              page.authors.each do |name|
                                j.object { j.field "name", name } unless name.strip.empty?
                              end
                            end
                          end
                        end
                        tags = feed_categories(page)
                        j.field "tags", tags unless tags.empty?
                      end
                    end
                  end
                end
              end
            end
            io << '\n'
          end
        end

        # A page image as an absolute URL: external URLs as written, a site
        # path under base_url with its path percent-encoded (og:image rules).
        private def self.feed_image_url(image : String, base_url : String) : String
          return image if Processors::InternalLinkResolver.has_own_origin?(image)
          "#{base_url}#{Utils::PathUtils.root_relative(Utils::TextUtils.encode_url_path_keep_query(image))}"
        end

        # Summary text for `<description>` / atom `<summary>`. Prefers
        # frontmatter `description`, falls back to a plain-text rendering of
        # the `<!-- more -->` summary, then the automatic summary, and
        # finally to a plain-text excerpt of the body (gh#526). The summary
        # is stripped of markup so raw markdown (`##` headings, code fences,
        # math) never leaks into the feed `<description>` (gh#491).
        private def self.summary_for_feed(page : Models::Page, config : Models::Config) : String
          if desc = page.description
            return desc unless desc.empty?
          end

          limit = config.feeds.truncate > 0 ? config.feeds.truncate : 300

          if summary_html = page.summary_html
            text = Utils::TextUtils.html_to_plain_text(summary_html)
            return truncate_for_feed(text, limit) unless text.empty?
          end

          # Automatic summary (`[content] summary_length`): prose-only
          # excerpt of the body, the same text listings show. Still bounded
          # by the feed's own `truncate` limit.
          if auto = page.auto_summary
            return truncate_for_feed(auto, limit)
          end

          # Fall back to a stripped + truncated body. Prefer the
          # already-rendered HTML; degrade to the raw markdown only if
          # render hasn't run.
          html = page.content.empty? ? rendered_body_fallback(page, config) : page.content
          text = Utils::TextUtils.html_to_plain_text(html)
          truncate_for_feed(text, limit)
        end

        # Markdown-render a page body for feed use when the Render phase
        # didn't populate `page.content` (cache-hit pages on warm --cache
        # builds, streaming mode). Passes the site's markdown options so
        # the fallback matches rendered-page fidelity — notably safe-mode
        # HTML stripping and emoji.
        private def self.rendered_body_fallback(page : Models::Page, config : Models::Config) : String
          md = config.markdown
          hooks = Content::Processors::RenderHooks.fallback_context(page, config)
          Processor::Markdown.render_body_cached(page.raw_content, safe: md.safe, emoji: md.emoji, lazy_loading: md.lazy_loading, markdown_config: md,
            hooks: hooks, hooks_key: "#{page.url}:#{page.language}")
        end

        # Hard-truncate plain text to `limit` characters with an ellipsis.
        private def self.truncate_for_feed(text : String, limit : Int32) : String
          text.size > limit ? "#{Utils::TextUtils.safe_prefix(text, limit)}..." : text
        end

        # Full HTML body suitable for `<content:encoded>` / atom
        # `<content type="html">`. Uses the already-rendered HTML when
        # available so we don't pay for a second markdown pass per page
        # (gh#526).
        private def self.full_content_for_feed(page : Models::Page, config : Models::Config) : String
          html = page.content.empty? ? rendered_body_fallback(page, config) : page.content
          # Absolutize body links so <content:encoded> resolves out of page
          # context (root-relative AND document-relative). On an incremental
          # (--cache) build the render phase only rewrites links for pages it
          # re-renders; doing it here keeps the feed correct regardless of
          # cache state.
          absolutize_feed_html(html, page, config)
        end

        # Collect taxonomy terms that should appear as `<category>`
        # elements in the feed: `tags` first, then every other
        # taxonomy's terms not already emitted (gh#526). Deduplicated
        # while preserving order so the feed mirrors how the post
        # advertises itself.
        private def self.feed_categories(page : Models::Page) : Array(String)
          tags = page.tags
          return tags if page.taxonomies.empty? && (tags.empty? || (tags.size == 1 && !tags.first.empty?))
          categories = tags.dup
          page.taxonomies.each_value { |terms| categories.concat(terms) }
          categories.reject!(&.empty?)
          categories.size > 1 ? categories.uniq! : categories
        end

        # Plain text as HTML text (`&`, `<`, `>` only, so quotes keep their
        # bytes): an RSS `<description>` is HTML once the XML is decoded.
        private def self.html_text(text : String) : String
          bytes = text.to_slice
          return text unless bytes.index('&'.ord.to_u8) || bytes.index('<'.ord.to_u8) || bytes.index('>'.ord.to_u8)
          text.gsub({'&' => "&amp;", '<' => "&lt;", '>' => "&gt;"})
        end

        # Escape `]]>` so a body containing it can't terminate the CDATA
        # section early. Replaces `]]>` with `]]]]><![CDATA[>` (the
        # standard escape) so the run-on CDATA stays valid.
        private def self.escape_cdata(text : String) : String
          # XML 1.0 forbids these C0 controls even inside CDATA (escape_xml
          # drops them for every other element), so one stray form feed
          # would make the whole feed unparseable.
          clean = text.gsub(/[\x00-\x08\x0B\x0C\x0E-\x1F\x{FFFE}\x{FFFF}]/, "")
          clean.byte_index(']') ? clean.gsub("]]>", "]]]]><![CDATA[>") : clean
        end

        private def self.get_content_for_feed(page : Models::Page, config : Models::Config, full_url : String? = nil) : String
          # Not full content: the same summary RSS `<description>` carries
          # (front matter description, then the `<!-- more -->` summary,
          # the automatic summary, a truncated body). A 300-char cut of the
          # whole body published past the more-marker in Atom and JSON.
          return summary_for_feed(page, config) unless config.feeds.full_content
          truncate = config.feeds.truncate

          # Reuse already-rendered HTML from the Render phase when available,
          # avoiding an expensive duplicate Markdown → HTML conversion.
          html_content = if !page.content.empty?
                           page.content
                         else
                           rendered_body_fallback(page, config)
                         end

          # Truncate if needed
          if truncate > 0
            # Strip HTML tags to get plain text for safe truncation, then decode
            # entities: this plain-text branch ends up in a `type="text"` Atom
            # element (and an RSS description), which consumers decode exactly
            # once — leaving `&amp;` here would double-escape to `&amp;amp;`.
            # Mirrors summary_for_feed's HTML.unescape.
            text_content = HTML.unescape(Utils::TextUtils.strip_html(html_content))
            if text_content.size > truncate
              Utils::TextUtils.safe_prefix(text_content, truncate) + "..."
            else
              text_content # Return plain text even if not truncated for consistency
            end
          else
            # Full HTML (Atom <content type="html">). Absolutize body links so
            # they resolve out of page context, matching full_content_for_feed
            # on the RSS path.
            absolutize_feed_html(html_content, page, config, full_url)
          end
        end
      end
    end
  end
end
