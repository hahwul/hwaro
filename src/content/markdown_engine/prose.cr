require "./lexical"

module Hwaro::Content::MarkdownEngine::Prose
  # Prose and simple ATX headings need no syntax tree. Exclude every
  # inline delimiter and HTML escape before copying any source bytes.
  # Without smart punctuation apostrophes are literal. An exclamation
  # mark can only open an image alongside an already excluded bracket.
  # Leave ambiguous block boundaries and hard breaks to the general parser.
  private PLAIN_UNSAFE = "\r\t\x60[]\\<>&*_\""

  private lib LibString
    fun strcspn(text : UInt8*, reject : UInt8*) : LibC::SizeT
  end

  def self.render(content : String) : String?
    render_spans(content) { nil }
  end

  def self.render(content : String, & : String -> String?) : String?
    render_spans(content) { |title| yield String.new(title) }
  end

  private def self.render_spans(content : String, & : Bytes -> String?) : String?
    # Only pass a full, NUL-terminated Crystal String to libc. An interior
    # NUL also shortens the prefix and takes the normal parser path.
    return if LibString.strcspn(content, PLAIN_UNSAFE) != content.bytesize
    return unless Lexical.valid_utf8?(content)
    bytes = content.to_slice

    size = Math.min(content.bytesize, 1_048_576)
    # Generated heading IDs can push a page just past the initial
    # capacity and double the buffer. Keep the larger margin for headings.
    margin = bytes.index('#'.ord.to_u8) ? 64 : 16
    output = String::Builder.new(size + size // 16 + margin)
    paragraph = -1
    finish = 0
    start = 0
    while start < content.bytesize
      stop = bytes.index('\n'.ord.to_u8, start) || bytes.size
      line = bytes[start...stop]
      if line.empty? || line[0] == '#'.ord
        if paragraph >= 0
          write_paragraph(output, bytes, paragraph, finish)
          paragraph = -1
        end
        unless line.empty?
          level = 1
          while line[level]? == '#'.ord
            level += 1
          end
          return unless level <= 6 && line[level]? == ' '.ord
          title = line[level + 1..]
          return if title.index('#'.ord.to_u8)
          if !title.empty? && Lexical.space_at_edge?(content, start + level + 1, stop)
            title = String.new(title).strip.to_slice
          end
          output << "<h" << level
          if id = yield title
            output << %( id=") << id << '"'
          end
          output << '>'
          output.write(title)
          output << "</h" << level << ">\n"
        end
      else
        first = line[0]
        if first < 128
          return unless first.unsafe_chr.ascii_letter?
        else
          return unless Char::Reader.new(content, start).current_char.letter?
        end
        # Borrow the whole paragraph, including soft line breaks. If a
        # trimmed line turns out to be interior, the general parser must
        # decide whether the spaces make a hard break.
        return if paragraph >= 0 && finish != start - 1
        paragraph = start if paragraph < 0
        finish = Lexical.trailing_space?(content, stop) ? start + String.new(line).rstrip.bytesize : stop
      end
      break if stop == content.bytesize
      start = stop + 1
    end
    write_paragraph(output, bytes, paragraph, finish) if paragraph >= 0
    output.to_s
  end

  @[AlwaysInline]
  private def self.write_paragraph(output, bytes, first, finish)
    output << "<p>"
    output.write(bytes[first...finish])
    output << "</p>\n"
  end
end
