# Blog scaffold - blog-focused structure
#
# This scaffold creates a blog-oriented site with posts section,
# archives, tags, categories, and blog-specific templates.
# Features: fixed header with backdrop blur, search overlay (Cmd+K),
# polished typography and post card layout.

require "./base"

module Hwaro
  module Services
    module Scaffolds
      class Blog < Base
        def type : Config::Options::ScaffoldType
          Config::Options::ScaffoldType::Blog
        end

        def description : String
          "Blog-focused structure with posts, archives, and taxonomies"
        end

        def config_title : String
          "My Blog"
        end

        protected def config_description : String
          "Welcome to my personal blog powered by Hwaro."
        end

        # Limit the main feed to posts so the default/minimal config matches
        # the full-config feed (the homepage/about/archives are not posts).
        protected def feed_sections : Array(String)
          ["posts"]
        end

        def content_files(skip_taxonomies : Bool = false) : Hash(String, String)
          files = {} of String => String

          # Homepage (blog listing)
          files["index.md"] = index_content(skip_taxonomies)

          # About page
          files["about.md"] = about_content(skip_taxonomies)

          # Blog section
          files["posts/_index.md"] = posts_index_content

          # Sample posts
          files["posts/hello-world.md"] = sample_post_1(skip_taxonomies)
          files["posts/getting-started-with-hwaro.md"] = sample_post_2(skip_taxonomies)
          files["posts/markdown-tips.md"] = sample_post_3(skip_taxonomies)

          # Archives page
          files["archives.md"] = archives_content

          files
        end

        # Pages the menus/nav link to (kept as stubs by --skip-sample-content).
        protected def skeleton_page_paths : Array(String)
          ["index.md", "about.md", "archives.md", "posts/_index.md"]
        end

        # Blog templates share the same chrome (header nav + search
        # overlay + container open) across page/section/post/archives/
        # taxonomy/404. We extract those into `partials/` so users editing
        # the nav only have to touch one file — and so 404/taxonomy don't
        # render as bare unstyled fragments outside the blog container,
        # which previously left dangling `</main></div>` from
        # `footer.html` (gh#fix-scaffold-broken-404-taxonomy).
        def template_files(skip_taxonomies : Bool = false) : Hash(String, String)
          files = {
            "header.html"          => header_template,
            "footer.html"          => footer_template,
            "partials/nav.html"    => blog_nav_html,
            "partials/search.html" => search_overlay_html("Search posts..."),
            "index.html"           => blog_home_template,
            "page.html"            => blog_page_template,
            "section.html"         => blog_section_template,
            "post.html"            => post_template(skip_taxonomies),
            "archives.html"        => archives_template,
            "404.html"             => blog_not_found_template,
          }

          unless skip_taxonomies
            files["taxonomy.html"] = blog_taxonomy_template
            files["taxonomy_term.html"] = blog_taxonomy_term_template
          end

          files
        end

        # `[[menus.main]]` entries backing blog_nav_html's
        # `get_menu(name="main")` loop — matches the three links the
        # scaffold's own content creates (posts/_index.md, archives.md,
        # about.md). Add a fourth entry here (or register a page into
        # "main" from its own front matter with `menus = ["main"]`) to
        # extend the nav without touching a template. Multilingual
        # projects also get `[[languages.<code>.menus.main]]` mirrors
        # with locale-prefixed URLs (see `Base#main_menu_toml`).
        private def menu_entries_toml(multilingual_languages : Array(String) = [] of String) : String
          main_menu_toml([{"Posts", "/posts/"}, {"Archives", "/archives/"}, {"About", "/about/"}], multilingual_languages)
        end

        # `--full-config` path: same entries as `minimal_config_content`
        # below, with a discoverability banner matching the rest of
        # `config_content`'s commented sections.
        protected def menus_config(multilingual_languages : Array(String) = [] of String) : String
          banner = <<-TOML

            # =============================================================================
            # Menus
            # =============================================================================
            # Named navigation menus, rendered by partials/nav.html via
            # {% for item in get_menu(name="main") %}. Add/reorder entries
            # here, or register a page/section into "main" from its own
            # front matter with `menus = ["main"]` — no template edit
            # required either way.
            TOML
          banner + menu_entries_toml(multilingual_languages)
        end

        # `hwaro init`'s DEFAULT path (no `--full-config`) and
        # `--minimal-config` both build on `minimal_config_content`, NOT
        # `config_content` — without this override, blog_nav_html's
        # `get_menu(name="main")` would resolve against a config with no
        # `[[menus.*]]` at all, rendering an empty nav out of the box.
        def minimal_config_content(skip_taxonomies : Bool = false, multilingual_languages : Array(String) = [] of String) : String
          super + menu_entries_toml(multilingual_languages)
        end

        # Override styles for blog - external CSS file
        protected def styles : String
          <<-CSS
            <link rel="stylesheet" href="{{ base_url }}/css/style.css">
            CSS
        end

        # Override header for blog - minimal, delegates layout to page
        # templates (Jinja2 syntax). `page.title` and `page.description`
        # are guarded so untitled pages don't render `<title> - Site</title>`
        # or an empty `<meta name="description">`.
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
              {# The syntax theme is inlined in css/style.css, so no highlight theme
                 stylesheet link is emitted here (sub-path safe). Highlight.js itself
                 still loads from the footer. #}
              {{ math_tags }}
              {{ mermaid_tags }}
              {{ auto_includes_css }}
            </head>
            <body data-section="{{ page.section | e }}">
              <a class="skip-link" href="#main">Skip to content</a>
            HTML
        end

        # Override footer for blog (Jinja2 syntax). The colophon carries the
        # site's own name — an imprint line, not a generator ad.
        protected def footer_template : String
          <<-HTML
                <footer class="blog-footer">
                  <p>{{ site.title | e }} · Powered by <a href="https://github.com/hahwul/hwaro">Hwaro</a></p>
                </footer>
              </main>
            </div>
            {{ highlight_js }}
            <script src="{{ base_url }}/js/search.js"></script>
            #{theme_toggle_script}
            {{ auto_includes_js }}
            </body>
            </html>
            HTML
        end

        def static_files : Hash(String, String)
          super.merge({
            "css/style.css" => css_content,
            "js/search.js"  => search_js_content,
          }).merge(font_files)
        end

        # Blog ships a `posts.md` archetype in addition to `default.md` so
        # `hwaro new posts/<slug>.md` auto-matches it (see
        # `Services::Creator#find_archetype`) and scaffolds blog-shaped
        # front matter (authors/categories) without the user having to
        # write the archetype themselves.
        def archetype_files : Hash(String, String)
          super.merge({
            "posts.md" => posts_archetype,
          })
        end

        protected def posts_archetype : String
          # Body intentionally empty — `post.html` renders the title as
          # `<h1>` already, so a `# {{ title }}` here would duplicate it
          # (gh#525).
          <<-MD
            +++
            title = "{{ title }}"
            date = "{{ date }}"
            draft = {{ draft }}
            description = "{{ description }}"
            authors = []
            categories = []
            tags = {{ tags }}
            +++

            MD
        end

        private def css_content : String
          <<-CSS
            #{font_face_css("../fonts")}

            #{design_root("--header-h: 76px;\n--content-max-w: 762px;")}

            *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }

            body {
              font-family: var(--font-sans);
              font-size: var(--step-0);
              line-height: 1.7;
              color: var(--text);
              background: var(--bg);
              -webkit-font-smoothing: antialiased;
              -moz-osx-font-smoothing: grayscale;
            }

            ::selection { background: var(--selection); }

            /* Header — fixed glass bar over the page. */
            .blog-header {
              position: fixed;
              top: 0;
              left: 0;
              right: 0;
              height: var(--header-h);
              background: var(--glass);
              backdrop-filter: saturate(180%) blur(20px);
              -webkit-backdrop-filter: saturate(180%) blur(20px);
              display: flex;
              align-items: center;
              justify-content: center;
              padding: 0 1.5rem;
              z-index: 100;
            }

            .blog-header-inner {
              display: flex;
              align-items: center;
              width: 100%;
              max-width: calc(var(--content-max-w) - 3rem);
            }

            .blog-header .logo {
              min-width: 0;
              flex: 1;
              display: inline-flex;
              align-items: center;
              gap: 0.55rem;
              font-family: var(--font-serif);
              font-weight: 700;
              font-size: 1.125rem;
              color: var(--heading);
              text-decoration: none;
              letter-spacing: -0.01em;
              margin-right: auto;
            }

            .blog-header .logo:hover { color: var(--primary); }

            .blog-header nav {
              flex: none;
              display: flex;
              gap: 1.25rem;
            }

            .blog-header nav a {
              color: var(--text-secondary);
              text-decoration: none;
              font-size: var(--step--1);
              font-weight: 400;
              padding: 0.25rem 0;
              transition: color var(--transition);
            }

            .blog-header nav a:hover { color: var(--text); }
            .blog-header nav a[aria-current="page"] { color: var(--heading); font-weight: 600; }

            #site-menu { display: flex; gap: 1.25rem; margin-inline: 1rem; max-width: 65%; overflow-x: auto; }
            /* Language switcher (only rendered for multilingual sites). */
            .lang-switcher { display: flex; gap: 0.5rem; font-size: var(--step--1); }
            .lang-switcher a { color: var(--text-muted); text-decoration: none; padding: 0.15rem 0.4rem; border-radius: 4px; }
            .lang-switcher a:hover { color: var(--text); background: var(--bg-subtle); }
            .lang-switcher a[aria-current="true"] { color: var(--text); font-weight: 600; }

            /* Layout */
            .blog-container {
              padding-top: var(--header-h);
              min-height: 100vh;
            }

            .blog-main {
              max-width: var(--content-max-w);
              margin: 0 auto;
              padding: var(--space-6) var(--space-5);
            }

            .blog-main h1 {
              font-family: var(--font-serif);
              font-size: var(--step-4);
              font-weight: 400;
              margin: 0 0 1.25rem;
              letter-spacing: -0.037em;
              line-height: 1.15;
              color: var(--heading);
              text-wrap: balance;
            }

            .blog-main h2 {
              font-family: var(--font-serif);
              font-size: var(--step-2);
              font-weight: 700;
              margin: 2.5rem 0 0.75rem 0;
              letter-spacing: -0.012em;
              color: var(--heading);
              text-wrap: balance;
            }

            .blog-main h3 {
              font-family: var(--font-serif);
              font-size: var(--step-1);
              font-weight: 700;
              margin: 2rem 0 0.5rem 0;
              color: var(--heading);
            }

            .blog-main h4 {
              font-size: 0.95rem;
              font-weight: 600;
              margin: 1.5rem 0 0.5rem 0;
              color: var(--heading);
            }

            .blog-main p {
              margin-bottom: 1rem;
              line-height: 1.7;
            }

            .blog-main ul, .blog-main ol {
              margin-bottom: 1rem;
              padding-left: 1.5rem;
            }

            .blog-main li {
              margin-bottom: 0.35rem;
              line-height: 1.6;
            }

            /* Links: ember, with an underline that warms up on hover. */
            a {
              color: var(--primary);
              text-decoration: underline;
              text-decoration-color: color-mix(in srgb, var(--primary) 35%, transparent);
              text-underline-offset: 3px;
              transition: color var(--transition), text-decoration-color var(--transition);
            }
            a:hover { color: var(--primary-strong); text-decoration-color: currentColor; }
            .blog-header a, .skip-link, .post-title a, .tag,
            ul.section-list a, nav.pagination a, .search-result-item { text-decoration: none; }

            /* Code */
            code {
              background: var(--bg-code);
              padding: 0.15rem 0.4rem;
              border-radius: 4px;
              font-size: 0.85em;
              font-family: var(--font-mono);
              color: var(--text);
              overflow-wrap: break-word;
            }

            pre {
              padding: 1rem 1.25rem;
              border-radius: var(--radius);
              overflow-x: auto;
              border: 1px solid var(--border);
              margin: 1rem 0 1.5rem 0;
              line-height: 1.5;
              background: var(--bg-code);
              scrollbar-width: thin;
              scrollbar-color: var(--border) transparent;
            }

            /* Drop the highlight theme's own white background so syntax tokens
               sit on the warm code well instead of a white box. `pre code.hljs`
               (0,1,2) outranks the theme's `.hljs` (0,1,0). */
            pre code, pre code.hljs { background: transparent; padding: 0; font-size: 0.82rem; }
            #{highlight_theme_css}

            #{theme_toggle_css}

            /* Tables */
            table { width: 100%; border-collapse: collapse; margin: 1rem 0 1.5rem 0; font-size: 0.9rem; }
            th { text-align: left; padding: 0.6rem 0.75rem; border-bottom: 2px solid var(--border); font-weight: 600; font-size: 0.8rem; text-transform: uppercase; letter-spacing: 0.03em; color: var(--text-secondary); }
            td { padding: 0.5rem 0.75rem; border-bottom: 1px solid var(--border-subtle); vertical-align: top; }
            tbody tr { transition: background var(--transition); }
            @media (hover: hover) { tbody tr:hover { background: var(--primary-tint); } }

            /* Blockquote as pulled voice: a hanging ember quote instead of
               a fence, set a touch larger in the serif italic. */
            blockquote {
              font-family: var(--font-serif);
              font-style: italic;
              font-size: 1.06em;
              margin: var(--space-5) 0;
              padding: 0 0 0 var(--space-6);
              position: relative;
              color: var(--text-secondary);
            }

            blockquote::before {
              content: "\\201C";
              position: absolute;
              left: 0;
              top: -0.08em;
              font-size: 2.6em;
              line-height: 1;
              font-style: normal;
              color: var(--primary);
              opacity: 0.45;
            }

            blockquote p { margin-bottom: 0.35rem; }
            blockquote p:last-child { margin-bottom: 0; }

            /* Images */
            img { max-width: 100%; height: auto; border-radius: var(--radius-sm); outline: 1px solid var(--edge); outline-offset: -1px; }

            /* The latest entries lead. Keep the author's introduction editable. */
            .home-intro { font-size: 0.9rem; color: var(--text-secondary); }
            .home-intro a { color: inherit; }
            .home-intro a:hover { color: var(--primary); }
            .home-more {
              margin-top: 1.25rem;
              font-size: 0.9rem;
            }
            .home-more a {
              color: var(--primary);
              font-weight: 500;
              text-decoration: none;
            }
            .home-more a::after {
              content: "\\2192";
              display: inline-block;
              margin-left: 0.35rem;
              transition: transform var(--transition);
            }
            .home-more a:hover { color: var(--primary-strong); }
            .home-more a:hover::after { transform: translateX(3px); }

            /* Title and date share a baseline. Put the date above the title on phones. */
            .blog-main .post-list { list-style: none; padding: 0; margin: 0; }
            .blog-main .post-item {
              display: grid;
              grid-template-columns: minmax(0, 1fr) auto;
              align-items: baseline;
              gap: var(--space-4);
              padding: 1.25rem 0;
              margin: 0;
              border-top: 1px solid var(--border);
              overflow-wrap: anywhere;
            }
            .post-item-body { grid-area: 1 / 1; }
            .post-date { color: var(--text-muted); font-size: 0.83rem; font-variant-numeric: tabular-nums; }
            .blog-main .post-title {
              font-family: var(--font-serif);
              margin: 0 0 0.3rem 0;
              font-size: 1.4rem;
              font-weight: 400;
              line-height: 1.3;
            }

            .post-title a { color: var(--heading); }
            .post-title a:hover { color: var(--primary); text-decoration: underline; text-underline-offset: 4px; }

            .post-meta {
              color: var(--text-muted);
              font-size: var(--step--1);
              font-variant-numeric: tabular-nums;
              letter-spacing: 0.02em;
              margin-bottom: 0.5rem;
              display: flex;
              align-items: center;
              gap: 0.75rem;
            }

            .blog-main .post-excerpt {
              color: var(--text-secondary);
              font-size: 0.9rem;
              margin: 0;
              line-height: 1.5;
            }

            /* Post detail */
            .post-header {
              margin-bottom: 2rem;
              padding-bottom: 1.5rem;
              border-bottom: 1px solid var(--border-subtle);
            }

            .post-header h1 { margin-bottom: 0.75rem; }
            .post-meta-sep { color: var(--text-muted); }
            .post-tags { display: flex; flex-wrap: wrap; gap: 0.4rem; margin-top: 0.85rem; }
            .post-content { line-height: 1.8; }

            /* Prose holds the measure; the wider container stays for code,
               tables, and images (wide code, narrow prose). */
            .post-content p, .post-content li { max-width: var(--measure); }

            .series-nav {
              margin-top: 2rem;
              padding: 0.75rem 1rem;
              border: 1px solid var(--border);
              border-radius: var(--radius-sm);
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 0.75rem;
              font-size: 0.85rem;
            }
            .series-nav .series-name {
              color: var(--text-muted);
              font-weight: 500;
            }
            .series-nav a { color: var(--primary); text-decoration: none; }
            .series-nav a:hover { text-decoration: underline; }

            .related-posts {
              margin-top: 2.5rem;
              padding-top: 1.5rem;
              border-top: 1px solid var(--border);
            }
            .related-title {
              font-size: 0.8rem;
              font-weight: 600;
              text-transform: uppercase;
              letter-spacing: 0.04em;
              color: var(--text-muted);
              margin: 0 0 0.75rem 0;
            }
            .related-posts ul { margin: 0; padding-left: 1.1rem; }
            .related-posts li { margin: 0.25rem 0; }
            .related-posts a { color: var(--primary); text-decoration: none; }
            .related-posts a:hover { text-decoration: underline; }

            /* Older/newer neighbours — a quiet card pair that warms on hover. */
            .post-nav {
              display: grid;
              grid-template-columns: 1fr 1fr;
              gap: var(--space-3);
              margin-top: var(--space-6);
              padding-top: var(--space-5);
              border-top: 1px solid var(--border-subtle);
            }
            .post-nav-link {
              display: flex;
              flex-direction: column;
              gap: 0.2rem;
              padding: var(--space-3) var(--space-4);
              border: 1px solid var(--border);
              border-radius: var(--radius-sm);
              text-decoration: none;
              transition: border-color var(--transition), background var(--transition);
            }
            .post-nav-prev { grid-column: 1; }
            .post-nav-next { grid-column: 2; text-align: right; }
            .post-nav-link:hover { border-color: color-mix(in srgb, var(--primary) 45%, transparent); background: var(--primary-tint); text-decoration: none; }
            .post-nav-label { font-size: 0.72rem; font-weight: 600; text-transform: uppercase; letter-spacing: 0.06em; color: var(--text-muted); }
            .post-nav-title { font-family: var(--font-serif); font-weight: 700; color: var(--heading); }

            .post-content h2 { margin-top: 3rem; }

            /* Tags — quiet outline pills that take the ember tint on hover
               instead of flipping to a solid fill. */
            .tag {
              display: inline-flex;
              align-items: center;
              background: transparent;
              padding: 0.15rem 0.7rem;
              border-radius: 999px;
              font-size: 0.75rem;
              color: var(--text-secondary);
              text-decoration: none;
              border: 1px solid var(--border);
              transition: color var(--transition), border-color var(--transition), background var(--transition), transform 0.1s var(--ease-out);
            }

            .tag:hover {
              background: var(--primary-tint);
              color: var(--primary-strong);
              border-color: color-mix(in srgb, var(--primary) 45%, transparent);
              text-decoration: none;
            }

            .tag:active { transform: scale(0.96); }

            /* Section list */
            ul.section-list { list-style: none; padding: 0; }

            ul.section-list li {
              margin-bottom: 0.5rem;
              padding: 0.75rem 1rem;
              background: var(--bg-subtle);
              border-radius: var(--radius-sm);
              border: 1px solid var(--border-subtle);
              transition: border-color var(--transition);
            }

            ul.section-list li:hover { border-color: var(--border); }
            ul.section-list li a { font-weight: 500; color: var(--primary); }

            .taxonomy-desc { color: var(--text-muted); margin-bottom: 1.5rem; }

            /* Pagination */
            nav.pagination { margin: 1.5rem 0; }
            nav.pagination .pagination-list { list-style: none; display: flex; gap: 0.5rem; flex-wrap: wrap; align-items: center; }
            nav.pagination a { display: inline-block; padding: 0.25rem 0.55rem; border-radius: var(--radius-sm); border: 1px solid var(--border-subtle); color: var(--text-secondary); text-decoration: none; }
            nav.pagination a:hover { color: var(--primary); border-color: var(--primary); }
            .pagination-current span { display: inline-block; padding: 0.25rem 0.55rem; border-radius: var(--radius-sm); border: 1px solid var(--primary); background: var(--primary-tint); color: var(--primary); }
            .pagination-disabled span { display: inline-block; padding: 0.25rem 0.55rem; border-radius: var(--radius-sm); border: 1px solid var(--border-subtle); color: var(--text-muted); opacity: 0.5; }

            /* Archives keep the dates on the left for scanning whole years. */
            .archive-list { list-style: none; padding: 0; margin: var(--space-5) 0; }
            .archive-entry {
              display: grid;
              grid-template-columns: 6.5rem 1fr;
              gap: var(--space-4);
              padding: 0.55rem var(--space-3);
              margin-inline: calc(-1 * var(--space-3));
              border-radius: var(--radius-sm);
              border-bottom: 1px solid var(--border-subtle);
              transition: background var(--transition);
            }
            .archive-entry:first-child { border-top: 1px solid var(--border-subtle); }
            @media (hover: hover) { .archive-entry:hover { background: var(--primary-tint); } }
            .archive-entry time {
              color: var(--text-muted);
              font-size: var(--step--1);
              font-variant-numeric: tabular-nums;
              letter-spacing: 0.02em;
              padding-top: 0.15rem;
            }
            .archive-entry a {
              font-family: var(--font-serif);
              font-weight: 500;
              color: var(--text);
              text-decoration: none;
              transition: color var(--transition);
            }
            .archive-entry a:hover { color: var(--primary); }

            .blog-footer {
              margin-top: var(--space-8);
              padding-bottom: var(--space-5);
              text-align: center;
              color: var(--text-muted);
              font-size: var(--step--1);
            }
            .blog-footer a { color: inherit; text-decoration: none; transition: color var(--transition); }
            .blog-footer a:hover { color: var(--primary); }

            #{header_controls_css}

            /* Search overlay */
            .search-overlay {
              display: none;
              position: fixed;
              inset: 0;
              background: var(--scrim);
              backdrop-filter: blur(4px);
              -webkit-backdrop-filter: blur(4px);
              z-index: 200;
              justify-content: center;
              padding-top: 12vh;
            }

            .search-overlay.active { display: flex; }

            #{search_modal_css}

            .search-input-wrap svg { flex-shrink: 0; color: var(--text-muted); }

            :focus-visible { outline: 2px solid var(--primary); outline-offset: 2px; }
            .search-input-wrap:focus-within { outline: 2px solid var(--primary); outline-offset: 2px; }
            .skip-link { position: absolute; top: -100px; left: 0; background: var(--primary); color: var(--bg); padding: 0.5rem 1rem; z-index: 1000; }
            .skip-link:focus { top: 0; }
            .search-input-wrap input {
              flex: 1;
              border: none;
              outline: none;
              font-size: 1rem;
              font-family: inherit;
              color: var(--text);
              background: transparent;
            }

            .search-input-wrap input::placeholder { color: var(--text-muted); }

            .search-input-wrap kbd {
              font-size: 0.65rem;
              padding: 0.15rem 0.4rem;
              border: 1px solid var(--border);
              border-radius: 3px;
              background: var(--bg-raised);
              box-shadow: 0 1px 0 var(--border);
              color: var(--text-muted);
              font-family: inherit;
              cursor: pointer;
              line-height: 1.4;
            }

            .search-results { overflow-y: auto; padding: 0.5rem; }

            .search-result-item {
              display: block;
              padding: 0.6rem 0.75rem;
              border-radius: var(--radius-sm);
              text-decoration: none;
              color: var(--text);
              cursor: pointer;
              transition: background 0.1s;
            }

            .search-result-item:hover, .search-result-item.active { background: var(--bg-subtle); text-decoration: none; }
            .search-result-item .search-result-title { font-weight: 500; font-size: 0.9rem; margin-bottom: 0.15rem; }
            .search-result-item .search-result-snippet { font-size: 0.8rem; color: var(--text-secondary); line-height: 1.4; display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
            .search-result-item .search-result-snippet mark { background: color-mix(in srgb, var(--primary) 15%, transparent); color: var(--primary-strong); border-radius: 2px; padding: 0 1px; }
            .search-no-results { padding: 2rem 1rem; text-align: center; color: var(--text-muted); font-size: 0.9rem; }

            #{search_hint_css}

            /* Search trigger press feedback */
            .search-trigger { transition: border-color var(--transition), color var(--transition), transform 0.1s var(--ease-out); }
            .search-trigger:active { transform: scale(0.96); }

            /* Reading progress — a 2px ember thread across the top of post
               pages, driven entirely by CSS scroll-driven animation. Browsers
               without animation-timeline (and reduced-motion readers) simply
               never see it. */
            #{reading_progress_css}

            @media (max-width: 768px) {
              :root { --header-h: 64px; }
              .blog-header { padding: 0 1.25rem; }
              .blog-header .logo { order: 1; }
              .blog-header .header-right { order: 2; }
              #site-menu { display: block; max-width: none; margin: 0; }
              .blog-header nav:not(.lang-switcher) { display: block; }
              .blog-header .lang-switcher { flex-wrap: wrap; }
              .blog-main { padding: var(--space-5) 1.25rem; }
              .blog-main .post-item, .archive-entry { grid-template-columns: 1fr; gap: 0.2rem; }
              .post-item-body { grid-area: auto; }
              .archive-entry time { padding-top: 0; }
              .post-nav { grid-template-columns: 1fr; }
              .post-nav-next { grid-column: auto; text-align: left; }
            }

            @media (prefers-reduced-motion: reduce) {
              *, *::before, *::after { transition-duration: 0.01ms !important; animation-duration: 0.01ms !important; animation-iteration-count: 1 !important; }
            }
            CSS
        end

        # Blog header navigation HTML
        private def blog_nav_html : String
          <<-HTML
            <header class="blog-header h-card">
              <div class="blog-header-inner">
                <a href="{{ base_url }}{{ lang_prefix }}/" class="logo u-url p-name">#{hearth_svg}<span>{{ site.title | e }}</span></a>
                #{menu_toggle_html}
                <div id="site-menu">
                  #{navigation}
                  #{lang_switcher_html}
                </div>
                #{header_controls_html}
              </div>
            </header>
            HTML
        end

        # Put the site identity in the masthead and the page title above the feed.
        private def blog_home_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
                <header class="h-entry">
                  <h1 class="p-name">{% if page.title is present %}{{ page.title | e }}{% else %}Latest posts{% endif %}</h1>
                  {% if content %}<div class="home-intro e-content">{{ content }}</div>{% endif %}
                  #{entry_url}
                </header>
                <ul class="post-list h-feed">
                  {% for p in site.pages | selectattr("date") | rejectattr("draft") | selectattr("language", "equalto", page_language) | sort(attribute="date", reverse=true) %}
                  {% if loop.index <= 5 %}
                    <li class="post-item h-entry">
                      <time class="post-date dt-published" datetime="{{ p.date }}">{{ p.date }}</time>
                      <div class="post-item-body">
                        <h2 class="post-title"><a class="u-url p-name" href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a></h2>
                        {% if p.description %}<p class="post-excerpt">{{ p.description | e }}</p>{% endif %}
                      </div>
                    </li>
                  {% endif %}
                  {% endfor %}
                </ul>
                <p class="home-more"><a href="{{ base_url }}{{ lang_prefix }}/posts/">View all posts</a></p>
            {% include "footer.html" %}
            HTML
        end

        private def blog_page_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
                <article class="h-entry">
                  {% if page.title is present %}<h1 class="p-name">{{ page.title | e }}</h1>{% endif %}
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>
            {% include "footer.html" %}
            HTML
        end

        # Blog-specific section template (Jinja2 syntax)
        private def blog_section_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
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
            {% include "footer.html" %}
            HTML
        end

        # Blog-specific post template (Jinja2 syntax)
        #
        # The tag pills are omitted for `--skip-taxonomies` sites so posts
        # never link to `/tags/…` pages that don't exist. `get_taxonomy_url`
        # handles term slugs, base_url, and language prefixes.
        private def post_template(skip_taxonomies : Bool = false) : String
          tags_block = skip_taxonomies ? "" : <<-TAGS

            {% if page.tags and not page.unlisted %}
            <div class="post-tags">
              {% for t in page.tags %}<a class="tag p-category" href="{{ get_taxonomy_url(kind='tags', term=t) }}">{{ t | e }}</a>{% endfor %}
            </div>
            {% endif %}
            TAGS
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="reading-progress" aria-hidden="true"></div>
            <div class="blog-container">
              <main id="main" class="blog-main">
                <article class="post h-entry">
                  <header class="post-header">
                    <h1 class="p-name">{{ page.title | e }}</h1>
                    <div class="post-meta">
                      {% if page.date %}<time class="dt-published" datetime="{{ page.date }}">{{ page.date }}</time>{% endif %}
                      {% if page.reading_time %}{% if page.date %}<span class="post-meta-sep">·</span> {% endif %}<span class="post-reading-time">{{ page.reading_time }} min read</span>{% endif %}
                    </div>#{tags_block}
                  </header>
                  <div class="post-content e-content">
                    {{ content }}
                  </div>

                  {# Series nav walks `series_pages` (ordered by series_weight)
                     via the 1-based `series_index`, NOT page.lower/page.higher
                     — those are the section's flat date-ordered neighbours, so
                     they ordered chapters by date and even linked non-series
                     posts. #}
                  {# Guard on `series_pages` too: with [series] disabled (or a
                     single-post series) the engine never populates series_pages,
                     so without this the nav rendered as an orphan box carrying
                     only the series name and no prev/next links. #}
                  {% if page.series and page.series_pages %}
                  <nav class="series-nav" aria-label="Series navigation">
                    {% if page.series_index > 1 %}
                    <a href="{{ base_url }}{{ page.series_pages[page.series_index - 2].url }}" class="series-prev" rel="prev">← {{ page.series_pages[page.series_index - 2].title | e }}</a>
                    {% endif %}
                    <span class="series-name">{{ page.series | e }}</span>
                    {% if page.series_index < (page.series_pages | length) %}
                    <a href="{{ base_url }}{{ page.series_pages[page.series_index].url }}" class="series-next" rel="next">{{ page.series_pages[page.series_index].title | e }} →</a>
                    {% endif %}
                  </nav>
                  {% endif %}

                  {# Related posts (shown when [related] is enabled and matches exist). #}
                  {% if page.related_posts %}
                  <aside class="related-posts" aria-label="Related posts">
                    <h2 class="related-title">Related posts</h2>
                    <ul>
                      {% for r in page.related_posts %}
                      <li><a href="{{ base_url }}{{ r.url }}">{{ r.title | e }}</a></li>
                      {% endfor %}
                    </ul>
                  </aside>
                  {% endif %}

                  {# Older/newer neighbours. page.lower/page.higher are the
                     flat reading chain, which for a date-sorted feed runs
                     newest to oldest: lower is the newer post, higher the
                     older one. Both links are guarded to stay inside this
                     post's section and to skip section indexes. #}
                  {% if (page.lower and page.lower.section == page.section and not page.lower.is_section) or (page.higher and page.higher.section == page.section and not page.higher.is_section) %}
                  <nav class="post-nav" aria-label="More posts">
                    {% if page.lower and page.lower.section == page.section and not page.lower.is_section %}
                    <a class="post-nav-link post-nav-prev" href="{{ base_url }}{{ page.lower.url }}" rel="prev">
                      <span class="post-nav-label">Newer</span>
                      <span class="post-nav-title">{{ page.lower.title | e }}</span>
                    </a>
                    {% endif %}
                    {% if page.higher and page.higher.section == page.section and not page.higher.is_section %}
                    <a class="post-nav-link post-nav-next" href="{{ base_url }}{{ page.higher.url }}" rel="next">
                      <span class="post-nav-label">Older</span>
                      <span class="post-nav-title">{{ page.higher.title | e }}</span>
                    </a>
                    {% endif %}
                  </nav>
                  {% endif %}
                  #{entry_url}
                </article>
            {% include "footer.html" %}
            HTML
        end

        # Blog-specific 404 template — wraps the message in the same
        # blog-container/blog-main scaffolding the rest of the site uses,
        # so the page actually shows the nav and the closing tags from
        # `footer.html` line up. Previously this used the generic
        # `not_found_template` (`<main class="site-main">`) which left
        # an unmatched `</main></div>` after the footer ran.
        private def blog_not_found_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
                <h1>404 Not Found</h1>
                <p>The page you are looking for does not exist.</p>
                <p><a href="{{ base_url }}{{ lang_prefix }}/">Return to home</a></p>
            {% include "footer.html" %}
            HTML
        end

        # Blog-specific taxonomy template — wraps the term list in the
        # same chrome as page.html so the footer's closing tags match.
        private def blog_taxonomy_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
                <article class="h-entry">
                  <h1 class="p-name">{{ page.title | e }}</h1>
                  <p class="taxonomy-desc">Browse all terms in this taxonomy:</p>
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>
            {% include "footer.html" %}
            HTML
        end

        private def blog_taxonomy_term_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
                <article class="h-entry">
                  <h1 class="p-name">{{ page.title | e }}</h1>
                  <p class="taxonomy-desc">Posts tagged with this term:</p>
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>
            {% include "footer.html" %}
            HTML
        end

        # Generates a sample post date relative to today, so a freshly
        # scaffolded site never shows a stale "last post was in 2024" feel.
        private def sample_date(offset_days : Int32) : String
          (Time.utc - offset_days.days).to_s("%Y-%m-%d")
        end

        # Content files
        private def render_page(
          title : String?,
          body : String,
          skip_taxonomies : Bool,
          date : String? = nil,
          description : String? = nil,
          tags : Array(String)? = nil,
          categories : Array(String)? = nil,
          authors : Array(String)? = nil,
        ) : String
          String.build do |str|
            str << "+++\n"
            str << "title = \"#{title}\"\n" if title
            str << "date = \"#{date}\"\n" if date
            unless skip_taxonomies
              str << "tags = #{tags.inspect}\n" if tags
              str << "categories = #{categories.inspect}\n" if categories
              str << "authors = #{authors.inspect}\n" if authors
            end
            str << "description = \"#{description}\"\n" if description
            str << "+++\n\n"
            str << body
          end
        end

        private def index_content(skip_taxonomies : Bool) : String
          render_page(
            title: "Latest posts",
            body: skip_taxonomies ? "" : "Browse posts by [Tags](/tags/), [Categories](/categories/), or [Authors](/authors/).\n",
            skip_taxonomies: skip_taxonomies,
            description: "Recent posts and notes.",
            tags: ["home"]
          )
        end

        private def about_content(skip_taxonomies : Bool) : String
          body = <<-BODY
            Edit `content/about.md` to tell readers who you are, what you write about and how to get in touch.
            BODY

          render_page(
            title: "About",
            body: body,
            skip_taxonomies: skip_taxonomies,
            description: "A short introduction to this blog and its author.",
            tags: ["about"],
            categories: ["pages"]
          )
        end

        private def posts_index_content : String
          <<-CONTENT
            +++
            title = "Posts"
            description = "An index of every published blog post."
            # Child pages of this section render with templates/post.html
            # (article layout with publish date, meta, and series navigation).
            page_template = "post"
            +++

            Browse all blog posts below.
            CONTENT
        end

        private def sample_post_1(skip_taxonomies : Bool) : String
          body = <<-BODY
            Every blog starts somewhere, and this one starts here. The site around this post is powered by Hwaro, a fast static site generator written in Crystal.

            ## What the samples show

            Three sample posts (including this one) demonstrate how dates, tags, and categories flow through the homepage feed, the archives, and the taxonomy pages. When you're ready to write for real:

            - Delete the samples under `content/posts/`.
            - Run `hwaro new posts/my-first-post.md` to start a post; the archetype fills in the front matter.
            - Publish with `hwaro build`.

            The feed and archives pick up new posts automatically. Nothing else to wire up.
            BODY

          render_page(
            title: "Hello World",
            body: body,
            skip_taxonomies: skip_taxonomies,
            date: sample_date(10),
            description: "Where this blog starts, and how to make it yours.",
            tags: ["introduction", "hello"],
            categories: ["general"],
            authors: ["admin"]
          )
        end

        private def sample_post_2(skip_taxonomies : Bool) : String
          body = <<-BODY
            In this post, I'll walk you through the basics of setting up and using Hwaro.

            ## Installation

            First, make sure you have Crystal installed. Then:

            ```bash
            git clone https://github.com/hahwul/hwaro
            cd hwaro
            shards build
            ```

            ## Creating Your First Site

            ```bash
            hwaro init my-blog --scaffold blog
            cd my-blog
            hwaro serve
            ```

            That's it! Your blog is now running at `http://localhost:3000`.

            ## Next Steps

            - Customize your templates in the `templates/` directory
            - Add new posts in `content/posts/`
            - Configure your site in `config.toml`
            BODY

          render_page(
            title: "Getting Started with Hwaro",
            body: body,
            skip_taxonomies: skip_taxonomies,
            date: sample_date(5),
            description: "A beginner's guide to building websites with Hwaro.",
            tags: ["tutorial", "getting-started", "hwaro"],
            categories: ["tutorials"],
            authors: ["admin"]
          )
        end

        private def sample_post_3(skip_taxonomies : Bool) : String
          body = <<-BODY
            Hwaro uses Markdown for content. Here are some useful formatting tips.

            ## Text Formatting

            - **Bold text** using `**bold**`
            - *Italic text* using `*italic*`
            - `Inline code` using backticks

            ## Code Blocks

            Use triple backticks for code blocks:

            ```crystal
            puts "Hello from Crystal!"
            ```

            ## Lists

            Ordered lists:
            1. First item
            2. Second item
            3. Third item

            Unordered lists:
            - Item one
            - Item two
            - Item three

            ## Links and Images

            Create a link with square brackets around the text and parentheses
            around the URL, for example [Hwaro on GitHub](https://github.com/hahwul/hwaro).
            Prefix the same form with `!` to embed an image instead.

            ## Tables

            | Syntax | Renders as |
            |--------|------------|
            | `**bold**` | **bold** |
            | `*italic*` | *italic* |
            | `` `code` `` | `code` |

            ## Blockquotes

            > This is a blockquote.
            > It can span multiple lines.

            Happy writing!
            BODY

          render_page(
            title: "Markdown Tips and Tricks",
            body: body,
            skip_taxonomies: skip_taxonomies,
            date: sample_date(0),
            description: "Learn useful Markdown formatting techniques for your blog posts.",
            tags: ["markdown", "writing", "tips"],
            categories: ["tutorials"],
            authors: ["admin"]
          )
        end

        # Archives page front matter — picks up `templates/archives.html`
        # which actually renders the archive listing dynamically. The
        # body is just an intro line that lives above the generated
        # list; the template iterates `site.pages` to do the work.
        # Replaces the previous placeholder that only said "Browse all
        # posts by date" without rendering anything (gh#523).
        private def archives_content : String
          <<-CONTENT
            +++
            title = "Archives"
            template = "archives"
            description = "Every blog post, sorted by date."
            [extra]
            og_type = "website"
            +++

            Browse every post by date.
            CONTENT
        end

        # Archives template (Jinja2 syntax). Lists every dated,
        # non-draft, non-index page sorted newest-first. Filtering on
        # `date` truthiness instead of a hardcoded section name keeps
        # the page useful when the user renames `posts/` or adds dated
        # content under another section. Users who only want one
        # section can override this template and add a
        # `selectattr("section", "equalto", "...")` filter.
        #
        # We avoid `{% set %}` year-grouping because Crinja doesn't
        # implement Jinja2's `namespace()` helper that would otherwise
        # let us track the current year across iterations cleanly.
        #
        # `selectattr("language", "equalto", page_language)` keeps a
        # multilingual site's archives scoped to the current language —
        # without it every language's posts pile into one list.
        private def archives_template : String
          <<-HTML
            {% include "header.html" %}
            {% include "partials/nav.html" %}
            {% include "partials/search.html" %}
            <div class="blog-container">
              <main id="main" class="blog-main">
                <article class="h-entry">
                  {% if page.title is present %}<h1 class="p-name">{{ page.title | e }}</h1>{% endif %}
                  <div class="e-content">{{ content }}</div>
                  #{entry_url}
                </article>

                <ul class="archive-list h-feed">
                {% for p in site.pages | selectattr("date") | rejectattr("draft") | selectattr("language", "equalto", page_language) | sort(attribute="date", reverse=true) %}
                  <li class="archive-entry h-entry">
                    <time class="dt-published" datetime="{{ p.date }}">{{ p.date }}</time>
                    <a class="u-url p-name" href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a>
                  </li>
                {% endfor %}
                </ul>
            {% include "footer.html" %}
            HTML
        end
      end
    end
  end
end
