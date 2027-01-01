# Markdown in Hwaro

[MarkdownEngine](../src/content/markdown_engine.cr) is Hwaro's Markdown
parser and HTML renderer. The standalone engine uses Crystal and the
platform C library. Site builds, preview, template filters and tools need
no parser shard or engine selector. Markd 0.5.0 and the thirteen parser patches
were removed together. The [MIT notice](../src/content/markdown_engine/LICENSE.markd)
covers the grammar expressions derived from Markd.

## How a document is rendered

1. [The page processor](../src/content/processors/markdown.cr) prepares
   tables and configured extensions. Front matter, shortcodes, templates
   and filesystem access stay outside the parser. Table cells, footnotes
   and definition lists keep their restricted inline renderer. Plain cells
   and code spans can write escaped bytes straight into the table buffer.
2. [Prose](../src/content/markdown_engine/prose.cr) recognizes simple
   paragraphs and ATX headings. It checks for syntax, escaping, ambiguous
   line boundaries and UTF-8 validity before copying text. The delimiter
   check passes a full Crystal string to `strcspn`. An embedded NUL
   shortens the prefix and sends the input to the general parser. A page
   can supply a heading ID callback. Smart punctuation and render hooks bypass this
   path. Ambiguous input falls through to the general parser.
3. [Blocks](../src/content/markdown_engine/blocks.cr) records a preorder
   index with parent and subtree end offsets. Consecutive unmodified lines
   share source ranges. Lines that need prefix stripping or tab expansion
   use a builder. Closing blocks settles list tightness and collects link
   definitions before inline parsing, so forward references work.
4. [Inline](../src/content/markdown_engine/inline.cr) reuses a token buffer
   for each leaf. Bracket and delimiter stacks resolve links, images,
   emphasis and optional smart quotes. The scanner indexes backtick runs
   and remembers markup terminators. For long link labels, titles and
   angle-bracketed destinations it remembers one scanned interval per
   closing delimiter. Overlapping probes reuse the stop offset. Destinations
   and titles stay in source ranges until a match succeeds. Prose and link
   data share a bounded character reference decoder. The parser caps container
   openings at 200 per line and destination parenthesis depth at 32.
5. [The visitor](../src/content/markdown_engine/visitor.cr) walks the index
   iteratively and delivers inline events to an HTML renderer or a link
   collector. The content graph skips leaves without a possible link or
   HTML tag and ignores links inside image descriptions.
   [Page rendering](../src/content/processors/syntax_highlighter.cr) extends
   the HTML sink with highlighting, safe HTML handling and hooks. When no
   TOC or hooks are requested and the preprocessed source contains no `<`,
   the renderer assigns heading IDs from the inline HTML as it goes. The
   other paths keep the final HTML scan for custom IDs, raw headings and
   shortcode labels. Each render owns its mutable state. No parsed tree
   survives in the site cache.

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

`ruto test` runs all 652 [CommonMark 0.31.2 examples](../spec/support/COMMONMARK.md)
offline with LF, CRLF and CR. The standalone HTML is compared byte for byte.
The site processor adds IDs, highlighting and optional extensions. Use the
[upstream source](https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt)
to verify both the offline examples and the parser independently.

```sh
crystal run scripts/compare_markdown.cr -- /path/to/spec.txt
ruto check
shards build
ruto test
ruto verify -- --serve --deploy
```

Compared with [the previous implementation](https://github.com/hahwul/hwaro/commit/1982bb2d57481f4c74df67aff5b0133fac6cd797),
raw `textarea` blocks, inline HTML comments, multiline processing instructions,
symbol-adjacent emphasis and Unicode case folding follow CommonMark. Supplementary
HTML entities produce valid Unicode. Link labels cannot cross block boundaries.
Tabs separate link components, and escapes and entities are consumed once.
Revision `markdown:3` refreshes pages once for quoted setext headings,
thematic breaks after reference definitions and escaped trailing table pipes.
Revision `markdown:4` refreshes table boundaries, footnotes and task lists.
Revision `markdown:5` refreshes wrapped code spans and escaped footnotes in
tables and definition lists.
Revision `markdown:6` refreshes link and image attributes, footnotes and
nested emphasis. Tables, definition lists and footnotes use the paragraph
engine's delimiter resolver for emphasis.
Revision `markdown:7` refreshes heading IDs, anchors and attributes on headings
and images. The TOC and anchor pass uses the same HTML heading scanner as
the attribute passes, including for headings produced by render hooks.
Revision `markdown:8` refreshes list indentation, line breaks, nested emphasis
and link rendering. The inline scanner separates reference keys from visible
labels so extensions can format the text without changing the destination.
The page processor normalizes line endings before the extensions run.
For wrapped code and links the processor uses the engine's inline scanner
and records source ranges for reference definitions before they are removed. The list
pass consults the block parser for ambiguous task markers.
Revision `markdown:9` refreshes wrapped links and images, definition lists
and leading whitespace after reference definitions in lists and quotes.
Revision `markdown:10` refreshes list spacing, raw HTML block endings and
image attributes in code examples and footnotes. A reference definition
has no visible output but still counts as a block when deciding whether
a list is loose (CommonMark example 317).
Revision `markdown:11` refreshes HTML block boundaries, inline declarations,
CDATA, math escaping and hard breaks in continued lists and quotes.
Revision `markdown:12` preserves Unicode spaces in paragraphs, headings
and fence info strings. It also refreshes emphasis, HTML tags and URI
autolinks. Follow [CommonMark §4.6](https://spec.commonmark.org/0.31.2/#html-blocks)
for the distinction between `<pre/>` (inline) and `<pre />` (type 1).
The type 7 rule excludes the four type 1 opening names even when the
slash immediately follows the name.
Revision `markdown:13` refreshes paragraphs and container boundaries after
reference definitions, tabs before line endings and whitespace in angle
destinations. See the [CommonMark comparison](COMMONMARK_DIFFERENCES.md)
for examples and the breakdown by syntax.
The [migration test](../spec/functional/markdown_cache_migration_spec.cr)
checks hits across restarts. A separate [policy test](../spec/functional/security_policy_cache_spec.cr)
covers the change from `security-policy:3` to `security-policy:4`. Sites that
enable the external-link policy now merge tokens into unquoted `rel` values
and ignore attribute names inside quoted values. The comparison normalizes
the two revisions only in cache metadata and entries. It compares published
files byte for byte.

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
ruto verify-perf -- --baseline "$out/old-cli" --candidate "$out/new-cli" \
  --shape harsh --count 600 --workers 1 4 --runs 45 --modes cold warm
ruto verify-perf -- --baseline "$out/old-cli" --candidate "$out/new-cli" \
  --shape public --count 1000 --workers 1 4 --runs 45 --modes cold warm
ruto verify-perf -- --baseline "$out/old-cli" --candidate "$out/new-cli" \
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
waits 25 ms to coalesce writes, then compares snapshots. If a single
close or rename matches the sole modified Markdown page and the scan
hashed a nonempty file, the first rescan follows after 75 ms. Other cases
and subsequent changes in the batch wait 300 ms. Only the snapshot diff
determines which paths to rebuild.
The 500 ms poll covers missed events, directory limits and unsupported
platforms.

## Markdown rendering experiments

The previous revision is [`4232f7c4`](https://github.com/hahwul/hwaro/commit/4232f7c4b50d5f6900ff855535a697f475560957).
To compare against it, build the same benchmark driver in both worktrees
and run the two profiles above against the same input directories.

### C library experiment

The experiment varied the delimiter check in the standalone renderer
on Linux x86-64 and kept the code-span changes fixed. Each column is the
median time in milliseconds for a full corpus, with 56 samples per variant.
The inputs and length-prefixed output streams matched under all four
combinations of safe mode and smart punctuation.

| Input | Crystal byte loop | libc `strcspn` | C with SSSE3 |
| --- | ---: | ---: | ---: |
| Documentation | 14.77 | 14.54 | 15.65 |
| Mixed Markdown | 9.99 | 9.45 | 10.09 |
| Prose | 6.91 | 5.28 | 5.05 |

The C prototype processed 16 bytes at a time using two shuffle tables.
It saved another 0.23 ms on prose but took longer on docs and mixed input.
The production implementation uses `strcspn` with a separate high-bit
check in Crystal. It requires no architecture-specific build flags.

## Measurements at `4232f7c4`

These compare `4232f7c4` with the [initial draft](https://github.com/hahwul/hwaro/commit/2a165550ae50ac200e862bfc46ec81550aca404f)
and with `1982bb2d` on Linux x86-64, Crystal 1.22.0, `--release --no-debug`.
The three binaries used the same driver and input checkout. Each pair of
processes alternated order. Every warmup fingerprint matched. The full
output checks matched 336 of 336 comparisons against each revision,
including incremental builds and deployment. For the draft comparison,
35,854 inputs including generated edge cases also produced identical
length-prefixed HTML under all four safe and smart settings.

### Parser and page processing

The primary comparison used six pairs of processes per profile and
seven timed iterations each, pinned to the same CPU with `taskset -c 2`.
Columns show the median time and cumulative allocation for one full pass.
These are paired comparisons, so the current timing appears twice.

| Input | Draft → current (ms) | Markd → current (ms) | Draft → current (MiB) | Markd (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Bare docs, 168 files | 16.72 → 15.99 | 33.12 → 15.29 | 11.81 → 8.06 | 37.03 |
| Bare harsh, 3,008 files | 18.08 → 9.41 | 34.82 → 9.56 | 24.67 → 5.42 | 54.48 |
| Bare public, 3,000 files | 9.52 → 6.94 | 41.42 → 6.94 | 10.78 → 10.78 | 95.47 |
| Page docs | 74.29 → 72.92 | 108.41 → 69.30 | 34.93 → 33.77 | 75.87 |
| Page harsh | 31.04 → 23.13 | 50.93 → 22.34 | 26.89 → 12.66 | 58.22 |
| Page public | 14.09 → 11.57 | 18.85 → 11.15 | 13.16 → 13.16 | 13.16 |

The standalone parser saved 53.8–83.2% of median time and 78.2–90.0% of
allocated bytes versus Markd. Timing varied with host load. In the first
pinned comparison against the draft, p95 for bare docs and harsh rose
from 19.99 to 89.04 ms and 20.17 to 57.18 ms. A second standalone run
without CPU pinning used `--pairs 12` for 84 samples per binary. It showed
the same direction for all three medians. The tail increases did not
repeat.

| Input | Draft median / p95 (ms) | Current median / p95 (ms) | Median time saved |
| --- | ---: | ---: | ---: |
| Docs | 17.30 / 24.60 | 15.50 / 18.30 | 10.4% |
| Harsh | 19.30 / 25.58 | 10.37 / 11.93 | 46.2% |
| Public | 10.77 / 12.73 | 8.23 / 10.07 | 23.6% |

### Site builds

These medians compare against the draft. Both CLI binaries and sites
were on tmpfs (`TMPDIR=/dev/shm`) to reduce storage differences.
For each configuration, `ruto verify-perf` ran 20 pairs, then another
20 pairs with the binary arguments reversed. Every manifest matched,
including 618 published files for harsh and 1,003 for public, and each
warm build had the expected number of cache hits.

| Site | Workers | Cache | Draft → current (ms) | Time change | Median peak RSS (MiB) |
| --- | ---: | --- | ---: | ---: | ---: |
| Harsh, 608 pages | 1 | Cold | 111.26 → 112.38 | +1.0% | 60.54 → 60.44 |
| Harsh, 608 pages | 1 | Warm | 46.75 → 46.49 | −0.6% | 32.34 → 32.27 |
| Harsh, 608 pages | 4 | Cold | 104.85 → 99.47 | −5.1% | 60.55 → 60.53 |
| Harsh, 608 pages | 4 | Warm | 46.42 → 45.97 | −1.0% | 32.31 → 32.38 |
| Public, 1,000 pages | 1 | Cold | 105.41 → 104.89 | −0.5% | 59.83 → 59.91 |
| Public, 1,000 pages | 1 | Warm | 67.21 → 70.28 | +4.6% | 41.18 → 41.26 |
| Public, 1,000 pages | 4 | Cold | 104.33 → 110.94 | +6.3% | 59.91 → 59.91 |
| Public, 1,000 pages | 4 | Warm | 61.41 → 64.38 | +4.8% | 41.29 → 41.25 |

The public-site regressions need further investigation. Warm builds
skip body rendering. In an earlier 15-pair run with sites on tmpfs and
executables on the workspace filesystem, the single-worker warm public
build took 19.6% longer and median peak RSS increased by 1.97 MiB.
Moving byte-identical executables to tmpfs narrowed the RSS gap across
the short-page builds to 0.10 MiB or less. Linux `/proc/PID/smaps` also
showed that file-backed mappings varied by executable location on a
small preview site. Lower parser allocation did not consistently reduce
whole-process peak memory.

In a separate run against the Markd version on `1982bb2d`, the executables
were on tmpfs and the projects and output were on the workspace filesystem.
There were ten pairs per configuration. For short pages, build medians
ranged from 12.5% faster to 13.7% slower. The four-worker cold builds
took 187.39 → 163.91 ms for harsh and 143.62 → 131.15 ms for public.
The single-worker cold builds took 160.28 → 182.25 ms for harsh and
128.20 → 132.07 ms for public.

Long articles used `--shape harsh --count 100 --body-copies 20 --modes plain`.
All 118 output files matched. Relative to Markd, these builds improved in
both time and peak memory.

| Workers | Median wall time (ms) | Median peak RSS (MiB) |
| ---: | ---: | ---: |
| 1 | 126.77 → 108.56 | 60.00 → 51.42 |
| 4 | 116.38 → 97.18 | 59.92 → 51.67 |

### Preview on Linux

Two runs of `scripts/benchmark_serve.py` compared the draft and this
revision. The second reversed their launch order. All 120 response
bodies matched. The medians include the polling delay and render time.

| Run | Median draft → current (ms) | p95 draft → current (ms) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: |
| Draft started first | 576.15 → 331.19 | 799.34 → 338.87 | 23.30 → 25.21 |
| Current started first | 576.13 → 333.12 | 800.52 → 336.42 | 23.29 → 25.54 |

A separate 100-edit test with browser script injection enabled compared
each page through its closing `main` tag and confirmed that both servers
recovered after invalid TOML was repaired. That test issued each edit as
soon as both pages were ready, which tends to maximize the polling delay
on the older server. The varied intervals above are more representative.

On the 600-page preview site described below, 30 pairs of launches
with four workers took 117.69 → 118.44 ms to readiness. Median peak RSS
rose from 29.60 to 32.61 MiB. Median anonymous RSS after the first request
rose from 16.24 to 17.82 MiB. Repeating 30 pairs with the same binaries
on tmpfs gave 123.91 → 121.99 ms and 29.53 → 30.95 MiB median peak RSS.
The faster save response does come with a measured memory cost in these
preview runs.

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
