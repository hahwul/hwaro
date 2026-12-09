+++
title = "urls"
description = "Preview the URLs a build would publish"
weight = 9
+++

List every URL `hwaro build` would publish, without rendering a template or writing a file. Use it to review URL changes before a deploy, or to compare routes between two commits in CI.

The list comes from the build itself: the command runs the build's read, parse and transform phases, then asks the same code that writes each file what it would write. Drafts, future-dated and expired pages, `slug` / `path`, `[permalinks]`, language prefixes, documentation versions, `[[content.generate]]` pages and output-path collisions are all resolved exactly as in a build, and the warnings a build prints about them (a duplicate output path, a refused alias) appear on stderr.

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
| --diff FILE | Compare the current URL plan with a previous `--json` snapshot |
| --fail-on-removal | Exit non-zero if `--diff` finds a removed URL |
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

## Comparing Routes in CI

```bash
# Check out main beside the pull request, for example with a Git worktree.
hwaro tool urls -i ../base --json > before.json
hwaro tool urls --diff before.json --json --fail-on-removal
```

The report contains `added`, `removed`, and `redirected` lists. A baseline URL now served by an [alias](/writing/pages/) appears under `redirected`. If exactly one new page or section of the same kind has the same source file, the removed entry also names a possible destination under `target`. With `--fail-on-removal`, a nonempty `removed` list exits with code 1 and still emits the report.

Relative baseline paths resolve from the directory where you run the command, before applying `--input`. Use the same environment, publish flags, and site base path on both sides. The comparison covers the routes included in the URL plan.
