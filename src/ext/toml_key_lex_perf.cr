# Monkey-patch for the vendored toml shard's lexer — kept here so we don't fork
# the library, like ext/toml_bare_key_fix.cr.
#
# `TOML::Lexer#consume_key` (toml 0.8.1, src/toml/lexer.cr:591-607) reads a
# bare word and, when it sits after an `=`, asks `process_math_constant`
# whether it is `inf` or `nan`. For every other word that method RAISES a
# `TOML::ParseException`, which `consume_key` rescues and discards:
# exceptions as control flow. `@before_eq_symbol` is only set back by a blank
# line, so in practice that is one raised-and-swallowed exception — message
# interpolation, backtrace capture, stack unwind — for every key after the
# first of a paragraph and for every `true`/`false` value. On macOS, where
# each unwind walks dyld's image list, that was 23 % of the CPU of a cold
# build of the 10k-page public benchmark corpus (one such key per page) and
# more on front matter with several keys.
#
# Same tokens, without the raise: `process_math_constant` is only called for
# the two words it accepts.
#
# In-memory bare keys and unescaped ASCII strings also have contiguous
# source bytes. Copy them once without a builder or a read_char per byte.
#
# Remove when: upstream handles non-constants and plain tokens directly.

require "toml"

# Replaces the upstream method wholesale (no `previous_def`), so pin the
# version it was copied from — see toml_nesting_limit_fix.cr.
{% if (shard_yml = read_file?("lib/toml/shard.yml")) && !shard_yml.includes?("version: 0.8.1") %}
  {% raise "src/ext/toml_key_lex_perf.cr replaces TOML::Lexer#consume_key from toml 0.8.1, but a different toml version is vendored. Re-check the patch against the new upstream source and update the version pin." %}
{% end %}

class TOML::Lexer
  # For in-memory front matter the current ASCII byte has already been
  # read. Only advance after recognizing the entire token, so escapes,
  # non-ASCII strings and errors still use the regular character reader.
  private def plain_token(*, quoted : Bool) : String?
    input = @input
    return unless input.is_a?(IO::Memory) && current_char.ascii?
    return if input.has_non_utf8_encoding? || @peeked
    start = input.pos - 1
    return if start < 0
    bytes = input.to_slice
    return unless bytes[start]? == current_char.ord
    stop = start
    if quoted
      while stop < bytes.size && bytes[stop] != '"'.ord
        byte = bytes[stop]
        return if byte < 0x20 || byte >= 0x80 || byte == '\\'.ord
        stop += 1
      end
      return if stop == bytes.size
    else
      while stop < bytes.size && key_part?(bytes[stop].unsafe_chr)
        stop += 1
      end
      return if stop == start
    end

    value = String.new(bytes[start...stop])
    # Move to the last key byte or the closing quote. next_char consumes
    # the following character and reports its original source column.
    advance = stop - start - (quoted ? 0 : 1)
    input.skip(advance)
    @column_number += advance
    next_char
    value
  end

  private def consume_basic_string
    if value = plain_token(quoted: true)
      @token.string_value = value
    else
      previous_def
    end
  end

  private def consume_key
    @token.string_value = plain_token(quoted: false) || String.build do |io|
      io << current_char
      while key_part? next_char
        io << current_char
      end
    end
    @token.type = :KEY

    if !@before_eq_symbol && @token.string_value.in?("inf", "nan")
      process_math_constant(@token.string_value)
    end
  end
end
