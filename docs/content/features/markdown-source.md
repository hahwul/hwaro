+++
title = "Markdown Source"
description = "Publish a page's Markdown next to its HTML, or link to a repository copy"
weight = 13
+++

Offer the Markdown a page was written in, next to the rendered HTML, so a docs page or a technical post can link to the original. The feature is off until you enable it. A site that leaves it off publishes the same files it did before.

## Configuration

```toml
[markdown_source]
enabled = true
mode = "copy"          # "copy" or "repository"
repository = ""        # required when mode = "repository"
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| enabled | bool | false | Publish a source URL for eligible pages |
| mode | string | `"copy"` | `"copy"` writes the file. `"repository"` only builds a link |
| repository | string | `""` | Absolute `http` or `https` URL. Required when `mode` is `"repository"`, ignored when `mode` is `"copy"` |

`mode = "copy"` copies the authored file to `index.md` beside `index.html`. A page at `/blog/hello/` publishes `/blog/hello/index.md`. The home page publishes `/index.md`. The copy is the file's own bytes, front matter included.

`mode = "repository"` writes no file. `page.source_url` is `repository` with one trailing slash removed, then `/`, then the content path. Each path segment is percent-encoded. `repository = "https://github.com/user/repo/blob/main/content"` and `content/blog/hello.md` produce `https://github.com/user/repo/blob/main/content/blog/hello.md`.

The repository value has to be an `http` or `https` URL with a host and no userinfo, query, or fragment. `javascript:`, `file:`, and a protocol-relative `//` URL are rejected at load time.

## What Gets Published

A page gets a source URL, and in copy mode a file, only when all of these hold:

- `[markdown_source]` is enabled.
- The page is published. Drafts, unpublished pages, `render = false`, `redirect_to`, and a page that lost its output path are skipped.
- The page is authored Markdown (`.md` or `.markdown`) under `content/`, including a section `_index.md`.
- The file on disk is that page's own source. A symlink that resolves outside the project, outside `content/`, or into `.git/`, `.hwaro/`, or a dotenv file is not copied.

These do not get a source URL:

- taxonomy terms and other generated listing pages,
- pages from `[[content.generate]]`,
- any page with no authored Markdown file.

This is the source of a page, not a copy of every file in the project. Static files, page-bundle assets, and data files stay where they are.

In copy mode, the page has an empty `source_url` when a page, alias, pager, or published asset needs `index.md` as a directory. A generator such as a feed, search index, or asset bundle also takes priority if it publishes a file at `index.md`. A taxonomy directory also takes priority when its URL, including any language prefix, decodes to this path. The development server checks these paths across the site when Markdown content, a template, or an affected asset bundle changes.

## Template Variable

| Variable | Type | Description |
|----------|------|-------------|
| page.source_url | String | Copy mode: a root-relative path with the same shape as `page.url` (`/blog/hello/index.md`), without `base_url`. Repository mode: an absolute `http` or `https` URL. `""` when the page has no published source |

The same value is on pages iterated from listings (`section.pages`, `site.pages`).

Copy mode matches `page.url`, so prefix `base_url` yourself. Repository mode is already absolute. Do not prefix `base_url` when the value starts with `http://` or `https://`.

```jinja
{% if page.source_url %}
  {% if page.source_url is startswith("http://") or page.source_url is startswith("https://") %}
  <a href="{{ page.source_url }}">View source</a>
  {% else %}
  <a href="{{ base_url }}{{ page.source_url }}">View source</a>
  {% endif %}
{% endif %}
```

`hwaro tool urls` lists the copied file as kind `source`. Repository mode adds no URL, because the build writes no file.
