module Hwaro
  module Utils
    # Inline code spans as CommonMark reads them: a run of backticks up to the
    # next run of the same length, unless a backslash escapes its first one.
    #
    # A regex for this searches the rest of the text once per opening run, so
    # a page of `` \`` `` pairs was quadratic. Here a closer is only searched
    # for when a run of that length follows.
    class CodeSpans
      # Where a span must end at the latest. A paragraph ends at a blank line
      # or a code fence.
      enum Limit
        Text
        Line
        Paragraph
      end

      @stop = -1
      @last_runs : Hash(Int32, Int32)?

      def initialize(@bytes : Bytes, @limit : Limit = Limit::Text)
      end

      # `text` with every code span replaced by the block's answer. The block
      # gets the span and the number of backticks on each side.
      def self.gsub(text : String, limit : Limit = Limit::Text, & : String, Int32 -> String) : String
        return text unless text.includes?('`')
        copied = 0
        result = nil
        each(text, limit) do |start, ticks, finish|
          io = result ||= String::Builder.new(text.bytesize)
          io.write text.to_slice[copied, start - copied]
          io << yield(text.byte_slice(start, finish - start), ticks)
          copied = finish
        end
        return text unless result
        result.write text.to_slice[copied..]
        result.to_s
      end

      # Yields the byte offset, number of backticks and end of each span.
      def self.each(text : String, limit : Limit = Limit::Text, & : Int32, Int32, Int32 ->) : Nil
        bytes = text.to_slice
        spans = new(bytes, limit)
        pos = 0
        while pos < bytes.size
          case bytes.unsafe_fetch(pos)
          when '\\'.ord
            pos += {'\\'.ord, '`'.ord}.includes?(bytes[pos + 1]?) ? 2 : 1
          when '`'.ord
            ticks = spans.run(pos)
            if closer = spans.closer(pos + ticks, ticks)
              yield pos, ticks, closer + ticks
              pos = closer + ticks
            else
              pos += ticks
            end
          else
            pos += 1
          end
        end
      end

      # Number of backticks at `pos`.
      def run(pos : Int32) : Int32
        stop = pos
        while stop < @bytes.size && @bytes.unsafe_fetch(stop) == '`'.ord
          stop += 1
        end
        stop - pos
      end

      # Where the run starts that closes the `ticks` backticks ending at `pos`.
      # `pos` may only grow from one call to the next.
      def closer(pos : Int32, ticks : Int32) : Int32?
        # In an unrestricted span the very next run often closes it. Only
        # index the remaining runs on a mismatch or for bounded searches.
        if @limit.text? && pos > @stop
          return unless first = @bytes.index('`'.ord.to_u8, pos)
          return first if run(first) == ticks
        end
        runs = @last_runs ||= {} of Int32 => Int32
        read_up_to_stop(pos, runs) if pos > @stop
        return if (runs[ticks]? || -1) < pos
        while pos < @stop
          size = run(pos)
          return pos if size == ticks
          pos += Math.max(size, 1)
        end
      end

      # Finds where spans opened at `pos` must end, and the last run of each
      # length before that.
      private def read_up_to_stop(pos : Int32, runs : Hash(Int32, Int32)) : Nil
        runs.clear
        while pos < @bytes.size && !stop?(pos)
          size = run(pos)
          runs[size] = pos if size > 0
          pos += Math.max(size, 1)
        end
        @stop = pos
      end

      private def stop?(pos : Int32) : Bool
        return false if @limit.text? || @bytes.unsafe_fetch(pos) != '\n'.ord
        return true if @limit.line?
        pos += 1
        while {' '.ord, '\t'.ord}.includes?(@bytes[pos]?)
          pos += 1
        end
        case first = @bytes[pos]?
        when nil, '\n'.ord    then true
        when '\r'.ord         then {nil, '\n'.ord}.includes?(@bytes[pos + 1]?)
        when '`'.ord, '~'.ord then @bytes[pos + 1]? == first && @bytes[pos + 2]? == first
        else                       false
        end
      end
    end
  end
end
