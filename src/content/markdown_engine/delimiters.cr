module Hwaro::Content::MarkdownEngine
  enum TokenKind
    Text
    Code
    Raw
    Soft
    Hard
    LinkOpen
    LinkClose
    ImageOpen
    ImageClose
  end

  # Plain text borrows a range in the current leaf. Only transformations
  # (entities, punctuation and code spans) need a replacement string.
  record Token, kind : TokenKind, start = 0, size = 0, value : String? = nil,
    index = -1, opens = -1, closes = -1

  # Resolve only the delimiters in a completed link label or leaf. Each
  # matched pair records two events on the original tokens. Nested emphasis
  # needs neither reparenting nor repeated slicing of long delimiter runs.
  class Delimiters
    private record Delimiter, token : Int32, marker : Char, length : Int32,
      can_open : Bool, can_close : Bool
    private record Pair, start : Int32, finish : Int32, strong : Bool,
      next_open : Int32, next_close = -1

    @runs = [] of Delimiter
    @active = [] of Int32
    @pairs = [] of Pair

    def initialize(@tokens : Array(Token))
    end

    def size
      @runs.size
    end

    def oversized?
      @pairs.size > 256
    end

    private def punctuation?(c)
      if c.ascii?
        !c.ascii_alphanumeric? && '!' <= c <= '~'
      else
        c.to_s.matches?(/[\p{P}\p{S}]/)
      end
    end

    # CommonMark 2.1 uses Zs, tab, LF, FF and CR. Crystal also counts
    # vertical tab and the Unicode line and paragraph separators.
    private def whitespace?(c)
      c.whitespace? && !c.in?('\v', '\u2028', '\u2029')
    end

    def push(source, pos, marker, count)
      prev = pos > 0 ? source.byte_at(pos - 1) : '\n'.ord.to_u8
      following = source.byte_at?(pos + count) || '\n'.ord.to_u8
      before = prev < 128 ? prev.unsafe_chr : Char::Reader.new(source, pos).previous_char
      after = following < 128 ? following.unsafe_chr : Char::Reader.new(source, pos + count).current_char
      space_before = whitespace?(before)
      space_after = whitespace?(after)
      punct_before = punctuation?(before)
      punct_after = punctuation?(after)
      left = !space_after && (!punct_after || space_before || punct_before)
      right = !space_before && (!punct_before || space_after || punct_after)
      case marker
      when '_'
        can_open = left && (!right || punct_before)
        can_close = right && (!left || punct_after)
      when '\'', '"'
        can_open = left && !right
        can_close = right
        replacement = marker == '"' ? "“" : "’"
      else
        can_open = left
        can_close = right
      end
      @runs << Delimiter.new(@tokens.size, marker, count, can_open, can_close)
      @tokens << Token.new(:text, pos, count, replacement)
    end

    def resolve(bottom : Int32)
      return if bottom == @runs.size
      @active.clear
      # Runs of the same kind can ignore an already exhausted prefix. A
      # different length modulo three can still match an earlier opener.
      floors = StaticArray(Int32, 24).new(-1)
      (bottom...@runs.size).each do |i|
        run = @runs[i]
        if run.can_close
          quote = run.marker.in?('"', '\'')
          slot = case run.marker
                 when '*' then 0
                 when '_' then 6
                 when '"' then 12
                 else          18
                 end
          slot += (run.can_open ? 3 : 0) + run.length % 3
          if quote
            replace(run.token, run.marker == '"' ? "”" : "’")
          end
          while @tokens[run.token].size > 0
            j = @active.size - 1
            limit = quote ? Math.max(0, @active.size - 999) : 0
            found = false
            # An opener rejected by the rule of three may match the
            # next closer. Only reuse a floor for the same slot, even
            # when an intervening match removed the run at that floor.
            while j >= limit && @active[j] > floors[slot]
              prev = @runs[@active[j]]
              if prev.marker == run.marker && prev.can_open && !odd_match?(prev, run)
                found = true
                if quote
                  replace(prev.token, run.marker == '"' ? "“" : "‘")
                else
                  match(prev.token, run.token)
                  keep = @tokens[prev.token].size > 0 ? j + 1 : j
                  while @active.size > keep
                    @active.pop
                  end
                end
                break
              end
              j -= 1
            end
            unless found
              floors[slot] = @active.last? || -1
            end
            break if quote || !found
          end
        end
        @active << i if @tokens[run.token].size > 0 && (run.can_open || !run.can_close)
      end
      while @runs.size > bottom
        @runs.pop
      end
    end

    private def odd_match?(a, b)
      (b.can_open || a.can_close) && b.length % 3 != 0 && (a.length + b.length) % 3 == 0
    end

    private def replace(index, text)
      @tokens[index] = @tokens[index].copy_with(value: text)
    end

    private def match(first, last)
      left = @tokens[first]
      right = @tokens[last]
      used = left.size >= 2 && right.size >= 2 ? 2 : 1
      @tokens[first] = left.copy_with(size: left.size - used, opens: @pairs.size)
      @tokens[last] = right.copy_with(size: right.size - used)
      @pairs << Pair.new(first, last, used == 2, left.opens)
    end

    def finish
      resolve(0)
      # Closing events run inside out. Opening events run outside in.
      @pairs.size.times do |n|
        index = @pairs.size - 1 - n
        pair = @pairs[index]
        token = @tokens[pair.finish]
        @pairs[index] = pair.copy_with(next_close: token.closes)
        @tokens[pair.finish] = token.copy_with(closes: index)
      end
    end

    def emit(index, opening, sink)
      while index >= 0
        pair = @pairs[index]
        sink.emphasis(pair.strong, opening)
        index = opening ? pair.next_open : pair.next_close
      end
    end

    def clear
      @pairs.clear
      @runs.clear
    end
  end
end
