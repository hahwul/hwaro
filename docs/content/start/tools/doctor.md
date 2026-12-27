+++
title = "doctor"
description = "Diagnose config, template, and structure issues"
weight = 4
toc = true
+++

Diagnose configuration, template, and structure issues in your Hwaro site.

> For content validation (frontmatter, alt text, internal links), use [`hwaro tool validate`](/start/tools/validate/).

```bash
hwaro doctor

# Check a content directory other than ./content
hwaro doctor -c src/content

# Normalize config values (base_url trailing slash, sitemap priority, …)
hwaro doctor --fix

# Add recommended config sections to config.toml
hwaro doctor --approve

# Do both (equivalent to --fix --approve)
hwaro doctor --full

# Preview changes without writing config.toml
hwaro doctor --full --dry-run

# Output result as JSON
hwaro doctor --json
```

## Options

| Flag | Description |
|------|-------------|
| -c, --content-dir DIR | Content directory to check (default: content) |
| -e, --env ENV | Check the config as `build --env ENV` loads it (merges `config.ENV.toml`; defaults to `HWARO_ENV`). `--fix` still edits only `config.toml` |
| --fix | Perform real fixes — normalize values (base_url trailing slash, sitemap priority, …) and delete a leftover `[plugins]` section that holds only the pre-1.0 default |
| --approve | Approve and add recommended optional config sections |
| --full | Both `--fix` and `--approve` |
| --dry-run | Preview changes without writing `config.toml` |
| --strict | Treat warnings as errors when computing the exit code |
| --translation-review | Compare translations with the source last reviewed |
| --i18n-keys | Compare UI translation keys with the default language |
| --max-warnings N | Exit non-zero when warning count exceeds N |
| -j, --json | Output result as JSON |
| -q, --quiet | Suppress info output and banner; warnings and errors print one `[level] file: message` line each on stderr |
| -h, --help | Show help |

`--fix` recognizes quoted TOML table names, including names containing
brackets, so corrections stay within their intended tables. It also preserves
quotes around keys such as `"base_url"` and `'sitemap'."priority"`.

With `--env`, schema and translation checks use the selected environment’s
languages, draft cascades and locally generated pages.
These checks include generated pages when `--content-dir` points to the
current project's `content/` directory, even through a symlink to the project.
When you check another site's directory, its results exclude pages generated
from the current project's data.

## What It Checks

**Config diagnostics:**

- `base_url` is not set, or has a trailing slash
- A default GitHub Pages or Codeberg Pages deployment uses its standard host without the project path, when the local Git push remote identifies the repository
- `title` is not set, or is still a scaffold placeholder (`Hwaro Site`,
  `My Hwaro Site`, `My Blog`, `My Docs`, …)
- `sitemap.changefreq` has an invalid value
- `sitemap.priority` is out of range (0.0 to 1.0), or not a finite number (`inf`, `nan`)
- Duplicate taxonomy names, or language codes that differ only in case (`en` / `EN`)
- Invalid `search.format`, `markdown.math_engine`, `pwa.cache_strategy` or
  `pwa.display` value
- `[image_processing]` enabled with an empty `widths` list (a silent no-op)
- `default_language` with no matching `[languages.<code>]` block
- `deployment.target` / `[related] taxonomies` referencing something undefined
- `[[menus.*]]` entries whose `parent` names no identifier in the same menu
- `[[versions.list]]` entries whose content path does not exist
- Referenced files and directories that don't exist (`[og] default_image`,
  `[pwa] icons`, `[auto_includes] dirs`, `[[assets.bundles]] files`, …).
  Values that carry their own origin (`https://…`, `//cdn…`, `data:…`) are
  left alone, since doctor can't validate a remote URL.
  - `[og] default_image` and `[pwa] icons` are URL paths, so they must name a
    file the site publishes: one under `static/` (copied to the site root), a
    `content/` file that `[content.files]` publishes, or a file in the last
    build output. A `static/` prefix on `default_image` is reported, because the
    file publishes without it.
    Doctor resolves percent-encoded filename characters and applies `[static]`
    exclusions when looking for a published file.
  - `[auto_includes] dirs` are looked up under `static/`, as the build does.
- SCSS sources the build never compiles (a root `sass/` directory, or entry
  files under `static/` while `[sass]` is off)
- Build output that cannot back a route check (see
  [Build output as evidence](#build-output-as-evidence))

**Template diagnostics:**

- Templates directory not found
- `page.html` missing (an error: pages would render as raw content). A
  `default.html` counts, because the build uses it in place of `page.html`.
- `section.html` missing (a warning: section pages render with `page.html`)
- Template syntax errors, reported by the same Crinja parser the build uses
  (block shortcodes such as `{% alert(type="info") %}…{% end %}`, which the
  build expands before parsing, are not errors; an unknown tag such as a
  misspelled `{% includ %}` is)
- `config.toml` not setting `[templates] autoescape` to `true` or `false` (info; a value that is not a boolean, such as `"false"`, is named, since the build ignores it): templates
  HTML-escape every printed value by default since 1.0, so author HTML
  printed as markup needs `| safe`. Set the key to `true` to confirm, or
  `false` to render as before 1.0 (see
  [Coming from 0.x](/templates/syntax/#coming-from-0x))

**Content diagnostics:**

- Content directory not found (the build would produce no pages)
- Front matter that fails to parse (TOML/YAML)
- Front matter registering a menu name no `[[menus.*]]` declares. A page in
  another language is checked against that language's
  `[[languages.<code>.menus.*]]` when it declares its own menus.
- Front matter `template` (or a section's `page_template` or `[cascade]
  template`) naming a template that does not exist, which the build silently
  replaces with the default
- Pages that violate their section's [front-matter schema](/writing/schema/)
  (`[[content.schema]]`): the same check, over the same published pages, as
  `hwaro build` (`content-schema-violation`, error; the message carries the line)

**Structure diagnostics:**

- Section directories missing `_index.md` (never a taxonomy directory such as
  `content/tags/`: the build generates `/tags/` itself)
- A `content/tags/<dir>/_index.md` that matches no term page, usually because
  `<dir>` is the term's spelling rather than its URL slug, or because only
  drafts, ignored pages or other languages carry the term
  (`taxonomy-term-file-unmatched`; a section that `path` or `[permalinks]`
  moves elsewhere is left alone)

**Translation report** (sites with more than one language):

- A page or section that exists in the default language but has no
  counterpart in another configured language (`translation-missing`)
- A translation with no default-language original (`translation-orphan`)
- Two pages of one language sharing a `translation_key`
  (`translation-key-collision`, warning): the build links only one, a written page
  before a headless or `redirect_to` one, then the first path

Pages are paired exactly as the build pairs `page.translations` (their
`translation_key`, else the same base name without the language suffix, so
`about.md`, `about.en.md` and `about.ko.md` belong together), and only pages a default build publishes
count: a draft or future-dated page neither has nor provides a translation.
A headless (`render = false`, also from a section `[cascade]`) or `redirect_to`
page is never asked for a translation and does not count as one, because the
build leaves it out of `page.translations` and hreflang.
Missing and orphaned translations are `info` level, so `--strict` never fails on a partial translation.
The human report groups them per language with counts:

```
Translations:
  ko: 2 missing · 1 without original
  [info] content/about.md: No 'ko' translation
  [info] content/blog/_index.md: No 'ko' translation
  [info] content/notes.ko.md: 'ko' translation has no 'en' original
```

Each language lists its first 10 issues, then `… and N more (use --json for
all)`. In `--json` every issue is included and carries a `language` field. Silence
either kind with `[doctor] ignore`.

## Check UI translation keys

```bash
hwaro doctor --i18n-keys
hwaro doctor --i18n-keys --strict --json
```

For multilingual sites with an `i18n/` directory, compare each configured language with `i18n/<default_language>.toml`. Doctor reads the same nested tables and arrays as the `t` filter. For example, when `nav.start` exists in English but is missing from Korean, doctor reports the key once and names the English fallback. An empty string counts as a defined key.

A missing key is a warning. If an entire language file is missing, doctor reports every default key as missing. If a file exists but cannot be read or parsed, doctor reports a single file warning and skips that language. If the default file itself cannot be loaded, doctor reports one warning and skips the comparison. Extra keys in other languages are informational. The check leaves translations unchanged and does not inspect template usage.

With `--i18n-keys --json`, schema version 4 includes UI findings in `issues` with `language` and `file`. Key differences include `key`, and missing keys also include `fallback_language`. Add `--translation-review` to include the page review in the same report.

## Review translations after source edits

Run `hwaro doctor --translation-review` to compare published translation pairs using the same pairing rules as the standard checks. The report groups both file paths and the current source fingerprint by language.

1. For `unknown` pairs, check `reason`. `unreviewed` means the marker is missing, `invalid_marker` means its type or format is invalid, and `unsupported_version` means the marker uses another version such as `v2:…`.
2. After reviewing the translation, copy the report’s `reviewed_source` line into `[extra]` in the **translated file’s** front matter. The pair is `current` while the source matches.
3. Changes to the original title, description or Markdown body give the pair `changed` status. Review the translation again and replace the marker. Dates, ordering and LF versus CRLF line endings do not affect the fingerprint.

```toml
[extra]
reviewed_source = "v1:replace_with_the_64_hex_digits_from_the_report"
```

This check works without Git history or filesystem timestamps. It leaves translations and exit codes unchanged. The human report shows counts and lists `changed` and `unknown` pairs. With `--json`, schema version 3 keeps the version 2 fields (`source`, `translation`, `status` and `fingerprint`) under `translation_review` grouped by language. Only `unknown` pairs include `reason`. Omitting both translation flags preserves schema version 1.

## Example Output

```
hwaro: doctor

  config.toml
    [ok]   file present & parseable
    [warn] base_url, title
    [ok]   sitemap (changefreq, priority)
    [ok]   taxonomies (duplicates)
    [ok]   search (format)
    [ok]   languages (default_language resolves)
    [ok]   versions (content paths exist)
    [ok]   markdown / pwa (valid enums)
    [ok]   image processing (widths set)
    [ok]   deployment / related (refs resolve)
    [ok]   menus (parent references)
    [ok]   referenced files & dirs
    [ok]   build output (route evidence)
    [ok]   sass (sources & enablement)

  templates/
    [ok]   required files (page.html, section.html)
    [ok]   template syntax
    [ok]   autoescape choice

  content/
    [ok]   directory present
    [ok]   front matter (TOML/YAML parse)
    [ok]   front matter menus (declared in config)
    [ok]   front matter templates (exist)
    [ok]   front matter schema ([[content.schema]])
    [info] section index files (_index.md)
    [ok]   translations (pages in every language)

Config:
  [warn] config.toml: base_url is not set

Structure:
  [info] content/docs: Section directory missing _index.md: docs/

checked: 0 errors, 1 warning, 1 info

Tip: Use 'hwaro tool validate' for content checks
```

A check whose scan never ran renders as `[--] … (skipped)` rather than as a
passing check, for example `template syntax` when `templates/` is missing.

In a color terminal the check lines use `✓`/`⚠`/`✗`/`ℹ` glyphs under an
`hwaro doctor` heading, and the summary is a severity-colored `✦ checked` outcome
line. A clean run ends with `checked: no issues found — your site looks great`.

## Build Output as Evidence

`[pwa] offline_page` and `[pwa] precache_urls` name published routes or files.
Doctor looks for a file the build publishes from `static/` or `content/`, a
content page that matches the route, or a matching file in the last build's
`[build] output_dir` (`public/` by default).

That tree has to come from `hwaro build`. Since Hwaro 0.19, `hwaro serve`
builds into `.hwaro/serve/` and leaves `output_dir` alone, so in a serve-only
workflow it is either absent or frozen at an old build. Doctor now says so
instead of leaving you to guess:

- **Absent or empty** — reported as `build-output-unusable`, alongside the
  route it could not validate: *"public/ holds no build output — run `hwaro
  build` first"*.
- **`hwaro serve` output** (a leftover `.hwaro-dev` marker) — never used as
  evidence, the same rule `hwaro deploy` applies. `hwaro build` clears the
  marker.
- **Older than your newest source file** — reported as `build-output-stale`
  when a route was accepted from it, because a page you deleted still has its
  `index.html` standing in that tree. The selected environment's override
  file also counts if doctor loaded it.

Both are `info` level and appear only when the tree actually mattered: a site
that references no build-generated path never hears about `public/`.

## Ignoring Known Issues

If doctor reports issues you are aware of and want to suppress, add their rule IDs to the `[doctor]` section in `config.toml`:

```toml
[doctor]
ignore = [
  "title-default",
  "structure-missing-index",
]
```

Use `hwaro doctor --json` to find rule IDs in the output. Ignored issues are completely excluded from both human-readable and JSON output.

> `ignore` only silences **warning** and **info** issues. Error-level rules
> (marked ✗ below) report problems that will fail `hwaro build` anyway, so
> listing one cannot disable the CI gate. Doctor keeps reporting it and warns
> that the entry has no effect.

### Available Rule IDs

Rows marked ✗ are error level and **cannot** be ignored.

| ID | Category | Description |
|----|----------|-------------|
| `config-not-found` | config | Config file not found ✗ |
| `config-parse-error` | config | Failed to parse config ✗ |
| `base-url-missing` | config | base_url is not set |
| `base-url-trailing-slash` | config | base_url has trailing slash |
| `title-default` | config | Title is still a scaffold placeholder |
| `sitemap-changefreq-invalid` | config | Invalid sitemap.changefreq |
| `sitemap-priority-range` | config | sitemap.priority out of range |
| `taxonomy-duplicate` | config | Duplicate taxonomy name |
| `language-duplicate` | config | Duplicate language code |
| `search-format-invalid` | config | Unsupported search.format |
| `default-language-undefined` | config | default_language has no `[languages.<code>]` block |
| `markdown-math-engine-invalid` | config | Unsupported markdown.math_engine |
| `pwa-cache-strategy-invalid` | config | Unsupported pwa.cache_strategy |
| `pwa-display-invalid` | config | Unsupported pwa.display |
| `image-processing-widths-empty` | config | image_processing enabled but widths is empty (silent no-op) |
| `deployment-target-undefined` | config | deployment.target names no `[[deployment.targets]]` |
| `pages-base-url-project-path-missing` | config | Project Pages site is missing the repository path in `base_url` |
| `related-taxonomy-undefined` | config | `[related]` references an undefined taxonomy |
| `menu-parent-undefined` | config | Menu entry's `parent` matches no identifier in that menu |
| `version-path-missing` | config | A `[[versions.list]]` path does not exist under `content/`, or `[content] ignore` hides it |
| `config-path-missing` | config | Referenced file does not exist |
| `config-dir-missing` | config | Referenced directory does not exist |
| `build-output-unusable` | config | `[build] output_dir` could not validate a route (absent, or `hwaro serve` output) |
| `build-output-stale` | config | A route was accepted from build output older than the sources |
| `sass-dir-not-scanned` | config | SCSS files under a root `sass/` directory, which the build never scans |
| `sass-disabled-with-sources` | config | SCSS entry files under `static/` while `[sass]` is off |
| `highlight-lexer-invalid` | config | A grammar file in `[highlight] lexers_dir` is not loaded (unreadable, bad XML or regex, missing `<name>`), loses a name to an earlier file, or has a defect that would only surface while highlighting (an undefined state, an `<include>` cycle, a pattern-less `<token>` rule, a negative `<pop>`, an unknown `<using lexer>`, an invalid `<filename>` glob) |
| `missing-config-*` | config_missing | Missing config section (e.g. `missing-config-pwa`) |
| `template-dir-missing` | template | Templates directory not found ✗ |
| `template-required-missing` | template | `page.html` (or `default.html`) missing ✗ |
| `template-section-missing` | template | `section.html` missing; sections render with `page.html` |
| `template-syntax-error` | template | Template fails to parse ✗ |
| `template-read-error` | template | Failed to read template ✗ |
| `templates-autoescape-unset` | config | `[templates] autoescape` not set to a boolean while `templates/` exists (info) |
| `content-dir-missing` | content | Content directory not found |
| `source-dir-outside-project` | content | `content/` or `static/` is a link that leaves the project or enters `.git/` or `.hwaro/` ✗ |
| `content-frontmatter-invalid` | content | Front matter fails to parse ✗ |
| `content-read-error` | content | Failed to read content file ✗ |
| `menu-undeclared` | content | Front matter menu name not declared in config |
| `content-template-missing` | content | Front matter `template` / `page_template` / `[cascade] template` names a missing template |
| `content-schema-violation` | content | Front matter violates its `[[content.schema]]` ✗ |
| `structure-missing-index` | structure | Section missing _index.md |
| `content-ignore-hides-sections` | structure | A `[content] ignore` pattern hides a section's `_index.md` while the section's pages still build |
| `taxonomy-term-file-unmatched` | structure | A `content/<taxonomy>/<dir>/_index.md` matches no generated term page (`<dir>` is not a term's URL slug, or no published page in its language carries the term), so it publishes as an ordinary section |
| `translation-missing` | i18n | Page or section has no counterpart in a configured language |
| `translation-orphan` | i18n | Translation has no default-language original |
| `translation-key-collision` | i18n | Two pages of one language share a `translation_key`; only one is linked (a written page first, then path order) |
| `i18n-default-unavailable` | i18n_keys | Cannot load the default UI dictionary |
| `i18n-file-unavailable` | i18n_keys | Cannot read or parse a translated UI dictionary |
| `i18n-key-missing` | i18n_keys | A UI key falls back to the default language |
| `i18n-key-extra` | i18n_keys | A UI key has no entry in the default language (info) |

An entry that matches no rule id is reported as having no effect, so a typo
in this list never passes silently.

## JSON Output

```json
{
  "schema_version": 1,
  "issues": [
    {
      "id": "base-url-missing",
      "level": "warning",
      "category": "config",
      "file": "config.toml",
      "message": "base_url is not set"
    }
  ],
  "summary": {
    "errors": 0,
    "warnings": 1,
    "infos": 0,
    "total": 1
  },
  "exit_code": 0
}
```
