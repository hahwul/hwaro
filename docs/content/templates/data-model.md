+++
title = "Data Model"
description = "Site, Section, and Page data types available in templates"
weight = 2
toc = true
+++

Templates can read site, section, and page data through the properties
listed here. For front matter fields and content files, see [Writing](/writing/).

## Hierarchy

```
Site
├── Config (title, base_url, ...)
├── Pages[] (standalone pages)
├── Sections[]
│   ├── Pages[] (pages in section)
│   └── Subsections[]
│       ├── Pages[]
│       └── Subsections[] (recursive)
└── Taxonomies{}
    └── Terms{}
        └── Pages[]
```

### Relationships

- A **Site** contains multiple **Sections** and standalone **Pages**
- A **Section** contains **Pages** and child **Subsections**
- **Subsections** can nest indefinitely
- **Taxonomies** group **Pages** by terms

## Site

The root container. Configured in `config.toml`.

### Properties

| Property | Type | Description |
|----------|------|-------------|
| site.title | String | Site title |
| site.description | String | Site description |
| site.base_url | String | Base URL (no trailing slash) |
| site.pages | Array\<Page> | All non-section pages except unlisted pages |
| site.sections | Array\<Section> | All section index pages |
| site.taxonomies | Object | All taxonomy groups and terms |
| site.data | Object | Data loaded from `data/` directory |
| site.authors | Object | Aggregated author data |
| site.menus | Object | Named menus for the **default language** (see [Menus](#menus)) |

### Flat Aliases

| Variable | Equivalent |
|----------|------------|
| site_title | site.title |
| site_description | site.description |
| base_url | site.base_url |

### Data Directory

Hwaro allows you to store auxiliary data in the `data/` directory. Files ending in `.yml`, `.yaml`, `.json`, or `.toml` are automatically loaded and exposed via `site.data`.
Hwaro skips links to files outside the project and to protected paths such as `.git/`, `.hwaro/`, and private dotenv files.
Symlinks to files outside the project are skipped during the build.

#### File Structure

```text
data/
├── authors.yml
├── products.json
├── config.toml
└── users/
    ├── alice.yml
    ├── bob.yml
    └── cho.yml
```

#### Accessing Data

Data is accessed by the filename (without extension).

For example, `data/products.json`:

```json
[
  {"name": "Widget", "price": 10},
  {"name": "Gadget", "price": 20}
]
```

Can be accessed in templates:

```jinja
{% for product in site.data.products %}
  <h2>{{ product.name | e }}</h2>
  <p>{{ product.price | e }}</p>
{% endfor %}
```

#### Subdirectories

Subdirectories under `data/` become nested maps. Each file becomes a child keyed by its filename (without extension), and the parent directory itself is iterable.

Given the layout above, `data/users/alice.yml`, `data/users/bob.yml`, and `data/users/cho.yml` are exposed as:

- `site.data.users.alice`, `site.data.users.bob`, `site.data.users.cho` — individual file contents
- `site.data.users` — a map you can iterate to list every user

```jinja
{% for name, user in site.data.users %}
  <h3>{{ name }}</h3>
  <p>{{ user.bio | e }}</p>
{% endfor %}
```

Directories nest arbitrarily: `data/users/admins/root.yml` → `site.data.users.admins.root`.

**Conflicts.** If a directory and a file share the same stem (e.g. `data/users.yml` alongside `data/users/`), the **directory wins** and the file is ignored. Hwaro emits a warning during the build so the shadowed file is not silently dropped.

### Remote Data Sources

`site.data` can also be fed from HTTP(S) endpoints, declared in `config.toml`. Each source is fetched **once per build, before anything renders**. Templates never trigger network requests, and every endpoint the build talks to is visible in one place.

For the standalone configuration guide, including cache behavior, offline error
policies, timeouts, and security boundaries, see [Remote Data Sources](/features/remote-data/).

```toml
[[data.remote]]
key = "team"                # exposed as site.data.team
url = "https://api.example.com/team"
format = "json"             # json | toml | yaml | csv (optional, see inference below)
headers = { Authorization = "Bearer ${API_TOKEN}" }
cache = "1h"                # skip the request while the cached copy is younger than this
on_error = "fail"           # fail | warn-and-use-cache | warn-and-skip
```

Templates consume the result exactly like a local data file (`site.data.team`), so a key can move between `data/team.json` and a remote source without touching any template. To turn the records themselves into pages instead of feeding templates, see [Content Generation](/features/content-generation/).

| Field | Required | Meaning |
|-------|----------|---------|
| `key` | yes | Name under `site.data`. Letters, digits, `_`, `-` only; each key may be declared once. Keys are compared case-insensitively, because `Team` and `team` would share one cache file on macOS and Windows, so they are rejected as duplicates. |
| `url` | yes | Absolute `http://` or `https://` URL. Other schemes are rejected at config load. |
| `format` | no | `json`, `toml`, `yaml`, or `csv`. When omitted, inferred from the response `Content-Type`, then from the file extension of the URL the request finally landed on (after any redirects). If neither identifies a format, the fetch fails with a hint to set `format` explicitly. |
| `headers` | no | Extra request headers. Treated as credentials: never logged, and dropped when a redirect leaves the original origin. |
| `cache` | no | Disk-cache TTL such as `"90s"`, `"30m"`, `"1h"`, `"7d"` (units combine: `"1h30m"`). While the cached copy is fresh, the build skips the request entirely. Without `cache`, every build refetches, but the last payload is still saved for `warn-and-use-cache`. |
| `on_error` | no | What to do when the fetch or parse fails. `fail` (default) aborts the build; `warn-and-use-cache` warns and builds from the last successfully fetched payload (any age); `warn-and-skip` warns and leaves `site.data.<key>` unset for this build. |

CSV payloads parse to an array of rows, each an array of stripped string cells, the same shape `load_data()` produces for `.csv` files.

**Environment variables.** `${VAR}` in `url` and `headers` values is replaced from the environment. A referenced variable that is not set fails the build with an error naming the variable (elsewhere in `config.toml` this is only a warning); write `${VAR:-default}` to provide a fallback instead. The error is raised when the source is actually fetched, so commands that never fetch (`hwaro deploy`, `hwaro new`, `hwaro tool ...`) keep working without the variable exported.

**Caching.** Payloads are cached under `.hwaro/remote_data/`, outside `data/` and every other directory `hwaro serve` watches, so serve rebuilds within the TTL reuse the cache instead of re-hitting the API, and cache writes never trigger a rebuild. The cache also survives `hwaro build --full` (only the page cache is cleared), and it is what lets an offline build succeed with `on_error = "warn-and-use-cache"`. `.hwaro/` is self-ignoring (hwaro writes `.hwaro/.gitignore` when creating it), so the cache never appears in `git status`. During a long `hwaro serve` session each source is fetched once and then reused in memory: an entry with a `cache` TTL is re-fetched on the first full rebuild after that TTL expires, and an entry without one is fetched once for the whole session rather than on every save. If a re-fetch fails while the session already holds a payload, serve warns and keeps using it, whatever `on_error` says, so an editor keeps working offline. `hwaro build` is unaffected: it is one process per build and always follows `cache`/`on_error` exactly. A changed payload invalidates cached pages the same way an edited `data/` file does.

**Timeouts.** Each source gets 10s to connect, 30s per read, and 120s overall. The last one spans every redirect hop and the whole body, so a source that trickles bytes just inside the read timeout can't stall the build. Exceeding any of them is a fetch failure, handled by `on_error` like any other.

**Collisions.** A remote `key` that also exists on disk (`data/team.json` next to `key = "team"`) is a config error naming both sources, since a key must have exactly one source, so `site.data.team` never silently depends on which one wins.

Remote sources are deliberately config-only: `load_data()` and shortcodes cannot take a URL. If you need more than a GET request per source (pagination, POST bodies, reshaping), fetch with a [pre-build hook](/features/build-hooks/#fetching-data-from-an-api) into `data/` instead.

### Site Authors

Hwaro automatically aggregates all authors defined in the `authors` front matter field (`authors = ["id"]`) into `site.authors`.

#### Defining Authors

You can enrich author data by creating a `data/authors.yml` (or `.json`, `.toml`) file. Keys must match the author IDs used in the page front matter. IDs are trimmed and lowercased, and data keys are matched the same way, so `authors = ["John-Doe"]` finds a `john-doe:` or `John-Doe:` entry (an exact lowercase key wins over a differently cased one).

**content/my-post.md**

```yaml
---
title: "My Post"
authors: ["john-doe"]
---
```

**data/authors.yml**

```yaml
john-doe:
  name: "John Doe"
  bio: "Creator of things."
  avatar: "/images/john.jpg"
```

#### Usage in Templates

The `site.authors` object contains every author referenced by a listed page, keyed by the lowercased ID. Drafts, headless (`render = false`), generated and `redirect_to` stub pages are skipped, the same pages the `/authors/` taxonomy leaves out, and a `data/authors.yml` entry no page references is not added. Each author object has:
- `key`: The author ID, lowercased (e.g., "john-doe")
- `name`: The author name (from data, else the ID as first written)
- `pages`: List of pages by this author, newest first. Each entry carries `title`, `url`, `date`, `description`, `image`, `summary`, `summary_truncated`, `tags`, `reading_time`, `word_count` and `language`
- Any custom fields from `data/authors.yml`

```jinja
{% for id, author in site.authors %}
  <div class="author">
    <img src="{{ author.avatar | e }}" alt="{{ author.name | e }}">
    <h3>{{ author.name | e }}</h3>
    <p>{{ author.bio | e }}</p>

    <h4>Recent Posts</h4>
    <ul>
    {% for p in author.pages %}
      <li><a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a></li>
    {% endfor %}
    </ul>
  </div>
{% endfor %}
```

### Example

```jinja
<title>{{ site.title | e }}</title>
<link rel="canonical" href="{{ site.base_url }}{{ page.url }}">
```

---

## Section

A directory with `_index.md` that groups related content.

### Properties

| Property | Type | Description |
|----------|------|-------------|
| section.title | String | Section title |
| section.description | String? | Section description |
| section.pages | Array\<Page> | Pages in this section (on a paginated section, the current pager's pages) |
| section.pages_count | Int | Number of items in `section.pages` |
| section.list | String | Pre-rendered HTML list (`section_list`) |
| section.subsections | Array\<Section> | Child sections, ordered by `weight` then path |
| section.assets | Array\<String> | Static files in section |
| section.page_template | String? | Default template for pages |
| section.paginate_path | String | Pagination URL pattern |
| section.redirect_to | String? | Redirect URL |

For the current section URL in `section.html`, use `page.url`.

### Flat Aliases

| Variable | Equivalent |
|----------|------------|
| section_title | section.title |
| section_description | section.description |
| section_list | Pre-rendered HTML list of pages |

### Section Objects in Lists

The section objects in `section.subsections`, `site.sections` and `get_section()` results carry a different, larger set of fields than the current page's `section` (they have no `list`, `page_template`, `paginate_path` or `redirect_to`):

| Property | Type | Description |
|----------|------|-------------|
| title, description, url | String | As on the section page |
| path | String | Source path (`blog/_index.md`) |
| name | String | Section name (`blog`, `docs/guides`; empty for the root) |
| top_level | Bool | No `/` in `name` |
| date | String | Section date (YYYY-MM-DD, empty when unset) |
| draft, is_index, transparent | Bool | From front matter |
| language | String | Effective language code |
| weight | Int | Section weight |
| sort_by | String | `sort_by` from front matter (empty when unset, which sorts by date) |
| reverse | Bool | `reverse` from front matter |
| paginate | Int | Pages per pager (`0` when unset) |
| pagination_enabled | Bool? | `pagination_enabled` from front matter (`none` when unset) |
| pages, pages_count | Array\<Page>, Int | The section's listed pages, in its sort order |
| assets | Array\<String> | Colocated files |
| subsections | Array\<Section> | Child sections, same shape (empty on the root section's own entry) |
| version | Object? | Only on versioned sites |
| translation_key | String? | `translation_key` from front matter (undefined when unset) |

### Iterating Pages

```jinja
{% for p in section.pages %}
<article>
  <h2><a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a></h2>
  <time>{{ p.date }}</time>
  {% if p.description %}
  <p>{{ p.description | e }}</p>
  {% endif %}
</article>
{% endfor %}
```

### Iterating Subsections

```jinja
{% for sub in section.subsections %}
<div class="category">
  <a href="{{ base_url }}{{ sub.url }}">{{ sub.title | e }}</a>
  <span>({{ sub.pages_count }} articles)</span>
</div>
{% endfor %}
```

### Using section_list

For simple listings, use the pre-rendered HTML:

```jinja
<ul>{{ section_list | safe }}</ul>
```

For custom markup, iterate `section.pages` directly:

```jinja
<ul>
{% for p in section.pages %}
  <li>
    <a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a>
    {% if p.date %}<time>{{ p.date }}</time>{% endif %}
  </li>
{% endfor %}
</ul>
```

---

## Page

An individual content file (`.md`).

### Core Properties

| Property | Type | Description |
|----------|------|-------------|
| page.title | String | Page title |
| page.description | String? | Page description |
| page.url | String | Site-relative URL path (`/blog/my-post/`), without the path of `base_url`: link to it as `{{ base_url }}{{ page.url }}` so subpath deployments work |
| page.permalink | String? | Absolute URL with base_url |
| page.section | String | Parent section name |
| page.date | String? | Publication date (YYYY-MM-DD) |
| page.updated | String? | Last updated date |
| page.language | String | Effective language code |
| page.translations | Array\<TranslationLink> | Language variants |
| page.translation_key | String | The page's front matter `translation_key`; undefined (prints empty) on pages without one |
| page.version | Object? | Documentation version (`nil` for a page outside every version; undefined on a site without `[[versions.list]]`) — see [page.version](#pageversion) |
| page.version_links | Array\<VersionLink> | Version switcher rows (undefined on a site without `[[versions.list]]`, so a loop over it renders nothing) |

Rendered HTML content is available as the top-level `content` variable.

### URL Forms

`page.url`, `page.permalink`, `section.url` and the `url` in `search.json` keep the path **as written**: `content/posts/C++ Tips.md` gives `/posts/C++ Tips/`, and the output directory on disk has the same name (`public/posts/C++ Tips/`). The exceptions are the characters that would end the path or break out of an `href="…"`, and control characters: `#`, `?`, `"`, `<` and `>` are always written as `%23`, `%3F`, `%22`, `%3C` and `%3E`, and an ASCII control character (tab, line feed, any other byte below 0x20, DEL) as its `%XX` escape, such as `%09` (the directory keeps the raw name). URLs written for strict-URI consumers are **percent-encoded** instead: `<link rel="canonical">` and `og:url` (`canonical_tag`, `seo.canonical_url`), `sitemap.xml`, RSS/Atom feeds, `llms.txt`, JSON-LD and the redirect stubs generated for `aliases` all say `/posts/C%2B%2B%20Tips/`. Non-ASCII behaves the same way: `/posts/한글/` is `/posts/%ED%95%9C%EA%B8%80/` in the sitemap.

Names taken from content paths are spelled in Unicode **NFC** whatever form the file system stored them in (macOS tools often write decomposed, NFD, names): `content/한글.md` publishes `/한글/` from any checkout, and its output directory, page-bundle files, image variants and search shards get NFC names too. `slug` and `path` are folded the same way, while `aliases` are used exactly as written and files under `static/` keep the names they are stored under.

Browsers encode a raw `href="{{ page.url }}"` themselves, so ordinary links need nothing. To build a URL by hand for a machine-read context, encode the path: `{{ site.base_url }}{{ page.url | urlencode }}`. The [`urlencode`](/templates/filters/) filter keeps `/` but does not recognize existing `%XX` escapes, so apply it to `page.url`, never to `page.permalink` or an already-encoded value.

### Metadata Properties

| Property | Type | Description |
|----------|------|-------------|
| page.draft | Bool | Is draft |
| page.weight | Int | Sort weight |
| page.image | String? | Featured image path |
| page.authors | Array\<String> | Author IDs as written in front matter (see [Site Authors](#site-authors)) |
| page.tags | Array\<String> | Tags from front matter |
| page.taxonomies | Object | This page's taxonomy terms (`page.taxonomies.tags`, `page.taxonomies.<name>`) |
| page.extra | Object | Custom front matter fields |

### Computed Properties

| Property | Type | Description |
|----------|------|-------------|
| page.word_count | Int | Word count, including text pulled in by `include_md`, `include_code` and `![[note]]`. Each Chinese/Japanese (Han, Hiragana, Katakana) character counts as one word; other scripts, Korean included, count space-separated words |
| page.reading_time | Int | Reading time in minutes, rounded up: ~200 words per minute, plus ~500 Chinese/Japanese characters per minute |
| page.summary | String? | Summary HTML: the chunk before `<!-- more -->`, else `page.description`, else an automatic excerpt of the rendered body (`[content] summary_length`, one escaped `<p>`). Use with `\| safe` to embed (e.g. `{{ page.summary \| safe }}`); for `<meta name="description">` use `page.description` directly. |
| page.summary_truncated | Bool | `true` only when `page.summary` is an automatic excerpt that was cut short (useful for a "Read more" link). |
| page.assets | Array\<String> | Static files in page bundle |
| page.path | String | Source path relative to `content/` (`blog/my-post.md`) |
| page.series | String | Series name from front matter (empty if none) |
| page.series_index | Int | 1-based position within the series (requires `[series]` enabled) |
| page.series_pages | Array\<Page> | All pages in the same series, sorted by `series_weight` |
| page.related_posts | Array\<Page> | Pages sharing taxonomy terms (requires `[related]` enabled) |
| page.backlinks | Array\<Page> | Published pages in the same language linking here, newest first (requires `[content] backlinks = true`; see [Backlinks](/writing/obsidian/#backlinks)) |
| page.git | Object? | Commit metadata for the source file (requires `[git]` enabled; `nil` for uncommitted or generated pages). Fields: `hash`, `short_hash`, `lastmod` (Time), `first_commit` (Time), `author_name`, `author_email` — see [Git Metadata](/features/git-info/) |
| page.source_url | String | Root-relative path of the copied Markdown (`/blog/hello/index.md`), shaped like `page.url` and without `base_url`, when `[markdown_source]` mode is `copy`. An absolute `http` or `https` URL in `repository` mode. `""` when the page has no published source. See [Markdown Source](/features/markdown-source/) |

### Boolean Flags

| Property | Type | Default | Description |
|----------|------|---------|-------------|
| page.toc | Bool | false | Show table of contents |
| page.render | Bool | true | Should render |
| page.is_index | Bool | — | Is an index file: a section's `_index.md`, the home page, or a page bundle's `index.md` |
| page.is_section | Bool | — | Is a section's `_index.md`. Use `rejectattr("is_section")` to drop subsection entries from `section.pages` while keeping page bundles |
| page.generated | Bool | false | Auto-generated page |
| page.synthesized | Bool | false | Page created by [`[[content.generate]]`](/features/content-generation/) |
| page.unlisted | Bool | unset | Present and `true` on unlisted pages only |
| page.in_sitemap | Bool | true | Include in sitemap |
| page.in_search_index | Bool | true | Include in search |

### Navigation Properties

| Property | Type | Description |
|----------|------|-------------|
| page.lower | Page? | Previous page in reading order |
| page.higher | Page? | Next page in reading order |
| page.ancestors | Array\<Object> | Parent section chain (each entry has `title` and `url`) |
| page.translations | Array\<TranslationLink> | Language variants |

### Custom Metadata

| Property | Type | Description |
|----------|------|-------------|
| page.extra | Object | Custom front matter fields |

### Flat Aliases

| Variable | Equivalent |
|----------|------------|
| page_title | page.title |
| page_description | page.description, else site.description |
| page_url | page.url |
| page_section | page.section |
| page_date | page.date |
| page_image | page.image, else `[og] default_image` |
| page_summary | page.summary |
| page_word_count | page.word_count |
| page_reading_time | page.reading_time |
| page_permalink | page.permalink |
| page_authors | page.authors |
| page_tags | page.tags |
| page_weight | page.weight |
| page_language | page.language |
| page_translations | page.translations |
| lang_prefix | `""` for the default language, `"/<code>"` for other languages (e.g. `{{ base_url }}{{ lang_prefix }}/posts/`) |
| taxonomy_name | Current taxonomy name (taxonomy pages) |
| taxonomy_term | Current taxonomy term (taxonomy term pages) |
| content | Rendered HTML content |

---

## Navigation Objects

### page.lower / page.higher

Navigation follows the flat reading order across the entire site, similar to mdBook or Docusaurus. Pages are ordered depth-first through the section tree: **section index → section pages → subsections (recursive)**. Within each section, pages are sorted by the section's `sort_by` setting (weight, date, or title). Pages in a directory with no `_index.md` come after the section tree, grouped by directory and sorted like a section's pages (by date, then path). The homepage (a root `index.md` or `_index.md`) always comes first; a root `_index.md` is a section, so the root-level pages follow it, ahead of the other sections.

| Property | Type | Description |
|----------|------|-------------|
| .title | String | Page title |
| .url | String | Page URL |
| .description | String? | Page description |
| .date | String? | Page date |

Both are full page objects, the same shape as the entries of `section.pages`, so `page.lower.summary` or `page.lower.extra` work too.

```jinja
<nav class="post-nav">
  {% if page.lower %}
  <a href="{{ base_url }}{{ page.lower.url }}">← {{ page.lower.title | e }}</a>
  {% endif %}
  
  {% if page.higher %}
  <a href="{{ base_url }}{{ page.higher.url }}">{{ page.higher.title | e }} →</a>
  {% endif %}
</nav>
```

### page.ancestors

Parent sections for breadcrumbs. An ancestor section without a `title`
(such as a `transparent` year folder) uses its directory name (`2022`),
here and in the JSON-LD `BreadcrumbList`:

```jinja
<nav class="breadcrumbs">
  <a href="{{ base_url }}/">Home</a>
  {% for ancestor in page.ancestors %}
  / <a href="{{ base_url }}{{ ancestor.url }}">{{ ancestor.title | e }}</a>
  {% endfor %}
  / <span>{{ page.title | e }}</span>
</nav>
```

### page.version

Only on sites with `[[versions.list]]` (see [Versioned Docs](/features/versioned-docs/)). `nil` for pages outside every version directory.

| Property | Type | Description |
|----------|------|-------------|
| .name | String | Version name (URL segment, e.g. "v2") |
| .label | String | Display label |
| .latest | Bool | Is the latest version |
| .url | String | Root URL of the version in the page's language |

### page.version_links

One row per configured version, in config order.

| Property | Type | Description |
|----------|------|-------------|
| .name | String | Version name |
| .label | String | Display label |
| .latest | Bool | Is the latest version |
| .url | String | Same page in that version if it exists, else that version's root |
| .exists | Bool | Counterpart page exists |
| .current | Bool | Row is the page's own version |

```jinja
{% for v in page.version_links %}
<a href="{{ base_url }}{{ v.url }}"{% if v.current %} aria-current="page"{% endif %}>{{ v.label | e }}</a>
{% endfor %}
```

The global `versions` list (`{% for v in versions %}`, `versions.latest`, `versions.all`) exposes every version's root URL in the current page's language.

### page.translations

| Property | Type | Description |
|----------|------|-------------|
| .code | String | Language code (e.g., "en") |
| .url | String | Translated page URL |
| .title | String | Title in that language |
| .is_current | Bool | Current page's language |
| .is_default | Bool | Default language |

```jinja
{% if page.translations %}
<nav class="lang-switcher">
{% for t in page.translations %}
  {% if t.is_current %}
  <span>{{ t.code | upper }}</span>
  {% else %}
  <a href="{{ base_url }}{{ t.url }}">{{ t.code | upper }}</a>
  {% endif %}
{% endfor %}
</nav>
{% endif %}
```

---

## Accessing page.extra

Custom metadata from front matter:

```markdown
+++
title = "Review"

[extra]
rating = 4.5
featured = true
pros = ["Fast", "Reliable"]
+++
```

```jinja
{% if page.extra.featured %}
<span class="badge">Featured</span>
{% endif %}

<div class="rating">{{ page.extra.rating | e }} / 5</div>

<ul>
{% for pro in page.extra.pros %}
  <li>{{ pro | e }}</li>
{% endfor %}
</ul>
```

A top-level `outputs = ["json"]` in front matter is likewise an ordinary
unknown key that lands in `page.extra.outputs`, and it overrides the
`[outputs]` config default for that one page/section. See
[Output Formats](/features/output-formats/).

---

## Time Variables

| Variable | Type | Description |
|----------|------|-------------|
| current_year | Int | Current year (e.g., 2025) |
| current_date | String | Current date (YYYY-MM-DD) |
| current_datetime | String | Current datetime |

```jinja
<footer>&copy; {{ current_year }} {{ site.title | e }}</footer>
```

---

## SEO Variables

**Pre-rendered HTML** (backward compatible):

| Variable | Description |
|----------|-------------|
| og_tags | OpenGraph meta tags |
| twitter_tags | Twitter Card meta tags |
| og_all_tags | Both OG and Twitter tags |
| canonical_tag | Canonical link tag |
| hreflang_tags | Hreflang alternate link tags (multilingual) |
| pagination_seo_links | `<link rel="prev/next">` tags |
| alternate_output_tags | `<link rel="alternate">` tags for the page's enabled [output formats](/features/output-formats/) |
| jsonld | JSON-LD structured data (`jsonld_article`, `jsonld_breadcrumb`, `jsonld_website`, … also available; see [Structured Data](/features/structured-data/)) |

```jinja
<head>
  {{ og_all_tags | safe }}
  {{ canonical_tag | safe }}
  {{ hreflang_tags | safe }}
  {{ pagination_seo_links | safe }}
</head>
```

**Structured data** for custom meta tag markup:

| Property | Type | Description |
|----------|------|-------------|
| seo.canonical_url | String | Full canonical URL (base_url + page URL) |
| seo.og_type | String | OpenGraph type (default: "article") |
| seo.og_image | String | Resolved absolute image URL |
| seo.twitter_card | String | Twitter card type (default: "summary_large_image") |
| seo.twitter_site | String | Twitter site handle |
| seo.twitter_creator | String | Twitter creator handle |
| seo.fb_app_id | String | Facebook App ID |
| seo.hreflang | Array | Same as `page.translations` |
| seo.noindex | Bool | Only on versioned sites: `true` for a page of an older version, unless `[versions] noindex_old = false` |

Page title, description, URL, and image are available as `page.title`, `page.description`, `page.url`, `page.image`. The `seo` object provides computed values specific to SEO (resolved URLs, config values).

```jinja
<head>
  <link rel="canonical" href="{{ seo.canonical_url }}">
  <meta property="og:title" content="{{ page.title | e }}">
  <meta property="og:type" content="{{ seo.og_type }}">
  <meta property="og:url" content="{{ seo.canonical_url }}">
  {% if page.description %}
  <meta property="og:description" content="{{ page.description | e }}">
  {% endif %}
  {% if seo.og_image %}
  <meta property="og:image" content="{{ seo.og_image | e }}">
  {% endif %}
  <meta name="twitter:card" content="{{ seo.twitter_card }}">
  {% if seo.twitter_site %}
  <meta name="twitter:site" content="{{ seo.twitter_site }}">
  {% endif %}
</head>
```

---

## Asset Variables

Pre-rendered `<link>` and `<script>` tags for convenience. These are generated from your `config.toml` settings.

| Variable | Description |
|----------|-------------|
| highlight_css | Syntax highlighting CSS `<link>` tag |
| highlight_js | Syntax highlighting JS `<script>` tag |
| highlight_tags | Both CSS and JS tags |
| auto_includes_css | Auto-included CSS `<link>` tags |
| auto_includes_js | Auto-included JS `<script>` tags |
| auto_includes | All auto-include tags |
| math_tags | KaTeX/MathJax tags for `[markdown] math` (empty when math is off) |
| mermaid_tags | Mermaid script tags (empty when `[markdown] mermaid` is off) |
| pwa_tags | PWA manifest link, theme-color meta, and service-worker registration (empty unless `[pwa]` is enabled) |
| search_tags | Stylesheet and script tags of the [built-in search UI](/features/search/#built-in-ui) (empty unless `[search] ui = true`) |

```jinja
<head>
  {{ highlight_css | safe }}
  {{ auto_includes_css | safe }}
</head>
<body>
  ...
  {{ highlight_js | safe }}
  {{ auto_includes_js | safe }}
</body>
```

---

## Table of Contents

Only available when `toc = true` in front matter.

**Pre-rendered HTML** (backward compatible):

| Variable | Type | Description |
|----------|------|-------------|
| toc | String | Generated TOC HTML |
| toc_obj.html | String | Same TOC HTML in object form |

```jinja
{% if page.toc %}
<aside class="toc">
  {{ toc | safe }}
</aside>
{% endif %}
```

**Structured data** for custom TOC markup:

| Property | Type | Description |
|----------|------|-------------|
| toc_obj.headers | Array | Structured TOC header objects |
| toc_obj.headers[].level | Int | Heading level (2-6) |
| toc_obj.headers[].id | String | Anchor ID |
| toc_obj.headers[].title | String | Heading text |
| toc_obj.headers[].permalink | String | Fragment link to the heading (`#id`) |
| toc_obj.headers[].children | Array | Nested child headers (same structure) |

```jinja
{% if page.toc %}
<nav class="toc">
  <ul>
  {% for h in toc_obj.headers %}
    <li>
      <a href="{{ h.permalink }}">{{ h.title }}</a>
      {% if h.children %}
      <ul>
        {% for child in h.children %}
        <li><a href="{{ child.permalink }}">{{ child.title }}</a></li>
        {% endfor %}
      </ul>
      {% endif %}
    </li>
  {% endfor %}
  </ul>
</nav>
{% endif %}
```

---

## Paginator

Available in section and taxonomy term templates when pagination is enabled (`paginate` in [section front matter](/writing/sections/#front-matter), `paginate_by` for taxonomies). Page 1 lives at the section URL; later pages at `{url}/{paginate_path}/{n}/`. Like `page.url`, these URLs are site-relative: prefix them with `{{ base_url }}` in links.

| Property | Type | Description |
|----------|------|-------------|
| paginator.paginate_by | Int | Items per page |
| paginator.base_url | String | Pager base URL (`{url}/{paginate_path}/`) |
| paginator.number_pagers | Int | Total number of pages |
| paginator.first | String | First page URL |
| paginator.last | String | Last page URL |
| paginator.previous | String? | Previous page URL (nil on first page) |
| paginator.next | String? | Next page URL (nil on last page) |
| paginator.pages | Array\<Page> | Pages on the current pager |
| paginator.current_index | Int | Current page number (1-based) |
| paginator.total_pages | Int | Same as `number_pagers` |

A `pagination_obj` variant exposes the same data as `previous_url`, `next_url`, `first_url`, `last_url`, `current_page`, `total_pages`, `total_items`, `per_page`, `has_previous`, `has_next`, and `html` (the pre-rendered nav, also available as the flat `pagination` variable).

```jinja
{% if paginator is defined and paginator.number_pagers > 1 %}
<nav>
  {% if paginator.previous %}<a href="{{ base_url }}{{ paginator.previous }}">Prev</a>{% endif %}
  <span>{{ paginator.current_index }} / {{ paginator.number_pagers }}</span>
  {% if paginator.next %}<a href="{{ base_url }}{{ paginator.next }}">Next</a>{% endif %}
</nav>
{% endif %}
```

---

## Taxonomy Variables

Available in taxonomy templates:

| Variable | Type | Description |
|----------|------|-------------|
| taxonomy_name | String | Taxonomy name (e.g., "tags") |
| taxonomy_term | String | Current term name (empty on the index page) |
| content | String | Pre-rendered listing HTML (terms or pages) |
| term_content | String | Rendered body of the term's `content/<taxonomy>/<slug>/_index.md` (term pages only; empty without one) |

On a term page with an `_index.md`, `page.title`, `page.description`, `page.image` and `page.extra` come from that file. See [Term Pages from Content](/writing/taxonomies/#term-pages-from-content).

For custom listings, use `get_taxonomy()`. See [Taxonomies](/writing/taxonomies/).

---

## Menus

`site.menus` exposes the **default language's** named menus (config `[[menus.*]]` + front-matter `menus`/`menu` registrations). Inside a template, prefer `get_menu(name="...")` over `site.menus.<name>`, since it resolves against the **current page's** language instead, falling back to the default language:

```jinja
{% for item in get_menu(name="main") %}
<a href="{{ item.href }}"{% if item.url | active_path %} aria-current="page"{% endif %}>{{ item.name | e }}</a>
{% endfor %}
```

### Entry Properties

| Property | Type | Description |
|----------|------|--------------|
| name | String | Display label |
| url | String | Bare root-relative path, or untouched external URL — comparable to `page.url`. Empty for an entry written without `url` (a group heading), so render it unlinked |
| href | String | `url` with the site's `base_path` applied (internal) or unchanged (external) — use this in `<a href>` |
| identifier | String | Unique key within the menu |
| weight | Int | Sort order |
| external | Bool | `true` for `http://`, `https://`, or `//` URLs |
| children | Array\<Entry\> | Nested entries whose `parent` matches this entry's `identifier` |
| page | Page? | The registering page's data (front-matter-registered entries only; nil for config-only entries and for entries registered on a section) |

See [Menus](/features/menus/) for the full config/front-matter reference, hierarchy, and per-language behavior.

## HTML Values

These variables hold HTML that hwaro rendered (or text it already escaped). They are *safe*: printed as they are, never escaped again under [`[templates] autoescape`](/templates/syntax/#html-escaping).

- Content: `content`, `term_content`, `page.summary` / `page_summary` (the `<!-- more -->` summary or the automatic excerpt; when it falls back to `page.description` it is that text, not HTML), `section.list` / `section_list`, the `summary` of every page object in a list
- Navigation: `toc`, `toc_obj.html`, `toc_obj.headers[].title`, `.id` and `.permalink` (heading text with tags removed, already escaped; under autoescape a raw-HTML heading's quotes, `<` and `&` are escaped too), `pagination`, `pagination_obj.html`
- Head tags: `og_tags`, `twitter_tags`, `og_all_tags`, `canonical_tag`, `hreflang_tags`, `alternate_output_tags`, `pagination_seo_links`, `jsonld` and every `jsonld_*`, `highlight_css`, `highlight_js`, `highlight_tags`, `math_tags`, `mermaid_tags`, `pwa_tags`, `search_tags`, `auto_includes`, `auto_includes_css`, `auto_includes_js`
- Render hooks: every hook variable but the heading `id` and the code block `copy` (see [Render Hooks](/templates/render-hooks/#context-variables)); shortcodes: the `body` of a block shortcode (`{% sc() %}…{% end %}`) while `[markdown] safe = false` (the default). An inline `{{ sc(body="…") }}` argument, and the block body under `safe = true`, are text (see [Block Shortcodes](/writing/shortcodes/#block-shortcodes))
- Feed templates: `content_html`, and `content` when `content_is_html`

Everything else is text or a URL (titles, descriptions, names, `page.extra`, `site.data`, i18n strings, `page.url`, `permalink`) and is escaped under autoescape. A text field you fill with HTML on purpose needs `| safe` there.

---

## Type Reference

### Quick Reference

| Type | Description |
|------|-------------|
| String | Text value |
| String? | Optional text (may be nil) |
| Int | Integer number |
| Bool | true/false |
| Array\<T> | List of type T |
| Object | Key-value map |

### Template Checking

```jinja
{# Check for nil #}
{% if page.description %}...{% endif %}

{# Check for empty array #}
{% if page.authors %}...{% endif %}

{# Check for empty string #}
{% if page.description is present %}...{% endif %}

{# Default value #}
{{ page.description | default(value=site.description) | e }}
```

---

## IndieWeb

The blog, docs, book, and simple scaffolds add [microformats2](https://microformats.org/wiki/microformats2) classes to the HTML they already render. The classes are ordinary HTML classes. There is no config flag. JSON-LD is unchanged. See [Structured Data](/features/structured-data/).

`bare` does not include them. A site that already has its own templates is unchanged. `hwaro init` writes the classes into a new blog, docs, book, or simple site.

A post or a page carries `h-entry` on its own element. Its title carries `p-name`. A publication `<time>` the template already prints carries `dt-published`. A modified time the template already prints carries `dt-updated`. These scaffolds do not print an updated time, so they do not emit `dt-updated`. The body sits in a child element with `e-content`. A child link carries `u-url` and points at the page. A term link the template already prints carries `p-category`. The blog scaffold does this on post tags. Docs, book, and simple do not print a term list.

A listing is its own `h-feed`, outside the page `h-entry`. That is the blog home, the blog archives, and the section index on blog, docs, book, and simple. Each item the template renders carries `h-entry`. Its title link carries `u-url` and `p-name`. An existing `<time>` on that item carries `dt-published`.

The site title block the scaffold already prints carries `h-card`. The name carries `p-name`. The home link carries `u-url`.

A taxonomy index or term page is an `h-entry`. The links inside `content` are generated HTML, not template markup, so those pages are not an `h-feed`.

## See Also

- [Template Syntax](/templates/syntax/) — Jinja2 basics
- [Functions](/templates/functions/) — Data retrieval functions
- [Filters](/templates/filters/) — Value transformation
