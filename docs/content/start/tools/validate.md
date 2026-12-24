+++
title = "validate"
description = "Validate content frontmatter and markup"
weight = 8
toc = true
+++

Validate content files for frontmatter completeness, accessibility, and structural correctness.

```bash
# Validate all content files
hwaro tool validate

# Validate a specific content directory
hwaro tool validate -c posts

# Fail CI on any warning, or cap the allowed warning count
hwaro tool validate --strict
hwaro tool validate --max-warnings 5

# Output as JSON
hwaro tool validate --json
```

## Options

| Flag | Description |
|------|-------------|
| -c, --content-dir DIR | Content directory (default: content) |
| --html | Check accessibility in built HTML |
| -o, --output DIR | Build output directory to check with `--html` |
| --strict | Treat warnings as errors when computing the exit code |
| --max-warnings N | Exit non-zero when warning count exceeds N (default: unlimited) |
| -j, --json | Output result as JSON |
| -h, --help | Show help |

## Built HTML Accessibility

Run `--html` after `hwaro build` to inspect the HTML that templates and shortcodes produce.

```bash
hwaro build
hwaro tool validate --html --strict --json
hwaro tool validate --html --output dist
```

The mode reads `[build].output_dir` (`public/` by default) and honors `HWARO_ENV` when loading the project config. Use `--output DIR` for an explicit build destination or when running outside the project. It checks regular `.html` and `.htm` files and skips immediate redirect pages. An empty tree or a dev-server output tree returns an error. A `role` attribute uses its first supported ARIA token, so `role="main button"` is a main landmark and `role="button link"` is a button. A start tag written as `image` outside SVG is checked as `<img>`.

| Rule ID | Warns when |
|---------|------------|
| `html-lang-missing` | The `<html>` element has no language |
| `html-img-alt-missing` | An image has no `alt` attribute. A decorative image with `alt=""` passes |
| `html-link-name-missing` | The check finds no name for a link |
| `html-button-name-missing` | The check finds no name for a button |
| `html-heading-level-skipped` | Consecutive headings skip a level |
| `html-main-missing` | The page has no main landmark |
| `html-main-duplicate` | The page has more than one main landmark |

Findings include the file, rule ID, and line when the parser supplies one. The usual exit codes apply to `--strict` and `--max-warnings`. This mode checks a subset of accessibility rules in static markup. CSS, JavaScript, and WCAG conformance require separate testing.

## What It Checks

- Missing or blank `title` in frontmatter (the homepage may leave it blank)
- Missing `description` in frontmatter
- Markdown images with empty alt text (`![](url)`) and raw HTML `<img>` elements with no `alt` attribute (an explicit `alt=""` marks a decorative image and is accepted); code blocks, inline code and HTML comments are not scanned
- Broken internal links: `@/` paths the build cannot resolve — the exact source path of a published page, as with `tool check-links`
- Image and link checks skip fenced code inside blockquotes and inline code spans delimited by multiple backticks. HTML comments, including consecutive comments on the same line, are also skipped.
- Frontmatter parse errors (TOML/YAML/JSON)
- Invalid date formats
- Mixed-case tags (e.g., `Crystal` instead of `crystal`)
- Draft files (reported as info)
- Violations of the [front-matter schema](/writing/schema/) when `config.toml` or the override selected by `HWARO_ENV`
  declares `[[content.schema]]`: the build's own check over the pages a default
  build publishes, so validate and `hwaro build` report the same violations.
  validate loads the configuration next to the content directory only when a schema is declared. A malformed schema exits with the config error code (3).
  UTF-8 files with a byte order mark (BOM) are supported. As in the build,
  `_index.MD` and `index.MD` are ordinary pages. Use lowercase extensions
  for section and bundle indexes.

## Example Output

```
hwaro: validate content

content/blog/draft.md:
    [warn] Missing description in frontmatter
    [info] File is marked as draft

content/about.md:
    [warn] Image missing alt text: ![](photo.jpg)
    [info] Tag has mixed case: "Crystal" (consider lowercase)

checked: 0 errors, 2 warnings, 2 info
```

In a color terminal the findings use `⚠`/`✗`/`ℹ` glyphs under an `hwaro validate`
heading, and the closing line is a severity-colored `✦ checked` outcome. The
command exits non-zero when error-level issues are found, so it can gate CI.

Exit codes mirror `hwaro doctor`: error-level findings exit with the content
error code (5), while warning-driven failures from `--strict` or
`--max-warnings` exit with the generic code (1), so a consumer can still tell a
broken file from a tightened gate. Both flags apply to `--json` runs too.

With `-q`/`--quiet` the report is suppressed, but each error and warning is
still printed to stderr as one `file: message` line, so a failing quiet run
says why it failed.

## Rule IDs

| ID | Level | Description |
|----|-------|-------------|
| `content-title-missing` | warning | Missing, blank or "Untitled" title |
| `content-description-missing` | warning | Missing description |
| `content-alt-text-missing` | warning | Image without alt text |
| `content-internal-link-broken` | warning | Broken `@/` internal link |
| `content-date-invalid` | warning | Date string that the build cannot parse |
| `content-frontmatter-toml-error` | error | TOML frontmatter parse error |
| `content-frontmatter-yaml-error` | error | YAML frontmatter parse error |
| `content-frontmatter-json-error` | error | JSON frontmatter parse error |
| `content-read-error` | error | Failed to read content file |
| `content-tag-mixed-case` | info | Tag has mixed case |
| `content-draft` | info | File marked as draft |
| `content-schema-violation` | error | Front matter violates its `[[content.schema]]` |

## JSON Output

```json
{
  "findings": [
    {
      "file": "content/blog/draft.md",
      "line": null,
      "rule": "content-description-missing",
      "severity": "warning",
      "message": "Missing description in frontmatter"
    }
  ]
}
```

A schema violation carries its `line` (null for a missing field). When
`[[content.schema]]` is declared, a `defaults` object lists, per file, the
defaults a build applies to that page's missing fields:

```json
{
  "findings": [],
  "defaults": {
    "content/posts/b.md": { "status": "draft" }
  }
}
```
