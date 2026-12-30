require "html"
require "uri"
require "./lexical"

module Hwaro::Content::MarkdownEngine
  # CommonMark requires an exact name and a terminator. HTML.unescape also
  # accepts prefixes, so only use it for the Windows-1252 numeric remapping.
  module Entities
    extend self
    PATTERN           = /&(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#[Xx][0-9a-fA-F]{1,6}|#[0-9]{1,7});/
    INLINE            = Regex.new(Lexical::NO_START_OPT + PATTERN.source, Regex::Options::ANCHORED)
    ESCAPED_OR_ENTITY = Regex.new(Grammar::ESCAPED_CHAR_STRING + "|" + PATTERN.source)

    def decode(entity : String) : String
      body = entity.to_slice[1, entity.bytesize - 2]
      if body[0] == '#'.ord
        hex = body[1].unsafe_chr.in?('x', 'X')
        point = String.new(body[(hex ? 2 : 1)..]).to_i(hex ? 16 : 10)
        return "�" if point == 0 || point > 0x10ffff || (0xd800..0xdfff).includes?(point)
        return HTML.unescape(entity) if (0x80..0x9f).includes?(point)
        return point.chr.to_s
      end
      HTML::SINGLE_CHAR_ENTITIES[body]?.try(&.to_s) || HTML::DOUBLE_CHAR_ENTITIES[body]? || entity
    end

    # Consume each escape or entity once. A literal \& is never the start
    # of an entity and a decoded backslash cannot escape the next byte.
    def unescape(value : String) : String
      return value unless value.byte_index('&') || value.byte_index('\\')
      value.gsub(ESCAPED_OR_ENTITY) { |m| m.starts_with?('&') ? decode(m) : m.byte_slice(1) }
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
