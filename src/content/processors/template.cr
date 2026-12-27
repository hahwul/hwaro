# Template processor for Hwaro using Crinja (Jinja2) template engine
#
# This processor handles Jinja2-style templates with support for:
# - Variable interpolation: {{ variable }}
# - Control structures: {% if %}, {% for %}, {% endif %}, {% endfor %}
# - Filters: {{ value | filter }}
# - Template inheritance: {% extends %}, {% block %}
# - Includes: {% include %}
# - Macros: {% macro %}
#
# For full Jinja2 syntax documentation, see:
# https://jinja.palletsprojects.com/en/3.1.x/templates/
# https://github.com/straight-shoota/crinja

require "csv"
require "crinja"
require "digest/md5"
require "./filters/*"
require "../../utils/crinja_utils"
require "../../models/page_index"

module Hwaro
  module Content
    module Processors
      # Template Engine wrapper for Crinja
      class TemplateEngine
        getter env : Crinja

        # Fails closed: an engine built without saying otherwise escapes, as a
        # site does by default. Build paths pass the config value.
        def initialize(autoescape : Bool = Models::TemplatesConfig.new.autoescape)
          @env = Crinja.new
          TemplateEngine.configure_autoescape(@env, autoescape)
          stock_filters = @env.filters.each.to_h
          stock_functions = @env.functions.each.to_h
          register_custom_filters
          register_custom_tests
          register_custom_functions
          warn_on_unknown_kwargs(@env.filters, stock_filters, "filter")
          warn_on_unknown_kwargs(@env.functions, stock_functions, "function")
        end

        # Output types whose templates HTML-escape when `[templates]
        # autoescape` is on, and those that never do, by the template file's
        # extension (`.jinja`/`.j2`/`.jinja2` stripped first: `page.json.jinja`
        # is JSON). Any other name — `page.html`'s `.j2`/`.jinja`/`.ecr`
        # siblings, which carry no type — and a template compiled from a
        # string (built-in shortcodes, feed templates) escapes: hwaro renders
        # HTML unless it knows otherwise. A template that must not escape
        # whatever its name sets `Crinja::Template#__no_autoescape`.
        AUTOESCAPE_EXTENSIONS    = %w[html htm xhtml xml svg rss atom]
        NO_AUTOESCAPE_EXTENSIONS = %w[json txt csv js mjs css md markdown]

        # Apply `[templates] autoescape` to `env`. Off is Crinja's "never".
        def self.configure_autoescape(env : Crinja, enabled : Bool) : Nil
          rule = env.config.autoescape
          rule.enabled_extensions = enabled ? AUTOESCAPE_EXTENSIONS : [] of String
          rule.disabled_extensions = enabled ? NO_AUTOESCAPE_EXTENSIONS : [] of String
          rule.default = enabled
          rule.default_for_string = enabled
        end

        # A keyword argument that one of hwaro's own filters or functions
        # does not take (`get_page(pth=...)`, `truncate_words(9, ending="…")`)
        # was silently ignored, so the call fell back to its default. Each
        # one now logs a warning naming it, once per build; the output is
        # unchanged. Crinja's stock filters (`stock`) are left alone.
        private def warn_on_unknown_kwargs(library, stock, kind : String) : Nil
          own = [] of {String, Crinja::Callable::Instance}
          library.each do |name, feature|
            own << {name, feature} if feature.is_a?(Crinja::Callable::Instance) && stock[name]? != feature
          end
          own.each { |name, feature| library[name] = TemplateEngine.kwargs_checked(name, kind, feature) }
        end

        def self.kwargs_checked(name : String, kind : String, feature : Crinja::Callable::Instance) : Crinja::Callable::Instance
          defaults = feature.defaults
          inner = feature.proc
          check = ->(arguments : Crinja::Arguments) do
            arguments.kwargs.each_key do |key|
              next if defaults.has_key?(key)
              first = @@load_data_mutex.synchronize { @@load_data_warned.add?("kwarg:#{kind}:#{name}:#{key}") }
              next unless first
              takes = defaults.empty? ? "it takes none" : "it takes: #{defaults.keys.join(", ")}"
              Logger.warn "The #{name} #{kind} has no argument '#{key}'; it is ignored (#{takes})."
            end
            inner.call(arguments)
          end
          Crinja::Callable::Instance.new(check, defaults, feature.name)
        end

        # Register custom filters specific to Hwaro
        private def register_custom_filters
          Filters::DateFilters.register(@env)
          Filters::StringFilters.register(@env)
          Filters::UrlFilters.register(@env)
          Filters::HtmlFilters.register(@env)
          Filters::CollectionFilters.register(@env)
          Filters::MathFilters.register(@env)
          Filters::I18nFilters.register(@env)
          Filters::MiscFilters.register(@env)
          Filters::MenuFilters.register(@env)
        end

        # Shared body for the `empty`/`present` Crinja tests.
        private def value_empty?(value : Crinja::Raw) : Bool
          Filters::CollectionFilters.blank?(value)
        end

        # Register custom tests
        private def register_custom_tests
          # Test if a string starts with a prefix
          # Usage: {% if page_url is startswith("/blog/") %}
          @env.tests["startswith"] = Crinja.test do
            prefix = arguments.varargs.first?.try(&.to_s) || ""
            target.to_s.starts_with?(prefix)
          end

          # Test if a string ends with a suffix
          # Usage: {% if page_title is endswith("!") %}
          @env.tests["endswith"] = Crinja.test do
            suffix = arguments.varargs.first?.try(&.to_s) || ""
            target.to_s.ends_with?(suffix)
          end

          # Test if a string contains a substring, or a list/mapping an
          # element/key (the `in` operator's rules, not the list's text)
          # Usage: {% if page_url is containing("products") %}
          @env.tests["containing"] = Crinja.test do
            needle = arguments.varargs.first? || Crinja::Value.new("")
            if target.iterable?
              Crinja::Operator.member?(needle, target)
            else
              target.to_s.includes?(needle.to_s)
            end
          end

          # Test if value is empty (string, array, hash)
          @env.tests["empty"] = Crinja.test do
            value_empty?(target.raw)
          end

          # Test if value is present (not empty and not nil)
          @env.tests["present"] = Crinja.test do
            !value_empty?(target.raw)
          end

          # Test if a string matches a regex
          # Usage: {% if asset is matching("[.](jpg|png)$") %}
          @env.tests["matching"] = Crinja.test do
            regex_str = arguments.varargs.first?.try(&.to_s) || ""
            begin
              target.to_s.matches?(Filters::StringFilters.regex(regex_str))
            rescue ArgumentError
              false
            end
          end
        end

        # Register custom functions
        private def register_custom_functions
          register_now_function
          register_url_for_function
          register_lookup_functions
          register_image_function
          register_data_function
          register_asset_functions
          register_env_function
        end

        private def register_now_function
          # now() function - returns current time
          @env.functions["now"] = Crinja.function({format: nil, locale: nil}) do
            format = arguments["format"]
            # An undefined variable is no format, like `none`. The default
            # format prints no names, so its locale is never looked up (an
            # unknown one does not warn).
            default = format.none? || format.undefined?
            format = default ? CLOCK_DEFAULT_FORMAT : format.to_s
            locale = default ? "" : Filters::DateFilters.locale_arg(arguments["locale"])
            # The page is only as fresh as this format's text: a `--cache`
            # build re-renders it once the formatted clock moves.
            TemplateEngine.record_clock_read(format)
            # Same guard as the `date` filter: a malformed format string
            # (`now(format="%")`) makes Crystal's `Time#to_s` raise a bare
            # `IndexError`, which is not a `Crinja::Error` and so kills the
            # build with `Index out of bounds` and no template file:line.
            Crinja::Value.new(Filters::DateFilters.format_time(Time.local, format, locale))
          end
        end

        private def register_url_for_function
          # url_for() function - generate URL for a path
          @env.functions["url_for"] = Crinja.function({path: ""}) do
            # A pre-escaped SafeString path (a render-hook `destination`) is
            # unescaped first so the returned URL is escaped exactly once when
            # printed, not `&amp;amp;` (see UrlFilters.url_text).
            path = Filters::UrlFilters.url_text(arguments["path"], env)
            # A `page.assets` entry names the content file; it publishes next
            # to its page.
            path = TemplateEngine.published_asset_url(env, path) || path
            base_url = env.resolve("base_url").to_s
            Crinja::Value.new(Filters::UrlFilters.absolutize(path, base_url))
          end

          # get_url() function - alias for url_for to match
          @env.functions["get_url"] = @env.functions["url_for"]
        end

        private def register_lookup_functions
          # get_page() function - get page data by path
          # Usage: {% set about = get_page(path="about.md") %}
          #        {{ about.title }}
          @env.functions["get_page"] = Crinja.function({path: ""}) do
            path_arg = arguments["path"].to_s
            pages_map = env.resolve("__pages_by_path__")
            case index = pages_map.raw
            when Models::PageIndex::Lookup
              return index.resolve(path_arg) || Crinja::Value.new(nil)
            when Models::PageIndex::Values
              return index.resolve(path_arg) || Crinja::Value.new(nil)
            end
            # Explicit dictionaries (including caller-supplied contexts).
            path_arg = path_arg.unicode_normalize(:nfc) unless path_arg.ascii_only?

            if !pages_map.raw.nil? && pages_map.raw.is_a?(Hash)
              raw_map = pages_map.raw.as(Hash)
              if found = raw_map[path_arg]?
                return found
              elsif found = raw_map["/#{path_arg.chomp(".markdown").chomp(".md")}/"]?
                return found
              end
              # If map is present but page not found, return nil (miss)
              # This avoids falling back to linear search on miss when we have the index.
              return Crinja::Value.new(nil)
            end

            # Fallback to linear search O(N) if map is not available
            pages_val = env.resolve("__all_pages__")
            result = Crinja::Value.new(nil)

            raw_pages = pages_val.raw
            if raw_pages.is_a?(Array)
              raw_pages.each do |page_val|
                # Handle Crinja::Value wrapping a Hash
                raw_page = page_val.raw
                if raw_page.is_a?(Hash)
                  page_path = raw_page["path"]?.try(&.to_s) || ""
                  page_url = raw_page["url"]?.try(&.to_s) || ""

                  if page_path == path_arg || page_url == path_arg || page_url == "/#{path_arg.chomp(".markdown").chomp(".md")}/"
                    result = page_val
                    break
                  end
                end
              end
            end

            result
          end

          # get_section() function - get section data by path
          # Usage: {% set blog = get_section(path="blog/_index.md") %}
          #        {% for page in blog.pages %}
          @env.functions["get_section"] = Crinja.function({path: ""}) do
            path_arg = arguments["path"].to_s
            path_arg = path_arg.unicode_normalize(:nfc) unless path_arg.ascii_only?
            # "blog", "/blog", "blog/" and "/blog/" all name the same section:
            # each map is tried with the argument, the URL, then the bare
            # name, so a ko page's "/blog" finds the ko section (url
            # /ko/blog/) rather than falling through to the en one whose URL
            # is "/blog/", while a URL still wins over another section's name.
            name_key = path_arg.strip('/')
            url_key = "/#{name_key}/"

            # A section name can occur in every language variant. Resolve an
            # ambiguous name in the current page's language before falling
            # back to the default language or the legacy site-wide map.
            language_maps = env.resolve("__sections_by_key_by_lang__").raw
            if language_maps.is_a?(Hash)
              language = env.resolve("page_language").to_s
              default_language = env.resolve("_i18n_default_language").to_s
              languages = [] of String
              languages << language unless language.empty?
              languages << default_language unless default_language.empty? || languages.includes?(default_language)

              languages.each do |candidate|
                next unless candidate_map = language_maps[candidate]?
                next unless candidate_map.raw.is_a?(Hash)
                raw_candidate_map = candidate_map.raw.as(Hash)
                if found = raw_candidate_map[path_arg]? || raw_candidate_map[url_key]? || raw_candidate_map[name_key]?
                  return found
                end
              end
            end

            # Optimised O(1) lookup via __sections_by_key__ map
            sections_map = env.resolve("__sections_by_key__")
            if !sections_map.raw.nil? && sections_map.raw.is_a?(Hash)
              raw_map = sections_map.raw.as(Hash)
              found = raw_map[path_arg]? || raw_map[url_key]? || raw_map[name_key]?
              found || Crinja::Value.new(nil)
            else
              # Fallback to linear search O(N) if map is not available
              sections_val = env.resolve("__all_sections__")
              result = Crinja::Value.new(nil)

              raw_sections = sections_val.raw
              if raw_sections.is_a?(Array)
                raw_sections.each do |section_val|
                  if section_val.is_a?(Hash)
                    section_path = section_val["path"]?.try(&.to_s) || ""
                    section_name = section_val["name"]?.try(&.to_s) || ""
                    section_url = section_val["url"]?.try(&.to_s) || ""

                    if section_path == path_arg || section_name == path_arg || section_url == url_key
                      result = Crinja::Value.new(section_val)
                      break
                    end
                  end
                end
              end

              result
            end
          end

          # get_taxonomy() function - get taxonomy terms and their pages
          # Usage: {% set tags = get_taxonomy(kind="tags") %}
          #        {% for term in tags.items %}
          @env.functions["get_taxonomy"] = Crinja.function({kind: ""}) do
            kind = arguments["kind"].to_s
            taxonomies_val = env.resolve("__taxonomies__")

            result = Crinja::Value.new(nil)

            raw_taxonomies = taxonomies_val.raw
            if raw_taxonomies.is_a?(Hash)
              if taxonomy_val = raw_taxonomies[kind]?
                result = Crinja::Value.new(taxonomy_val)
              end
            end

            result
          end

          # get_menu() function - get a named menu's resolved entry tree.
          # Usage: {% for item in get_menu(name="main") %}
          # Resolves against the CURRENT page's language (falling back to
          # the site's default language), so the same template renders each
          # language's own menu — unlike `site.menus`, which is fixed to the
          # default language. Returns an empty array (not nil) for an unknown
          # or unregistered menu name, so `{% for %}` never errors.
          @env.functions["get_menu"] = Crinja.function({name: ""}) do
            menu_name = arguments["name"].to_s
            lang = env.resolve("page_language").to_s
            default_lang = env.resolve("_i18n_default_language").to_s

            menus_val = env.resolve("__menus__")
            # Versioned page: its version's own menu set (`__menus_v__` is
            # {version name => {lang => menus}}, built by the render phase)
            # replaces the site-wide set, so registrations from another
            # version never leak into this page's nav.
            page_version = env.resolve("page_version")
            unless page_version.undefined? || page_version.raw.nil?
              versioned = env.resolve("__menus_v__").raw
              if versioned.is_a?(Hash) && (own = versioned[page_version.to_s]?)
                menus_val = own
              end
            end
            result = Crinja::Value.new([] of Crinja::Value)

            raw_menus = menus_val.raw
            if raw_menus.is_a?(Hash)
              lang_menus = raw_menus[lang]?.try(&.raw)
              found = lang_menus[menu_name]? if lang_menus.is_a?(Hash)

              if !found && lang != default_lang
                default_menus = raw_menus[default_lang]?.try(&.raw)
                found = default_menus[menu_name]? if default_menus.is_a?(Hash)
              end

              result = found if found
            end

            result
          end

          # get_taxonomy_url() function - get URL for a taxonomy term
          # Usage: {{ get_taxonomy_url(kind="tags", term="crystal") }}
          @env.functions["get_taxonomy_url"] = Crinja.function({kind: "", term: ""}) do
            kind = arguments["kind"].to_s
            term = arguments["term"].to_s
            base_url = env.resolve("base_url").to_s

            # Resolve the slug from the disambiguated term→slug map built in
            # build_global_vars, so a collision (e.g. "C++"/"C#" → "c") links to
            # the SAME unique path the taxonomy generator wrote, not a shared
            # base slug. Fall back to safe_slugify when the map is absent or the
            # term is unknown — plain slugify("🎉") is "" → "/tags//" (a dead
            # double-slash link), so safe_slugify is the right fallback.
            # A multilingual site writes `/<lang>/<taxonomy>/<slug>/` term pages
            # for every non-default language that enables the taxonomy. Prefer
            # the CURRENT page's language when such a page exists: the root
            # `/tags/<slug>/` either 404s (term present only in that language) or
            # lands the reader on the default language's listing.
            # `__taxonomy_lang_slugs__` only carries terms the generator actually
            # wrote, so a miss safely falls through to the root URL below.
            lang = env.resolve("page_language").to_s
            default_lang = env.resolve("_i18n_default_language").to_s
            lang_prefix = ""
            slug = nil

            if !lang.empty? && lang != default_lang
              lang_raw = env.resolve("__taxonomy_lang_slugs__").raw
              if lang_raw.is_a?(Hash) && (per_lang = lang_raw[lang]?)
                per_lang_raw = per_lang.raw
                if per_lang_raw.is_a?(Hash) && (kind_map = per_lang_raw[kind]?)
                  kind_raw = kind_map.raw
                  if kind_raw.is_a?(Hash) && (mapped = kind_raw[term]?)
                    slug = mapped.to_s
                    lang_prefix = "/#{lang}"
                  end
                end
              end
            end

            unless slug
              slugs_raw = env.resolve("__taxonomy_slugs__").raw
              if slugs_raw.is_a?(Hash)
                if kind_map = slugs_raw[kind]?
                  kind_raw = kind_map.raw
                  if kind_raw.is_a?(Hash)
                    if mapped = kind_raw[term]?
                      slug = mapped.to_s
                    end
                  end
                end
              end
            end
            slug ||= Utils::TextUtils.safe_slugify(term)

            url = "#{lang_prefix}/#{kind}/#{slug}/"
            Crinja::Value.new(base_url.rstrip("/") + url)
          end
        end

        private def register_image_function
          # resize_image() function - returns URL to a resized image variant
          # Usage: {{ resize_image(path="/images/photo.jpg", width=800).url }}
          # Returns object with:
          #   - url: URL to the resized variant (or original if not available)
          #   - width: the variant's actual width, falling back to the
          #     requested one when no variant exists (0 if not specified)
          #   - height: requested height (0 if not specified)
          # `width` is the variant's, not the request's: variants are never
          # upscaled, so `width=1024` against a 900px source resolves to the
          # 900px file — and the documented `<img width="{{ img.width }}">`
          # then told the browser 1024, laying out the image at the wrong
          # size. `height` stays the requested value: the resize map is
          # rebuilt from variant FILENAMES on warm builds (`_320w.png`), so a
          # real height is not recoverable without decoding every image.
          #
          # `op="fill"` (cover the box, crop to it) and `op="crop"` (cut the
          # box out unscaled) write a dedicated variant at render time,
          # positioned by `anchor`; `width`/`height` are then the written
          # file's. See ImageHooks.op_variant.
          #
          # `format="webp"` picks the WebP copy instead: for `fit` the
          # pre-generated variant (`[image_processing] formats`), falling
          # back to the source-format one when there is none; for `fill` /
          # `crop` the variant is written as WebP.
          @env.functions["resize_image"] = Crinja.function({path: "", width: 0, height: 0, op: "fit", anchor: "center", format: "auto"}) do
            path = arguments["path"].to_s
            # Lenient coercion: shortcode arguments are always Strings, so a
            # `width="800"` forwarded from `{% img(width="800") %}` must resize
            # rather than raise Crinja::TypeError and abort the page.
            width = Utils::CrinjaUtils.to_count(arguments["width"])
            height = Utils::CrinjaUtils.to_count(arguments["height"])
            op = arguments["op"].to_s
            anchor = arguments["anchor"].to_s
            unless Processors::ImageProcessor::RESIZE_OPS.includes?(op)
              raise Crinja::RuntimeError.new("resize_image: unknown op #{op.inspect} (expected one of: #{Processors::ImageProcessor::RESIZE_OPS.join(", ")})")
            end
            unless Processors::ImageProcessor::ANCHORS.includes?(anchor)
              raise Crinja::RuntimeError.new("resize_image: unknown anchor #{anchor.inspect} (expected one of: #{Processors::ImageProcessor::ANCHORS.join(", ")})")
            end
            if op != "fit" && (width <= 0 || height <= 0)
              raise Crinja::RuntimeError.new("resize_image: op=#{op.inspect} needs both width and height")
            end
            # Case-insensitive like `[image_processing] formats`.
            format = arguments["format"].to_s.strip.downcase
            unless format == "auto" || Models::ImageProcessingConfig::VALID_FORMATS.includes?(format)
              raise Crinja::RuntimeError.new("resize_image: unknown format #{format.inspect} (expected one of: auto, #{Models::ImageProcessingConfig::VALID_FORMATS.join(", ")})")
            end
            variant_format = format == "auto" ? nil : format

            base_url = env.resolve("base_url").to_s

            # A remote image (`page.image` is often a full URL) is never
            # processed; hand it back as written instead of rooting it under
            # base_url as `/https%3A//cdn…`.
            if Filters::UrlFilters.has_own_origin?(path)
              return Crinja::Value.new({
                "url"            => Crinja::Value.new(path),
                "width"          => Crinja::Value.new(width),
                "height"         => Crinja::Value.new(height),
                "lqip"           => Crinja::Value.new(""),
                "dominant_color" => Crinja::Value.new(""),
              })
            end

            # Normalize path to start with /. The resize/LQIP maps are keyed by
            # the decoded filesystem path, so decode any percent-encoding from
            # the incoming URL before the lookup; the returned variant is
            # re-encoded below so the emitted .url is a valid href.
            #
            # A `?query` / `#fragment` (cache-busted `page.image` values) is not
            # part of the file: it is cut off before the lookup and re-appended,
            # as written, to whichever URL comes back. `.`/`..` segments are
            # collapsed so the variant's name, output file and returned URL are
            # all canonical (no stray `public/sub/` for `/sub/../photo.jpg`).
            suffix_at = path.index(/[?#]/)
            suffix = suffix_at ? path[suffix_at..] : ""
            file_path = suffix_at ? path[0, suffix_at] : path
            normalized = URI.decode(TemplateEngine.bundle_image_url(env, file_path) || TemplateEngine.published_asset_url(env, file_path) || (file_path.starts_with?("/") ? file_path : "/#{file_path}"))
            normalized = Path.posix(normalized).normalize.to_s unless normalized.includes?('\0')

            if op != "fit"
              source = Content::Hooks::ImageHooks.resolve_source(normalized)
              TemplateEngine.record_file_read(source || File.join("static", normalized))
              page_path = env.resolve("__page_path__").raw.as?(String)
              made = source.try { |src| Content::Hooks::ImageHooks.op_variant(normalized, src, width, height, op, anchor, page_path, variant_format) }
              return Crinja::Value.new({
                "url"    => Crinja::Value.new(base_url.rstrip("/") + URI.encode_path(made.try(&.[0]) || normalized) + suffix),
                "width"  => Crinja::Value.new(made.try(&.[1]) || width),
                "height" => Crinja::Value.new(made.try(&.[2]) || height),
                # LQIP describes the whole source image, not the cropped box.
                "lqip"           => Crinja::Value.new(""),
                "dominant_color" => Crinja::Value.new(""),
              })
            end

            # The variant set, width and LQIP colour all follow the SOURCE
            # image's bytes. An image no resize job covered (a missing file)
            # is recorded at its static/ location, so one that appears there
            # later re-renders the page too.
            # Serve re-renders the page too: its LQIP / dominant colour are
            # printed data (see ImageHooks.watch_render_source).
            if Content::Hooks::ImageHooks.processing_active?
              Content::Hooks::ImageHooks.watch_render_source(normalized) { |src| TemplateEngine.record_file_read(src) }
            end

            # Try to find a resized variant from the image hooks map
            variant = if width > 0
                        variant_format.try { |f| Content::Hooks::ImageHooks.find_closest_variant(normalized, width, f) } ||
                          Content::Hooks::ImageHooks.find_closest_variant(normalized, width)
                      end

            final_url = if resized = variant
                          base_url.rstrip("/") + URI.encode_path(resized[1]) + suffix
                        else
                          base_url.rstrip("/") + URI.encode_path(normalized) + suffix
                        end
            actual_width = variant.try(&.[0]) || width

            # Look up LQIP data
            lqip_data = Content::Hooks::ImageHooks.find_lqip(normalized)
            lqip_value = lqip_data.try { |d| d["lqip"]? } || ""
            dominant_color_value = lqip_data.try { |d| d["dominant_color"]? } || ""

            Crinja::Value.new({
              "url"            => Crinja::Value.new(final_url),
              "width"          => Crinja::Value.new(actual_width),
              "height"         => Crinja::Value.new(height),
              "lqip"           => Crinja::Value.new(lqip_value),
              "dominant_color" => Crinja::Value.new(dominant_color_value),
            })
          end
        end

        # A relative `resize_image` path naming one of the current page's
        # bundle files (`image = "cover.png"` beside `index.md`) is published
        # under the page's URL, as relative images in its body and its
        # og:image (`Page#social_image`) are; rooting it at `/cover.png`
        # found no variant and emitted a 404. nil for anything else.
        def self.bundle_image_url(env : Crinja, path : String) : String?
          return if path.empty? || path.starts_with?('/') || path.includes?('\0')
          own = Path.posix(path).normalize.to_s
          return if Utils::PathUtils.escapes_parent?(own)
          page = env.resolve("page")
          return unless page.mapping?
          url = page["url"].to_s
          source = env.resolve("__page_path__").to_s
          assets = page["assets"]
          return if url.empty? || source.empty? || !assets.iterable?
          dir = File.dirname(source)
          wanted = dir == "." ? own : "#{dir}/#{own}"
          assets.each { |asset| return "#{url.rstrip('/')}/#{own}" if asset.to_s == wanted }
          nil
        end

        # The URL a `page.assets` entry (content path) is published at, next
        # to its page (Render#bundle_asset_urls); nil for anything else.
        # Recorded as a render read, hit or miss: the answer moves with the
        # owning page's slug/path and with the bundle's file list.
        def self.published_asset_url(env : Crinja, path : String) : String?
          record_render_read(BUNDLE_ASSET_READ_PREFIX + path) unless path.empty? || path.starts_with?('/') || path.includes?("://")
          assets = env.resolve("__bundle_asset_urls__").raw
          assets[path]?.try(&.to_s) if assets.is_a?(Hash)
        end

        # Inputs a render read from OUTSIDE the tracked tree, recorded so a
        # `--cache` build can tell when they move: `env()` names, `load_data()`
        # files and `resize_image()` source images. None of them is in any
        # cache key (they are read mid-render, per call), so a cached page kept
        # the old analytics ID / data row / image variant for as long as its
        # own source stayed untouched. Keys are `"env:NAME"` and `"file:PATH"`;
        # values are never stored here or anywhere — the build digests them.
        # Shared across engine instances and mutex-guarded: every parallel
        # render worker has its own env.
        @@render_reads = Set(String).new
        @@render_reads_mutex = Mutex.new
        # Bumped by every `take_render_reads`: a caller that records the same
        # reads on every call can record them once per record instead.
        @@render_reads_generation = 0_u64

        ENV_READ_PREFIX  = "env:"
        FILE_READ_PREFIX = "file:"
        # `asset_integrity(name)`: the value is the integrity of what the name
        # resolves to (see AssetHooks.integrity), wherever the output lives.
        ASSET_READ_PREFIX = "asset:"
        # `get_url`/`resize_image` of a `page.assets` entry: the value is the
        # URL it publishes at (Render#bundle_asset_urls), or none.
        BUNDLE_ASSET_READ_PREFIX = "bundle_asset:"
        # The wall clock, as a `Time#to_s`/date format: `now()` records its
        # format, and the build records the one behind each `current_*`
        # variable a template prints. The value is the clock formatted that
        # way, so a page re-renders exactly when what it prints would differ.
        CLOCK_READ_PREFIX     = "clock:"
        CLOCK_DEFAULT_FORMAT  = "%Y-%m-%d %H:%M:%S"
        CLOCK_VARIABLE_FORMAT = {
          "current_year"     => "%Y",
          "current_date"     => "%Y-%m-%d",
          "current_datetime" => CLOCK_DEFAULT_FORMAT,
        }

        def self.record_clock_read(format : String) : Nil
          record_render_read(CLOCK_READ_PREFIX + format)
        end

        def self.record_render_read(key : String) : Nil
          @@render_reads_mutex.synchronize { @@render_reads << key if @@render_reads_paused == 0 }
        end

        # Nesting depth of `without_render_reads`.
        @@render_reads_paused = 0

        # Run the block without recording its reads. For outputs every build
        # renders again, cached or not (the 404 page, taxonomy pages, user
        # feed templates): their reads key no cached page, and the cold build
        # records the reads before it renders them. A serve pass recording
        # them read as "moved during serve" (record_serve_cache_keys), so the
        # next `serve --cache` start rendered every page. Nothing else
        # renders while these run.
        def self.without_render_reads(&)
          @@render_reads_mutex.synchronize { @@render_reads_paused += 1 }
          yield
        ensure
          # A memo handed out while paused (image_hooks' variant paths) went
          # unrecorded: hand it out again.
          @@render_reads_mutex.synchronize do
            @@render_reads_paused -= 1
            @@render_reads_generation &+= 1
          end
        end

        # Record a file read by its project-relative path (the cache outlives
        # the checkout path: CI restores it under a different directory). A
        # path that escapes the project is not recorded — nothing reads it.
        def self.record_file_read(path : String) : Nil
          return if path.empty? || path.includes?('\0') || Hwaro::Utils::PathUtils.absolute?(path)
          normalized = Path.posix(path).normalize.to_s
          return if normalized == ".." || normalized.starts_with?("../")
          record_render_read(FILE_READ_PREFIX + normalized)
        end

        def self.render_reads_generation : UInt64
          @@render_reads_mutex.synchronize { @@render_reads_generation }
        end

        # Everything recorded since the last call, and start a new record.
        def self.take_render_reads : Set(String)
          @@render_reads_mutex.synchronize do
            @@render_reads_generation &+= 1
            taken = @@render_reads
            @@render_reads = Set(String).new
            taken
          end
        end

        # Memoized load_data results, shared across engine instances (each
        # parallel render worker gets its own env, so an instance cache would
        # miss on every worker). Keyed by resolved path; the stored mtime
        # invalidates naturally when the data file changes, so `serve`
        # sessions pick up edits. Mutex-guarded — workers call load_data
        # concurrently under -Dpreview_mt. Without this, a load_data() call
        # in a base layout re-read and re-parsed the file once per page.
        @@load_data_cache = {} of {String, String} => {Int64, Crinja::Value, String}
        # Project-relative paths and the bytes seen by templates. Keep missing
        # inputs so the serve watcher notices when a file becomes available.
        @@load_data_sources = {} of String => String?
        @@load_data_mutex = Mutex.new

        def self.load_data_sources : Set(String)
          @@load_data_mutex.synchronize { @@load_data_sources.keys.to_set }
        end

        def self.load_data_source_stale?(path : String, digest : String?) : Bool
          @@load_data_mutex.synchronize { @@load_data_sources.has_key?(path) && @@load_data_sources[path] != digest }
        end

        # Drop every memoized load_data() result. Called at the start of each
        # build (Builder#run), so the memo only ever spans ONE build.
        #
        # The mtime key alone is not a proof of identity: it is millisecond
        # resolution, and a file rewritten inside one filesystem timestamp
        # tick (ext4 stamps with the kernel's coarse clock, 1-10ms; FAT/HFS+
        # are coarser still) keeps the previous mtime, so a same-size,
        # same-tick rewrite of `data/team.csv` was served from the memo —
        # the previous file's rows — even though the data digest had already
        # moved and forced the page to re-render. That is the flake in
        # "re-renders when a data/*.csv changes": in-process, the two builds
        # can land in the same tick. `hwaro serve` has the same exposure on
        # every rebuild. A build must see the disk as it is when it starts,
        # and within one build a data file cannot legitimately change, so
        # the memo's whole purpose (parse once per build, not once per page)
        # survives a per-build reset intact.
        def self.clear_load_data_cache : Nil
          @@load_data_mutex.synchronize do
            @@load_data_cache.clear
            @@load_data_sources.clear
            # A new build (or serve rebuild) gets its warnings again — the
            # author may have fixed the path, or not, and needs to see which.
            @@load_data_warned.clear
          end
        end

        private def register_data_function
          # load_data() function - load data from JSON/TOML/YAML files
          # Usage: {% set data = load_data(path="data/menu.json") %}
          @env.functions["load_data"] = Crinja.function({path: ""}) do
            path = arguments["path"].to_s

            result = Crinja::Value.new(nil)
            relative : String? = nil
            digest : String? = nil
            format = TemplateEngine.data_format(path)

            begin
              # Check the resolved target so the read never follows the
              # project-relative symlink a second time.
              project_root = File.realpath(Dir.current)
              resolved = File.expand_path(path, project_root)
              # Recorded before the existence check: a page rendered while the
              # file was missing changes once it appears.
              relative = Hwaro::Utils::PathUtils.relative_path(resolved, project_root).try(&.presence)
              if relative
                TemplateEngine.record_file_read(relative)
              end
              resolved = begin
                File.realpath(resolved)
              rescue File::Error
                nil
              end

              publishable = resolved && Hwaro::Utils::PathUtils.publishable_project_path?(resolved, project_root)
              is_file = resolved && publishable && (info = File.info?(resolved)) && info.file?
              if is_file && format.nil?
                warn_load_data_once(path, "has an unsupported file type (supported: .json, .toml, .yaml, .yml, .csv)")
              elsif resolved && format && is_file && info
                # to_unix_ms (Int64) like the build cache — to_unix_ns is Int128
                mtime = info.modification_time.to_unix_ms
                # Aliases of the same file can select different formats.
                key = {resolved, format}

                # One lock across lookup + parse: data files are tiny, and it
                # also means N parallel workers cold-starting on the same
                # file parse it once instead of racing to parse in duplicate.
                result, digest = @@load_data_mutex.synchronize do
                  cached = @@load_data_cache[key]?
                  if cached && cached[0] == mtime
                    {cached[1], cached[2]}
                  else
                    bytes = File.read(resolved)
                    digest = Digest::MD5.hexdigest(bytes)
                    parsed = Utils::CrinjaUtils.parse_data_string(Utils::TextUtils.strip_bom(bytes), format)
                    @@load_data_cache[key] = {mtime, parsed, digest} if parsed
                    {parsed || Crinja::Value.new(nil), digest}
                  end
                end
              elsif resolved && !publishable
                warn_load_data_once(path, "resolves to a protected or out-of-project file and is refused")
              else
                warn_load_data_once(path, "is not a file (paths resolve against the project root)")
              end
            rescue ex
              warn_load_data_once(path, "could not be loaded: #{ex.message}")
              result = Crinja::Value.new(nil)
            ensure
              if relative && format
                @@load_data_mutex.synchronize { @@load_data_sources[relative] = digest }
              end
            end

            result
          end
        end

        # A `load_data()` miss used to render as a bare `none` (or an empty
        # loop) with nothing in the log — a typo'd path, a file dropped outside
        # the project, or a malformed data file were indistinguishable from an
        # intentionally empty dataset. Warn once per path per build: the
        # function runs for every page that calls it, and the same typo on a
        # 500-page site is one problem, not 500 lines.
        @@load_data_warned = Set(String).new

        # A notice found while a template parses (src/ext/crinja_test_argument_fix.cr):
        # every render worker parses its own copy, so print each one once per build.
        def self.warn_template_once(message : String) : Nil
          first = @@load_data_mutex.synchronize { @@load_data_warned.add?("template:#{message}") }
          Logger.warn message if first
        end

        private def warn_load_data_once(path : String, reason : String) : Nil
          first = @@load_data_mutex.synchronize { @@load_data_warned.add?(path) }
          Logger.warn "load_data(#{path.inspect}) #{reason}; the template receives none." if first
        end

        # The parse format for a `load_data()` path (the template-facing
        # argument), or nil for an unsupported type. A suffix match rather
        # than `File.extname` (which reads a bare ".json" as a dotfile), and
        # case-insensitive like the `data/` loader: `data/Team.JSON` is
        # `site.data.Team` there, and `load_data` of the same file used to
        # return none without a word.
        def self.data_format(path : String) : String?
          lower = path.downcase
          if lower.ends_with?(".json")
            "json"
          elsif lower.ends_with?(".toml")
            "toml"
          elsif lower.ends_with?(".yaml") || lower.ends_with?(".yml")
            "yaml"
          elsif lower.ends_with?(".csv")
            "csv"
          end
        end

        private def register_asset_functions
          # asset() function - resolve asset path from pipeline manifest
          # Usage: {{ asset(name="main.css") }}
          # Returns fingerprinted path if asset pipeline is enabled,
          # otherwise returns the path as-is under base_url.
          @env.functions["asset"] = Crinja.function({name: ""}) do
            asset_name = arguments["name"].to_s
            manifest = Content::Hooks::AssetHooks.manifest
            base_url = env.resolve("base_url").to_s.rstrip("/")

            if resolved = manifest[asset_name]?
              Crinja::Value.new(base_url + resolved)
            else
              # Fallback: return path under base_url as-is
              path = asset_name.starts_with?("/") ? asset_name : "/#{asset_name}"
              Crinja::Value.new(base_url + path)
            end
          end

          # asset_url is an alias for asset
          @env.functions["asset_url"] = @env.functions["asset"]

          # asset_integrity() - Subresource Integrity value of the file
          # asset() points to, over its emitted bytes (after minify and
          # fingerprint). Recorded as a render read by NAME, so `--cache`
          # re-renders when the bytes move even if the name does not — for
          # any output directory, inside the project or not.
          # Usage: integrity="{{ asset_integrity(name="main.css") }}"
          @env.functions["asset_integrity"] = Crinja.function({name: ""}) do
            asset_name = arguments["name"].to_s
            TemplateEngine.record_render_read(ASSET_READ_PREFIX + asset_name)
            sri = Content::Hooks::AssetHooks.integrity(asset_name)
            raise Crinja::RuntimeError.new("asset_integrity: unknown asset '#{asset_name}' (no emitted file)") unless sri
            Crinja::Value.new(sri)
          end
        end

        private def register_env_function
          # env() function - read environment variables in templates
          # Usage: {{ env("ANALYTICS_ID") }}
          #        {{ env("API_KEY", default="none") }}
          @env.functions["env"] = Crinja.function({name: "", default: nil}) do
            var_name = arguments["name"].to_s
            default_val = arguments["default"]
            has_default = !default_val.none?

            env_value = ENV[var_name]?
            TemplateEngine.record_render_read(ENV_READ_PREFIX + var_name)

            if has_default
              # env("VAR", default="x") — use default when unset or empty
              # (aligned with ${VAR:-x} config semantics)
              if env_value && !env_value.empty?
                Crinja::Value.new(env_value)
              else
                default_val
              end
            elsif !env_value.nil?
              # env("VAR") — substitute if set (even empty)
              Crinja::Value.new(env_value)
            else
              # Once per name per build, like load_data(): an `env()` in a
              # base layout warned once for every page on the site.
              first = @@load_data_mutex.synchronize { @@load_data_warned.add?("env:#{var_name}") }
              Logger.warn "Environment variable '#{var_name}' is not set (referenced in template)" if first
              Crinja::Value.new("")
            end
          end
        end
      end

      # Process-lifetime engine shared by builds (see Initialize#setup_crinja_env)
      module Template
        @@engine : TemplateEngine?

        # Get or create the template engine
        def self.engine : TemplateEngine
          @@engine ||= TemplateEngine.new
        end
      end
    end
  end
end
