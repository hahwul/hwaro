+++
title = "Deploy Configuration"
description = "Configure deployment targets, matchers, and options"
weight = 1
toc = true
+++

Configure deployment targets for the `hwaro deploy` command in `config.toml`.

## Global Options

```toml
[deployment]
target = "prod"
build = false
source_dir = "public"
confirm = false
dry_run = false
max_deletes = 256
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| target | string | — | Default target name to deploy to |
| source_dir | string | "public" | Directory containing the built site (follows `[build] output_dir` when only that is set) |
| build | bool | false | Build once before deploying; individual targets can override this |
| confirm | bool | false | Prompt for confirmation before deploying |
| dry_run | bool | false | Show what would be deployed without making changes |
| force | bool | false | Copy every file even when identical at the destination (same as `--force`); also lifts the empty-source refusal and skips the shell-metacharacter confirmation described below |
| max_deletes | int | 256 | Safety limit on file deletions (any negative value disables the limit) |
| workers | int | 10 | Accepted but not applied (see below) |

The camelCase spellings `dryRun`, `maxDeletes` and `source` (for
`source_dir`) are read as well, as are `URL` and `stripIndexHTML` on a target
and `cacheControl` and `contentType` on a matcher.

`max_deletes` applies to local directory and Git branch targets. Command
targets (`s3://`, `gs://`, `az://`, or an explicit `command`) set deletion
limits through the external tool.

A deploy also refuses outright when the source directory is empty, or when
`include`/`exclude` selected no files while the destination still holds
some. That combination is almost always "the site was never built" and
would otherwise wipe the destination. Pass `--force` to clear a destination
on purpose. When a command target uses `{source}`, a directory tree with no
deployable files is also treated as empty. A command that never interpolates
`{source}` is exempt.

A source directory containing a `.hwaro-dev` marker is refused as well.
That marker means the directory is `hwaro serve` output, with the dev
server's `base_url` (e.g. `http://127.0.0.1:3000`) baked into every link.
Run `hwaro build` and deploy its output instead; there is no override flag
(deleting the marker file by hand is the deliberate escape hatch).

`workers` is accepted for forward compatibility but not applied: the
built-in sync copies serially and command targets manage their own
concurrency. Setting it to anything other than the default 10 prints a
warning.

A target's `build` overrides `[deployment] build`. A build uses the
selected environment and `[build] output_dir` (default `public`). Targets
that request a build share one run. Targets with builds disabled use
`[deployment] source_dir` and its usual fallback. Use `--source DIR` to
publish an existing directory to all selected targets.

In a live `--json` run, a build configuration error is reported against the affected targets. Targets using prebuilt output can still deploy. Results follow the target selection order, including errors for unknown targets. Repeated names appear once.

## Targets

Define one or more deployment targets:

```toml
[[deployment.targets]]
name = "prod"
url = "file:///var/www/mysite"

[[deployment.targets]]
name = "s3"
url = "s3://my-bucket"
# Auto-generates: aws s3 sync {source}/ s3://my-bucket --delete

[[deployment.targets]]
name = "custom"
url = "s3://my-bucket"
command = "aws s3 sync {source}/ {url} --delete --exclude '.git/*'"
# Custom command overrides auto-generation
```

### GitHub Pages and Codeberg Pages branch targets

```toml
[[deployment.targets]]
name = "pages"
type = "github-pages"
remote = "origin"
branch = "gh-pages"
build = true
```

| Key | Default | Description |
|-----|---------|-------------|
| type | — | `github-pages` or `codeberg-pages` |
| remote | "origin" | Configured Git remote with one push URL |
| branch | "gh-pages" for GitHub, "pages" for Codeberg | Existing branch that publishes from its root |

The target publishes
the output tree as a snapshot. It omits symlinks inside the tree, version
control metadata, Hwaro's internal state, and dotenv secrets.
`url`, `path`, `command`, `include`, `exclude`, and `strip_index_html`
are for other target types. Deployment matchers have no effect here.

`--dry-run` shows the destination and planned actions without building
or contacting the remote. With `--json`, this is a `build` operation
when enabled, followed by a `publish` operation. The live deploy
fetches the branch, compares its tree with the output, and enforces
`max_deletes` before committing. `--force` permits an empty source
and still uses a fast-forward push.

`hwaro deploy --check` verifies read access to the configured Git branch,
local destinations, and the required CLI for S3, GCS, or Azure. Builds,
pushes, and uploads happen during a live deploy.
[GitHub Pages setup](/deploy/github-pages/) · [Codeberg Pages setup](/deploy/codeberg-pages/)

### URL and command targets

A command must contain more than whitespace. When deploying by `url` or `path`, supply a nonblank destination. These checks also apply to `--check` and `--dry-run`.

**Auto-generated commands by URL scheme:**

| Scheme | Command | Requires |
|--------|---------|----------|
| `file://` | Built-in directory sync | — |
| `s3://` | `aws s3 sync {source}/ {url} --delete` | AWS CLI |
| `gs://` | `gsutil -m rsync -r -d {source}/ {url}` | Google Cloud SDK |
| `az://` | `az storage blob sync --source {source} --container <container> [--destination <path>]` | Azure CLI |

For `az://container/sub/dir` URLs the path becomes the `--destination` prefix inside the container.

On Windows a `file://` URL takes a drive path: `file:///C:/www/site` (or
`file://C:/www/site`). `path = "C:\\www\\site"` works too.

If a `command` field is set, it always takes priority over auto-generation.

A value that starts with a URL scheme is never treated as a local path, so a
single-slash typo (`s3:/bucket`) fails with an unsupported-scheme error
instead of quietly creating a directory named `s3:`. `include`, `exclude`,
and `strip_index_html` apply to the built-in `file://` sync only; on
command targets they warn, because the external tool receives the whole
source tree.

**Local directory sync and symlinks.** The built-in sync keeps every write
inside the destination. A symlink standing where a file or directory belongs
is replaced with the real thing, and a symlink with no counterpart in the
source is unlinked. Neither case reads or deletes through the link, so
content living outside the destination is never touched. Symlinks inside the
source are followed: a real directory and each alias of it (`latest -> v2`)
are all deployed, except links that leave the project and anything named
`.git`, `.hwaro` or `.env*` behind a link. On a case-insensitive destination, a page that was only
renamed by case (`Docs/Intro.html` to `docs/intro.html`) is updated in place,
not deleted.

**Cloud targets and symlinks.** The provider CLI walks the source itself and
follows its links. When the source holds something the directory sync leaves
out (version control metadata, a link out of the project, `.git`, `.hwaro` or
`.env*` behind a link), Hwaro warns and gives the CLI a temporary copy without
it. An explicit `command` still receives your source directory as it is.

Both `--dry-run` and deploy report an error if an existing file or a broken symlink blocks the destination directory or one of its parents.

**What the sync leaves alone.** At the destination, hidden directories other
than `.well-known/` are never scanned, so nothing in them is deleted, and a
`.git` entry is always kept. A destination that is a `git worktree` or
submodule checkout (the usual gh-pages setup) stays attached to its
repository. On the source side every hidden directory the build wrote is
deployed (`.well-known/`, `.circleci/`, …) except version-control metadata
(`.git/`, `.svn/`, `.hg/`, `.bzr/`). Empty directories are removed only when
the sync's own deletes emptied them; an empty directory it never selected
(say, `uploads/` outside `include`) is kept.

**File ↔ directory swaps.** Turning `strip_index_html` on or off flips each
page between a file `foo` and a directory `foo/` holding `index.html`. When
the entry in the way is stale (everything in it would be deleted anyway), the
sync removes it before copying the new one, and the plan lists it as a
delete. If it holds anything the sync keeps (a hidden directory, a path
outside `include`/`exclude`), the deploy refuses before writing anything.

**Command targets** run through `sh` (`cmd.exe` on Windows). Their output streams as the tool runs,
stderr included. On an interactive terminal the tool can read your input (a
login or confirmation prompt); in pipes, CI, `--quiet` and `--json` runs stdin
is closed. The command also gets `HWARO_DEPLOY_TARGET`, `HWARO_DEPLOY_URL` and
`HWARO_DEPLOY_SOURCE` in its environment. The shell expands these and every
other `$VAR` in the command, not Hwaro (see
[Hooks and Deploy Commands](/features/env-variables/#hooks-and-deploy-commands)).

Placeholder values are single-quoted, which keeps them one inert word where
the placeholder stands on its own (`rsync -a {source}/ host:`). Do not wrap a
placeholder in quotes of your own (`"{source}"`). That undoes the quoting, so
hwaro checks the expanded value for shell metacharacters and asks for
confirmation when it finds any.

A command whose own text contains shell metacharacters (`|`, `;`, `&`, a
backtick or `$`, or `sudo` / `rm -rf`) also warns and asks for confirmation
before it runs, such as `cd {source} && ./publish.sh`. A variable that is set
(`$BUCKET`) does not count. Without a terminal to
answer (CI, pipes), that prompt fails the deploy with a usage error (exit 2).
Move the logic into a script the command calls, or pass `--force` (or set
`force = true`) to skip the check.

On Windows the command runs through `cmd.exe` instead of `sh`. Placeholder
values are double-quoted, since `cmd.exe` has no single quotes, and
`{source}` uses `\` separators. `cmd.exe` still expands `%NAME%` inside
double quotes, so `%` and `^` count as metacharacters there too.

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| build | bool | `[deployment] build` | Build before deploying to this target |
| name | string | — | Target identifier (must be unique; duplicates are warned about and only the first is used) |
| url | string | — | Destination URL (`file://`, `s3://`, `gs://`, `az://`) |
| path | string | — | Alias for `url` when deploying to a local directory (`path = "~/public"`; `~` is expanded) |
| include | string | — | Glob pattern for files to include (see below) |
| exclude | string | — | Glob pattern for files to exclude (see below) |
| strip_index_html | bool | false | Remove `index.html` from URLs |
| command | string | — | Custom command (overrides auto-generation) |

Custom commands support placeholders:

| Placeholder | Description |
|-------------|-------------|
| `{source}` | Source directory (default: `public`) |
| `{url}` | Target URL |
| `{target}` | Target name |

Any other `{name}` token is rejected as a typo before the command runs.
`${NAME}` is left to the shell. `${source}`, `${url}` and `${target}` are
placeholders too, unless a variable of that name is set.

`include` and `exclude` are globs matched against the path relative to the
source directory, e.g. `blog/post/index.html`. A malformed glob causes a
configuration error before the built-in sync writes or deletes files.
`*` does not cross `/`, so
match any depth with `**/`: `exclude = "**/*.map"` drops source maps
everywhere, while `*.map` only matches at the top level. With
`strip_index_html`, a stripped page `blog/post` is also judged by its source
name `blog/post/index.html`. If either spelling is excluded, the deployed page
is never deleted as stale. Only a destination file that opens like HTML is
read as a stripped page, so a hand-placed `CNAME` or a stale `img/logo.png` is
judged by its own name alone, while a dotted slug such as `docs/v1.2` still
gets both readings. A name with an extension must also start with a doctype or
`<html>`, so `logo.svg`, `feed.xml` and hand-placed `about.html` files are
never read as stripped pages.

## Matchers

Configure per-file deployment settings using pattern matchers:

```toml
[[deployment.matchers]]
pattern = "^.+\\.html$"
cache_control = "max-age=0, no-cache"
gzip = true

[[deployment.matchers]]
pattern = "^assets/.+\\.(css|js)$"
cache_control = "max-age=31536000, immutable"
force = true
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| pattern | string | — | Regex matched against the source-relative path and the destination name (they differ under `strip_index_html`) |
| force | bool | false | Always copy matched files, even when identical at the destination |
| cache_control | string | — | `Cache-Control` header for matched files (cloud targets) |
| content_type | string | — | `Content-Type` header for matched files (cloud targets) |
| gzip | bool | — | Upload gzip-compressed with `Content-Encoding: gzip` (cloud), or write a `.gz` sibling (local) |

`force` is honored by every matcher whose pattern matches. For the
metadata keys (`cache_control`, `content_type`, `gzip`), the **first**
matcher in config order that sets any of them and matches the file wins,
and it supplies all three. Matchers are not merged, so put specific
patterns before general ones. An explicit `gzip = false` counts as set, so
it opts a path out of a later, broader gzip matcher:

```toml
[[deployment.matchers]]
pattern = "\\.(png|jpg|woff2)$"
gzip = false

[[deployment.matchers]]
pattern = ".*"
gzip = true
```

### Cloud targets (`s3://`, `gs://`, `az://`)

After the main sync, each matched file is uploaded again with its headers,
using the cloud CLI's own flags:

| Target | Command |
|--------|---------|
| `s3://` | `aws s3 cp FILE s3://… --cache-control … --content-type … --content-encoding gzip` |
| `gs://` | `gsutil -h "Cache-Control:…" -h "Content-Type:…" cp -Z FILE gs://…` |
| `az://` | `az storage blob upload --container-name … --file FILE --name … --overwrite --content-cache-control … --content-type … --content-encoding gzip` |

With `gzip = true`, `gsutil -Z` compresses on its own. For `aws` and `az`,
hwaro compresses the file into a temporary copy with the same name and
uploads that. `--dry-run` lists the planned uploads, and `--dry-run --json`
adds an `upload` op per file with a `headers` object. Matched files are
re-uploaded on every deploy.

`gsutil cp` reads `[`, `]`, `*` and `?` in a file name as wildcards, and
has no way to escape them. On `gs://` targets, a matched file whose path
contains one of them is skipped with a warning (it is still deployed by the
main sync, without the extra headers). If the source directory's own path
contains one of them, the target's metadata uploads are skipped with one
warning.

### Local directory targets (`file://`, `path`)

`gzip = true` writes a precompressed `<file>.gz` next to each matched file,
for nginx `gzip_static` or Caddy `precompressed`. The sync rewrites a missing
or older sibling and regenerates it when the file changes. Even if the compressed file has the same or a newer timestamp,
the sync compares its decompressed contents with the original and repairs any mismatch.
If the source already ships
a `<file>.gz`, that file is deployed unchanged. Siblings are never deleted
as stale while their file is deployed. When a page is removed, its sibling
is deleted with it (even when `include` does not match `*.gz`) and does not
count toward `max_deletes`. Any other `.gz`
file at the destination counts as usual. hwaro keeps no record of the files
it wrote, so this is a heuristic: any `X.gz` deleted together with a
gzip-matched `X` is exempt, even if another tool wrote the pair. A sibling the target's `exclude`
matches is never written. `--dry-run --json` lists each sibling to write as a
`gzip` op whose `source` is the destination file being compressed.

A local copy has no HTTP headers, so `cache_control` and `content_type`
print a warning there. Set those in your web server.

### Custom `command` targets

Matchers are not applied to a target with an explicit `command`; setting
metadata keys prints a warning. Pass headers in the command itself.

## See Also

- [CLI Reference](/start/cli/) — All deploy command-line options
- [Features: Deployment](/features/deployment/) — Quick overview
