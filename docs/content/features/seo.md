+++
title = "SEO"
description = "Built-in sitemaps, RSS feeds, robots.txt, and social sharing meta tags"
weight = 1
toc = true
+++

Hwaro includes built-in SEO features: sitemaps, RSS feeds, robots.txt, and social sharing meta tags.

## Sitemap

Automatically generates `sitemap.xml` for search engines.

### Configuration

```toml
[sitemap]
enabled = true
filename = "sitemap.xml"
changefreq = "weekly"
priority = 0.5
exclude = ["/private", "/drafts"]
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| enabled | bool | false | Generate `sitemap.xml` |
| filename | string | "sitemap.xml" | Output filename. Use the literal filename. Links in the sitemap index and `robots.txt` URL-encode it |
| changefreq | string | "weekly" | Default change frequency for all pages: `always`, `hourly`, `daily`, `weekly`, `monthly`, `yearly` or `never` (any other value warns and keeps `"weekly"`; `""` omits the tag) |
| priority | float | 0.5 | Default priority for all pages (0.0 to 1.0) |
| exclude | array | [] | Path prefixes to exclude (e.g., `["/private"]` excludes `/private`, `/private/page.html`) |

### Output

```xml
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url>
    <loc>https://example.com/</loc>
    <lastmod>2024-01-15</lastmod>
    <changefreq>weekly</changefreq>
    <priority>0.5</priority>
  </url>
  <url>
    <loc>https://example.com/about/</loc>
    <changefreq>weekly</changefreq>
    <priority>0.5</priority>
  </url>
</urlset>
```

### Large Sites

The sitemap protocol allows at most 50,000 URLs and 50 MB (uncompressed) per file, and search engines reject a larger file. When a site's sitemap would exceed either limit, `sitemap.xml` becomes a sitemap index pointing at numbered parts of up to 50,000 URLs each, named after `filename` (`sitemap-1.xml`, `sitemap-2.xml`, …). `robots.txt` keeps pointing at `sitemap.xml`. At or below the limit the output is a single `<urlset>` as above. The build removes the older numbered parts and publishes any static files that share those paths.

An incremental `--cache` build restores any missing sitemap part listed by the index.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <sitemap>
    <loc>https://example.com/sitemap-1.xml</loc>
  </sitemap>
  <sitemap>
    <loc>https://example.com/sitemap-2.xml</loc>
  </sitemap>
</sitemapindex>
```

### Excluding Pages

Set `in_sitemap = false` in front matter:

```markdown
+++
title = "Private Page"
in_sitemap = false
+++
```

---

## RSS Feeds

Generate RSS feeds for your site and sections.

### Configuration

```toml
[feeds]
enabled = true
type = "rss"              # "rss", "atom" or "json"
limit = 20                # Maximum number of items
truncate = 0              # Truncate to N characters (0 = no truncation)
full_content = true       # true = full HTML body, false = description/summary only
filename = ""             # Leave empty for default (rss.xml, atom.xml or feed.json)
sections = []             # Limit to specific sections, e.g., ["posts"]
```

| Option | Default | Description |
|--------|---------|-------------|
| `enabled` | `false` | Enable feed generation |
| `type` | `"rss"` | Feed format: `"rss"`, `"atom"` or `"json"` ([JSON Feed 1.1](https://www.jsonfeed.org/version/1.1/)) |
| `limit` | `10` | Maximum number of items in feed |
| `truncate` | `0` | Truncate content to N characters (0 = full content) |
| `full_content` | `true` | `true` = full HTML in feed, `false` = use front matter `description` or auto-generated summary |
| `filename` | `""` | Literal filename of the main feed (empty = `rss.xml`, `atom.xml` or `feed.json`). The feed URL encodes this name. Section, language and taxonomy term feeds always use the default name |
| `sections` | `[]` | Limit feed to specific sections |
| `default_language_only` | `true` | Multilingual: main feed includes default language only |

An RSS item's `<description>` holds **HTML**, as in Hugo and Zola: feed readers decode the XML and then render the result as HTML. Hwaro therefore HTML-escapes the plain-text front matter description or summary (`&`, `<`, `>`) before the XML escaping, so a description such as `a <b> & c` shows up exactly like that in a reader. Atom `<content type="text">` and the JSON Feed `summary` / `content_text` carry plain text, and `<content type="html">` / `content_html` carry HTML.

### JSON Feed

`type = "json"` writes a [JSON Feed 1.1](https://www.jsonfeed.org/version/1.1/) document named `feed.json` (an explicit `filename` still wins). It is written everywhere RSS and Atom are: the main feed, section feeds, per-language feeds and taxonomy term feeds, and it honors the same `limit`, `truncate`, `full_content`, `sections` and `default_language_only` settings.

Each item carries `id` and `url` (the page permalink), `title`, `summary` (the same text as the RSS `<description>`), `date_published`, `date_modified` (from `updated`), `tags`, `authors` and `image` (absolute). The body is `content_html`, or `content_text` when `truncate` or `full_content = false` makes it plain text. Optional fields are left out when the page has no value for them.

```json
{
  "version": "https://jsonfeed.org/version/1.1",
  "title": "My Site",
  "home_page_url": "https://example.com/",
  "feed_url": "https://example.com/feed.json",
  "items": [
    {
      "id": "https://example.com/posts/hello/",
      "url": "https://example.com/posts/hello/",
      "title": "Hello",
      "content_html": "<p>…</p>",
      "date_published": "2026-03-05T00:00:00Z",
      "tags": ["crystal"]
    }
  ]
}
```

### Section Feeds

Enable per-section feeds:

```markdown
+++
title = "Blog"
generate_feeds = true
+++
```

Generates `/blog/rss.xml`.

If two pieces of content resolve to the same output path, only the section that owns that path can publish its feed. A section that uses `redirect_to` can still publish a feed when it owns the path.

On the root `content/_index.md` (or a language root such as `_index.ko.md`), `generate_feeds` has no effect: its feed would land on the site (or language) feed's own `/rss.xml`, so that fuller feed is kept and the build prints a warning.

### Output

- `/rss.xml` — Site-wide feed
- `/blog/rss.xml` — Section feed (if enabled)

### Multilingual Feeds

When the site is multilingual, feeds are generated per language automatically:

| Language | Feed Path | Contents |
|----------|-----------|----------|
| Default (e.g., `en`) | `/rss.xml` | Default language pages only (configurable) |
| Non-default (e.g., `ko`) | `/ko/rss.xml` | Only Korean pages |
| Non-default (e.g., `ja`) | `/ja/rss.xml` | Only Japanese pages |

By default, the main site feed includes **only default language pages** (`default_language_only = true`). Set `default_language_only = false` to include all languages in the main feed. Each non-default language with `generate_feed = true` gets its own separate feed regardless of this setting.

```toml
[feeds]
enabled = true
default_language_only = true   # true (default): main feed = default language only
                               # false: main feed includes all languages
```

Per-language feed control:

```toml
[languages.ko]
language_name = "한국어"
generate_feed = true    # Generates /ko/rss.xml (default: true)

[languages.ja]
language_name = "日本語"
generate_feed = false   # No /ja/rss.xml will be generated
```

Language feeds share the same `sections`, `limit`, `truncate`, and `full_content` settings from `[feeds]` config. RSS language feeds include a `<language>` tag, Atom feeds include an `xml:lang` attribute, and JSON feeds include a top-level `"language"` field. The feed title includes the language name (e.g., `"My Site (한국어)"`).

### Custom Feed Templates

To take full control of the feed markup, create a template named after the feed output:

| Feed type | Template file | Loaded as key |
|-----------|---------------|---------------|
| RSS | `templates/rss.xml.jinja` | `rss.xml` |
| Atom | `templates/atom.xml.jinja` | `atom.xml` |
| JSON Feed | `templates/feed.json.jinja` | `feed.json` |

Any template extension works (`.jinja`, `.j2`, `.jinja2`, `.html`). Only the final extension is stripped, so `rss.xml.jinja` loads under the key `rss.xml`. Whatever the extension, the file is always rendered as **Jinja** (an `.ecr` file is picked up too, but ECR `<%= %>` tags pass through as literal text, so use Jinja syntax). The template file itself is the opt-in: when it's absent, Hwaro emits its built-in feed exactly as before, and deleting the template falls back to the built-in output. The override applies to **all four feed kinds** (the main feed, per-section feeds, per-language feeds, and per-taxonomy-term feeds), and a custom `[feeds] filename` still controls the main feed's output path.

`{% include %}` works inside feed templates, and a broken template fails the build with a template error naming the file.

#### Context variables

`feed` — metadata about the feed being rendered:

| Variable | Type | Description |
|----------|------|-------------|
| `feed.type` | string | `"rss"`, `"atom"` or `"json"` (follows `[feeds] type`) |
| `feed.kind` | string | `"main"`, `"section"`, `"language"`, or `"taxonomy"` |
| `feed.title` | string | Feed title (site title, `Site - Section`, `Site (한국어)`, …) |
| `feed.description` | string | Site description |
| `feed.url` | string | Absolute, percent-encoded self URL of this feed file |
| `feed.home_url` | string | Canonical HTML URL the feed represents (site root, section page, or language home) |
| `feed.base_url` | string | `base_url` without a trailing slash |
| `feed.language` | string? | Language code for per-language feeds, else none |
| `feed.updated` | time | Newest entry date (deterministic; epoch when no entry has a date) |
| `feed.updated_rfc3339` | string | `feed.updated` as RFC 3339 (Atom `<updated>`) |
| `feed.updated_rfc822` | string | `feed.updated` as RFC 822 (RSS `<lastBuildDate>`/`<pubDate>` style) |
| `feed.author` | string | Site title (falls back to the feed title) |
| `feed.section_url` | string? | Section URL — section feeds only |
| `feed.taxonomy` / `feed.term` | string? | Taxonomy name and term — taxonomy feeds only |

`pages` — the sorted, limit-applied entry list. Each entry:

| Variable | Type | Description |
|----------|------|-------------|
| `title` | string | Page title (site title when the page title is empty) |
| `url` | string | Absolute, percent-encoded page URL |
| `date` / `updated` | time? | Raw front-matter dates (usable with the `date` filter) |
| `date_rfc822` | string? | Preformatted RFC 822 date; none for dateless pages |
| `date_rfc3339` | string? | `date` as RFC 3339 UTC (JSON Feed `date_published`); none for dateless pages |
| `updated_rfc3339` | string | RFC 3339 timestamp from `updated`/`date` (epoch fallback) |
| `description` | string? | Front-matter description |
| `summary` | string | Plain-text summary (description → `<!-- more -->` summary → excerpt) |
| `content` | string | Body honoring `full_content`/`truncate` (plain text when truncating) |
| `content_html` | string | Full HTML body with links absolutized for out-of-context readers |
| `content_is_html` | bool | Whether `content` is HTML (`false` under `truncate`/`full_content = false`) |
| `authors` | array | Front-matter authors |
| `image` | string? | Page `image` as an absolute, percent-encoded URL |
| `categories` | array | Taxonomy terms — `tags` first, then other taxonomies, deduplicated |
| `section` | string | Page section path |
| `language` | string? | Page language code |

#### Example

Values are **not** pre-escaped. Under the default [`[templates] autoescape`](/templates/syntax/#html-escaping) an RSS or Atom template escapes what it prints, and `xml_escape` never escapes twice there, so keep it (or CDATA): the template then also works with `autoescape = false`, where escaping is the template author's job. `content_html` is HTML that prints as is, so escape it or wrap it in CDATA. `summary` is plain text, so HTML-escape it (`escape`) first where the element is HTML, such as an RSS `<description>`; in a `feed.json` template, use the `tojson` filter:

```jinja
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>{{ feed.title | xml_escape }}</title>
    <link>{{ feed.home_url | xml_escape }}</link>
    <description>{{ feed.description | xml_escape }}</description>
    {% if feed.language %}<language>{{ feed.language | xml_escape }}</language>{% endif %}
    <atom:link href="{{ feed.url | xml_escape }}" rel="self" type="application/rss+xml" />
    {% for p in pages %}
    <item>
      <title>{{ p.title | xml_escape }}</title>
      <link>{{ p.url | xml_escape }}</link>
      <guid>{{ p.url | xml_escape }}</guid>
      <description>{{ p.summary | escape | xml_escape }}</description>
      {% if p.date_rfc822 %}<pubDate>{{ p.date_rfc822 }}</pubDate>{% endif %}
      {% for term in p.categories %}<category>{{ term | xml_escape }}</category>{% endfor %}
    </item>
    {% endfor %}
  </channel>
</rss>
```

### Template Links

```jinja
<link rel="alternate" type="application/rss+xml" 
      href="{{ base_url }}/rss.xml" 
      title="{{ site.title | e }}">

{% if page.language and page.language != "en" %}
<link rel="alternate" type="application/rss+xml"
      href="{{ base_url }}/{{ page.language }}/rss.xml"
      title="{{ site.title | e }} ({{ page.language }})">
{% endif %}
```

For a JSON Feed, use `type="application/feed+json"` and `feed.json`:

```jinja
<link rel="alternate" type="application/feed+json"
      href="{{ base_url }}/feed.json"
      title="{{ site.title | e }}">
```

---

## Robots.txt

Control search engine crawling.

### Configuration

```toml
[robots]
enabled = true
```

With custom rules:

```toml
[robots]
enabled = true
rules = [
  { user_agent = "*", disallow = ["/admin", "/private"] },
  { user_agent = "GPTBot", disallow = ["/"] }
]
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| enabled | bool | true | Generate `robots.txt` |
| filename | string | "robots.txt" | Output filename |
| rules | array | [] | List of user-agent rules with `allow` and `disallow` paths |

When no rules are configured, Hwaro generates a default allow-all rule. If a rule has both `allow` and `disallow` empty, an explicit `Allow: /` is added to prevent ambiguous behavior.

`robots.txt` is generated by default. A hand-written `static/robots.txt` is replaced by it, and the build warns about it; set `enabled = false` to publish your own file instead. The same goes for every generated file (sitemap, feeds, `llms.txt`, the search index): it replaces a `static/` file or a page's [output format](/features/output-formats/) file at the same path, with a warning naming the setting that hands the path back.

Use distinct output paths for the main sitemap file, feeds, robots file, and LLMs documents. If different generators claim the same path, or the two LLMs documents share a filename, the build reports the conflicting settings and fails.

### Content Signals

A rule can carry a `content_signal` table to publish a [Content Signals](https://contentsignals.org/) line, which tells crawlers how the content may be used after it is fetched:

```toml
[robots]
rules = [
  { user_agent = "*", allow = ["/"], content_signal = { search = true, ai_input = true, ai_train = false } },
]
```

```
User-agent: *
Content-Signal: search=yes, ai-input=yes, ai-train=no
Allow: /
```

| Key | Signal | Meaning |
|-----|--------|---------|
| `search` | `search` | Building a search index and showing links and short excerpts |
| `ai_input` | `ai-input` | Feeding the content into an AI model as input (retrieval, grounding) |
| `ai_train` | `ai-train` | Training or fine-tuning AI models |

Each value is `true` (`yes`) or `false` (`no`). A key you leave out is not emitted, and the line always lists the signals in the order above. An unknown key or a non-boolean value is a config error. Rules without `content_signal` produce exactly the output they did before.

### Output

```
User-agent: *
Allow: /

Sitemap: https://example.com/sitemap.xml
```

---

## LLMs.txt

Generate instruction files for AI/LLM crawlers following the [llms.txt standard](https://llmstxt.org/).

```toml
[llms]
enabled = true
instructions = "This site's content is provided under the MIT license."
full_enabled = true
```

See [LLMs.txt](/features/llms-txt/) for full configuration and output details.

---

## OpenGraph Tags

Social sharing meta tags for Facebook, LinkedIn, etc.

### Configuration

```toml
[og]
default_image = "/images/og-default.png"
type = "website"
fb_app_id = "your_fb_app_id"
```

| Key | Description |
|-----|-------------|
| default_image | Fallback image when page has none |
| type | OpenGraph type for content pages (default: `"article"`; listing pages always emit `"website"`) |
| fb_app_id | Facebook App ID (optional) |

### Page-Level Override

```markdown
+++
title = "My Article"
description = "Article description"
image = "/images/article-cover.png"
+++
```

### Template Usage

```jinja
<head>
  {{ og_tags | safe }}
</head>
```

### Output

```html
<meta property="og:title" content="My Article">
<meta property="og:type" content="article">
<meta property="og:url" content="https://example.com/my-article/">
<meta property="og:description" content="Article description">
<meta property="og:image" content="https://example.com/images/article-cover.png">
```

---

## Twitter Cards

Twitter-specific sharing tags.

### Configuration

```toml
[og]
twitter_card = "summary_large_image"
twitter_site = "@yourusername"
twitter_creator = "@authorusername"
```

| Key | Description |
|-----|-------------|
| twitter_card | Card type: summary, summary_large_image (a page with no image gets `summary`, since a large card without one renders blank) |
| twitter_site | Site's Twitter handle |
| twitter_creator | Author's Twitter handle |

### Template Usage

```jinja
<head>
  {{ twitter_tags | safe }}
</head>
```

Or include both OG and Twitter:

```jinja
<head>
  {{ og_all_tags | safe }}
</head>
```

### Output

```html
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="My Article">
<meta name="twitter:description" content="Article description">
<meta name="twitter:image" content="https://example.com/images/article-cover.png">
<meta name="twitter:site" content="@yourusername">
```

---

## JSON-LD Structured Data

Hwaro automatically generates page-level JSON-LD for every page: Article for content pages (CollectionPage for listing pages, WebSite on the home page) plus BreadcrumbList.

```jinja
<head>
  {{ jsonld | safe }}
</head>
```

Additional schema types (FAQ, HowTo, WebSite, Organization) are also available. See [Structured Data](/features/structured-data/) for all types, configuration, and output examples.

---

## Template Variables

### Pre-rendered HTML

These variables output ready-to-use HTML tags:

| Variable | Description |
|----------|-------------|
| og_tags | OpenGraph meta tags |
| twitter_tags | Twitter Card meta tags |
| og_all_tags | Both OG and Twitter tags |
| canonical_tag | Canonical link tag |
| hreflang_tags | Hreflang alternate link tags |
| jsonld | Article (or CollectionPage/WebSite) + BreadcrumbList JSON-LD |
| jsonld_article | Article JSON-LD only |
| jsonld_breadcrumb | BreadcrumbList JSON-LD only |
| page_description | Page description (fallback: site) |
| page_image | Page image (fallback: og.default_image) |

### Structured SEO Object

The `seo` object provides individual field access for building custom meta tags:

| Property | Type | Description |
|----------|------|-------------|
| seo.canonical_url | String | Full canonical URL |
| seo.og_type | String | OpenGraph type (default: "article") |
| seo.og_image | String | Resolved absolute image URL |
| seo.twitter_card | String | Twitter card type, as `twitter_tags` emits it for this page |
| seo.twitter_site | String | Twitter site handle |
| seo.twitter_creator | String | Twitter creator handle |
| seo.fb_app_id | String | Facebook App ID |
| seo.hreflang | Array | Language translation links |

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
  {% if seo.fb_app_id %}
  <meta property="fb:app_id" content="{{ seo.fb_app_id }}">
  {% endif %}
  <meta name="twitter:card" content="{{ seo.twitter_card }}">
  <meta name="twitter:title" content="{{ page.title | e }}">
  {% if seo.twitter_site %}
  <meta name="twitter:site" content="{{ seo.twitter_site }}">
  {% endif %}
</head>
```

---

## Complete Example

### config.toml

```toml
title = "My Site"
description = "A great site"
base_url = "https://example.com"

[sitemap]
enabled = true

[feeds]
enabled = true
limit = 20

[robots]
enabled = true

[og]
default_image = "/images/og-default.png"
type = "website"
twitter_card = "summary_large_image"
twitter_site = "@mysite"
```

### templates/base.html

```jinja
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>{{ page.title | e }} - {{ site.title | e }}</title>
  <meta name="description" content="{{ page.description | default(value=site.description) | e }}">
  {{ og_all_tags | safe }}
  {{ canonical_tag | safe }}
  {{ hreflang_tags | safe }}
  {{ jsonld | safe }}
  <link rel="alternate" type="application/rss+xml" href="{{ base_url }}/rss.xml">
</head>
<body>
  {% block content %}{% endblock %}
</body>
</html>
```

## See Also

- [LLMs.txt](/features/llms-txt/) — AI/LLM crawler instructions
- [Multilingual](/features/multilingual/) — Hreflang and canonical tags for i18n
- [Configuration](/start/config/) — Full config reference
