+++
title = "urls"
description = "Preview the URLs a build would publish"
weight = 9
toc = true
+++

List every URL `hwaro build` would publish, without rendering a template or writing a file. Use it to review URL changes before a deploy, or to compare routes between two commits in CI.

The command uses the build’s rules for drafts, future-dated and expired
pages, `slug` and `path`, `[permalinks]`, language prefixes, documentation
versions, `[[content.generate]]` pages, and output path conflicts. Warnings
such as duplicate output paths and rejected aliases go to stderr.

```bash
# One URL per line, sorted
hwaro tool urls

# Include drafts, as `hwaro build --drafts` would
hwaro tool urls --drafts

# Another project directory, with an environment override
hwaro tool urls -i ./site -e production

# URLs with their kind and source file
hwaro tool urls --json
```

## What Is Listed

| Kind | URLs |
|------|------|
| `page` | Content pages, including `[[content.generate]]` pages |
| `section` | Section index pages (`_index.md`) |
| `alias` | Redirect stubs written for `aliases`, under the URL of the file written (`/old/index.htm` is listed as itself, not as `/old/`) |
| `pagination` | Pager pages of sections and taxonomy terms (`/posts/page/2/`) |
| `taxonomy` | Taxonomy index pages (`/tags/`) |
| `term` | Taxonomy term pages (`/tags/crystal/`) |
| `feed` | Site, section, language and taxonomy feeds (`/rss.xml`) |
| `reading` | `print.html` for a [single-page reading view](/features/output-formats/) |
| `source` | The copied Markdown (`/posts/hello/index.md`) when `[markdown_source]` mode is `copy`. Repository mode adds no row |

URLs are site-root paths (`/posts/hello/`), spelled as the build links to them (a space in a file name is `%20`): the `base_url` and its subpath are not part of them, so the list is the same for every environment that shares the content.

Files that are not routes of their own are left out: static and page-bundle files, `sitemap.xml`, `robots.txt`, `llms.txt`, the search index, `404.html`, `[outputs]` formats and AMP mirrors. A copied page source is a route and is listed as `source`. `[markdown_source]` mode `repository` writes no file, so it adds no row. `[build] hooks` do not run, so content a `hooks.pre` command generates is only listed once it exists on disk. Like every `hwaro tool` command it makes no network request: pages a `[[content.generate]]` rule builds from a [remote data source](/features/remote-data/) are not listed, with a warning naming the rule.

## Options

| Flag | Description |
|------|-------------|
| -i, --input DIR | Project directory (default: current directory) |
| -e, --env ENV | Environment name (loads `config.<env>.toml`); defaults to `HWARO_ENV` |
| -d, --drafts | Include draft content |
| --include-expired | Include expired content |
| --include-future | Include future-dated content |
| --at TIME | Preview publication at an ISO 8601 timestamp with a time zone |
| --diff FILE | Compare the current URL plan with a previous `--json` snapshot |
| --fail-on-removal | Exit non-zero if `--diff` finds a removed URL |
| --check-redirects | Detect missing redirect targets, chains, and cycles |
| --strict | Treat chain warnings as failures with `--check-redirects` |
| -j, --json | Output result as JSON |
| -h, --help | Show help |

`[build] drafts` in `config.toml` applies as it does to a build.

## Example Output

```
/
/about/
/old-about/
/posts/
/posts/hello-world/
/posts/page/2/
/posts/rss.xml
/rss.xml
/tags/
/tags/crystal/
```

## JSON Output

`source` is the content file behind the URL, relative to the project directory. It is `null` for URLs no authored file owns: taxonomy pages, feeds and `[[content.generate]]` pages.

```json
{
  "count": 3,
  "urls": [
    {"url": "/", "kind": "page", "source": "content/index.md"},
    {"url": "/old-about/", "kind": "alias", "source": "content/about.md"},
    {"url": "/tags/", "kind": "taxonomy", "source": null}
  ]
}
```

## Preview scheduled changes

Use the same clock as `hwaro build --at` to check a scheduled release without rendering the site. Include `Z` or a UTC offset. A page becomes eligible at its `date` and drops out at its `expires` time.

```bash
hwaro tool urls --at 2030-06-15T08:59:59+09:00 --json > before.json
hwaro tool urls --at 2030-06-15T09:00:00+09:00 --diff before.json
```

Add `--fail-on-removal` to catch a disappearing URL in CI. Use `--at` with `--check-redirects` to check destinations at the chosen time. The usual exclusions for build hooks and remote data still apply.

## Comparing Routes in CI

```bash
# Check out main beside the pull request, for example with a Git worktree.
hwaro tool urls -i ../base --json > before.json
hwaro tool urls --diff before.json --json --fail-on-removal
```

The report contains `added`, `removed`, and `redirected` lists. A baseline URL now served by an [alias](/writing/pages/) appears under `redirected`. If exactly one new page or section of the same kind has the same source file, the removed entry also names a possible destination under `target`. With `--fail-on-removal`, a nonempty `removed` list exits with code 1 and still emits the report.

Relative baseline paths resolve from the directory where you run the command, before applying `--input`. Use the same environment, publish flags, and site base path on both sides. The comparison covers the routes included in the URL plan.

## Checking Redirects

```bash
hwaro tool urls --check-redirects
hwaro tool urls --check-redirects --strict --json
```

Check local destinations from `aliases` and `redirect_to`. This covers relative links, `@/` content links, and absolute URLs within the site's origin and deployment path. The check makes no external requests and compares route paths without queries or fragments. It consults build output only for non-HTML assets that the plan omits and discards stale output evidence. The check follows the final writer when several planned URLs share one output file. It also recognizes planned files such as a custom 404 page and only expects a classic search index when the build has entries to index.

- `redirect-target-missing` means a destination is absent from the URL plan, static files, and available build output.
- `redirect-cycle` reports each loop once, including a redirect back to itself.
- `redirect-chain` reports a path that follows multiple redirects with local destinations.

JSON findings name the rule, severity, starting URL, source file when available, and redirect path. Missing destinations and cycles exit with code 1. Add `--strict` to fail CI on chains too.
