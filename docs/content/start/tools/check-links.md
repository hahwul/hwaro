+++
title = "check-links"
description = "Check links in source files or built HTML"
weight = 3
toc = true
+++

Check external and internal links in Markdown by default. Use `--html` to check internal links in the finished site, including navigation added by templates.

```bash
hwaro tool check-links

# Output result as JSON
hwaro tool check-links --json

# Custom timeout and concurrency
hwaro tool check-links --timeout 30 --concurrency 4

# Check only external or internal links
hwaro tool check-links --external-only
hwaro tool check-links --internal-only

# Don't check #fragment links
hwaro tool check-links --skip-anchors

# Silence a known-flaky host, and accept bot-blocking status codes
hwaro tool check-links --ignore-url twitter.com --allow-status 403,429
```

## Options

| Flag | Description |
|------|-------------|
| -c, --content-dir DIR | Content directory (default: `content`) |
| --html | Check internal links in built HTML without network requests |
| -o, --output DIR | Choose the build output directory for `--html` |
| --timeout SECONDS | HTTP request timeout in seconds (default: 10) |
| --concurrency N | Max concurrent requests (default: 8) |
| --external-only | Check external links only |
| --internal-only | Check internal links only |
| --ignore-url PATTERN | Skip links whose URL matches PATTERN (repeatable) |
| --allow-status CODES | Treat these HTTP status codes as healthy (comma-separated) |
| --compare-headings DIR | Compare heading IDs with a previous build |
| --fail-on-removed-headings | Fail if a previous heading anchor is missing |
| --skip-anchors | Do not check `#fragment` links against the built HTML |
| -j, --json | Output result as JSON |
| -h, --help | Show help |

`--ignore-url` matches the URL as written in the source, as a
case-insensitive substring. `--ignore-url twitter.com` skips every link
containing `twitter.com` (or `Twitter.com`), and `*` matches any run of
characters (`--ignore-url 'https://example.com/*'`). The flag can be passed
multiple times; matching links are never contacted at all, the scan line
reports how many were ignored, and the JSON payload carries the same number
as `ignored_count`, so a machine consumer can tell "all healthy" from "an
over-broad pattern checked nothing".

`--allow-status` is for hosts that answer link checkers with `403`/`429`
while serving browsers fine: a listed status counts as healthy instead of
failing CI.

## Checking Built HTML

```bash
hwaro build
hwaro tool check-links --html
hwaro tool check-links --html --internal-only -o dist --json
```

Run after a build to catch broken links in menus, shortcodes and generated pages.
The command reads regular `.html` and `.htm` files in `[build] output_dir`
(default `public/`) or the directory passed to `--output`. It honors `HWARO_ENV`.
Missing output, a directory without HTML or a tree stamped by `hwaro serve` is an error.

The checker resolves `<a href>` links against the document and its first
`<base href>`, ignoring `data:` and `javascript:` bases. It recognizes both
Unicode and Punycode spellings of the site host.
It only checks destinations within the configured origin and deployment path.
For `base_url = "https://example.org/docs"`, it checks `/docs/start/` and skips
`/start/`. Without a configured origin, it checks relative and root-relative
links. The target must exist in the output as a file or a directory index
(`index.html`). A fragment on an HTML link must resolve to an anchor unless
you pass `--skip-anchors`. A link to `#한글` can match either
`id="%ED%95%9C%EA%B8%80"` or `id="한글"`. The check makes no network requests
and runs no JavaScript.

The terminal groups broken links by destination and shows the number of affected
files. With `--json`, each finding in `dead_internal` or `dead_anchors` names
the file relative to the output directory and the resolved URL path. A broken
link exits with code 1. You can combine `--html` with `--ignore-url` or
`--compare-headings`. The `--internal-only` flag is implicit. The command
rejects `--external-only` and `--content-dir` in this mode.

## How It Works

In the default Markdown mode, the command takes these steps.


1. Scans each Markdown file in `content/`, skipping front matter, fenced code blocks (including inside blockquotes), inline code spans, and HTML comments
2. Finds external URLs (http/https links) and internal links (relative/absolute paths)
3. Sends concurrent HEAD requests to external URLs (falling back to GET when a
   host rejects HEAD with 405/403/501, following up to 5 redirects)
4. Resolves internal link targets to the pages a default build publishes (see
   [Page links](#page-links))
5. Accepts routes the build generates rather than reads from disk
6. Accepts pipeline-emitted assets found in the last build's output (see
   [Build output as evidence](#build-output-as-evidence))
7. Checks the `#fragment` of internal links against the built HTML (see
   [Anchors](#anchors))
8. Reports broken or unreachable links

For reference links such as `[guide][docs]`, the checker uses the first
definition of the label, including relative destinations such as
`[docs]: manual.pdf`. It skips escaped inline link openers and decodes
character references such as `&amp;` in Markdown destinations and HTML attributes.

In raw HTML, the checker reads `href` on `<a>` and `src` and `srcset` on
`<img>` and `<source>`. Each `srcset` candidate is checked using its full URL,
including any commas in the URL. HTTP and HTTPS schemes are case-insensitive.

The checker connects only to the public addresses it validated for each host,
including redirect destinations. Links that resolve to private or internal
addresses and hosts such as `localhost`, `.local`, and `.internal` are reported
as skipped in the terminal and under `skipped_external` in JSON.

### Page links

A link to a page counts when a default `hwaro build` writes that page at that
URL. URLs are worked out from the sources the way the build works them out,
so this also holds before the first build:

- `slug`, `path` and `[permalinks]` URLs and every `aliases` entry are live
  (`/posts/renamed/`, not `/posts/original-name/`). A link to the source path
  of a page that publishes elsewhere is reported with the URL it moved to.
- A link to a draft, a future-dated or expired page, or a `render = false`
  page is reported, since the build writes nothing there.
- `/about/`, `/about` and `/about/index.html` all reach `content/about.md`,
  but `/about.md` does not: the build never publishes a Markdown source under
  its own name.
- Files beside a page bundle or section index are live under that page's URL,
  including its translated copies (`/ko/posts/my-trip/photo.jpg`). A file
  that `[content.files]` leaves out of the build (an extension missing from
  `allow_extensions`, or a disallow rule) is reported as not published, even
  though it exists beside the page.
- Relative links resolve against the page's URL, as a browser resolves them,
  not against the source file's folder. From `content/posts/a.md` (served at
  `/posts/a/`), `../b/` reaches `/posts/b/`, and `![](photo.png)` asks for
  `/posts/a/photo.png`, so keep a page's images in a bundle
  (`content/posts/a/index.md`).

### Generated routes

Some URLs have no source file because the build writes them. In a project
with the standard `content/` directory, `check-links` uses the same route
plan as [`tool urls`](/start/tools/urls/) for feeds, taxonomies and pagination.
It can check these links **before** the first build.

- `/sitemap.xml`, `/robots.txt`, `/llms.txt`, the search index, and `404.html`,
  each honouring its configured `filename`
- Feeds (`/rss.xml`, `/atom.xml`, `/feed.json`), including the per-language copies
  (`/ko/rss.xml`) and the per-section ones (`/posts/rss.xml`). A section feed
  follows the published URL of the section that sets `generate_feeds = true`.
  Language feeds follow each language's `generate_feed` setting and content
- Published taxonomy listing and term pages (`/tags/`, `/categories/rust/`)
- Published pages of section and taxonomy listings (`/posts/page/2/`).
  The first page uses the listing URL (`/posts/`)

Content-root links such as `@/posts/hello.md` are looked up the way the build
resolves them: by the exact source path under `content/` (case-sensitive,
percent-decoded first, so `@/my%20post.md` finds `my post.md`, no `./` or
`../` normalization), among the pages a
default build publishes. Include the source file extension and link sections
through their `_index.md`; `@/posts/hello` and `@/posts/` are reported, and so
is a link to a draft, future-dated or expired page.

### Anchors

Internal links with a fragment (`#intro`, `/guide/#install`, `../b/#faq`,
`@/posts/hello.md#setup`) are checked against the `id` and `name` attributes
in the target's HTML file in the build output, so every id the page really
carries counts: headings, `{#id}` attributes, shortcode and template output,
footnotes. `#top` and scroll-to-text fragments (`#:~:text=…`) always
resolve, and an id is matched as written or percent-decoded. Missing anchors are listed as their own
category (`Anchor not found: #id`, kind `anchor`, under `dead_anchors` in the
JSON payload) and fail the run like dead links.

The check needs a `hwaro build` tree (see
[Build output as evidence](#build-output-as-evidence)); without one, or when
the target page has no HTML file in it, fragments are not checked. Pass
`--skip-anchors` to turn the check off. To catch the same mistakes during the
build itself, set `[links] broken_anchors` (see
[Configuration](/start/config/#links)).

### Check heading links from a previous deployment

A bookmark can break even when no current page links to it. Keep the previous deployment in a separate directory and compare after building the current site.

```bash
hwaro build
hwaro tool check-links --internal-only --compare-headings previous/public --json
```

The checker compares HTML files at the same relative path in both directories. It reads the current build from `[build] output_dir` (default `public`). It warns when an old `h1`–`h6` ID no longer exists as any `id` or `<a name>` in that file. Preserve a renamed heading’s ID with `## Custom domains {#custom-domain}`. Use `hwaro tool urls --diff` for deleted pages.

Markup inside an `iframe` does not count as a heading or anchor in the parent page. The frame’s own `id` still counts as an anchor.

Byte-identical files count toward `compared_files` and skip HTML parsing for this comparison.

JSON adds `compared_files` and `removed_headings` (an array of `file` and `id` pairs). Add `--fail-on-removed-headings` to fail CI on removals. Broken links still fail as usual. The comparison is incompatible with `--skip-anchors` and `--external-only`.

## Link Types

| Type | Description |
|------|-------------|
| External | `http://` and `https://` links — checked via HTTP HEAD |
| Internal | Relative and absolute path links — checked on filesystem |
| Images | `![alt](path)` image references — checked on filesystem |
| Anchors | `#fragment` of an internal link — checked against the built HTML |

## Example Output

```
hwaro: check-links content
scan: 30 external, 20 internal

  [err] content/blog/post.md
    -> https://old-site.com/page  404
  [err] content/blog/post.md
    -> ../missing-page  Internal link target not found
  [err] content/about.md
    -> /images/photo.png  Image not found
checked: 50 links, 3 dead
```

In a color terminal each dead link renders as a `✗ file` item with a `→ url
status` detail line under an `hwaro check-links` heading, closed by a `✦ checked`
outcome (`checked: 50 links · all healthy` when everything resolves). The
command exits non-zero when dead links are found, so it can gate CI.
With `-q`/`--quiet` the report is suppressed, but each dead link is still
printed to stderr as one `file: url  status` line.

## JSON Output

```json
{
  "dead_internal": [
    {
      "link": {
        "file": "content/about.md",
        "url": "/images/photo.png",
        "kind": "image"
      },
      "status": -1,
      "error": "Image not found"
    }
  ],
  "dead_external": [
    {
      "link": {
        "file": "content/blog/post.md",
        "url": "https://old-site.com/page",
        "kind": "external"
      },
      "status": 404,
      "error": null
    }
  ],
  "dead_anchors": [
    {
      "link": {
        "file": "content/guide.md",
        "url": "/install/#linux",
        "kind": "anchor"
      },
      "status": -1,
      "error": "Anchor not found: #linux"
    }
  ],
  "skipped_external": [
    {
      "link": {
        "file": "content/notes/intranet.md",
        "url": "http://wiki.internal/page",
        "kind": "external"
      },
      "status": -1,
      "error": "Skipped: private/internal address"
    }
  ],
  "ignored_count": 0,
  "output_hint": null
}
```

`output_hint` is `null` unless the build output changed how the result should
be read (see below). The human report prints the same sentence; `--json`
carries it so a CI run that never sees the terminal output still gets it.

## Build Output as Evidence

Some links point at files no source explains: a compiled stylesheet, a
resized image variant, anything published through `[content.files]` or the
asset pipeline. `check-links` accepts those when it finds them in the last
build's `[build] output_dir` (`public/` by default), the only evidence
available to a command that runs outside the build.

That tree has to come from `hwaro build`. Since Hwaro 0.19, `hwaro serve`
builds into `.hwaro/serve/` and leaves `output_dir` alone, so a serve-only
workflow has nothing there. `check-links` now says so instead of reporting a
pile of dead links with no explanation:

```
checked: 4 links, 1 dead
  [info] public/ holds no build output — run `hwaro build` first; check-links
         validates build output, not `hwaro serve` output (.hwaro/serve/)
```

- **Absent or empty** — the note is printed alongside the dead links it
  explains.
- **`hwaro serve` output** (a leftover `.hwaro-dev` marker) — never used as
  evidence, the same rule `hwaro deploy` applies. `hwaro build` clears the
  marker.
- **Older than your newest source file** — noted under an otherwise healthy
  report, because a page you deleted still has its `index.html` standing in
  that tree and its links still resolve against it.

Run `hwaro build` before `check-links` in CI to check against real output;
source-only routes (`/about/`, `/tags/`, feeds, the sitemap) never need it.
