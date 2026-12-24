# Markdown Table Parser
#
# This module parses markdown tables and converts them to HTML.
# Since markd doesn't support GFM tables, this provides table support
# by preprocessing markdown content before passing to markd.
#
# Supported features:
# - Basic pipe-delimited tables
# - Column alignment (left, center, right)
# - Inline formatting within cells (rendered via InlineMarkdown, which
#   HTML-escapes cell text — markd does not reparse the generated HTML —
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

            header_html = String.build do |str|
              str << "<thead>\n<tr>\n"

              @headers.each_with_index do |header, i|
                alignment = @alignments[i]? || Alignment::Left
                align_attr = alignment_attr(alignment)
                str << "<th#{align_attr}>#{render_inline_markdown(header.strip, effective)}</th>\n"
              end

              str << "</tr>\n</thead>\n"
            end

            body_html = if @rows.present?
                          String.build do |str|
                            str << "<tbody>\n"
                            @rows.each do |row|
                              str << "<tr>\n"
                              row.each_with_index do |cell, i|
                                alignment = @alignments[i]? || Alignment::Left
                                align_attr = alignment_attr(alignment)
                                str << "<td#{align_attr}>#{render_inline_markdown(cell.strip, effective)}</td>\n"
                              end
                              # Fill missing cells if row has fewer columns than headers
                              if fill && row.size < @headers.size
                                (@headers.size - row.size).times do |j|
                                  alignment = @alignments[row.size + j]? || Alignment::Left
                                  align_attr = alignment_attr(alignment)
                                  str << "<td#{align_attr}></td>\n"
                                end
                              end
                              str << "</tr>\n"
                            end
                            str << "</tbody>\n"
                          end
                        else
                          ""
                        end

            html = "<table>\n#{header_html}#{body_html}</table>"

            if hooks && hooks.table?
              return hooks.render_table(html: html, header_html: header_html, body_html: body_html)
            end
            html
          end

          private def alignment_attr(alignment : Alignment) : String
            case alignment
            when Alignment::Center
              " style=\"text-align: center;\""
            when Alignment::Right
              " style=\"text-align: right;\""
            else
              ""
            end
          end

          private def render_inline_markdown(text : String, flags : InlineMarkdown::Flags) : String
            InlineMarkdown.render(text, flags: flags)
          end
        end

        # Filling every short row costs header cells times rows: 60 KB of
        # Markdown made 50 million cells and took gigabytes. Tables past this
        # many added cells in one text keep their short rows, which a browser
        # shows the same way. cmark-gfm has such a limit for the same reason.
        MAX_FILLED_CELLS = 200_000_i64

        # Process markdown content and convert tables to HTML
        # Tables are converted to HTML placeholders, then markd processes the rest,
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
          lines = content.split("\n")
          result = [] of String
          i = 0
          # Track fenced code blocks via the shared FenceTracker so verbatim
          # pipe-table syntax shown inside ``` / ~~~ fences (common in docs)
          # isn't converted to a real <table> — including ``` examples nested
          # in ```` fences and indented-code lines where ``` is literal text.
          tracker = FenceTracker.new
          fillable = MAX_FILLED_CELLS

          while i < lines.size
            if tracker.fence_line?(lines[i])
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
              inner = strip_blockquote(lines[i])
              if table_row?(inner) && i + 1 < lines.size &&
                 blockquote_prefix(lines[i + 1]) && separator_row?(strip_blockquote(lines[i + 1]))
                quoted = [] of String
                j = i
                while j < lines.size && blockquote_prefix(lines[j])
                  quoted << strip_blockquote(lines[j])
                  j += 1
                end
                table, consumed = parse_table(quoted, 0)
                if table
                  fillable -= table.missing_cells
                  MarkdownExtensions.trust(table.to_html(flags: effective, hooks: hooks, fill: fillable >= 0), trusted).each_line(chomp: true) do |html_line|
                    result << "#{quote}#{html_line}"
                  end
                  # A `<table>` starts a type-6 HTML block that runs until a
                  # blank line; the bare marker is a blank line inside the
                  # quote, so a quoted paragraph right after the table is
                  # parsed as markdown instead of being swallowed verbatim.
                  result << quote.rstrip
                  i += consumed
                  next
                end
              end
            end

            # Check if this could be the start of a table
            if table_row?(lines[i]) && i + 1 < lines.size && separator_row?(lines[i + 1])
              # Try to parse the table
              table, consumed = parse_table(lines, i)
              if table
                fillable -= table.missing_cells
                html = MarkdownExtensions.trust(table.to_html(flags: effective, hooks: hooks, fill: fillable >= 0), trusted)
                # A table inside a list item is indented by the item's content
                # column. The HTML block must carry the same indent, or it
                # ends the item (and the list), orphaning what follows. (A
                # 4+ indent outside a list is indented code, never reaching
                # here, so this is at most a list item's own indent.)
                if indent = lines[i][/\A[ \t]+/]?
                  html = html.split('\n').map { |html_line| html_line.empty? ? html_line : "#{indent}#{html_line}" }.join('\n')
                end
                result << html
                i += consumed
                # As in the quoted branch: a blank line ends the `<table>`
                # HTML block, or the next line (a heading, a quote, text) is
                # swallowed into it verbatim. The next list item ends it too,
                # and a blank there would make a tight list loose. Inside a
                # `<div>` the author's own lines are HTML either way.
                if i < lines.size && !lines[i].blank? && !(indent && (tracker.html_block_line? || ended_by_item?(lines, i, indent)))
                  result << ""
                end
                next
              end
            end

            result << lines[i]
            i += 1
          end

          result.join("\n")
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
          BLOCKQUOTE_PREFIX_RE.match(line).try(&.[0])
        end

        private def strip_blockquote(line : String) : String
          line.sub(BLOCKQUOTE_PREFIX_RE, "")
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
          TABLE_SEPARATOR_CHECK.matches?(content)
        end

        # Check if a line looks like a table row (contains pipe characters)
        def table_row?(line : String) : Bool
          stripped = line.strip
          return false if stripped.empty?

          # Must contain at least one pipe
          stripped.includes?("|")
        end

        # Check if a line is a separator row (contains dashes and optional colons)
        def separator_row?(line : String) : Bool
          stripped = line.strip
          return false if stripped.empty?
          return false unless stripped.includes?("|")

          # Remove leading/trailing pipes and split
          cells = split_row(stripped)
          return false if cells.empty?

          # Each cell must be GFM's delimiter cell: `:?-+:?` (one or more
          # hyphens, optional leading/trailing colon for alignment).
          cells.all? do |cell|
            cell = cell.strip
            cell.matches?(/^:?-+:?$/)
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
          if bytes.size > 0 && bytes[bytes.size - 1] == 0x7C_u8 # trailing '|'
            bytes = bytes[0, bytes.size - 1]
          end

          cells = [] of String
          current = String::Builder.new
          len = bytes.size
          spans = Utils::CodeSpans.new(bytes)
          i = 0

          while i < len
            byte = bytes[i]
            if byte == 0x5C_u8 && i + 1 < len && bytes[i + 1] == 0x7C_u8 # '\' '|'
              # Escaped pipe - include literal pipe
              current << '|'
              i += 2
            elsif byte == 0x5C_u8
              # Up to the backslash of a `\|`, or past the backtick of a
              # `` \` ``, which opens no code span.
              taken = backslashes_size(bytes, i)
              current.write(bytes[i, taken])
              i += taken
            elsif byte == 0x60_u8 # '`'
              # Inline code span: keep an interior `|` from splitting the cell.
              # An opening run of N backticks is closed by the next run of
              # exactly N; with no closer the backtick is literal and scanning
              # resumes from the next character. `\|` is still unescaped to a
              # bare pipe inside the span (GFM tables collapse it before the
              # code span is rendered — see the spec's `b `\|` az` example).
              run_len = spans.run(i)
              close = spans.closer(i + run_len, run_len)
              if close
                end_index = close + run_len
                k = i
                while k < end_index
                  if bytes[k] == 0x5C_u8 && k + 1 < end_index && bytes[k + 1] == 0x7C_u8
                    current << '|'
                    k += 2
                  else
                    span_start = k
                    k += 1
                    while k < end_index && bytes[k] != 0x5C_u8
                      k += 1
                    end
                    current.write(bytes[span_start, k - span_start])
                  end
                end
                i = end_index
              else
                run_len.times { current << '`' }
                i += run_len
              end
            elsif byte == 0x7C_u8 # '|'
              cells << current.to_s
              current = String::Builder.new
              i += 1
            else
              # Copy verbatim up to the next byte the scanner cares about.
              span_start = i
              i += 1
              while i < len
                b = bytes[i]
                break if b == 0x5C_u8 || b == 0x60_u8 || b == 0x7C_u8
                i += 1
              end
              current.write(bytes[span_start, i - span_start])
            end
          end
          cells << current.to_s

          cells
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

        # Parse a complete table starting at the given line index
        # Returns {Table, lines_consumed} or {nil, 0} if not a valid table
        private def parse_table(lines : Array(String), start_index : Int32) : Tuple(Table?, Int32)
          return {nil, 0} if start_index >= lines.size

          header_line = lines[start_index]
          return {nil, 0} unless table_row?(header_line)
          return {nil, 0} if start_index + 1 >= lines.size

          separator_line = lines[start_index + 1]
          return {nil, 0} unless separator_row?(separator_line)

          # Parse headers
          headers = split_row(header_line)
          return {nil, 0} if headers.empty?

          # Parse alignments from separator
          separator_cells = split_row(separator_line)
          # GFM: a delimiter row whose cell count differs from the header's
          # does not form a table.
          return {nil, 0} unless separator_cells.size == headers.size
          alignments = separator_cells.map { |cell| parse_alignment(cell) }

          # Parse body rows
          rows = [] of Array(String)
          i = start_index + 2

          while i < lines.size
            line = lines[i]
            break unless table_row?(line)
            # Also break if we hit another separator (new table)
            break if separator_row?(line) && i > start_index + 2

            # GFM: excess cells beyond the header's count are ignored.
            rows << split_row(line).first(headers.size)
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
