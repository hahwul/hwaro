+++
title = "Front Matter Schema"
description = "Declare the front matter each section requires, with types, enums, bounds and defaults"
weight = 6
toc = true
+++

Define a front matter schema in `config.toml` for the sections you want
to check. A missing required field or a value that violates the schema
fails the build. To also catch misspelled field names, set `strict = true`.
Errors include the file and line number.

## Declaring a Schema

```toml
[[content.schema]]
sections = ["posts", "docs/**"]   # section-path globs; "" is the root
strict = false                    # true: unknown top-level keys are errors

[content.schema.fields.author]
type = "string"
required = true

[content.schema.fields.status]
type = "string"
enum = ["draft", "review", "final"]
default = "draft"

[content.schema.fields."extra.rating"]
type = "int"
min = 1
max = 5
```

### Schema keys

| Key | Type | Description |
|-----|------|-------------|
| sections | string or array | Section path globs. A page's section is its directory under `content/` (`posts/hello.md` → `posts`, a bundle `posts/hello/index.md` → `posts`, `about.md` → `""`). `"docs/**"` matches `docs` and everything below it; `"**"` matches every page |
| strict | bool | When true, a top-level key that is neither a [known front-matter field](/writing/pages/), a configured taxonomy name (`genres = [...]`) nor declared in `fields` is an error. Keys under `[extra]` are always allowed |
| fields | table | One `[content.schema.fields.<name>]` table per field |

### Field keys

| Key | Description |
|-----|-------------|
| type | Required. `string`, `int`, `float`, `bool`, `date`, `array` or `table` |
| required | `true`: the field must be present |
| enum | Allowed values (string, int and float fields) |
| min / max | Bounds: the value for `int`/`float`, the length for `string`/`array` |
| default | Applied when the field is missing, before templates run |
| references | `"data.authors"` on the `authors` field checks each author ID against local data |

## Author references

To catch misspelled author IDs, add this field to a schema:

```toml
[content.schema.fields.authors]
type = "array"
references = "data.authors"
```

With `alice` in `data/authors.yml`, `authors = [" Alice "]` passes and `authors = ["alcie"]` reports the unknown ID. The check trims whitespace and ignores case, like [site.authors](/templates/data-model/#site-authors). It also checks inherited IDs and any schema default used on a page.

A nonempty list needs a local mapping, such as `data/authors.json`, `data/authors.toml`, `data/authors.yml` or a directory of files like `data/authors/alice.json`. A remote source keyed `authors` is a config error with this rule. Omit `references` to keep author data optional.

With `references`, `min` and `max` count the author IDs in `page.authors` after normalization. In the page's own author list and schema defaults, integers become string IDs and repeated IDs count once. For schema defaults and `hwaro new --field`, use only strings or integers. Quote date-like IDs such as `"2026-01-01"` to keep them as strings. Add `required = true` and `min = 1` to require at least one nonblank ID.

## Matching

A page is checked against the **first** schema (in config order) whose `sections` match its section, the same "first match wins" rule as `[permalinks]`. A page that matches no schema is not checked. Only regular pages are checked, not section `_index.md` files, and only pages the build publishes: a draft is checked when you build with `--drafts`.

Validation runs after front matter and [cascade](/writing/sections/#cascade) are applied, so a value a parent section cascades counts as present.

## Field Names

- `extra.<key>` names a key in `page.extra`. Only one level nests: `extra.author.name` is not allowed. Quote the dotted name in the table header: `[content.schema.fields."extra.rating"]`.
- A name without `extra.` names a known front-matter field (`description`, `weight`, `tags`, …) when there is one; its `type` must then be that field's own type (`weight` is `int`, `tags` is `array`, `draft` is `bool`, `date` is `date`), or the config is rejected. Otherwise it names the `extra` key of that name: Hwaro stores an unknown top-level key such as `author = "x"` in `page.extra`, so `fields.author` matches both `author = "x"` and `[extra] author = "x"`.

## Types

| Type | Accepts |
|------|---------|
| string | A string |
| int | An integer. `4.0` is **not** an int |
| float | A floating-point number. `4` is **not** a float; write `4.0` |
| bool | `true` / `false`. An explicit `false` is a value: it meets `required` and keeps a default out |
| date | What the `date` field accepts: a TOML/YAML datetime, or a string such as `2024-01-15`, `2024-01-15 10:00:00` or RFC 3339 |
| array | A list |
| table | A table / mapping |

## Defaults

When a field is missing, its `default` is set on the page before rendering, so templates see it: `{{ page.extra.status }}` for an extra key, or the typed property (`{{ page.description }}`) for a known field. Defaults can fill extra keys and these known fields: `description`, `image`, `template`, `render`, `toc`, `insert_anchor_links`, `in_sitemap`, `in_search_index`, `unlisted`, `weight`, `series`, `series_weight`, `tags`, `authors`, `updated`. Fields such as `slug`, `path` and `date` are resolved while the page is parsed, so a default on them is a config error. `draft` can't take a default either: what publishes is decided by front matter and [`[cascade]`](/writing/sections/#cascade), which `doctor` and `tool list` read too.

A default must satisfy its own field (type, enum, bounds). A field with a default is never reported missing. A taxonomy field is found wherever the page gives its terms: a top-level key or the Zola-style `[taxonomies]` table (the page's own or a cascaded one). An authored `[taxonomies]` array takes precedence for configured custom taxonomies and categories when both forms appear. An `extra.` field still checks metadata. A bare custom taxonomy's default array supplies publishable terms when the field is missing.

## Errors

Every violation across every page is collected, then the build fails once (`HWARO_E_CONTENT`, exit 5) with the list sorted by file:

```
Error [HWARO_E_CONTENT]: 4 front-matter schema violations:
  content/posts/a.md: field "author": required but missing
  content/posts/a.md:3: field "status": "bogus" is not one of "draft", "review", "final"
  content/posts/a.md:4: field "autor": unknown front-matter key — did you mean "author"?
  content/posts/b.md:6: field "extra.rating": 9 is greater than the maximum 5
```

The line is the key's line in the front matter; a missing field names the file only. Under `strict`, an unknown key gets a "did you mean" against the known and declared fields.

A malformed schema (unknown `type`, an `enum` the type can't carry, `min` greater than `max`, an unknown key in a field table, a default of the wrong type) is a config error (`HWARO_E_CONFIG`, exit 3).

In `hwaro serve`, a violation shows in the browser error overlay like other content errors; saving the fixed file rebuilds and clears it.

## Create a page with `hwaro new`

When `HWARO_ENV` is set, `hwaro new` loads the same configuration override as `hwaro build`.

`hwaro new` checks the new page against the first matching schema, including when it creates a leaf bundle or a draft. It uses the front matter produced by the archetype and flags, honours section cascades, and writes schema defaults for fields that still have no value. Optional `description` and `tags` placeholders are treated as missing when their inputs are omitted, across TOML, YAML, and JSON archetypes.

In an interactive terminal, the command asks for missing required fields and offers a picker for enums. Press Ctrl-D to cancel. In scripts or with `--json` or `--quiet`, supply any missing fields with repeatable `--field KEY=VALUE` options. The command reports missing or invalid values before writing the file.

```bash
hwaro new posts/hello --field author="Mina Kim" --field status=review --field extra.rating=4
```

Use the field name as declared, including `extra.` when present. Use `true` or `false` for booleans, plain text for strings and dates, and JSON for arrays and tables (for example, `--field 'tags=["release","docs"]'` for a declared `tags` field). An explicit `--field` value overrides the same field supplied by the archetype. For `categories` and configured taxonomies, an explicit array field also overrides any existing entry for that taxonomy under `[taxonomies]` in the archetype.

When `hwaro new` writes schema fields into TOML or YAML front matter, it preserves date-only values, local date-times, and explicit offsets from the archetype.

## Doctor and Validate

[`hwaro doctor`](/start/tools/doctor/) and [`hwaro tool validate`](/start/tools/validate/) run the same check over the pages a default build publishes and report the same violations as `content-schema-violation` errors. `tool validate` reads the `config.toml` next to the content directory (`-c site/content` → `site/config.toml`), and only when it declares `[[content.schema]]`. `tool validate --json` also lists the defaults each page takes:

```json
{
  "findings": [
    {
      "file": "content/posts/a.md",
      "line": 3,
      "rule": "content-schema-violation",
      "severity": "error",
      "message": "line 3: field \"status\": \"bogus\" is not one of \"draft\", \"review\", \"final\""
    }
  ],
  "defaults": {
    "content/posts/b.md": { "status": "draft" }
  }
}
```

## See Also

- [Pages](/writing/pages/) — the known front-matter fields
- [Sections](/writing/sections/) — `[cascade]`
- [Configuration](/start/config/)
