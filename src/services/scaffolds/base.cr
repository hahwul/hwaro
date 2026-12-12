# Base scaffold class for project initialization
#
# Scaffolds provide pre-configured content and templates for different
# project types (simple, blog, docs, etc.)
#
# Templates use Jinja2 syntax (powered by Crinja):
# - {{ variable }} - print variable
# - {% if condition %}...{% endif %} - conditionals
# - {% for item in items %}...{% endfor %} - loops
# - {% include "partial.html" %} - includes
# - {% extends "base.html" %} - inheritance
# - {{ value | filter }} - filters

require "../../config/options/init_options"
require "../../content/multilingual"
require "../../utils/frontmatter_scanner"
require "../../utils/path_utils"
require "../../utils/text_utils"
require "../config_snippets"
require "./design_tokens"
require "./embedded_fonts"

module Hwaro
  module Services
    module Scaffolds
      # Abstract base class for all scaffolds
      abstract class Base
        # Returns the scaffold type
        abstract def type : Config::Options::ScaffoldType

        # Returns the description of this scaffold
        abstract def description : String

        # Returns sample content files as a hash of path => content
        abstract def content_files(skip_taxonomies : Bool = false) : Hash(String, String)

        # Returns the content files to emit for a multilingual project.
        # The first language in `languages` is the default (no filename
        # suffix); each additional language gets a copy of each default
        # Markdown file that does not already have a translation.
        #
        # Scaffolds can override this when they want to ship real
        # translations, but the default preserves the scaffold's own
        # content structure (posts/, guide/, chapter-N/, …) instead of
        # collapsing everything into a generic index/about/blog layout.
        def multilingual_content_files(
          languages : Array(String),
          skip_taxonomies : Bool = false,
        ) : Hash(String, String)
          base = content_files(skip_taxonomies)
          return base if languages.size <= 1

          result = base.dup
          existing = base.keys.map { |path| Content::Multilingual.normalize_markdown_extension(path) }.to_set
          sources = base.compact_map do |path, body|
            next unless ext = Content::Multilingual.page_extension(path)
            if code = Utils::PathUtils.language_suffix(File.basename(path, ext)) { |suffix| languages.includes?(suffix) }
              next unless code == languages.first
              path = path.rchop(".#{code}#{ext}") + ext
              next if existing.includes?(Content::Multilingual.normalize_markdown_extension(path))
            end
            {path, body}
          end

          languages[1..].each do |lang|
            sources.each do |path, body|
              localized_path = localize_path(path, lang)
              next if existing.includes?(Content::Multilingual.normalize_markdown_extension(localized_path))

              localized_body = localize_internal_links(body, lang)
              result[localized_path] = prepend_translation_notice(localized_body, lang)
            end
          end

          result
        end

        # Content paths the scaffold's own menus and templates link to.
        # `--skip-sample-content` still writes these, as front-matter-only
        # stubs: skipping them left a site with no homepage whose every nav
        # link 404'd.
        protected def skeleton_page_paths : Array(String)
          ["index.md"]
        end

        # The `--skip-sample-content` content set: the skeleton pages (and
        # their translations) with the sample body dropped, so no sample
        # prose or links to skipped sample pages remain.
        def skeleton_content_files(
          languages : Array(String) = [] of String,
          skip_taxonomies : Bool = false,
        ) : Hash(String, String)
          keep = skeleton_page_paths
          return {} of String => String if keep.empty?

          files = languages.size > 1 ? multilingual_content_files(languages, skip_taxonomies) : content_files(skip_taxonomies)
          suffixes = languages.size > 1 ? languages[1..].map { |lang| ".#{lang}.md" } : [] of String
          result = {} of String => String
          files.each do |path, body|
            base_path = suffixes.find { |suffix| path.ends_with?(suffix) }.try { |suffix| path.rchop(suffix) + ".md" } || path
            result[path] = extract_front_matter(body) if keep.includes?(base_path)
          end
          result
        end

        # Keep the front matter of a scaffold page, if it has any.
        protected def extract_front_matter(content : String) : String
          return content unless parts = split_front_matter(content)
          "#{parts[0]}\n"
        end

        private def split_front_matter(content : String) : {String, String}?
          source = Utils::TextUtils.strip_bom(content)
          body = Utils::FrontmatterScanner.strip_frontmatter(source)
          return if body.bytesize == source.bytesize

          header = source.byte_slice(0, source.bytesize - body.bytesize)
          {header.lines.join("\n").rstrip('\n'), Utils::FrontmatterScanner.json_body(body)}
        end

        # Rewrite Markdown links that point at the default-language URL
        # space so they resolve to the translated locale's URL space
        # instead. Without this, `index.ko.md`'s body keeps
        # `[Posts](/posts/)` and the Korean homepage links a Korean
        # reader straight back to the English `/posts/` index
        # (gh#524).
        #
        # We only rewrite absolute internal links (`](/foo)` /
        # `](/foo/)` /…) — external `http(s)://` URLs and relative
        # links pass through unchanged. Already-prefixed links like
        # `](/ko/foo)` are skipped so callers can localize a body
        # that's already partially translated. Image syntax
        # (`![alt](/img.png)`) is left alone because static assets
        # live at the site root regardless of locale; we capture the
        # optional leading `!` and pass image matches through
        # untouched.
        protected def localize_internal_links(body : String, lang : String) : String
          prefix = "/#{lang}/"
          # Allow an optional Markdown link title (`(/posts/ "All posts")`) and
          # preserve it — otherwise titled links keep the default-language URL.
          result = body.gsub(/(!?)\[([^\]]*)\]\((\/[^)\s]+)(\s+"[^"]*")?\)/) do |match|
            bang = $~[1]
            label = $~[2]
            target = $~[3]
            title = $~[4]? || ""
            if !bang.empty?
              match
            elsif target.starts_with?(prefix) || target == "/#{lang}"
              match
            else
              "[#{label}](#{prefix}#{target.lchop("/")}#{title})"
            end
          end

          # Raw-HTML links get the same treatment: scaffold bodies compose
          # designed blocks like the docs landing's `<a class="topic"
          # href="/getting-started/">`, and leaving those hrefs unprefixed
          # would reintroduce gh#524 through the HTML side door. Only
          # root-absolute paths are rewritten (no schemes, no `//host`,
          # no asset-looking targets with file extensions).
          result.gsub(/href="(\/[^"\/][^"]*|\/)"/) do |match|
            target = $~[1]
            if target.starts_with?(prefix) || target == "/#{lang}" || target.includes?(".")
              match
            else
              %(href="#{prefix}#{target.lchop("/")}")
            end
          end
        end

        # Insert a language code before the extension:
        #   "index.md"              -> "index.ko.md"
        #   "posts/hello.md"        -> "posts/hello.ko.md"
        #   "posts/_index.md"       -> "posts/_index.ko.md"
        protected def localize_path(path : String, lang : String) : String
          ext = File.extname(path)
          stem = path[0, path.size - ext.size]
          "#{stem}.#{lang}#{ext}"
        end

        # Place the notice after the front matter so the build still reads it.
        protected def prepend_translation_notice(body : String, lang : String) : String
          notice = "<!-- TODO: Translate this page to '#{lang}'. -->\n\n"
          return notice + body unless parts = split_front_matter(body)
          front_matter, rest = parts
          "#{front_matter}\n\n#{notice}#{rest.lstrip("\n")}"
        end

        # Returns template files as a hash of path => content
        abstract def template_files(skip_taxonomies : Bool = false) : Hash(String, String)

        # Returns static files as a hash of path => content. Every
        # scaffold inherits a tiny SVG favicon so a freshly-generated
        # site doesn't show a blank tab icon. Scaffolds that override
        # `static_files` (blog/docs/book) merge `super` to keep it.
        def static_files : Hash(String, String)
          {
            "favicon.svg" => type == Config::Options::ScaffoldType::Bare ? default_favicon_svg : hearth_svg(favicon: true),
          }
        end

        # The embedded Charis SIL faces (+ its OFL license), keyed by the
        # path they're written to under `static/`. Scaffolds whose CSS
        # declares the `@font-face` blocks merge this into `static_files`
        # so the serif heading signature renders identically off-Apple
        # (see `EmbeddedFonts`). `bare` intentionally skips it — it ships
        # no stylesheet to reference the faces. The String values carry
        # raw woff2 bytes; `File.write` emits them verbatim.
        def font_files : Hash(String, String)
          {
            "fonts/charis-sil-400.woff2"    => EmbeddedFonts.regular,
            "fonts/charis-sil-700.woff2"    => EmbeddedFonts.bold,
            "fonts/charis-sil-italic.woff2" => EmbeddedFonts.italic,
            "fonts/OFL.txt"                 => EmbeddedFonts.ofl_license,
          }
        end

        # `@font-face` blocks that bind the embedded Charis SIL faces to
        # the family name `"Charter"`. `local()` comes first so a machine
        # that already has Charter (macOS/iOS) uses it with no download;
        # everyone else fetches the subset woff2. `font_path_prefix`
        # differs per scaffold: the simple scaffold inlines its CSS into a
        # template (so it can use `{{ base_url }}`), while blog/docs/book
        # ship an external stylesheet at `/css/style.css` and must point
        # at the fonts relatively (`../fonts/...`) to survive sub-path
        # deploys.
        protected def font_face_css(font_path_prefix : String) : String
          <<-CSS
            @font-face {
              font-family: "Charter";
              font-style: normal;
              font-weight: 400;
              font-display: swap;
              src: local("Charter"), local("Charis SIL"), url("#{font_path_prefix}/charis-sil-400.woff2") format("woff2");
            }
            @font-face {
              font-family: "Charter";
              font-style: normal;
              font-weight: 700;
              font-display: swap;
              src: local("Charter Bold"), local("Charis SIL Bold"), url("#{font_path_prefix}/charis-sil-700.woff2") format("woff2");
            }
            @font-face {
              font-family: "Charter";
              font-style: italic;
              font-weight: 400;
              font-display: swap;
              src: local("Charter Italic"), local("Charis SIL Italic"), url("#{font_path_prefix}/charis-sil-italic.woff2") format("woff2");
            }
            CSS
        end

        # Bare keeps the original standalone favicon.
        protected def default_favicon_svg : String
          <<-SVG
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
              <defs><linearGradient id="ember" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#c46262"/><stop offset="1" stop-color="#8f4040"/></linearGradient></defs>
              <rect width="32" height="32" rx="7" fill="url(#ember)"/>
              <path d="M9 8h3v7h8V8h3v16h-3v-7h-8v7H9z" fill="#faf8f4"/>
            </svg>
            SVG
        end

        # A single removable mark in the masthead. The same paths also
        # render at favicon size without depending on the page stylesheet.
        protected def hearth_svg(favicon : Bool = false) : String
          attrs = favicon ? %(xmlns="http://www.w3.org/2000/svg" fill="#24221f") : %(class="hearth" aria-hidden="true" fill="currentColor")
          ember = favicon ? "#ad4124" : "var(--primary)"
          <<-SVG
            <svg #{attrs} width="24" height="24" viewBox="0 0 24 24">
              <path d="M1 11h22a9 9 0 0 1-9 9h-4a9 9 0 0 1-9-9M7 20h10v2H7z"/>
              <path fill="#{ember}" d="M3 9l1-4 5 1-1 3zm8 0L9 3l5-1 1 7zm6 0 1-4 4 1-1 3z"/>
            </svg>
            SVG
        end

        # The shared `:root` token prelude (see DesignTokens). `layout` lines
        # add per-scaffold geometry tokens inside the same block.
        protected def design_root(layout : String = "") : String
          <<-CSS
            #{DesignTokens.root_block(layout)}
            .hearth { flex: none; }
            hr { border: 0; border-top: 1px solid var(--border); margin: var(--space-6) 0; }
            h1 { overflow-wrap: anywhere; }
            /* Keep wide data tables scrollable without widening the page. */
            @media (max-width: 640px) {
              .e-content table { display: block; max-width: 100%; overflow-x: auto; }
            }
            CSS
        end

        # The ember-warm syntax-highlight theme, inlined into each scaffold's
        # stylesheet and colored entirely through the `--code-*` tokens (see
        # DesignTokens.highlight_css). Because the rules live in the scaffold
        # stylesheet (loaded via `{{ base_url }}/css/style.css`) they stay
        # correct under sub-path deploys, unlike a root-absolute `/assets/...`
        # theme link, and they cover both `mode = "client"` and
        # `mode = "server"` output (same hljs classes). The colors resolve
        # per the page's color-scheme — no dark variant needed.
        protected def highlight_theme_css : String
          DesignTokens.highlight_css
        end

        # Shared switcher styling (token-driven — see DesignTokens).
        protected def theme_toggle_css : String
          DesignTokens.theme_toggle_css
        end

        # Blog and docs expose the same navigation at every viewport.
        # The button controls the existing menu or sidebar, including translations.
        protected def menu_toggle_html : String
          <<-HTML
            <button type="button" class="menu-toggle" aria-label="Menu" aria-controls="site-menu" aria-expanded="false">
              <svg aria-hidden="true" width="18" height="18" viewBox="0 0 18 18" stroke="currentColor" stroke-width="1.5"><path d="M2 4h14M2 9h14M2 14h14"/></svg>
            </button>
            HTML
        end

        protected def header_controls_html : String
          <<-HTML
            <div class="header-right">
              <button type="button" class="search-trigger" data-search-open title="Search" aria-label="Search">
                <svg aria-hidden="true" width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="11" cy="11" r="8"/><path d="m17 17 5 5"/></svg>
              </button>
              #{theme_toggle_html}
            </div>
            HTML
        end

        protected def header_controls_css : String
          <<-CSS
            .header-right { display: flex; align-items: center; flex: none; margin-right: -0.75rem; }
            .logo span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
            .menu-toggle, .search-trigger {
              display: inline-flex;
              align-items: center;
              justify-content: center;
              width: 44px;
              height: 44px;
              color: var(--text-secondary);
              background: none;
              border: none;
              cursor: pointer;
            }
            .menu-toggle { display: none; }
            .menu-toggle:hover, .search-trigger:hover { color: var(--primary); }
            @media (max-width: 768px) {
              .menu-toggle { display: inline-flex; margin-left: -0.75rem; }
              #site-menu {
                position: fixed;
                inset: var(--header-h) 0 auto;
                width: 100%;
                height: auto;
                max-height: calc(100vh - var(--header-h));
                max-height: calc(100dvh - var(--header-h));
                overflow-y: auto;
                overscroll-behavior: contain;
                background: var(--bg);
                padding: var(--space-4) var(--space-5);
                border-bottom: 1px solid var(--border);
                z-index: 90;
              }
              #site-menu:not(.open) { display: none; }
              #site-menu a { display: flex; align-items: center; min-height: 44px; }
            }
            /* Keep navigation in the document flow when scripting is disabled. */
            @media (max-width: 768px) and (scripting: none) {
              .menu-toggle, .search-trigger, .theme-toggle { display: none; }
              .blog-header, .blog-header-inner, .docs-container { display: block; position: static; height: auto; }
              .blog-container { padding-top: 0; }
              #site-menu:not(.open) { display: block; position: static; max-height: none; }
            }
            CSS
        end

        # The search palette shell (modal, open animation, input row) shared
        # by the blog and docs stylesheets.
        protected def search_modal_css : String
          <<-CSS
            .search-modal {
              width: 560px;
              max-width: 90vw;
              max-height: 70vh;
              background: color-mix(in srgb, var(--bg-raised) 88%, transparent);
              backdrop-filter: saturate(180%) blur(24px);
              -webkit-backdrop-filter: saturate(180%) blur(24px);
              border: 1px solid var(--border-subtle);
              border-radius: var(--radius);
              box-shadow: var(--shadow-lg);
              display: flex;
              flex-direction: column;
              overflow: hidden;
              align-self: flex-start;
            }
            @supports not ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) { .search-modal { background: var(--bg-raised); } }

            /* The palette settles into place when it opens. */
            @media (prefers-reduced-motion: no-preference) {
              .search-overlay.active { transition: opacity 0.15s var(--ease-out); }
              .search-overlay.active .search-modal { transition: opacity 0.18s var(--ease-out), transform 0.18s var(--ease-out); }
              @starting-style {
                .search-overlay.active { opacity: 0; }
                .search-overlay.active .search-modal { opacity: 0; transform: translateY(-8px) scale(0.985); }
              }
            }

            .search-input-wrap {
              display: flex;
              align-items: center;
              gap: 0.6rem;
              padding: 0.75rem 1rem;
              border-bottom: 1px solid var(--border-subtle);
            }
            CSS
        end

        # Keyboard-hint footer of the search palette (blog and docs).
        protected def search_hint_css : String
          <<-CSS
            .search-hint {
              padding: 0.5rem 0.75rem;
              display: flex;
              gap: 1rem;
              justify-content: center;
              border-top: 1px solid var(--border-subtle);
              color: var(--text-muted);
              font-size: 0.7rem;
            }

            .search-hint kbd {
              font-size: 0.65rem;
              padding: 0 0.3rem;
              border: 1px solid var(--border);
              border-radius: 3px;
              background: var(--bg-raised);
              box-shadow: 0 1px 0 var(--border);
              font-family: inherit;
              line-height: 1.4;
            }
            CSS
        end

        # Scroll-driven reading-progress bar (blog and book).
        protected def reading_progress_css : String
          <<-CSS
            .reading-progress { display: none; }
            @supports (animation-timeline: scroll()) {
              @media (prefers-reduced-motion: no-preference) {
                .reading-progress {
                  display: block;
                  position: fixed;
                  top: 0;
                  left: 0;
                  right: 0;
                  height: 2px;
                  z-index: 110;
                  transform-origin: 0 50%;
                  background: linear-gradient(90deg, var(--rule-from), var(--rule-to));
                  animation: reading-progress linear both;
                  animation-timeline: scroll(root);
                }
                @keyframes reading-progress {
                  from { transform: scaleX(0); }
                  to { transform: scaleX(1); }
                }
              }
            }
            CSS
        end

        # Applied before first paint so a visitor's stored theme choice
        # doesn't flash the OS scheme first (`theme_toggle_script` is the
        # writer side). Inlined in every scaffold's <head>.
        protected def theme_head_script : String
          <<-HTML
            <script>(function(){try{var t=localStorage.getItem("hwaro-theme");if(t==="light"||t==="dark"){document.documentElement.setAttribute("data-theme",t)}}catch(e){}})()</script>
            HTML
        end

        # The theme-switcher button: three inline icons (auto half-disc, sun,
        # moon); `data-mode` picks the visible one via
        # `DesignTokens.theme_toggle_css`.
        protected def theme_toggle_html : String
          <<-HTML
            <button class="theme-toggle" type="button" data-mode="auto" aria-label="Theme: auto" title="Theme: auto — click to switch">
              <svg class="tt-auto" width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6.25" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M8 1.75a6.25 6.25 0 0 1 0 12.5z" fill="currentColor"/></svg>
              <svg class="tt-light" width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="3.25" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M8 .9v2M8 13.1v2M.9 8h2M13.1 8h2M2.98 2.98l1.42 1.42M11.6 11.6l1.42 1.42M13.02 2.98L11.6 4.4M4.4 11.6l-1.42 1.42" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>
              <svg class="tt-dark" width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><path d="M13.4 9.9A5.8 5.8 0 0 1 6.1 2.6a5.8 5.8 0 1 0 7.3 7.3z" fill="currentColor"/></svg>
            </button>
            HTML
        end

        # Cycle logic for the switcher: auto → light → dark → auto, persisted
        # in localStorage ("auto" clears the key so the site follows the OS
        # scheme again). Inlined before </body> so the button exists when it
        # runs.
        protected def theme_toggle_script : String
          <<-HTML
            <script>
            (function () {
              var KEY = "hwaro-theme";
              var MODES = ["auto", "light", "dark"];
              var root = document.documentElement;
              var btn = document.querySelector(".theme-toggle");
              if (!btn) return;
              function apply(mode) {
                if (mode === "auto") {
                  root.removeAttribute("data-theme");
                  try { localStorage.removeItem(KEY); } catch (e) {}
                } else {
                  root.setAttribute("data-theme", mode);
                  try { localStorage.setItem(KEY, mode); } catch (e) {}
                }
                btn.setAttribute("data-mode", mode);
                btn.setAttribute("aria-label", "Theme: " + mode);
                btn.title = "Theme: " + mode + " — click to switch";
              }
              var stored = "auto";
              try { var t = localStorage.getItem(KEY); if (t === "light" || t === "dark") stored = t; } catch (e) {}
              btn.addEventListener("click", function () {
                apply(MODES[(MODES.indexOf(btn.getAttribute("data-mode")) + 1) % MODES.length]);
              });
              apply(stored);
            })();
            </script>
            HTML
        end

        # Returns shortcode files as a hash of path => content
        def shortcode_files : Hash(String, String)
          {
            "shortcodes/alert.html" => alert_shortcode,
          }
        end

        # Returns archetype files (path relative to `archetypes/`) as a
        # hash of path => content. The default set ships a `default.md`
        # that `hwaro new` picks up automatically (see
        # `Services::Creator#find_archetype`), which both makes the
        # archetype slot discoverable and ensures scaffolded content gets
        # reasonable default front matter (TOML + `description`) without
        # relying on the built-in template. Subclasses can extend this to
        # add section-specific archetypes (e.g. `posts.md`).
        def archetype_files : Hash(String, String)
          {
            "default.md" => default_archetype,
          }
        end

        # Files outside content/templates/static/archetypes, keyed by their
        # path relative to the project root (e.g. `data/sidebar.yml`).
        # Built-in scaffolds ship none; a remote scaffold carries its
        # `data/` and `i18n/` over.
        def extra_files : Hash(String, String)
          {} of String => String
        end

        # Built-in default archetype content (TOML front matter).
        # `Services::Creator` substitutes `{{ title }}`, `{{ date }}`,
        # `{{ draft }}`, `{{ tags }}`, and `{{ description }}`. An unset
        # description substitutes to "" — identical to the prior hardcoded
        # empty value — while the interactive `hwaro new` wizard fills it in.
        #
        # The body is intentionally empty: every scaffold's `page.html` /
        # `post.html` already renders `<h1>{{ page.title | e }}</h1>`, so
        # injecting a `# {{ title }}` here would produce two H1s on every
        # page created via `hwaro new` (gh#525).
        protected def default_archetype : String
          <<-MD
            +++
            title = "{{ title }}"
            date = "{{ date }}"
            draft = {{ draft }}
            description = "{{ description }}"
            tags = {{ tags }}
            +++

            MD
        end

        # Returns the config.toml content. `multilingual_languages` (from
        # `--include-multilingual`) is threaded through so the full config
        # emits a real, enabled `[languages]` block instead of the commented
        # placeholder.
        # The `--full-config` config.toml: every section, in one fixed order,
        # with a discoverability banner per section. Scaffolds do not restate
        # this list — they opt sections out through `ships_taxonomies?` and
        # supply their menu entries through `menus_config` (empty by
        # default), and `bare` overrides the whole method for its subset.
        def config_content(skip_taxonomies : Bool = false, multilingual_languages : Array(String) = [] of String) : String
          String.build do |str|
            # Site basics
            str << base_config(config_title, config_description)

            # Content & Processing
            str << multilingual_config(multilingual_languages, skip_taxonomies)
            str << content_files_config
            str << ConfigSnippets.highlight
            str << ConfigSnippets.og
            str << ConfigSnippets.search
            str << ConfigSnippets.pagination
            str << ConfigSnippets.series
            # `[related]` points at `tags`; without a `[[taxonomies]]` block
            # for it, ship the commented form so doctor stays quiet.
            str << (!skip_taxonomies && ships_taxonomies? ? related_config : ConfigSnippets.related(commented: true))
            str << taxonomies_config if !skip_taxonomies && ships_taxonomies?
            str << menus_config(multilingual_languages)

            # SEO & Feeds
            str << ConfigSnippets.sitemap
            str << ConfigSnippets.robots
            str << ConfigSnippets.llms
            str << feeds_config(feed_sections)

            # Optional features (commented out by default)
            str << ConfigSnippets.permalinks
            str << ConfigSnippets.auto_includes
            str << ConfigSnippets.assets
            str << ConfigSnippets.markdown
            str << ConfigSnippets.content_new
            str << ConfigSnippets.image_processing
            str << ConfigSnippets.build
            str << ConfigSnippets.pwa
            str << ConfigSnippets.amp
            str << ConfigSnippets.og_auto_image
            str << ConfigSnippets.doctor
            str << ConfigSnippets.deployment
          end
        end

        # `[[menus.*]]` section of the full config; scaffolds whose templates
        # render a menu override this (see Simple / Blog).
        protected def menus_config(multilingual_languages : Array(String) = [] of String) : String
          ""
        end

        # Returns the site title used in config (overridable per scaffold).
        # Public so `hwaro doctor` can source its placeholder-title advisory
        # from the scaffolds themselves instead of a hand-kept literal list
        # that only ever covered "My Hwaro Site".
        def config_title : String
          "My Hwaro Site"
        end

        # Returns the site description used in config (overridable per scaffold)
        protected def config_description : String
          "Welcome to my new Hwaro site."
        end

        # Display name for language codes (used in minimal + balanced config for --include-multilingual).
        protected def language_display_name(code : String) : String
          Utils::TextUtils.language_display_name(code)
        end

        # Sections the scaffold's main feed should be limited to. Empty means
        # no filter (every renderable page). Post-oriented scaffolds override
        # this (e.g. ["posts"]) so the default/minimal config matches the
        # full-config feed and the homepage/about/archives don't pollute it.
        protected def feed_sections : Array(String)
          [] of String
        end

        # Whether this scaffold ships `[[taxonomies]]` at all. Scaffolds
        # that opt out (bare's "no batteries" promise, book's
        # chapter-ordered structure) return false so neither the global
        # `[[taxonomies]]` block nor the per-language `taxonomies = [...]`
        # lines are emitted — otherwise a multilingual bare/book config
        # carried dead per-language taxonomy lists pointing at taxonomies
        # that don't exist.
        protected def ships_taxonomies? : Bool
          true
        end

        # Site identity + optional `[languages]` block. Split out of
        # `minimal_config_content` so a scaffold that opts out of individual
        # feature sections (see `Bare`) can recompose the same header instead
        # of duplicating the multilingual logic.
        protected def minimal_site_toml(skip_taxonomies : Bool, multilingual_languages : Array(String)) : String
          String.build do |str|
            str << "title = \"#{config_title}\"\n"
            str << "description = \"#{config_description}\"\n"
            str << "base_url = \"http://localhost:3000\"\n"

            # Multilingual support (only when 2+ languages requested; single lang
            # is treated as non-multilingual per initializer tests).
            if multilingual_languages.size > 1
              default_lang = multilingual_languages.first
              str << "default_language = \"#{default_lang}\"\n\n"
              str << "[languages]\n"
              lang_blocks = multilingual_languages.map_with_index do |lang, index|
                lang_name = language_display_name(lang)
                tax_line = skip_taxonomies || !ships_taxonomies? ? "" : "\n  taxonomies = [\"tags\", \"categories\", \"authors\"]"
                "  [languages.#{lang}]\n" \
                "  language_name = \"#{lang_name}\"\n" \
                "  weight = #{index + 1}\n" \
                "  generate_feed = true\n" \
                "  build_search_index = true#{tax_line}"
              end
              str << lang_blocks.join("\n\n")
              str << "\n"
            end
          end
        end

        # `[content.files]` — the one section every scaffold needs
        # regardless of which features it opts into.
        protected def minimal_content_files_toml : String
          String.build do |str|
            str << "\n[content.files]\n"
            str << "allow_extensions = [\"jpg\", \"jpeg\", \"png\", \"gif\", \"svg\", \"webp\"]\n"
          end
        end

        protected def minimal_highlight_toml : String
          String.build do |str|
            str << "\n[highlight]\n"
            str << "enabled = true\n"
            str << "mode = \"server\"\n"
            str << "theme = \"github\"\n"
            str << "use_cdn = true\n"
            str << "copy = true\n"
          end
        end

        protected def minimal_taxonomies_toml(skip_taxonomies : Bool) : String
          return "" if skip_taxonomies || !ships_taxonomies?

          String.build do |str|
            str << "\n[[taxonomies]]\n"
            str << "name = \"tags\"\n"
            str << "feed = true\n"
            str << "\n[[taxonomies]]\n"
            str << "name = \"categories\"\n"
            str << "\n[[taxonomies]]\n"
            str << "name = \"authors\"\n"
          end
        end

        protected def minimal_sitemap_feeds_toml : String
          String.build do |str|
            str << "\n[sitemap]\n"
            str << "enabled = true\n"
            str << "\n[feeds]\n"
            str << "enabled = true\n"
            str << "type = \"rss\"\n"
            str << "limit = 10\n"
            unless feed_sections.empty?
              str << "sections = [#{feed_sections.map { |s| %("#{s}") }.join(", ")}]\n"
            end
          end
        end

        # `--minimal-config` previously dropped `[search]` entirely, which
        # silently broke the search button in the blog/docs/book scaffolds
        # (their JS still fetched `/search.json`). Keep search on so the
        # scaffold templates work out of the box; users who don't want it can
        # flip `enabled = false` (gh#528 B). Scaffolds that ship no search UI
        # at all omit this fragment instead (see `Bare`).
        protected def minimal_search_toml : String
          String.build do |str|
            str << "\n[search]\n"
            str << "enabled = true\n"
            str << "format = \"fuse_json\"\n"
          end
        end

        # Renders `[[menus.main]]` entries from {name, url} pairs — plus,
        # for a multilingual project, `[[languages.<code>.menus.main]]`
        # mirrors with locale-prefixed URLs for every non-default language.
        # Without those, a language with no `menus` key inherits the
        # top-level entries verbatim (see `Content::Menus.build`), so the
        # nav on a `/ko/…` page pointed at the default-language URLs.
        protected def main_menu_toml(items : Array(Tuple(String, String)), multilingual_languages : Array(String) = [] of String) : String
          String.build do |str|
            items.each_with_index do |(name, url), index|
              str << "\n[[menus.main]]\n"
              str << "name = \"#{name}\"\n"
              str << "url = \"#{url}\"\n"
              str << "weight = #{index + 1}\n"
            end
            if multilingual_languages.size > 1
              multilingual_languages[1..].each do |lang|
                items.each_with_index do |(name, url), index|
                  str << "\n[[languages.#{lang}.menus.main]]\n"
                  str << "name = \"#{name}\"\n"
                  str << "url = \"/#{lang}#{url}\"\n"
                  str << "weight = #{index + 1}\n"
                end
              end
            end
            str << "\n"
          end
        end

        # Returns a minimal config.toml without comments and optional sections
        def minimal_config_content(skip_taxonomies : Bool = false, multilingual_languages : Array(String) = [] of String) : String
          String.build do |str|
            str << minimal_site_toml(skip_taxonomies, multilingual_languages)
            str << minimal_content_files_toml
            str << minimal_highlight_toml
            str << minimal_taxonomies_toml(skip_taxonomies)
            str << minimal_sitemap_feeds_toml
            str << minimal_search_toml
          end
        end

        # Common shortcode: alert (Jinja2 syntax)
        #
        # The body is piped through `markdownify` so markdown written inside
        # the alert — **bold**, `code`, [links](…) — renders as HTML instead
        # of appearing as literal markup. (Crinja autoescaping is off here, the
        # same way `{{ content }}` emits rendered HTML.)
        #
        # `title`, when given, replaces the uppercased `type` as the bold
        # label — the built-in fallback (BuiltinShortcodes) documents and
        # positionally maps `title` as the shortcode's second argument, so
        # silently dropping it here (as this template used to) meant
        # `{% alert(type="info", title="Note") %}` lost "Note" with no error.
        protected def alert_shortcode : String
          # A translucent ember tint driven by the shared --primary token so
          # the alert follows the resolved scheme (and any user retheme).
          # The `#b35454` var() fallbacks keep the shortcode rendering
          # identically on `bare`, which ships no stylesheet and therefore
          # no tokens. `color: inherit` keeps the body on the theme palette.
          <<-HTML
            <div class="alert" style="padding: 0.9rem 1.15rem; border: 1px solid color-mix(in srgb, var(--primary, #b35454) 22%, transparent); border-left: 3px solid var(--primary, #b35454); background-color: color-mix(in srgb, var(--primary, #b35454) 6%, transparent); border-radius: var(--radius-sm, 6px); margin: 1.25rem 0; color: inherit;">
              <strong style="color: var(--primary, #b35454);">{% if title %}{{ title | e }}{% else %}{{ type | upper | e }}{% endif %}:</strong> {{ body | markdownify }}
            </div>
            HTML
        end

        # Common template: header (Jinja2 syntax).
        #
        # Both `page.title` and `page.description` are guarded so a page
        # without front-matter values doesn't render `<title> - Site</title>`
        # or an empty `<meta name="description">` — the latter actively
        # hurts SEO/social previews. Empty strings are treated the same as
        # missing via `default(_, true)`.
        protected def header_template : String
          <<-HTML
            <!DOCTYPE html>
            <html lang="{{ page_language }}">
            <head>
              <meta charset="UTF-8">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <meta name="description" content="{{ page.description | default(site.description, true) | e }}">
              <title>{% if page.title is present %}{{ page.title | e }} - {% endif %}{{ site.title | e }}</title>
              <link rel="icon" type="image/svg+xml" href="{{ base_url }}/favicon.svg">
              #{theme_head_script}
              {{ og_all_tags }}
              {{ canonical_tag }}
              {{ jsonld }}
              {{ hreflang_tags }}
              {{ pagination_seo_links }}
              {{ pwa_tags }}
              #{styles}
              {# The syntax theme is inlined in the CSS above, so no highlight
                 theme stylesheet link is emitted here (sub-path safe). Highlight.js
                 itself still loads from the footer. #}
              {{ math_tags }}
              {{ mermaid_tags }}
              {{ auto_includes_css }}
            </head>
            <body data-section="{{ page.section | e }}">
              <a class="skip-link" href="#main">Skip to content</a>
              <header class="site-header h-card">
                <div class="site-header-inner">
                  <a href="{{ base_url }}{{ lang_prefix }}/" class="site-logo u-url p-name">#{hearth_svg}{{ site.title | e }}</a>
                  <div class="site-header-right">
                    #{navigation}
                    #{lang_switcher_html}
                    #{theme_toggle_html}
                  </div>
                </div>
              </header>
              <div class="site-wrapper">

            HTML
        end

        # Common template: footer (Jinja2 syntax). The colophon carries the
        # site's own name — an imprint line, not a generator ad.
        protected def footer_template : String
          <<-HTML
                <footer class="site-footer">
                  <span>{{ site.title | e }}</span>
                  <span>Powered by <a href="https://github.com/hahwul/hwaro">Hwaro</a></span>
                </footer>
              </div>
              {{ highlight_js }}
              #{theme_toggle_script}
              {{ auto_includes_js }}
            </body>
            </html>
            HTML
        end

        # Permalink of an `h-entry`. `u-url` is read only from a child, and
        # the hidden link keeps the visible heading free of duplicate text.
        protected def entry_url : String
          %(<a class="u-url" href="{{ base_url }}{{ page.url }}" hidden>{% if page.title is present %}{{ page.title | e }}{% else %}{{ site.title | e }}{% endif %}</a>)
        end

        # Common template: page (Jinja2 syntax). Renders the title as
        # `<h1>` so content authors don't need to repeat it in every
        # markdown body — and so `hwaro new` can ship an empty body
        # without losing the heading (gh#525). The H1 is guarded so a
        # title-less homepage (e.g. a hero-style index) doesn't emit an
        # empty `<h1></h1>`.
        protected def page_template : String
          <<-HTML
            {% include "header.html" %}
              <main id="main" class="site-main">
                {% if page.title is present %}<h1>{{ page.title | e }}</h1>{% endif %}
                {{ content }}
              </main>
            {% include "footer.html" %}
            HTML
        end

        # Common template: section (Jinja2 syntax)
        protected def section_template : String
          <<-HTML
            {% include "header.html" %}
              <main id="main" class="site-main">
                <article class="h-entry">
                  {% if page.title is present %}<h1 class="p-name">{{ page.title | e }}</h1>{% endif %}
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>
                <ul class="section-list h-feed">
                  {% for p in section.pages %}
                  <li class="h-entry"><a class="u-url p-name" href="{{ base_url }}{{ p.url }}">{{ p.title | default(site.title, true) | e }}</a></li>
                  {% endfor %}
                </ul>
                {{ pagination }}
              </main>
            {% include "footer.html" %}
            HTML
        end

        # Common template: 404 (Jinja2 syntax)
        protected def not_found_template : String
          <<-HTML
            {% include "header.html" %}
              <main id="main" class="site-main">
                <h1>404 Not Found</h1>
                <p>The page you are looking for does not exist.</p>
                <p><a href="{{ base_url }}{{ lang_prefix }}/">Return to Home</a></p>
              </main>
            {% include "footer.html" %}
            HTML
        end

        # Common template: taxonomy (Jinja2 syntax)
        protected def taxonomy_template : String
          <<-HTML
            {% include "header.html" %}
              <main id="main" class="site-main">
                <article class="h-entry">
                  <h1 class="p-name">{{ page.title | e }}</h1>
                  <p class="taxonomy-desc">Browse all terms in this taxonomy:</p>
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>
              </main>
            {% include "footer.html" %}
            HTML
        end

        # Common template: taxonomy_term (Jinja2 syntax)
        protected def taxonomy_term_template : String
          <<-HTML
            {% include "header.html" %}
              <main id="main" class="site-main">
                <article class="h-entry">
                  <h1 class="p-name">{{ page.title | e }}</h1>
                  <p class="taxonomy-desc">Posts tagged with this term:</p>
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>
              </main>
            {% include "footer.html" %}
            HTML
        end

        # Override in subclasses to customize styles.
        #
        # "Hwaro Ember" theme: warm paper neutrals and a single
        # ember accent, with Charter serif
        # headings against a sans body. Charter ships embedded (Charis
        # SIL, OFL) via the `@font-face` blocks below, so the heading
        # signature renders the same off-Apple; this CSS is inlined into a
        # template, so the font URLs can use `{{ base_url }}`.
        protected def styles : String
          <<-CSS
            <style>
              #{font_face_css("{{ base_url }}/fonts")}
              #{design_root("--content-max-w: 694px;")}
              *, *::before, *::after { box-sizing: border-box; }
              body { font-family: var(--font-sans); font-size: var(--step-0); line-height: 1.7; margin: 0; color: var(--text); background: var(--bg); -webkit-font-smoothing: antialiased; -moz-osx-font-smoothing: grayscale; }
              ::selection { background: var(--selection); }

              /* Motion. Cross-document view transitions give MPA navigation a
                 native cross-fade (the masthead keeps its name, so it holds
                 still while content fades); @starting-style settles the page
                 into place on first render. Both are progressive enhancements
                 and both collapse under prefers-reduced-motion. */
              @view-transition { navigation: auto; }
              @media (prefers-reduced-motion: reduce) {
                @view-transition { navigation: none; }
              }
              @media (prefers-reduced-motion: no-preference) {
                .site-main { transition: opacity var(--transition-slow), translate var(--transition-slow); }
                @starting-style {
                  .site-main { opacity: 0; translate: 0 0.4rem; }
                }
              }
              [id] { scroll-margin-top: 5rem; }

              .site-header { position: sticky; top: 0; z-index: 50; view-transition-name: site-header; background: var(--glass); -webkit-backdrop-filter: var(--glass-filter); backdrop-filter: var(--glass-filter); }
              @supports not ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) { .site-header { background: var(--bg); } }
              .site-header-inner { max-width: var(--content-max-w); margin: 0 auto; padding: 1.1rem var(--space-5); display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: var(--space-2); }
              .site-wrapper { max-width: var(--content-max-w); margin: 0 auto; padding: var(--space-7) var(--space-5) 0; }
              .site-logo { display: inline-flex; align-items: center; gap: 0.6rem; font-family: var(--font-serif); font-weight: 700; font-size: 1.125rem; color: var(--heading); text-decoration: none; letter-spacing: -0.025em; overflow-wrap: anywhere; }
              .site-logo:hover { color: var(--primary); }
              .site-header-right { display: flex; align-items: center; flex-wrap: wrap; gap: var(--space-3); margin-right: -0.75rem; }
              .lang-switcher { display: flex; gap: 0.6rem; }
              .lang-switcher a[aria-current="true"] { color: var(--text); font-weight: 600; }
              .site-header nav { display: flex; flex-wrap: wrap; gap: 1.4rem; }
              .site-header nav a { color: var(--text-muted); text-decoration: none; font-size: var(--step--1); letter-spacing: 0.01em; display: inline-flex; align-items: center; min-height: 44px; transition: color var(--transition); }
              .site-header nav a:hover { color: var(--primary); }
              .site-header nav a[aria-current="page"] { color: var(--heading); font-weight: 600; }
              #{theme_toggle_css}

              .site-footer { display: flex; flex-wrap: wrap; justify-content: space-between; gap: var(--space-2); border-top: 1px solid var(--border); margin-top: var(--space-7); padding: 1.25rem 0; color: var(--text-muted); font-size: 0.8125rem; }
              .site-footer a { color: inherit; text-decoration: none; transition: color var(--transition); }
              .site-footer a:hover { color: var(--primary); }

              /* Typography — the fluid minor-third scale, with a display-size
                 page title. Tracking tightens as size grows so the serif
                 reads engineered, not stretched. */
              h1, h2, h3 { font-family: var(--font-serif); line-height: 1.2; margin-top: 1.7em; margin-bottom: 0.5em; font-weight: 700; color: var(--heading); text-wrap: balance; }
              h1 { font-size: var(--step-4); font-weight: 400; margin: 0 0 1.125rem; letter-spacing: -0.037em; }
              h2 { font-size: var(--step-2); letter-spacing: -0.012em; }
              h3 { font-size: var(--step-1); }
              p { margin: 1em 0; }
              p, li, blockquote, figcaption { text-wrap: pretty; }
              .site-main p, .site-main li { max-width: var(--measure); }

              .e-content > p:first-child { color: var(--text-secondary); }
              .e-content > p:has(+ .quick-start) code, .quick-start code { background: none; padding: 0; color: var(--text); }
              .quick-start { display: grid; grid-template-columns: max-content 1fr; gap: 1rem 2.25rem; margin: var(--space-6) 0; font-size: 0.95rem; }
              .quick-start dt { font-family: var(--font-mono); font-size: 0.9rem; }
              .quick-start dd { margin: 0; color: var(--text-secondary); }
              .project-files summary { color: var(--primary); cursor: pointer; font-size: 0.95rem; width: fit-content; list-style: none; }
              .project-files summary::-webkit-details-marker { display: none; }
              .project-files summary::after { content: " →"; }
              .project-files[open] summary::after { content: " ↓"; }
              .project-files summary:hover { text-decoration: underline; }

              /* Links: ember, with an underline that warms up on hover. */
              a { color: var(--primary); text-decoration: underline; text-decoration-color: color-mix(in srgb, var(--primary) 35%, transparent); text-underline-offset: 3px; transition: color var(--transition), text-decoration-color var(--transition); }
              a:hover { color: var(--primary-strong); text-decoration-color: currentColor; }
              .site-header a, .skip-link, ul.section-list a, nav.pagination a { text-decoration: none; }

              .site-main li { margin-bottom: 0.35em; }

              code { background: var(--bg-code); padding: 0.15rem 0.4rem; border-radius: 4px; font-size: 0.85em; font-family: var(--font-mono); overflow-wrap: break-word; }
              kbd { font-family: var(--font-mono); font-size: 0.78em; padding: 0.15rem 0.45rem; background: var(--bg-raised); border: 1px solid var(--border); border-bottom-width: 2px; border-radius: var(--radius-sm); color: var(--text-secondary); }
              pre { background: var(--bg-code); padding: var(--space-4) var(--space-5); border-radius: var(--radius); overflow-x: auto; border: 1px solid var(--border-subtle); line-height: 1.55; scrollbar-width: thin; scrollbar-color: var(--border) transparent; }
              /* Keep `.hljs` transparent so code sits on the warm well; if a
                 user switches to a CDN theme it won't repaint a clashing box.
                 `pre code.hljs` (0,1,2) outranks a theme's `.hljs` (0,1,0). */
              pre code, pre code.hljs { background: transparent; padding: 0; }
              #{highlight_theme_css}
              img { max-width: 100%; height: auto; border-radius: var(--radius-sm); outline: 1px solid var(--edge); outline-offset: -1px; }

              /* Blockquote as pulled voice: a hanging ember quote instead of
                 a fence, set a touch larger in the serif italic. */
              blockquote { font-family: var(--font-serif); font-style: italic; font-size: 1.06em; margin: var(--space-5) 0; padding: 0 0 0 var(--space-6); position: relative; color: var(--text-secondary); }
              blockquote::before { content: "\\201C"; position: absolute; left: 0; top: -0.08em; font-size: 2.6em; line-height: 1; font-style: normal; color: var(--primary); opacity: 0.45; }
              blockquote p { margin: 0.35em 0; }

              table { border-collapse: collapse; width: 100%; margin: 1em 0; font-size: 0.95em; }
              th, td { border-bottom: 1px solid var(--border); padding: 0.55rem 0.75rem; text-align: left; }
              th { font-size: 0.8em; text-transform: uppercase; letter-spacing: 0.04em; color: var(--text-muted); border-bottom: 2px solid var(--border); }
              tbody tr { transition: background var(--transition); }
              @media (hover: hover) { tbody tr:hover { background: var(--primary-tint); } }

              /* Components */
              ul.section-list { list-style: none; padding: 0; margin: var(--space-5) 0; }
              ul.section-list li { padding: 0.85rem 0.1rem; border-bottom: 1px solid var(--bg-subtle); }
              ul.section-list li:first-child { border-top: 1px solid var(--bg-subtle); }
              ul.section-list li a { font-family: var(--font-serif); font-weight: 500; font-size: var(--step-1); color: var(--text); transition: color var(--transition); }
              ul.section-list li a::after { content: "\\2192"; display: inline-block; margin-left: 0.45rem; color: var(--primary); opacity: 0; transform: translateX(-4px); transition: opacity var(--transition), transform var(--transition); }
              ul.section-list li a:hover { color: var(--primary); }
              @media (hover: hover) { ul.section-list li a:hover::after { opacity: 1; transform: translateX(0); } }
              .taxonomy-desc { color: var(--text-muted); margin-bottom: var(--space-5); }
              nav.pagination { margin: var(--space-6) 0; }
              nav.pagination .pagination-list { list-style: none; padding: 0; margin: 0; display: flex; gap: var(--space-2); flex-wrap: wrap; align-items: center; font-variant-numeric: tabular-nums; }
              nav.pagination a { display: inline-block; padding: 0.25rem 0.6rem; border-radius: var(--radius-sm); border: 1px solid var(--border); color: var(--text-muted); transition: color var(--transition), border-color var(--transition), transform 0.1s var(--ease-out); }
              nav.pagination a:hover { color: var(--primary); border-color: var(--primary); }
              nav.pagination a:active { transform: scale(0.96); }
              .pagination-current span { display: inline-block; padding: 0.25rem 0.6rem; border-radius: var(--radius-sm); border: 1px solid var(--primary); background: var(--primary-tint); color: var(--primary-strong); }
              .pagination-disabled span { display: inline-block; padding: 0.25rem 0.6rem; border-radius: var(--radius-sm); border: 1px solid var(--border); color: var(--text-muted); opacity: 0.6; }

              /* Responsive — the type scale is fluid, so only the frame
                 needs to adapt. */
              @media (max-width: 600px) {
                .site-header-inner { row-gap: 0; padding: var(--space-2) var(--space-4); }
                .site-header nav { gap: var(--space-3); }
                .site-logo { font-size: 1rem; gap: var(--space-2); }
                .site-header-right { gap: var(--space-1); }
                .quick-start { grid-template-columns: 1fr; gap: 0; margin: 2rem 0; }
                .quick-start dd + dt { margin-top: var(--space-4); }
                .site-wrapper { padding: var(--space-6) var(--space-4) 0; }
              }

              /* Accessibility */
              :focus-visible { outline: 2px solid var(--primary); outline-offset: 3px; }
              .skip-link { position: absolute; top: -100px; left: 0; background: var(--primary); color: var(--bg); padding: var(--space-2) var(--space-4); z-index: 1000; border-radius: 0 0 var(--radius-sm) 0; }
              .skip-link:focus { top: 0; }
              @media (prefers-reduced-motion: reduce) {
                *, *::before, *::after { transition-duration: 0.01ms !important; animation-duration: 0.01ms !important; animation-iteration-count: 1 !important; }
              }
            </style>
            CSS
        end

        # Links to the current page's translations (rendered only on a
        # multilingual site). Blog and docs carry their own styled copy;
        # simple, bare and book share this one, so `--include-multilingual`
        # never builds translated pages a reader has no way to reach.
        protected def lang_switcher_html : String
          <<-HTML
            {% if page.translations | length > 0 %}
            <nav class="lang-switcher" aria-label="Language">
              {% for t in page.translations %}<a href="{{ base_url }}{{ t.url }}" hreflang="{{ t.code }}"{% if t.is_current %} aria-current="true"{% endif %}>{{ t.code | upper }}</a>{% endfor %}
            </nav>
            {% endif %}
            HTML
        end

        # Header nav for `header_template` (Jinja2): renders the "main" menu,
        # so adding a nav item never requires editing this template.
        # `item.name` defaults to the page title when a menu is registered
        # from front matter, so it's escaped like any other author-controlled
        # value.
        protected def navigation : String
          <<-NAV
            <nav>
              {% for item in get_menu(name="main") %}<a href="{{ item.href }}"{% if item.url | active_path %} aria-current="page"{% endif %}>{{ item.name | e }}</a>{% endfor %}
            </nav>
            NAV
        end

        # Common config sections
        protected def base_config(title : String = "My Hwaro Site", description : String = "Welcome to my new Hwaro site.") : String
          <<-TOML
            # =============================================================================
            # Site Configuration
            # =============================================================================

            title = "#{title}"
            description = "#{description}"
            base_url = "http://localhost:3000"

            TOML
        end

        protected def multilingual_config(multilingual_languages : Array(String) = [] of String, skip_taxonomies : Bool = false) : String
          # When `--include-multilingual` requested 2+ languages, emit a real,
          # enabled languages block so the full config honors the flag (gh: the
          # full-config path used to drop multilingual entirely, leaving
          # `.ko.md` variants routed as literal `/about.ko/` pages).
          if multilingual_languages.size > 1
            default_lang = multilingual_languages.first
            # Per-language taxonomies mirror `minimal_site_toml`: taxonomy
            # pages for a language only generate when that language lists
            # the taxonomy, so omitting this line left localized `/ko/tags/`
            # links dead under `--full-config`.
            tax_line = skip_taxonomies || !ships_taxonomies? ? "" : "\n  taxonomies = [\"tags\", \"categories\", \"authors\"]"
            lang_blocks = multilingual_languages.map_with_index do |lang, index|
              "  [languages.#{lang}]\n" \
              "  language_name = \"#{language_display_name(lang)}\"\n" \
              "  weight = #{index + 1}\n" \
              "  generate_feed = true\n" \
              "  build_search_index = true#{tax_line}"
            end
            return String.build do |str|
              str << "\n"
              str << "# =============================================================================\n"
              str << "# Multilingual\n"
              str << "# =============================================================================\n"
              str << "# Language variants use filename suffixes:\n"
              str << "# - content/about.md -> /about/\n"
              str << "# - content/about.ko.md -> /ko/about/\n\n"
              str << "default_language = \"#{default_lang}\"\n\n"
              str << "[languages]\n"
              str << lang_blocks.join("\n\n")
              str << "\n\n"
            end
          end

          <<-TOML

            # =============================================================================
            # Multilingual (Optional)
            # =============================================================================
            # Enable multilingual routing by defining languages and a default language.
            # Then add language variants using filename suffixes:
            # - content/about.md -> /about/
            # - content/about.ko.md -> /ko/about/
            # - content/about/index.ko.md -> /ko/about/

            # default_language = "en"
            #
            # [languages.en]
            # language_name = "English"
            # weight = 1
            #
            # [languages.ko]
            # language_name = "한국어"
            # weight = 2

            TOML
        end

        protected def content_files_config : String
          <<-TOML

            # =============================================================================
            # Content Files
            # =============================================================================
            # Publish non-Markdown files from `content/` into the output directory.
            # Example: content/about/profile.jpg -> /about/profile.jpg

            [content.files]
            allow_extensions = ["jpg", "jpeg", "png", "gif", "svg", "webp"]
            # disallow_extensions = ["psd"]
            # disallow_paths = ["private/**", "**/_*"]

            TOML
        end

        # Shared search overlay markup; only the input placeholder varies per
        # scaffold (e.g. "Search posts...", "Search documentation...").
        protected def search_overlay_html(placeholder : String) : String
          <<-HTML
            <div class="search-overlay" id="searchOverlay">
              <div class="search-modal">
                <div class="search-input-wrap">
                  <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="8"/><line x1="21" y1="21" x2="16.65" y2="16.65"/></svg>
                  <input type="search" id="searchInput" aria-label="Search" placeholder="#{placeholder}" autocomplete="off">
                  <kbd data-search-close>ESC</kbd>
                </div>
                <div class="search-results" id="searchResults"></div>
              </div>
            </div>
            HTML
        end

        protected def related_config : String
          ConfigSnippets.related
        end

        protected def taxonomies_config : String
          <<-TOML

            # =============================================================================
            # Taxonomies
            # =============================================================================
            # Define content classification systems (tags, categories, etc.)

            [[taxonomies]]
            name = "tags"
            feed = true
            sitemap = false

            [[taxonomies]]
            name = "categories"
            paginate_by = 5

            [[taxonomies]]
            name = "authors"

            TOML
        end

        protected def feeds_config(sections : Array(String) = [] of String) : String
          sections_str = sections.empty? ? "[]" : "[\"#{sections.join("\", \"")}\"]"
          <<-TOML

            # =============================================================================
            # RSS/Atom Feeds
            # =============================================================================
            # Generates RSS or Atom feed for content syndication

            [feeds]
            enabled = true
            filename = ""             # Leave empty for default (rss.xml or atom.xml)
            type = "rss"              # "rss" or "atom"
            truncate = 0              # Truncate content to N characters (0 = full content)
            full_content = true       # true = full HTML in feed, false = description/summary only
            limit = 10                # Maximum number of items in feed
            sections = #{sections_str}   # Limit to specific sections, e.g., ["posts"]
            # default_language_only = true  # Multilingual: true = main feed has default language only
            #                               #              false = main feed includes all languages

            TOML
        end

        # Search overlay JS shared by the blog and docs scaffolds.
        # `extra_init` is inserted inside the IIFE right before it closes —
        # docs passes its heading hover-anchor block. Raw heredocs
        # (`<<-'JS'`) on purpose: the JS must not go through `#{}`
        # interpolation.
        # The search overlay script (data loading, matching, result list,
        # keyboard handling) WITHOUT its IIFE wrapper, so a scaffold that
        # ships one combined script (book.js) can splice it between its own
        # sections. `search_js_content` wraps it for the standalone search.js.
        protected def search_js_body : String
          <<-'JS'
              var searchData = null;
              var activeIndex = -1;
              var overlay = document.getElementById('searchOverlay');
              var input = document.getElementById('searchInput');
              var resultsEl = document.getElementById('searchResults');

              function loadSearchData(cb) {
                if (searchData) return cb(searchData);
                var link = document.querySelector('link[rel="stylesheet"][href*="/css/"]');
                var path = link ? new URL(link.href, document.baseURI).pathname : '/css/';
                var searchUrl = path.substring(0, path.indexOf('/css/')) + '/search.json';
                fetch(searchUrl)
                  .then(function (r) { return r.json(); })
                  .then(function (data) { searchData = data; cb(data); })
                  .catch(function () { searchData = []; cb([]); });
              }

              window.openSearch = function () {
                overlay.classList.add('active');
                input.value = '';
                resultsEl.innerHTML = '';
                activeIndex = -1;
                input.focus();
                loadSearchData(function () {});
              };

              window.closeSearch = function () {
                overlay.classList.remove('active');
                activeIndex = -1;
              };

              overlay.addEventListener('click', function (e) {
                if (e.target === overlay) closeSearch();
              });
              document.querySelectorAll('[data-search-open]').forEach(function (el) {
                el.addEventListener('click', function () { openSearch(); });
              });
              document.querySelectorAll('[data-search-close]').forEach(function (el) {
                el.addEventListener('click', function () { closeSearch(); });
              });

              document.addEventListener('keydown', function (e) {
                if ((e.metaKey || e.ctrlKey) && e.key === 'k') {
                  e.preventDefault();
                  if (overlay.classList.contains('active')) {
                    closeSearch();
                  } else {
                    openSearch();
                  }
                }
                if (e.key === 'Escape' && overlay.classList.contains('active')) {
                  closeSearch();
                }
              });

              function escapeHtml(s) {
                var d = document.createElement('div');
                d.textContent = s;
                return d.innerHTML;
              }

              // Encode what a raw href must not carry (quotes, spaces) but keep
              // the escapes the index already holds: a page named `a#b.md` is
              // indexed as `/a%23b/`, and plain encodeURI linked `/a%2523b/`.
              function resultHref(url) {
                return encodeURI(url).replace(/%25([0-9A-Fa-f]{2})/g, '%$1');
              }

              // Match on the raw text and escape each piece afterwards: running the
              // query over already-escaped HTML split entities (`&amp;`) with a
              // <mark> and could never match a query containing & < >.
              function highlightMatch(text, query) {
                if (!query) return escapeHtml(text);
                var lower = text.toLowerCase(), q = query.toLowerCase();
                // Lowercasing can change the length (e.g. `İ`), which would shift every offset.
                if (lower.length !== text.length) return escapeHtml(text);
                var out = '', pos = 0, i;
                while ((i = lower.indexOf(q, pos)) !== -1) {
                  out += escapeHtml(text.slice(pos, i)) + '<mark>' + escapeHtml(text.slice(i, i + q.length)) + '</mark>';
                  pos = i + q.length;
                }
                return out + escapeHtml(text.slice(pos));
              }

              function getSnippet(content, query) {
                var lower = content.toLowerCase();
                var idx = lower.indexOf(query.toLowerCase());
                var start = Math.max(0, idx - 60);
                var end = Math.min(content.length, idx + query.length + 100);
                var snippet = content.substring(start, end).replace(/\s+/g, ' ').trim();
                if (start > 0) snippet = '...' + snippet;
                if (end < content.length) snippet = snippet + '...';
                return snippet;
              }

              function search(query) {
                if (!searchData || !query.trim()) {
                  resultsEl.innerHTML = '';
                  activeIndex = -1;
                  return;
                }
                var q = query.trim().toLowerCase();
                var pageLang = document.documentElement.lang || '';
                var results = [];
                for (var i = 0; i < searchData.length; i++) {
                  var item = searchData[i];
                  if (pageLang && item.lang && item.lang !== pageLang) continue;
                  var titleIdx = item.title.toLowerCase().indexOf(q);
                  var contentIdx = item.content.toLowerCase().indexOf(q);
                  if (titleIdx !== -1 || contentIdx !== -1) {
                    // Earlier matches rank higher; every title match outranks
                    // every content-only match. The title bonus must stay
                    // larger than any offset a title can reach, or a match
                    // late in a long title scores below a content-only hit.
                    var score = titleIdx !== -1 ? 1e9 - titleIdx : -contentIdx;
                    results.push({ item: item, score: score });
                  }
                }
                results.sort(function (a, b) { return b.score - a.score; });
                results = results.slice(0, 10);

                if (results.length === 0) {
                  resultsEl.innerHTML = '<div class="search-no-results">No results for "' + escapeHtml(query) + '"</div>';
                  activeIndex = -1;
                  return;
                }

                var html = '';
                for (var j = 0; j < results.length; j++) {
                  var r = results[j].item;
                  var snippet = getSnippet(r.content, query.trim());
                  html += '<a class="search-result-item" href="' + resultHref(r.url) + '" data-index="' + j + '">'
                    + '<div class="search-result-title">' + highlightMatch(r.title, query.trim()) + '</div>'
                    + '<div class="search-result-snippet">' + highlightMatch(snippet, query.trim()) + '</div>'
                    + '</a>';
                }
                html += '<div class="search-hint"><span><kbd>&uarr;</kbd><kbd>&darr;</kbd> navigate</span><span><kbd>Enter</kbd> open</span><span><kbd>ESC</kbd> close</span></div>';
                resultsEl.innerHTML = html;
                activeIndex = -1;
              }

              function updateActive() {
                var items = resultsEl.querySelectorAll('.search-result-item');
                for (var i = 0; i < items.length; i++) {
                  items[i].classList.toggle('active', i === activeIndex);
                }
                if (activeIndex >= 0 && items[activeIndex]) {
                  items[activeIndex].scrollIntoView({ block: 'nearest' });
                }
              }

              if (input) {
                input.addEventListener('input', function () {
                  loadSearchData(function () { search(input.value); });
                });

                input.addEventListener('keydown', function (e) {
                  var items = resultsEl.querySelectorAll('.search-result-item');
                  var count = items.length;
                  if (count === 0 && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) return;
                  if (e.key === 'ArrowDown') {
                    e.preventDefault();
                    activeIndex = (activeIndex + 1) % count;
                    updateActive();
                  } else if (e.key === 'ArrowUp') {
                    e.preventDefault();
                    activeIndex = (activeIndex - 1 + count) % count;
                    updateActive();
                  } else if (e.key === 'Enter') {
                    e.preventDefault();
                    if (activeIndex >= 0 && items[activeIndex]) {
                      window.location.href = items[activeIndex].href;
                    } else if (items.length > 0) {
                      window.location.href = items[0].href;
                    }
                  }
                });
              }
            JS
        end

        # Only blog/docs load search.js. Book has its own chapter drawer.
        protected def mobile_menu_js : String
          <<-JS
              var toggle = document.querySelector('.menu-toggle');
              var menu = document.getElementById('site-menu');
              if (toggle && menu) {
                function setMenu(open) {
                  toggle.setAttribute('aria-expanded', String(open));
                  menu.classList.toggle('open', open);
                }
                toggle.addEventListener('click', function () {
                  setMenu(!menu.classList.contains('open'));
                  if (menu.classList.contains('open')) menu.querySelector('a')?.focus();
                });
                function dismissMenu(e) {
                  if (menu.classList.contains('open') && !toggle.contains(e.target) && !menu.contains(e.target)) setMenu(false);
                }
                document.addEventListener('click', dismissMenu);
                document.addEventListener('focusin', dismissMenu);
                document.addEventListener('keydown', function (e) {
                  if (e.key === 'Escape' && menu.classList.contains('open')) {
                    setMenu(false);
                    toggle.focus();
                  }
                });
              }
            JS
        end

        protected def search_js_content(extra_init : String = "") : String
          head = "(function () {\n" + mobile_menu_js + "\n" + search_js_body
          tail = "})();"
          if extra_init.empty?
            head + "\n" + tail
          else
            head + "\n\n" + extra_init + "\n" + tail
          end
        end
      end
    end
  end
end
