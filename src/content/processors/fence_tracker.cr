# Shared fenced-code-block tracker for line-by-line markdown walkers.
#
# `MarkdownExtensions.process_lines_fence_aware`, the math chunker, the
# definition-list detector, and `TableParser.process` all need the same
# answer to "is this line fenced-code content?". Keeping one implementation
# stops the walkers drifting from each other — and from the block
# parser, which is what actually decides how the page renders.

require "../markdown_engine/blocks"
require "./inline_markdown"

module Hwaro
  module Content
    module Processors
      # CommonMark-faithful fence state machine:
      #
      # - An opener is a run of 3+ backticks or tildes indented at most 3
      #   spaces. A backtick fence's info string may not contain a backtick
      #   (CommonMark treats such a line as inline code, not a fence).
      # - The closer must use the same character, be at least as long as the
      #   opener, and carry nothing but whitespace after the run. A shorter
      #   run, the other character, or trailing text is fence *content* —
      #   this is what keeps ``` examples nested inside ```` fences (and
      #   "```ruby" lines inside an open fence) verbatim.
      # - Lines indented 4+ spaces (or starting with a tab) are indented-code
      #   context where ```/~~~ is literal text, never a delimiter. Whole
      #   indented-code *runs* are tracked as verbatim too: a 4+-indented
      #   non-blank line opens a run when nothing before it can absorb the
      #   indent — after a blank line, or directly after an ATX heading,
      #   which CommonMark lets indented code follow with no
      #   blank line in between. Inside a list item the run opens only
      #   four columns beyond the item's content column (tabs expanded to
      #   4-column stops), and it survives blanks until the first non-blank
      #   line back under that column.
      # - List items are tracked as a stack of content columns, one entry
      #   per open item, at ANY indentation: a nested `- b` sits wherever
      #   its parent's content puts it, four spaces or a tab included. The
      #   stack errs toward keeping items open — a marker always pushes, an
      #   item is only popped by a marker left of its content or by a
      #   non-blank line left of its content after a blank line (the one
      #   case where the parser certainly closes it). A stale item can only make
      #   a line look *less* like code (today's under-protective
      #   behaviour); a missed one would make real list content look like
      #   code and silently skip every extension on it. Items are keyed by
      #   blockquote depth, so a quote inside an item never pops the item,
      #   while a `>` marker left of an item's content closes it.
      #   Column arithmetic mirrors the parser, including its quirks (tabs after
      #   a list marker and after `>` are measured from the parser's column,
      #   not the true one). Lines inside a generic HTML block (`<div>` …
      #   blank line, `<!--` … `-->`) never open indented code, since the parser
      #   passes them through as raw HTML; the block ends where the parser's does,
      #   including when its list item or quote ends. Walkers built with
      #   `raw_html_code: false` skip this, like raw code blocks. Known limit: a fence closer
      #   followed directly by indented code opens no run.
      # - Fences inside blockquotes (`> ```) are tracked too: the leading
      #   `>` markers are stripped before the opener/closer rules apply, and
      #   the marker depth is remembered. Because CommonMark gives fenced
      #   code no lazy continuation, a line missing the fence's markers ends
      #   the quote — and the fence with it — and is re-evaluated as a
      #   potential new opener. Inside an open fence, only the fence's own
      #   marker depth is stripped, so a `> ```' line stays literal content
      #   of a top-level fence. Known limits: fences at 4+ absolute indent
      #   inside list items are still invisible, and tab-formed `>` markers
      #   (`>\t`) are not recognized.
      class FenceTracker
        # A bullet or ordered-list marker, matched after the line's leading
        # whitespace (so at any indentation — which list it belongs to is
        # decided by the item stack), followed by a space/tab or nothing
        # (CommonMark's empty item). Over-matching (a `* * *` thematic break,
        # a `2.` that cannot interrupt a paragraph) only pushes a stale item,
        # which errs toward "not code".
        LIST_MARKER_RE = /\A(?:[-*+]|[0-9]{1,9}[.)])(?=[ \t]|\r?\n?\z)/

        # These CommonMark raw HTML blocks (type 1) leave their contents
        # uninterpreted. Preprocessors must treat them like code so math,
        # footnotes, and inline markup do not rewrite script/style or
        # preformatted text. The tag name must end at whitespace, `>` or the
        # line end — `<style-guide>` or `<pre-view>` is an ordinary element —
        # and the block ends at the first line containing ANY of the closing
        # tags, whichever element opened it.
        RAW_HTML_CODE_OPEN_RE  = /\A {0,3}<(pre|script|style|textarea)(?:[\s>]|\z)/i
        RAW_HTML_CODE_CLOSE_RE = /<\/(?:pre|script|style|textarea)\s*>/i

        # Starts of CommonMark HTML blocks that run to a blank line (the parser's
        # HTML_BLOCK_OPEN types 6 and 7, the latter with possessive
        # quantifiers so a long line cannot exhaust the PCRE JIT stack).
        HTML_BLOCK_TAG_RE      = /\A {0,3}<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|section|source|title|summary|table|tbody|td|tfoot|th|thead|tr|track|ul)(?:\s|\/?>|\z)/i
        HTML_BLOCK_LONE_TAG_RE = /\A {0,3}(?:<[A-Za-z][A-Za-z0-9-]*+(?:\s++[a-zA-Z_:][a-zA-Z0-9:._-]*+(?:\s*+=\s*+(?:[^"'=<>`\x00-\x20]++|'[^']*+'|"[^"]*+"))?+)*+\s*+\/?>|<\/[A-Za-z][A-Za-z0-9-]*+\s*+>)\s*\z/

        # What ends the HTML blocks that run to a marker, not a blank line
        # (CommonMark types 2-5), keyed by `@html_block`.
        HTML_BLOCK_END = {2 => "-->", 3 => "?>", 4 => ">", 5 => "]]>"}

        # An ATX heading at up to 3 spaces indent: 1-6 `#` followed by a
        # space/tab or nothing but the line ending. Only used to let an
        # indented-code run open on the line right after a heading — the
        # blank line the run otherwise needs is what CommonMark requires to
        # keep indented code from interrupting a *paragraph*, and a heading
        # is not a paragraph. The parser opens the code block there, so without
        # this the walkers transformed lines the parser renders verbatim (a
        # shortcode expanded on such a line left an escaped placeholder
        # comment stranded inside `<pre><code>`). The other paragraph-ending
        # blocks (setext underlines, thematic breaks, HTML blocks) are not
        # recognized here: they are ambiguous line-locally, and missing them
        # only keeps today's under-protective behavior.
        ATX_HEADING_RE = /\A {0,3}\#{1,6}(?:[ \t]|\r?\n?\z)/

        # A footnote definition line, in the shape
        # `MarkdownExtensions.preprocess_footnotes` extracts.
        FOOTNOTE_DEF_RE = /\A {0,3}\[\^[^\]]+\]:[^\n]/

        @in_fence = false
        @fence_char = '`'
        @fence_len = 0
        @fence_bq_depth = 0
        # Content column of the list item holding the open fence (0 outside
        # one): the closer is indented relative to it, like the opener.
        @fence_base = 0
        @in_raw_html_code = false
        @raw_html_code_bq_depth = 0
        # The open raw-HTML code block's tag (`pre`, `script`…), when it
        # opened at the top level, outside any blockquote or list item.
        @raw_html_code_top_tag : String? = nil
        @in_indented_code = false
        @indented_code_column = 4
        @indented_code_bq_depth = 0
        # Open list items as {blockquote depth, content column, serial},
        # outermost first. The serial (never reused) tells an item apart
        # from a sibling that later opens at the same column.
        @list_items = [] of {Int32, Int32, Int32}
        @item_serial = 0
        @prev_blank = true
        @prev_atx_heading = false
        # Byte offset of the innermost item's text on the last marker line
        # (nil when the item is empty or starts with indented code).
        @item_text : Int32? = nil
        # Whether that text is indented code (`-     x`).
        @item_is_code = false
        # Deepest blockquote that may still hold an open paragraph: raised by
        # any line at a deeper quote, lowered only by a blank line (which
        # closes the paragraph and every quote deeper than its markers).
        @open_quote_depth = 0
        # The last line opened an empty list item (`-` alone). If the next
        # line is blank the item is over: an item may begin with at most
        # one blank line, and an empty one followed by a blank has none.
        @empty_item_open = false
        # An open generic HTML block (0 none, 1 ends at a blank line — the
        # CommonMark type 6/7 blocks, 2..5 a comment, processing instruction,
        # declaration or CDATA section ending at the `HTML_BLOCK_END` marker)
        # and the quote depth it lives in. Its lines are raw HTML to the parser, so
        # they never open indented code. Only that suppression is modelled:
        # a block tracked too long merely leaves lines unprotected.
        @html_block = 0
        @html_block_bq_depth = 0
        # Content column of the list item holding the HTML block: a
        # non-blank line left of it closes the item and the block with it.
        @html_block_column = 0
        # The previous line left a paragraph open (plain text, or a list
        # item's first text), at this quote depth and container column.
        # Only a paragraph admits lazy continuation lines, and a lone-tag
        # HTML block (type 7) cannot interrupt one.
        @paragraph_open = false
        @paragraph_depth = 0
        @paragraph_column = 0
        # Inside a footnote definition's body (`footnote_bodies: true` only):
        # the lines after a `[^label]: text` line that
        # `MarkdownExtensions.preprocess_footnotes` collects into the note —
        # blank lines and 4-space/tab-indented ones, up to the first other
        # line. They are footnote text, not
        # indented code: the collector consumes them before the parser runs, so a
        # blank-line-separated second paragraph (`    More text.`) must not
        # read as an indented-code run. Treating it as code kept shortcodes
        # and wikilinks there literal while the paragraph still rendered as
        # footnote text.
        @footnote_body = false
        # The last line fed was raw HTML to the parser: it opened or continued a
        # generic HTML block (no inline parsing happens there).
        getter? html_block_line = false
        # The last line fed opened a list item that the parser starts: a list
        # marker, unless it sits in the open paragraph's container and is an
        # item CommonMark forbids from interrupting a paragraph (an empty one,
        # or an ordered one not starting at 1), which is continuation text.
        getter? list_item_line = false
        # Content column and serial (see `item_open?`) of the list item
        # holding the last line fed, when that line sits outside any
        # blockquote (0 and nil otherwise, and for a line `fence_line?`
        # passed through verbatim). On a list marker line it is the item
        # enclosing the one the marker opens. Markup a pass puts in place of
        # the line starts at that column to stay inside that item.
        getter line_container_column = 0
        getter line_container_item : Int32? = nil

        # `raw_html_code: false` turns off raw-HTML code-block tracking and
        # generic HTML-block tracking.
        # Only the Markdown-extension walkers treat `<pre>`/`<script>`/
        # `<style>`/`<textarea>` blocks as opaque; shortcode expansion (and
        # the checks that must agree with it) keeps its long-standing
        # behaviour of seeing inside. `html_blocks: false` keeps the raw
        # code blocks opaque but turns generic HTML-block tracking off
        # (definition-list extraction, which escapes raw-HTML term lines).
        # `footnote_bodies: true` reads a footnote definition's indented
        # continuation lines as text instead of indented code (see
        # `@footnote_body`), for the walkers whose rewrite also applies on a
        # footnote's first line — shortcodes and wikilinks. Block-level
        # walkers (tables, transclusion) keep reading them as code: a
        # footnote body holds no block elements.
        def initialize(raw_html_code : Bool = true, html_blocks : Bool = raw_html_code, footnote_bodies : Bool = false)
          @track_raw_html_code = raw_html_code
          @track_html_blocks = raw_html_code && html_blocks
          @track_footnote_bodies = footnote_bodies
        end

        # Feed the next line (with or without its trailing newline).
        # Returns true when the line must pass through verbatim: a fence
        # delimiter or any line inside an open fence.
        def fence_line?(line : String) : Bool
          # Consumed and cleared up front so every early return below (fence
          # content, an ongoing indented-code run) leaves the flag false —
          # only the plain-text tail re-arms it.
          prev_atx_heading = @prev_atx_heading
          @prev_atx_heading = false
          paragraph_open = @paragraph_open
          @paragraph_open = false
          @html_block_line = false
          @list_item_line = false
          @line_container_column = 0
          @line_container_item = nil

          if @footnote_body
            # The collector's own rule: a blank or indented line continues
            # the note, any other line ends it. The parser sees each consumed line
            # as a blank one.
            if line.blank? || line.starts_with?("    ") || line.starts_with?('\t')
              @prev_blank = true
              return false
            end
            @footnote_body = false
          end

          # At the document root a line starting with a letter can only
          # open or continue a paragraph. Keep its state for the next line
          # (notably indented text and HTML), without parsing containers.
          if !@in_fence && !@in_raw_html_code && !@in_indented_code && @html_block.zero? &&
             @open_quote_depth.zero? && @list_items.empty? && !@empty_item_open
            if line.empty? || line == "\n" || line == "\r\n"
              @prev_blank = true
              return false
            elsif line[0].letter?
              @prev_blank = false
              @paragraph_open = true
              @paragraph_depth = 0
              @paragraph_column = 0
              return false
            end
          end

          if @in_fence
            content, depth = strip_blockquote_markers(line, @fence_bq_depth)
            # A non-blank line left of the list item's content ends the item
            # and the fence with it, as a missing quote marker does below.
            column = @fence_base.zero? || content.blank? ? nil : item_column(line, content, depth)
            if depth == @fence_bq_depth && !(column && column < @fence_base) && !quote_left_of_item?(line, depth)
              if !indented_beyond?(line, content, depth, @fence_base) && closes_fence?(content.lstrip)
                @in_fence = false
                # Nor does a fence leave a paragraph open. In raw HTML it was none.
                @prev_atx_heading = @html_block.zero?
              end
              @prev_blank = false
              return true
            end
            @list_items.reject! { |item| item[0] == depth && item[1] > column } if column
            # The fence's blockquote marker is gone: the quote ends here
            # and takes the fence with it (no lazy continuation for fenced
            # code). Fall through so this same line can open a new fence.
            @in_fence = false
          end

          content, depth = strip_blockquote_markers(line)
          blank = content.blank?

          # A line deeper than any quote still open starts a new blockquote,
          # which holds no paragraph yet — indented code may open at once.
          # A shallower line may be a lazy paragraph continuation, so the
          # open depth only drops at a blank line.
          #
          # Inside a generic HTML block every line is raw HTML — a `>` there
          # is text — so none of that applies.
          in_html = inside_html_block?(content, depth, blank)
          in_html_block = @track_html_blocks && in_html
          close_items_left_of_quote_markers(line, depth) unless depth.zero? || in_html_block
          quote_opened = !in_html_block && depth > @open_quote_depth
          if (blank || !paragraph_open) && !in_html_block
            # A line outside a quote with no paragraph to continue lazily
            # (or a blank one) closes that quote, and the list items inside.
            @list_items.reject! { |item| item[0] > depth }
          end
          @open_quote_depth = depth if blank || quote_opened
          if @empty_item_open
            # `pop?`: a blockquote marker on this same line may already have
            # closed the empty item (`*` then `> >`), leaving nothing to pop.
            @list_items.pop? if blank
            @empty_item_open = false
          end

          if @track_raw_html_code
            if @in_raw_html_code
              if depth != @raw_html_code_bq_depth
                # Raw HTML blocks inside a blockquote end when the quote ends.
                @in_raw_html_code = false
              else
                @in_raw_html_code = false if RAW_HTML_CODE_CLOSE_RE.matches?(content)
                @prev_blank = false
                return true
              end
            end

            if (content.starts_with?('<') || content.starts_with?(' ')) && (raw = RAW_HTML_CODE_OPEN_RE.match(content))
              @in_raw_html_code = !RAW_HTML_CODE_CLOSE_RE.matches?(content)
              @raw_html_code_bq_depth = depth
              # The opener sits at column 0-3, so it is in a list item only
              # if one has its content there; a line opening an HTML block
              # is never a lazy continuation, so an item further right ends.
              @raw_html_code_top_tag = (raw[1].downcase if depth.zero? && list_item_at(0, content.size - content.lstrip.size).nil?)
              @prev_blank = false
              return true
            end
          end

          prefix, tab_consumed = depth.zero? ? {0, false} : blockquote_prefix_column(line, depth)
          column, text_start = leading_columns(content, prefix, tab_consumed)

          code_left_quote = false
          if @in_indented_code
            if blank
              @prev_blank = true
              return true
            elsif depth == @indented_code_bq_depth && column >= @indented_code_column
              @prev_blank = false
              return true
            end
            # First non-blank line back under the run's column ends the run
            # and is evaluated normally below. Code has no lazy
            # continuation, so a line at another quote depth closes the
            # quote (or opens one) with no paragraph for indented code to
            # interrupt.
            code_left_quote = depth != @indented_code_bq_depth
            @in_indented_code = false
          end

          if !blank && @prev_blank
            # After a blank line, a line left of an item's content column
            # closes that item; items of quotes that ended at the blank line
            # are dropped. (Items of an enclosing container are closed by
            # this line's `>` markers instead, above.)
            @list_items.reject! { |item| item[0] > depth || (item[0] == depth && item[1] > column) }
          end

          if !blank && !in_html_block && (@prev_blank || prev_atx_heading || quote_opened || code_left_quote)
            base = list_content_column(depth, column)
            if column - base >= 4
              @in_indented_code = true
              @indented_code_column = base + 4
              @indented_code_bq_depth = depth
              @prev_blank = false
              return true
            end
          end

          in_paragraph = paragraph_open && depth == @paragraph_depth && column >= @paragraph_column
          if depth.zero? && (holder = list_item_at(depth, column))
            @line_container_column, @line_container_item = holder[1], holder[2]
          end
          marker_item = blank || in_html_block ? nil : track_list_item(content, depth, column, text_start, prefix)
          # `in_paragraph` also holds after lines that are no paragraph to the parser
          # (a thematic break, a comment, a lone template call), so an item it
          # seems to forbid is tracked all the same, but protects no code.
          @list_item_line = !marker_item.nil? && (!in_paragraph || interrupting_item?(content, text_start))
          @open_quote_depth = depth if @list_item_line && depth < @open_quote_depth
          item_text = @item_text if @list_item_line && !in_html
          if marker_item && @list_item_line && !in_html && @item_is_code
            @in_indented_code = true
            @indented_code_column = marker_item + 4
            @indented_code_bq_depth = depth
            @prev_blank = false
            return true
          end
          if marker_item && (start = item_text) && content.byte_at?(start) === '>' && @list_items.size <= MarkdownEngine::Blocks::MAX_OPEN_PER_LINE
            return quote_in_item?(line, content, depth, marker_item, start)
          end
          container_column = marker_item || list_content_column(depth, column)
          if depth.zero? && !marker_item
            holder = list_item_at(depth, column)
            @line_container_column, @line_container_item = holder ? {holder[1], holder[2]} : {0, nil}
          end
          stripped = content.lstrip
          opened_html = !blank && !in_html && stripped.starts_with?('<') &&
                        open_html_block(stripped, depth, column, container_column, paragraph_open && depth == @paragraph_depth && column >= @paragraph_column) &&
                        @track_html_blocks

          @html_block_line = in_html_block || opened_html
          heading = stripped.starts_with?('#') && ATX_HEADING_RE.matches?(content)
          # On a marker line the fence opens in the item's text (`- ```sh`),
          # if the parser starts the item (`2. ```` cannot interrupt a paragraph).
          fence_text = if marker_item
                         @item_text.try { |offset| content.byte_slice(offset) } if @list_item_line
                       else
                         stripped
                       end
          fence_run = fence_text.nil? || column - container_column >= 4 ? nil : opener_run(fence_text)
          if heading || (fence_run && !marker_item)
            # Headings and fences are never lazy continuations: one left of
            # an item's content closes it, like a line after a blank.
            @list_items.reject! { |item| item[0] > depth || (item[0] == depth && item[1] > column) }
          end

          if (run = fence_run) && fence_text
            @in_fence = true
            @fence_char = fence_text[0]
            @fence_len = run
            @fence_bq_depth = depth
            @fence_base = container_column
            @prev_blank = false
            true
          else
            @footnote_body = @track_footnote_bodies && !blank && line.includes?("[^") && FOOTNOTE_DEF_RE.matches?(line)
            @prev_blank = blank
            @prev_atx_heading = heading
            unless blank || heading || in_html_block || opened_html || @empty_item_open
              @paragraph_open = true
              @paragraph_depth = depth
              @paragraph_column = container_column
            end
            false
          end
        end

        # `- > ```: the quote on a marker line holds what it would hold on a
        # line of its own, at the item's content column.
        private def quote_in_item?(line : String, content : String, depth : Int32, column : Int32, start : Int32) : Bool
          container = {@line_container_column, @line_container_item}
          @list_items.reject! { |item| item[0] > depth }
          @open_quote_depth = depth
          @prev_blank = false
          prefix = line.byte_slice(0, line.bytesize - content.bytesize)
          prefix += " " if prefix.ends_with?('>') # which takes one space
          code = fence_line?("#{prefix}#{" " * column}#{content.byte_slice(start)}")
          @line_container_column, @line_container_item = container
          @list_item_line = true
          code
        end

        # The line that closes a block still open after the last line fed,
        # so markup a pass appends after it (a container's `</div>`, the
        # footnote block) does not land inside it; nil when none is open.
        # CommonMark runs an unclosed fence, and a `<pre>`/`<script>`/
        # `<style>`/`<textarea>` block, to the end of the document. A fence
        # in a list item is closed at the item's content column, so markup
        # emitted there is still in the item. One inside a blockquote needs
        # no closer: the appended marker-less line ends the quote and the
        # fence with it. Only a raw-HTML block opened at the top level gets
        # its end tag: the tracker does not follow one in a list item to
        # the item's end.
        def open_block_closer : String?
          if @in_fence
            return unless @fence_bq_depth.zero?
            " " * @fence_base + @fence_char.to_s * @fence_len
          elsif @in_raw_html_code && (tag = @raw_html_code_top_tag)
            "</#{tag}>"
          end
        end

        # Whether the list item with this serial (`line_container_item`) is
        # still open after the last line fed.
        def item_open?(serial : Int32) : Bool
          @list_items.any? { |item| item[2] == serial }
        end

        private def indented?(content : String) : Bool
          content.starts_with?("    ") || content.starts_with?('\t')
        end

        # Whether `content` sits 4+ columns beyond `base`, the content column
        # of the enclosing list item (0 outside one: plain 4+ indentation).
        private def indented_beyond?(line : String, content : String, depth : Int32, base : Int32) : Bool
          return indented?(content) if base.zero?
          item_column(line, content, depth) - base >= 4
        end

        # A table scans ahead without advancing the tracker. Measure its
        # rows from the enclosing list, including a quote's share of a tab.
        def block_indent(line : String, content : String, depth : Int32) : {Int32, Int32}
          prefix, tab_consumed = depth.zero? ? {0, false} : blockquote_prefix_column(line, depth)
          column, offset = leading_columns(content, prefix, tab_consumed)
          {column - list_content_column(depth, column), offset}
        end

        # Column of `content`'s first non-whitespace character, measured
        # like a list item's content column.
        private def item_column(line : String, content : String, depth : Int32) : Int32
          prefix, tab_consumed = depth.zero? ? {0, false} : blockquote_prefix_column(line, depth)
          leading_columns(content, prefix, tab_consumed)[0]
        end

        # The columns before a blockquote marker at `pos` and the offset after
        # it: at most 3, beyond the content column of the list item (of the
        # quote `level`) that holds the marker. Tabs count at the start of the
        # line only, where their width is known.
        private def blockquote_marker(slice : Bytes, pos : Int32, level : Int32) : {Int32, Int32}?
          tabs = pos.zero?
          spaces = 0
          while pos < slice.size && (slice[pos] === ' ' || (tabs && slice[pos] === '\t'))
            spaces += slice[pos] === ' ' ? 1 : 4 - spaces % 4
            pos += 1
          end
          return unless pos < slice.size && slice[pos] === '>'
          return if spaces > 3 && spaces - list_content_column(level, spaces) > 3
          {spaces, pos + 1}
        end

        # Consumes up to `max_depth` leading blockquote markers (each up to
        # 3 spaces, a `>`, and one optional space) and returns the remainder
        # plus the number of markers consumed. Byte scan: every byte that
        # can form a marker is ASCII, and ordinary lines exit on the first
        # byte — this runs several times per line across the walkers.
        private def strip_blockquote_markers(line : String, max_depth : Int32 = MarkdownEngine::Blocks::MAX_OPEN_PER_LINE) : {String, Int32}
          slice = line.to_slice
          pos = 0
          depth = 0
          while depth < max_depth
            break unless marker = blockquote_marker(slice, pos, depth)
            pos = marker[1]
            pos += 1 if pos < slice.size && slice[pos] === ' '
            depth += 1
          end
          return {line, 0} if depth.zero?
          {line.byte_slice(pos, line.bytesize - pos), depth}
        end

        private def opener_run(stripped : String) : Int32?
          char = stripped[0]?
          return unless char
          return unless char == '`' || char == '~'
          run = run_length(stripped, char)
          return if run < 3
          return if char == '`' && stripped.index('`', run)
          run
        end

        private def closes_fence?(stripped : String) : Bool
          run = run_length(stripped, @fence_char)
          run >= @fence_len && stripped[run..].blank?
        end

        # The column the parser has reached after consuming `depth` blockquote
        # markers. The parser never advances its column over the up-to-3 spaces
        # before a `>` (`advance_next_nonspace` updates only the offset), so
        # only an enclosing list item's content column, the `>`, and its
        # optional following space count. A tab after
        # `>` counts one column and stays in the content, exactly as
        # `strip_blockquote_markers` leaves it — unless that one column
        # reaches a tab stop, in which case the parser consumed the whole tab and
        # the flag tells `leading_columns` to skip it.
        private def blockquote_prefix_column(line : String, depth : Int32) : {Int32, Bool}
          slice = line.to_slice
          pos = 0
          column = 0
          depth.times do |level|
            break unless marker = blockquote_marker(slice, pos, level)
            spaces, pos = marker
            # A list item holding this quote was consumed first, by columns.
            column += list_content_column(level, spaces) + 1
            if pos < slice.size && slice[pos] === ' '
              pos += 1
              column += 1
            elsif pos < slice.size && slice[pos] === '\t'
              # One column of the tab is the optional space; when that is
              # the whole tab (it ends on a tab stop), the parser consumes it.
              return {column + 1, true} if column % 4 == 3
              column += 1
            end
          end
          {column, false}
        end

        # Whether this line continues a generic HTML block opened earlier
        # (updating the block's state), so it cannot be indented code.
        private def inside_html_block?(content : String, depth : Int32, blank : Bool) : Bool
          return false if @html_block.zero?
          # Leaving the block's quote or list item ends it (HTML has no
          # lazy continuation); a deeper `>` is just more HTML. The column
          # is measured without the quote prefix: only tabs can make it
          # differ from the parser's, and then only by a few columns.
          if depth < @html_block_bq_depth || (blank && @html_block == 1) ||
             (!blank && depth == @html_block_bq_depth && leading_columns(content, 0)[0] < @html_block_column)
            @html_block = 0
            return false
          end
          @html_block = 0 if (close = HTML_BLOCK_END[@html_block]?) && content.includes?(close)
          true
        end

        # Opens an HTML block when this line starts one in the parser: the tag at
        # most 3 columns into its container (deeper is paragraph text or
        # code), and a lone tag (type 7) only where it does not continue an
        # open paragraph. Returns whether the line is an HTML block line.
        private def open_html_block(stripped : String, depth : Int32, column : Int32, container_column : Int32, in_paragraph : Bool) : Bool
          return false if column - container_column >= 4
          # A shortcode placeholder followed by text is paragraph text in
          # MarkdownEngine::Blocks (see PLACEHOLDER_PROSE).
          return false if InlineMarkdown::SHORTCODE_PLACEHOLDER_LEADS_TEXT_RE.matches?(stripped)
          if stripped.starts_with?("<!--")
            # `-->` may close it on the same line — even `<!-->`/`<!--->`.
            return true if stripped.index("-->", 2)
            @html_block = 2
          elsif stripped.starts_with?("<?")
            return true if stripped.index("?>", 2)
            @html_block = 3
          elsif stripped.starts_with?("<![CDATA[")
            return true if stripped.index("]]>", 9)
            @html_block = 5
          elsif stripped.matches?(/\A<![A-Za-z]/)
            return true if stripped.index('>', 2)
            @html_block = 4
          elsif HTML_BLOCK_TAG_RE.matches?(stripped)
            @html_block = 1
          elsif !in_paragraph && HTML_BLOCK_LONE_TAG_RE.matches?(stripped)
            @html_block = 1
          else
            return false
          end
          @html_block_bq_depth = depth
          @html_block_column = container_column
          true
        end

        # A `>` marker left of an open item's content column cannot sit
        # inside that item: the item closes (a blockquote start is never a
        # lazy continuation), and with it every item of the quotes nested in
        # it. Marker `level` is measured from the content of quote depth
        # `level`, where that depth's items keep their columns.
        private def close_items_left_of_quote_markers(line : String, depth : Int32) : Nil
          each_item_left_of_quote_marker(line, depth) do |level, spaces|
            @list_items.reject! { |item| item[0] > level || (item[0] == level && item[1] > spaces) }
            # The quotes in it end as well, so this marker opens a new one.
            @open_quote_depth = level if level < @open_quote_depth
          end
        end

        private def quote_left_of_item?(line : String, depth : Int32) : Bool
          each_item_left_of_quote_marker(line, depth) { return true }
          false
        end

        private def each_item_left_of_quote_marker(line : String, depth : Int32, & : Int32, Int32 ->) : Nil
          return if @list_items.empty?

          slice = line.to_slice
          pos = 0
          depth.times do |level|
            break unless marker = blockquote_marker(slice, pos, level)
            spaces, pos = marker
            yield level, spaces if @list_items.any? { |item| item[0] == level && item[1] > spaces }
            pos += 1 if pos < slice.size && slice[pos] === ' '
          end
        end

        # Column of the first non-whitespace character, measured from the
        # end of the stripped blockquote prefix (`prefix` columns wide) but
        # with tabs advancing to the next absolute multiple of 4, as the parser
        # expands them; plus that character's byte offset.
        private def leading_columns(content : String, prefix : Int32, tab_consumed : Bool = false) : {Int32, Int32}
          column = prefix
          offset = tab_consumed && content.starts_with?('\t') ? 1 : 0
          content.to_slice[offset..].each do |byte|
            if byte === ' '
              column += 1
            elsif byte === '\t'
              column += 4 - column % 4
            else
              break
            end
            offset += 1
          end
          {column - prefix, offset}
        end

        # The content column of the innermost open item (at this blockquote
        # depth) that a line starting at `column` sits inside; 0 outside any.
        private def list_content_column(depth : Int32, column : Int32) : Int32
          list_item_at(depth, column).try(&.[1]) || 0
        end

        # The innermost open item (at this blockquote depth) that a line
        # starting at `column` sits inside.
        private def list_item_at(depth : Int32, column : Int32) : {Int32, Int32, Int32}?
          @list_items.reverse_each do |item|
            return item if item[0] == depth && item[1] <= column
          end
          nil
        end

        # A list marker less than 4 columns right of its container's content
        # opens an item (4+ is paragraph continuation or code, never a
        # marker): items whose content starts right of the marker cannot
        # contain it and close. The new item's content column follows
        # the block parser's list marker rule — the text after 1-4 columns of
        # whitespace, or one column past the marker for an empty item or one
        # whose text is itself indented code (5+ columns). The parser measures
        # tabs after the marker from the container's content column plus the
        # marker width (it never advances its column to the marker), so the
        # same virtual column is used here. Text that is itself a marker
        # (`- - b`, `* * *`) opens a nested item at that content column.
        # Returns the content column of the innermost item opened, if any.
        private def track_list_item(content : String, depth : Int32, column : Int32, text_start : Int32, prefix : Int32) : Int32?
          # Byte probe first: this runs on every non-blank line.
          first_byte = content.byte_at?(text_start)
          return unless first_byte
          return unless first_byte === '-' || first_byte === '*' || first_byte === '+' || first_byte.unsafe_chr.ascii_number?

          base = list_content_column(depth, column)
          return if column - base >= 4

          virtual_column = prefix + base
          offset = text_start
          first = true
          pushed = nil
          @item_text = nil
          @item_is_code = false
          opened = 0
          loop do
            if (opened += 1) > MarkdownEngine::Blocks::MAX_OPEN_PER_LINE
              @item_text = offset
              break
            end
            rest = content.byte_slice(offset, content.bytesize - offset)
            marker = LIST_MARKER_RE.match(rest)
            unless marker
              @item_text = offset if pushed
              break
            end

            marker_size = marker[0].bytesize
            virtual_column += marker_size
            width = 0
            spaces = 0
            rest.to_slice[marker_size..].each do |byte|
              if byte === ' '
                width += 1
              elsif byte === '\t'
                width += 4 - (virtual_column + width) % 4
              else
                break
              end
              spaces += 1
            end
            simple = 1 <= width <= 4 && !rest.byte_slice(marker_size).blank?
            content_column = column + marker_size + (simple ? width : 1)

            @list_items.reject! { |item| item[0] == depth && item[1] > column } if first
            @list_items << {depth, content_column, @item_serial += 1}
            pushed = content_column
            @empty_item_open = rest.byte_slice(marker_size).blank?
            @item_is_code = !simple && !@empty_item_open
            break unless simple

            first = false
            column = content_column
            virtual_column += width
            offset += marker_size + spaces
          end
          pushed
        end

        # A list item at `text_start` may interrupt a paragraph (commonmark.js
        # parseListMarker): non-empty, and a bullet or an ordered start of 1.
        private def interrupting_item?(content : String, text_start : Int32) : Bool
          content.byte_slice(text_start).matches?(/\A(?:[-+*]|0{0,8}1[.)])[ \t]++\S/)
        end

        private def run_length(text : String, char : Char) : Int32
          count = 0
          text.each_char do |c|
            break unless c == char
            count += 1
          end
          count
        end
      end
    end
  end
end
