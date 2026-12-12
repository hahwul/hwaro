+++
title = "First Site"
description = "Create and preview a blog with Hwaro"
weight = 2
toc = true
+++

This guide uses the blog scaffold to create and preview a site.

## 1. Create Project

```bash
hwaro init my-site --scaffold blog
cd my-site
```

Built-in scaffolds:

| Scaffold | Description |
|----------|-------------|
| `simple` | Landing pages, small sites (default) |
| `bare` | Minimal structure with semantic HTML only |
| `blog` | Posts with tags, reading time, and older/newer post navigation |
| `docs` | Documentation with sidebar and prev/next page navigation |
| `book` | Book with chapters, prev/next navigation, keyboard shortcuts |

The four styled scaffolds pair Charter headings with a small hearth mark.
In `simple`, expand **Explore the project files** to find the layout and
configuration files. On small screens, the menu button opens the post
navigation in `blog` or the full sidebar in `docs`. In `book`, open the
chapter list to switch languages, or follow the links at the end of a
chapter to keep reading.

To change the colors, edit `--bg`, `--text` and `--primary` in
`templates/header.html` for `simple` or `static/css/style.css` for the
other styled scaffolds. Each `light-dark()` pair lists the light color
first and the dark color second. To remove the mark beside the site title,
delete the SVG with `class="hearth"` in `templates/header.html` for
`simple` or `templates/partials/nav.html` for the others.

The theme follows the reader's system setting. The header button cycles
through automatic, light and dark modes. The browser saves the choice in
`localStorage` and applies it before the first paint.

The styled scaffolds include a translucent sticky header and use native
view transitions between pages in browsers that support them. Blog posts
and book chapters show reading progress with CSS. Animations follow the
reader’s `prefers-reduced-motion` setting.

{% preview_gallery() %}
<a class="preview-item" href="/images/scaffolds/scaffold-simple.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-simple.png" alt="simple scaffold" width="1280" height="800" loading="lazy"><div class="preview-label"><code>simple</code> — Landing pages, small sites</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-bare.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-bare.png" alt="bare scaffold" width="1280" height="800" loading="lazy"><div class="preview-label"><code>bare</code> — Minimal structure, semantic HTML only</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-blog.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-blog.png" alt="blog scaffold" width="1280" height="800" loading="lazy"><div class="preview-label"><code>blog</code> — Posts with tags and categories</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-docs.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-docs.png" alt="docs scaffold" width="1280" height="800" loading="lazy"><div class="preview-label"><code>docs</code> — Documentation with sidebar</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-book.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-book.png" alt="book scaffold" width="1280" height="800" loading="lazy"><div class="preview-label"><code>book</code> — Book with chapters</div></a>
{% end %}

Browse [Hwaro Examples](https://examples.hwaro.hahwul.com/) for sample sites you can adapt.

## 2. Start Development Server

```bash
hwaro serve
```

Open `http://localhost:3000`. Changes reload automatically.

## 3. Project Structure

```
my-site/
├── config.toml      # Site configuration
├── content/         # Markdown content
│   ├── index.md     # Homepage
│   ├── about.md
│   └── posts/       # Blog section
│       ├── _index.md
│       └── hello-world.md
├── templates/       # Jinja2 templates
├── static/          # Static files (CSS, JS, images)
├── archetypes/      # Front matter templates for hwaro new
├── AGENTS.md        # Instructions for AI coding agents (skip with --skip-agents-md)
├── data/            # Optional: JSON/YAML/TOML exposed as site.data (CSV via load_data())
└── public/          # Generated output
```

### Where files go

Two rules cover most of it.

**`data/` sits at the project root**, next to `config.toml`, not under `content/`. Every file in it is loaded automatically and keyed by its filename, so `data/team.json` is available in any template as `site.data.team`:

```jinja
{% for member in site.data.team %}
  <li>{{ member.name | e }}</li>
{% endfor %}
```

Subdirectories nest (`data/users/alice.yml` → `site.data.users.alice`). `hwaro init` does not create this directory; add it when you need it. See [Data Model](/templates/data-model/) for the full rules.

**Assets go in `static/`.** `static/images/photo.jpg` is copied to the output as `/images/photo.jpg`, so you reference it with a leading slash:

```
{{ figure(src="/images/photo.jpg", caption="A photo") }}
```

Keep the leading `/` even when you deploy to a sub-path such as `example.com/my-site/`. Hwaro rewrites root-relative `src` and `href` values to include the `base_url` sub-path at build time, so the same content works in both places.

A value that already starts with the sub-path (`/my-site/about/`) is left as written. The exception is a top-level section named like the sub-path: with `base_url = "https://example.com/docs"` and `content/docs/intro.md`, `/docs/intro/` is rewritten to `/docs/docs/intro/`, the only page it can name. When `/intro/` exists too, the link is kept as written; link with `@/docs/intro.md` to leave no doubt.

You can also keep an asset next to the page that uses it, inside `content/`, but that is opt-in. Enable [Content Files](/features/content-files/) first:

```toml
[content.files]
allow_extensions = ["jpg", "png", "svg", "pdf"]
```

## 4. Edit Configuration

Open `config.toml`:

```toml
title = "My Site"
description = "A site built with Hwaro"
base_url = "https://example.com"
```

## 5. Create a Page

```bash
hwaro new content/contact.md
```

> **Tip:** run `hwaro new` with no arguments to open an interactive wizard that
> suggests a path and collects the title, description, tags, and more for you.

Edit `content/contact.md`:

```markdown
+++
title = "Contact"
+++

Reach me at hello@example.com.
```

Visit `http://localhost:3000/contact/`.

## 6. Create a Section

Sections group related content. Create a blog section:

```bash
mkdir -p content/blog
```

Create `content/blog/_index.md`:

```markdown
+++
title = "Blog"
sort_by = "date"
+++

My blog posts.
```

Create `content/blog/first-post.md`:

```markdown
+++
title = "My First Post"
date = "2024-01-15"
tags = ["hello"]
+++

Hello, world!
```

Visit `http://localhost:3000/blog/`.

## 7. Build for Production

```bash
hwaro build
```

Deploy the `public/` directory to any static host. See [Deploy to GitHub Pages](/deploy/github-pages/) for a quick setup.

## Optional: Build with an AI Agent

If you work with Claude Code, Cursor, Codex, or another skill-aware agent, Hwaro
ships two [Agent Skills](/integrations/skills/) that teach it how to drive the
project you just created:

| Skill | What it does |
|-------|--------------|
| `hwaro` | Runs the CLI properly (`init`, `new`, `serve`, `build`, `doctor`, and the content tools) using the `--json` output contract and `HWARO_E_*` exit codes instead of guessing from text. |
| `hwaro-design` | Designs and rethemes the site inside Hwaro's Crinja templates and `light-dark()` design tokens, under an anti-slop discipline that avoids generic AI-looking layouts. |

Install both with one command:

```bash
npx skills add hahwul/hwaro
```

Then ask the agent something like *"add a projects section to this Hwaro site"*
or *"retheme this blog to a warm dark palette"*, and it loads the matching skill on
its own. See [Agent Skills](/integrations/skills/) for manual install paths and
per-agent directories, and [AGENTS.md](/start/tools/agents-md/) to record
project-specific conventions the agent should follow first.

## Next Steps

- [CLI Commands](/start/cli/) — All available commands
- [Configuration](/start/config/) — Full config reference
- [Writing Content](/writing/) — Pages, sections, taxonomies
- [Agent Skills](/integrations/skills/) — Let an AI agent build and design the site
- [Deploy](/deploy/) — Hosting and deployment guides
