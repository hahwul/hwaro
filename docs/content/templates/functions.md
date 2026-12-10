+++
title = "Functions"
description = "Built-in functions for data retrieval and URL generation"
weight = 3
toc = true
+++

Built-in functions for retrieving data and generating URLs in templates.

A keyword argument a function does not take (a typo such as `get_page(pth="about.md")`) is ignored, and the build logs a warning naming it once.

## Data Retrieval

### get_page()

Retrieve any page by path or URL:

```jinja
{% set about = get_page(path="about.md") %}
{% if about %}
<a href="{{ base_url }}{{ about.url }}">{{ about.title | e }}</a>
{% endif %}
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| path | String | Relative source path (e.g. `about.md`) or URL path (e.g. `/about/`) |

**Returns:** Page? (nil if not found). Exposes the standard [Page properties](/templates/data-model/#page), minus per-render computed fields (`permalink`, `lower`/`higher`, `ancestors`, `series_index`, `series_pages`, `related_posts`, `backlinks`).

**Examples:**

```jinja
{# Page in root #}
{% set contact = get_page(path="contact.md") %}

{# Page in section #}
{% set intro = get_page(path="docs/introduction.md") %}

{# Match by URL #}
{% set intro_by_url = get_page(path="/docs/introduction/") %}
```

---

### get_section()

Retrieve a section by section name, source path, or URL:

```jinja
{% set blog = get_section(path="blog") %}
{% if blog %}
<h2>{{ blog.title | e }}</h2>
<ul>
{% for p in blog.pages %}
  <li><a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a></li>
{% endfor %}
</ul>
{% endif %}
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| path | String | Section name (`blog`), path (`blog/_index.md`), or URL (`/blog/`) |

**Returns:** Section? (nil if not found)

When translated sections share a name, `get_section()` prefers the current
page's language, then the default language. Use a source path or URL to select
a specific language variant.

**Returned Properties:**

| Property | Type |
|----------|------|
| title | String |
| description | String? |
| url | String |
| path | String |
| name | String |
| pages | Array\<Page> |
| pages_count | Int |
| assets | Array\<String> |
| subsections | Array\<Section> |

The object also carries `top_level`, `date`, `draft`, `is_index`, `language`, `weight`, `transparent`, `sort_by`, `reverse`, `paginate`, `pagination_enabled` and, when set, `translation_key`. See [Data Model › Section Objects in Lists](/templates/data-model/#section-objects-in-lists).

**Examples:**

```jinja
{# Top-level section #}
{% set docs = get_section(path="docs") %}

{# Nested section #}
{% set guides = get_section(path="docs/guides") %}

{# Match by URL #}
{% set blog = get_section(path="/blog/") %}

{# Display count #}
<p>{{ docs.pages_count }} articles</p>
```

---

### get_taxonomy()

Access taxonomy terms and their pages:

```jinja
{% set tags = get_taxonomy(kind="tags") %}
{% if tags %}
<ul class="tag-cloud">
{% for term in tags.items %}
  <li>
    <a href="{{ get_taxonomy_url(kind='tags', term=term.name) }}">
      {{ term.name | e }} ({{ term.count }})
    </a>
  </li>
{% endfor %}
</ul>
{% endif %}
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| kind | String | Taxonomy name (e.g., "tags", "categories") |

**Returns:** Taxonomy? (nil if not found)

**Returned Properties:**

| Property | Type |
|----------|------|
| name | String |
| items | Array\<Term> |

`items` is ordered by the taxonomy's
[`terms_sort_by`](/writing/taxonomies/#sorting): `"name"` (the default,
alphabetical, ignoring case) or `"count"` (page count descending, name-ascending
tiebreak). Counts are site-wide across every language. On a multilingual
site the root taxonomy index page counts only default-language pages, so
its `"count"` order can differ.

**Term Properties:**

| Property | Type |
|----------|------|
| name | String |
| slug | String |
| pages | Array\<Page> |
| count | Int |

---

### get_taxonomy_url()

Generate URL for a taxonomy term:

```jinja
<a href="{{ get_taxonomy_url(kind='tags', term='crystal') }}">
  Crystal articles
</a>
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| kind | String | Taxonomy name |
| term | String | Term name |

**Returns:** String (absolute URL)

On a non-default-language page the URL is that language's term page
(`/ko/tags/crystal/`) when it has one, else the root term page. The URL is
built for any term, so it only names a written page when the term has a
published page there: a taxonomy left out of the default language's
`[languages.<code>] taxonomies` has no root term pages.

---

### get_menu()

Access a named menu's resolved entry tree ([Menus](/features/menus/)):

```jinja
{% for item in get_menu(name="main") %}
<a href="{{ item.href }}"{% if item.url | active_path %} aria-current="page"{% endif %}>{{ item.name | e }}</a>
{% endfor %}
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| name | String | Menu name (e.g., "main", "footer") |

**Returns:** Array\<Entry\>. Resolved against the **current page's** language, falling back to the default language when that language has no entries for `name`. An unknown/unregistered menu name returns an empty array (never nil), so a `{% for %}` loop never errors.

**Entry Properties:**

| Property | Type | Description |
|----------|------|--------------|
| name | String | Display label |
| url | String | Bare root-relative path, or untouched external URL. Empty for an entry without `url` (a group heading) |
| href | String | `url` with `base_path` applied (internal) or unchanged (external) — use this in `<a href>` |
| identifier | String | Unique key within the menu |
| weight | Int | Sort order |
| external | Bool | `true` for `http://`, `https://`, or `//` URLs |
| children | Array\<Entry\> | Nested entries |
| page | Page? | The registering page's data (front-matter-registered entries only) |

Prefer `site.menus.<name>` only when you specifically need the **default language's** menu regardless of the current page. `get_menu()` is almost always the right choice inside a shared nav partial.

---

## Data Loading

### load_data()

Load external data files (JSON, TOML, YAML, CSV):

```jinja
{% set menu = load_data(path="data/menu.json") %}
{% for item in menu %}
<a href="{{ item.url | e }}">{{ item.title | e }}</a>
{% endfor %}
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| path | String | Path to data file |

**Returns:** Parsed data or nil

`load_data()` reads from the local filesystem only, and paths are resolved inside the project directory. It cannot read a file outside the project, and it cannot fetch a URL. For a single HTTP(S) GET payload, use [`[[data.remote]]`](/features/remote-data/) to expose it as `site.data`; use a [pre-build hook](/features/build-hooks/) when the fetch needs multiple requests or transformation. Everything under `data/` is also exposed as `site.data` without a `load_data()` call.

**Supported Formats:**

The extension in `path` selects the format, including when a symlink points to a file with a different extension. `load_data()` returns `none` for protected targets such as `.git/`, `.hwaro/`, and private dotenv files.

| Extension | Format |
|-----------|--------|
| .json | JSON |
| .toml | TOML |
| .yaml, .yml | YAML |
| .csv | CSV (array of arrays) |

**Examples:**

JSON (`data/team.json`):
```json
[
  {"name": "Alice", "role": "Developer"},
  {"name": "Bob", "role": "Designer"}
]
```

```jinja
{% set team = load_data(path="data/team.json") %}
<ul>
{% for member in team %}
  <li>{{ member.name | e }} - {{ member.role | e }}</li>
{% endfor %}
</ul>
```

TOML (`data/social.toml`):
```toml
[[links]]
name = "Twitter"
url = "https://twitter.com/example"
```

```jinja
{% set social = load_data(path="data/social.toml") %}
{% for link in social.links %}
<a href="{{ link.url | e }}">{{ link.name | e }}</a>
{% endfor %}
```

---

## Environment

### env()

Read environment variables in templates:

```jinja
{{ env("ANALYTICS_ID") | e }}
{{ env("API_KEY", default="none") | e }}
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| name | String | Environment variable name |
| default | String? | Fallback value if the variable is unset or empty (optional) |

**Returns:** String (env var value, default, or empty string)

If the variable is not set and no default is provided, an empty string is returned and a build warning is logged.

**Examples:**

```jinja
{# Google Analytics #}
{% if env("GA_ID") %}
<script async src="https://www.googletagmanager.com/gtag/js?id={{ env("GA_ID") | e }}"></script>
{% endif %}

{# API endpoint with fallback #}
<script>
  const API = {{ env("API_URL", default="https://api.example.com") | tojson }};
</script>
```

---

## URL Functions

### url_for()

Generate URL with base_url:

```jinja
<a href="{{ url_for(path='/about/') }}">About</a>
<img src="{{ url_for(path='/images/logo.png') }}">
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| path | String | Path to convert |

**Returns:** String (absolute URL)

A `page.assets`/`section.assets` entry (`blog/my-trip/photo.jpg`) resolves to the copy published next to its page, including when a `slug`, `path` or language prefix moves the page.

---

### get_url()

Alias for `url_for()`. You can use either name:

```jinja
<a href="{{ get_url(path='/about/') }}">About</a>
```

---

### asset()

Resolve a bundled or fingerprinted asset to its final URL. When the [asset pipeline](/features/asset-pipeline/) is enabled, the input name is looked up in the build manifest so you always get the hashed filename.

```jinja
<link rel="stylesheet" href="{{ asset(name='main.css') }}">
<script src="{{ asset(name='app.js') }}"></script>
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| name | String | Bundle or asset name (e.g. `main.css`, `app.js`) |

**Returns:** String. Absolute URL under `base_url`. When no manifest entry is found, the name is returned as a path under `base_url` unchanged, so templates keep working before you turn the pipeline on.

---

### asset_url()

Alias for `asset()`. Use whichever reads better in your templates.

---

### asset_integrity()

Return the [Subresource Integrity](/features/asset-pipeline/#subresource-integrity) value of the file `asset()` points to, computed over the bytes written to the output (after minify and fingerprint).

```jinja
<script src="{{ asset(name='app.js') }}" integrity="{{ asset_integrity(name='app.js') }}" crossorigin="anonymous"></script>
```

Page-bundle and `[content.files]` assets are copied after rendering, so their source file is hashed. Add `crossorigin="anonymous"` so the check also passes when the page is viewed from another host than `base_url`.

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| name | String | Bundle name or output path (e.g. `main.css`, `css/site.css`) |

**Returns:** String, such as `sha384-…`. A name that this build does not publish raises a template error, as does a raw `.json`/`.xml`/`.html` file under `--minify` (it is rewritten after rendering).

---

### now()

Get current datetime:

```jinja
{# Default format #}
<p>Generated: {{ now() }}</p>

{# Custom format #}
<p>Year: {{ now(format="%Y") }}</p>
<p>Date: {{ now(format="%B %d, %Y") }}</p>
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| format | String? | Date format string (optional; default `%Y-%m-%d %H:%M:%S`, also used for `none` or an undefined variable) |
| locale | String? | Translates month, weekday and AM/PM names, as in the [`date` filter](/templates/filters/#date-formatting) (optional) |

**Returns:** String

**Format Codes:**

| Code | Description | Example |
|------|-------------|---------|
| %Y | Year | 2025 |
| %m | Month (01-12) | 01 |
| %d | Day (01-31) | 15 |
| %B | Month name | January |
| %b | Month abbr | Jan |
| %H | Hour (00-23) | 14 |
| %M | Minute | 30 |
| %S | Second | 45 |

---

## Media Functions

### resize_image()

Returns a resized image variant. When [image processing](/features/image-processing/) is enabled, this returns the URL to an automatically generated resized image. Otherwise, it returns the original URL.

```jinja
{% set img = resize_image(path="/images/hero.jpg", width=640) %}
<img src="{{ img.url }}" width="{{ img.width }}">
```

**Parameters:**

| Name | Type | Description |
|------|------|-------------|
| path | String | Image path (e.g., `/images/photo.jpg`), or a `page.assets` entry |
| width | Int | Requested width in pixels (0 = original) |
| height | Int | Requested height in pixels (0 = original) |
| op | String | `fit` (default), `fill` or `crop` — see [Crop and Fill](/features/image-processing/#crop-and-fill) |
| anchor | String | Where `fill`/`crop` keep the image: `center` (default), `top`, `bottom`, `left`, `right`, `top_left`, `top_right`, `bottom_left`, `bottom_right` |
| format | String | `auto` (default, the source's format) or `webp`, in any case. With `fit`, returns the [WebP variant](/features/image-processing/#webp-output) (falling back to the source-format one). With `fill`/`crop`, writes the variant as WebP |

**Returns:** Object with properties:

| Property | Type | Description |
|----------|------|-------------|
| url | String | URL to the resized variant (or original if unavailable) |
| width | Int | The variant's actual width — falls back to the requested width when no variant exists |
| height | Int | Requested height (0 when not passed) |
| lqip | String | Base64 data URI of a tiny JPEG placeholder (empty if LQIP disabled) |
| dominant_color | String | Hex color string of the image's dominant color, e.g. `#a3b2c1` (empty if LQIP disabled) |

The function selects the closest available width from the configured `widths`. If you request `width=500` and the configured widths are `[320, 640, 1024]`, it returns the 640px variant (smallest width >= requested). If nothing is large enough, it falls back to the largest available.

Variants are never upscaled, so a 900px source asked for `width=1024` resolves
to a 900px file — and `img.width` reports `900`, so
`<img width="{{ img.width }}">` matches the file the browser loads. `height`
is only ever the value you passed (`0` when you passed none): the variant map
is rebuilt from filenames on incremental builds, so a real height is not
available without decoding every image.

With `op="fill"` or `op="crop"`, both `width` and `height` are required, the
variant is written at render time (named like `hero_400x300_fill_center.jpg`),
and `width`/`height` report the written file's size. An unknown `op` or
`anchor` is a template error.

The `lqip` and `dominant_color` properties require `[image_processing.lqip]` to be enabled. When disabled, they return empty strings.

**Examples:**

```jinja
{# Single resized image #}
{% set img = resize_image(path="/images/hero.jpg", width=800) %}
<img src="{{ img.url }}" alt="Hero">

{# Responsive srcset #}
{% set sm = resize_image(path="/images/hero.jpg", width=320) %}
{% set md = resize_image(path="/images/hero.jpg", width=640) %}
{% set lg = resize_image(path="/images/hero.jpg", width=1024) %}
<img
  src="{{ md.url }}"
  srcset="{{ sm.url }} 320w, {{ md.url }} 640w, {{ lg.url }} 1024w"
  sizes="(max-width: 640px) 320px, (max-width: 1024px) 640px, 1024px"
>

{# With page image from front matter #}
{% if page.image %}
  {% set thumb = resize_image(path=page.image, width=320) %}
  <img src="{{ thumb.url | e }}" alt="{{ page_title | e }}">
{% endif %}

{# LQIP blur-up placeholder #}
{% set img = resize_image(path="/images/hero.jpg", width=1024) %}
<img
  src="{{ img.url }}"
  style="background-image: url({{ img.lqip }}); background-size: cover;"
  loading="lazy"
  alt="Hero"
>

{# Dominant color placeholder #}
{% set img = resize_image(path="/images/photo.jpg", width=640) %}
<img
  src="{{ img.url }}"
  style="background-color: {{ img.dominant_color }}"
  loading="lazy"
  alt="Photo"
>
```

Requires `[image_processing]` to be enabled in `config.toml`. See [Image Processing](/features/image-processing/) for setup details.

---

## Best Practices

### Always Check for nil

```jinja
{% set page = get_page(path="featured.md") %}
{% if page %}
{{ page.title | e }}
{% else %}
<p>Coming soon</p>
{% endif %}
```

### Cache Function Results

```jinja
{# Good: Single lookup #}
{% set blog = get_section(path="blog") %}
<h2>{{ blog.title | e }}</h2>
<p>{{ blog.pages_count }} posts</p>

{# Avoid: Multiple lookups #}
<h2>{{ get_section(path="blog").title | e }}</h2>
<p>{{ get_section(path="blog").pages_count }} posts</p>
```

### Organize Data Files

```
data/
├── navigation/
│   ├── main.json
│   └── footer.json
├── team.yaml
└── products.toml
```

---

## See Also

- [Data Model](/templates/data-model/) — Site, Section, Page types
- [Data Model › Paginator](/templates/data-model/#paginator) — pagination object in section templates
- [Filters](/templates/filters/) — Value transformation
