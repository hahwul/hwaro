# Native Markdown in Hwaro

**Opt-in trial.** Baseline [1982bb2d](https://github.com/hahwul/hwaro/commit/1982bb2d57481f4c74df67aff5b0133fac6cd797).
The [selector](../src/content/markdown_backend.cr) defaults to `markd`.
Set `HWARO_MARKDOWN_ENGINE=native` before starting a build, server or tool.
Restart the process to switch back. The persistent build cache and the body
memo include the trial engine revision. The default keeps its previous keys.

### Implemented

The [standalone engine](../src/content/markdown_engine.cr) needs only Crystal's
standard library. `Blocks` indexes containers and leaves. `Links` resolves
definitions across blocks. `Inline` and `Delimiters` record events for one
leaf at a time. The HTML renderer and the content graph consume the same
walk. Neither sink invokes Markd. Each page uses one backend throughout.
The existing page renderer shares code highlighting, hook capture, trusted
markup handling and heading behavior between both backends. `markdownify`,
graph traversal and deadlink destination decoding also honor the selector.

Both backends still use Hwaro's extension pipeline. Table cells are scanned
by byte range and rendered with the restricted inline rules. The table hook
still receives the header, body and complete table separately. Direct table
events, typed extensions and removal of the Markd shard remain future work.
The sections below describe the design and the gates for switching defaults.

### Checking compatibility

Run `crystal run scripts/compare_markdown.cr -- /path/to/spec.txt` with the
[CommonMark 0.31.2 source](https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt).
The script verifies the checksum and compares all 652 examples under the four
safe and smart punctuation combinations. The two renderers agree. Both keep
the historical bytes for examples 171 (textarea), 354 (currency symbols),
540 (case folding), 625 and 626 (HTML comments). The script pins each of
these outputs and checks the 2,125 names in the legacy entity table.

Two known differences outside those examples need review before rollout.

* The old table contains 133 invalid UTF-8 surrogate pairs. Native rendering
  uses the corresponding Unicode characters, for example `&Afr;` becomes 𝔄.
* An unmatched `[` stays in its block. In `[\n\n](/url)` the legacy parser
  moves the bracket across paragraphs and creates an empty anchor. Native
  rendering preserves both paragraphs as literal text. The same boundary
  applies to list items, headings and blockquotes.

With the trial selected, `scripts/verify_byte_identity.sh` normalizes the
engine revision in the two cache manifests. The [switching test](../spec/functional/markdown_backend_spec.cr)
checks actual cache hits across process restarts in both directions. Published
HTML, feeds, graph results and other site output retain their usual comparisons.

## Decision

Build a Crystal parser for the Markdown that Hwaro publishes today. Start at
the call to `Markd::Parser.parse` in [`SyntaxHighlighter.render_document`](../src/content/processors/syntax_highlighter.cr).
Keep the plain prose path in front of both engines. First replace parsing and
HTML emission behind that boundary. Then move the expensive extension passes
into typed block and inline rules one family at a time.

* **Speed and memory.** Index blocks once, resolve references, and release
  inline tokens after each leaf. A paragraph can usually be emitted by copying
  a few escaped spans. Small plain pages should pay no extra parsing cost.
* **Expression.** A table, math span or footnote reference can carry its own
  semantics, source range and rendering policy. New syntax should have an
  explicit precedence and a test for what happens inside code, links and tables.
* **Maintenance.** Own the language contract and the regression corpus. The
  current dependency is already Crystal ([Markd 0.5.0](../shard.yml)) with
  [13 local patches](../src/hwaro.cr). Forking it preserves its linked node
  graph and string-keyed payloads. Extending the prose recognizer to cover
  ambiguous grammar would create a second partial parser. Keep that recognizer
  small and test it against the general path.

Front matter, content discovery, templating, link resolution, highlighting
lexers and filesystem access stay with their current owners. No new dialect,
public plugin ABI, page-level syntax switch or incremental edit parser in v1.

## Baseline and goals

Measured on Linux x86-64, Crystal 1.22.0 release, one worker. These are
**baseline** medians across three processes with one warmup and seven
measured passes each. Time and allocation totals use the normal benchmark build.
Percentages are median per-pass shares from a separate instrumented build.

| Corpus | Body render | Allocated per pass | Table processing time | Extension prep time | Markd parse time | Markd parse allocations |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `docs/content`, 168 files | 117.50 ms | 75.86 MiB | 34.5% | 25.8% | 22.6% | 32.5% |
| `harsh`, 3,008 files | 62.59 ms | 58.22 MiB | 3.0% | 6.0% | 58.3% | 72.1% |
| `public`, 3,000 files | 22.34 ms | 13.16 MiB | 29.3% | 3.4% | 0% | 0% |

Markd ran on 164, 3,000 and zero files respectively. Even eliminating all
parser work on the docs could only save about 23% at fixed costs elsewhere.
Prioritize table recognition and cell rendering as the first extension
migration. A fast negative table check matters even on prose. Use the
`harsh` corpus to evaluate the parser and `public` to guard the prose path.

[The benchmark](../scripts/benchmark_markdown.cr) reads and strips front
matter before timing. It renders bodies with default Markdown options, no
TOC, no template expansion and no body memo. These numbers exclude file I/O,
page setup, site configuration and publication. Allocation is the delta of
`GC.stats.total_bytes` across the corpus. Peak RSS needs a process measurement.

```sh
out=$(mktemp -d)
for shape in harsh public
do
  crystal run scripts/benchmark_run.cr -- --generate-only --shape="$shape" --count=3000 --dir "$out/$shape"
done
crystal build scripts/benchmark_markdown.cr --release --no-debug -o "$out/total"
crystal build scripts/benchmark_markdown.cr --release --no-debug -Dtrace_markd -o "$out/trace"
for i in 1 2 3
do
  for mode in total trace
  do
    CRYSTAL_WORKERS=1 "$out/$mode" docs/content "$out/harsh/content" "$out/public/content" > "$out/$mode-$i.jsonl"
  done
done
```

Group by root and stage. Use `ns` and `allocated_bytes` from `markdown`
for totals. Divide the traced stage by the same run's traced `markdown` sample
before taking the median. Traced stages are subsets and omit some work,
including heading reconciliation. Output length is only a sanity check.
Use byte comparisons for equivalence. Run the same command with
`HWARO_MARKDOWN_ENGINE=native` to select the trial. A traced trial aborts on
any call to Markd's parser or page renderer.

### Trial measurements

Linux x86-64, Crystal 1.22.0, `--release --no-debug`, one worker. Each
configuration ran six fresh processes in rotating order, including the
reverse order, for 42 measured passes per corpus. All three read the same
content snapshot including the updated CLI pages. The columns show median
time, p95 time and median cumulative allocation per corpus. These are separate
measurements from the original profiling run above.

| Corpus | Main at `1982bb2d` | Trial branch with Markd | Trial branch with native |
| --- | ---: | ---: | ---: |
| Docs, 168 pages | 144.02 / 357.58 ms, 75.88 MiB | 100.79 / 129.02 ms, 57.74 MiB | 85.89 / 208.15 ms, 34.89 MiB |
| Harsh, 3,008 pages | 58.55 / 78.81 ms, 58.22 MiB | 59.08 / 136.08 ms, 55.87 MiB | 34.64 / 58.46 ms, 26.89 MiB |
| Public, 3,000 pages | 24.39 / 40.05 ms, 13.16 MiB | 16.72 / 24.25 ms, 13.16 MiB | 15.74 / 21.08 ms, 13.16 MiB |

The two trial columns share the table and definition list improvements.
On docs, switching the parser alone saved 14.8% of median time and 39.6% of
allocated bytes. The public corpus uses the plain path in both configurations.
Its timing difference is a measure of run-to-run variation. A separate trace
over 22,232 native page renders recorded zero Markd parser or renderer calls.

Whole-site measurements compare main with native using `just verify-perf`
with `--modes cold warm --workers 1 4 --runs 15`. The harsh corpus used
`--count 600` plus eight section pages. Public used `--count 1000`.
Additional four-worker harsh runs brought the total to 30 cold and 60 warm
pairs. Every pair produced matching output files and the expected cache hits.
Each timing cell gives median and p95 wall time. RSS is the median of each
process's peak resident memory.

| Site | Workers | Cache | Main (ms) | Native (ms) | Peak RSS, main → native (MiB) |
| --- | ---: | --- | ---: | ---: | ---: |
| Harsh | 1 | Cold | 368.94 / 785.95 | 332.91 / 689.43 | 62.68 → 61.51 |
| Harsh | 1 | Warm | 62.18 / 128.34 | 52.25 / 80.31 | 34.65 → 33.04 |
| Harsh | 4 | Cold | 333.98 / 485.41 | 340.11 / 610.17 | 62.73 → 61.40 |
| Harsh | 4 | Warm | 56.28 / 76.52 | 55.64 / 91.21 | 34.81 → 33.01 |
| Public | 1 | Cold | 410.39 / 720.46 | 372.66 / 635.45 | 62.16 → 60.81 |
| Public | 1 | Warm | 74.00 / 142.33 | 70.43 / 102.75 | 43.62 → 41.97 |
| Public | 4 | Cold | 262.10 / 365.83 | 248.99 / 350.33 | 62.02 → 60.60 |
| Public | 4 | Warm | 79.68 / 115.30 | 73.16 / 109.71 | 43.70 → 42.01 |

In a separate 600-page site with mixed prose, tables, references and lists,
15 paired four-worker `serve` launches reached readiness in a median
207.33 → 179.69 ms. Median peak RSS was 32.40 → 30.48 MiB. Both servers
served matching page bodies through 100 alternating short and long edits
and recovered after invalid TOML was corrected. Peak memory during editing
varied between runs.

Keep Markd as the default. The four-worker harsh cold median rose by 1.8%
and the p95 increased for both cache states. Timing ranges were wide on this
host. Recheck the tail on an isolated runner and review the two compatibility
differences above before rollout.

## Contract at the boundary

Keep [`Processor::Markdown`](../src/content/processors/markdown.cr) as the
facade. Its `parse` reads front matter. Its `render` and `render_with_anchors`
return `{String, Array(Models::TocHeader)}`. Keep `heading_text`, `heading_labels`,
`collect_toc` and all option defaults. A nil `markdown_config` skips configured
extension passes. It differs from a freshly constructed `MarkdownConfig`.

| Caller | Input and output obligations |
| --- | --- |
| [Page and taxonomy term bodies](../src/core/build/phases/render/page_pipeline.cr) | Expand includes, evaluate shortcodes into placeholders, rewrite wikilinks, then render. Restore shortcode HTML and TOC labels before checking anchors, resolving `@/`, applying base paths and responsive images. Retain the final `page.content`. |
| [Explicit and automatic summaries](../src/core/build/phases/parse_content.cr) | Preserve the summary chunk, appended link definitions, dangling-footnote handling, shortcode context, hook policy, safe fallback and page-scoped warning deduplication. Summaries may render before the body. |
| [Feeds](../src/content/seo/feeds.cr) and [search](../src/content/search.cr) | Reuse `page.content` where present. For warm or streaming builds keep `render_body_cached` with the same raw input and fallback hook context. No TOC allocation. |
| [`markdownify`](../src/content/processors/filters/html_filter.cr) | Bare Markdown, site `safe` and `smart_punctuation`, safe nested shortcode placeholders and the existing Crinja autoescape return type. No page extensions, generated IDs or highlighting. |
| [Content graph](../src/core/build/builder/content_graph.cr) | After its own shortcode, wikilink and math handling, stream resolved link destinations and raw HTML to the existing visitor. Skip image subtrees. Only inspect raw HTML links outside safe mode. No templates or HTML generation. |
| [Deadlink scanner](../src/cli/commands/tool/deadlink_command/scanner.cr) | Replace `Markd::Utils.decode_entities_string` with a tested destination decoder. Preserve scanner order, path handling and fragment checks. |
| [InlineMarkdown](../src/content/processors/inline_markdown.cr) | Table cells, definitions and footnote bodies have their own restricted grammar, escaping and flags. Freeze this profile before sharing inline rules. |

### First integration

```text
page pipeline
  -> Processor::Markdown.render[_with_anchors]
     -> TableParser.process -> MarkdownExtensions.preprocess (when configured)
     -> render_document
        -> existing plain_blocks if eligible
        -> selected general parser -> renderer
     -> untrust in safe mode -> configured postprocess
     -> lazy images, heading IDs and optional TOC -> emoji -> optional anchors
  -> placeholder restoration and site-specific URL and image work
```

The boundary accepts the **prepared string**, frozen options, optional
`HookRenderContext` and heading labels. Replace the internal `headings_done`
boolean with an enum only when a second implementation needs it. `NeedsScan`
is the conservative result. `FinalIds` is valid only when all headings already
have their final IDs, no later step can introduce headings and the caller
requested no TOC. Keep the standalone `SyntaxHighlighter.render` contract,
which emits headings without injected IDs.

Introduce `Hwaro::Content::MarkdownEngine` in `src/content/markdown_engine.cr`
with explicit, ordered requires. Its grammar depends on strings, value types
and pure utilities. Put the adapter to Hwaro models, hooks, diagnostics and
highlighting under `src/content/processors/`. Keep Markd types inside the legacy
adapter. Use ordinary Crystal calls and enum dispatch, with one engine choice
per document.

| Proposed operation | Contract |
| --- | --- |
| `parse_blocks(source, grammar, scratch) -> BlockIndex` | Retain the source and compact block and definition tables for one render. No hooks, logging or file reads. |
| `visit(index, profile, sink, scratch)` | Walk blocks in source order. Resolve one inline leaf at a time. Pass borrowed spans and typed payloads to a concrete sink. The visitor owns traversal and image-alt suppression. |
| `HtmlSink.finish -> {html, heading_state}` | Page or bare HTML. Only the page adapter invokes render hooks and highlighters. Return owned strings. |
| `TargetSink` | Yield destinations and raw HTML ranges to the graph caller. Resolve references identically to HTML. Skip child events for images. |

Keep HTML and link extraction separate consumers. Search text currently derives
from rendered output, including hooks and shortcodes. Defer a plain-text sink
until a consumer specifies those semantics.

## Parser design

### Storage and lifetime

* A `Span` holds half-open `Int32` byte offsets into one retained Crystal
  `String`. Use checked arithmetic for offsets and `Int64` for aggregate sizes.
  Validate UTF-8 once. Keep byte offsets separate from indentation columns
  (tabs expand to four-column stops) and Unicode delimiter classification.
* A `Block` stores a kind, source span, exclusive subtree end index and a
  payload index. Keep uncommon data in typed arrays, for example list marker,
  start and tightness, fence info, and heading level. Append in opening order
  and patch the end index on close. Skip a subtree in constant time.
* A contiguous paragraph borrows one span. A quote or list can remove a
  different prefix from every line. Store its content as a run of spans with
  logical newlines and any partial-tab padding. A cursor decodes across runs.
  Normalize CRLF, CR and NUL according to the compatibility tests without
  losing the original byte range. Materialize a leaf only for APIs requiring
  contiguous text, such as a hook capture or code highlighter.
* A render owns its scratch buffers. Start with per-call storage and reuse
  delimiter, bracket and token arrays across leaves. Never store a slice in
  `Page`, TOC entries, warnings, caches or a shared class variable. If profiling
  justifies pooling later, bound retained capacity and lease a separate buffer
  for nested renders. Release it in `ensure`. Fibers can yield inside a hook.
* Initially offsets refer to the exact prepared input. Report a file position
  only with a valid mapping. Keep an origin segment for pass-through bytes,
  a source anchor for generated nodes, and an unknown origin for unmapped
  replacements. Do not turn offsets after include expansion into file offsets.

### Block and inline passes

1. **Scan lines.** Advance by byte with a stack of open containers. Match
   continuations first. Honor literal fence and raw HTML termination, quote
   prefixes, list indentation and lazy continuation. At a paragraph boundary
   resolve setext underlines before thematic breaks and thematic breaks before
   list markers. Check the ordered marker shape before parsing its value.
   Preserve blank lines for tight vs loose lists. Close open blocks at EOF.
2. **Finalize definitions.** Parse valid leading reference definitions from
   paragraphs, retain any remaining body, normalize labels once and keep the
   first definition. Resolve full, collapsed and shortcut references only
   after the whole document has been indexed. Keep footnote numbering separate
   and use first-reference order.
3. **Tokenize a leaf.** Copy ordinary text in runs up to ASCII trigger bytes.
   Consume escapes and opaque code spans before matching inline markup.
   Resolve entities, autolinks, inline HTML, soft and hard breaks, links and
   images. Track bracket openers and deactivate nested link candidates when
   a link closes. Store matched boundaries as token indexes. Unmatched
   delimiters remain literal.
4. **Resolve delimiters and emit.** Classify flanking with Unicode punctuation
   and whitespace. Track opener floors by delimiter, opener eligibility and
   run length modulo three. Resolve emphasis inside link labels at their
   boundary. Apply smart punctuation only when enabled. Emit iteratively into
   one builder with a capped initial size, then reset the leaf. Capture child output only
   for consumers that need it.

Target memory is proportional to the block and definition index, discontiguous
line spans, largest live leaf and final output. Test the worst case of one
document-sized paragraph. For repeated unmatched backticks, quotes, angle
brackets and reference openers, cache failed searches or advance a monotone
cursor. Require every loop to consume input, finalize a frame or terminate.
Measure work with counters under input doubling as well as elapsed time.

### First end-to-end example

This fixture exercises forward resolution, URI preservation and two different
titles with one slug. Under `safe = true` and no anchor links the body

```markdown
## A & B
See [this][ref].
## A B

[ref]: /guide/?q=a%2Fb&lang=ko "Guide"
```

must produce these bytes, including the final newline.

```html
<h2 id="a-b">A &amp; B</h2>
<p>See <a href="/guide/?q=a%2Fb&amp;lang=ko" title="Guide">this</a>.</p>
<h2 id="a-b-1">A B</h2>
```

The target visitor emits one destination with a literal `&` and the preserved
`%2F`. With TOC collection enabled, expect two level-2 roots, escaped titles
`A &amp; B` and `A B` and permalinks `#a-b` and `#a-b-1`. Turning collection off
must return an empty array with byte-identical HTML.

## Extension and rendering rules

Initially both engines share [TableParser](../src/content/processors/table_parser.cr),
[MarkdownExtensions](../src/content/processors/markdown_extensions.cr) and
[HTML post-processing](../src/content/processors/markdown/html_post.cr). Preserve
their call order. When moving a feature, disable its old pass **before** it
rewrites that input. One representation owns each construct for the entire
document. Never reparse a rendered string to discover new Markdown.

| Stage today | Native ownership and interaction tests |
| --- | --- |
| Tables before containers, definitions and footnotes | Recognize a header and delimiter row with lookahead. Preserve alignment, escaped pipes, code spans, short rows and the restricted inline profile. A table hook receives the same HTML, header and body once. Container content stays Markdown. |
| Stash math, apply fence-aware line rules, expand math | Make code, raw-text regions and formulas opaque where required. Resolve tasks, strike before single-tilde subscript, explicit heading IDs, validated heading/image attributes, ins, mark, sub and sup under their current switches. Tables are always recognized. Strike is active whenever the extension pipeline runs. |
| Admonitions, custom IDs and attributes, footnotes, Mermaid, task classes, external links | Preserve the order, including repeated footnote backrefs and external-link policy over links from every producer. An enabled admonition bypasses the blockquote hook. Mermaid must be distinguished from an ordinary highlighted fence. |
| Final HTML | Apply lazy loading, IDs, optional TOC, emoji and anchor insertion in the current order. Raw HTML or a hook can introduce headings, images or links. Keep the final HTML scan whenever the emitted structure is unknown. |

### Moving tables into the parser

1. Extract the recognition rules behind [the current table tests](../spec/unit/content/processors/table_parser_spec.cr).
   Validate a header and delimiter as a pair before consuming either. A failed
   match leaves the paragraph untouched. Retain quoted table boundaries,
   list indentation, and the current split rules for escaped and code-span pipes.
2. Store alignment once per column and contiguous cell ranges per row.
   During migration, use the same recognizer to drive the old HTML producer.
   Measure recognition separately before changing how cells are emitted.
3. Once the renderer accepts typed tables, visit cells with the restricted
   inline grammar. Treat formulas as opaque spans, resolve footnote references
   in document order, and retain the original text for failed matches. Pass
   HTML to the table hook in its existing order. Keep the conversion bridge
   for the entire table feature until those interactions pass together.
4. In the final path a table without hooks writes to the page builder. Only
   a table hook needs separate header, body and full HTML strings. A document
   without a pipe skips table lookahead entirely.

A useful regression case is `$~~x~~$` next to `~~gone~~` in a table cell.
With math and safe mode enabled the first emits
`<span class="math math-inline">\(~~x~~\)</span>` and the second `<del>gone</del>`.
Preserve both when consolidating passes.

### Hooks and trust

* Keep [`HookRenderContext`](../src/content/processors/render_hooks.cr) and its
  six template contracts (link, image, heading, codeblock, blockquote, table).
  Use the same capture order, default render on template failure, escaping
  mode, warning surface and template read tracking. Preserve the table hook's
  current early evaluation relative to body hooks. Keep code options, filename,
  copy text and `ServerHighlighter` with its existing tokenization limit.
* Route stock and hooked headings through [`HeadingIds.assign`](../src/content/processors/heading_ids.cr).
  Slug the text before emoji substitution, use escaped glossary labels, retain
  explicit duplicate warnings and preserve TOC nesting. Hook-proposed IDs
  and final HTML reconciliation have distinct scopes. Raw headings, comments,
  scripts and custom hook output must keep their current behavior.
* Distinguish source text, source HTML, generated elements and shortcode
  references. The bridge must preserve the existing marked-tag balance and
  placeholder rules in safe mode. When migrating producers, replace marks with
  typed nodes or side-table indexes issued by the owning adapter. A matching
  string in author input cannot establish trust. Retain `MarkdownAttributes`
  parsing, event-handler filtering and merge order. Escape text and attribute
  values at the final context boundary.
* Normalize a destination once, preserve escaped reserved bytes and apply
  the existing safe URL policy before rendering or calling a hook. Preserve
  the distinction between an omitted link `href`, an empty image `src` and an
  empty hook destination. In image alt text, suppress nested tags and hooks
  and escape quotes even for inline HTML.

### Regression ledger for removing Markd

Port the assertions to the facade or pure parser before retiring each
[`src/ext/markd_*.cr`](../src/ext/) file. Keep the fixtures even when the patch
disappears. The names below omit the `markd_` prefix and `.cr` suffix.

| Patches | Required behavior |
| --- | --- |
| `inline_perf`, `line_offset_fix` | Byte scanning over ASCII delimiters, long indentation before CJK, tab columns and mixed UTF-8. |
| `list_fix`, `thematic_break_fix`, `closing_fence_fix` | At most nine digits per ordered marker. Match today's limit of 200 list/quote openings per line. Check long runs and exact closer kind, length, indent and trailing whitespace. |
| `regex_stack_fix`, `smart_quote_fix` | Iterative scanning for long HTML attributes, destinations, titles, labels and ticks. Bound repeated failed searches, preserve smart quote behavior and delimiter rule of three. |
| `entity_fix`, `link_label_fix`, `uri_fix` | Bounded HTML5 named and numeric entities, unknown names as text, one-character reference labels, percent escapes, UTF-8 and query strings. |
| `unsafe_image_fix`, `image_alt_html_fix` | Safe-mode image destinations, alt quoting and nested raw HTML in both modes. |
| `shortcode_placeholder_line` | A standalone placeholder is a block. A placeholder followed by prose keeps the paragraph context. |

Keep `TableParser::MAX_FILLED_CELLS` (200,000 added cells per document) and
the restricted inline profile's destination and title limits. Test at and
around each limit. Malformed markup follows the existing literal or recovery
rules. An internal invariant failure must surface through the normal build or
serve error path with page context. Never retry failed parsing with weaker
safety settings.

## Migration and rollback

1. **Freeze output.** Introduce an internal adapter for the existing path and
   run it through the facade with no behavior changes. Start with the example
   above, the patch ledger and the current processor, hook and build specs.
   Keep an independently built baseline binary. Generate expected HTML from
   reviewed samples once. Never refresh expected files as part of a test.
2. **Build the core off the default path.** Implement the block index, reference
   table, inline resolver and stock HTML sink. Exercise the first example, then
   expand by block and inline family. Run the general parser on the prose corpus
   directly so the fast path cannot hide gaps. Run the same cases through the
   fast path as a separate assertion.
3. **Integrate at the prepared-string boundary.** Cover both safe modes, smart
   punctuation, highlighting, raw HTML and all hooks. Introduce a private
   `HWARO_MARKDOWN_ENGINE=markd|native` trial selector only after these work.
   Read it once per process, including library, graph and tool entry points.
   Default to `markd`. Reject unknown values. In tests the native path must
   report any unsupported operation. Silent fallback would distort the results.
4. **Migrate extensions.** Start with tables and the restricted cell profile.
   Preserve table-hook order and cell math and footnotes before deleting the
   HTML conversion step. Next move containers, definitions, footnotes, math
   and inline rules in dependency order. Keep the old extension chain together
   for the legacy selector. A migrated feature must pass interactions with the
   remaining legacy stages. Keep coupled features together if there is no
   lossless intermediate representation.
5. **Finish all consumers.** Switch the bare filter, graph visitor, destination
   decoder and remaining inline callers. Verify the HTML5 entity table against
   supported named and numeric cases before dropping Markd's lookup data.
   Check each entry point without Markd on its call path. Run the full gates
   below before proposing a default change.
6. **Switch and observe.** Keep `markd` selectable for a release after the
   default changes. On regression, restart with `markd` and verify a full
   rebuild against the baseline. Remove the selector, legacy adapter, traced
   Markd probes, requires, patches and shard only in a later change. Keep the
   general benchmark and behavior tests. Regenerate `shard.lock` and run
   `just nix-update`. Document released behavior and rollback in both languages.

### Cache and side effects

Key the [persistent config checksum](../src/core/build/phases/initialize.cr)
and [body memo](../src/content/processors/markdown.cr) by a stable pair such
as `native:1` or `markd:1` before enabling trials. Bump the revision when
output changes. Preserve the existing security-policy suffix and bump it for
security changes. Include the engine in any additional memo that stores
rendered Markdown. Tokenizer-only caches can keep their own keys.

Preserve existing option, highlighter, hook registry, autoescape and page
identity fingerprints, cache budgets and reset points. Do not cache parsed
documents between builds. Test warm cache reuse within an engine and forced
recomputation across `markd → native → markd`. A change of engine requires a
new `serve` process. A site config reload must still pick up all Markdown flags.

Compare engines in separate processes with isolated build directories, fixed
clocks where needed and identical input snapshots. Capture output, warning
order per page, hook calls, template dependencies and recorded page reads.
Never run both renderers against the same live page. An early table hook can
already have read site data before the general parser runs. Never switch
engines after hook evaluation or invoke a hook again for diagnostics.

## Acceptance criteria

**Compatibility takes precedence.** Run the [CommonMark 0.31.2 examples](https://spec.commonmark.org/0.31.2/)
against a bare profile with page extensions and IDs disabled. Pin the example
data, provenance and checksum in the test tooling. Record the legacy result
and expected native result by example ID for every known deviation. Track
supported GFM features separately. A standards improvement that changes shipped
HTML requires a separate reviewed change. No new unexplained differences.

| Gate | Evidence required before changing the default |
| --- | --- |
| Published output | `just check`, `just test` with a rebuilt binary and `just verify --serve --deploy` against fixed main. Compare all HTML bytes, TOC trees, warnings, links, feeds, search, graph and deadlink reports. Require zero unexplained differences and zero unreported legacy calls. |
| Interaction | Exercise safe and raw HTML, smart mode, TOC and anchors, client/server highlighting, hooks with autoescape on/off, nested shortcodes, emoji in headings, tables with math and repeated notes, and raw headings alongside generated ones. Include malformed inputs, CRLF, NUL, Hangul, NFC/NFD and emoji. |
| Stability | Differential fuzzing with recorded seeds and minimized regression cases. Test long unmatched runs, deep containers, very wide tables and large code blocks under time and memory bounds. Repeated parallel builds and `serve` edits must stay deterministic, recover after errors and release large temporary buffers. |
| Processor cost | Proposed targets on **each** of docs and `harsh` after extension migration are ≥30% less render time and ≥40% fewer allocated bytes. Preserve the plain fast path. Use the uninstrumented script, identical compiler options and alternating process order. |
| Site cost | Use [`just verify-perf`](../scripts/benchmark_build.py) with one and four workers for cold and warm builds. Also measure startup to `hwaro serve: ready`, edit to first changed HTTP body, peak RSS and retained RSS after 100 alternating small/large edits. Check warm feeds, search, streaming, config reload and failed-edit recovery. |

For site timings, plain prose and memory, investigate any median regression
above 3% and repeat on an idle host. Use at least 15 paired samples, report
spread and p95 on longer runs, and block the switch on a reproducible regression.
Separate live memory from cumulative allocation. A faster parser alone is
insufficient evidence for switching. If the cost targets remain out of reach,
keep the current default and land independently verified improvements such as
faster table detection.
