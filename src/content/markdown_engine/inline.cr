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
    @has_at = false
    @has_colon = false
    @last_cdata = -1
    @instruction_end = 0
    @comment_end = 0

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

    private def plain_text?(bytes : Bytes) : Bool
      bytes.each_with_index do |b, i|
        next unless PLAIN_TRIGGER[b]
        # Ordinary soft breaks are copied verbatim. The scanner handles
        # trimming, hard breaks and indentation around other newlines.
        return false unless b == '\n'.ord && i > 0 && i + 1 < bytes.size &&
                            bytes[i - 1] != ' '.ord && !bytes[i + 1].in?(' '.ord, '\t'.ord)
      end
      true
    end

    def render(node : Block, source : String, sink, @smart : Bool)
      # Trim the visible leaf after definitions have been consumed. Borrow
      # plain text even for buffered paragraphs (quotes and list prefixes).
      # Only the scanner needs a String, with interior padding intact.
      bytes = Lexical.trim_padding(node.text_bytes(source))
      if !@smart && plain_text?(bytes)
        sink.text(bytes) unless bytes.empty?
        return
      end
      value = node.value
      start_leaf(value && value.bytesize == bytes.size ? value : String.new(bytes))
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
          sink.raw_inline(@text.to_slice[token.start, token.size])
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
        elsif b && Lexical.escapable?(b)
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
        if entity = Entities.read(@text, start)
          value, @pos = entity
          @tokens << Token.new(:text, value: value)
        else
          @tokens << Token.new(:text, start, 1)
        end
      else
        bytes = @text.to_slice
        while @pos < bytes.size && !TRIGGER[bytes[@pos]]
          @pos += 1
        end
        size = @pos - start
        value = smart_text(bytes[start, size]) if @smart
        @tokens << Token.new(:text, start, size, value)
      end
    end

    private def line_break
      # Only source whitespace can make a hard break. An entity such
      # as &#32; is a replacement token with no source span to trim.
      hard = false
      if (last = @tokens.last?) && last.kind.text? && last.size > 0
        finish = last.start + last.size
        while finish > last.start && @text.byte_at(finish - 1) === ' '
          finish -= 1
        end
        if finish < last.start + last.size
          hard = last.start + last.size - finish >= 2
          @tokens[-1] = last.copy_with(size: finish - last.start, value: last.value.try(&.rstrip(" ")))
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
      padded = bytes.first?.in?(' '.ord, '\n'.ord) && bytes.last?.in?(' '.ord, '\n'.ord) &&
               bytes.any? { |b| !b.in?(' '.ord, '\n'.ord) }
      offset = padded ? 1 : 0
      size = bytes.size - 2 * offset
      # Remove padding before normalizing line endings, so a wrapped
      # span needs at most one string and can still borrow its interior.
      body = bytes[offset, size]
      if body.includes?('\n'.ord.to_u8)
        value = String.build(size) do |io|
          body.each { |b| io.write_byte(b == '\n'.ord ? ' '.ord.to_u8 : b) }
        end
      end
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
      if @last_tag == -1
        @last_tag = @text.to_slice.rindex('>'.ord.to_u8) || -2
        # Most angle brackets are HTML. Probe each required autolink
        # separator once per leaf before matching at individual tags.
        @has_at = !!@text.byte_index('@', @pos)
        @has_colon = !!@text.byte_index(':', @pos)
      end
      return false if start >= @last_tag
      email = Lexical.match_at(Lexical::EMAIL_AUTO_LINK, @text, start, @links.valid?) if @has_at
      url = Lexical.match_at(Lexical::AUTO_LINK, @text, start, @links.valid?) if @has_colon && !email
      if match = email || url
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
      length = Lexical.html_tag_length(@text, start, @links.valid?) || return false
      @tokens << Token.new(:raw, start, length)
      @pos = start + length
      true
    end

    # Keep the borrowed span for ordinary punctuation. Only allocate
    # when a dash run or an ellipsis actually changes the text.
    private def smart_text(bytes : Bytes) : String?
      output = nil
      start = i = 0
      while i + 1 < bytes.size
        marker = bytes[i]
        if marker == '-'.ord && bytes[i + 1] == marker
          io = output ||= String::Builder.new(bytes.size)
          io.write(bytes[start...i])
          first = i
          i += 2
          while bytes[i]? == marker
            i += 1
          end
          write_dashes(io, i - first)
          start = i
        elsif marker == '.'.ord && bytes[i + 1] == marker && bytes[i + 2]? == marker
          io = output ||= String::Builder.new(bytes.size)
          io.write(bytes[start...i])
          io << '…'
          i += 3
          start = i
        else
          i += 1
        end
      end
      return unless output
      output.write(bytes[start..])
      output.to_s
    end

    private def write_dashes(io, n)
      en = if n % 3 == 0
             0
           elsif n.even?
             n // 2
           else
             n % 3 == 2 ? 1 : 2
           end
      ((n - en * 2) // 3).times { io << '—' }
      en.times { io << '–' }
    end
  end
end
