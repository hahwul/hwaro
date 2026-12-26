# Markdown in Hwaro

[MarkdownEngine](../src/content/markdown_engine.cr) is Hwaro's Markdown
parser and HTML renderer. The standalone engine uses the Crystal standard
library. Site builds, preview, template filters and tools need no parser
shard or engine selector. Markd 0.5.0 and the thirteen parser patches
were removed together. The [MIT notice](../src/content/markdown_engine/LICENSE.markd)
covers the grammar expressions derived from Markd.

## How a document is rendered

1. [The page processor](../src/content/processors/markdown.cr) prepares
   tables and configured extensions. Front matter, shortcodes, templates
   and filesystem access stay outside the parser. Table cells, footnotes
   and definition lists keep their restricted inline renderer.
2. [Prose](../src/content/markdown_engine/prose.cr) recognizes simple
   paragraphs and ATX headings. It checks for syntax, escaping, ambiguous
   line boundaries and UTF-8 validity before copying text. A page can supply
   a heading ID callback. Smart punctuation and render hooks bypass this
   path. Ambiguous input falls through to the general parser.
3. [Blocks](../src/content/markdown_engine/blocks.cr) records a preorder
   index with parent and subtree end offsets. Consecutive unmodified lines
   share source ranges. Lines that need prefix stripping or tab expansion
   use a builder. Closing blocks settles list tightness and collects link
   definitions before inline parsing, so forward references work.
4. [Inline](../src/content/markdown_engine/inline.cr) reuses a token buffer
   for each leaf. Bracket and delimiter stacks resolve links, images,
   emphasis and optional smart quotes. Repeated lookahead uses indexes of
   backtick runs, closers and markup terminators. The parser caps container
   openings at 200 per line and destination parenthesis depth at 32.
5. [The visitor](../src/content/markdown_engine/visitor.cr) walks the index
   iteratively and delivers inline events to an HTML renderer or a link
   collector. The content graph ignores links inside image descriptions.
   [Page rendering](../src/content/processors/syntax_highlighter.cr) extends
   the HTML sink with highlighting, safe HTML handling and hooks. Each render
   owns its mutable state. No parsed tree survives in the site cache.

Each fiber can reuse a cleared parser for small documents. The visitor
removes the parser from its slot before parsing, so a nested hook gets a
separate parser. It returns the parser only after a successful walk,
dropping source text, references and inline tokens first. A document over
16 KiB, 128 block entries or 256 references, or a leaf over 256 tokens or
delimiter pairs, disqualifies the parser from reuse. These limits affect
retention only. Plain leaves inside a longer document can send their
source bytes directly to the sink, which still handles HTML escaping.

Keep grammar decisions in the parser and output policy in the appropriate
sink. When changing syntax, check the behavior in code, raw HTML, escaped
text, tables and nested containers. Add a focused example under
[the engine specs](../spec/unit/content/markdown_engine) and a processor
spec if extension ordering, hooks, IDs or TOC entries can change.

## Compatibility

`just test` runs all 652 [CommonMark 0.31.2 examples](../spec/support/COMMONMARK.md)
offline with LF, CRLF and CR. The standalone HTML is compared byte for byte.
The site processor adds IDs, highlighting and optional extensions. Use the
[upstream source](https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt)
to verify both the offline examples and the parser independently.

```sh
crystal run scripts/compare_markdown.cr -- /path/to/spec.txt
just check
shards build
just test
just verify --serve --deploy
```

Compared with [the previous implementation](https://github.com/hahwul/hwaro/commit/1982bb2d57481f4c74df67aff5b0133fac6cd797),
raw `textarea` blocks, inline HTML comments, multiline processing instructions,
symbol-adjacent emphasis and Unicode case folding follow CommonMark. Supplementary
HTML entities produce valid Unicode. Link labels cannot cross block boundaries.
Tabs separate link components, and escapes and entities are consumed once.
The persistent cache revision `markdown:2` invalidates old page output once.
The [migration test](../spec/functional/markdown_cache_migration_spec.cr)
checks hits across restarts. The byte comparison normalizes this revision
in cache metadata and entries while comparing the published files unchanged.

## Reproducing the measurements

Use the same Crystal toolchain, flags, checkout of the input documents and
worker count. The historical baseline includes Hwaro's previous parser patches.
Build both benchmarks from the same driver with the standalone entry point
changed in the baseline worktree. Run from the repository root on Linux.

```sh
out=$(mktemp -d)
git worktree add --detach "$out/base" 1982bb2d
sed 's/Hwaro::Content::MarkdownEngine.to_html/Markd.to_html/' \
  scripts/benchmark_markdown.cr > "$out/base/scripts/benchmark_markdown.cr"
(
  cd "$out/base"
  shards install
  crystal build scripts/benchmark_markdown.cr --release --no-debug -o "$out/old-md"
  crystal build src/main.cr --release --no-debug -o "$out/old-cli"
)
shards install
crystal build scripts/benchmark_markdown.cr --release --no-debug -o "$out/new-md"
crystal build src/main.cr --release --no-debug -o "$out/new-cli"
for shape in harsh public
do
  crystal run scripts/benchmark_run.cr -- --generate-only --shape="$shape" \
    --count=3000 --dir "$out/$shape"
done
python3 scripts/compare_markdown_perf.py --baseline "$out/old-md" \
  --candidate "$out/new-md" --profile bare --min-time-saving 30 \
  --min-allocation-saving 40 docs/content "$out/harsh/content" "$out/public/content"
python3 scripts/compare_markdown_perf.py --baseline "$out/old-md" \
  --candidate "$out/new-md" --profile page --min-time-saving 30 \
  --min-allocation-saving 40 docs/content "$out/harsh/content"
python3 scripts/compare_markdown_perf.py --baseline "$out/old-md" \
  --candidate "$out/new-md" --profile page --min-time-saving -3 \
  --min-allocation-saving -3 "$out/public/content"
just verify-perf --baseline "$out/old-cli" --candidate "$out/new-cli" \
  --shape harsh --count 600 --workers 1 4 --runs 45 --modes cold warm
just verify-perf --baseline "$out/old-cli" --candidate "$out/new-cli" \
  --shape public --count 1000 --workers 1 4 --runs 45 --modes cold warm
just verify-perf --baseline "$out/old-cli" --candidate "$out/new-cli" \
  --shape harsh --count 100 --body-copies 20 --workers 1 4 --runs 30 --modes plain
python3 scripts/benchmark_serve.py --baseline "$out/old-cli" \
  --candidate "$out/new-cli" --edits 60
```

The [driver](../scripts/benchmark_markdown.cr) reads the corpus and strips
front matter outside the timer. `bare` renders standalone Markdown to HTML.
`page` includes tables, extensions, client-side highlighting and heading IDs,
without a TOC, templates or a body cache. Public prose already uses a shortcut
in the baseline page processor. The page allocation target applies to docs and
harsh. Compile the candidate with `-Dtrace_markdown` for stage attribution
only. The [comparison script](../scripts/compare_markdown_perf.py) alternates
process order and enforces the requested median savings for each corpus.
Every process hashes the ordered, length-prefixed Markdown and HTML pairs
during warmup, outside the timed runs. A difference in content, even one
that preserves total byte counts, fails the comparison. The site checks
also compare published files directly.

For a comparison with the first draft, use `2a165550` as the base revision
and copy the current benchmark driver into that checkout unchanged. Both
versions already use the native parser. Recompile both drivers so they
record the same warmup fingerprints.

The [preview benchmark](../scripts/benchmark_serve.py) alternates short and
long articles across direct writes and atomic replacements. It varies the
pause between edits from 0 to 450 ms in 50 ms increments so the baseline
poll does not always start with a fresh timeout. It polls local HTTP every
10 ms until the new marker arrives and compares the entire response body.
Browser script injection is off. The two servers run with `--cache` and
four workers each.

On Linux, [WatchSignal](../src/services/watch_signal.cr) uses one descriptor
to receive save notifications from up to 1,024 directories. The server
waits 25 ms to coalesce writes, then runs the existing snapshot comparison
and 300 ms debounce. It never relies on the event for the changed paths.
The 500 ms poll covers missed events, directory limits and unsupported
platforms.

## First draft on Linux x86-64

These are local measurements of `2a165550` against `1982bb2d` using Crystal 1.22.0 with
`--release --no-debug`. Performance depends on the corpus and machine.
One worker rendered each corpus in six pairs of fresh processes. Each
process performed a warmup and seven timed passes. Time is the median
and nearest-rank p95 of 42 samples. Allocation is the median change in
`GC.stats.total_bytes` per pass. It includes temporary objects.

The same 6,176 bodies were also rendered individually with both parsers
under all four combinations of safe mode and smart punctuation. All 24,704
HTML pairs matched. The CommonMark fixes above cover inputs outside these
corpora. The full output comparison passed all 336 checks including
incremental rebuilds and deployment.

| Input | Markd median / p95 (ms) | Native median / p95 (ms) | Allocated MiB, Markd → native |
| --- | ---: | ---: | ---: |
| Bare docs, 168 files | 34.27 / 39.93 | 16.66 / 20.78 | 37.03 → 11.81 |
| Bare harsh, 3,008 files | 38.04 / 43.57 | 19.54 / 23.14 | 54.48 → 24.67 |
| Bare public, 3,000 files | 47.32 / 80.22 | 10.57 / 23.22 | 95.47 → 10.78 |
| Page docs | 117.03 / 124.36 | 76.04 / 83.44 | 75.86 → 34.92 |
| Page harsh | 54.54 / 75.66 | 32.91 / 42.07 | 58.22 → 26.89 |
| Page public | 19.36 / 20.86 | 13.62 / 15.31 | 13.16 → 13.16 |

On these inputs the standalone parser saved 48.6–77.7% of median time and
54.7–88.7% of allocated bytes. Page results include changes to table cells
and definition list detection. The public page path runs the same prose
shortcut in both versions. Its cumulative allocation stayed flat.

### Whole sites

Cold and warm builds use 45 pairs per configuration after warmup (15 plus a
repeat of 30), alternating order. Long articles repeat the body of each harsh
page 20 times, keeping one front matter block per page. This plain build
uses 30 pairs across two runs of 15, with no persistent cache.
The build benchmark checks every published file and verifies the expected
cache hits. The cold runs start with no cached output. Warm runs use the
matching binary's cache and skip body rendering. RSS here is the median of
process peaks in MiB. A noisy wall-time result needs confirmation on an
idle host before attributing the difference to parser changes.

| Site | Workers | Cache | Markd median / p95 (ms) | Native median / p95 (ms) | Peak RSS, Markd → native |
| --- | ---: | --- | ---: | ---: | ---: |
| Harsh, 608 | 1 | Cold | 341.69 / 480.60 | 315.44 / 484.09 | 60.84 → 61.11 |
| Harsh, 608 | 1 | Warm | 49.26 / 72.23 | 48.30 / 76.58 | 32.56 → 32.72 |
| Harsh, 608 | 4 | Cold | 343.08 / 526.69 | 349.92 / 521.71 | 60.85 → 61.10 |
| Harsh, 608 | 4 | Warm | 49.70 / 94.74 | 46.74 / 64.83 | 32.67 → 32.88 |
| Public, 1000 | 1 | Cold | 424.94 / 541.38 | 442.48 / 631.44 | 60.11 → 60.33 |
| Public, 1000 | 1 | Warm | 66.26 / 137.81 | 62.48 / 125.34 | 41.38 → 41.33 |
| Public, 1000 | 4 | Cold | 263.75 / 356.45 | 265.78 / 340.12 | 60.03 → 60.25 |
| Public, 1000 | 4 | Warm | 66.23 / 95.08 | 64.31 / 108.03 | 41.56 → 41.66 |
| Long articles, 108 | 1 | Off | 102.44 / 127.46 | 84.11 / 154.75 | 60.06 → 52.55 |
| Long articles, 108 | 4 | Off | 108.33 / 210.59 | 81.72 / 123.92 | 60.12 → 52.51 |

The largest whole-site gains came from longer articles. With small pages,
the time spent in the parser is a smaller part of a build. Cold builds on
the workspace filesystem ranged from 7.7% faster to 4.1% slower, and
median peak RSS changed by less than 0.3 MiB. On the single-worker public
site the median system CPU time increased from 334.60 to 353.76 ms.
Repeating the cold builds on Linux tmpfs (`TMPDIR=/dev/shm`, 15 pairs)
reduced median wall time by 3.5–10.8% across all four configurations.
The local parser gains do not guarantee a faster build on every filesystem.

### Preview server

For a separate 600-page site, each article included a heading, four groups
of inline markup, a quote and a list, a table and a reference definition.
With four workers and 45 pairs of fresh launches, median time to
`hwaro serve: ready` changed from 204.61 to 201.99 ms. The p95 increased
from 256.12 to 275.29 ms and median peak RSS rose from 30.31 to 31.93 MiB.
In a follow-up with 24 groups per article (nine pairs), median time changed
from 255.76 to 212.95 ms and peak RSS from 40.51 to 39.10 MiB.

In a separate live-edit test, two four-worker servers with `--cache`
received 100 alternating short and long edits to the same page. Each edit
had a unique marker. All HTTP bodies through the closing `main` element
matched. Median time to the changed body was 810 → 613 ms, including file
watching and polling. Peak RSS during editing was 26.61 → 24.34 MiB. Both
servers served the corrected page after invalid TOML was repaired.
