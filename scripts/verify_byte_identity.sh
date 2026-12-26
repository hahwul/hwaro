#!/usr/bin/env bash
#
# Byte-identity gate for behavior-preserving refactors.
#
# Runs the SAME inputs through two hwaro binaries and `diff -r`s everything
# they produce: scaffold init trees, built sites (plain / --minify / --cache),
# the docs site, a generated benchmark corpus, every importer, convert/export,
# and the text surfaces (`--help`, `--json` reports, doctor, validate, new).
# Optional tiers exercise `serve` incremental rebuilds and `deploy`.
#
# Usage:
#   scripts/verify_byte_identity.sh BASE_BIN CAND_BIN [options]
#
#   --serve        also run the serve tier (incremental rebuild snapshots)
#   --deploy       also run the deploy tier (file:// target)
#   --quick        scaffolds: default config only (skips --minimal/--full/multilingual)
#   --count N      benchmark corpus size (default 300)
#   --keep         keep the work directory on success (always kept on failure)
#   --work DIR     use DIR as the work directory instead of mktemp
#   --tiers LIST   run only these tiers (comma-separated subset of
#                  scaffolds,docs,bench,import,convert,text,serve,deploy)
#
# Typical:
#   just baseline                      # builds ../hwaro-baseline/bin/hwaro from main
#   shards build
#   scripts/verify_byte_identity.sh ../hwaro-baseline/bin/hwaro bin/hwaro
#
# A self-diff (`BASE BASE`) proves the corpus itself is deterministic; anything
# that differs there is volatile output and belongs in `normalize_tree`, not in
# a refactor's diff.
set -euo pipefail

BASE_BIN=""
CAND_BIN=""
RUN_SERVE=0
RUN_DEPLOY=0
QUICK=0
COUNT=300
KEEP=0
WORK=""
TIERS="scaffolds,docs,bench,import,convert,text"

while [ $# -gt 0 ]; do
  case "$1" in
    --serve) RUN_SERVE=1 ;;
    --deploy) RUN_DEPLOY=1 ;;
    --quick) QUICK=1 ;;
    --count) COUNT="$2"; shift ;;
    --keep) KEEP=1 ;;
    --work) WORK="$2"; shift ;;
    --tiers) TIERS="$2"; shift ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *)
      if [ -z "$BASE_BIN" ]; then BASE_BIN="$1"
      elif [ -z "$CAND_BIN" ]; then CAND_BIN="$1"
      else echo "unexpected argument: $1" >&2; exit 2; fi ;;
  esac
  shift
done

if [ -z "$BASE_BIN" ] || [ -z "$CAND_BIN" ]; then
  echo "usage: $0 BASE_BIN CAND_BIN [--serve] [--deploy] [--quick] [--count N] [--keep]" >&2
  exit 2
fi

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BASE_BIN="$(cd "$(dirname "$BASE_BIN")" && pwd)/$(basename "$BASE_BIN")"
CAND_BIN="$(cd "$(dirname "$CAND_BIN")" && pwd)/$(basename "$CAND_BIN")"
[ -x "$BASE_BIN" ] || { echo "not executable: $BASE_BIN" >&2; exit 2; }
[ -x "$CAND_BIN" ] || { echo "not executable: $CAND_BIN" >&2; exit 2; }

[ "$RUN_SERVE" = 1 ] && TIERS="$TIERS,serve"
[ "$RUN_DEPLOY" = 1 ] && TIERS="$TIERS,deploy"
tier_on() { case ",$TIERS," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }

if [ -z "$WORK" ]; then
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/hwaro-identity.XXXXXX")"
else
  mkdir -p "$WORK"
fi
# Canonical (symlink-resolved, no doubled slashes) so paths hwaro prints —
# which may be realpath'd, e.g. /private/var vs /var on macOS — match.
WORK="$(cd "$WORK" && pwd -P)"
WORK_LOGICAL="$(cd "$WORK" && pwd -L)"

export NO_COLOR=1

FAILURES=0
PASSED=0
TOTAL=0

log()  { printf '%s\n' "$*"; }
step() { printf '\n▸ %s\n' "$*"; }

# Volatile bytes that legitimately differ between two runs of the SAME binary.
# Keep this list tiny and explicit: every entry is a place where hwaro embeds
# wall-clock time or process state into its output.
normalize_tree() {
  local dir="$1"
  [ -d "$dir" ] || return 0
  # Feed build timestamps: RSS <lastBuildDate>, Atom feed-level <updated> on
  # the line right after <feed ...> / <title> header, JSON Feed has none.
  find "$dir" -type f \( -name '*.xml' -o -name '*.atom' -o -name '*.rss' \) -print0 2>/dev/null |
    xargs -0 -r perl -pi -e 's{<lastBuildDate>[^<]*</lastBuildDate>}{<lastBuildDate>T</lastBuildDate>}g' 2>/dev/null || true
  # Build bookkeeping written into the input tree (.hwaro/owned_outputs, the
  # build cache) records absolute paths, which differ only by our .base/.cand
  # copy suffix.
  find "$dir" \( -path '*/.hwaro/*' -o -name '.hwaro_cache.json' \) -type f -print0 2>/dev/null |
    xargs -0 -r perl -pi -e 's/\.(base|cand)(?=\/|\b)/.X/g' 2>/dev/null || true
  # The build cache records source mtimes (which `cp -R` rewrites per copy)
  # and lists entries in render-completion order. A native trial against
  # main also has one intentional engine revision in the cache key. Check
  # invalidation separately in spec/functional/markdown_backend_spec.cr.
  find "$dir" -name '.hwaro_cache.json' -type f -print0 2>/dev/null |
    xargs -0 -r -n 1 python3 -c '
import json, os, sys
p = sys.argv[1]
d = json.load(open(p))
for e in d.get("entries", []):
    e["mtime"] = "T"
if os.environ.get("HWARO_MARKDOWN_ENGINE") == "native":
    for e in [d.get("metadata", {})] + d.get("entries", []):
        if "config_hash" in e:
            e["config_hash"] = e["config_hash"].replace("-markdown:native-1", "", 1)
d["entries"] = sorted(d.get("entries", []), key=lambda e: e.get("path", ""))
json.dump(d, open(p, "w"), sort_keys=True, indent=1)
' 2>/dev/null || true
  # Image variant stamps lead with the source mtime and are appended in
  # resize-completion order; canonicalise them the same way.
  find "$dir" -path '*/.hwaro/image_variants.log' -type f -print0 2>/dev/null |
    xargs -0 -r -n 1 perl -i -e 'print sort map { s/","\d+:/","T:/r } <>' 2>/dev/null || true
}

# Normalise the few things that legitimately differ between two runs of the
# SAME binary in captured text output: duration tokens (`1.2s`, `340ms`,
# `3 seconds` — not version strings or dates: the token must not follow a
# word/dot character), the serve log's leading wall-clock stamp, pids, the
# work-dir path, and our own .base/.cand copy suffix INSIDE work-dir paths.
# Everything else, including dates printed by `tool list`, is compared.
normalize_text() {
  NORM_WORK="$WORK" NORM_WORK2="$WORK_LOGICAL" NORM_BASE="$BASE_BIN" NORM_CAND="$CAND_BIN" perl -pe '
    s/(?<![\w.])\d+(\.\d+)?(ms|s)\b/T/g;
    s/(?<![\w.])\d+(\.\d+)? (ms|seconds)\b/T/g;
    s/^(\S{1,3} )\d{2}:\d{2}:\d{2}(?= )/$1HH:MM:SS/;
    s/"(duration|elapsed|time|took|build_time|duration_ms|elapsed_ms|pid)"\s*:\s*[0-9.]+/"$1": T/g;
    s/pid=\d+/pid=P/g;
    s/\Q$ENV{NORM_WORK}\E/WORK/g;
    s/\Q$ENV{NORM_WORK2}\E/WORK/g;
    s/\Q$ENV{NORM_BASE}\E/BIN/g;
    s/\Q$ENV{NORM_CAND}\E/BIN/g;
    s/(WORK\/[^\s"]*?)\.(base|cand)(?=\/|\b)/$1.X/g;
  '
}

# compare NAME LEFT RIGHT — diff -r two trees (or files) after normalising.
compare() {
  local name="$1" left="$2" right="$3"
  TOTAL=$((TOTAL + 1))
  normalize_tree "$left"
  normalize_tree "$right"
  if diff -r "$left" "$right" > "$WORK/diff.$TOTAL.txt" 2>&1; then
    PASSED=$((PASSED + 1))
    log "  ✓ $name"
    rm -f "$WORK/diff.$TOTAL.txt"
  else
    FAILURES=$((FAILURES + 1))
    log "  ✗ $name  (see $WORK/diff.$TOTAL.txt)"
    head -n 20 "$WORK/diff.$TOTAL.txt" | sed 's/^/      /'
  fi
}

# run_both LABEL DIR_BASE DIR_CAND -- ARGS...
# Runs each binary from its own copy of a directory, capturing normalised
# stdout+stderr+exit code into LABEL.out beside it. Exit status is never fatal:
# the two runs are compared, whatever they did.
run_both() {
  local label="$1" dir_base="$2" dir_cand="$3"; shift 3
  [ "$1" = "--" ] && shift
  ( cd "$dir_base" && { "$BASE_BIN" "$@" 2>&1; echo "exit=$?"; } | normalize_text > "$dir_base.$label.out" ) || true
  ( cd "$dir_cand" && { "$CAND_BIN" "$@" 2>&1; echo "exit=$?"; } | normalize_text > "$dir_cand.$label.out" ) || true
}

# Same as run_both but both binaries run in the SAME directory (read-only commands).
run_both_here() {
  local label="$1" dir="$2"; shift 2
  [ "$1" = "--" ] && shift
  ( cd "$dir" && { "$BASE_BIN" "$@" 2>&1; echo "exit=$?"; } | normalize_text > "$WORK/text/$label.base" ) || true
  ( cd "$dir" && { "$CAND_BIN" "$@" 2>&1; echo "exit=$?"; } | normalize_text > "$WORK/text/$label.cand" ) || true
  compare "$label" "$WORK/text/$label.base" "$WORK/text/$label.cand"
}

copy_tree() { rm -rf "$2"; cp -R "$1" "$2"; }

# build_compare NAME SRC_DIR -- BUILD_ARGS...
# Copies SRC_DIR per binary, builds with the given args into out/, then diffs
# both the output and the (possibly cache-mutated) input tree.
build_compare() {
  local name="$1" src="$2"; shift 2
  [ "$1" = "--" ] && shift
  local b="$WORK/build/$name.base" c="$WORK/build/$name.cand"
  copy_tree "$src" "$b"
  copy_tree "$src" "$c"
  run_both build "$b" "$c" -- build -q -o out "$@"
  compare "build:$name" "$b" "$c"
  compare "build:$name (stdout)" "$b.build.out" "$c.build.out"
}

mkdir -p "$WORK/init" "$WORK/build" "$WORK/text" "$WORK/import"

log "work dir: $WORK"
log "base:     $BASE_BIN"
log "cand:     $CAND_BIN"

# ---------------------------------------------------------------- scaffolds
SCAFFOLDS="simple bare blog docs book"
if tier_on scaffolds; then
step "scaffold init + build"
if [ "$QUICK" = 1 ]; then
  CONFIG_MODES="default"
  LANG_MODES="mono"
else
  CONFIG_MODES="default minimal full"
  LANG_MODES="mono multi"
fi
for s in $SCAFFOLDS; do
  for cm in $CONFIG_MODES; do
    for lm in $LANG_MODES; do
      key="$s-$cm-$lm"
      args="--scaffold $s --agents local --force"
      case "$cm" in
        minimal) args="$args --minimal-config" ;;
        full) args="$args --full-config" ;;
      esac
      [ "$lm" = multi ] && args="$args --include-multilingual en,ko"
      mkdir -p "$WORK/init/$key.base" "$WORK/init/$key.cand"
      # shellcheck disable=SC2086
      ( cd "$WORK/init" && { "$BASE_BIN" init -q $args "$key.base" 2>&1; echo "exit=$?"; } | normalize_text > "$key.base.init.out" ) || true
      # shellcheck disable=SC2086
      ( cd "$WORK/init" && { "$CAND_BIN" init -q $args "$key.cand" 2>&1; echo "exit=$?"; } | normalize_text > "$key.cand.init.out" ) || true
      compare "init:$key" "$WORK/init/$key.base" "$WORK/init/$key.cand"
      compare "init:$key (stdout)" "$WORK/init/$key.base.init.out" "$WORK/init/$key.cand.init.out"
      # Build from the BASE init tree so build diffs are not polluted by init diffs.
      build_compare "$key" "$WORK/init/$key.base" --
      build_compare "$key-minify" "$WORK/init/$key.base" -- --minify
    done
  done
done
fi
# Later tiers reuse the default-mode inits; make sure they exist even when
# the scaffold tier was skipped.
for s in $SCAFFOLDS; do
  d="$WORK/init/$s-default-mono.base"
  [ -d "$d" ] || { mkdir -p "$d"; ( cd "$WORK/init" && "$BASE_BIN" init -q --scaffold "$s" --agents local --force "$s-default-mono.base" >/dev/null 2>&1 ) || true; }
done

# --------------------------------------------------------------------- docs
if tier_on docs; then
step "docs site"
build_compare "docs" "$REPO/docs" --
build_compare "docs-minify" "$REPO/docs" -- --minify
fi

# ------------------------------------------------------------ bench corpus
if tier_on bench; then
step "benchmark corpus (count=$COUNT)"
if ( cd "$REPO" && crystal run scripts/benchmark_run.cr -- --generate-only --force --count "$COUNT" --dir "$WORK/bench" > "$WORK/bench.gen.log" 2>&1 ); then
  build_compare "bench" "$WORK/bench" --
  build_compare "bench-minify" "$WORK/bench" -- --minify
  # Warm cache: build twice with --cache from the same copy; the second run
  # exercises the incremental/fingerprint paths.
  b="$WORK/build/bench-cache.base"; c="$WORK/build/bench-cache.cand"
  copy_tree "$WORK/bench" "$b"; copy_tree "$WORK/bench" "$c"
  run_both build1 "$b" "$c" -- build -q -o out --cache
  # compare normalizes mtimes to "T" in place. Only normalize snapshots:
  # the warm build must read the original integer timestamps and output bytes.
  copy_tree "$b" "$b.cold"; copy_tree "$c" "$c.cold"
  compare "build:bench-cache cold" "$b.cold" "$c.cold"
  run_both build2 "$b" "$c" -- build -q -o out --cache
  if grep -qF "Cache: corrupt cache file" "$b.build2.out" "$c.build2.out"; then
    log "  ! benchmark warm build rejected the cold build's cache"
    FAILURES=$((FAILURES + 1))
  fi
  compare "build:bench-cache warm" "$b" "$c"
  compare "build:bench-cache (stdout)" "$b.build2.out" "$c.build2.out"
else
  log "  ! benchmark corpus generation failed (see $WORK/bench.gen.log) — tier skipped"
  FAILURES=$((FAILURES + 1))
fi
fi

# ---------------------------------------------------------------- importers
if tier_on import; then
step "importers"
IMP="$WORK/import/src"
mkdir -p "$IMP"

mkdir -p "$IMP/wordpress"
cat > "$IMP/wordpress/export.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:wp="http://wordpress.org/export/1.2/" xmlns:dc="http://purl.org/dc/elements/1.1/">
<channel>
<title>WP Site</title>
<item>
<title>Hello &amp; Welcome</title>
<link>https://example.com/2024/01/02/hello/</link>
<dc:creator><![CDATA[admin]]></dc:creator>
<wp:post_name><![CDATA[hello]]></wp:post_name>
<wp:post_date><![CDATA[2024-01-02 10:00:00]]></wp:post_date>
<wp:post_type><![CDATA[post]]></wp:post_type>
<wp:status><![CDATA[publish]]></wp:status>
<category domain="category" nicename="news"><![CDATA[News]]></category>
<category domain="post_tag" nicename="intro"><![CDATA[Intro]]></category>
<content:encoded><![CDATA[<p>First <strong>post</strong> with a <a href="https://example.com/x">link</a>.</p>
<ul><li>one</li><li>two</li></ul>
<pre><code class="language-crystal">puts "hi"</code></pre>]]></content:encoded>
</item>
<item>
<title>About</title>
<wp:post_name><![CDATA[about]]></wp:post_name>
<wp:post_date><![CDATA[2024-01-03 10:00:00]]></wp:post_date>
<wp:post_type><![CDATA[page]]></wp:post_type>
<wp:status><![CDATA[publish]]></wp:status>
<content:encoded><![CDATA[<h2>About us</h2><p>Text.</p>]]></content:encoded>
</item>
</channel>
</rss>
EOF

mkdir -p "$IMP/jekyll/_posts/tech" "$IMP/jekyll/_drafts"
cat > "$IMP/jekyll/_config.yml" <<'EOF'
title: Jekyll Site
permalink: /:categories/:year/:month/:day/:title/
EOF
cat > "$IMP/jekyll/_posts/2024-01-02-hello.md" <<'EOF'
---
title: "Hello: World"
date: 2024-01-02 10:00:00 +0900
categories: [news, intro]
tags:
  - a
  - b
excerpt: Short summary
---
Body with {% highlight ruby %}puts 1{% endhighlight %} and {{ site.url }}/x.
EOF
cat > "$IMP/jekyll/_posts/tech/2024-02-03-second.markdown" <<'EOF'
---
layout: post
title: Second
published: true
---
Second body.
EOF
cat > "$IMP/jekyll/_drafts/draft.md" <<'EOF'
---
title: Draft
---
Draft body.
EOF
cat > "$IMP/jekyll/about.md" <<'EOF'
---
title: About
permalink: /about/
---
About body.
EOF

mkdir -p "$IMP/hugo/content/posts/bundle" "$IMP/hugo/static/img"
cat > "$IMP/hugo/config.toml" <<'EOF'
baseURL = "https://example.com/"
title = "Hugo Site"
EOF
cat > "$IMP/hugo/content/_index.md" <<'EOF'
+++
title = "Home"
+++
Welcome.
EOF
cat > "$IMP/hugo/content/posts/first.md" <<'EOF'
+++
title = "First"
date = 2024-01-02T10:00:00+09:00
tags = ["a", "b"]
draft = false
[params]
extra = "x"
+++
Body {{< youtube abc >}} and {{% note %}}n{{% /note %}}.
EOF
cat > "$IMP/hugo/content/posts/bundle/index.md" <<'EOF'
---
title: Bundle
date: 2024-03-04
---
![pic](pic.png)
EOF
printf 'PNG' > "$IMP/hugo/content/posts/bundle/pic.png"

mkdir -p "$IMP/notion/Export/Parent 0123456789abcdef0123456789abcdef"
cat > "$IMP/notion/Export/Parent 0123456789abcdef0123456789abcdef.md" <<'EOF'
# Parent

Created: January 2, 2024 10:00 AM
Tags: a, b

Intro text with a [child](Parent%200123456789abcdef0123456789abcdef/Child%20fedcba9876543210fedcba9876543210.md).
EOF
cat > "$IMP/notion/Export/Parent 0123456789abcdef0123456789abcdef/Child fedcba9876543210fedcba9876543210.md" <<'EOF'
# Child

Child body.
EOF

mkdir -p "$IMP/obsidian/notes" "$IMP/obsidian/attachments"
cat > "$IMP/obsidian/Home.md" <<'EOF'
---
title: Home
aliases: [Start]
tags: [a, b]
---
Link to [[Second Note]] and [[notes/Third|third]] and ![[pic.png]]. #inline-tag
EOF
cat > "$IMP/obsidian/Second Note.md" <<'EOF'
Second body with [[Home]] backlink.
EOF
cat > "$IMP/obsidian/notes/Third.md" <<'EOF'
Third body.
EOF
printf 'PNG' > "$IMP/obsidian/attachments/pic.png"

mkdir -p "$IMP/hexo/source/_posts" "$IMP/hexo/source/_drafts"
cat > "$IMP/hexo/_config.yml" <<'EOF'
title: Hexo Site
EOF
cat > "$IMP/hexo/source/_posts/2024-01-02-hello.md" <<'EOF'
---
title: Hello
date: 2024-01-02 10:00:00
tags: [a, b]
categories:
  - news
---
Intro
<!-- more -->
Body {% asset_img pic.png %} and {% codeblock lang:ruby %}puts 1{% endcodeblock %}.
EOF
cat > "$IMP/hexo/source/_drafts/draft.md" <<'EOF'
---
title: Draft
---
Draft body.
EOF

mkdir -p "$IMP/astro/src/content/blog/bundle" "$IMP/astro/public/images"
cat > "$IMP/astro/src/content/config.ts" <<'EOF'
export const collections = {};
EOF
cat > "$IMP/astro/src/content/blog/first.md" <<'EOF'
---
title: First
pubDate: 2024-01-02
tags: ["a", "b"]
draft: false
---
Body ![img](/images/pic.png).
EOF
cat > "$IMP/astro/src/content/blog/second.mdx" <<'EOF'
---
title: Second
pubDate: 2024-02-03
---
import X from "./X.astro";

<X />
Body.
EOF
cat > "$IMP/astro/src/content/blog/bundle/index.md" <<'EOF'
---
title: Bundle
pubDate: 2024-03-04
---
![pic](./pic.png)
EOF
printf 'PNG' > "$IMP/astro/src/content/blog/bundle/pic.png"
printf 'PNG' > "$IMP/astro/public/images/pic.png"

mkdir -p "$IMP/eleventy/posts" "$IMP/eleventy/_includes"
cat > "$IMP/eleventy/.eleventy.js" <<'EOF'
module.exports = function(cfg) {};
EOF
cat > "$IMP/eleventy/index.md" <<'EOF'
---
title: Home
layout: base.njk
---
Home body.
EOF
cat > "$IMP/eleventy/posts/posts.json" <<'EOF'
{ "tags": ["posts"], "layout": "post.njk" }
EOF
cat > "$IMP/eleventy/posts/first.md" <<'EOF'
---
title: First
date: 2024-01-02
tags: [a]
---
Body {{ page.url }} and {% include "x.njk" %}.
EOF
cat > "$IMP/eleventy/posts/index.md" <<'EOF'
---
title: Posts index
---
Listing.
EOF
cat > "$IMP/eleventy/about.md" <<'EOF'
---
title: About
permalink: /about/
---
About body.
EOF

for fmt in wordpress jekyll hugo notion obsidian hexo astro eleventy; do
  src="$IMP/$fmt"
  [ "$fmt" = wordpress ] && src="$IMP/wordpress/export.xml"
  b="$WORK/import/$fmt.base"; c="$WORK/import/$fmt.cand"
  mkdir -p "$b" "$c"
  ( cd "$b" && { "$BASE_BIN" tool import "$fmt" "$src" -o content --drafts -v 2>&1; echo "exit=$?"; } | normalize_text > "$b.out" ) || true
  ( cd "$c" && { "$CAND_BIN" tool import "$fmt" "$src" -o content --drafts -v 2>&1; echo "exit=$?"; } | normalize_text > "$c.out" ) || true
  compare "import:$fmt" "$b" "$c"
  compare "import:$fmt (stdout)" "$b.out" "$c.out"
done
fi

# ------------------------------------------------------- convert / export
if tier_on convert; then
step "convert + export (blog scaffold content)"
BLOG="$WORK/init/blog-default-mono.base"
for target in to-yaml to-json to-toml; do
  b="$WORK/build/convert-$target.base"; c="$WORK/build/convert-$target.cand"
  copy_tree "$BLOG" "$b"; copy_tree "$BLOG" "$c"
  run_both convert "$b" "$c" -- tool convert "$target"
  compare "convert:$target" "$b" "$c"
  compare "convert:$target (stdout)" "$b.convert.out" "$c.convert.out"
done
for target in hugo jekyll; do
  b="$WORK/build/export-$target.base"; c="$WORK/build/export-$target.cand"
  copy_tree "$BLOG" "$b"; copy_tree "$BLOG" "$c"
  run_both export "$b" "$c" -- tool export "$target" -o export --drafts -v
  compare "export:$target" "$b" "$c"
  compare "export:$target (stdout)" "$b.export.out" "$c.export.out"
done
fi

# ------------------------------------------------------------ text surfaces
if tier_on text; then
step "text surfaces (--help, --json reports, doctor, validate, new)"
run_both_here "help:root" "$WORK" -- --help
run_both_here "help:version" "$WORK" -- version
for cmd in init build serve new deploy doctor tool completion; do
  run_both_here "help:$cmd" "$WORK" -- "$cmd" --help
done
for sub in convert list check-links platform import export stats validate unused-assets agents-md urls; do
  run_both_here "help:tool-$sub" "$WORK" -- tool "$sub" --help
done
for shell in bash zsh fish; do
  run_both_here "completion:$shell" "$WORK" -- completion "$shell"
done
run_both_here "init:list-scaffolds" "$WORK" -- init --list-scaffolds
run_both_here "init:list-scaffolds-json" "$WORK" -- init --list-scaffolds --json

# Read-only reports on each scaffold (same directory for both binaries).
for s in $SCAFFOLDS; do
  d="$WORK/init/$s-default-mono.base"
  [ -d "$d" ] || continue
  run_both_here "doctor:$s" "$d" -- doctor
  run_both_here "doctor-json:$s" "$d" -- doctor --json
  run_both_here "list:$s" "$d" -- tool list all --sort path
  run_both_here "list-json:$s" "$d" -- tool list all --json
  run_both_here "stats:$s" "$d" -- tool stats
  run_both_here "stats-json:$s" "$d" -- tool stats --json
  run_both_here "validate:$s" "$d" -- tool validate
  run_both_here "validate-json:$s" "$d" -- tool validate --json
  run_both_here "unused-assets:$s" "$d" -- tool unused-assets
  run_both_here "urls:$s" "$d" -- tool urls
  run_both_here "urls-json:$s" "$d" -- tool urls --json
  run_both_here "check-links:$s (no build output)" "$d" -- tool check-links --internal-only
  built="$WORK/build/checklinks-$s"
  copy_tree "$d" "$built"
  ( cd "$built" && "$BASE_BIN" build -q >/dev/null 2>&1 ) || true
  run_both_here "check-links:$s (built)" "$built" -- tool check-links --internal-only
  run_both_here "deploy-list:$s" "$d" -- deploy --list-targets
done

# Mutating commands on per-binary copies.
for s in blog docs; do
  d="$WORK/init/$s-default-mono.base"
  [ -d "$d" ] || continue
  b="$WORK/build/new-$s.base"; c="$WORK/build/new-$s.cand"
  copy_tree "$d" "$b"; copy_tree "$d" "$c"
  run_both new "$b" "$c" -- new posts/identity-check.md --title "Identity Check" --tags a,b
  compare "new:$s" "$b" "$c"
  compare "new:$s (stdout)" "$b.new.out" "$c.new.out"
  b="$WORK/build/doctor-fix-$s.base"; c="$WORK/build/doctor-fix-$s.cand"
  copy_tree "$d" "$b"; copy_tree "$d" "$c"
  run_both fixdry "$b" "$c" -- doctor --full --dry-run
  run_both fix "$b" "$c" -- doctor --full
  compare "doctor-fix:$s" "$b" "$c"
  compare "doctor-fix:$s (stdout)" "$b.fix.out" "$c.fix.out"
  compare "doctor-fix:$s (dry-run stdout)" "$b.fixdry.out" "$c.fixdry.out"
  b="$WORK/build/platform-$s.base"; c="$WORK/build/platform-$s.cand"
  copy_tree "$d" "$b"; copy_tree "$d" "$c"
  run_both platform "$b" "$c" -- tool platform github-pages
  run_both agents "$b" "$c" -- tool agents-md --write --force
  compare "generators:$s" "$b" "$c"
  compare "generators:$s (platform stdout)" "$b.platform.out" "$c.platform.out"
  compare "generators:$s (agents-md stdout)" "$b.agents.out" "$c.agents.out"
done
fi

# ---------------------------------------------------------------- serve
if tier_on serve; then
  step "serve (incremental rebuild snapshots)"
  SERVE_SRC="$WORK/init/blog-default-mono.base"
  PORT=$((20000 + RANDOM % 20000))

  serve_sequence() {
    local bin="$1" dir="$2" snaps="$3"
    mkdir -p "$snaps"
    local log="$snaps/serve.log"
    ( cd "$dir" && exec "$bin" serve --port "$PORT" --no-live-reload --no-open > "$log" 2>&1 ) &
    local pid=$!
    local deadline=$((SECONDS + 60))
    until grep -q 'ready url=' "$log" 2>/dev/null; do
      sleep 0.2
      if [ $SECONDS -gt $deadline ] || ! kill -0 $pid 2>/dev/null; then
        echo "serve did not become ready (see $log)" >&2
        kill $pid 2>/dev/null || true
        return 1
      fi
    done
    local out="$dir/.hwaro/serve"
    local first_post
    first_post="$(cd "$dir" && find content -name '*.md' -path '*posts*' ! -name '_index.md' | sort | head -n 1)"
    [ -n "$first_post" ] || first_post="$(cd "$dir" && find content -name '*.md' ! -name '_index.md' | sort | head -n 1)"
    local page_tmpl
    page_tmpl="$(cd "$dir" && ls templates/*.html | head -n 1)"

    # A rebuild that never lands is a FAILURE of the tier, not a skipped
    # snapshot: otherwise both binaries could miss the same marker and the
    # snapshot comparison would pass on two identical gaps.
    local missed=0
    wait_for() { # wait_for PATTERN
      local pat="$1" d=$((SECONDS + 30))
      until grep -rq -- "$pat" "$out" 2>/dev/null; do
        sleep 0.2
        if [ $SECONDS -gt $d ]; then echo "  ✗ serve: timed out waiting for $pat in $out" >&2; missed=$((missed + 1)); return 1; fi
      done
      sleep 0.5
    }
    wait_gone() { # wait_gone FILE
      local f="$1" d=$((SECONDS + 30))
      while [ -e "$f" ]; do
        sleep 0.2
        if [ $SECONDS -gt $d ]; then echo "  ✗ serve: timed out waiting for $f to disappear" >&2; missed=$((missed + 1)); return 1; fi
      done
      sleep 0.5
    }

    cp -R "$out" "$snaps/0-initial"
    printf '\n\nIDENTITY-MARKER-CONTENT\n' >> "$dir/$first_post"
    wait_for 'IDENTITY-MARKER-CONTENT' || true
    cp -R "$out" "$snaps/1-content"
    printf '\n<!-- IDENTITY-MARKER-TEMPLATE -->\n' >> "$dir/$page_tmpl"
    wait_for 'IDENTITY-MARKER-TEMPLATE' || true
    cp -R "$out" "$snaps/2-template"
    mkdir -p "$dir/static" && printf 'static marker\n' > "$dir/static/identity-marker.txt"
    wait_for 'static marker' || true
    cp -R "$out" "$snaps/3-static"
    # The removed post's own page (…/index.html, not a listing or feed that
    # merely mentions the marker) must disappear.
    local removed_html
    removed_html="$(grep -rl 'IDENTITY-MARKER-CONTENT' "$out" | grep '/index\.html$' | grep -v "^$out/index\.html$" | head -n 1 || true)"
    rm -f "$dir/$first_post"
    if [ -n "$removed_html" ]; then wait_gone "$removed_html" || true; else echo "  ✗ serve: could not locate the rendered page of $first_post" >&2; missed=$((missed + 1)); fi
    cp -R "$out" "$snaps/4-removed"
    kill $pid 2>/dev/null || true
    wait $pid 2>/dev/null || true
    normalize_text < "$log" > "$snaps/serve.norm.log"
    rm -f "$log"
    [ "$missed" = 0 ]
  }

  copy_tree "$SERVE_SRC" "$WORK/serve.base"
  copy_tree "$SERVE_SRC" "$WORK/serve.cand"
  serve_ok=1
  serve_sequence "$BASE_BIN" "$WORK/serve.base" "$WORK/serve-snaps.base" || serve_ok=0
  serve_sequence "$CAND_BIN" "$WORK/serve.cand" "$WORK/serve-snaps.cand" || serve_ok=0
  compare "serve:snapshots" "$WORK/serve-snaps.base" "$WORK/serve-snaps.cand"
  if [ "$serve_ok" = 0 ]; then
    log "  ✗ serve: at least one rebuild never landed (see messages above)"
    FAILURES=$((FAILURES + 1))
  fi
fi

# --------------------------------------------------------------- deploy
if tier_on deploy; then
  step "deploy (file:// target)"
  SRC="$WORK/init/blog-default-mono.base"
  for side in base cand; do
    d="$WORK/deploy.$side"
    copy_tree "$SRC" "$d"
    mkdir -p "$WORK/deploy-target.$side"
    cat >> "$d/config.toml" <<EOF

[[deployment.targets]]
name = "local"
url = "file://$WORK/deploy-target.$side"
EOF
  done
  ( cd "$WORK/deploy.base" && "$BASE_BIN" build -q -o public >/dev/null 2>&1 ) || true
  ( cd "$WORK/deploy.cand" && "$CAND_BIN" build -q -o public >/dev/null 2>&1 ) || true
  run_both dry "$WORK/deploy.base" "$WORK/deploy.cand" -- deploy local --dry-run
  run_both dryjson "$WORK/deploy.base" "$WORK/deploy.cand" -- deploy local --dry-run --json
  run_both dep "$WORK/deploy.base" "$WORK/deploy.cand" -- deploy local
  run_both depjson "$WORK/deploy.base" "$WORK/deploy.cand" -- deploy local --json
  # Second deploy with a removed file exercises the delete path.
  rm -f "$WORK/deploy.base/public/index.html" "$WORK/deploy.cand/public/index.html"
  run_both dep2 "$WORK/deploy.base" "$WORK/deploy.cand" -- deploy local
  compare "deploy:target" "$WORK/deploy-target.base" "$WORK/deploy-target.cand"
  compare "deploy:dry-run stdout" "$WORK/deploy.base.dry.out" "$WORK/deploy.cand.dry.out"
  compare "deploy:dry-run json" "$WORK/deploy.base.dryjson.out" "$WORK/deploy.cand.dryjson.out"
  compare "deploy:json" "$WORK/deploy.base.depjson.out" "$WORK/deploy.cand.depjson.out"
  compare "deploy:stdout" "$WORK/deploy.base.dep.out" "$WORK/deploy.cand.dep.out"
  compare "deploy:second stdout" "$WORK/deploy.base.dep2.out" "$WORK/deploy.cand.dep2.out"
fi

# ---------------------------------------------------------------- summary
printf '\n%s\n' "──────────────────────────────────────────────"
log "byte identity: $PASSED/$TOTAL comparisons identical"
if [ "$FAILURES" -gt 0 ]; then
  log "✗ $FAILURES difference(s) — work dir kept at $WORK"
  exit 1
fi
if [ "$KEEP" = 1 ]; then
  log "✓ identical — work dir kept at $WORK"
else
  rm -rf "$WORK"
  log "✓ identical"
fi
