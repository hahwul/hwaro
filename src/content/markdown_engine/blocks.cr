require "./links"

module Hwaro::Content::MarkdownEngine
  enum Kind
    Document
    Quote
    List
    Item
    Paragraph
    Definition
    Heading
    Code
    Raw
    Rule
  end

  # Preorder index. A subtree occupies [index, finish), so walking or
  # skipping it never requires recursion or a chain of sibling objects.
  class Block
    property kind : Kind
    getter parent : Int32
    property finish = 0
    property last_child = -1
    property blank = false
    property tight = true
    property marker = 0_u8
    property number = 1
    property indent = 0
    property info = ""
    property first = -1
    property limit = 0
    property value : String?

    def initialize(@kind, @parent)
    end

    # Drop all document-specific state before this slot can be reused.
    def clear
      @finish = @indent = @limit = 0
      @first = @last_child = -1
      @blank = false
      @tight = true
      @number = 1
      @marker = 0_u8
      @info = ""
      @value = nil
    end

    def start(@kind : Kind, @parent : Int32)
      self
    end

    def text_bytes(source : String) : Bytes
      @value.try(&.to_slice) || (@first < 0 ? Bytes.empty : source.to_slice[@first...@limit])
    end

    def text(source : String) : String
      @value || (@first < 0 ? "" : source.byte_slice(@first, @limit - @first))
    end

    # Only complete blank lines are removed. In a type 1 HTML block
    # (pre, script, style, textarea) even the final blank lines are data.
    # Keep interior blanks when a container ends an unclosed raw block.
    def trimmed_text(source : String) : String
      value = text(source)
      return value if kind.raw? && (number == 0 || @limit < source.bytesize - 1)
      i = limit = value.bytesize
      while i > 0
        i -= 1
        case value.byte_at(i)
        when '\n'.ord then limit = i
        when ' '.ord  then next
        when '\t'.ord
          break unless kind.code?
        else
          break
        end
      end
      limit == value.bytesize ? value : value.byte_slice(0, limit)
    end
  end

  class Blocks
    getter entries = [Block.new(Kind::Document, -1)]
    getter links = Links.new
    getter source = ""
    @free = [] of Block
    @open = [0]
    @line = Bytes.empty
    @start = 0
    @pos = 0
    @column = 0
    @nonspace = 0
    @indent = 0
    @tab = false
    @blank = false
    @opened = 0
    @buffer : String::Builder?
    # Candidate source lines and the list depth to close, if any.
    @lazy_references : Hash(Int32, Int32?)?
    @outside_depth = 0

    # An extension pass may need the original ranges even when a
    # paragraph consists only of definitions and has no rendered text.
    def initialize(@definition_ranges : Array(Range(Int32, Int32))? = nil)
    end

    MAX_OPEN_PER_LINE = 200
    private PLACEHOLDER_PROSE = /\A(?:<!--HWARO-SHORTCODE-PLACEHOLDER-\d+-->[ \t]*)++[^ \t\r\n]/

    def clear
      @source = ""
      @line = Bytes.empty
      @buffer = nil
      @start = 0
      @lazy_references = nil
      @links.clear
      while @entries.size > 1
        node = @entries.pop
        node.clear
        @free << node
      end
      @entries.first.clear
    end

    def parse(input : String)
      input = Lexical.scrub_source(input)
      # Normalize once so offsets in a borrowed multiline span always refer
      # to the same string, including documents with mixed line endings.
      input = Lexical.normalize_breaks(input)
      @source = input.byte_index('\0') ? input.gsub('\0', '\uFFFD') : input
      bytes = @source.to_slice
      while @start < @source.bytesize
        stop = bytes.index('\n'.ord.to_u8, @start) || bytes.size
        @line = bytes[@start...stop]
        step
        break if stop == @source.bytesize
        @start = stop + 1
      end
      close_to(1)
      @entries.first.finish = @entries.size
    end

    private def tip
      @entries[@open.last]
    end

    private def open(kind : Kind)
      close if tip.kind.paragraph? || (tip.kind.list? && !kind.item?)
      node = @free.pop?.try(&.start(kind, @open.last)) || Block.new(kind, @open.last)
      tip.last_child = @entries.size
      @open << @entries.size
      @entries << node
      node
    end

    private def close_to(depth)
      while @open.size > depth
        close
      end
    end

    private def close
      index = @open.pop
      node = @entries[index]
      node.finish = @entries.size
      case node.kind
      when .paragraph?
        finish_text(node)
        # A definition-only paragraph emits nothing, but is still a
        # direct block for list spacing (CommonMark example 317). Keep
        # its position so blanks on either side stay at the right depth.
        node.kind = Kind::Definition if strip_definitions(node)
      when .code?, .raw?
        finish_text(node)
      when .list?, .item?
        node.blank ||= node.last_child >= 0 && @entries[node.last_child].blank
        node.tight = tight_list?(index, node.finish) if node.kind.list?
      end
    end

    private def tight_list?(index, limit)
      i = index + 1
      while i < limit
        item = @entries[i]
        return false if item.blank && item.finish < limit
        i += 1
        while i < item.finish
          child = @entries[i]
          return false if child.blank && child.finish < limit
          i = child.finish
        end
      end
      true
    end

    private def strip_definitions(node)
      return false unless node.value.try(&.starts_with?('[')) ||
                          (node.first >= 0 && @source.byte_at?(node.first) == '['.ord)
      first = node.first
      lazy = @lazy_references
      @lazy_references = nil
      # A paragraph starting with a normal link may be very long. No
      # definition can start it unless its label is followed by a colon.
      unless node.value
        bytes = @source.to_slice[first...node.limit]
        closing = bytes.index(']'.ord.to_u8) || return false
        return false unless bytes[closing + 1]? == ':'.ord || bytes[closing - 1] == '\\'.ord
      end
      original = node.text(@source)
      outside = 0
      rest = @links.definitions(original) do |start, finish|
        if @definition_ranges || lazy
          # Only an actual definition can end the item. A bracket
          # inside a multiline title is still part of the first one.
          if depth = lazy.try(&.[first]?)
            outside = depth if outside == 0 || depth < outside
          end
          # The inline buffer omits quote and list prefixes. Definitions
          # consume whole lines, so advance by source lines, not bytes.
          limit = first
          original.to_slice[start...finish].count('\n'.ord.to_u8).times do
            limit = (@source.byte_index('\n', limit) || node.limit) + 1
          end
          limit = node.limit unless original.byte_at(finish - 1) == '\n'.ord
          @definition_ranges.try(&.push(first...limit))
          first = limit
        end
        lazy.try(&.has_key?(first)) || false
      end
      return false if rest.same?(original)
      node.value = rest
      return false unless rest.to_slice.all?(&.in?(' '.ord, '\t'.ord, '\n'.ord))
      @outside_depth = outside
      true
    end

    # Consecutive unmodified lines borrow a span. Allocate one builder only
    # for leaves with gaps such as stripped quote prefixes or expanded tabs.
    private def append_line
      node = tip
      first = @start + @pos
      last = @start + @line.size
      if !@buffer && !@tab && (node.first < 0 || first == node.limit + 1)
        node.first = first if node.first < 0
        node.limit = last
        return
      end
      buf = @buffer ||= String::Builder.new.tap do |io|
        if node.first >= 0
          io.write(@source.to_slice[node.first...node.limit])
          io << '\n'
        end
      end
      # Keep the source range even when the rendered text needs a
      # buffer. Extension passes can then inspect the original lines.
      node.first = first if node.first < 0
      node.limit = last
      if @tab
        @pos += 1
        (4 - @column % 4).times { buf << ' ' }
      end
      buf.write(@line[@pos..])
      buf << '\n'
    end

    private def finish_text(node)
      if buf = @buffer
        node.value = buf.chomp!('\n'.ord.to_u8).to_s
        @buffer = nil
      end
    end

    private def whitespace?(b)
      b == ' '.ord || b == '\t'.ord
    end

    private def scan_indent
      @nonspace = @pos
      col = @column
      while b = @line[@nonspace]?
        case b
        when ' '.ord  then col += 1
        when '\t'.ord then col += 4 - col % 4
        else               break
        end
        @nonspace += 1
      end
      @blank = @nonspace == @line.size
      @indent = col - @column
    end

    private def skip_indent
      # Tabs following a quote or list marker use the original tab stops.
      @column += @indent
      @pos = @nonspace
      @tab = false
    end

    private def advance(columns : Int32)
      while columns > 0 && (b = @line[@pos]?)
        width = b == '\t'.ord ? 4 - @column % 4 : 1
        @tab = columns < width
        @pos += 1 unless @tab
        @column += Math.min(columns, width)
        columns -= width
      end
    end

    private def quote?
      @indent < 4 && @line[@nonspace]? == '>'.ord
    end

    private def consume_quote
      skip_indent
      advance(1)
      advance(1) if whitespace?(@line[@pos]?)
    end

    private def continued?(node : Block)
      case node.kind
      when .quote?
        return false unless quote?
        consume_quote
      when .item?
        return false if @blank && node.last_child < 0
        # Code inside an item owns the remaining spaces, even on blank lines.
        if @indent >= node.indent
          advance(node.indent)
        elsif @blank
          skip_indent
        else
          return false
        end
      when .paragraph?
        return !@blank
      when .raw?
        return !@blank || node.number < 5
      when .code?
        if node.marker != 0
          advance(Math.min(@indent, node.indent))
        elsif @indent >= 4
          advance(4)
        elsif @blank
          skip_indent
        else
          return false
        end
      end
      true
    end

    private def closing_fence?(node)
      return false if @indent >= 4 || node.marker == 0 || @line[@nonspace]? != node.marker
      i = @nonspace
      while @line[i]? == node.marker
        i += 1
      end
      i - @nonspace >= node.number && @line[i..].all? { |b| whitespace?(b) }
    end

    private def step
      @pos = @column = @opened = @outside_depth = 0
      @tab = @blank = false
      depth = 1
      while depth < @open.size
        scan_indent
        node = @entries[@open[depth]]
        if node.kind.code? && closing_fence?(node)
          close
          return
        end
        break unless continued?(node)
        depth += 1
      end
      container = @entries[@open[depth - 1]]
      unless container.kind.code? || container.kind.raw?
        loop do
          scan_indent
          action = start_block(container, depth)
          case action
          when :done
            # A heading, rule or fence ends a preceding blank inside
            # the item. Closed siblings keep their own blank flags.
            @open.each { |i| @entries[i].blank = false }
            return
          when :container
            container = tip
            depth = @open.size
          when :leaf
            container = tip
            depth = @open.size
            break
          else
            # A lazy continuation omits a container prefix. Its remaining
            # whitespace is data inside a wrapped code span or link title.
            if depth < @open.size && !@blank && tip.kind.paragraph?
              # Decide whether this was a new definition only once
              # the whole paragraph has been parsed.
              # Only this pass knows how many columns a tab occupies
              # after the last matched container (CommonMark §4.7).
              if @indent < 4 && @line[@nonspace]? === '[' && @source.byte_at?(tip.first) === '['
                outside = depth - 1 if container.kind.list?
                (@lazy_references ||= {} of Int32 => Int32?)[@start] = outside
              end
              append_line
              return
            end
            skip_indent
            break
          end
        end
      end

      close_to(depth)
      if @blank && @opened == 0 && @outside_depth > 0 && @outside_depth < depth
        # The paragraph consisted entirely of definitions. A blank
        # after an outside definition ends the enclosing list, even
        # when an intervening quote or nested item has just closed.
        # A newly opened quote or item can itself be empty on this line.
        close_to(@outside_depth)
        container = tip
      end
      if @blank && container.last_child >= 0
        @entries[container.last_child].blank = true
      end
      blank = @blank &&
              !(container.kind.code? && container.marker != 0) &&
              !(container.kind.item? && @opened > 0 && container.last_child < 0)
      # A blank with a quote prefix separates blocks inside the quote.
      # Outside the quote the same line contains a visible marker.
      @open.reverse_each do |i|
        node = @entries[i]
        blank = false if blank && node.kind.quote?
        node.blank = blank
      end
      case container.kind
      when .paragraph?, .code?
        append_line
      when .raw?
        append_line
        # Every raw block terminator ends in '>'. Avoid materializing
        # lines of script, style and comment bodies that cannot close it.
        if (closer = Grammar::HTML_BLOCK_CLOSE[container.number]?) &&
           @line.index('>'.ord.to_u8, @pos) && closer.matches?(String.new(@line[@pos..]))
          close
        end
      else
        if !@blank && @pos < @line.size
          open(Kind::Paragraph)
          append_line
        end
      end
    end

    private def start_block(container, depth)
      return :none if @blank
      if @indent >= 4
        return :none if tip.kind.paragraph?
        close_to(depth)
        advance(4)
        open(Kind::Code)
        return :leaf
      end
      b = @line[@nonspace]
      case b
      when '>'.ord
        return :none if @opened >= MAX_OPEN_PER_LINE
        @opened += 1
        close_to(depth)
        consume_quote
        open(Kind::Quote)
        return :container
      when '`'.ord, '~'.ord
        i = @nonspace
        while @line[i]? == b
          i += 1
        end
        count = i - @nonspace
        return :none if count < 3 || (b == '`'.ord && @line[i..].includes?(b))
        close_to(depth)
        node = open(Kind::Code)
        node.marker = b
        node.number = count
        node.indent = @indent
        node.info = Entities.unescape(String.new(Lexical.trim_padding(@line[i..]))) if i < @line.size
        return :done
      when '#'.ord
        i = @nonspace
        while @line[i]? == b
          i += 1
        end
        level = i - @nonspace
        return :none if level > 6 || (i < @line.size && !whitespace?(@line[i]))
        close_to(depth)
        node = open(Kind::Heading)
        node.number = level
        while whitespace?(@line[i]?)
          i += 1
        end
        stop = @line.size
        while stop > i && whitespace?(@line[stop - 1])
          stop -= 1
        end
        while stop > i && @line[stop - 1] == '#'.ord
          stop -= 1
        end
        # A closing run must be separated from the heading text.
        node.first = @start + i
        node.limit = @start + (stop == i || whitespace?(@line[stop - 1]) ? stop : @line.size)
        close
        return :done
      when '<'.ord
        line = String.new(@line[@nonspace..])
        return :none if line.starts_with?("<!--HWARO-SHORTCODE-PLACEHOLDER-") && PLACEHOLDER_PROSE.matches?(line)
        Lexical::HTML_BLOCK_OPEN.each_with_index do |re, i|
          if i == 6
            # A lone tag cannot interrupt a paragraph, even when this
            # line omits the quote or list prefix of the open paragraph.
            next if tip.kind.paragraph? || !Lexical.html_block_open?(line)
          else
            next unless re.matches?(line)
          end
          close_to(depth)
          open(Kind::Raw).number = i
          return :leaf
        end
      when '='.ord, '-'.ord
        # Only matched containers reach this paragraph. A missing quote
        # prefix already moved the underline outside the blockquote.
        if container.kind.paragraph? && Lexical.setext_underline?(@line[@nonspace..])
          finish_text(container)
          unless strip_definitions(container)
            container.kind = Kind::Heading
            container.number = b == '='.ord ? 1 : 2
            close
            return :done
          end
          # With only definitions above it, a rule replaces the empty
          # paragraph. Opening a sibling would emit a spurious <p></p>.
          if b == '-'.ord && Lexical.thematic_break?(@line[@nonspace..])
            container.kind = Kind::Rule
            close
            return :done
          end
          # No title remains. Restart this leaf at the literal underline.
          container.value = nil
          container.first = -1
        end
      end

      if b.in?('*'.ord, '_'.ord, '-'.ord) && Lexical.thematic_break?(@line[@nonspace..])
        close_to(depth)
        open(Kind::Rule)
        close
        return :done
      end
      if b.in?('*'.ord, '-'.ord, '+'.ord) || b.unsafe_chr.ascii_number?
        return :container if list_item?(container, depth)
      end
      :none
    end

    private def list_item?(container, depth)
      return false if @opened >= MAX_OPEN_PER_LINE
      i = @nonspace
      number = 1
      if @line[i].unsafe_chr.ascii_number?
        number = 0
        while (digit = @line[i]?) && digit.unsafe_chr.ascii_number?
          return false if i - @nonspace == 9
          number = number * 10 + digit - '0'.ord
          i += 1
        end
        return false if container.kind.paragraph? && number != 1
        return false unless @line[i]? == '.'.ord || @line[i]? == ')'.ord
      end
      marker = @line[i]
      i += 1
      return false if i < @line.size && !whitespace?(@line[i])
      return false if container.kind.paragraph? && @line[i..].all? { |byte| whitespace?(byte) }
      @opened += 1
      close_to(depth)
      size = i - @nonspace
      skip_indent
      advance(size)
      col = @column
      while @column - col < 5 && whitespace?(@line[@pos]?)
        advance(1)
      end
      padding = @column - col
      if padding == 0 || padding >= 5 || @pos == @line.size
        padding = 1
        @column = col
        @pos = i
        advance(1) if whitespace?(@line[@pos]?)
      end
      unless tip.kind.list? && tip.marker == marker
        list = open(Kind::List)
        list.marker = marker
        list.number = number
      end
      open(Kind::Item).indent = @indent + size + padding
      true
    end
  end
end
