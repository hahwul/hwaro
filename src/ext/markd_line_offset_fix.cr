# Leading whitespace on a line that holds a non-ASCII character: Markd reads
# the line by character index, and `String#[](Int32)` counts from the start
# of such a line each time, so 48 KB of spaces before one Korean letter took
# 4 seconds per line. Kept here so we don't fork the vendored library.
#
# `Markd::Parser::Block#find_next_nonspace` and `#advance_offset` (markd
# 0.5.0, src/markd/parsers/block.cr:260 and :292) below are upstream's, with
# the character read at a byte offset that moves along with `@offset`.
#
# Remove when: upstream walks the line by bytes.

require "markd"

{% if Markd::VERSION != "0.5.0" %}
  {% raise "src/ext/markd_line_offset_fix.cr replaces Markd::Parser::Block#find_next_nonspace and #advance_offset from markd 0.5.0, but markd #{Markd::VERSION} is vendored. Re-check the patch against the new upstream source and update the version pin." %}
{% end %}

module Markd::Parser
  class Block
    private def find_next_nonspace
      offset = @offset
      column = @column

      if @line.empty?
        @blank = true
      else
        at = hwaro_byte_offset
        while byte = @line.byte_at?(at)
          case byte
          when ' '.ord
            offset += 1
            column += 1
          when '\t'.ord
            offset += 1
            column += (4 - (column % 4))
          else
            break
          end
          at += 1
        end

        @blank = byte.nil? || byte == '\n'.ord || byte == '\r'.ord
      end

      @next_nonspace = offset
      @next_nonspace_column = column
      @indent = @next_nonspace_column - @column
      @indented = @indent >= Rule::CODE_INDENT

      nil
    end

    def advance_offset(count, columns = false)
      line = @line
      at = hwaro_byte_offset
      while count > 0 && (byte = line.byte_at?(at))
        if byte == '\t'.ord
          chars_to_tab = Rule::CODE_INDENT - (@column % 4)
          if columns
            @partially_consumed_tab = chars_to_tab > count
            chars_to_advance = chars_to_tab > count ? count : chars_to_tab
            @column += chars_to_advance
            unless @partially_consumed_tab
              @offset += 1
              at += 1
            end
            count -= chars_to_advance
          else
            @partially_consumed_tab = false
            @column += chars_to_tab
            @offset += 1
            at += 1
            count -= 1
          end
        else
          @partially_consumed_tab = false
          @column += 1 # assume ascii; block starts are ascii
          @offset += 1
          at += byte < 0x80 ? 1 : Char::Reader.new(line, at).current_char_width
          count -= 1
        end
      end

      nil
    end

    private def hwaro_byte_offset : Int32
      @line.char_index_to_byte_index(@offset) || @line.bytesize
    end
  end
end
