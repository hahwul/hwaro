+++
title = "CLI"
description = "Commands for creating, building, and serving your site"
weight = 3
toc = true
+++

Hwaro provides commands for creating, building, and serving your site.

## Global flags

These flags work with every top-level command and control how the CLI
writes to the terminal. They are especially useful for scripts, CI logs,
and AI agents that want clean output.

| Flag / Env var | Description |
|----------------|-------------|
| `-q`, `--quiet` | Suppress informational output and the startup banner. Warnings and errors still appear on stderr. The result a command exists to print (`--help`, listings such as `tool list` / `tool stats` / `tool unused-assets` / `tool urls` / `--list-*`, the version, completion scripts) is still printed on stdout. |
| `NO_COLOR` (env) | When set to any non-empty value, suppresses ANSI color codes from every command's output. Follows the [no-color.org](https://no-color.org) cross-tool convention. |
| `GC_MARKERS` (env) | GC marker-thread count. For `hwaro build` only, Hwaro defaults this to `1`. Export it to override. Other commands keep the garbage collector's stock behavior. |
| `GC_INITIAL_HEAP_SIZE` (env) | Initial GC heap size. For `hwaro build` only, Hwaro defaults this to `40M` and lets the heap grow as needed. Export it to override. Hwaro skips this default when `--memory-limit` / `HWARO_MEMORYLIMIT` is set. |

Colors are also disabled automatically when stdout is not a TTY (for
example when piping to `cat`, redirecting to a file, or running inside
most CI systems). Set `NO_COLOR=1` to force-disable color everywhere;
no extra flag is needed.

```bash
# Silent build for scripts and CI — only warnings/errors surface.
hwaro build --quiet

# Plain ASCII (no ANSI escapes) even when stdout is a TTY.
NO_COLOR=1 hwaro doctor
```

### Error taxonomy

Classified failure paths emit a stable error code plus a matching
process exit code so scripts, CI, and agents can branch reliably
without parsing human messages.

In text mode the error line is prefixed with the code:

```
Error [HWARO_E_USAGE]: missing <path> argument
```

Under `--json` the classified error is emitted as a structured payload
on stdout instead. (`--quiet` only silences info output. Errors keep
the human `Error [CODE]: …` form on stderr, so pair it with `--json`
when you want machine-readable failures.)

`init`, `build`, and `serve` accept combined short flags such as `-qj`.
Argument and option validation errors also use JSON when this flag is present.

```json
{
  "status": "error",
  "error": {
    "code": "HWARO_E_USAGE",
    "category": "usage",
    "message": "missing <path> argument",
    "hint": "Usage: hwaro new <path> [options] — run 'hwaro new --help' for details."
  }
}
```

Unclassified failures keep the legacy `Error: <message>` format and
exit code `1`, so this is a strictly additive contract.

| Code | Category | Exit | Description |
|------|----------|------|-------------|
| `HWARO_E_USAGE` | usage | 2 | Bad/missing flag, missing required argument, unknown command |
| `HWARO_E_CONFIG` | config | 3 | `config.toml` missing, unparseable, or invalid |
| `HWARO_E_TEMPLATE` | template | 4 | Crinja template render error |
| `HWARO_E_CONTENT` | content | 5 | Content file parse error, invalid frontmatter |
| `HWARO_E_IO` | io | 6 | Filesystem access error (missing dir, permission denied), failed deploy command or sync |
| `HWARO_E_NETWORK` | network | 7 | Remote scaffold or remote data fetch failure |
| `HWARO_E_INTERNAL` | internal | 70 | Unrecoverable bug or unexpected state |
| *(unclassified)* | — | 1 | Legacy/generic failure path |
| *(success)* | — | 0 | Command completed normally |

## Commands

### init

Create a new site:

```bash
hwaro init                    # initialize immediately with defaults
hwaro init my-site            # initialize in my-site/
hwaro init --wizard           # interactive wizard (TTY): scaffold, title
hwaro init my-site --wizard   # wizard; directory prompt skipped (path taken from arg)
hwaro init my-site --scaffold blog
hwaro init my-site --scaffold docs
hwaro init my-site --scaffold book
```

After `hwaro init my-site`, run `cd my-site` before running `hwaro build` or `hwaro serve`.

When `init` creates `.gitignore`, it includes the project-local build output directory
from `config.toml`, including when `--force` keeps an existing config. Hwaro resolves
environment variables and their defaults when it creates the ignore rule. An absolute
output path inside the project is written as a project-relative ignore pattern.

**Interactive mode:**

Pass `--wizard` in an interactive terminal to open a guided flow: it asks for
the directory, a scaffold, and the site title, then shows a
summary and asks to confirm before writing anything. When a path argument is
given (`hwaro init my-site --wizard`), the wizard skips the directory prompt
and uses that path directly. If the title contains invalid UTF-8, the wizard
asks for it again before showing the summary. The wizard preserves dollar
signs in the title, including text such as `$SITE_NAME`. For a remote scaffold
or an existing `config.toml` kept by `--force`, the summary shows where the
settings come from and the wizard skips the title prompt.

Without `--wizard`, `hwaro init` initializes immediately with defaults, the
same behaviour scripts and CI already relied on.

Every scaffold follows the reader's OS color scheme automatically (the shared
token system uses CSS `light-dark()` pairs), and the styled scaffolds ship a
header theme switcher that cycles auto → light → dark and remembers the choice
in `localStorage`. To force one scheme permanently instead, add
`:root { color-scheme: dark; }` (or `light`) at the end of `css/style.css`.

You can also use a remote scaffold from a GitHub repository:

```bash
# GitHub shorthand
hwaro init my-site --scaffold github:user/repo
hwaro init my-site --scaffold github:user/repo/docs

# Full URL
hwaro init my-site --scaffold https://github.com/user/repo
hwaro init my-site --scaffold https://github.com/user/repo/tree/main/docs
```

A malformed remote URL exits with `HWARO_E_USAGE` before creating any files.
Hwaro checks the local destination before downloading the scaffold. With `--clean`, it removes existing files only after the download succeeds.

Remote scaffolds fetch `config.toml`, `templates/`, `static/`, `data/`, `i18n/`, `archetypes/`, and content structure from the repository. Pages with TOML, YAML, or JSON front matter keep the metadata and drop the body. Pages without front matter keep their Markdown. A `/tree/<branch>/` URL fetches that branch. Otherwise, the repository's default branch is used. If any file fails to download, init exits with `HWARO_E_NETWORK` before writing files. Set the `GITHUB_TOKEN` environment variable to avoid API rate limits or to fetch from a private repository.

Nested files under `templates/shortcodes/` keep their directory structure.
Percent sequences in repository filenames are preserved, so `logo%20dark.svg` and `logo dark.svg` remain separate files.

A remote scaffold may bring up to 2,000 files and 100 MiB in total, 20 MiB per file, and has 10 minutes to arrive. Past any of these `init` stops before it writes anything; name a subdirectory (`github:owner/repo/path`) to fetch less.

Hwaro resolves the selected ref to a commit and downloads every scaffold file from that commit, even if the branch changes during the download.
If GitHub truncates the recursive file listing, Hwaro walks the selected scaffold directories individually. If a directory listing is still incomplete, initialization stops before writing any files.

If the remote supplies a `config.toml`, its language settings and translation
files are kept. `--include-multilingual` takes effect when Hwaro generates
the config for the remote scaffold, and fills in missing translations.

**Options:**

| Flag | Description |
|------|-------------|
| --scaffold TYPE | Built-in (`simple`, `bare`, `blog`, `docs`, `book`) or remote source (`github:user/repo[/path]`, URL). The last occurrence determines which scaffold is used |
| --wizard | Run the interactive wizard (TTY only) |
| --agents MODE | AGENTS.md content mode: `remote` (lightweight, default) or `local` (full embedded reference) |
| -f, --force | Force creation even if directory is not empty (keeps existing files) |
| --clean | Remove existing files in the target before scaffolding (implies `--force`; refuses the filesystem root, your home directory, Git metadata paths, and targets containing a `.git` entry) |
| --skip-agents-md | Skip creating AGENTS.md file |
| --skip-sample-content | Skip the sample content. The pages the scaffold's navigation links to (homepage, section indexes, About, …) are still created, as front-matter-only stubs |
| --skip-taxonomies | Skip taxonomies configuration and templates |
| --include-multilingual LANGS | Enable multilingual support with two or more language codes (e.g., `en,ko,ja`). An empty list is a usage error. Repeated codes are dropped with a warning |
| --minimal-config | Generate minimal `config.toml` without comments or optional sections (cannot be combined with `--full-config`) |
| --full-config | Generate full `config.toml` with every comment and optional section (maximum discoverability). An existing `config.toml` kept by `--force` is not modified |
| --list-scaffolds | List available built-in scaffolds and exit |
| -q, --quiet | Suppress info output and the banner (errors still go to stderr) |
| -j, --json | Emit machine-readable JSON output: the scaffold list with `--list-scaffolds`, otherwise a `{"status","path","scaffold","files_created"}` result |

Short options can be bundled, for example `hwaro init my-site -fj` for forced
initialization with JSON output.

For paths with invalid UTF-8 bytes, JSON output uses replacement characters for
those bytes. The filesystem path retains its original bytes.

When the target already exists, `--clean` resolves it before removing files
and scaffolds into that same directory. This also applies when the input
path is a symlink or contains `..`. The JSON result's `path` names the
directory used for scaffolding.

If `--clean` cannot finish removing an entry, it reports the failed entry and
the number of top-level entries already removed, then stops before scaffolding.
Fix the reported filesystem error and rerun the command to finish.

`init` refuses to create scaffold files or directories that would resolve outside the target
directory through a symlink, and checks every destination before writing, so a refused run
leaves the target untouched. Existing entries are kept as they are, so `init --force` still
works when, for example, `templates/` links to a shared theme elsewhere and nothing new would
be written through it.

If an existing file blocks a required directory, or a path reserved for a scaffold file
holds a directory or another non-regular entry, initialization reports the conflict before
writing scaffold files.

### new

Create a new content file:

```bash
hwaro new                                     # interactive wizard (TTY): prompts for everything
hwaro new content/about.md
hwaro new content/blog/my-post.md
hwaro new posts/my-post.md -a posts
hwaro new my-post.md --section blog --draft --tags "go,web" --date 2026-03-22
```

Creates a Markdown file with front matter template. Supports **archetypes** for customizable templates.

**Interactive mode:**

Running `hwaro new` without a `<path>` in an interactive terminal opens a guided wizard.
It prompts for the title, description, a **recommended path** (derived from the title and
section), tags, date, draft flag, and archetype, then shows a summary and asks to confirm
before writing. Any flags you already passed pre-fill the matching prompt, so
`hwaro new -t "My Post"` only asks for the rest. Press `Ctrl-D` or answer `n` at the final
prompt to cancel without creating anything.

The wizard never runs in non-interactive contexts (pipes, CI, agents, `--json`, or
`--quiet`), which instead print the classified `HWARO_E_USAGE` error, so scripted callers
stay predictable. Passing a `<path>` skips the wizard. In an interactive terminal, a
matching [content schema](/writing/schema/) can still prompt for missing required fields.
Supply those fields with `--field` to create the page without prompting.

**Options:**

| Flag | Description |
|------|-------------|
| -t, --title TITLE | Content title |
| --date DATE | Content date (default: now, e.g. `2026-03-22`) |
| --draft | Mark as draft |
| --tags TAGS | Comma-separated tags |
| --field KEY=VALUE | Set a field from the matching content schema (repeatable) |
| -s, --section NAME | Section directory (e.g. `blog`, `docs`) |
| -a, --archetype NAME | Archetype to use |
| --bundle | Create a leaf-bundle directory (`foo/index.md`) instead of a single file |
| --no-bundle | Force a single file (`foo.md`); overrides `[content.new].bundle = true` |
| --list-archetypes | List archetypes in the current project and exit |
| -j, --json | Emit machine-readable JSON output (archetypes listing and classified errors) |

`hwaro new` rejects destinations that cannot be resolved within `content/`, including paths through symlinks outside it.

In a multilingual site, a translation suffix is understood: `hwaro new posts/hello.ko.md` titles the page "Hello", and with `--bundle` it creates `posts/hello/index.ko.md`, the translation of the `hello` bundle.

**Archetypes:**

Archetypes are template files in `archetypes/` directory that define default front matter for new content:

- `archetypes/default.md` - Default template for all content
- `archetypes/posts.md` - Used for `hwaro new posts/...`
- `archetypes/tools/develop.md` - Used for `hwaro new tools/develop/...`

Archetype files support placeholders: `{{ title }}`, `{{ date }}`, `{{ draft }}`, `{{ tags }}`, `{{ description }}`

Example archetype (`archetypes/posts.md`):
```
---
title: "{{ title }}"
date: {{ date }}
draft: false
tags: []
---

# {{ title }}
```

Archetype matching priority:
1. Explicit `-a` flag (e.g., `-a posts` uses `archetypes/posts.md`)
2. Path-based matching (e.g., `posts/hello.md` checks `archetypes/posts.md`)
3. Nested paths try parent archetypes (e.g., `tools/dev/x.md` tries `tools/dev.md`, then `tools.md`)
4. Falls back to `archetypes/default.md`
5. Uses built-in template if no archetype found

### build

Build the site to `public/`:

```bash
hwaro build
hwaro build --drafts
hwaro build --minify
hwaro build -i /path/to/my-site
hwaro build -i /path/to/my-site -o ./dist
```

**Options:**

| Flag | Description |
|------|-------------|
| -i, --input DIR | Project directory to build (default: current directory) |
| -o, --output DIR | Output directory (default: public) |
| --base-url URL | Temporarily override `base_url` from `config.toml`. When `base_url` names an unset environment variable with no default (`"${SITE_URL}"`), the build stops with `HWARO_E_CONFIG` unless this flag is passed |
| -e, --env ENV | Environment name (loads `config.<env>.toml` override; also `HWARO_ENV`) |
| -d, --drafts | Include draft content |
| --include-expired | Include expired content |
| --include-future | Include future-dated content |
| --at TIME | Preview publication at an ISO 8601 timestamp with a timezone |
| --minify | Minify output files (see below) |
| --no-parallel | Disable parallel processing |
| --jobs N | Concurrent render workers. Default: auto, derived from the site listing fan-out (see below) |
| --cache | Enable incremental build caching (see below) |
| --explain-cache | Show the first reason each page needs rendering |
| --full | Force a complete rebuild, clearing the cache |
| --skip-highlighting | Disable syntax highlighting |
| --skip-og-image | Skip auto OG image generation |
| --skip-image-processing | Skip image resizing and LQIP generation |
| --skip-cache-busting | Disable cache busting query parameters on CSS/JS resources |
| --stream | Enable streaming build to reduce memory usage |
| --memory-limit SIZE | Memory limit for streaming build (e.g. `2G`, `512M`) |
| -v, --verbose | Show detailed output |
| --profile | Print phase-by-phase and per-template build timing |
| --debug | Print debug information after build |
| -j, --json | Print one JSON summary (`{"status","pages_generated","duration_ms","cache_hits","raw_files_processed","pages_not_published"}`) on stdout instead of the log; implies `--quiet` |

When `--at` is set, the command reports the selected timestamp. The JSON result or ready event adds a `publication_at` field. See [Preview scheduled content](/writing/pages/#preview-scheduled-content) for examples.

**About the output directory:** a full build starts from an empty output
directory, but hwaro only clears a directory it can vouch for: the
conventional `public/` next to the project, `hwaro serve`'s own `.hwaro/serve`,
and any directory hwaro created (or found empty) on an earlier build. Pointing
`-o` at a directory that already holds other files (`-o ~/Documents/site`, a
`dist/` shared with a bundler) keeps those files: the site is written into it
and the build warns that files from an earlier build there may be stale. Empty
the directory once to hand it over. The filesystem root, your home directory,
the project itself and its input directories (`content/`, `templates/`,
`static/`, …) are refused outright.

**About `--stream` / `--memory-limit` (Streaming Build):**

For sites with thousands of pages, loading all rendered HTML into memory at once can cause high memory usage. Streaming build processes pages in batches during the Render phase, releasing rendered HTML after each batch is written to disk.

- `--stream` enables streaming with a default batch size of 500 pages.
- `--memory-limit SIZE` enables streaming and calculates the batch size automatically based on the given limit (heuristic: ~50KB per page). Accepts `G`, `M`, `K` suffixes (e.g. `2G`, `512M`, `256K`).
- You can also set the `HWARO_MEMORYLIMIT` environment variable as a fallback. The CLI flag overrides the env var.

| `--stream` | `--memory-limit` | `HWARO_MEMORYLIMIT` | Result |
|---|---|---|---|
| - | - | - | Normal build |
| yes | - | - | Streaming, batch=500 |
| - | 2G | - | Streaming, batch≈20000 |
| - | - | 1G | Streaming, batch≈10000 |
| yes | 512M | - | Streaming, batch≈5000 |
| - | 2G | 1G | CLI wins (2G) |

The build output is identical. Streaming only affects memory usage during the build.

**About `--minify`:**

The minify flag shrinks generated files while keeping them visually identical to the un-minified output:

- **HTML**: Removes comments (preserves conditional comments, SSI directives, `<!-- more -->`), strips trailing whitespace, collapses intra-tag whitespace (runs between attributes shrink to one space, quoted attribute values stay untouched), and collapses inter-tag whitespace by neighbour classification. If either neighbour is a block-level element the whitespace is stripped entirely (browsers collapse whitespace at the start, end, or between block siblings anyway); only when *both* neighbours are inline is a single space kept so the visible gap of `<a>x</a> <a>y</a>` is preserved. Elements that render nothing (`<script>`, `<style>`, `<noscript>`, `<meta>`, `<link>`, `<base>`, `<source>`, `<track>`) are neither: the space beside one is kept while it separates inline content (a run of them between two words keeps the gap between the words), and is otherwise dropped, as in the run of tags in `<head>`.
- **JSON**: Removes formatting whitespace from raw JSON files and preserves numeric precision.
- **XML**: Removes indentation between child elements while preserving mixed content, processing instructions, and whitespace under `xml:space="preserve"`.

Whitespace-sensitive elements (`<pre>`, `<code>`, `<textarea>`, `<script>`, `<style>`, `<svg>`, `<math>`, `<noscript>`, `<title>`, `<iframe>`) are extracted before any whitespace pass and restored verbatim, so their contents are never touched.
Hwaro matches nested elements through the outer closing tag and ignores closing tags inside quoted attributes, raw text, and CDATA.
Tag-shaped text inside ordinary HTML comments is treated as comment text when locating these elements.

For more aggressive output shrinking (attribute quoting, entity collapsing, etc.) post-process `public/` with a dedicated tool such as `html-minifier-terser` or `minify-html`.

**About `--cache` (Incremental Build):**

When enabled, Hwaro tracks file modification times and content checksums in a `.hwaro_cache.json` file at the project root. On subsequent builds, only files that have changed since the last build are re-rendered. The cache also tracks template, config and `data/` checksums. A change to `config.toml` (or the `--env` override) or to a `data/` file invalidates every entry and rebuilds every page; a template edit rebuilds only the pages whose templates use the edited file (every page when `[build] template_deps = false` or a template uses a dynamic `include`/`extends`).

Use `--full` together with `--cache` to force a clean rebuild while still saving the cache for the next run:

```bash
hwaro build --cache --full
```

**Explain a rebuild**

`hwaro build --cache --explain-cache` lists each page selected for rendering, the first matching reason and totals by reason. You can omit `--cache` when `[build] cache = true`.

Add `--json` for a `cache_explanation` object with `global_reason` (null unless the entire cache was invalidated), `counts` by reason and `pages` sorted by their `path` relative to `content/`. Each entry has a `path` and `reason`. Pages with `render = false` and pages suppressed by an output collision are excluded. A fully cached build returns an empty page list. Omitting `--explain-cache` preserves the usual JSON format.

For `template_changed`, each affected page lists the changed files in its current template dependencies under `changed_templates`, including nested includes. For site-wide `templates_changed`, the list appears once under `cache_explanation`. Paths are project-relative and sorted. Cached builds save one set of template fingerprints per site, even without `--explain-cache`. The list is omitted when the previous cache lacks these fingerprints or the change cannot be attributed to a loaded template.

Common reasons include `no_entry` for a new file, `source_changed` for an edit, `template_changed` for a template dependency and `relations_changed` for a related page. Missing and resized outputs report `output_missing` and `output_size_changed`. A different output path or set of sibling formats can trigger `output_path_changed` even when the byte counts match. If the cache is empty, malformed or contains conflicting source records, Hwaro rebuilds from scratch. The global `config_changed` reason covers the combined configuration, data and rendering options checksum.

See [Incremental Build](/features/incremental-build/) for details.

**About `--jobs` (render concurrency):**

By default Hwaro picks the number of concurrent render workers from your site's **listing fan-out**, the number of page objects a single page render materializes from a site-wide collection. `--jobs N` overrides that. It never changes the generated output, only how many pages render at once.

Fan-out is what caps useful parallelism, not the core count. Every `{% for p in site.pages %}` or `{% for p in section.pages %}` iteration allocates one object per item, and past a small worker count the garbage collector's global allocation lock serializes that work while extra workers add only contention. So the automatic count is:

| Items materialized per page render | Workers |
|---|---|
| 500 or more (e.g. a `page` template listing every page on a large site) | 1 |
| 100–499 | 2 |
| Under 100 (most sites) | up to 4 |

A homepage that lists every page does not count against this. The estimate is the mean across rendered pages, so one expensive listing page among thousands of cheap ones leaves the site on the fast path.

```bash
hwaro build --jobs 4   # override the automatic count
```

When building into a fresh output tree, automatic mode starts with up to two workers creating page directories and writing their main files at once. It allows a third writer when writes are consistently fast and returns to two if delays persist. Other workers can keep rendering templates. An explicit `--jobs N` skips this separate write limit. `--jobs` has no effect together with `--no-parallel`.

**About `-i, --input`:**

When specified, Hwaro changes its working directory to the given path before building. This lets you build a site located in another directory without `cd`-ing into it first.

- All site sources (`config.toml`, `content/`, `templates/`, `static/`) are read from the input directory.
- **Without `-o`:** The default output directory `public/` is created inside the input directory (i.e., the site's own `public/` folder). This is the natural behavior: `hwaro build -i ../my-site` produces `../my-site/public/`.
- **With `-o`:** The output path is resolved relative to **your current directory** (not the input directory), so `hwaro build -i ../my-site -o ./dist` writes output to `./dist` in your shell's CWD.
- If `-i` is omitted, behavior is unchanged and the current directory is used.

### serve

Start a development server with live reload (enabled by default). Like `hwaro build`, it needs a `config.toml` in the project directory: without one it exits with the config error (code 3) and creates nothing.

```bash
hwaro serve
hwaro serve --port 8080
hwaro serve --open
hwaro serve --access-log
hwaro serve --no-live-reload
hwaro serve -i /path/to/my-site
hwaro serve -i /path/to/my-site -p 8080
```

> **Serve output is a dev artifact. Never deploy it.** `hwaro serve` builds into its own directory, `.hwaro/serve/`, and leaves the configured `output_dir` (`public/` by default) completely untouched, so a serve session can never overwrite a deployable build. The pages under `.hwaro/serve/` carry the dev server's `base_url` (e.g. `http://127.0.0.1:3000`) in every link, and the directory is stamped with a `.hwaro-dev` marker that `hwaro deploy` refuses. Run `hwaro build` to produce a deployable site. `.hwaro/` keeps itself out of version control: hwaro writes a self-ignoring `.hwaro/.gitignore` when it creates the directory, and `hwaro init` also scaffolds a project `.gitignore` covering the output dir, `.hwaro/`, and `.hwaro_cache.json`.

**Options:**

| Flag | Description |
|------|-------------|
| -i, --input DIR | Project directory to serve (default: current directory) |
| -b, --bind HOST | Bind address (default: 127.0.0.1). IPv6 literals are supported and appear bracketed in every generated URL (`-b ::1` → `http://[::1]:3000`) |
| -p, --port PORT | Port number (default: 3000) |
| --base-url URL | Temporarily override `base_url` from `config.toml`. If the URL carries a path, the dev server mounts the site under that prefix (see below) |
| -e, --env ENV | Environment name (loads `config.<env>.toml` override; also `HWARO_ENV`) |
| --minify | Serve minified output |
| --jobs N | Concurrent render workers. Default: auto, derived from the site listing fan-out |
| --open | Open browser after starting |
| --no-open | Do not open a browser (the default; overrides an earlier `--open`) |
| -d, --drafts | Include draft content |
| --include-expired | Include expired content |
| --include-future | Include future-dated content |
| --at TIME | Preview publication at an ISO 8601 timestamp with a timezone |
| -v, --verbose | Show detailed output |
| --debug | Print debug information after each rebuild |
| --access-log | Show HTTP access logs on stdout (stderr with `--json`). Each line records the original request path, including queries |
| --no-error-overlay | Disable in-browser error overlay (default: enabled) |
| --no-live-reload | Disable browser live reload on file changes (default: enabled) |
| --allow-host HOST | Also answer requests whose `Host` is this name (repeatable; `*.example.dev` matches a suffix, `*` turns the Host check off). Merged with `[serve] allowed_hosts`. |
| --header "NAME: VALUE" | Add custom response header (repeatable). Merged with `[serve.headers]` from `config.toml` (CLI wins). Only affects `hwaro serve`. |
| --cache | Enable build caching (skip unchanged files); kept in `.hwaro/serve_cache.json`, separate from `hwaro build --cache` |
| --stream | Enable streaming build to reduce memory usage |
| --memory-limit SIZE | Memory limit for streaming build (e.g. `2G`, `512M`) |
| --fast-start | Render homepage + latest N pages first, then background-render the rest |
| --fast-start-count N | Number of recent pages to render up front with `--fast-start` (default: 20) |
| --skip-cache-busting | Disable cache busting query parameters on CSS/JS resources |
| --skip-og-image | Skip auto OG image generation |
| --skip-image-processing | Skip image resizing and LQIP generation |
| --profile | Print phase-by-phase and per-template build timing |
| --fast | Fast dev mode: skip OG image generation and image processing (same as `--skip-og-image --skip-image-processing`; `[serve] fast = true` sets it by default) |
| -j, --json | Print the ready event as one JSON line (`{"event":"ready","url",…,"pid"}`) instead of `hwaro serve: ready url=… pid=…`; implies `--quiet` |

When `--at` is set, the command reports the selected timestamp. The JSON result or ready event adds a `publication_at` field. See [Preview scheduled content](/writing/pages/#preview-scheduled-content) for examples.

> **Fast dev server on large sites:** Set `[og.auto_image] lazy_generate = true` in `config.toml` to skip bulk OG generation during `hwaro serve`. Images are created on first request instead. See the [Faster Dev Server section](/features/og-images/#faster-dev-server) for the full explanation and recommended workflow with `--fast-start`.

The server watches for file changes and rebuilds automatically. It uses **smart rebuild strategies** based on what changed:

| Change Type | Strategy | Description |
|-------------|----------|-------------|
| `config.toml` (or the `--env` override), `data/`, `i18n/` | Full rebuild | Rebuilds entire site |
| New or deleted files | Full rebuild | Rebuilds entire site |
| `content/` only | Incremental | Rebuilds only affected content pages |
| `templates/` only | Template re-render | Re-renders the pages whose templates use an edited file, with existing content |
| `content/` + `templates/` | Incremental + re-render | Rebuilds the edited pages, then re-renders as above |
| `static/` only | Static copy | Copies only changed static files |

A save that also touches `static/` alongside `templates/` or `content/` still takes the template re-render or incremental path above, not a full rebuild. See [Serve mode](/features/incremental-build/#serve-mode) for the exact rules.

The watcher groups rapid saves into a single batch and rebuilds from the final file state. A temporary file created and deleted within the same batch does not trigger a rebuild.

On Linux, saving a file in a watched directory can trigger an early scan. The server still checks for changes every 500 ms when notifications are unavailable or missed. The watcher normally waits 300 ms before checking that the files have settled. On Linux, when a single save notification and the scan agree that only one existing Markdown page changed, the watcher can recheck after 75 ms. Empty pages, failed reads and further changes in the same batch use the full 300 ms wait.

The watcher skips `.git`, `.obsidian`, `.idea` and `.vscode` directories during scans. It still watches files under `static/.well-known/`. If `static/` is a symlink, switching it to a different directory of the project refreshes files even when their sizes and modification times match. A `content/` or `static/` that leads outside the project stops the build.

Changes to `[build] drafts`, `cache`, and `parallel` take effect on the next rebuild, with explicit CLI flags still taking precedence. Changes to `[serve]` settings such as `allowed_hosts`, `headers`, and `fast` require a server restart.

With `hwaro serve --cache`, Hwaro saves the cache after the rebuild finishes writing its outputs, including HTML stats when enabled. With `--fast-start`, this includes the background render. If the process stops partway through these writes, the next cached startup rebuilds the site.

If the startup build fails, the server can keep showing output from a previous session while you fix the error. The first successful rebuild uses the normal startup cleanup rules, so deleted pages from that session are removed.

When a published `static/` symlink changes to a target the build skips, the server rebuilds to remove its previous output.

On rebuild, the server replaces a served static file after copying the new contents. A download already reading the previous file continues with those bytes.

**About live reload:**

Live reload is **enabled by default**. The server injects a small WebSocket client script into every HTML response, and after each successful rebuild, connected browsers automatically refresh the page, so no manual reload is needed. The injector recognizes `.html` and `.htm` extensions in any case, including when the request URL percent-encodes the extension. The client uses exponential backoff (1s to 30s) for reconnection. It checks the revision of the displayed page on every connection. A tab refreshes if a successful build finished after the page was sent and before the first connection, or if the tab missed a build or server restart while disconnected.

When a save changes **only stylesheets** (a `.css` file under `static/`, a Sass source, or a CSS asset-bundle source), the browser can swap the affected `<link rel="stylesheet">` tags in place to preserve scroll position and page state. It matches plain static CSS by path and refreshes every same-origin stylesheet for Sass and bundle output. If a changed path has no matching link, the browser reloads the page so dependencies loaded through `@import` also refresh. Other changes in the same save, such as HTML, JS, images, or a new bundle filename, trigger a full reload. Build errors show an overlay.

Under a subpath preview, `/myblog/css/main.css` and `/css/main.css` point to the same stylesheet. A link such as `/theme/css/main.css` points to a separate stylesheet.

Pass `--no-live-reload` to disable this behaviour (useful for testing production-like delivery locally).

When `-i` is specified, the server operates as if you had `cd`-ed into the given directory, watching and serving from that project root.

**Subpath preview (`--base-url` with a path):**

```bash
hwaro serve --base-url http://localhost:3000/myblog/
```

Hwaro builds links with the `/myblog/` prefix and serves the site under the
same path. This lets you preview a GitHub Pages or GitLab Pages project site
under its deployment path.

- `/` redirects to `/myblog/`.
- A percent-encoded prefix such as `/docs%2Bteam/` keeps its spelling in generated links, redirects, and the ready URL.
- Unprefixed requests still resolve, so hand-typed asset paths keep working.
- Live reload, the file watcher, and the WebSocket endpoint all work under the prefix.

**Request handling:**

- The server answers `GET`, `HEAD`, and `OPTIONS`. Any other method returns `405 Method Not Allowed` with an `Allow: GET, HEAD, OPTIONS` header before any directory or mount-point redirects.
- Up to 128 connections are served at once. A further one is refused (`503 Service Unavailable`), so a client that holds connections open cannot use up the file descriptors a rebuild needs.
- Malformed request paths (for example a percent-encoded NUL byte) return `400 Bad Request`.
- `HEAD` returns exactly the same headers as the matching `GET`, including the `Content-Length` of the live-reload-injected HTML, with no body.
- By default, responses use `Cache-Control: no-store`, and static files are sent without timestamp-based validators so quick saves can be seen immediately. Setting a custom `Cache-Control` header restores timestamp-based revalidation for static files.
- Text responses (`.txt`, `.json`, `.xml`, `.js`, `.css`, `.svg`, …) always carry `; charset=utf-8`, regardless of file size.
- Directory redirects emit a percent-encoded `Location` (`/my%20page/`, `/%ED%95%9C%EA%B8%80/`). Paths containing a backslash or an encoded separator (`%2F`, `%5C`) are not served, matching static-host behaviour.
- Paths are case-sensitive even on macOS and Windows: `/About/` is a 404 when the page lives at `/about/`, as it is on a case-sensitive static host.

**Security model of `hwaro serve`:**

- The server listens on `127.0.0.1` only unless you pass `-b`. `-b 0.0.0.0` (or a LAN address) exposes everything the build produced, including drafts when `--drafts` is on, to that network; there is no authentication.
- To stop a web page you visit from reading your site through DNS rebinding, the server answers only requests whose `Host` is an IP literal, `localhost`/`*.localhost`, this machine's hostname, the bind address, the `--base-url` host, or a name passed with `--allow-host` (or `[serve] allowed_hosts`). Anything else gets `403`. Behind a tunnel, Codespaces-style port forwarding or a reverse proxy, add that hostname; `--allow-host '*'` turns the check off.
- Cross-origin reads are refused (CORS only for loopback origins), and the live-reload WebSocket accepts only loopback or same-host origins. The server has no endpoint that changes state.

**Custom response headers (`--header` / `[serve.headers]`):**

Use this to reproduce headers that your production reverse-proxy, CDN, or static hosting sets (security headers, `Cache-Control`, custom CORS, etc.) so you can test locally before deploying the static output.

```toml
[serve.headers]
X-Frame-Options = "SAMEORIGIN"
X-Content-Type-Options = "nosniff"
Referrer-Policy = "strict-origin-when-cross-origin"
# Cache-Control = "public, max-age=3600"
```

```bash
hwaro serve --header "X-Custom: foo" --header "Cache-Control: no-store"
```

- CLI `--header` values win over the same header in `config.toml`. Header names are case-insensitive, and the last CLI value for a repeated header wins.
- Headers are injected on **every** dev-server response (HTML, assets, 404s, redirects, live-reload injected pages, CORS preflight (`OPTIONS`) responses).
- This feature only affects `hwaro serve`. The files the build writes to disk are untouched.

### deploy

Deploy the site to configured targets. Set `build = true` in
`[deployment]` or on a target to build and publish in one command.
[Deployment configuration](/deploy/config/)

```bash
hwaro deploy [target ...]
hwaro deploy --target prod
hwaro deploy --dry-run
hwaro deploy --check
```

**Options:**

| Flag | Description |
|------|-------------|
| -s, --source DIR | Source directory to deploy (default: deployment.source_dir or public) |
| -t, --target NAME | Deploy target name (repeatable; equivalent to a positional target) |
| --dry-run | Show planned changes without contacting remotes |
| --check | Check settings, CLI dependencies, and Git branch access without building or publishing |
| --confirm | Ask for confirmation before deploying |
| --force | Force upload/copy (ignore file comparisons), and allow clearing a destination from an empty source |
| --max-deletes N | Maximum number of deletes (default: deployment.max_deletes or 256, -1 disables) |
| --list-targets | List configured deployment targets and exit |
| -j, --json | Emit machine-readable JSON output (plan with `--dry-run`, per-target summary otherwise, target list with `--list-targets`) |
| -e, --env NAME | Config environment to load (also `HWARO_ENV`) |
| -q, --quiet | Suppress human log output |

**Safety rules.** `deploy` refuses rather than destroying a destination it
cannot reconcile:

- An empty source directory (or one where `include`/`exclude` selected
  nothing) aborts instead of deleting the destination. Run `hwaro build`
  first, or pass `--force` to clear it deliberately. A `command` target that
  never interpolates `{source}` is exempt, since it does not read the
  source at all.
- `--max-deletes` caps the delete pass (256 by default; any negative value
  disables it). It applies to the built-in directory sync and Git branch targets.
  Command targets set deletion limits through their external tools.
- Symlinks at the destination are never written or deleted *through*. A link
  standing where a file or directory belongs is replaced; a stale one is
  unlinked without touching what it points at.
- The directory sync follows source symlinks that resolve within the project
  or source directory. Git branch targets skip links inside the source tree.
  Both accept a `public/` symlink to an external output directory.
- `--json` is non-interactive: combining it with `--confirm` fails instead of
  writing a prompt into the JSON document.
- A command whose template contains shell metacharacters (`|`, `;`, `&`,
  `` ` ``, `$`, `sudo`, `rm -rf`) asks for confirmation first; `--force` skips
  that prompt. The template you wrote is what gets checked: `{source}`/`{url}`
  values are single-quoted, so a path like `r&d/` does not trigger it. A
  placeholder you wrap in quotes yourself (`"{source}"`) loses that
  protection, and then its expanded value is checked too.
- `--dry-run` writes nothing: a missing destination directory is not created.

### doctor

Diagnose config, template, and structure issues (top-level shortcut):

```bash
hwaro doctor               # Diagnose config, template, and structure issues
hwaro doctor --fix         # Normalize config values (base_url trailing slash, sitemap priority…)
hwaro doctor --approve     # Add recommended config sections to config.toml
hwaro doctor --full        # Both (equivalent to --fix --approve)
hwaro doctor --fix --dry-run  # Preview the config.toml changes without writing
hwaro doctor -e production    # Check config.toml merged with config.production.toml
hwaro doctor --translation-review  # Compare translations with the source last reviewed
hwaro doctor -c site/content  # Check a non-default content directory
```

**Exit codes.** `doctor` returns a classified exit code based on the most
severe issue reported, so CI pipelines can gate on it directly:

| Outcome | Exit |
|---|---|
| No issues, warnings only, or info-level findings | `0` |
| Config errors (missing/broken `config.toml`) | `3` (`HWARO_E_CONFIG`) |
| Template errors (missing `page.html`, unclosed tags) | `4` (`HWARO_E_TEMPLATE`) |
| Content errors (malformed front matter, unreadable file) | `5` (`HWARO_E_CONTENT`) |
| Other error-level issues | `1` |

Warnings (empty `base_url`, trailing slash, duplicate taxonomy names, etc.)
are advisory and do not change the exit code unless you pass `--strict` or
`--max-warnings N`.

For content validation, use `hwaro tool validate`. See [doctor](/start/tools/doctor/) for details.

### tool

Utility tools for content management:

```bash
# Content tools
hwaro tool list all             # List all content files
hwaro tool list drafts          # List draft files
hwaro tool convert to-yaml      # Convert frontmatter to YAML
hwaro tool convert to-toml      # Convert frontmatter to TOML
hwaro tool convert to-json      # Convert frontmatter to JSON
hwaro tool check-links          # Check for dead external links
hwaro tool stats                # Show content statistics
hwaro tool validate             # Validate content frontmatter and markup
hwaro tool unused-assets        # Find unreferenced static files
hwaro tool urls                 # Preview the URLs a build would publish

# Site tools
hwaro tool platform netlify       # Generate Netlify config
hwaro tool platform vercel        # Generate Vercel config
hwaro tool platform cloudflare    # Generate Cloudflare Pages config
hwaro tool platform github-pages  # Generate GitHub Pages deploy workflow
hwaro tool platform gitlab-ci     # Generate GitLab CI config
hwaro tool platform codeberg-pages # Generate Codeberg Pages (Forgejo Actions) workflow
hwaro tool import hugo /path      # Import from Hugo
hwaro tool import jekyll /path    # Import from Jekyll
hwaro tool export hugo            # Export to Hugo format
hwaro tool export jekyll          # Export to Jekyll format
hwaro tool agents-md --write      # Write AGENTS.md to file

# JSON output
hwaro tool list all --json
hwaro tool convert to-yaml --json
hwaro tool stats --json
hwaro tool validate --json
hwaro tool unused-assets --json
hwaro tool urls --json
hwaro tool check-links --json
hwaro tool import jekyll /path --json
hwaro tool export hugo --json

# Preview destructive/bulk operations without writing
hwaro tool convert to-yaml --dry-run
hwaro tool import jekyll /path --dry-run
hwaro tool export hugo --dry-run
```

The `list` and `convert` commands accept only the positional arguments shown in
their usage. `check-links`, `stats`, `validate`, `unused-assets`, and `urls` accept no
positional arguments. Extra positional arguments, including arguments after
`--`, are rejected with a usage error; use the documented flags for additional
paths and options.

`tool platform` and `tool agents-md` print a generated file rather than a
report and do not accept `--json`; every other `tool` subcommand does.

**Subcommands:**

| Category | Subcommand | Description |
|----------|------------|-------------|
| Content | [list](/start/tools/list/) | List content files by status (all, drafts, published) |
| Content | [convert](/start/tools/convert/) | Convert frontmatter between TOML, YAML, and JSON formats |
| Content | [check-links](/start/tools/check-links/) | Check for dead links in content files |
| Content | [stats](/start/tools/stats/) | Show content statistics |
| Content | [validate](/start/tools/validate/) | Validate content frontmatter and markup |
| Content | [unused-assets](/start/tools/unused-assets/) | Find unreferenced static files |
| Content | [urls](/start/tools/urls/) | Preview the URLs a build would publish |
| Content | [explain-template](/start/tools/explain-template/) | Show which template a page uses and why |
| Content | [graph](/start/tools/graph/) | List body links and pages with no incoming links |
| Site | [platform](/start/tools/platform/) | Generate platform config and CI/CD workflow files |
| Site | [import](/start/tools/import/) | Import content from WordPress, Jekyll, Hugo, Notion, Obsidian, Hexo, Astro, or Eleventy |
| Site | [export](/start/tools/export/) | Export content to Hugo or Jekyll |
| Site | [agents-md](/start/tools/agents-md/) | Generate or update AGENTS.md file |

**Common Options:**

| Flag | Description |
|------|-------------|
| -c, --content-dir DIR | Limit to specific content directory |
| -j, --json | Output result as JSON |
| -h, --help | Show help |

See [Tools & Completion](/start/tools/) for detailed usage.

`import` follows file symlinks within the site directory you pass it and skips
(and counts as skipped) those resolving outside it, or to `.git/`, `.hwaro/`,
or a dotenv file.
`export` and `convert` follow links within the project and skip links outside
it. `agents-md --write` writes through an `AGENTS.md`
symlink that resolves inside the project (such as `AGENTS.md -> CLAUDE.md`) and
refuses one that resolves outside it.
`tool platform` applies the same rule to output files. Relative targets are
resolved from the directory holding the link, even when the output path
reaches that directory through another symlink.

### completion

Generate shell completion scripts:

```bash
hwaro completion bash    # Bash completion script
hwaro completion zsh     # Zsh completion script
hwaro completion fish    # Fish completion script
```

**Installation:**

```bash
# Bash (add to ~/.bashrc)
eval "$(hwaro completion bash)"

# Zsh (add to ~/.zshrc after compinit)
eval "$(hwaro completion zsh)"

# Fish (add to ~/.config/fish/config.fish)
hwaro completion fish | source
```

See [Tools & Completion](/start/tools/) for detailed installation instructions.

## Examples

```bash
# Development workflow
hwaro serve --drafts --verbose

# Development with HTTP access log
hwaro serve --access-log

# Development without live reload (production-like serving)
hwaro serve --no-live-reload

# Production build
hwaro build

# Custom output directory
hwaro build -o dist

# Preview on specific port
hwaro serve -p 8000 --open

# Build a site in another directory
hwaro build -i ~/projects/my-blog

# Build a remote project and output to current directory
hwaro build -i ~/projects/my-blog -o ./output

# Incremental build (skip unchanged files)
hwaro build --cache

# Force full rebuild and repopulate cache
hwaro build --cache --full

# Streaming build for large sites
hwaro build --stream
hwaro build --memory-limit 512M

# Streaming build with env var
HWARO_MEMORYLIMIT=1G hwaro build

# Serve a site from another directory
hwaro serve -i ~/projects/my-blog --open
```

## Global Options

| Flag | Description |
|------|-------------|
| -h, --help | Show help (`hwaro <command> --help` for one command) |
| -v, -V, --version | Print the version and exit (same as `hwaro version`) |

## See Also

- [Configuration](/start/config/) — Config options that CLI flags override
- [Build Hooks](/features/build-hooks/) — Pre/post build commands
- [Tools & Completion](/start/tools/) — Utility subcommands
