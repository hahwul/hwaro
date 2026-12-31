# Shortcode processing module extracted from Builder
#
# Handles Jinja2/Crinja-style shortcode expansion in content:
# - Block shortcodes:  {% name(args) %}body{% end %}   or   {% name(args) %}body{% endname %}
# - Explicit calls:    {{ shortcode("name", args) }}
# - Direct calls:      {{ name(args) }}
#
# Both bare {% end %} and named {% endNAME %} closers are supported (localized normalization).
#
# Shortcodes inside fenced code blocks (``` / ~~~) are left untouched
# so documentation can show literal `{{ ... }}` examples safely.

require "crinja"
require "digest/sha256"
require "../../utils/code_spans"
require "../../utils/logger"
require "../../content/processors/fence_tracker"
require "../../content/processors/inline_markdown"
require "./builtin_shortcodes"

module Hwaro
  module Core
    module Build
      module ShortcodeProcessor
        # Quoted values accept backslash escapes (`\"`, `\'`, `\\`) so a caption
        # or title can contain the same quote character that delimits it. Without
        # `(?:[^"\\]|\\.)*`, `caption="The \"big\" reveal"` matched only up to the
        # first escaped quote: the value silently became `The \` and the rest of
        # the argument list was mis-split.
        #
        # The quoted loops are possessive, here and in BLOCK_OPEN_RE: a value
        # reads one way only (a `\` always takes the next character, anything
        # else but the quote stands alone), so no shorter read can end on the
        # closing quote. Backtracking kept one JIT frame per character, and a
        # 50 KB value (a base64 data URI) failed the build with "JIT stack
        # limit reached".
        SHORTCODE_ARGS_REGEX  = /(\w+)\s*=\s*(?:"((?:[^"\\]++|\\.)*+)"|'((?:[^'\\]++|\\.)*+)'|([^,\s]+))/
        MAX_SHORTCODE_NESTING = 5
        # Each value parses one way only — a quoted value when its closing
        # quote is followed by a separator or the next `key=`, otherwise an
        # unquoted run (so `title='Don't'` still opens the block) — and the
        # separators are possessive. With either free to split differently,
        # a failing tag (ten quoted args and a stray word, or a URL with a
        # long query string and a `%`) backtracked exponentially into
        # PCRE2's match limit, and the Regex::Error aborted the build.
        BLOCK_OPEN_RE = /\{\%\s*([a-zA-Z_][\w\-]*)\s*(?:\((.*?)\)|((?:\w+\s*=\s*(?>"(?:[^"\\]++|\\.)*+"(?=[\s,%]|\w+\s*=)|'(?:[^'\\]++|\\.)*+'(?=[\s,%]|\w+\s*=)|[^,%\s]++)\s*+,?\s*+)*))\s*\%\}/
        # Support both bare {% end %} and named {% endNAME %}.
        BLOCK_CLOSE_RE = /\{\%\s*end(?:\s+[a-zA-Z_][\w\-]*)?\s*\%\}/i
        # Broader close matcher for the outer fence loop's block pairing: it
        # must recognize every closer the normalization step collapses to
        # `{% end %}` — bare `{% end %}` and named `{% endNAME %}` / `{% end NAME %}`
        # with OR without a space — so it stays balanced against BLOCK_OPEN_RE
        # (which also matches `{% endalert %}` as an opener). Without the no-space
        # form, openers would never pair off and fence protection would
        # silently break for the rest of the document.
        BLOCK_ANY_CLOSE_RE = /\{\%\s*end[\s\w\-]*\%\}/i

        # Placeholder left in the content stream for each rendered shortcode
        # before Markdown runs. HTML-comment form so CommonMark treats it as
        # an HTML block (type 2) when on its own line — otherwise block-level
        # shortcode output ends up wrapped in a stray <p>. Inline usage still
        # works because comments are preserved verbatim inside paragraphs.
        # The %d is substituted with the placeholder index at emit time, and
        # the regex is used by `replace_shortcode_placeholders` after Markdown.
        SHORTCODE_PLACEHOLDER_PREFIX = "<!--HWARO-SHORTCODE-PLACEHOLDER-"
        SHORTCODE_PLACEHOLDER_SUFFIX = "-->"
        # The matching regex lives in InlineMarkdown, which must stash the
        # comment before its HTML.escape pass (a spec pins the alias against
        # PREFIX/SUFFIX so the two can't drift).
        SHORTCODE_PLACEHOLDER_RE = Content::Processors::InlineMarkdown::SHORTCODE_PLACEHOLDER_RE

        # With raw HTML tracking off, FenceTracker can only enter code at
        # a triple delimiter or an indent of at least four columns. Leave
        # tabs and quote/list containers with '>' to the tracker, which
        # computes their columns. Inline backticks still need CodeSpans.
        private def may_have_code_blocks?(content : String) : Bool
          Utils::ByteScan.includes?(content, "```") ||
            Utils::ByteScan.includes?(content, "~~~") ||
            Utils::ByteScan.includes?(content, "\t") ||
            Utils::ByteScan.includes?(content, ">") ||
            content.includes?("    ")
        end

        # Fast pre-filter used by the render hot path (see render.cr).
        # Returns true only when {{ or {% appear *outside* fenced code blocks
        # (``` / ~~~) and *outside* inline code spans. This lets us skip the
        # expensive build_template_variables + full shortcode processing for
        # the very common case of documentation pages that only show literal
        # shortcode examples inside code regions.
        def content_may_contain_shortcodes?(content : String) : Bool
          # Whole-document probes: memchr-anchored, not the stdlib's Rabin-Karp.
          return false unless Utils::ByteScan.includes?(content, "{{") || Utils::ByteScan.includes?(content, "{%")

          return true unless Utils::ByteScan.includes?(content, "`") || may_have_code_blocks?(content)

          # FenceTracker (shared with the table/definition/math walkers and,
          # critically, process_shortcodes_jinja below) so the skip decision
          # and the actual expansion can never disagree about what's fenced.
          # Every shortcode walker passes `raw_html_code: false`: shortcodes
          # expand inside raw <pre>/<script>/<textarea> blocks, which only
          # the Markdown extensions treat as opaque.
          tracker = Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)

          content.each_line(chomp: false) do |line|
            next if tracker.fence_line?(line)

            # Outside fence: check whether any {{ or {% survives inline-code stripping
            if Utils::ByteScan.includes?(line, "{{") || Utils::ByteScan.includes?(line, "{%")
              if !Utils::ByteScan.includes?(line, "`") || has_shortcode_token_outside_inline_code?(line)
                return true
              end
            end
          end

          false
        end

        private def has_shortcode_token_outside_inline_code?(line : String) : Bool
          pos = 0
          Utils::CodeSpans.each(line) do |start, _, finish|
            before = line.byte_slice(pos, start - pos)
            return true if before.includes?("{{") || before.includes?("{%")

            pos = finish
          end

          tail = line.byte_slice(pos)
          tail.includes?("{{") || tail.includes?("{%")
        end

        # Match options for a loop of matches over `text`: PCRE2 re-validates
        # the UTF-8 of the whole subject on every match call, so a text with
        # thousands of tags paid O(text) per tag. Validate once instead;
        # invalid text keeps the check, and PCRE2's own error for it.
        private def utf_checked_once(text : String) : Regex::MatchOptions
          text.valid_encoding? ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
        end

        # Process shortcodes in content (Jinja2/Crinja style)
        # Supports two syntax patterns:
        # 1. Explicit: {{ shortcode("name", arg1="value1", arg2="value2") }}
        # 2. Direct:   {{ name(arg1="value1", arg2="value2") }}
        private def process_shortcodes_jinja(content : String, templates : Hash(String, String), context : Hash(String, Crinja::Value), shortcode_results : Hash(String, String)? = nil, crinja_env_override : Crinja? = nil, template_cache_override : Hash(UInt64, Crinja::Template)? = nil, warnings : Array(String)? = nil) : String
          # Avoid processing shortcodes inside fenced code blocks (``` / ~~~),
          # so documentation can show literal `{{ ... }}` examples safely.
          # Fence semantics come from the shared CommonMark-faithful
          # FenceTracker (indent rules, closer-length rule, backtick-in-info
          # rule) — the previous ad-hoc regex opened on indented ``` (literal
          # text in CommonMark) and never closed on a longer closer run,
          # desyncing fence state for the rest of the document.
          map_shortcode_chunks(content) do |chunk|
            process_shortcodes_in_text(chunk, templates, context, shortcode_results, crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, warnings: warnings)
          end
        end

        # The fence walk of `process_shortcodes_jinja`, shared with the
        # include pass (`expand_includes`) so both agree on what is fenced:
        # fence lines pass through verbatim, every run of lines between them
        # is replaced by the block's result.
        private def map_shortcode_chunks(content : String, & : String -> String) : String
          return yield content unless may_have_code_blocks?(content)

          # Keep byte ranges into the original source until a fence
          # actually splits it. A single chunk needs no output buffer.
          output = nil
          start = offset = 0
          tracker = Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)
          # Lines that live inside a block-shortcode body. While inside one
          # we must NOT treat a fence line as a buffer boundary, otherwise a
          # block shortcode whose body contains a fenced code block gets
          # split across chunks and its `{% name %}` / `{% end %}` tags leak
          # as literal text.
          #
          # The map is computed up front because the answer needs
          # look-ahead: only a MATCHED opener/closer pair opens a body. The
          # running depth counter this replaced had no way to know, so an
          # opener the author never closed pinned the depth above zero for
          # the rest of the page — the tracker was never fed again, every
          # later fenced `{{ … }}` example expanded, and the parser escaped the
          # resulting placeholder comment inside `<pre><code>` where the
          # post-Markdown restore pass can no longer find it (the raw
          # HWARO-SHORTCODE-PLACEHOLDER token then shipped in the HTML,
          # the feed and the search index).
          body_lines = block_body_lines(content)
          raw_lines = raw_block_lines(content)
          line_no = 0

          content.each_line(chomp: false) do |line|
            in_body = body_lines[line_no]? || false
            in_raw_region = raw_lines[line_no]? || false
            line_no += 1

            # Fence lines flush the pending chunk and pass through
            # verbatim. The tracker is only fed outside block-shortcode
            # bodies: a fence inside a block body is part of the body, not
            # a chunk boundary (block_body_lines already guarantees the
            # fences inside a body are balanced, so the tracker resumes in
            # the same state on the far side).
            if !in_body && tracker.fence_line?(line) && !in_raw_region
              output ||= String::Builder.new(content.bytesize)
              output << yield content.byte_slice(start, offset - start)
              output << line
              start = offset + line.bytesize
            end
            offset += line.bytesize
          end

          return yield content unless output
          output << yield content.byte_slice(start)
          output.to_s
        end

        # Line map for the fence loop above: `true` for every line inside a
        # MATCHED `{% name %}` … `{% end %}` body — the opener's own line is
        # false and the closer's line is true, the same window the running
        # depth counter used to cover. Empty when the content carries no
        # block tags at all (the common case; the whole scan is skipped).
        #
        # Pairing is a stack, exactly like the block parser: openers push,
        # closers pop, and any opener still on the stack at EOF is UNMATCHED.
        # `process_block_shortcodes` emits an unmatched opener as literal
        # text, so it must not open a body here either — otherwise one
        # forgotten `{% end %}` turns off fenced-code protection for the rest
        # of the page.
        #
        # Lines the shared FenceTracker calls fenced-code content are never
        # scanned: a `{% end %}` shown inside a ``` example is documentation,
        # not a closer. (The old loop honored that only at depth 0, which is
        # exactly how a fenced example came to close a real opener.)
        private def block_body_lines(content : String) : Array(Bool)
          return [] of Bool unless Utils::ByteScan.includes?(content, "{%")

          open_lines = [] of Int32
          pairs = [] of Tuple(Int32, Int32)
          line_count = each_block_tag(content, Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)) do |line_no, opener|
            if opener
              open_lines << line_no
            elsif opened = open_lines.pop?
              # A closer with nothing open is stray — the block parser emits
              # it as literal text too.
              pairs << {opened, line_no} if line_no > opened
            end
          end

          return [] of Bool if pairs.empty?

          # Difference array, one slot past the last line so a closer on the
          # final line still has somewhere to decrement. Prefix-summing it
          # marks every covered line in one pass, nesting included.
          deltas = Array(Int32).new(line_count + 1, 0)
          pairs.each do |(opened, closed)|
            deltas[opened + 1] += 1
            deltas[closed + 1] -= 1
          end

          depth = 0
          body_map = Array(Bool).new(line_count, false)
          line_count.times do |i|
            depth += deltas[i]
            body_map[i] = depth > 0
          end
          body_map
        end

        # The shortcode block tags of `content` outside fenced code, in order:
        # yields each one's line and whether it opens. Returns the line count.
        # `tracker` carries fence state, so a text cut in two can be walked
        # as one.
        private def each_block_tag(content : String, tracker : Content::Processors::FenceTracker, & : Int32, Bool ->) : Int32
          line_count = 0
          content.each_line(chomp: false) do |line|
            line_no = line_count
            line_count += 1
            next if tracker.fence_line?(line)

            # Inline code spans are masked first: a literal `{% alert %}` in
            # backticks must not count as an opener.
            scan_line = line.includes?('`') ? mask_inline_code(line)[0] : line

            # Crinja control tags (`{% set %}`, `{% if %}`/`{% endif %}`, …)
            # are ignored — pairing them would desync the map (an unbalanced
            # `{% set %}` would swallow a later `{% end %}`). Classification
            # is EXACT-keyword (control_tag_open? / shortcode_closer?), the
            # same rules as the block parser below — the prefix regex once
            # used here treated `-`/`(` as word boundaries, so a shortcode
            # named `include-code` counted as a control tag and its fenced
            # body split at the fence line.
            scan_line.scan(BLOCK_OPEN_RE) do |m|
              next if control_tag_open?(m) || BLOCK_ANY_CLOSE_RE.matches?(m[0])
              yield line_no, true
            end
            scan_line.scan(BLOCK_ANY_CLOSE_RE) do |m|
              yield line_no, false if shortcode_closer?(m[0])
            end
          end
          line_count
        end

        # How many block shortcodes are open where `head` ends and closed in
        # `tail` — a `<!-- more -->` summary cut inside their bodies needs
        # that many closers, or the openers ship as literal text.
        private def blocks_open_across(head : String, tail : String) : Int32
          return 0 unless Utils::ByteScan.includes?(head, "{%")
          tracker = Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)
          open = 0
          each_block_tag(head, tracker) { |_, opener| open = opener ? open + 1 : Math.max(open - 1, 0) }
          inner = 0
          closed = 0
          each_block_tag(tail, tracker) do |_, opener|
            break if open == 0
            if opener
              inner += 1
            elsif inner > 0
              inner -= 1
            else
              open -= 1
              closed += 1
            end
          end
          closed
        end

        # Matched raw blocks must stay in one processing chunk so
        # `mask_raw_blocks` can protect the whole region. Fences inside raw
        # content still feed the tracker, but do not flush that chunk; the
        # tracker then resumes in the correct state after `{% endraw %}`.
        private def raw_block_lines(content : String) : Array(Bool)
          return [] of Bool unless Utils::ByteScan.includes?(content, "{%")

          tracker = Content::Processors::FenceTracker.new(footnote_bodies: true)
          open_line : Int32? = nil
          pairs = [] of Tuple(Int32, Int32)
          line_count = 0

          content.each_line(chomp: false) do |line|
            line_no = line_count
            line_count += 1
            in_fence = tracker.fence_line?(line)
            scan_line = line.includes?('`') ? mask_inline_code(line)[0] : line
            next if in_fence && open_line.nil?

            scan_line.scan(RAW_TAG_RE) do |match|
              tag = match[1]
              if tag == "raw"
                open_line ||= line_no
              elsif opened = open_line
                pairs << {opened, line_no}
                open_line = nil
              end
            end
          end

          return [] of Bool if pairs.empty?

          deltas = Array(Int32).new(line_count + 1, 0)
          pairs.each do |(opened, closed)|
            deltas[opened] += 1
            deltas[closed + 1] -= 1
          end

          depth = 0
          raw_map = Array(Bool).new(line_count, false)
          line_count.times do |i|
            depth += deltas[i]
            raw_map[i] = depth > 0
          end
          raw_map
        end

        private def process_shortcodes_in_text(content : String, templates : Hash(String, String), context : Hash(String, Crinja::Value), shortcode_results : Hash(String, String)? = nil, crinja_env_override : Crinja? = nil, template_cache_override : Hash(UInt64, Crinja::Template)? = nil, depth : Int32 = 0, warnings : Array(String)? = nil) : String
          # Inline code spans (`…`, ``…``) are opaque to the shortcode
          # processor — running shortcodes inside `<code>` would both
          # change the visible source the author meant to display and
          # leak placeholder comments into the rendered HTML / search
          # index after Markdown HTML-escapes them inside `<code>`.
          # Mirror the protection that fenced code blocks already get
          # in `process_shortcodes_jinja`.
          #
          # The spans are MASKED (swapped for opaque tokens), not split out
          # into separate chunks: splitting broke any block shortcode whose
          # body contained a code span, because `{% name %}` and `{% end %}`
          # landed in different chunks and both leaked as literal text.
          # Tokens are restored on the shortcode body/args right before
          # rendering and on the final text before returning.
          spans = [] of String
          masked, spans = mask_inline_code(mask_body_fences(content, spans), spans)
          # `{% raw %}` regions get the same treatment, for the same reason:
          # they are the construct an author uses to SHOW shortcode syntax
          # outside a code fence (see `mask_raw_blocks`).
          masked = mask_raw_blocks(masked, spans)
          masked = mask_html_comments(masked, spans)
          unless templates.has_key?("shortcodes/glossary")
            masked = mask_glossary_code_examples(masked, spans)
          end
          processed = process_shortcodes_in_chunk(masked, templates, context, shortcode_results, crinja_env_override, template_cache_override, depth, spans, warnings)
          processed = processed.gsub(BRACE_BEFORE_LITERAL_RE) { %( {{- "#{$1}" }}) } if shortcode_results.nil?
          unmask_inline_code(processed, spans)
        end

        # What `literal_template_text` writes, right after a `{` of the layout
        # (`.a{{{ rules() }}`): the three braces would open the tag one too
        # early. The space keeps them apart and `-` takes it out again.
        BRACE_BEFORE_LITERAL_RE = /(?<=\{)\{\{ "([{%#])" \}\}/

        # Keep the built-in glossary literal in raw HTML examples as well as
        # Markdown code spans. Other shortcodes can still populate raw HTML.
        # A call that never closes its argument list stays literal too:
        # requiring `)` let `{{ glossary("term" }}` inside `<code>` consume
        # the next well-formed call on the same line.
        GLOSSARY_CODE_RE = /<(?<tag>pre|code)(?=[\s>])(?:[^"'<>]|"[^"]*"|'[^']*')*>.*?<\/\k<tag>[ \t]*>/im
        GLOSSARY_CALL_RE = /\{\{\s*(?:glossary\b|shortcode\s*\(\s*["']glossary["']).*?\}\}/

        private def mask_glossary_code_examples(content : String, spans : Array(String)) : String
          return content unless Utils::ByteScan.includes?(content, "glossary") && content.includes?('<')
          content.gsub(GLOSSARY_CODE_RE) do |code|
            code.gsub(GLOSSARY_CALL_RE) do |call|
              spans << call
              "\x00HWARO-INLINE-CODE-#{spans.size - 1}\x00"
            end
          end
        end

        # Token format for masked inline code spans. NUL bytes cannot appear
        # in markdown source, so the token can never collide with real text.
        INLINE_CODE_MASK_RE = /\x00HWARO-INLINE-CODE-(\d{1,9})\x00/

        # A span may wrap onto the next line, as a hard-wrapped paragraph
        # does, but never across a blank line or into a fence line: a call on
        # the first line of a wrapped span was expanded while the parser rendered
        # the span as `<code>`, leaking the escaped placeholder comment into it.
        private def mask_inline_code(content : String, spans : Array(String) = [] of String) : {String, Array(String)}
          masked = Utils::CodeSpans.gsub(content, :paragraph) do |span, _|
            spans << span
            "\x00HWARO-INLINE-CODE-#{spans.size - 1}\x00"
          end
          {masked, spans}
        end

        # Fenced code inside a block-shortcode body. The chunk walk only
        # splits at fences OUTSIDE bodies, so a body's ``` example reached the
        # block parser as live text: a `{% alert %}…{% end %}` shown in a
        # note's fence paired as a nested block and expanded, and its
        # placeholder shipped HTML-escaped inside `<pre><code>`. Same rule as
        # the include pass (`expand_include_lines`): a tracker fed only body
        # lines decides what is fenced. Runs before inline-code masking, whose
        # spans may start inside a fence line and hide it from the tracker;
        # lines ride the shared span array with their newline left outside.
        private def mask_body_fences(content : String, spans : Array(String)) : String
          return content unless Utils::ByteScan.includes?(content, "```") || Utils::ByteScan.includes?(content, "~~~")
          body_lines = block_body_lines(content)
          return content if body_lines.empty?
          tracker = Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)
          String.build(content.bytesize) do |io|
            content.each_line(chomp: false).with_index do |line, i|
              unless (body_lines[i]? || false) && tracker.fence_line?(line)
                io << line
                next
              end
              # The line ending (CRLF too) stays outside the mask, where
              # `body.strip` can still trim it.
              text = line.chomp
              spans << text
              io << "\x00HWARO-INLINE-CODE-" << spans.size - 1 << "\x00"
              io << line.byte_slice(text.bytesize)
            end
          end
        end

        private def unmask_inline_code(text : String, spans : Array(String)) : String
          return text if spans.empty?
          return text unless text.includes?('\u{0}')
          # to_i? (not to_i): a counterfeit token whose digit run overflows
          # Int32 would otherwise raise ArgumentError and abort the render.
          text.gsub(INLINE_CODE_MASK_RE) { |tok| $1.to_i?.try { |i| spans[i]? } || tok }
        end

        # A `{% raw %}` … `{% endraw %}` region. Accepts the whitespace-control
        # forms (`{%- raw -%}`) and the spaced closer (`{% end raw %}`) Crinja
        # itself accepts, and spans lines.
        #
        # Single source of truth for both shortcode entry points: the template
        # path hides these regions in `mask_template_literals`
        # (phases/render.cr) before Crinja parses a template, and the content
        # path hides them in `mask_raw_blocks` below. The same example written
        # in a template and in a markdown body has to survive identically, so
        # the two must never disagree about where a raw block starts and ends.
        RAW_BLOCK_RE = /\{\%-?\s*raw\s*-?\%\}.*?\{\%-?\s*end\s*raw\s*-?\%\}/m
        # The single tags of RAW_BLOCK_RE, for `raw_block_lines`. Must stay
        # case-sensitive like it: a region this marks but `mask_raw_blocks`
        # does not mask loses its fence protection.
        RAW_TAG_RE = /\{\%-?\s*(raw|end\s*raw)\s*-?\%\}/

        # Hide `{% raw %}` regions from the shortcode passes.
        #
        # A raw block is how an author shows shortcode syntax outside a code
        # fence, and the shortcode passes had no notion of it: only the TAGS
        # were classified as Crinja control keywords, nothing suppressed the
        # region BETWEEN them. `{% raw %}{{ youtube("x") }}{% endraw %}` in a
        # markdown body shipped a rendered iframe instead of the example, and a
        # raw block naming a shortcode hwaro doesn't know shipped
        # `<!-- hwaro: missing shortcode 'x' -->` plus a bogus build warning —
        # the documented construct destroying the very text it exists to
        # protect. Markdown content is never rendered through Crinja, so the
        # tags themselves stay literal text exactly as they do today (that is
        # already what a non-call-shaped `{% raw %}Use {{ page.title }}{% endraw %}`
        # produces); what changes is only that the region between them is no
        # longer expanded.
        #
        # Regions ride the SAME span array as inline code so that every restore
        # point already in place covers them: this method's caller unmasks the
        # final text, and `process_block_shortcodes` unmasks a block's body and
        # args before rendering it. Without that second one, a raw block inside
        # a block-shortcode body would leak its mask token into the rendered
        # HTML — which is stashed in `shortcode_results` and never flows back
        # through the caller's unmask.
        #
        # Scanned AFTER inline-code masking, so a backticked `{% raw %}` in
        # prose cannot open a region, and each region is stored with its inner
        # code spans already restored so no token ever nests inside another
        # (unmasking is a single gsub pass).
        #
        private def mask_raw_blocks(content : String, spans : Array(String)) : String
          # Substring probe first: raw blocks are rare and this runs on every
          # chunk of every page.
          return content unless Utils::ByteScan.includes?(content, "raw")
          content.gsub(RAW_BLOCK_RE) do |region|
            # Same token shape `mask_inline_code` emits, so INLINE_CODE_MASK_RE
            # restores both kinds through `unmask_inline_code`.
            spans << unmask_inline_code(region, spans)
            "\x00HWARO-INLINE-CODE-#{spans.size - 1}\x00"
          end
        end

        # HTML comments are opaque too, so a commented-out call stays literal
        # (as a commented-out wikilink does). Expanding one put the
        # placeholder comment, and its `-->`, inside the author's comment and
        # ended it early: the rest of a multi-line `<!-- … -->` rendered as
        # page text, and its closing `-->` as an escaped `--&gt;` no browser
        # reads as a closer, so the comment swallowed the rest of the page.
        # Same token and restore points as `mask_raw_blocks`. A comment
        # holding a literal placeholder is left for `process_block_shortcodes`
        # to drop.
        #
        # A comment runs from `<!--` to the first `-->` after it. Scanned by
        # hand, and stopped at the first opener with no closer (no later one
        # has a closer either): a regex retried from every unclosed `<!--`
        # and scanned to the end of the page each time.
        private def mask_html_comments(content : String, spans : Array(String)) : String
          return content unless start = Utils::ByteScan.byte_index(content, "<!--")
          last = 0
          String.build(content.bytesize) do |io|
            while start && (stop = content.byte_index("-->", start + 4))
              stop += 3
              comment = content.byte_slice(start, stop - start)
              io.write(content.to_slice[last, start - last])
              if comment.includes?(SHORTCODE_PLACEHOLDER_PREFIX)
                io << comment
              else
                spans << unmask_inline_code(comment, spans)
                io << "\x00HWARO-INLINE-CODE-" << spans.size - 1 << "\x00"
              end
              last = stop
              start = Utils::ByteScan.byte_index(content, "<!--", stop)
            end
            io.write(content.to_slice[last, content.bytesize - last])
          end
        end

        # Every `{% end<name> %}` / `{% end <name> %}` closer. Whether a given
        # match is a Jinja control tag (`{% endif %}`) or a shortcode's named
        # closer (`{% endcallout %}`) is decided in code, against
        # CRINJA_CONTROL_KEYWORDS — a regex lookahead cannot do it:
        #
        #   * `(?!if|for|set|call|block|raw|filter|comment|…)` has no word
        #     boundary, so it also rejected every shortcode whose name merely
        #     *starts* with a keyword — `callout`, `iframe`, `setup`, `format`,
        #     `blockquote`, `rawdata`, `withdraw`, … Those closers were never
        #     normalized, the block parser never found a `{% end %}`, and the
        #     raw `{% callout(...) %}…{% endcallout %}` source leaked verbatim
        #     into the published page.
        #   * adding `\b` fixes those but breaks hyphenated names instead
        #     (`{% endinclude-code %}`), since `-` is a word boundary.
        #
        # Shared with `shortcode_scan_needed?` (via `named_closer?`) so the
        # skip decision and the rewrite can never drift apart.
        NAMED_CLOSER_RE = /\{\%\s*end\s*([a-zA-Z_][\w\-]*)\s*\%\}/i

        # Rewrite shortcode named closers to the canonical `{% end %}`, leaving
        # real Jinja/Crinja control closers (`{% endif %}`, `{% endfor %}`, …)
        # untouched.
        private def normalize_named_closers(content : String) : String
          content.gsub(NAMED_CLOSER_RE) do |match|
            CRINJA_CONTROL_KEYWORDS.includes?($1.downcase) ? match : "{% end %}"
          end
        end

        # True when a BLOCK_ANY_CLOSE_RE match closes a shortcode block rather
        # than a Jinja control structure (`{% endif %}`, `{% endfor %}`, …).
        # Bare `{% end %}` is always a shortcode closer; named closers are
        # classified against CRINJA_CONTROL_KEYWORDS exactly, mirroring
        # normalize_named_closers.
        private def shortcode_closer?(tag : String) : Bool
          if m = NAMED_CLOSER_RE.match(tag)
            !CRINJA_CONTROL_KEYWORDS.includes?(m[1].downcase)
          else
            true
          end
        end

        # True when `text` carries at least one shortcode named closer (i.e.
        # one that `normalize_named_closers` would actually rewrite).
        private def named_closer?(text : String, options : Regex::MatchOptions) : Bool
          pos = 0
          while m = NAMED_CLOSER_RE.match_at_byte_index(text, pos, options)
            return true unless CRINJA_CONTROL_KEYWORDS.includes?(m[1].downcase)
            pos = m.byte_begin + m[0].bytesize
          end
          false
        end

        # Matches both shortcode invocation forms handled by
        # process_shortcodes_in_chunk: `{{ shortcode("name", …) }}` and the
        # direct `{{ name(…) }}` call (`shortcode` is itself a name followed
        # by `(`). Used only for the conservative skip pre-check below.
        SHORTCODE_CALL_SCAN_RE = /\{\{\s*[a-zA-Z_][\w\-]*\s*\(/

        # True when `process_shortcodes_in_text(text)` could be anything other
        # than the identity transform. Over-approximates on purpose: a false
        # positive only costs the normal (current) processing pass, while a
        # false negative would skip a real rewrite — so every rewrite the
        # processor can perform must be covered by one of these checks:
        # named-closer normalization, an explicit/direct `{{ name(...) }}`
        # call, or a non-control `{% name %}` block opener.
        def shortcode_scan_needed?(text : String) : Bool
          return false unless Utils::ByteScan.includes?(text, "{{") || Utils::ByteScan.includes?(text, "{%")
          options = utf_checked_once(text)
          return true if named_closer?(text, options)
          return true if SHORTCODE_CALL_SCAN_RE.matches?(text)

          !next_block_open(text, 0, options).nil?
        end

        private def process_shortcodes_in_chunk(content : String, templates : Hash(String, String), context : Hash(String, Crinja::Value), shortcode_results : Hash(String, String)?, crinja_env_override : Crinja?, template_cache_override : Hash(UInt64, Crinja::Template)?, depth : Int32, spans : Array(String) = [] of String, warnings : Array(String)? = nil) : String
          # Localized normalization for named closers (only affects shortcode block content).
          # Avoid touching real Jinja/Crinja control tags (endif, endfor, etc.).
          normalized = normalize_named_closers(content)

          # 1. Block shortcodes
          processed = process_block_shortcodes(normalized, templates, context, shortcode_results, crinja_env_override, template_cache_override, depth, spans, warnings)

          # 2. Explicit call: {{ shortcode("name", args) }} — the name accepts
          # either quote style, matching the argument syntax docs; the
          # single-quoted form previously fell through to the direct-call pass
          # as a shortcode literally named "shortcode" and was warned+dropped.
          processed = processed.gsub(/\{\{\s*shortcode\s*\(\s*(?:"([^"]+)"|'([^']+)')(?:\s*,\s*(.*?))?\s*\)\s*\}\}/) do |match|
            name = $1? || $2? || ""
            args = $3?.try { |a| unmask_inline_code(a, spans) }
            render_shortcode_result(name, args, templates, context, shortcode_results, match, warn_missing: true, crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, warnings: warnings)
          end

          # 3. Direct call: {{ name(args) }}
          # Direct calls are also valid Crinja/Jinja function-call syntax
          # ({{ env("FOO") }}, {{ asset(name="x") }}, …), so we warn only when
          # the name resolves to neither a shortcode template nor a registered
          # Crinja function — that way real typos surface while legitimate
          # template-function calls in content pass through silently.
          processed.gsub(/\{\{\s*([a-zA-Z_][\w\-]*)\s*\((.*?)\)\s*\}\}/) do |match|
            render_shortcode_result($1, unmask_inline_code($2, spans), templates, context, shortcode_results, match, warn_missing: true, crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, warnings: warnings)
          end
        end

        # Jinja/Crinja control keywords, for exact-name matching everywhere a
        # tag must be classified (block parser AND the outer fence-loop depth
        # scan). Deliberately not a prefix regex with `\b`: a word boundary at
        # a hyphen means a user shortcode named `include-code` (or
        # `if-banner`, `do-not-translate`, …) would be misclassified as a
        # control tag and silently stop expanding.
        CRINJA_CONTROL_KEYWORDS = Set{
          "if", "elif", "else", "endif", "for", "endfor", "set", "endset",
          "with", "endwith", "raw", "endraw", "filter", "endfilter",
          "block", "endblock", "macro", "endmacro", "call", "endcall",
          "autoescape", "endautoescape", "trans", "endtrans", "pluralize",
          "comment", "endcomment", "include", "import", "from", "extends", "do",
        }

        # True when a BLOCK_OPEN_RE match is really a Jinja control tag, not a
        # shortcode opener. `{% include(name="promo") %}` — the keyword hugging
        # one balanced argument group — is a user shortcode named `include`
        # and must keep expanding; Jinja's own `{% include "x.html" %}` never
        # matches the regex. But a keyword's CONDITION can be parenthesized
        # too (`{% if (a and b) or (c) %}` in the blog scaffold), and the
        # regex's `name(...)` branch swallows it whole, so the group shape is
        # what decides.
        private def control_tag_open?(m : Regex::MatchData) : Bool
          return false unless CRINJA_CONTROL_KEYWORDS.includes?(m[1].downcase)
          args = m[2]?
          return true unless args # bare / `key=value` form of a keyword
          # `name(...)` form on a keyword. A shortcode call hugs its name and
          # encloses every argument in ONE balanced group; a Jinja condition
          # such as `{% if (a and b) or (c) %}` or `{% elif (x) %}` puts
          # whitespace between the keyword and the group, or closes the group
          # before the tag's last `)`. Either shape is Jinja, not a shortcode.
          return true if m.byte_begin(2) - 1 > m.byte_end(1)
          !single_paren_group?(args)
        end

        # True when `args` (the text between a tag's first `(` and last `)`)
        # never returns to depth zero before its end, i.e. the surrounding
        # parens form one group. Parens inside quoted strings are skipped.
        private def single_paren_group?(args : String) : Bool
          depth = 0
          quote : Char? = nil
          escaped = false
          args.each_char do |ch|
            if quote
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == quote
                quote = nil
              end
              next
            end
            case ch
            when '"', '\''
              quote = ch
            when '('
              depth += 1
            when ')'
              return false if depth == 0
              depth -= 1
            end
          end
          true
        end

        # Next BLOCK_OPEN_RE match at or after byte offset `from` that is a
        # real shortcode opener, skipping Crinja/Jinja control tags. Bare
        # keyword tags (`{% endif %}`, `{% else %}`, `{% raw %}`) and
        # assignment tags (`{% set x = 1 %}`) match BLOCK_OPEN_RE too;
        # counting them as block openers desynced the nesting scan — a block
        # shortcode whose body contained `{% if %}…{% endif %}` never found
        # its `{% end %}` and leaked its opening tag as literal text.
        private def next_block_open(content : String, from : Int32, options : Regex::MatchOptions = :none) : Regex::MatchData?
          pos = from
          while m = BLOCK_OPEN_RE.match_at_byte_index(content, pos, options)
            return m unless control_tag_open?(m)
            pos = m.byte_begin + m[0].bytesize
          end
          nil
        end

        # The next match of one tag pattern for a scan that only moves
        # forward: a match ahead of the scan stays the next one until the scan
        # passes it, and once there is none there never will be. Searching
        # again from every position was quadratic on tag-dense pages.
        private class TagCursor
          @match : Regex::MatchData? = nil
          @exhausted = false

          def next(from : Int32, & : -> Regex::MatchData?) : Regex::MatchData?
            return if @exhausted
            if (match = @match) && match.byte_begin >= from
              return match
            end
            match = yield
            @exhausted = match.nil?
            @match = match
          end
        end

        # Stack-based block shortcode parser that correctly handles nested
        # block shortcodes of the same type. Scans for opening tags {% name(...) %}
        # and closing tags {% end %}, tracking nesting depth to pair them correctly.
        #
        # The scan works in BYTE offsets (match_at_byte_index / byte_begin /
        # byte_slice): char-position `Regex#match(str, pos)` converts the char
        # index to a byte index — O(pos) on non-ASCII strings — and
        # `MatchData#begin` converts back, so every tag scanned on a CJK page
        # cost O(document). All offsets come from regex matches, so slices
        # always land on character boundaries.
        private def process_block_shortcodes(content : String, templates : Hash(String, String), context : Hash(String, Crinja::Value), shortcode_results : Hash(String, String)?, crinja_env_override : Crinja?, template_cache_override : Hash(UInt64, Crinja::Template)?, depth : Int32, spans : Array(String) = [] of String, warnings : Array(String)? = nil) : String
          # An author's markdown can already contain the placeholder comment
          # we emit for rendered shortcodes — an imported WordPress/Jekyll
          # post, or a page documenting hwaro itself. It is byte-identical to
          # a token we emitted (unlike the inline-code mask, which uses NUL
          # delimiters source can never carry), so the post-Markdown restore
          # pass would swap it for an UNRELATED shortcode's rendered HTML.
          # Drop it here, the one pass every chunk of prose goes through.
          # Fenced blocks never reach this method (the fence loop passes them
          # through) and inline code spans arrive masked, so a placeholder
          # the author is deliberately DISPLAYING still renders literally;
          # what's dropped is only an invisible HTML comment.
          if Utils::ByteScan.includes?(content, SHORTCODE_PLACEHOLDER_PREFIX)
            stripped = content.gsub(SHORTCODE_PLACEHOLDER_RE, "")
            # Dropping it is the cheap correct fix for the injection, but it is
            # still a silent mutation of the author's text — the exact class of
            # bug this pass exists to stop. Say so, so nobody spends an
            # afternoon wondering where their comment went.
            if stripped != content
              Logger.warn "Removed a literal #{SHORTCODE_PLACEHOLDER_PREFIX}N#{SHORTCODE_PLACEHOLDER_SUFFIX} comment from content: it is reserved for hwaro's shortcode pass and would otherwise be replaced by an unrelated shortcode's output."
            end
            content = stripped
          end

          # Stripping a reserved comment above can itself join two parts
          # of a tag. Check the resulting text before copying it.
          return content unless Utils::ByteScan.includes?(content, "{%")

          close_re = BLOCK_CLOSE_RE
          match_opts = utf_checked_once(content)

          result = String::Builder.new
          pos = 0
          content_bytesize = content.bytesize

          # Each opener found so far => its `{% end %}`, nil when it has none.
          closers = {} of Int32 => Regex::MatchData?
          opens = TagCursor.new
          closes = TagCursor.new
          pair_opens = TagCursor.new
          pair_closes = TagCursor.new

          while pos < content_bytesize
            # Find next opening tag (control tags skipped)
            open_match = opens.next(pos) { next_block_open(content, pos, match_opts) }
            # Find next closing tag (to handle stray {% end %} gracefully)
            close_match = closes.next(pos) { close_re.match_at_byte_index(content, pos, match_opts) }

            # No more opening tags — append rest and done
            unless open_match
              result << content.byte_slice(pos)
              break
            end

            open_start = open_match.byte_begin

            # If a close tag appears before the next open tag, it's unmatched — emit as-is
            if close_match
              close_start = close_match.byte_begin
              if close_start < open_start
                close_end = close_start + close_match[0].bytesize
                result << content.byte_slice(pos, close_end - pos)
                pos = close_end
                next
              end
            end

            # Emit text before the opening tag
            result << content.byte_slice(pos, open_start - pos)

            name = open_match[1]
            args_str = open_match[2]? || open_match[3]?
            body_start = open_start + open_match[0].bytesize

            # `{% end %}` is the closing-tag literal; BLOCK_OPEN_RE happens to
            # match it too (since `end` is a valid identifier), but treating
            # it as an opening tag would silently consume a stray close. Emit
            # it as-is so unmatched `{% end %}` reads as plain text.
            if name == "end"
              result << open_match[0]
              pos = body_start
              next
            end

            # Find the matching {% end %}. One scan pairs every opener it
            # passes, so openers left unclosed do not each rescan the rest of
            # the page (quadratic: 240 KB of `{% x %}` took a minute).
            unless closers.has_key?(open_start)
              pending = [open_start]
              scan_pos = body_start
              while !pending.empty? && scan_pos < content_bytesize
                break unless next_close = pair_closes.next(scan_pos) { close_re.match_at_byte_index(content, scan_pos, match_opts) }
                next_open = pair_opens.next(scan_pos) { next_block_open(content, scan_pos, match_opts) }
                if next_open && next_open.byte_begin < next_close.byte_begin
                  pending << next_open.byte_begin
                  scan_pos = next_open.byte_begin + next_open[0].bytesize
                else
                  closers[pending.pop] = next_close
                  scan_pos = next_close.byte_begin + next_close[0].bytesize
                end
              end
              pending.each { |start| closers[start] = nil }
            end

            body_end = nil
            if closer = closers[open_start]
              body_end = closer.byte_begin
              pos = body_end + closer[0].bytesize
            end

            unless body_end
              # No matching {% end %} found — emit the opening tag as literal
              # text, and say so: `{% alert() %}` with a forgotten closer used
              # to ship the raw tag into the page with nothing in the log.
              warn_unclosed_shortcode(name)
              result << open_match[0]
              pos = body_start
              next
            end

            body = content.byte_slice(body_start, body_end - body_start)
            if prefix = body_line_prefix(content, open_start)
              body = dedent_body(body, prefix)
            end
            body = body.strip

            # Recursively process nested shortcodes in body (with depth limit).
            # The body is already masked by the caller, so recurse through the
            # chunk processor directly — re-masking via _in_text would assign
            # fresh span indexes that collide with the outer `spans` tokens.
            if depth < MAX_SHORTCODE_NESTING && (body.includes?("{{") || body.includes?("{%"))
              body = process_shortcodes_in_chunk(body, templates, context, shortcode_results, crinja_env_override, template_cache_override, depth + 1, spans, warnings)
            end

            # Restore inline code spans before rendering: the rendered HTML is
            # stashed in shortcode_results and never flows back through the
            # caller's final unmask, so masked tokens would otherwise leak
            # into the output verbatim.
            body = unmask_inline_code(body, spans)
            unmasked_args = args_str.try { |a| unmask_inline_code(a, spans) }

            extra_args = {"body" => body}
            original_text = content.byte_slice(open_start, pos - open_start)
            result << render_shortcode_result(name, unmasked_args, templates, context, shortcode_results, original_text, warn_missing: true, extra_args: extra_args, crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, warnings: warnings)
          end

          result.to_s
        end

        # What a block opener's line starts with when that is only container
        # structure: blockquote markers, indentation, at most one list marker.
        BODY_PREFIX_RE = /\A[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?\z/

        # The container prefix the body's lines repeat — the opener line's
        # prefix with any list marker turned into spaces (`> ` stays `> `,
        # `- ` becomes `  `). Nil when the opener follows other text or
        # starts its line.
        private def body_line_prefix(content : String, open_start : Int32) : String?
          line_start = open_start
          while line_start > 0 && (byte = content.byte_at(line_start - 1)) != '\n'.ord
            # Anything else cannot be a prefix: stop here instead of walking
            # to the line start for every block on a long line.
            char = byte.unsafe_chr
            return unless char.ascii_number? || char.in?(' ', '\t', '>', '-', '*', '+', '.', ')')
            line_start -= 1
          end
          return if line_start == open_start
          prefix = content.byte_slice(line_start, open_start - line_start)
          return unless BODY_PREFIX_RE.matches?(prefix)
          prefix.gsub(/[^>\s]/, " ")
        end

        # Strips the opener's container prefix from every body line, so a
        # block shortcode inside a blockquote or list item gets the body the
        # author wrote rather than a nested blockquote or a code block. A line
        # that is only the prefix's markers becomes blank; any other line
        # (lazy continuation) is kept as written.
        private def dedent_body(body : String, prefix : String) : String
          bare = prefix.rstrip
          String.build do |io|
            body.each_line(chomp: false) do |line|
              if line.starts_with?(prefix)
                io << line.byte_slice(prefix.bytesize)
              elsif line.rstrip == bare
                io << '\n' if line.ends_with?('\n')
              else
                io << line
              end
            end
          end
        end

        # Shared helper: look up a shortcode template, render it, and either
        # return the HTML directly or store it behind a placeholder so that
        # Markdown processing doesn't mangle it.
        private def render_shortcode_result(
          name : String,
          args_str : String?,
          templates : Hash(String, String),
          context : Hash(String, Crinja::Value),
          shortcode_results : Hash(String, String)?,
          fallback : String,
          warn_missing : Bool = true,
          extra_args : Hash(String, String)? = nil,
          crinja_env_override : Crinja? = nil,
          template_cache_override : Hash(UInt64, Crinja::Template)? = nil,
          warnings : Array(String)? = nil,
        ) : String
          template_key = "shortcodes/#{name}"
          user_template = templates[template_key]?
          template = user_template || BuiltinShortcodes.templates[template_key]?

          unless template
            # Direct-call syntax (`{{ name(args) }}`) doubles as Crinja's
            # function-call syntax — `env`, `asset`, `url_for`, …, are
            # legitimate references that the page-template engine will
            # resolve later. Pass those through untouched.
            return fallback if crinja_function?(name, crinja_env_override)
            # The include pass (`expand_includes`) expands these inline calls
            # before this pass; one still here sits where it keeps calls
            # literal. The block form was never an include: it stays missing.
            return fallback if fallback.starts_with?("{{") && name.in?("include_code", "include_md")

            warn_missing_shortcode(template_key) if warn_missing

            # Drop the call instead of leaking `{{ name(args) }}` into the
            # rendered HTML and search index. Use the placeholder pipeline
            # so block-level missing calls don't get wrapped in a stray
            # `<p>`, mirroring how rendered shortcodes are handled.
            placeholder_html = "<!-- hwaro: missing shortcode '#{name}' -->"
            if results = shortcode_results
              placeholder = "#{SHORTCODE_PLACEHOLDER_PREFIX}#{results.size}#{SHORTCODE_PLACEHOLDER_SUFFIX}"
              results[placeholder] = placeholder_html
              return placeholder
            end
            return placeholder_html
          end

          args = parse_shortcode_args_jinja(args_str)
          extra_args.try &.each { |k, v| args[k] = v }

          # Built-in shortcodes read named slots (`{{ id }}`, `{{ src }}`, ...),
          # so the documented positional form (`{{ youtube("ID") }}`) only
          # reaches them after we alias each `_N` to a named parameter from
          # `BuiltinShortcodes::POSITIONAL_PARAMS`. Positional values fill the
          # declared slots IN ORDER, skipping slots the caller already
          # provided by name — `{{ gist(user="u", "abc") }}` maps "abc" to
          # `id`, not to the named-consumed `user` slot (indexing purely by
          # positional order silently dropped such values).
          if positional = BuiltinShortcodes.positional_params(template_key)
            pos_idx = 0
            positional.each do |param_name|
              next if args.has_key?(param_name)
              break unless value = args["_#{pos_idx}"]?
              args[param_name] = value
              pos_idx += 1
            end
          end

          builtin_glossary = name == "glossary" && user_template.nil?
          unless user_template
            if builtin_glossary
              args = glossary_arguments(args, context, shortcode_results.try(&.size), warnings)
            else
              warn_missing_shortcode_args(name, template_key, args, warnings)
            end
          end

          # Only a block shortcode's body (passed via `extra_args`) is the
          # author's page content that may stay safe markup; a `body="…"`
          # named argument on an inline call is an argument like any other.
          block_body = !extra_args.nil? && extra_args.has_key?("body")
          html = render_shortcode_jinja(template, args, context, crinja_env_override: crinja_env_override, template_cache_override: template_cache_override, shortcode_name: name, warnings: warnings, block_body: block_body)

          if results = shortcode_results
            placeholder = "#{SHORTCODE_PLACEHOLDER_PREFIX}#{results.size}#{SHORTCODE_PLACEHOLDER_SUFFIX}"
            results[placeholder] = html
            placeholder
          elsif builtin_glossary
            # A layout expands shortcodes before Crinja compiles the resulting
            # source. Keep data-derived label text out of that template syntax.
            html.gsub('{', "&#123;").gsub('}', "&#125;")
          else
            literal_template_text(html, args)
          end
        end

        # A template construct, and a `{` (or the rest of one, after a `{` in
        # the layout) that would start one in text pasted into a template source.
        TEMPLATE_CONSTRUCT_RE = /\{\{.*?\}\}|\{%.*?%\}|\{#.*?#\}/m
        CONSTRUCT_START_RE    = /\{(?=[{%#]|\z)|\A[{%#]/

        # `html`, rendered by a shortcode a layout calls, as template source
        # that prints it. Crinja compiles the layout after this pass, so a
        # `{{ env("TOKEN") }}` in a page title or data file the shortcode
        # printed used to run as if the layout's author had written it. What
        # that author did write in the call's arguments and block body
        # (`{% note() %}{{ content }}{% end %}`) still compiles.
        private def literal_template_text(html : String, args : Hash(String, String)) : String
          return html unless html.includes?('{') || html.starts_with?('%') || html.starts_with?('#')
          written = {} of String => String
          args.each_value do |value|
            value.scan(TEMPLATE_CONSTRUCT_RE) do |m|
              written[m[0]] = m[0]
              written[HTML.escape(m[0])] = m[0]
            end
          end
          literal = ->(text : String) { text.gsub(CONSTRUCT_START_RE) { |char| %({{ "#{char}" }}) } }
          return literal.call(html) if written.empty?

          # Longest first, so a construct is never read as a shorter one.
          kept = Regex.union(written.keys.sort_by! { |text| -text.bytesize })
          String.build do |io|
            pos = 0
            html.scan(kept) do |m|
              io << literal.call(html.byte_slice(pos, m.byte_begin - pos)) << written[m[0]]
              pos = m.byte_end
            end
            io << literal.call(html.byte_slice(pos))
          end
        end

        # Summaries are reused in listings and feeds, so emit their label
        # alone. Page bodies have one ID per occurrence, namespaced by the
        # content path so combined outputs such as print pages can reuse them.
        GLOSSARY_SUMMARY_CONTEXT = "__hwaro_glossary_summary__"

        private def glossary_arguments(args : Hash(String, String), context : Hash(String, Crinja::Value), index : Int32?, warnings : Array(String)?) : Hash(String, String)
          key = args["key"]?.to_s.strip
          data = glossary_attribute(context["site"]?, "data")
          entries = glossary_attribute(data, "glossary")
          entry = glossary_attribute(entries, key) unless key.empty?
          term = glossary_attribute(entry, "term").try { |value| value.raw.as?(String) }
          term = key if term.nil? || term.strip.empty?
          label = args["label"]?
          label = term if label.nil? || label.strip.empty?
          definition = entry.try { |value| value.raw.as?(String) } ||
                       glossary_attribute(entry, "definition").try { |value| value.raw.as?(String) }
          path = glossary_attribute(context["page"]?, "path").try { |value| value.raw.as?(String) }
          result = {"glossary_label" => label, "glossary_id" => ""}

          if definition.nil? || definition.strip.empty?
            message = if key.empty?
                        "Glossary shortcode is missing a term key. Use {{ glossary(\"key\") }}."
                      elsif entry.nil?
                        "Unknown glossary term #{key.inspect}. Define it in data/glossary."
                      else
                        "Glossary term #{key.inspect} needs a non-empty text definition in data/glossary."
                      end
            message = "#{path}: #{message}" if path
            warnings.try { |items| items << message unless items.includes?(message) }
            should_warn = @crinja_cache_mutex.synchronize do
              (@shortcode_warnings_seen ||= Set(String).new).add?(message)
            end
            Logger.warn message if should_warn
          elsif index && path && !context.has_key?(GLOSSARY_SUMMARY_CONTEXT)
            scope = Digest::SHA256.hexdigest(path)[0, 16]
            result["glossary_id"] = "hwaro-glossary-#{scope}-#{index}"
            result["glossary_term"] = term
            result["glossary_definition"] = definition
          end

          result
        end

        private def glossary_attribute(value : Crinja::Value?, key : String) : Crinja::Value?
          return unless value && value.mapping?
          entry = value[key]?
          entry unless entry.nil? || entry.undefined?
        end

        # A token that starts as `identifier =` is a named argument; anything
        # else (quoted strings, bare values, URLs whose query carries `=`) is
        # positional.
        NAMED_TOKEN_RE = /\A[A-Za-z_]\w*\s*=/

        # Parse shortcode arguments — supports named, positional, and MIXED
        # Named:      key="value", key='value', key=value
        # Positional: "value", 'value', value (assigned as _0, _1, ...)
        # Mixed:      "value", key="v"  — positional slots fill in order
        #
        # Single pass: tokenize once on top-level commas (quote-aware, so
        # `figure("/i.png", "a, b")` keeps the comma inside the caption),
        # then classify each token. Named tokens are scanned with
        # SHORTCODE_ARGS_REGEX so space-separated pairs in one token
        # (`key1="a" key2="b"`) keep working; everything else is positional.
        # Scanning per-token (not whole-string) also stops the named-arg
        # regex from extracting phantom keys out of a quoted positional
        # (`{{ youtube("…?v=abc", width="560") }}` used to yield v="abc").
        # Previously positionals were parsed only when NO named arg was
        # present, so the documented mixed form silently dropped them.
        private def parse_shortcode_args_jinja(args_str : String?) : Hash(String, String)
          args = {} of String => String
          return args unless args_str
          return args if args_str.strip.empty?

          idx = 0
          split_shortcode_args(args_str).each do |part|
            token = part.strip
            next if token.empty?

            if token.matches?(NAMED_TOKEN_RE)
              token.scan(SHORTCODE_ARGS_REGEX) do |match|
                key = match[1]
                # Only the quoted alternatives carry escapes; an unquoted value
                # (match[4]) is taken verbatim so a Windows path stays intact.
                args[key] = if quoted = match[2]? || match[3]?
                              unescape_shortcode_arg(quoted)
                            else
                              match[4]? || ""
                            end
              end
            else
              value = unquote_shortcode_arg(token)
              # Preserve explicitly empty positional values. They still
              # occupy their slot, so `gist("", "id")` must map the empty
              # username to `_0` and the ID to `_1`.
              args["_#{idx}"] = value
              idx += 1
            end
          end

          args
        end

        # Split an argument string on top-level commas; commas inside single-
        # or double-quoted values belong to the value. A backslash inside a
        # quoted run escapes the next character, so `label="a\"b,c"` stays one
        # token instead of splitting at the comma and dropping the args after it.
        private def split_shortcode_args(args_str : String) : Array(String)
          parts = [] of String
          current = String::Builder.new
          quote : Char? = nil
          escaped = false
          args_str.each_char do |ch|
            if q = quote
              current << ch
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == q
                quote = nil
              end
            elsif ch == '"' || ch == '\''
              quote = ch
              current << ch
            elsif ch == ','
              parts << current.to_s
              current = String::Builder.new
            else
              current << ch
            end
          end
          parts << current.to_s
          parts
        end

        # Strip one layer of surrounding quotes from an argument value, and
        # resolve the escapes inside it (positional args go through here).
        private def unquote_shortcode_arg(value : String) : String
          if value.size >= 2 && ((value.starts_with?('"') && value.ends_with?('"')) ||
             (value.starts_with?('\'') && value.ends_with?('\'')))
            unescape_shortcode_arg(value[1..-2])
          else
            value
          end
        end

        # Resolve backslash escapes in a quoted argument value. Only `\`, `"`
        # and `'` are special; every other backslash is kept verbatim so a
        # literal `C:\new` or a LaTeX-ish `\alpha` survives unchanged.
        private def unescape_shortcode_arg(value : String) : String
          return value unless value.includes?('\\')

          String.build(value.bytesize) do |io|
            escaped = false
            value.each_char do |ch|
              if escaped
                io << '\\' unless ch == '\\' || ch == '"' || ch == '\''
                io << ch
                escaped = false
              elsif ch == '\\'
                escaped = true
              else
                io << ch
              end
            end
            io << '\\' if escaped
          end
        end

        # Render a shortcode template with Crinja
        private def render_shortcode_jinja(template : String, args : Hash(String, String), context : Hash(String, Crinja::Value), crinja_env_override : Crinja? = nil, template_cache_override : Hash(UInt64, Crinja::Template)? = nil, shortcode_name : String? = nil, warnings : Array(String)? = nil, block_body : Bool = false) : String
          env = crinja_env_override || crinja_env

          # Inject the shortcode args into the caller's context and restore
          # them after the render. The context hash is built fresh per page
          # and owned by a single fiber (see the `build_template_variables`
          # calls in render.cr / parse_content.cr), so in-place mutation is
          # safe here — and it avoids duplicating the ~75-entry hash on
          # every shortcode invocation, the densest allocation site in the
          # parallel render fan-out. `saved` keeps any pre-existing values
          # for colliding keys so nested/subsequent invocations see the
          # exact original context.
          saved : Hash(String, Crinja::Value)? = nil
          begin
            args.each do |key, value|
              if context.has_key?(key)
                (saved ||= {} of String => Crinja::Value)[key] = context[key]
              end
              # The BLOCK body of a block shortcode is the author's page
              # content: with `[markdown] safe = false` (the default) the
              # author may write raw HTML in a page body anyway, so `{{ body }}`
              # stays safe markup; with `safe = true` it is PLAIN text, so under
              # autoescape `{{ body }}` can't be a way around safe mode (use
              # `{{ body | markdownify }}`, which honours it). Every other
              # argument — including a `body="…"` named argument on an inline
              # call — is plain text.
              context[key] = if key == "body" && block_body && shortcode_body_safe?
                               Utils::CrinjaUtils.html_value(value, template_autoescape?)
                             else
                               Crinja::Value.new(value)
                             end
            end

            # Cache compiled shortcode templates by name and source hash to
            # avoid re-parsing the AST while keeping each template bound to
            # its own source filename for error locations.
            # XOR with a salt to avoid collisions with page template cache entries
            # that share the same cache map.
            #
            # A `Crinja::Template` is permanently bound to the env it was parsed
            # with (`Template#render` swaps `@context` on *that* env), so a
            # cached template MUST only ever be rendered on the env that
            # compiled it. In the parallel path each worker passes its own env
            # AND its own cache (`template_cache_override`); using that
            # worker-local cache keeps every template bound to, and rendered on,
            # the worker's own env — no cross-worker env mutation, and no mutex
            # needed since a single fiber owns the cache. Only the shared
            # fallback cache (sequential path) needs the reentrant mutex.
            # User shortcodes live at templates/shortcodes/<name>.html; resolving
            # that key through compile_template attaches the filename so errors
            # point at the file. Identical source under another name still
            # needs its own compiled template, or Crinja reports the first
            # file's path for errors in both shortcodes. Builtins aren't on
            # disk and stay anonymous.
            template_key = shortcode_name.try { |n| "shortcodes/#{n}" }
            cache_key = {template_key, template}.hash ^ 0x5C0DE_CAFE_u64
            crinja_template = if wcache = template_cache_override
                                wcache[cache_key]? || begin
                                  compiled = compile_template(env, template, template_key)
                                  wcache[cache_key] = compiled
                                  compiled
                                end
                              else
                                @crinja_cache_mutex.synchronize do
                                  @compiled_templates_cache[cache_key]? || begin
                                    compiled = compile_template(env, template, template_key)
                                    @compiled_templates_cache[cache_key] = compiled
                                    compiled
                                  end
                                end
                              end
            crinja_template.render(Crinja::BorrowedBindings.new(context))
            # Only syntax errors are downgraded to a warning and a marker.
            # Runtime errors (undefined attribute access, a missing include —
            # see src/ext/crinja_error_location_fix.cr) propagate and fail
            # the build as HWARO_E_TEMPLATE, like a page-template error; the
            # compiled template's filename already locates them in the
            # shortcode file.
          rescue ex : Crinja::TemplateError
            label = shortcode_name ? "shortcode '#{shortcode_name}'" : "shortcode"
            Logger.warn "Template error in #{label}: #{ex.message}"
            # Record the failure on the page (drives the serve error overlay —
            # a mid-edit syntax error used to make the shortcode output
            # silently vanish with a "successful" rebuild) and leave a visible
            # trace in the HTML instead of an empty string.
            warnings.try(&.<< "Template error in #{label}: #{ex.message}")
            "<!-- hwaro: template error in #{label.gsub("--", "‐‐")} -->"
          ensure
            args.each_key { |key| context.delete(key) }
            saved.try &.each { |k, v| context[k] = v }
          end
        end

        # Replace shortcode placeholders with their rendered HTML content.
        #
        # Block shortcodes can nest, and the inner placeholder gets baked
        # into the outer template's `{{ body }}` before either of them
        # actually lands in the rendered HTML. A single pass would
        # only resolve the outermost placeholder, leaving an
        # `<!--HWARO-SHORTCODE-PLACEHOLDER-N-->` artifact one level
        # inwards. Loop until the result stops changing (or until we hit
        # the same depth limit the recursive renderer uses) so every
        # nested level resolves.
        #
        # The parser also mangles the comment wherever raw HTML can't go: it is
        # HTML-escaped in text and attribute values (`\{{ … }}`, a link or
        # image title, an admonition title) and loses its angle brackets as
        # a `<…>` link or reference destination. Those forms restore to the
        # HTML-escaped output, so the token never ships. Inside `<code>` an
        # escaped token is one the author is displaying (shortcodes never
        # expand in code), so it stays literal. With `smart_punctuation` the
        # escaped token is text to the renderer's smart pass too, which turns each
        # `--` into an en dash (`&lt;!–HWARO-…–&gt;`); that form restores the
        # same way, or the token shipped.
        SHORTCODE_PLACEHOLDER_RESTORE_RE = /<!--(HWARO-SHORTCODE-PLACEHOLDER-\d+)-->|&lt;!(?:--|–)(HWARO-SHORTCODE-PLACEHOLDER-\d+)(?:--|–)&gt;|!--(HWARO-SHORTCODE-PLACEHOLDER-\d+)--|<(\/?)code\b/

        GLOSSARY_LABEL_RE   = /\A<(?:button type="button" class="sc-glossary-term" [^>]+|span class="sc-glossary-label")>([^<]*)</
        GLOSSARY_RESTORE_RE = Regex.new(SHORTCODE_PLACEHOLDER_RESTORE_RE.source + "|<(/?)(?i:a|button)(?=[\\s>])")

        private GLOSSARY_TAG_RE             = /<\/?([a-zA-Z][^\s\/<>]*+)#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}>/
        private GLOSSARY_ATTRIBUTE_VALUE_RE = /=\s*(?:"([^"]*)"|'([^']*)')/

        private def glossary_interactive_tags(html : String) : Set(Int32)
          opaque = Content::Processors::MarkdownExtensions.raw_text_spans(html, comments: true)
          offsets = Set(Int32).new
          options = utf_checked_once(html)
          pos = 0
          while tag = GLOSSARY_TAG_RE.match_at_byte_index(html, pos, options)
            start = tag.byte_begin(0)
            span = opaque.bsearch { |candidate| candidate.end > start }
            pos = if span && span.begin <= start
                    span.end
                  else
                    # Consume the entire tag so text in a quoted attribute
                    # cannot change whether a glossary reference is interactive.
                    name = tag[1].downcase
                    offsets << start if name.in?("a", "button")
                    tag.byte_end(0)
                  end
          end
          offsets
        end

        # Quoted attribute values that still hold a raw placeholder comment.
        # Markdown escapes a placeholder it wrote into a title or alt, but an
        # author-written tag keeps the comment. The button markup's quotes
        # would end that attribute.
        private def glossary_attribute_ranges(html : String) : Array({Int32, Int32})
          ranges = [] of {Int32, Int32}
          return ranges unless html.includes?('<') && html.includes?('=')
          opaque = Content::Processors::MarkdownExtensions.raw_text_spans(html, comments: true)
          options = utf_checked_once(html)
          pos = 0
          while tag = GLOSSARY_TAG_RE.match_at_byte_index(html, pos, options)
            start = tag.byte_begin(0)
            span = opaque.bsearch { |candidate| candidate.end > start }
            pos = if span && span.begin <= start
                    span.end
                  else
                    body = tag[0]
                    attr_pos = 0
                    while value = GLOSSARY_ATTRIBUTE_VALUE_RE.match_at_byte_index(body, attr_pos, options)
                      group = value[1]? ? 1 : 2
                      ranges << {start + value.byte_begin(group), start + value.byte_end(group)}
                      attr_pos = value.byte_end(0)
                    end
                    tag.byte_end(0)
                  end
          end
          ranges
        end

        # String#gsub starts with an input-sized buffer. Even one shortcode
        # longer than its comment can grow and then shrink the whole page.
        # Record only actual substitutions, then write the exact byte count.
        # Code tags and other context-only matches stay in the source slices.
        private def restore_shortcode_pass(html : String, pattern : Regex, & : Regex::MatchData -> String?) : String
          edits = nil
          size = html.bytesize.to_i64
          html.scan(pattern) do |match|
            next unless output = yield match
            first = match.byte_begin(0)
            last = match.byte_end(0)
            (edits ||= Array({Int32, Int32, String}).new(4)) << {first, last, output}
            size += output.bytesize - (last - first)
          end
          return html unless edits

          String.build(size.to_i) do |io|
            pos = 0
            edits.each do |first, last, output|
              io.write(html.to_slice[pos, first - pos])
              io << output
              pos = last
            end
            io.write(html.to_slice[pos..])
          end
        end

        private def replace_shortcode_placeholders(html : String, shortcode_results : Hash(String, String), *, text_only : Bool = false) : String
          return html if shortcode_results.empty?
          glossary = shortcode_results.any? { |_, value| glossary_markup?(value) }
          pattern = glossary ? GLOSSARY_RESTORE_RE : SHORTCODE_PLACEHOLDER_RESTORE_RE
          result = html
          (MAX_SHORTCODE_NESTING + 1).times do
            # Substring probe before the regex pass: the typical page pays
            # one confirming scan per nesting level otherwise, over the
            # whole rendered HTML.
            return result unless Utils::ByteScan.includes?(result, "HWARO-SHORTCODE-PLACEHOLDER-")
            code_depth = 0
            interactive_depth = 0
            interactive_tags = glossary_interactive_tags(result) if glossary && !text_only
            attribute_ranges = glossary && !text_only ? glossary_attribute_ranges(result) : nil
            replaced = restore_shortcode_pass(result, pattern) do |m|
              if m[1]?
                next unless output = shortcode_results[m[0]]?
                at = m.byte_begin(0)
                in_attribute = attribute_ranges.try(&.any? { |first, last| at >= first && at < last }) || false
                # Other shortcodes on a glossary page keep their markup.
                # Only a glossary reference collapses to its label here.
                if glossary && glossary_markup?(output) && (text_only || interactive_depth > 0 || in_attribute)
                  output.match(GLOSSARY_LABEL_RE).try(&.[1]) || (in_attribute ? "" : output)
                else
                  output
                end
              elsif closing = m[5]?
                if interactive_tags.try(&.includes?(m.byte_begin(0)))
                  interactive_depth = closing.empty? ? interactive_depth + 1 : Math.max(interactive_depth - 1, 0)
                end
                nil
              elsif closing = m[4]?
                code_depth = closing.empty? ? code_depth + 1 : Math.max(code_depth - 1, 0)
                nil
              elsif code_depth == 0 && (output = shortcode_results["<!--#{m[2]? || m[3]}-->"]?)
                # A glossary is a text reference, never a URL or attribute.
                glossary_markup?(output) ? "" : HTML.escape(output)
              end
            end
            return replaced if replaced == result
            result = replaced
          end
          result
        end

        private def glossary_heading_labels(shortcode_results : Hash(String, String)) : Hash(String, String)?
          labels = nil
          shortcode_results.each do |placeholder, output|
            next unless match = output.match(GLOSSARY_LABEL_RE)
            (labels ||= {} of String => String)[placeholder] = match[1]
          end
          labels
        end

        private def glossary_markup?(output : String) : Bool
          output.starts_with?("<button type=\"button\" class=\"sc-glossary-term\" ") ||
            output.starts_with?("<span class=\"sc-glossary-label\">")
        end

        # True when `name` is a registered Crinja function in the env used
        # for template rendering. Direct shortcode calls ({{ name(args) }})
        # and template function calls share syntax, so this check lets the
        # shortcode processor silent-pass-through legitimate function calls
        # like `env`, `asset`, `url_for`, `get_url`, … while still warning
        # on names that aren't registered anywhere.
        private def crinja_function?(name : String, crinja_env_override : Crinja?) : Bool
          env = crinja_env_override || crinja_env
          env.functions.has_key?(name)
        rescue Exception
          false
        end

        # Emit a "shortcode template not found" warning at most once per
        # template key per build to avoid spamming the log when the same
        # typo appears on many pages.
        #
        # MT note: `Set#includes?` + `Set#<<` is a check-then-write race
        # under `-Dpreview_mt`. Two workers hitting the same missing
        # shortcode could each emit one warning before the other had a
        # chance to record it. Cheap to guard with the shared crinja mutex.
        private def warn_missing_shortcode(template_key : String) : Nil
          should_warn = @crinja_cache_mutex.synchronize do
            seen = (@shortcode_warnings_seen ||= Set(String).new)
            seen.add?(template_key)
          end
          return unless should_warn
          Logger.warn "Shortcode template '#{template_key}' not found."
        end

        # A built-in shortcode call that leaves out a required parameter
        # renders successfully into markup nobody can use — an iframe at
        # `https://codepen.io//embed/abc`, a gist script at
        # `https://gist.github.com//abc.js`, an `<img src="">`. Crinja
        # resolves the missing name to the empty string and the build exits 0,
        # so without this the only symptom is a dead embed on the published
        # page. Only reported for the built-in templates: a user template in
        # `templates/shortcodes/` decides its own contract, so the caller
        # skips this whenever the lookup found one — including a file that
        # overrides a built-in by name.
        private def warn_missing_shortcode_args(name : String, template_key : String, args : Hash(String, String), warnings : Array(String)?) : Nil
          return unless templates_required = BuiltinShortcodes.required_params(template_key)
          missing = templates_required.reject { |param| args[param]?.try { |v| !v.strip.empty? } }
          return if missing.empty?

          list = missing.join("`, `")
          message = "Shortcode `#{name}` is missing required argument#{"s" if missing.size > 1} `#{list}` — it renders a broken embed. Usage: `{{ #{name}(#{templates_required.map { |p| %(#{p}="…") }.join(", ")}) }}`."
          # Page-scoped so the serve error overlay can show it next to the
          # page that has the bad call; deduped globally for the build log.
          warnings.try(&.<<(message))
          should_warn = @crinja_cache_mutex.synchronize do
            seen = (@shortcode_warnings_seen ||= Set(String).new)
            seen.add?("args:#{template_key}:#{missing.join(",")}")
          end
          Logger.warn message if should_warn
        end

        # Same once-per-build dedupe for a block opener that never finds its
        # closer. Keyed separately from the missing-template set so a name
        # that is both unclosed and unknown still gets both messages.
        private def warn_unclosed_shortcode(name : String) : Nil
          should_warn = @crinja_cache_mutex.synchronize do
            seen = (@shortcode_warnings_seen ||= Set(String).new)
            seen.add?("unclosed:#{name}")
          end
          return unless should_warn
          Logger.warn "Block shortcode '{% #{name} %}' is never closed — it renders as literal text. Add `{% end#{name} %}` (or `{% end %}`) after its body."
        end
      end
    end
  end
end
