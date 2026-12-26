module Hwaro::Content::MarkdownEngine::Prose
  # Prose and simple ATX headings need no syntax tree. Exclude every
  # inline delimiter and HTML escape before copying any source bytes.
  # Leave ambiguous block boundaries and hard breaks to the general parser.
  private PLAIN_UNSAFE = "\r\t\x60[]\\!<>&*_'\""

  private lib LibString
    fun strcspn(text : UInt8*, reject : UInt8*) : LibC::SizeT
  end

  def self.render(content : String, & : String -> String?) : String?
    # Only pass a full, NUL-terminated Crystal String to libc. An interior
    # NUL also shortens the prefix and takes the normal parser path.
    return if LibString.strcspn(content, PLAIN_UNSAFE) != content.bytesize
    # Separate the branch-free ASCII check so LLVM can vectorize it.
    bytes = content.to_slice
    mask = 0_u8
    bytes.each { |byte| mask |= byte }
    return if mask >= 128 && !content.valid_encoding?

    size = Math.min(content.bytesize, 1_048_576)
    output = String::Builder.new(size + size // 16 + 64)
    paragraph = false
    trimmed = false
    start = 0
    while start < content.bytesize
      stop = bytes.index('\n'.ord.to_u8, start) || bytes.size
      line = bytes[start...stop]
      if line.empty? || line[0] == '#'.ord
        output << "</p>\n" if paragraph
        paragraph = false
        unless line.empty?
          level = 1
          while line[level]? == '#'.ord
            level += 1
          end
          return unless level <= 6 && line[level]? == ' '.ord
          title = String.new(line[level + 1..]).strip
          return if title.includes?('#')
          output << "<h" << level
          if id = yield title
            output << %( id=") << id << '"'
          end
          output << '>' << title << "</h" << level << ">\n"
        end
      else
        return unless Char::Reader.new(content, start).current_char.letter?
        # The general parser handles trailing spaces differently on an interior
        # line (two spaces make a hard break) and at a block end.
        return if paragraph && trimmed
        output << (paragraph ? "\n" : "<p>")
        paragraph = true
        last = line.last
        if last >= 128 || last.unsafe_chr.ascii_whitespace?
          text = String.new(line).rstrip
          trimmed = text.bytesize != line.size
          output << text
        else
          trimmed = false
          output.write(line)
        end
      end
      break if stop == content.bytesize
      start = stop + 1
    end
    output << "</p>\n" if paragraph
    output.to_s
  end
end
