+++
title = "Configuration"
description = "Site configuration reference for config.toml"
weight = 4
toc = true
+++

All site configuration lives in `config.toml` at the project root.

<details class="guide-note">
<summary>Value formats and configuration warnings</summary>

Any option documented as a list of strings also accepts a single string, which is read as a one-item list: `sections = "posts"` means `sections = ["posts"]`. An empty string, such as `exclude = "${SITEMAP_EXCLUDE:-}"` with the variable unset, counts as not set and keeps the default. A value that is neither a string nor a list (`fields = true`) is ignored with a warning. So is a boolean option given anything but `true` or `false`: `safe = "true"` (a quoted bool) keeps the default and warns.

Unknown top-level keys are reported instead of silently ignored. A typo'd
`[markdonw]` or `titel = "…"` would otherwise disable a feature with no
feedback. Hwaro warns with a suggestion when one is close to a real key:

```
Unknown key 'markdonw' in config.toml — hwaro does not read it. Did you mean 'markdown'?
```

A key hwaro read before 1.0 says so instead. Every `config.toml` written by
an older `hwaro init` has a `[plugins]` section, which 1.0 removed:

```
Key 'plugins' in config.toml was removed in 1.0 — hwaro does not read it; delete the [plugins] section to silence this warning.
```

`hwaro doctor --fix` deletes it when it holds only the old default
(`processors = ["markdown"]`) or nothing. [Upgrading to 1.0](/start/upgrading/)
lists everything else that changed.

The check covers top-level keys only: a misspelled key nested inside a
section (`[markdown] emoij = true`) is not reported, so double-check nested
keys against the tables below. A known section written in the wrong
shape, such as `highlight = false` instead of a `[highlight]` table or
`taxonomies = ["tags"]` instead of `[[taxonomies]]` entries, is ignored with a
warning as well. `sitemap = true` is the one short form still accepted: it
means `[sitemap] enabled = true`. A list of tables inside a section written with
single brackets, such as `[robots.rules]` or `[menus.main]` instead of
`[[robots.rules]]` or `[[menus.main]]`, is ignored with a warning too.

</details>

## Site Settings

```toml {name="config.toml"}
title = "My Site"
description = "A blog about Crystal"
base_url = "https://example.com"
```

| Key | Type | Description |
|-----|------|-------------|
| title | string | Site title |
| description | string | Site description |
| base_url | string | Production URL (no trailing slash) |
| default_language | string | Language for files without a language suffix (default `en`). See [Multilingual](/features/multilingual/) |

## Environment Variables

You can reference environment variables in `config.toml`. Values are substituted before TOML parsing.

```toml
base_url = "${SITE_URL}"
title = "$SITE_TITLE"
description = "${SITE_DESC:-My awesome site}"
```

| Syntax | Description |
|--------|-------------|
| `${VAR}` | Substitute with env var value |
| `$VAR` | Same as above (bare form) |
| `${VAR:-default}` | Use `default` if `VAR` is unset or empty |

Missing variables without defaults are left as-is and produce a build warning. An unset variable in `base_url` stops `hwaro build` with an error naming it unless `--base-url` is passed; `hwaro serve`, which uses its own local URL, and the other commands keep working. Hooks and deploy commands are left to the shell. See [Environment Variables](/features/env-variables/) for that and for template usage.

## Build Options

```toml
[build]
output_dir = "public"
drafts = false
parallel = true
cache = false
hooks.pre = ["npm install", "npx tsc"]
hooks.post = ["npm run minify"]
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| output_dir | string | "public" | Output directory |
| drafts | bool | false | Include draft content |
| parallel | bool | true | Parallel processing |
| cache | bool | false | Enable build caching |
| template_deps | bool | true | Track template dependencies so a template edit only rebuilds the pages that render it |
| write_stats | bool | false | Write `hwaro_stats.json` (tags, classes and ids used by the rendered pages) at the project root for Tailwind and similar tools. See [Asset Pipeline](/features/asset-pipeline/#used-selector-manifest-tailwind) |
| hooks.pre | array | [] | Commands to run before build |
| hooks.post | array | [] | Commands to run after build |

`output_dir`, `drafts`, `parallel` and `cache` each back a `hwaro build` flag, and the flag wins:

```
command-line flag  >  config.toml  >  built-in default
```

So `hwaro build -o dist` overrides `output_dir` in config, and `hwaro build --drafts` still includes drafts when `drafts = false`. The reverse does not exist: there is no `--no-drafts` or `--no-cache` to turn a config value back off, so set those keys only when you want them on for every build. `--no-parallel` is the one exception, and it overrides `parallel = true`.

`drafts`, `parallel` and `cache` apply to `hwaro serve` as well. `output_dir` does not: serve always builds into its own `.hwaro/serve/` and leaves `output_dir` untouched (see the [serve command](/start/cli/#serve)). `hwaro deploy` does follow `output_dir`: when `[deployment] source_dir` is not set, it deploys `output_dir` rather than assuming `public`.

`output_dir` may be relative to the project or absolute. A relative path that escapes the project (`../out`) or an empty value is ignored with a warning, and the default `public` is used instead.

See [Build Hooks](/features/build-hooks/) for error handling and use cases.

## Markdown

```toml
[markdown]
safe = false
lazy_loading = false
emoji = false
footnotes = true
task_lists = true
definition_lists = true
mermaid = false
math = false
math_engine = "katex"
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| safe | bool | false | Strip raw HTML from markdown |
| lazy_loading | bool | false | Automatically add `loading="lazy"` to images |
| emoji | bool | false | Convert emoji shortcodes (e.g. `:smile:`) to emoji characters |
| footnotes | bool | true | Enable footnote syntax (`[^1]`) |
| task_lists | bool | true | Enable task list syntax (`- [ ]` / `- [x]`) |
| task_list_classes | bool | false | Add GFM classes (`task-list-item`, `contains-task-list`) to task-list markup |
| definition_lists | bool | true | Enable definition list syntax (`Term\n: Definition`) |
| mermaid | bool | false | Render ` ```mermaid ` blocks as `<div class="mermaid">` |
| math | bool | false | Enable math syntax (`$...$` and `$$...$$`) |
| math_engine | string | "katex" | Math rendering engine (`"katex"` or `"mathjax"`) |
| admonitions | bool | true | GitHub-style `> [!NOTE]` blockquotes become admonition blocks |
| heading_ids | bool | true | Custom heading IDs (`## Heading {#custom-id}`) |
| ins | bool | false | Inserted text (`++text++` → `<ins>text</ins>`) |
| mark | bool | false | Highlighted text (`==text==` → `<mark>text</mark>`) |
| sub | bool | false | Subscript (`~text~` → `<sub>text</sub>`) |
| sup | bool | false | Superscript (`^text^` → `<sup>text</sup>`) |
| attributes | bool | false | Generalized `{#id .class key=val}` blocks on headings and inline images |
| smart_punctuation | bool | false | Typographic quotes/dashes/ellipses (`"x"` → “x”, `--` → –, `...` → …) |
| containers | bool | false | `:::note Title` … `:::` custom containers (admonition markup) |
| wikilinks | bool | false | Obsidian syntax: `[[wikilinks]]`, `![[image]]` embeds, `![[note]]` transclusion and foldable `> [!type]-` callouts (see [Wikilinks & Backlinks](/writing/obsidian/)) |
| insert_anchor_links | string | "none" | Site-wide heading anchor links: `"none"`, `"left"`, or `"right"` (page front matter overrides) |
| external_links_target_blank | bool | false | Add `target="_blank" rel="noopener"` to absolute http(s) links |
| external_links_no_follow | bool | false | Add `rel="nofollow"` to absolute http(s) links |
| external_links_no_referrer | bool | false | Add `rel="noreferrer"` to absolute http(s) links |

See [Markdown Extensions](/features/markdown-extensions/) for syntax details and examples.

## Content

```toml
[content]
summary_length = 70
summary_ellipsis = "…"
backlinks = false
ignore = ["README.md", "_templates", "**/*.excalidraw.md"]
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| summary_length | int | 70 | Automatic summary length for pages without `<!-- more -->` or `description`: words for space-delimited text, characters ×2 for CJK-dominant text. `0` disables the automatic summary |
| summary_ellipsis | string | "…" | Appended to an automatic summary only when text was cut |
| backlinks | bool | false | Fill `page.backlinks` with the pages linking to each page (see [Wikilinks & Backlinks](/writing/obsidian/#backlinks)) |
| ignore | array | [] | Glob patterns, relative to `content/`, for files Hwaro never reads (see below) |

### Ignoring content files

Every Markdown file under `content/` becomes a page, so a `content/README.md` publishes `/README/`. List the paths that are not content in `ignore`, and content discovery skips them. An ignored file is never a page, a section, a bundle asset or a published file. It does not show up in listings, feeds, search or the sitemap, and no link or `[[wikilink]]` resolves to it. `hwaro serve`, `hwaro new`, `hwaro tool` (`list`, `stats`, `validate`, `check-links`, `convert`, `export`, `unused-assets`, `platform`) and `hwaro doctor` skip ignored files too.

An ignored file can still be read by name. `include_md`, `include_code` and `load_data()` with an explicit path read it as usual, so an ignored `_partials/` folder is a good home for snippets that pages include. `hwaro serve` rebuilds when one of those files changes.

- Patterns are relative to `content/`. A leading `/`, `./` or `content/` is dropped, so `/README.md` and `README.md` are the same pattern.
- They use the same glob matcher as `[content.files] disallow_paths`. `*` and `?` stay within one path segment, `**` crosses directories, `[abc]` matches one listed character, and `[^abc]` or `[!abc]` matches any other. Matching is case-sensitive. `\` is read as a path separator, not an escape. `README.md` matches only the root file. Use `**/README.md` to match it in every directory.
- A pattern that matches a folder hides everything under it, so `_templates`, `_templates/` and `_templates/**` all hide the whole folder.
- A trailing `/` matches folders only. `_*/` hides every top-level folder whose name starts with `_`, and `**/_*/` does the same at any depth. Without the slash, `_*` and `**/_*` also match files, which includes every section's `_index.md`. `hwaro doctor` warns when such a pattern hides a section index whose pages still build.
- Ignored folders are still walked, only skipped, so a very large ignored folder still costs walk time.
- Ignoring a section's `_index.md` leaves its other pages in place. They build as if the directory had no `_index.md`.
- `ignore` applies to files under `content/`. Pages generated by `[[content.generate]]` are not affected, and an ignored file no longer keeps a generated page off its path.
- A value that is not a string or a list of strings is reported with a warning and has no effect, and so is each non-string entry in the list. `ignore` under `[content.files]` has no effect either, and Hwaro warns about it.

`hwaro new` still creates a file at an ignored path, and warns that the build will not read it. Changing `ignore` is a config change: `hwaro serve` runs a full rebuild, and a `--cache` build removes the output of pages that became ignored.

See [Content Summary](/writing/pages/#content-summary) for how `page.summary` is chosen. `[content.files]`, `[content.new]`, `[[content.generate]]` and `[[content.schema]]` are documented in the feature reference below.

## Permalinks

Rewrite content directory paths to custom URL paths. Useful for site restructuring without breaking links.

```toml
[permalinks]
"old/posts" = "posts"
"2023/drafts" = "archive/2023"
```

| Source (Directory) | Target (URL Path) | Example Effect |
|-------------------|-------------------|----------------|
| `content/old/posts/a.md` | `posts/` | `/old/posts/a/` -> `/posts/a/` |

Rules are evaluated in declaration order and the **first** source that matches the page's directory (exactly or as a parent prefix) wins. Later rules are never consulted for that page. Declare specific prefixes before broad ones (`"posts/tech"` before `"posts"`), or the broad rule shadows the specific one. This applies to token patterns too, and especially to the `""` catch-all: put it **last**, after every other rule.

### Token patterns

A target containing `:token` segments is a Hugo-style pattern that rebuilds the whole URL instead of remapping the directory:

```toml
[permalinks]
"posts" = "/:year/:month/:day/:slug/"
```

With `content/posts/hello.md` dated `2026-03-05`, the page is published at `/2026/03/05/hello/`.

| Token | Expands to |
|-------|------------|
| `:year` | Page date year (`2026`) |
| `:month` | Page date month, zero-padded (`03`) |
| `:day` | Page date day, zero-padded (`05`) |
| `:slug` | Front-matter `slug`, or the filename stem when unset |
| `:title` | Slugified front-matter `title` (falls back to `:slug` when it slugifies to nothing) |
| `:section` | The page's section path (`posts/tech`); empty for root pages, collapsing the segment |
| `:filename` | The filename stem, ignoring any `slug` override |

Notes:

- Tokens must be whole path segments; unknown tokens fail the config load.
- Patterns apply to leaf pages only. Section `_index` and bundle `index` pages skip pattern rules (they keep their directory URL, or a later plain remap rule).
- A page without a `date` that matches a pattern using `:year`/`:month`/`:day` fails the build. Add a date, set an explicit `path` in front matter, or drop the date tokens. Pages that never publish are exempt: drafts (without `--drafts`), expired/future-dated pages, and headless `render: false` pages don't block the build.
- An explicit `path` in front matter always wins over any permalink rule.
- An empty source key (`""` or `"/"`) makes a pattern rule a catch-all for every page. Declare it last, since first-match ordering means it would shadow any rule after it.
- For non-default languages the `/lang/` prefix comes first: `/ko/2026/03/05/hello/`.
- On a [versioned site](/features/versioned-docs/#url-mapping) a rule key names the *published* directory, not the source one. With `latest_at_root`, the latest version is `docs` and an older one is `docs/v1`, so a key for the latest's source directory (`docs/v2`) never matches. A remap `"docs" = "manual"` moves every version together (`/manual/`, `/manual/v1/`), while `"docs/v1" = "legacy"` moves only v1. A token pattern rebuilds the whole URL and drops the version segment unless it uses `:section`: `"docs" = "/ref/:slug/"` sends both versions of `install` to `/ref/install/` (a duplicate output path warning, one page is not written), whereas `"/ref/:section/:slug/"` keeps `/ref/docs/install/` and `/ref/docs/v1/install/`.

## Links

Control how unresolved `@/path.md` internal links are treated during the build.

```toml
[links]
broken_internal = "error"
broken_anchors = "warn"
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| broken_internal | string | "warn" | `"warn"` logs each unresolved `@/` link and keeps the raw markup; `"error"` fails the build (exit code 5) with one aggregated list of every offender |
| broken_anchors | string | "ignore" | `"warn"` or `"error"` checks `@/page.md#id` and same-page `#id` links in page content against the `id`/`name` attributes in the target's rendered HTML (headings, `{#id}`, shortcodes, templates, footnotes); `"error"` fails the build listing `source → link → missing id`. `"ignore"` skips the check |

See [Internal Links](/writing/pages/#internal-links) for the `@/` link syntax and the `--cache` caveat in strict mode.

When anchor checking is enabled, `hwaro build` checks fragment links from pages reused from `--cache` too. The check reads each target page’s rendered HTML from disk, so it can validate links to targets that are also cache hits.

## Taxonomies

```toml
[[taxonomies]]
name = "tags"
feed = true
paginate_by = 10

[[taxonomies]]
name = "categories"
feed = true
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| name | string | — | Taxonomy name (used in front matter) |
| feed | bool | false | Generate RSS feed for each term |
| sitemap | bool | true | Include taxonomy pages in sitemap |
| paginate_by | int | — | Items per page on term pages |
| sort_by | string | "date" | Order of pages within a term: `"date"` (newest first), `"published"` (newest first, ignoring `updated`), `"title"`, or `"weight"` |
| reverse | bool | false | Flip whichever order `sort_by` produced |
| terms_sort_by | string | "name" | Order of the terms list on the taxonomy index: `"name"` or `"count"` |

Term feeds stay reverse-chronological regardless of `sort_by`. See
[Taxonomies](/writing/taxonomies/#sorting) for the full sorting rules.

## Menus

Named navigation menus, rendered in templates via `site.menus` / `get_menu()`.

```toml
[[menus.main]]
name = "Posts"
url = "/posts/"
weight = 1

[[menus.main]]
name = "About"
url = "/about/"
weight = 2
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| name | string | — | **Required.** Entry skipped (with a warning) if missing. |
| url | string | "" | Root-relative or absolute `http(s)://`/`//` URL. |
| weight | int | 0 | Sort order within the menu. |
| identifier | string | `name` | Unique key other entries reference via `parent`. |
| parent | string | none | Nest this entry under another entry's `identifier`. |

Pages/sections can also join a menu from their own front matter (`menus = ["main"]`) without touching this file. A `[languages.<code>]` block with no menus table inherits this global set; declaring `[[languages.<code>.menus.<name>]]` replaces it for that language. See [Menus](/features/menus/) for the full reference (hierarchy, per-language behavior, `active_path` styling).

To fill a menu from the top-level sections automatically (Hugo's `sectionPagesMenu`), name it under `[menus]`:

```toml
[menus]
auto_sections = "main"
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| auto_sections | string | none (off) | Menu that every top-level section joins (`identifier` = directory name, `name` = title, `url`, `weight`). Draft, unpublished, headless, `transparent` and off-site `redirect_to` sections are skipped, as is a directory without `_index.md`; an explicit entry with the same `identifier` wins. Reserved key: a non-string or blank value is a config error. See [Automatic Section Menus](/features/menus/#automatic-section-menus). |

## Static Files

Everything under `static/` is copied verbatim into the site root, preserving its directory structure, so `static/css/app.css` is served at `/css/app.css`. Hidden entries are included too, so `static/.well-known/security.txt` is published at `/.well-known/security.txt`. By default Hwaro filters out common OS, editor, and VCS cruft so it never ships to production. File names are copied as stored, Unicode form included: name static files in NFC (what keyboards type), because a link to `/img/한글.png` 404s on a Linux host when macOS stored that file decomposed (NFD).

```toml
[static]
use_default_excludes = true              # filter built-in cruft (default)
exclude = ["*.bak", "drafts/**"]         # extra patterns to skip
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| use_default_excludes | bool | true | Filter the built-in cruft denylist (`.DS_Store`, `Thumbs.db`, `desktop.ini`, `.git`, vim swap files, …) |
| exclude | array | [] | Extra patterns to skip. A glob like `*.bak` matches at any depth, `drafts/**` scopes a subtree, and a literal name is anchored to an exact file or directory (`drafts` drops `drafts/…`) |

The built-in denylist only removes cruft. Legitimate dot-paths such as `.well-known/` and `.domains` are **never** filtered and are always published, identically for cold and `--cache`/incremental builds. Set `use_default_excludes = false` to disable the built-in filtering entirely.

A file whose name usually means credentials (`.env` and its variants, `.npmrc`, `.netrc`, `.pypirc`, `.pgpass`, `.git-credentials`, `id_rsa` and other SSH key names) is published too, with a warning. List it in `exclude` if it is not meant to be public.

## Templates

```toml
[templates]
autoescape = true    # HTML-escape printed values that are not marked safe
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| autoescape | bool | true | Jinja2-style HTML autoescape for templates whose output is HTML or XML. `false` renders exactly as hwaro 0.x did, with nothing escaped unless a template says `\| e`. `hwaro init` writes the key into new sites. See [HTML Escaping](/templates/syntax/#html-escaping) |

## Development Server

Options for `hwaro serve` only. They never affect `hwaro build` output.

```toml
[serve]
fast = true                          # always serve in fast dev mode
allowed_hosts = ["myapp.example.dev"] # extra Host names to answer (tunnel / proxy)

[serve.headers]
X-Frame-Options = "SAMEORIGIN"
Cache-Control = "no-store"
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| fast | bool | false | Serve as if `--fast` was passed (skips OG image generation and image processing); explicit CLI skip flags still apply |
| allowed_hosts | array | [] | Extra `Host` names the dev server answers besides loopback, IP literals, this machine's hostname and the base URL host (a leading `*.` matches a suffix; `"*"` disables the check). Merged with CLI `--allow-host` |
| headers | table | {} | Custom HTTP response headers added to every dev-server response; CLI `--header` values win on duplicate keys |

See the [serve command](/start/cli/#serve) for the matching CLI flags.

## Feature Configuration Reference

Each feature has its own documentation with full configuration details. Below is a quick reference of all `config.toml` sections.

| Config Section | Documentation | Description |
|----------------|---------------|-------------|
| `[feeds]` | [SEO](/features/seo/) | RSS/Atom/JSON Feed generation |
| `[sitemap]` | [SEO](/features/seo/) | Sitemap XML generation |
| `[robots]` | [SEO](/features/seo/) | Robots.txt generation (including Content-Signal lines) |
| `[og]` | [SEO](/features/seo/) | OpenGraph & Twitter Card meta tags |
| `[og.auto_image]` | [Auto OG Images](/features/og-images/) | Auto-generate OG preview images (including `lazy_generate` for fast dev server) |
| `[search]` | [Search](/features/search/) | Client-side search index |
| `[highlight]` | [Syntax Highlighting](/features/syntax-highlighting/) | Code syntax highlighting |
| `[pagination]` | [Pagination](/features/pagination/) | Section pagination |
| `[auto_includes]` | [Auto Includes](/features/auto-includes/) | Auto-include CSS/JS files |
| `[assets]` | [Asset Pipeline](/features/asset-pipeline/) | CSS/JS minification & fingerprinting, Subresource Integrity (`sri`) |
| `[sass]` | [Sass/SCSS](/features/sass/) | Built-in SCSS compilation (pure Crystal) |
| `[image_processing]` | [Image Processing](/features/image-processing/) | Image resizing, WebP copies (`formats = ["webp"]`) & LQIP |
| `[image_processing.lqip]` | [Image Processing](/features/image-processing/#lqip-low-quality-image-placeholders) | Base64 blur-up placeholders |
| `[content.files]` | [Content Files](/features/content-files/) | Publish non-Markdown files |
| `[content.new]` | [Archetypes](/writing/archetypes/) | Default front matter and bundle style for `hwaro new` |
| `[[content.generate]]` | [Content Generation](/features/content-generation/) | Materialize `site.data` records into pages |
| `[[content.schema]]` | [Front Matter Schema](/writing/schema/) | Per-section front-matter types, required fields, enums, bounds and defaults |
| `[[data.remote]]` | [Remote Data Sources](/features/remote-data/) | Fetch remote data into `site.data` at build time |
| `[outputs]` | [Output Formats](/features/output-formats/) | Extra per-page/per-section output formats (JSON, XML, TXT, CSV) |
| `[privacy]` | [Privacy Mode](/features/privacy/) | Self-host third-party fonts, scripts and images at build time |
| `[csp]` | [Content Security Policy](/features/csp/) | Content-Security-Policy from inline script/style hashes (`_headers` or `<meta>`) |
| `[static]` | [Static Files](#static-files) | Filter cruft / exclude paths from the `static/` copy |
| `[serve]` | [Development Server](#development-server) | Dev-server response headers & fast mode |
| `[templates]` | [Templates](#templates) | HTML autoescape |
| `[links]` | [Links](#links) | Broken internal `@/` link handling (warn or fail the build) |
| `[series]` | [Series](/features/series/) | Group posts into ordered series |
| `[related]` | [Related Posts](/features/related-posts/) | Related content recommendations |
| `[git]` | [Git Metadata](/features/git-info/) | `page.git` commit info and `updated`/`date` fallbacks from history |
| `[markdown_source]` | [Markdown Source](/features/markdown-source/) | Copy a page's Markdown next to its HTML, or link `page.source_url` at a repository |
| `[llms]` | [LLMs.txt](/features/llms-txt/) | AI/LLM crawler instructions |
| `[pwa]` | [PWA](/features/pwa/) | Progressive Web App support |
| `[amp]` | [AMP](/features/amp/) | Accelerated Mobile Pages |
| `[deployment]` | [Deploy](/deploy/) | Deploy targets configuration |
| `[doctor]` | [Doctor](/start/tools/doctor/) | Suppress known diagnostic issues |
| `languages.*` | [Multilingual](/features/multilingual/) | Multi-language support |
| `[versions]` / `[[versions.list]]` | [Versioned Docs](/features/versioned-docs/) | Several documentation versions side by side |
| `[[menus.*]]` | [Menus](/features/menus/) | Named navigation menus |

## Full Example

A complete `config.toml` with all core sections. Copy and adjust to your needs.

```toml
title = "My Blog"
description = "A blog about programming"
base_url = "https://myblog.com"
default_language = "en"

[build]
output_dir = "public"
drafts = false
parallel = true
cache = false
hooks.pre = ["npm ci"]
hooks.post = ["npm run optimize"]

[markdown]
safe = false
lazy_loading = true
emoji = false
footnotes = true
task_lists = true

[permalinks]
"old/posts" = "posts"
"posts" = "/:year/:month/:day/:slug/"

[[taxonomies]]
name = "tags"
feed = true

[[taxonomies]]
name = "categories"

[[menus.main]]
name = "Posts"
url = "/posts/"

# Feature sections — see Feature Configuration Reference above
# [feeds], [sitemap], [robots], [og], [search], [highlight],
# [pagination], [auto_includes], [assets], [sass], [image_processing],
# [series], [related], [git], [llms], [pwa], [amp], [deployment], etc.
```

## Security Model

Hwaro separates what the project owner controls from what contributors can change.

**Trusted (can run code):** `config.toml` and its environment overlays, `templates/`, and anything they name: [build hooks](/features/build-hooks/) and [deploy commands](/deploy/config/) run as shell commands with your environment, and templates can call `env()` and `load_data()`. Review a pull request that touches these like a change to CI. After `hwaro init --scaffold github:user/repo`, check the downloaded `config.toml`: Hwaro warns when it contains hooks or deploy commands, or `[[data.remote]]` requests that send environment variables.

**Untrusted (cannot run code):** `content/`, `data/`, `static/`, and the names of files in them. Markdown and front matter are never evaluated as templates: `{{ env("X") }}` written in a page or passed as a shortcode argument stays literal text, shortcode arguments are plain strings, `template = "…"` can only pick a template that exists in `templates/`, and a build fetches nothing named by content (the opt-in [`[privacy]`](/features/privacy/) mode downloads external assets it finds, and refuses private and loopback addresses). File and Git metadata reach commands only as separate arguments, never through a shell. A pull request limited to those directories can change the published site, but cannot make `hwaro build` run a command or read your environment.

Keep these boundaries in mind when you build contributed content:

- `include_code` and `include_md` let a page publish any file inside the project root, such as `config.toml` or a `data/` file. `.git/`, dotenv files (`.env`, `.env.*`, `.envrc`), `.hwaro/`, the output directory and anything outside the project are refused. Keep credentials in the environment (`${VAR}`), not in files the site could include.
- `hwaro tool check-links` requests every external URL found in content (private and loopback addresses are skipped). Run it on contributed content with the same care as any crawler.
- A build writes only inside its output directory. A page URL, alias or redirect stub whose path would leave it (a `..` segment, also when percent-encoded or written with backslashes) or enter a `.git` directory is not published, with a warning; taxonomy terms and `[[content.generate]]` slugs are slugified and cannot hold a separator at all. Symlinks published from `content/` and `static/` are skipped with a warning when they resolve outside the project or to `.git/`, `.hwaro/`, or a dotenv file (`.env`, `.env.*`, `.envrc`, except `.env.example`, `.env.sample`, and `.env.template`). Directory symlinks in `static/` are not followed. When `content/` or `static/` itself is a link that leads outside the project (or into `.git/` or `.hwaro/`), the build stops before writing anything, and so do the tools that read, convert, or clean up those directories.

## See Also

- [CLI](/start/cli/) — Command-line options that override config
- [Environment-Specific Config](/features/env-config/) — Per-environment overrides (`config.production.toml`)
