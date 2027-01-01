# Shared inline-markdown renderer.
#
# Used by table cells (`table_parser.cr`), definition lists, and footnote bodies
# (`markdown_extensions.cr`) — places where the block parser doesn't run but
# we still want `**bold**`/`*em*`/`` `code` ``/`[link](url)`/`![alt](url)`/`~~del~~`.
# Keeping the renderer in one module prevents the implementations from drifting
# apart (e.g. one supporting strikethrough, another not).
#
# `safe_url?` is also the single source of truth for URL-scheme sanitization
# used in markdown-generated `<a>`/`<img>` tags.

require "html"
require "uri"
require "../../utils/code_spans"
require "../markdown_engine/inline"

module Hwaro
  module Content
    module Processors
      module InlineMarkdown
        extend self

        # Schemes that must be blocked in `<a href="…">` / `<img src="…">` even
        # when the renderer's `safe` option is off. `data:` is allowed only for image
        # MIME types (matching MarkdownEngine::Grammar::UNSAFE_DATA_PROTOCOL).
        UNSAFE_PROTOCOL_RE      = /^\s*(javascript|vbscript|file|data):/i
        UNSAFE_DATA_PROTOCOL_RE = /^\s*data:image\/(?:png|gif|jpeg|webp)/i

        # A backslash before ASCII punctuation (shown HTML-escaped, so `\"`
        # is `\&quot;`) is a CommonMark escape: the character is literal.
        ESCAPE_RE       = /\\(&(?:amp|lt|gt|quot|#39);|[!#$%()*+,\-.\/:;=?@\[\\\]^_`{|}~])/
        ESCAPE_TOKEN_RE = /\x00ESC(\d{1,9})\x00/
        # CommonMark allows 32 levels of balanced parentheses in a destination.
        MAX_DEST_PAREN_DEPTH = 32
        # A longer title is not read, so a run of unterminated `[a](x "`
        # openers stays linear. The link keeps the first-`)` fallback.
        MAX_TITLE_BYTES = 2000
        # `{width=300}` / `{width=300 height=200}` right after an image is its
        # size, the attribute block `![[pic.png|300]]` is rewritten to.
        IMAGE_SIZE_RE = /\x00IMTAG(\d{1,9})\x00(\{width=(\d+)(?: height=(\d+))?\})/
        # A `~~` right after an unescaped backslash is literal (`\~~not\~~`):
        # rewriting it would leave `\<del>`, which the parser escapes into visible
        # `&lt;del&gt;` text. `\\~~x~~` (escaped backslash) still strikes.
        INLINE_STRIKETHROUGH_RE = /(?<!(?<!\\)\\)~~(?=\S)(.+?)(?<=\S)(?<!(?<!\\)\\)~~/

        # Opt-in inline markup (F10) — all gated behind their own
        # `[markdown]` flags (see `Flags`), so with every flag off these
        # patterns are never even consulted.
        #
        # `++ins++`: same flanking-guard shape as strikethrough. A lone
        # `++` (as in `C++`) never gets a second delimiter to pair with, so
        # it's left alone without any special-casing.
        INLINE_INS_RE = /\+\+(?=\S)(.+?)(?<=\S)\+\+/
        # `==mark==`: the `(?<!=)`/`(?!=)` outer guards and the
        # `[^\s=]` inner guards keep a run of `=` (a setext heading
        # underline, a `====` divider) from ever matching — there's no
        # non-`=` character for the inner lookaround to anchor on.
        INLINE_MARK_RE = /(?<!=)==(?=[^\s=])(.+?)(?<=[^\s=])==(?!=)/
        # `~sub~`: single tilde, deliberately disjoint from the double-tilde
        # strikethrough delimiter (which always runs first and consumes any
        # `~~...~~` pair before this pattern gets a chance to see it).
        INLINE_SUB_RE = /(?<!~)~([^~\s]+)~(?!~)/
        # `^sup^`: the `(?<![\^\[])` guard specifically excludes a `^` that
        # immediately follows `[` — i.e. a footnote reference's `[^key]` —
        # so `sup` and `footnotes` can both be enabled without sup mangling
        # a footnote marker before the footnotes pass gets to it.
        INLINE_SUP_RE = /(?<![\^\[])\^([^\^\s]+)\^(?!\^)/

        # A lazy delimiter pattern above, the literal both of its delimiters
        # are, and a pattern matching exactly where a closer of it starts (the
        # closing half of `re`, lookarounds included). See `gsub_delimited`.
        record Delimited, re : Regex, delimiter : String, closer : Regex

        STRIKETHROUGH = Delimited.new(INLINE_STRIKETHROUGH_RE, "~~", /(?<=\S)(?<!(?<!\\)\\)~~/)
        INS           = Delimited.new(INLINE_INS_RE, "++", /(?<=\S)\+\+/)
        MARK          = Delimited.new(INLINE_MARK_RE, "==", /(?<=[^\s=])==(?!=)/)

        # `text.gsub(d.re) { |_, m| yield m }`, byte for byte, in linear time.
        #
        # The lazy body `(.+?)` of an opener that never closes reads to the
        # end of its line before the match fails, and the search then retries
        # at the next opener, so a line of N unclosed `~~a ` cost O(N²) (40k
        # of them: 20 s). A match at an opener needs a closer that starts at
        # least one byte after the opener and before the next newline (`.`
        # stops there). Closers depend on the text alone, so they are found
        # once; the pattern then runs, anchored, only at openers that have
        # one, where its body stops at the first closer — the match gsub's
        # search finds there — or fails on the opener's own lookarounds at
        # once. Invalid UTF-8 keeps the plain gsub, which raises on it.
        def gsub_delimited(text : String, d : Delimited, & : Regex::MatchData -> String) : String
          return text unless first = text.byte_index(d.delimiter)
          return text.gsub(d.re) { |_, m| yield m } unless text.valid_encoding?

          no_check = Regex::MatchOptions::NO_UTF_CHECK
          anchored = Regex::MatchOptions::ANCHORED | no_check
          closers = [] of Int32
          at = first
          while at
            closers << at if d.closer.matches_at_byte_index?(text, at, anchored)
            at = text.byte_index(d.delimiter, at + 1)
          end
          return text if closers.empty?
          newlines = [] of Int32
          at = text.byte_index('\n', first)
          while at
            newlines << at
            at = text.byte_index('\n', at + 1)
          end

          width = d.delimiter.bytesize
          copied = 0
          String.build(text.bytesize) do |io|
            at = first
            while at
              body = at + width
              match = nil
              if closer = closers.bsearch { |c| c > body }
                line_end = newlines.bsearch { |n| n >= body } || text.bytesize
                match = d.re.match_at_byte_index(text, at, anchored) if closer < line_end
              end
              if match
                io.write(text.to_slice[copied, at - copied])
                io << yield match
                copied = match.byte_end(0)
                at = text.byte_index(d.delimiter, copied)
              else
                at = text.byte_index(d.delimiter, at + 1)
              end
            end
            io.write(text.to_slice[copied, text.bytesize - copied])
          end
        end

        # Per-call feature flags for `render`. `math` already existed as a
        # positional keyword arg; F10 adds four more opt-in transforms that
        # default OFF, so every existing call site (`Flags.new` == all
        # false except math defaults false too) renders identically.
        #
        # `raw_html` lets the author's inline HTML tags through as markup, as
        # the parser does in a paragraph. Off by default: only a caller that knows
        # safe mode is off may set it (see `ESCAPED_HTML_TAG_RE`).
        # `footnotes` means that a later pass will read references from
        # the generated HTML. Footnote bodies themselves skip that pass.
        record Flags, math : Bool = false, ins : Bool = false, mark : Bool = false, sub : Bool = false, sup : Bool = false,
          raw_html : Bool = false, footnotes : Bool = false

        # Math span patterns — canonical home for the whole pipeline
        # (MarkdownExtensions aliases these, mirroring INLINE_STRIKETHROUGH_RE).
        #
        # Display math must not cross a blank line (the body refuses to
        # consume a newline that starts one, whitespace-only lines
        # included): a stray unmatched `$$` would otherwise pair with a
        # legitimate `$$` several paragraphs later and swallow all the prose
        # in between. Blank lines are invalid inside LaTeX display math
        # anyway, so no real formula is lost. A line of nothing but `>`
        # markers is the blank line of a blockquote and ends it too: the
        # math pass re-quotes each line of a quoted formula's `<div>`, so
        # such a line split the div across two quote paragraphs (the tail
        # rendered as text, its `\]` collapsed to `]`).
        #
        # The body runs to the first `$$` and reads one way only, so its
        # loop is possessive: the lazy per-character form it replaces
        # (`(?:(?!\n[ \t\r]*\n).)*?`, same matches) kept a JIT frame per
        # character, and a stray `$$` before 150 KB of list or table rows
        # failed the build with "JIT stack limit reached".
        #
        # Inline math admits backslash escapes in the body (`$x = \$5$`) and
        # requires an unescaped, non-space-preceded closer. A body *ending*
        # in a literal `\` won't close — meaningless in LaTeX at the end of
        # a formula. A closer can only start where a run of plain characters
        # stops, so each run is taken whole (possessive): one JIT frame per
        # character failed a page with a ~100 KB formula on
        # "JIT stack limit reached".
        DISPLAY_MATH_RE = /\$\$((?:[^\n$]++|\$(?!\$)|\n(?![ \t\r>]*+\n))*+)\$\$/
        INLINE_MATH_RE  = /(?<![\\$])\$(?!\s)((?:[^\n$\\]++|\\[^\n])+?)(?<![\s\\])\$(?!\d)/

        # Placeholder comments left by `Core::Build::ShortcodeProcessor` for
        # already-rendered shortcodes (canonical home here, next to the other
        # inline patterns; the shortcode processor aliases it and emits the
        # matching text). They must ride through `render` untouched: the
        # HTML.escape at the top would otherwise turn them into
        # `&lt;!--…--&gt;`, which the post-Markdown replacement pass cannot
        # find — leaking the escaped comment into table cells, definition
        # bodies, and footnotes.
        SHORTCODE_PLACEHOLDER_RE = /<!--HWARO-SHORTCODE-PLACEHOLDER-\d+-->/
        # A line that opens with placeholders and then carries text: the
        # shortcode was called inline there, so the line is paragraph text,
        # not a raw HTML block or
        # an engine marker line (`MarkdownExtensions.engine_marker_line?`). A
        # line of placeholders alone stays a block. Anything else after them
        # is text, `<` included: hwaro's own passes turn `~~x~~` and `$x$` on
        # that line into `<del>`/`<span>` before the parser reads it, and inline
        # HTML there is inline, as it is with the call mid-line.
        # Possessive, so a second placeholder never counts as the "text".
        SHORTCODE_PLACEHOLDER_LEADS_TEXT_RE = /\A(?:<!--HWARO-SHORTCODE-PLACEHOLDER-\d+-->[ \t]*)++[^ \t\r\n]/
        SCPH_TOKEN_RE                       = /\x00SCPH(\d{1,9})\x00/
        MATHSPAN_TOKEN_RE                   = /\x00MATHSPAN(\d{1,9})\x00/
        CODESPAN_TOKEN_RE                   = /\x00CODESPAN(\d{1,9})\x00/
        LINK_TAG_TOKEN_RE                   = /\x00IMTAG(\d{1,9})\x00/
        # A CommonMark URI autolink (`<https://…>`) as `HTML.escape` left it.
        # One holding a link or image rendered before it is not a URL.
        AUTOLINK_RE = /&lt;(#{MarkdownEngine::Grammar::URI_SCHEME}(?:[^&<\x00-\x20\x7f]|\x00(?!IMTAG)|&(?!lt;|gt;))*+)&gt;/
        # An entity or numeric character reference as `HTML.escape` left it.
        ESCAPED_ENTITY_RE = /&amp;(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,31});/
        # An inline HTML open or close tag as `HTML.escape` left it: the
        # grammar of `MarkdownExtensions::HTML_TAG_RE` (the parser's OPEN_TAG and
        # CLOSE_TAG) with `<`, `>`, `"`, `'` and `&` in their escaped spelling,
        # so what is a tag in a paragraph is a tag here and `1 < 2`, `<3` or
        # `<a b=>` stay text. Comments, processing instructions, declarations
        # and CDATA are not matched and stay escaped: a comment is also how
        # the engine's own markers travel. A quoted value holding a NUL token
        # (a code span, backslash escape, link, math or shortcode stashed
        # inside an attribute) fails the match, and the tag stays escaped text.
        ESCAPED_ATTRIBUTE_VALUE = %q((?:(?:[^&=`\x00 \t\r\n]|&amp;)++|&#39;(?:[^&\x00]++|&(?!#39;))*+&#39;|&quot;(?:[^&\x00]++|&(?!quot;))*+&quot;))
        ESCAPED_ATTRIBUTE       = "(?:#{MarkdownEngine::Grammar::ATTRIBUTE_START}(?:#{MarkdownEngine::Grammar::ATTRIBUTE_EQUALS}#{ESCAPED_ATTRIBUTE_VALUE})?+)"
        ESCAPED_HTML_TAG_RE     = Regex.new(
          "&lt;#{MarkdownEngine::Grammar::TAG_NAME_STRING}#{ESCAPED_ATTRIBUTE}*+#{MarkdownEngine::Grammar::TAG_SPACE}/?&gt;|" \
          "&lt;/#{MarkdownEngine::Grammar::TAG_NAME_STRING}#{MarkdownEngine::Grammar::TAG_SPACE}&gt;")

        # Render a small inline-markdown subset over already-HTML-escaped or
        # raw text. Code spans are extracted first so their content survives
        # the other passes verbatim.
        #
        # With `flags.math`, `$…$`/`$$…$$` spans are stashed too and restored
        # UNtransformed: emphasis/strikethrough/link passes must not rewrite
        # formula internals (`$~~x~~$`, `$f([x])(y)$`), and the math
        # preprocess wraps the still-raw span afterwards.
        #
        # `flags` also controls the F10 opt-in inline markup (ins/mark/sub/sup).
        # Most cells are prose or a single code span. Keep the full
        # restricted grammar for mixed markup and all placeholder tokens.
        private MARKERS = begin
          table = StaticArray(Bool, 256).new(false)
          "\\`*_[~+=^$<&\0".each_byte { |byte| table[byte] = true }
          table
        end

        private def single_code_span?(text : String) : Bool
          text.bytesize > 2 && text.starts_with?('`') && text.byte_index('`', 1) == text.bytesize - 1
        end

        private def write_code(io : IO, body : Bytes) : Nil
          if body.first? == ' '.ord && body.last? == ' '.ord && body.any? { |byte| byte != ' '.ord }
            body = body[1, body.size - 2]
          end
          io << "<code>"
          HTML.escape(body, io)
          io << "</code>"
        end

        # A single emphasis or extension delimiter cannot open AND close a
        # span. Any possible escape, link, tag, entity or placeholder still
        # takes the full grammar, as do two or more such delimiters.
        private def text_and_code_only?(text : String) : Bool
          delimiter = false
          text.to_slice.each do |byte|
            next unless MARKERS[byte]
            case byte
            when '`'.ord
              next
            when '*'.ord, '_'.ord, '~'.ord, '+'.ord, '='.ord, '^'.ord, '$'.ord
              return false if delimiter
              delimiter = true
            else
              return false
            end
          end
          true
        end

        # Stream typical descriptions containing code directly into the
        # table. Use the same run matcher as the placeholder-based renderer.
        def render_to(io : IO, text : String, flags : Flags) : Nil
          if single_code_span?(text)
            write_code(io, text.to_slice[1, text.bytesize - 2])
          elsif text_and_code_only?(text)
            copied = 0
            if text.includes?('`')
              Utils::CodeSpans.each(text) do |start, ticks, finish|
                HTML.escape(text.to_slice[copied...start], io)
                write_code(io, text.to_slice[(start + ticks)...(finish - ticks)])
                copied = finish
              end
            end
            HTML.escape(text.to_slice[copied..], io)
          else
            io << render_markup(text, flags)
          end
        end

        def render(text : String, *, flags : Flags = Flags.new) : String
          if single_code_span?(text)
            return String.build { |io| write_code(io, text.to_slice[1, text.bytesize - 2]) }
          end
          return HTML.escape(text) unless text.to_slice.any? { |byte| MARKERS[byte] }
          render_markup(text, flags)
        end

        # Stash code on either side of link data independently. A tick
        # in a title cannot pair with one in the following prose. Keep
        # the restricted renderer's own treatment of raw HTML intact.
        private def escape_and_stash_code(text : String, spans : Array(String)) : String
          return HTML.escape(text) unless text.includes?('`')
          unless text.includes?("](") || (text.includes?('<') && text.includes?(':'))
            return stash_code(text, spans)
          end

          scanner = MarkdownEngine::Inline.new(MarkdownEngine::Links.new)
          String.build(text.bytesize) do |io|
            copied = 0
            scanner.each_literal(text, [] of Range(Int32, Int32)) do |start, finish, kind|
              next unless kind == :destination || kind == :autolink
              next unless text.to_slice[start...finish].includes?('`'.ord)
              io << stash_code(text.byte_slice(copied...start), spans)
              HTML.escape(text.to_slice[start...finish], io)
              copied = finish
            end
            io << stash_code(text.byte_slice(copied..), spans)
          end
        end

        private def stash_code(text : String, spans : Array(String)) : String
          Utils::CodeSpans.gsub(HTML.escape(text)) do |span, ticks|
            spans << strip_code_span_padding(span.byte_slice(ticks, span.bytesize - 2 * ticks))
            "\x00CODESPAN#{spans.size - 1}\x00"
          end
        end

        private def encode_backticks(url : String) : String
          url.includes?('`') ? url.gsub('`', "%60") : url
        end

        private def render_markup(text : String, flags : Flags) : String
          placeholders = [] of String
          if text.includes?("<!--HWARO-SHORTCODE-PLACEHOLDER-")
            text = text.gsub(SHORTCODE_PLACEHOLDER_RE) do |comment|
              placeholders << comment
              "\x00SCPH#{placeholders.size - 1}\x00"
            end
          end

          code_spans = [] of String
          result = escape_and_stash_code(text, code_spans)

          math_spans = [] of String
          if flags.math && result.includes?('$')
            result = result.gsub(DISPLAY_MATH_RE) do |match|
              math_spans << match
              "\x00MATHSPAN#{math_spans.size - 1}\x00"
            end
            result = result.gsub(INLINE_MATH_RE) do |match|
              math_spans << match
              "\x00MATHSPAN#{math_spans.size - 1}\x00"
            end
          end

          escapes = [] of String
          if result.includes?('\\')
            result = result.gsub(ESCAPE_RE) do
              escapes << $1
              "\x00ESC#{escapes.size - 1}\x00"
            end
          end

          # Placeholder tokens landing in ATTRIBUTE values are restored in
          # escaped form: substituting rendered shortcode HTML into an
          # attribute after Markdown would break out of it (the same
          # in-band channel the HID/footnote neutralization defends), and
          # the escaped comment matches the pre-stash rendering here.
          # Link TEXT keeps raw restore — it's element content,
          # consistent with paragraph text.
          # `result` was already HTML.escaped at the top, so label/url/title
          # are captured in their escaped form — emit them as-is (re-escaping
          # would double-encode `&` into `&amp;amp;`). Escape tokens are
          # restored in the URL/title BEFORE the scheme check, so
          # `javascript\:` cannot hide its colon from `safe_url?`.
          #
          # Each generated tag becomes an opaque token at once. Left in
          # `result`, its alt text and title were read again by the passes
          # below: a link or `<https://…>` inside a title put a second tag
          # and its quotes into the attribute, which let page text add an
          # `onerror` under `safe = true`. A token that lands in another
          # tag's destination or title goes back to its source text.
          link_tags = [] of String
          image_sources = [] of String
          result = replace_links(result, image: true) do |alt, url, title, rest|
            # The image description is plain text. Resolve its code
            # before the final pass emits <code> in element content.
            unless code_spans.empty?
              alt = alt.gsub(MATHSPAN_TOKEN_RE) { math_spans[$1.to_i]? || $0 } unless math_spans.empty?
              alt = alt.gsub(CODESPAN_TOKEN_RE) { code_spans[$1.to_i]? || $0 }
            end
            alt = escape_placeholder_tokens(alt, placeholders)
            url = encode_backticks(restore_escapes(escape_placeholder_tokens(url, placeholders), escapes))
            source = "![#{alt}](#{escape_placeholder_tokens(rest, placeholders)})"
            next source unless safe_url?(url)
            image_sources << source
            link_tags << %(<img src="#{url}" alt="#{alt}"#{title_attribute(title, placeholders, escapes)}>)
            "\x00IMTAG#{link_tags.size - 1}\x00"
          end
          # Only images are tokens here, so the size block belongs to one.
          if result.includes?("{width=")
            result = result.gsub(IMAGE_SIZE_RE) do |match|
              next match unless (index = $1.to_i) < link_tags.size
              link_tags[index] = %(#{link_tags[index].rchop} width="#{$3}"#{$4? ? %( height="#{$4}") : ""}>)
              image_sources[index] += $2
              "\x00IMTAG#{index}\x00"
            end
          end

          result = replace_links(result, image: false) do |link_text, url, title, rest|
            url = restore_image_sources(url, image_sources)
            title = title.try { |source| restore_image_sources(source, image_sources) }
            url = encode_backticks(restore_escapes(escape_placeholder_tokens(url, placeholders), escapes))
            if safe_url?(url)
              # The footnote pass still visits generated cells and definitions.
              # A reference inside this label would nest two anchors.
              link_text = link_text.gsub("[^", "[&#94;") if flags.footnotes
              # A stray marker inside the label cannot close one outside
              # the link, even when the page pass revisits this cell.
              if link_text.includes?("~~")
                link_text = gsub_delimited(link_text, STRIKETHROUGH) { |m| "<del>#{m[1]}</del>" }
                link_text = link_text.gsub("~~", "&#126;&#126;")
              end
              link_tags << %(<a href="#{url}"#{title_attribute(title, placeholders, escapes)}>)
              "\x00IMTAG#{link_tags.size - 1}\x00#{link_text}</a>"
            else
              "[#{link_text}](#{escape_placeholder_tokens(rest, placeholders)})"
            end
          end

          link_indices = image_sources.size...link_tags.size

          # `<scheme:…>` autolinks, as in a paragraph. The whole anchor rides
          # out the emphasis passes as an escape token, so a `_`/`*` in the
          # URL text stays literal.
          if result.includes?("&lt;")
            result = result.gsub(AUTOLINK_RE) do |match|
              url = restore_escapes(escape_placeholder_tokens($1, placeholders), escapes)
              url = url.gsub(MATHSPAN_TOKEN_RE) { math_spans[$1.to_i]? || $0 } unless math_spans.empty?
              next match unless safe_url?(url)
              # Cells and definitions still pass through the page-level
              # extensions. Keep the visible URL literal there as well.
              label = url
              label = label.gsub("[^", "[&#94;") if flags.footnotes && label.includes?("[^")
              label = label.gsub("~~", "&#126;&#126;") if label.includes?("~~")
              label = label.gsub('$', "&#36;") if flags.math && label.includes?('$')
              # The source was escaped before scanning. Encode the underlying
              # URI exactly once, leaving its visible spelling intact.
              href = MarkdownEngine::Entities.normalize_uri(HTML.unescape(url))
              escapes << %(<a href="#{HTML.escape(href)}">#{label}</a>)
              "\x00ESC#{escapes.size - 1}\x00"
            end
          end

          # The emphasis-like passes below run over rendered inline HTML so
          # link text gets formatting too. The generated <a>/<img> opening
          # tags stay opaque through them; otherwise delimiters in a valid
          # URL are inserted into an href/src attribute.

          # The author's inline tags, back in their raw form and opaque like
          # the tags above. Done here because everything a tag must not be
          # read out of is a token by now: code spans, math, backslash
          # escapes (`\<br>`), autolinks, and the generated <a>/<img> tags
          # with the destinations, titles and alt text they hold.
          if flags.raw_html && result.includes?("&lt;")
            result = result.gsub(ESCAPED_HTML_TAG_RE) do |tag|
              link_tags << HTML.unescape(tag)
              "\x00IMTAG#{link_tags.size - 1}\x00"
            end
          end

          result = render_emphasis(result, link_indices)
          result = gsub_delimited(result, STRIKETHROUGH) { |m| "<del>#{m[1]}</del>" }

          result = gsub_delimited(result, INS) { |m| "<ins>#{m[1]}</ins>" } if flags.ins
          result = gsub_delimited(result, MARK) { |m| "<mark>#{m[1]}</mark>" } if flags.mark
          result = result.gsub(INLINE_SUB_RE) { "<sub>#{$1}</sub>" } if flags.sub
          result = result.gsub(INLINE_SUP_RE) { "<sup>#{$1}</sup>" } if flags.sup

          # Entity references in text (`&copy;`, `&#124;`, `&nbsp;`) mean
          # their character, as in a paragraph. Done while the <a>/<img>
          # tags, code spans and backslash escapes are still tokens: a URL
          # keeps its escaped form, so `javascript&#58;` cannot slip past
          # `safe_url?`, and `` `&copy;` `` / `\&copy;` stay literal.
          result = result.gsub(ESCAPED_ENTITY_RE) { "&#{$1};" } if result.includes?("&amp;")

          unless link_tags.empty?
            result = result.gsub(LINK_TAG_TOKEN_RE) { link_tags[$1.to_i]?.try(&.itself) || $0 }
          end

          result = restore_escapes(result, escapes, footnotes: flags.footnotes)

          # One pass per token kind, not one `gsub` per span: the per-span
          # loop rescanned the whole string for every span, so a cell or
          # footnote with N code spans cost O(N²) — 20k spans took 10 s and
          # the 200 KB `` `a`a`a… `` pattern minutes, after #779 had made the
          # code-span REGEX itself linear.
          unless math_spans.empty?
            result = result.gsub(MATHSPAN_TOKEN_RE) { math_spans[$1.to_i]? || $0 }
          end

          unless code_spans.empty?
            # Tokens inside code spans restore ESCAPED, so a backticked
            # placeholder displays literally instead of being substituted —
            # the same thing the parser's code-span escaping guarantees for
            # paragraph text.
            result = result.gsub(CODESPAN_TOKEN_RE) do
              if content = code_spans[$1.to_i]?
                "<code>#{escape_placeholder_tokens(content, placeholders)}</code>"
              else
                $0
              end
            end
          end

          # Remaining tokens sit in element-content positions: restore the
          # raw comment so the post-Markdown replacement pass resolves it
          # (consistent with paragraph text, where the comment also rides
          # through the parser verbatim).
          unless placeholders.empty?
            result = result.gsub(SCPH_TOKEN_RE) { placeholders[$1.to_i]? || $0 }
          end

          result
        end

        private record EmphasisSink, io : IO do
          def emphasis(strong, opening)
            io << (opening ? "<" : "</") << (strong ? "strong>" : "em>")
          end
        end

        # Use the paragraph engine's Unicode flanking and nesting rules.
        # The only unescaped closing anchors here are ones we generated.
        # Resolve their labels independently, allowing emphasis around a
        # whole link but never across one of its boundaries.
        private def render_emphasis(text : String, links : Range(Int32, Int32)) : String
          return text unless text.includes?('*') || text.includes?('_')
          tokens = [] of MarkdownEngine::Token
          delimiters = MarkdownEngine::Delimiters.new(tokens)
          # Opaque tokens stand for punctuation-delimited constructs such
          # as `code`, <tags> and escapes. Preserve the original offsets.
          edges = text.includes?('\0') ? text.gsub('\0', '!') : text
          bottom = 0
          text.scan(/\*++|_++|\x00IMTAG(\d{1,9})\x00|<\/a>/) do |m|
            start = m.byte_begin(0)
            case marker = text.byte_at(start).unsafe_chr
            when '*', '_'
              delimiters.push(edges, start, marker, m.byte_end(0) - start)
            when '\0'
              bottom = delimiters.size if links.includes?(m[1].to_i)
            else
              delimiters.resolve(bottom)
              bottom = 0
            end
          end
          delimiters.finish
          String.build(text.bytesize) do |io|
            sink = EmphasisSink.new(io)
            copied = 0
            tokens.each do |token|
              io.write(text.to_slice[copied...token.start])
              delimiters.emit(token.closes, false, sink)
              io.write(text.to_slice[token.start, token.size])
              delimiters.emit(token.opens, true, sink)
              # The token now holds only the unmatched part of the run.
              copied = token.start + token.size
              marker = text.byte_at(token.start)
              while text.byte_at?(copied) == marker
                copied += 1
              end
            end
            io.write(text.to_slice[copied..])
          end
        end

        # Match brackets after code and escapes have become opaque. Only
        # closing a real link discards its outer openers. Images are
        # processed first so they can appear inside a link label.
        private def replace_links(text : String, *, image : Bool, & : String, String, String?, String -> String) : String
          return text unless text.includes?("](")
          return text if image && !text.includes?("![")
          bytes = text.to_slice
          brackets = [] of Int32
          String.build(text.bytesize) do |io|
            copied = 0
            pos = 0
            while pos < bytes.size
              char = bytes[pos]
              pos += 1
              if char === '['
                brackets << pos - 1
                next
              end
              next unless char === ']' && (open = brackets.pop?)
              next unless bytes[pos]? === '('
              if image
                next unless open > 0 && bytes[open - 1] === '!'
              end
              tail_start = pos + 1
              if tail = scan_link_tail(bytes, tail_start)
                dest, title, finish = tail
              elsif close = text.byte_index(')', tail_start)
                dest = text.byte_slice(tail_start...close)
                title = nil
                finish = close + 1
              else
                break
              end
              from = image ? open - 1 : open
              io.write bytes[copied...from]
              label = text.byte_slice(open + 1...pos - 1)
              io << yield(label, dest, title, text.byte_slice(tail_start...finish - 1))
              brackets.clear
              copied = pos = finish
            end
            io.write bytes[copied..]
          end
        end

        # Reads `destination "title")` from `start` (just past `](`):
        # a `<…>` destination or bare text with balanced parentheses, then an
        # optional title in `"…"`, `'…'` or `(…)`. Returns the destination,
        # the title and the byte offset just past the closing `)`, or nil.
        # `bytes` is HTML-escaped, so `<`, `"` and `'` read `&lt;`, `&quot;`
        # and `&#39;`.
        private def scan_link_tail(bytes : Bytes, start : Int32) : {String, String?, Int32}?
          i = skip_space(bytes, start)
          if bytes_at?(bytes, i, "&lt;")
            j = i + 4
            close = nil
            while j < bytes.size
              return if bytes[j] === '\n' || bytes_at?(bytes, j, "&lt;")
              if bytes_at?(bytes, j, "&gt;")
                close = j
                break
              end
              j += 1
            end
            return unless close
            dest = String.build(close - i - 4) do |io|
              bytes[i + 4...close].each do |byte|
                case byte
                when ' '.ord  then io << "%20"
                when '\t'.ord then io << "%09"
                else               io.write_byte(byte)
                end
              end
            end
            i = close + 4
          else
            return unless j = bare_destination_end(bytes, i)
            dest = String.new(bytes[i, j - i])
            i = j
          end

          k = skip_space(bytes, i)
          return {dest, nil, k + 1} if bytes[k]? === ')'
          return if k == i # a title needs whitespace before it

          opener, closer = if bytes_at?(bytes, k, "&quot;")
                             {"&quot;", "&quot;"}
                           elsif bytes_at?(bytes, k, "&#39;")
                             {"&#39;", "&#39;"}
                           elsif bytes[k]? === '('
                             {"(", ")"}
                           else
                             return
                           end
          title_start = k + opener.bytesize
          stop = Math.min(bytes.size, title_start + MAX_TITLE_BYTES)
          j = title_start
          while j < stop && !bytes_at?(bytes, j, closer)
            j += 1
          end
          return unless j < stop
          m = skip_space(bytes, j + closer.bytesize)
          return unless bytes[m]? === ')'
          {dest, String.new(bytes[title_start, j - title_start]), m + 1}
        end

        # Returns the byte offset after a bare Markdown link destination.
        # Nested parentheses belong to the destination; the first unmatched
        # closing parenthesis ends the link.
        def bare_destination_end(bytes : Bytes, start : Int32) : Int32?
          depth = 0
          pos = start
          while pos < bytes.size
            byte = bytes[pos]
            break if space?(byte)
            if byte === '('
              depth += 1
              return if depth > MAX_DEST_PAREN_DEPTH
            elsif byte === ')'
              break if depth.zero?
              depth -= 1
            end
            pos += 1
          end
          pos if depth.zero?
        end

        private def space?(byte : UInt8) : Bool
          byte === ' ' || byte === '\t' || byte === '\n' || byte === '\r'
        end

        private def skip_space(bytes : Bytes, i : Int32) : Int32
          while i < bytes.size && space?(bytes[i])
            i += 1
          end
          i
        end

        private def bytes_at?(bytes : Bytes, i : Int32, needle : String) : Bool
          return false if i + needle.bytesize > bytes.size
          needle.to_slice == bytes[i, needle.bytesize]
        end

        private def title_attribute(title : String?, placeholders : Array(String), escapes : Array(String)) : String
          return "" unless title
          %( title="#{restore_escapes(escape_placeholder_tokens(title, placeholders), escapes)}")
        end

        private def restore_image_sources(text : String, sources : Array(String)) : String
          return text if sources.empty? || !text.includes?('\u{0}')
          text.gsub(LINK_TAG_TOKEN_RE) { sources[$1.to_i]? || $0 }
        end

        private def restore_escapes(text : String, escapes : Array(String), *, footnotes : Bool = false) : String
          return text if escapes.empty? || !text.includes?('\u{0}')
          bracket_end = -1
          text.gsub(ESCAPE_TOKEN_RE) do |token|
            value = escapes[$1.to_i]? || token
            next value unless footnotes
            # The footnote pass still runs over pre-rendered cells and
            # definitions. Keep escaped punctuation distinct from source
            # syntax there, including the last literal slash in `\\[^a]`.
            start = $~.byte_begin(0)
            finish = $~.byte_end(0)
            case value
            when "["
              bracket_end = finish
              next "&#91;" if text.byte_at?(finish) == '^'.ord
            when "^"
              next "&#94;" if start == bracket_end || (start > 0 && text.byte_at(start - 1) == '['.ord)
            when "\\"
              next "&#92;" if bytes_at?(text.to_slice, finish, "[^")
            end
            value
          end
        end

        # CommonMark strips ONE leading and ONE trailing space from a code
        # span when both are present and the content isn't all spaces — that's
        # what makes `` `tick` `` render as `` `tick` `` rather than
        # `` ` tick ` ``. The parser already does this on the paragraph path; doing
        # it here keeps the two paths agreeing.
        private def strip_code_span_padding(content : String) : String
          return content unless content.starts_with?(' ') && content.ends_with?(' ')
          return content if content.each_char.all? { |c| c == ' ' }
          content[1...-1]
        end

        # Replaces stashed placeholder tokens with the HTML-escaped comment
        # text — for positions (attribute values, code spans) where the raw
        # comment must NOT survive to the post-Markdown replacement pass.
        private def escape_placeholder_tokens(text : String, placeholders : Array(String)) : String
          return text if placeholders.empty? || !text.includes?('\u{0}')
          text.gsub(SCPH_TOKEN_RE) do |token|
            comment = $1.to_i?.try { |idx| placeholders[idx]? }
            comment ? HTML.escape(comment) : token
          end
        end

        # Returns true for URLs we're willing to emit in a generated `href`/`src`.
        # Reject `javascript:`, `vbscript:`, `file:`, and non-image `data:` URIs.
        # Percent-decode first so encodings like `java%73cript:` don't slip past.
        # Also strip ASCII control/whitespace bytes (NUL–space and DEL) anywhere
        # in the decoded value: browsers ignore tabs/newlines/NULs inside a URL
        # scheme, so `java%09script:` would otherwise execute as `javascript:`.
        # The unsafe regexes are anchored at `^`, so stripping these from the
        # whole string only affects scheme detection, never legitimate URLs.
        def safe_url?(url : String) : Bool
          # `URI.decode` turns every `%XX` into a raw byte, so a legacy latin-1
          # escape (`/caf%E9.html`, exactly what an old CMS or an importer
          # emits) or a truncated `%FF` yields an invalid-UTF-8 String. Crystal's
          # PCRE2 runs in UTF mode and RAISES `ArgumentError: Regex match error`
          # the moment such a subject reaches a regex — which would abort the
          # whole build from a single table cell, footnote body, or `redirect_to`
          # front-matter value. Scrub first (a no-op that returns `self` for
          # valid UTF-8, so existing output stays byte-identical); U+FFFD can
          # never spell `javascript:`/`vbscript:`/`file:`/`data:`, so no
          # sanitization strength is lost. Same guard, same reason, as
          # `PathUtils.split_safe_segments`.
          decoded = URI.decode(url.strip).scrub.gsub(/[\x00-\x20\x7f]/, "")
          return true if UNSAFE_DATA_PROTOCOL_RE.matches?(decoded)
          !UNSAFE_PROTOCOL_RE.matches?(decoded)
        end
      end
    end
  end
end
