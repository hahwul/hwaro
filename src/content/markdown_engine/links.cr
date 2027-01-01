require "./entities"

module Hwaro::Content::MarkdownEngine
  record Link, destination : String, title : String = ""

  # A document owns its reference map. Lookahead lives for one leaf.
  class Links
    @references = {} of String => Link
    @text = ""
    @pos = 0
    @valid : Bool?
    @scans = {} of UInt8 => {Int32, Int32}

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
      @scans.clear unless @scans.empty?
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
      raw_key = label(definition: true) || return false
      key = normalize(raw_key)
      return false if key.empty?
      spaces
      raw = destination || return false
      return false if raw.begin == raw.end && @text.byte_at?(@pos - 1) != '>'.ord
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
      destination = Entities.unescape(@text.byte_slice(raw))
      Link.new(Entities.normalize_uri(destination), title ? Entities.unescape(@text.byte_slice(title)) : "")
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

    private def label(*, definition = false) : String?
      return unless current == '['.ord
      start = @pos
      span = bracketed(']', {'['.ord.to_u8}) || return
      # Most leading brackets are ordinary links. Check the colon before
      # copying a definition key. Even four-byte code points cannot make
      # more than 3996 bytes fit the 999-character label limit.
      return if definition && !take(':')
      size = span.end - span.begin
      if size <= 4 * 999
        raw = @text.byte_slice(span)
        return raw if size <= 999 || raw.size <= 999
      end
      @pos = start
      nil
    end

    # Keep titles as ranges until the destination and trailing syntax
    # both match. A failed probe can share a long title with later probes.
    private def read_title : Range(Int32, Int32)?
      case current
      when '"'.ord  then bracketed('"', {0_u8})
      when '\''.ord then bracketed('\'', {0_u8})
      when '('.ord  then bracketed(')', {'('.ord.to_u8, 0_u8})
      end
    end

    private def bracketed(close : Char, stops : Tuple) : Range(Int32, Int32)?
      byte = close.ord.to_u8
      first = @pos + 1
      # Openers advance through the leaf. An overlapping probe starts
      # just after an opener (never a backslash), so it cannot start
      # halfway through an escape and must hit the same stop. Remember
      # one interval per delimiter instead of an index for every byte.
      scan = @scans[byte]?
      if scan && scan[0] <= first <= scan[1]
        stop = scan[1]
      else
        stop = Lexical.bracketed_stop(@text, first, byte, stops)
        @scans[byte] = {first, stop} if stop - first >= 64
      end
      return unless @text.byte_at?(stop) == byte
      @pos = stop + 1
      first...stop
    end

    private def destination : Range(Int32, Int32)?
      first = @pos
      if current == '<'.ord
        return bracketed('>', Lexical::DESTINATION_STOPS)
      end
      depth = 0
      while b = current
        case b
        when '\\'.ord
          @pos += 1
          @pos += 1 if (c = current) && Lexical.escapable?(c)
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
      first...@pos if depth == 0
    end
  end
end
