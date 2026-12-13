# Markd 0.5.0's Inline#match_main calls char_at? and main_char? for each
# byte of plain prose. All delimiters are ASCII, so a byte table gives
# the same stopping position even for multibyte text.
require "markd"

{% if Markd::VERSION != "0.5.0" %}
  {% raise "Recheck Inline#match_main and its delimiters against markd #{Markd::VERSION}." %}
{% end %}

class Markd::Parser::Inline
  private INLINE_DELIMITERS = begin
    table = StaticArray(Bool, 256).new(false)
    "\n`[]\\!<&*_'\"".each_byte { |byte| table[byte] = true }
    table
  end

  private def match_main : String?
    start = @pos
    bytes = @text.to_slice
    while @pos < bytes.size && !INLINE_DELIMITERS.unsafe_fetch(bytes.unsafe_fetch(@pos))
      @pos += 1
    end
    @text.byte_slice(start, @pos - start) if @pos > start
  end
end
