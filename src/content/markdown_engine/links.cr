require "./entities"

module Hwaro::Content::MarkdownEngine
  record Link, destination : String, title : String = ""

  # A document owns its reference map. Lookahead indexes live for one leaf
  # and are only needed for long or escaped labels and titles.
  class Links
    @references = {} of String => Link
    @text = ""
    @pos = 0
    @valid : Bool?
    @tables = {} of UInt8 => Array(Int32)

    def clear
      @references.clear unless @references.empty?
      start("")
    end

    # Let an extension discard labels it owns before scanning the
    # remaining inline links in this document.
    def reject_references!(& : String -> Bool) : Nil
      @references.reject! { |label, _| yield label }
    end

    def oversized?
      @references.size > 256
    end

    def start(text : String)
      @tables.clear unless @tables.empty?
      @text = text
      @valid = nil
      @pos = 0
    end

    # Regex probes in both scanners share the same leaf. Only validate
    # when one is actually needed, caching a negative result as well.
    def valid? : Bool
      @valid = @text.valid_encoding? if @valid.nil?
      !!@valid
    end

    # Return the body after any leading reference definitions. Only the
    # first definition wins, including when a later one is in another block.
    def definitions(text : String) : String
      definitions(text) { false }
    end

    # The block reports whether the next line has eligible lazy indentation.
    def definitions(text : String, & : Int32, Int32 -> Bool) : String
      return text unless text.starts_with?('[')
      start(text)
      consumed = 0
      while current == '['.ord && definition
        indented = yield consumed, @pos
        consumed = @pos
        # Keep indentation in the next source range, or in the body
        # if the next line turns out to be ordinary text.
        if indented
          while take(' ') || take('\t')
          end
        end
      end
      consumed == 0 ? text : text.byte_slice(consumed)
    end

    private def definition : Bool
      raw_key = label
      return false unless raw_key && take(':')
      key = normalize(raw_key)
      return false if key.empty?
      spaces
      raw = destination || return false
      return false if raw.empty? && @text.byte_at?(@pos - 1) != '>'.ord
      before = @pos
      title = read_title if spaces
      unless title && line_end?
        @pos = before
        return false unless line_end?
        title = nil
      end
      @references[key] ||= build(raw, title)
      true
    end

    # start is the '[' byte, after is the byte following the matching ']'.
    # A failed probe leaves the caller's cursor untouched.
    def resolve(start : Int32, after : Int32, nested : Bool) : {Link, Int32}?
      @pos = after
      if take('(')
        spaces
        if raw = destination
          title = read_title if spaces
          spaces
          return {build(raw, title), @pos} if take(')')
        end
      end
      return if @references.empty?
      @pos = after
      key = label.try { |raw_key| normalize(raw_key) }
      if key.nil? || key.empty? && @pos == after + 2
        return if nested
        key = normalize(@text.byte_slice(start + 1, after - start - 2))
      end
      if resolved = @references[key]?
        {resolved, @pos}
      end
    end

    private def build(raw, title)
      Link.new(Entities.normalize_uri(Entities.unescape(raw)), title ? Entities.unescape(title) : "")
    end

    private def current
      @text.byte_at?(@pos)
    end

    private def take(char : Char) : Bool
      return false unless current == char.ord
      @pos += 1
      true
    end

    private def line_end? : Bool
      while take(' ') || take('\t')
      end
      take('\n') || current.nil?
    end

    private def spaces : Bool
      start = @pos
      while take(' ') || take('\t')
      end
      if take('\n')
        while take(' ') || take('\t')
        end
      end
      @pos != start
    end

    private def normalize(key)
      # Single ASCII words need no Unicode trimming or space folding.
      return key.downcase(:ascii) if key.to_slice.all? { |b| 0x21 <= b < 0x80 }
      key.strip(" \t\r\n").downcase(:fold).gsub(/[ \t\r\n]+/, ' ')
    end

    private def label : String?
      return unless current == '['.ord
      start = @pos
      raw = bracketed(']', {'['.ord.to_u8}) || return
      if raw.size > 999
        @pos = start
        return
      end
      raw
    end

    private def read_title : String?
      case current
      when '"'.ord  then bracketed('"', {0_u8})
      when '\''.ord then bracketed('\'', {0_u8})
      when '('.ord  then bracketed(')', {'('.ord.to_u8, 0_u8})
      end
    end

    private def bracketed(close : Char, stops : Tuple) : String?
      byte = close.ord.to_u8
      first = @pos + 1
      i = first
      # Bound direct lookahead even when the label contains escapes.
      while i - first < 64 && (b = @text.byte_at?(i))
        if b == byte
          @pos = i + 1
          return @text.byte_slice(first, i - first)
        end
        return if stops.includes?(b)
        if b == '\\'.ord && (escaped = @text.byte_at?(i + 1)) && Lexical::ESCAPABLE_BYTES.includes?(escaped)
          i += 1
        end
        i += 1
      end
      return if i == @text.bytesize
      table = @tables[byte] ||= Lexical.bracketed_table(@text, byte, stops)
      length = Lexical.bracketed_length(table, @pos) || return
      @pos += length
      @text.byte_slice(first, length - 2)
    end

    private def destination : String?
      first = @pos
      if current == '<'.ord
        match = Lexical.match_at(Lexical::LINK_DESTINATION_BRACES, @text, first, valid?) || return
        @pos = match.byte_end(0)
        # Only whitespace outside the angle brackets separates components.
        return @text.byte_slice(first + 1, @pos - first - 2)
      end
      depth = 0
      while b = current
        case b
        when '\\'.ord
          @pos += 1
          @pos += 1 if (c = current) && Lexical::ESCAPABLE_BYTES.includes?(c)
          next
        when '('.ord
          depth += 1
          return if depth > 32
        when ')'.ord
          break if depth == 0
          depth -= 1
        else
          break if b <= 0x20 || b == 0x7f
        end
        @pos += 1
      end
      @text.byte_slice(first, @pos - first) if depth == 0
    end
  end
end
