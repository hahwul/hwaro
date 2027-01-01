require "./links"
require "./delimiters"

module Hwaro::Content::MarkdownEngine
  class Inline
    private record Bracket, token : Int32, start : Int32, bottom : Int32, image : Bool

    private TRIGGER = begin
      table = StaticArray(Bool, 256).new(false)
      "\n`[]\\!<&*_'\"".each_byte { |b| table[b] = true }
      table
    end

    # Quotes need no token when smart punctuation is off: the HTML
    # sink escapes them. An image always includes an opening bracket.
    private PLAIN_TRIGGER = begin
      table = TRIGGER
      "'\"!".each_byte { |byte| table[byte] = false }
      table
    end

    @text = ""
    @pos = 0
    @tokens = [] of Token
    @brackets = [] of Bracket
    @targets = [] of Link
    @last_bracket = -1
    @active_after = -1
    @ticks = {} of Int32 => Int32
    @last_tag = -1
    @last_cdata = -1
    @instruction_end = 0
    @comment_end = 0
    @unicode_spaces : Bool?

    @smart = false
    getter? oversized = false

    def initialize(@links : Links)
      @delimiters = Delimiters.new(@tokens)
    end

    def clear
      @text = ""
      clear_tokens
    end

    private def clear_tokens
      @tokens.clear
      @targets.clear
      @brackets.clear
      # Hash#clear zeros the retained capacity. A large paragraph must
      # not impose that cost on every later leaf of the document.
      if @ticks.size > 256
        @ticks = {} of Int32 => Int32
      elsif !@ticks.empty?
        @ticks.clear
      end
      @delimiters.clear
    end

    private def start_leaf(@text : String)
      @pos = @instruction_end = @comment_end = 0
      @last_bracket = @active_after = -1
      @last_tag = @last_cdata = -1
      @unicode_spaces = nil
      clear_tokens
      @links.start(@text)
    end

    # Emit source ranges in closing order. A label may contain earlier
    # spans. The same scanner as rendering decides which brackets close
    # links and which ticks are data in HTML tags or titles.
    # An excluded source line cannot open a span. A span starting
    # earlier can still consume it, including its closing backticks.
    def each_literal(text : String, excluded : Array(Range(Int32, Int32)), & : Int32, Int32, Symbol ->) : Nil
      @smart = false
      start_leaf(text)
      index = 0
      while @pos < @text.bytesize
        if (range = excluded[index]?) && @pos >= range.begin
          @pos = range.end if @pos < range.end
          index += 1
          next
        end
        start = @pos
        marker = @text.byte_at(start)
        opener = @brackets.last? if marker == ']'.ord
        scan
        case marker
        when '`'.ord
          yield start, @pos, @tokens.last.kind.code? ? :code : :unmatched_ticks
        when '<'.ord
          if @pos > start + 1
            yield start, @pos, @tokens.last.kind.raw? ? :tag : :autolink
          end
        when ']'.ord
          # A shortcut reference consumes only the closing bracket.
          # A resolved link or image always emits a closing token.
          next unless opener && (@tokens.last.kind.link_close? || @tokens.last.kind.image_close?)
          yield opener.start + 1, start, opener.image ? :image : :label
          if @pos > start + 1 && @text.byte_at(start + 1) == '('.ord
            yield start + 2, @pos - 1, :destination
          else
            yield start + 1, @pos, :reference
          end
        end
      end
    end

    def render(node : Block, source : String, sink, @smart : Bool)
      # Borrow plain leaves, including non-ASCII list items and headings.
      # Only the two edge characters can make String#strip necessary.
      if !node.value && node.first >= 0
        bytes = source.to_slice[node.first...node.limit]
        return if bytes.empty?
        if !Lexical.space_at_edge?(source, node.first, node.limit)
          if !@smart && bytes.none? { |b| PLAIN_TRIGGER[b] }
            sink.text(bytes)
            return
          end
          text = node.text(source)
        end
      end
      unless text
        leaf = node.text(source)
        # After removing definitions, a lazy continuation can be the
        # first visible line. Its leading spaces belong to the text.
        after_definition = node.value && node.first >= 0 && source.byte_at?(node.first) === '['
        text = after_definition && (leaf.starts_with?(' ') || leaf.starts_with?('\t')) ? leaf.rstrip : leaf.strip
      end
      start_leaf(text)
      while @pos < @text.bytesize
        scan
      end
      @delimiters.finish
      @oversized = true if @tokens.size > 256 || @delimiters.oversized?
      @tokens.each do |token|
        @delimiters.emit(token.closes, false, sink) if token.closes >= 0
        case token.kind
        when .text?
          if value = token.value
            sink.text(value.to_slice)
          elsif token.size > 0
            sink.text(@text.to_slice[token.start, token.size])
          end
        when .soft?, .hard?
          sink.break_line(token.kind.hard?)
        when .code?
          sink.inline_code(token.value.try(&.to_slice) || @text.to_slice[token.start, token.size])
        when .raw?
          sink.raw_inline(@text.byte_slice(token.start, token.size))
        when .link_open?, .link_close?
          sink.inline_link(@targets[token.index], token.kind.link_open?)
        when .image_open?, .image_close?
          sink.inline_image(@targets[token.index], token.kind.image_open?)
        end
        @delimiters.emit(token.opens, true, sink) if token.opens >= 0
      end
    end

    private def scan
      start = @pos
      marker = @text.byte_at(start).unsafe_chr
      @pos += 1
      case marker
      when '\n'
        line_break
      when '\\'
        b = @text.byte_at?(@pos)
        if b == '\n'.ord
          @pos += 1
          emit_break(true)
        elsif b && Lexical::ESCAPABLE_BYTES.includes?(b)
          @tokens << Token.new(:text, @pos, 1)
          @pos += 1
        else
          @tokens << Token.new(:text, start, 1)
        end
      when '`'
        code_span(start)
      when '*', '_'
        while @text.byte_at?(@pos) == marker.ord
          @pos += 1
        end
        @delimiters.push(@text, start, marker, @pos - start)
      when '"', '\''
        if @smart
          @delimiters.push(@text, start, marker, 1)
        else
          @tokens << Token.new(:text, start, 1)
        end
      when '[', '!'
        if marker == '[' || @text.byte_at?(@pos) == '['.ord
          @pos += 1 if marker == '!'
          @last_bracket = @pos - 1
          @brackets << Bracket.new(@tokens.size, @last_bracket, @delimiters.size, marker == '!')
        end
        @tokens << Token.new(:text, start, @pos - start)
      when ']'
        close_bracket(start)
      when '<'
        @tokens << Token.new(:text, start, 1) unless angle(start)
      when '&'
        first = @text.byte_at?(@pos)
        if first && (first == '#'.ord || first.unsafe_chr.ascii_letter?) &&
           (match = Lexical.match_at(Entities::INLINE, @text, start, @links.valid?))
          @pos = match.byte_end(0)
          @tokens << Token.new(:text, value: Entities.decode(match[0]))
        else
          @tokens << Token.new(:text, start, 1)
        end
      else
        bytes = @text.to_slice
        while @pos < bytes.size && !TRIGGER[bytes[@pos]]
          @pos += 1
        end
        size = @pos - start
        if @smart
          span = bytes[start, size]
          if span.index('-'.ord.to_u8) || span.index('.'.ord.to_u8)
            value = smart_text(@text.byte_slice(start, size))
          end
        end
        @tokens << Token.new(:text, start, size, value)
      end
    end

    private def line_break
      # Only source whitespace can make a hard break. An entity such
      # as &#32; is a replacement token with no source span to trim.
      hard = false
      if (last = @tokens.last?) && last.kind.text? && last.size > 0
        finish = last.start + last.size
        hard = last.size >= 2 && @text.byte_at(finish - 1) === ' ' && @text.byte_at(finish - 2) === ' '
        while finish > last.start && @text.byte_at(finish - 1).in?(' '.ord, '\t'.ord)
          finish -= 1
        end
        if finish < last.start + last.size
          @tokens[-1] = last.copy_with(size: finish - last.start, value: last.value.try(&.rstrip(" \t")))
        end
      end
      emit_break(hard)
    end

    # A lazy continuation can still carry indentation. Skip it after
    # either break spelling without trimming spaces before a backslash.
    private def emit_break(hard)
      @tokens << Token.new(hard ? TokenKind::Hard : TokenKind::Soft)
      while @text.byte_at?(@pos).in?(' '.ord, '\t'.ord)
        @pos += 1
      end
    end

    private def close_bracket(start)
      if (opener = @brackets.pop?) && (opener.image || opener.start > @active_after) &&
         (match = @links.resolve(opener.start, @pos, @last_bracket > opener.start))
        target, @pos = match
        @delimiters.resolve(opener.bottom)
        @tokens[opener.token] = Token.new(opener.image ? TokenKind::ImageOpen : TokenKind::LinkOpen, index: @targets.size)
        @tokens << Token.new(opener.image ? TokenKind::ImageClose : TokenKind::LinkClose, index: @targets.size)
        @targets << target
        @active_after = start unless opener.image
      else
        @tokens << Token.new(:text, start, 1)
      end
    end

    # Ordinary spans close at the very next run. On the first mismatch
    # index the suffix once, so later misses need just a lookup. Keep that
    # index until the end of the leaf, including across successful spans.
    private def code_closer(count)
      if @ticks.empty?
        i = @pos
        while tick = @text.to_slice.index('`'.ord.to_u8, i)
          i = end_ticks(tick)
          length = i - tick
          return tick if length == count && @ticks.empty?
          @ticks[length] = tick
        end
      end
      return if (@ticks[count]? || -1) < @pos
      i = @pos
      while tick = @text.to_slice.index('`'.ord.to_u8, i)
        i = end_ticks(tick)
        return tick if i - tick == count
      end
    end

    private def code_span(start)
      @pos = end_ticks(start)
      count = @pos - start
      unless tick = code_closer(count)
        @tokens << Token.new(:text, start, count)
        return
      end
      # Blocks already normalized CR and CRLF. A single-line span
      # borrows the leaf, including when a pair of padding spaces goes.
      bytes = @text.to_slice[@pos...tick]
      if bytes.includes?('\n'.ord.to_u8)
        value = @text.byte_slice(@pos, bytes.size).gsub('\n', ' ')
        bytes = value.to_slice
      end
      padded = bytes.first? == ' '.ord && bytes.last? == ' '.ord && bytes.any? { |b| b != ' '.ord }
      offset = padded ? 1 : 0
      size = bytes.size - 2 * offset
      value = value.byte_slice(offset, size) if value && padded
      @tokens << Token.new(:code, @pos + offset, size, value)
      @pos = tick + count
    end

    private def end_ticks(i)
      while @text.byte_at?(i) == '`'.ord
        i += 1
      end
      i
    end

    private def angle(start) : Bool
      @last_tag = @text.to_slice.rindex('>'.ord.to_u8) || -2 if @last_tag == -1
      return false if start >= @last_tag
      email = Lexical.match_at(Lexical::EMAIL_AUTO_LINK, @text, start, @links.valid?)
      if match = email || Lexical.match_at(Lexical::AUTO_LINK, @text, start, @links.valid?)
        @pos = match.byte_end(0)
        value = @text.byte_slice(start + 1, @pos - start - 2)
        @tokens << Token.new(:link_open, index: @targets.size)
        @tokens << Token.new(:text, start + 1, value.bytesize)
        @tokens << Token.new(:link_close, index: @targets.size)
        @targets << Link.new(Entities.normalize_uri(email ? "mailto:#{value}" : value))
        return true
      end
      # A missing instruction, comment or CDATA terminator costs one failed
      # search across the entire leaf, even with many opening markers.
      if @text.byte_at?(@pos) == '?'.ord
        @instruction_end = @text.byte_index("?>", start + 2) || Int32::MAX if start + 2 > @instruction_end
        return false if @instruction_end == Int32::MAX
      elsif @text.byte_at?(@pos) == '!'.ord && @text.byte_at?(@pos + 1) == '-'.ord && @text.byte_at?(@pos + 2) == '-'.ord
        if @text.byte_at?(start + 4) != '>'.ord && !(@text.byte_at?(start + 4) == '-'.ord && @text.byte_at?(start + 5) == '>'.ord)
          @comment_end = @text.byte_index("-->", start + 4) || Int32::MAX if start + 4 > @comment_end
          return false if @comment_end == Int32::MAX
        end
      elsif @text.byte_at?(@pos) == '!'.ord && @text.byte_at?(@pos + 1) == '['.ord
        if @last_cdata == -1
          @last_cdata = @text.bytesize - 3
          while @last_cdata >= 0 && @text.to_slice[@last_cdata, 3] != "]]>".to_slice
            @last_cdata -= 1
          end
          @last_cdata = -2 if @last_cdata < 0
        end
        return false if @last_cdata <= start
      end
      length = Lexical.html_tag_length(@text, start, @links.valid?) do
        @unicode_spaces = Lexical.non_ascii_space?(@text) if @unicode_spaces.nil?
        !!@unicode_spaces
      end
      return false unless length
      @tokens << Token.new(:raw, start, length)
      @pos = start + length
      true
    end

    private def smart_text(value)
      value = value.gsub("...", "…") if value.includes?("...")
      return value unless value.includes?("--")
      value.gsub(/--+/) do |run|
        n = run.bytesize
        en = if n % 3 == 0
               0
             elsif n.even?
               n // 2
             else
               n % 3 == 2 ? 1 : 2
             end
        "—" * ((n - en * 2) // 3) + "–" * en
      end
    end
  end
end
