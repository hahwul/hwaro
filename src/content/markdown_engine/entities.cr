require "html"
require "uri"
require "./lexical"

module Hwaro::Content::MarkdownEngine
  # CommonMark requires an exact name and a terminator. HTML.unescape also
  # accepts prefixes, so only use it for the Windows-1252 numeric remapping.
  module Entities
    extend self

    # Return the replacement and the byte after the semicolon. Read at
    # most 32 name bytes or 6 hex / 7 decimal digits, even on a miss.
    def read(text : String, start : Int32) : {String, Int32}?
      i = start + 1
      first = text.byte_at?(i) || return
      if first == '#'.ord
        i += 1
        hex = text.byte_at?(i).in?('x'.ord, 'X'.ord)
        i += 1 if hex
        digits = i
        max = hex ? 6 : 7
        base = hex ? 16 : 10
        point = 0
        while i - digits < max && (b = text.byte_at?(i)) && (digit = b.unsafe_chr.to_i?(base))
          point = point * base + digit
          i += 1
        end
        return if i == digits || text.byte_at?(i) != ';'.ord
        value = case point
                when 0, 0xd800..0xdfff, .>(0x10ffff) then "�"
                when 0x80..0x9f                      then HTML.unescape(text.byte_slice(start..i))
                else                                      point.chr.to_s
                end
      else
        return unless first.unsafe_chr.ascii_letter?
        i += 1
        while i - start <= 32 && (b = text.byte_at?(i)) && b.unsafe_chr.ascii_alphanumeric?
          i += 1
        end
        return if i == start + 2 || text.byte_at?(i) != ';'.ord
        body = text.to_slice[start + 1...i]
        value = HTML::SINGLE_CHAR_ENTITIES[body]?.try(&.to_s) || HTML::DOUBLE_CHAR_ENTITIES[body]? || return
      end
      {value, i + 1}
    end

    # Consume each escape or entity once. A literal \& is never the start
    # of an entity and a decoded backslash cannot escape the next byte.
    def unescape(value : String, *, escapes : Bool = true) : String
      return value unless value.byte_index('&') || (escapes && value.byte_index('\\'))
      bytes = value.to_slice
      start = i = 0
      output = nil
      while i < bytes.size
        if bytes[i] == '&'.ord && (entity = read(value, i))
          io = output ||= String::Builder.new(bytes.size)
          io.write(bytes[start...i])
          io << entity[0]
          start = i = entity[1]
        elsif escapes && bytes[i] == '\\'.ord && (byte = bytes[i + 1]?) && Lexical.escapable?(byte)
          io = output ||= String::Builder.new(bytes.size)
          io.write(bytes[start...i])
          start = i + 1
          i += 2
        else
          i += 1
        end
      end
      return value unless output
      output.write(bytes[start..])
      output.to_s
    end

    private URI_PLAIN = begin
      allowed = StaticArray(Bool, 256).new(false)
      256.times { |i| allowed[i] = URI.unreserved?(i.to_u8) }
      "&+,()'#*!$/:;?@=".each_byte { |b| allowed[b] = true }
      allowed
    end

    private HEX = "0123456789ABCDEF"

    # Preserve encoded reserved characters so query, path and fragment
    # boundaries never change. Plain destinations keep their original string.
    def normalize_uri(value : String) : String
      bytes = value.to_slice
      first = bytes.index { |b| !URI_PLAIN[b] }
      return value unless first
      String.build(value.bytesize) do |io|
        io.write(bytes[0, first])
        i = first
        while i < bytes.size
          byte = bytes[i]
          i += 1
          if URI_PLAIN[byte]
            io.write_byte(byte)
            next
          end
          if byte == '%'.ord && bytes.size - i >= 2 &&
             (hi = bytes[i].unsafe_chr.to_i?(16)) && (lo = bytes[i + 1].unsafe_chr.to_i?(16))
            byte = ((hi << 4) | lo).to_u8
            i += 2
            if URI.unreserved?(byte)
              io.write_byte(byte)
              next
            end
          end
          io << '%'
          io.write_byte(HEX.byte_at(byte >> 4))
          io.write_byte(HEX.byte_at(byte & 15))
        end
      end
    end
  end
end
