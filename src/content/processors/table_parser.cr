# Markdown Table Parser
#
# This module parses markdown tables and converts them to HTML.
# GFM table processing runs before the core block parser.
#
# Supported features:
# - Basic pipe-delimited tables
# - Column alignment (left, center, right)
# - Inline formatting within cells (rendered via InlineMarkdown, which
#   HTML-escapes cell text — the parser does not reparse the generated HTML —
#   and, with `Flags#raw_html`, lets inline HTML tags through)
#
# Table syntax:
#   | Header 1 | Header 2 | Header 3 |
#   |----------|:--------:|---------:|
#   | Left     | Center   | Right    |
#   | Cell     | Cell     | Cell     |
#
# Alignment:
#   - `---` or `:---` = left align (default)
#   - `:---:` = center align
#   - `---:` = right align

require "html"
require "./fence_tracker"
require "./inline_markdown"
require "./render_hooks"
require "../../utils/code_spans"

module Hwaro
  module Content
    module Processors
      module TableParser
        extend self

        # Represents column alignment
        enum Alignment
          Left
          Center
          Right
        end

        # Represents a parsed table
        struct Table
          property headers : Array(String)
          property alignments : Array(Alignment)
          property rows : Array(Array(String))

          def initialize(@headers, @alignments, @rows)
          end

          # Cells GFM adds to rows shorter than the header.
          def missing_cells : Int64
            @rows.sum(0_i64) { |row| {@headers.size - row.size, 0}.max.to_i64 }
          end

          # Convert table to HTML. `math: true` keeps `$…$` spans in cells
          # untransformed for the later math pass (see InlineMarkdown.render).
          # With a `hooks` context whose table hook is configured, the stock
          # markup (plus its thead/tbody sections) is handed to
          # `hooks.render_table` instead of returned directly. `fill: false`
          # leaves short rows short (see MAX_FILLED_CELLS).
          def to_html(math : Bool = false, flags : InlineMarkdown::Flags? = nil, hooks : RenderHooks::HookRenderContext? = nil, fill : Bool = true) : String
            effective = flags || InlineMarkdown::Flags.new(math: math)

            if hooks && hooks.table?
              header = String.build { |io| write_header(io, effective) }
              body = String.build { |io| write_body(io, effective, fill) }
              html = "<table>\n#{header}#{body}</table>"
              return hooks.render_table(html: html, header_html: header, body_html: body)
            end

            # Only the hook needs the individual sections as strings.
            String.build { |io| write_html(io, effective, fill) }
          end

          def write_html(io : IO, flags : InlineMarkdown::Flags, fill : Bool) : Nil
            io << "<table>\n"
            write_header(io, flags)
            write_body(io, flags, fill)
            io << "</table>"
          end

          private def write_header(io, flags)
            io << "<thead>\n<tr>\n"
            @headers.each_with_index do |header, i|
              io << "<th" << alignment_attr(i) << '>'
              InlineMarkdown.render_to(io, header.strip, flags)
              io << "</th>\n"
            end
            io << "</tr>\n</thead>\n"
          end

          private def write_body(io, flags, fill)
            return if @rows.empty?
            io << "<tbody>\n"
            @rows.each do |row|
              io << "<tr>\n"
              row.each_with_index do |cell, i|
                io << "<td" << alignment_attr(i) << '>'
                InlineMarkdown.render_to(io, cell.strip, flags)
                io << "</td>\n"
              end
              if fill
                (row.size...@headers.size).each do |i|
                  io << "<td" << alignment_attr(i) << "></td>\n"
                end
              end
              io << "</tr>\n"
            end
            io << "</tbody>\n"
          end

          private def alignment_attr(i : Int32) : String
            case @alignments[i]?
            when Alignment::Center
              " style=\"text-align: center;\""
            when Alignment::Right
              " style=\"text-align: right;\""
            else
              ""
            end
          end
        end

        # Filling every short row costs header cells times rows: 60 KB of
        # Markdown made 50 million cells and took gigabytes. Tables past this
        # many added cells in one text keep their short rows, which a browser
        # shows the same way. cmark-gfm has such a limit for the same reason.
        MAX_FILLED_CELLS = 200_000_i64

        # Process markdown content and convert tables to HTML
        # Tables are converted to HTML placeholders, then the parser processes the rest,
        # and placeholders are replaced with actual HTML tables.
        # `math: true` keeps `$…$` spans in cells untransformed for the later
        # math pass. `flags` (when given) takes precedence over `math` and
        # also threads the F10 inline markup flags (ins/mark/sub/sup) into
        # cell rendering. `hooks` routes each table through the render-table
        # hook (see `Table#to_html`); nil keeps the stock output.
        # `trusted` (safe mode) marks the emitted markup, see `MarkdownExtensions.trust`.
        def process(content : String, *, math : Bool = false, flags : InlineMarkdown::Flags? = nil,
                    hooks : RenderHooks::HookRenderContext? = nil, trusted : Bool = false) : String
          return content unless has_table?(content)

          effective = flags || InlineMarkdown::Flags.new(math: math)
          # `trust` below marks every tag in a table as hwaro's own, so in
          # safe mode a cell must not carry the author's.
          effective = effective.copy_with(raw_html: false) if trusted
          lines = split_lines(content)
          size = Math.min(content.bytesize, 1_048_576)
          result = String::Builder.new(size + size // 2)
          i = 0
          # Track fenced code blocks via the shared FenceTracker so verbatim
          # pipe-table syntax shown inside ``` / ~~~ fences (common in docs)
          # isn't converted to a real <table> — including ``` examples nested
          # in ```` fences and indented-code lines where ``` is literal text.
          tracker = FenceTracker.new
          fillable = MAX_FILLED_CELLS

          while i < lines.size
            result << '\n' if i > 0
            if tracker.fence_line?(lines[i]) || !table_row?(lines[i])
              result << lines[i]
              i += 1
              next
            end

            # A table inside a single-level blockquote (`> | a | b |`), which is
            # also how every admonition body is written. The parser only ever
            # saw unprefixed lines, so a quoted table stayed a paragraph — and
            # with smart_punctuation on, its `|---|---|` delimiter row was
            # rewritten to em dashes on top. Strip the marker, parse the run
            # of quoted lines as an ordinary table, and re-prefix the emitted
            # HTML so it stays inside the quote.
            # (FenceTracker already understands quoted fences — `> ```` — so a
            # verbatim example inside a quote never reaches this branch.)
            if quote = blockquote_prefix(lines[i])
              # Read through the same row cursor as an ordinary table. Copying
              # every remaining quoted line at each header was quadratic, even
              # when the header and delimiter had different column counts.
              table, consumed = parse_table(lines, i, tracker, quoted: true)
              if table
                fillable -= table.missing_cells
                MarkdownExtensions.trust(table.to_html(flags: effective, hooks: hooks, fill: fillable >= 0), trusted).each_line(chomp: true) do |html_line|
                  result << quote << html_line << '\n'
                end
                # A bare marker ends the type-6 HTML block before any
                # following Markdown in the same quote.
                result << quote.rstrip
                i += consumed
                next
              end
            end

            # Check if this could be the start of a table
            if i + 1 < lines.size
              # Try to parse the table
              table, consumed = parse_table(lines, i, tracker)
              if table
                fillable -= table.missing_cells
                indent = lines[i][/\A[ \t]+/]?
                if !indent && !trusted && !hooks.try(&.table?)
                  table.write_html(result, effective, fillable >= 0)
                else
                  html = MarkdownExtensions.trust(table.to_html(flags: effective, hooks: hooks, fill: fillable >= 0), trusted)
                  # A table inside a list item is indented by the item's content
                  # column. The HTML block must carry the same indent, or it
                  # ends the item (and the list), orphaning what follows. (A
                  # 4+ indent outside a list is indented code, never reaching
                  # here, so this is at most a list item's own indent.)
                  if indent
                    html.each_line(chomp: false) do |html_line|
                      result << indent unless html_line == "\n"
                      result << html_line
                    end
                  else
                    result << html
                  end
                end
                i += consumed
                # As in the quoted branch: a blank line ends the `<table>`
                # HTML block, or the next line (a heading, a quote, text) is
                # swallowed into it verbatim. The next list item ends it too,
                # and a blank there would make a tight list loose. Inside a
                # `<div>` the author's own lines are HTML either way.
                if i < lines.size && !lines[i].blank? && !(indent && (tracker.html_block_line? || ended_by_item?(lines, i, indent)))
                  result << '\n'
                end
                next
              end
            end

            result << lines[i]
            i += 1
          end

          result.to_s
        end

        # Match split('\n') exactly, including CR bytes and a trailing empty
        # line. Slice#index finds LF without decoding every UTF-8 character.
        private def split_lines(content : String) : Array(String)
          lines = Array(String).new(Math.min(content.bytesize // 48, 4096))
          start = 0
          bytes = content.to_slice
          while stop = bytes.index('\n'.ord.to_u8, start)
            lines << content.byte_slice(start, stop - start)
            start = stop + 1
          end
          lines << content.byte_slice(start..)
        end

        # Whether a list marker further left ends a table indented by `indent`,
        # or a blank line does. Comments between, which is what a template call
        # is at this point, are HTML after the table as they would be alone.
        private def ended_by_item?(lines : Array(String), i : Int32, indent : String) : Bool
          first = i
          while i < lines.size && COMMENT_LINE_RE.matches?(lines[i])
            i += 1
          end
          return i > first if i == lines.size || lines[i].blank?
          marker = lines[i].match(/\A([ \t]*+)(?:[-+*]|\d{1,9}[.)])(?=[ \t]|\z)/)
          !marker.nil? && columns(marker[1]) < columns(indent)
        end

        COMMENT_LINE_RE = /\A[ \t]*+(?:<!--(?:[^-]++|-(?!->))*+-->[ \t]*+)++\r?\z/

        private def columns(indent : String) : Int32
          indent.each_char.reduce(0) { |column, char| char == '\t' ? column + 4 - column % 4 : column + 1 }
        end

        # The blockquote marker of a single-level quote line: up to three
        # spaces of indentation, `>`, and the optional following space
        # (CommonMark's block quote marker). Nil for anything else — including
        # a nested `> >` quote, whose inner content is left to the paragraph
        # path as before.
        BLOCKQUOTE_PREFIX_RE = /\A {0,3}> ?/

        private def blockquote_prefix(line : String) : String?
          return unless line.starts_with?('>') || line.starts_with?(' ')
          BLOCKQUOTE_PREFIX_RE.match(line).try(&.[0])
        end

        private def table_line(lines, index, quoted)
          line = lines[index]? || return
          return line unless quoted
          prefix = BLOCKQUOTE_PREFIX_RE.match(line) || return
          line.byte_slice(prefix.byte_end(0))
        end

        # Quick check if content might contain tables.
        # Detects the separator row pattern which is the definitive marker of a
        # markdown table (e.g. `|---|---|` or `---|---`).  This avoids false
        # positives from random `|` in code blocks, URLs, or inline code while
        # still catching tables with or without leading/trailing pipes.
        # `-+`, not `-{3,}`: GFM's delimiter cell is `:?-+:?`, so `|:-:|`,
        # `|:--|` and `| - |` are all valid tables. Requiring three hyphens
        # silently demoted every short ALIGNED row (`|:--|--:|`) to a
        # paragraph of literal pipes — the plain `|---|---|` form happened to
        # clear the bar, so the bug only showed up once an author added
        # alignment.
        # The optional `> ` lets a table quoted inside a blockquote (or an
        # admonition body) past this gate; `process` then parses it through
        # `blockquote_prefix`.
        # The whitespace before the hyphens stays on its line (`[^\S\n]`) and
        # every run is possessive. As `^\s*(?:> ?)?\s*\|?\s*:?-+:?\s*\|` the
        # three leading runs also crossed newlines, which found nothing more
        # (whatever follows the last newline they cross matches from that
        # line's own start) but made a failed match cubic in the length of a
        # whitespace run: seconds on a page of deeply indented lines, and
        # "match limit exceeded" from a 4000-space run.
        TABLE_SEPARATOR_CHECK = /^[^\S\n]*+(?:> ?)?[^\S\n]*+\|?[^\S\n]*+:?-++:?\s*+\|/m

        def has_table?(content : String) : Bool
          !!content.byte_index('|') && TABLE_SEPARATOR_CHECK.matches?(content)
        end

        # Check if a line looks like a table row (contains pipe characters)
        def table_row?(line : String) : Bool
          !!line.byte_index('|')
        end

        def separator_row?(line : String) : Bool
          table_row?(line) && !!line.byte_index('-') && separator_cells?(split_row(line))
        end

        private def separator_cells?(cells : Array(String)) : Bool
          return false if cells.empty?
          # Each cell must be GFM's delimiter cell: `:?-+:?` (one or more
          # hyphens, optional leading/trailing colon for alignment).
          cells.all? do |cell|
            bytes = cell.strip.to_slice
            first = bytes.first? == ':'.ord ? 1 : 0
            limit = bytes.last? == ':'.ord ? bytes.size - 1 : bytes.size
            first < limit && bytes[first...limit].all? { |byte| byte == '-'.ord }
          end
        end

        # Split a table row into cells.
        #
        # A `|` only delimits columns when it is "bare": escaped pipes (`\|`)
        # and pipes that sit inside an inline code span (`` `a|b` ``) are
        # literal cell content, matching GFM / markdown-it. Without the
        # code-span guard a cell like `` `a|b` `` gets split mid-span, which
        # corrupts the code span (dangling backticks) and pushes a stray extra
        # `<td>` past the column count.
        # Scans BYTES rather than a materialized Array(Char): every byte the
        # scanner branches on (`\`, `` ` ``, `|`) is ASCII, and in UTF-8 the
        # bytes of a multi-byte character are all >= 0x80, so they can never
        # be mistaken for a delimiter — non-special stretches are copied to
        # the cell verbatim. This runs for every row of every table on a
        # page; the per-row Array(Char) it replaces was one of the largest
        # allocation sources under parallel rendering (the Boehm GC
        # allocation lock is the contention point across workers).
        private def split_row(line : String) : Array(String)
          # `strip` must stay a String op (it handles Unicode whitespace);
          # it returns self when there is nothing to strip. The leading /
          # trailing pipe trims are ASCII, so instead of lchop/rchop —
          # which each heap-allocate a fresh String for the common
          # `| a | b |` shape — narrow the slice view (subslicing copies
          # nothing). Ordering matches the old sequential lchop-then-rchop:
          # the trailing check runs on the remainder, so a lone "|" trims
          # to "" exactly as before.
          stripped = line.strip
          bytes = stripped.to_slice
          if bytes.size > 0 && bytes[0] == 0x7C_u8 # leading '|'
            bytes = bytes[1, bytes.size - 1]
          end
          # A final escaped pipe belongs to the last cell. Leave it to
          # the same escape handling as an interior pipe.
          if bytes.last? == '|'.ord && bytes[-2]? != '\\'.ord
            bytes = bytes[0, bytes.size - 1]
          end

          cells = [] of String
          first = i = 0
          spans = nil
          # Track byte ranges until the cell boundary is known. Escaped
          # pipes also collapse inside code spans, so one substitution on
          # the finished cell covers both cases.
          while i < bytes.size
            case bytes[i]
            when '\\'.ord
              i += bytes[i + 1]? == '|'.ord ? 2 : backslashes_size(bytes, i)
            when '`'.ord
              scanner = spans ||= Utils::CodeSpans.new(bytes)
              ticks = scanner.run(i)
              i += ticks
              if close = scanner.closer(i, ticks)
                i = close + ticks
              end
            when '|'.ord
              cells << cell_text(bytes[first...i])
              i += 1
              first = i
            else
              i += 1
            end
          end
          cells << cell_text(bytes[first..])
          cells
        end

        private def cell_text(bytes : Bytes) : String
          first = 0
          last = bytes.size
          while first < last && bytes[first] == ' '.ord
            first += 1
          end
          while last > first && bytes[last - 1] == ' '.ord
            last -= 1
          end
          text = String.new(bytes[first...last])
          text.byte_index('\\') ? text.gsub("\\|", "|") : text
        end

        # Size of the backslashes at `start` to copy as they are: without the
        # last one when it escapes a pipe, with the backtick when they escape one.
        private def backslashes_size(bytes : Bytes, start : Int32) : Int32
          stop = start
          while bytes[stop]? == 0x5C_u8
            stop += 1
          end
          case bytes[stop]?
          when 0x7C_u8 then stop - start - 1
          when 0x60_u8 then (stop - start).odd? ? stop - start + 1 : stop - start
          else              stop - start
          end
        end

        # Parse alignment from separator cell
        private def parse_alignment(cell : String) : Alignment
          stripped = cell.strip
          left_colon = stripped.starts_with?(":")
          right_colon = stripped.ends_with?(":")

          if left_colon && right_colon
            Alignment::Center
          elsif right_colon
            Alignment::Right
          else
            Alignment::Left
          end
        end

        # Check before splitting or truncating cells. A new block can
        # itself contain pipes, including in a fence's info string.
        private def starts_block?(line : String, original : String, tracker : FenceTracker, quoted : Bool) : Bool
          offset = 0
          if line.byte_at(0).in?(' '.ord, '\t'.ord)
            indent, offset = tracker.block_indent(original, line, quoted ? 1 : 0)
            return true if indent >= 4
          end
          case line.byte_at(offset)
          when '>'.ord
            true
          when '#'.ord
            FenceTracker::ATX_HEADING_RE.matches?(line.byte_slice(offset..))
          when '-'.ord, '+'.ord, '*'.ord
            line.byte_at(offset + 1).in?(' '.ord, '\t'.ord)
          when '0'.ord..'9'.ord
            # A pipe follows the marker, so neither the digit run nor
            # the optional marker punctuation can reach the line end.
            # A numeric cell needs at most nine digits of lookahead.
            pos = offset + 1
            while pos - offset < 9 && line.byte_at(pos).unsafe_chr.ascii_number?
              pos += 1
            end
            line.byte_at(pos).in?('.'.ord, ')'.ord) && line.byte_at(pos + 1).in?(' '.ord, '\t'.ord)
          when '`'.ord, '~'.ord
            MarkdownEngine::Lexical::CODE_FENCE.matches?(line.byte_slice(offset..))
          when '<'.ord
            text = line.byte_slice(offset..)
            return false if InlineMarkdown::SHORTCODE_PLACEHOLDER_LEADS_TEXT_RE.matches?(text)
            MarkdownEngine::Lexical::HTML_BLOCK_OPEN.any?(&.matches?(text))
          else
            false
          end
        end

        # Parse a complete table starting at the given line index
        # Returns {Table, lines_consumed} or {nil, 0} if not a valid table
        private def parse_table(lines : Array(String), start_index : Int32, tracker : FenceTracker, *, quoted = false) : Tuple(Table?, Int32)
          header_line = table_line(lines, start_index, quoted) || return {nil, 0}
          separator_line = table_line(lines, start_index + 1, quoted) || return {nil, 0}
          return {nil, 0} unless table_row?(separator_line) && separator_line.byte_index('-')
          separator_cells = split_row(separator_line)
          return {nil, 0} unless separator_cells?(separator_cells)

          return {nil, 0} if starts_block?(header_line, lines[start_index], tracker, quoted)

          # Parse headers
          headers = split_row(header_line)
          return {nil, 0} if headers.empty?

          # GFM: a delimiter row whose cell count differs from the header's
          # does not form a table.
          return {nil, 0} unless separator_cells.size == headers.size
          alignments = separator_cells.map { |cell| parse_alignment(cell) }

          # Parse body rows
          rows = [] of Array(String)
          i = start_index + 2

          while line = table_line(lines, i, quoted)
            break unless table_row?(line)
            break if starts_block?(line, lines[i], tracker, quoted)
            # Also break if we hit another separator (new table)
            row = split_row(line)
            break if i > start_index + 2 && line.byte_index('-') && separator_cells?(row)

            # GFM: excess cells beyond the header's count are ignored.
            rows << (row.size > headers.size ? row.first(headers.size) : row)
            i += 1
          end

          table = Table.new(headers, alignments, rows)
          lines_consumed = i - start_index

          {table, lines_consumed}
        end
      end
    end
  end
end
