# CSS minification utilities
#
# Provides conservative CSS minification that removes unnecessary
# whitespace and comments while preserving functional correctness.
#
# Operations:
# - Remove CSS comments (/* ... */)
# - Collapse whitespace
# - Remove whitespace around structural characters
# - Strip trailing semicolons before }
# - Preserve url() contents, string literals, hex escape terminators and
#   custom property and CSS function result values that contain brace blocks
#
# Comments, string literals and `url(...)` values are recognised in a
# SINGLE left-to-right scan rather than by three ordered regex passes.
# Ordering separate passes cannot be made correct: a quote inside a
# comment (`/* don't */`) starts a bogus string literal that swallows
# real rules up to the next quote, while a comment marker inside a
# string (`content: "/* x */"`) must not be stripped. Only a scanner
# that consumes whichever construct opens first gets both right.
#
# All whitespace classes below are the five HTML/CSS space characters
# (`[ \t\r\n\f]`) rather than `\s`: Crystal compiles patterns with
# PCRE2's UCP flag, so `\s` would also match U+00A0/U+3000, which are
# not CSS whitespace.

module Hwaro
  module Utils
    module CssMinifier
      extend self

      private SELECTOR_TEST = /(?<![\w-])selector\(/i
      # Bytes the passes after extract_tokens treat as structure.
      private STRUCTURAL_ESCAPES = {'{'.ord.to_u8, '}'.ord.to_u8, ';'.ord.to_u8, ','.ord.to_u8}

      # Perform conservative CSS minification
      def minify(css : String) : String
        preserves = [] of Bytes
        tokens = extract_tokens(css, preserves)
        collapse_rules(tokens, preserves, css.bytesize).strip
      end

      # Single scan that drops comments and protects strings, `url(...)`
      # values and hex escape terminators. Operates on the UTF-8 byte view:
      # every delimiter it looks for is 7-bit ASCII and a UTF-8 continuation
      # byte is always >= 0x80, so a byte scan can never mistake part of a
      # multi-byte character for a delimiter — and it avoids the O(n²) that
      # `String#[](Int32)` random access costs on non-ASCII input.
      private def extract_tokens(css : String, preserves : Array(Bytes)) : String
        bytes = css.to_slice
        n = bytes.size
        url_end = url_end(bytes)
        String.build(css.bytesize) do |io|
          i = 0
          # Last byte written verbatim (0 after a placeholder or at start).
          last = 0_u8
          # True until the current statement's first byte is seen; the
          # statement is an at-rule prelude when that byte is `@`.
          stmt_start = true
          at_rule = false
          # Memo for statement_end_byte: the `{`/`;`/`}` (or 0 at EOF) ending
          # the statement that reaches up to `term_pos`.
          term_pos = -1
          term = 0_u8
          while i < n
            b = bytes[i]
            if stmt_start && ((b == '-'.ord && bytes[i + 1]? == '-'.ord) || lower(b) == 'r'.ord) &&
               (stop = raw_brace_value_end(bytes, i, n, url_end))
              stash(io, preserves, bytes[i, stop - i])
              last = 0_u8
              stmt_start = false
              i = stop
              next
            end
            escaped = false
            case b
            when '\\'.ord
              if stop = hex_escape_space_end(bytes, i, n)
                # CSS consumes one whitespace after a hex escape. A second
                # space can be a descendant combinator, so collapse only
                # the whitespace after the escape. Keep the backslash
                # visible to the prelude's escaped selector check.
                io.write_byte(b)
                stash(io, preserves, bytes[i + 1, stop - i - 1])
                last = bytes[stop - 1]
                stmt_start = false
                i = stop
                next
              end
              # `\'`, `\"`, `\/*`, `\{` outside a string are escaped
              # identifier characters (Tailwind `before:content-['']`), never
              # a string/comment opener or a statement boundary.
              #
              # An escaped `{`, `}`, `;` or `,` is stashed, so the later
              # passes, which split on those bytes, cannot read it as
              # structure: `.a\, .b` lost its descendant combinator to the
              # whitespace pass (`.a\,.b`), and `.a\;` ended a "declaration"
              # whose colon was then tightened (`.card :hover` became the
              # different selector `.card:hover`).
              # An escaped space or tab is also part of the identifier.
              if i + 1 < n && (STRUCTURAL_ESCAPES.includes?(bytes[i + 1]) || bytes[i + 1].in?(' '.ord, '\t'.ord))
                io.write_byte(b)
                stash(io, preserves, bytes[i + 1, 1])
                last = bytes[i + 1]
                stmt_start = false
                i += 2
                next
              end
              if i + 1 < n
                io.write_byte(b)
                i += 1
                b = bytes[i]
                escaped = true
              end
            when '/'.ord
              if i + 1 < n && bytes[i + 1] == '*'.ord
                # A comment separates tokens. A space can keep successive
                # declaration values apart, as in `1px/**/2px`. Keep an
                # empty comment where whitespace also changes the grammar
                # or removing the comment would create a function token.
                i = skip_comment(bytes, i, n)
                if ident_byte?(last) && i < n && (ident_byte?(bytes[i]) || bytes[i] == '('.ord)
                  if at_rule || bytes[i] == '('.ord
                    io << "/**/"
                  else
                    if i > term_pos
                      term_pos, term = statement_end(bytes, i, n)
                    end
                    if term == '{'.ord
                      io << "/**/"
                    else
                      io.write_byte(' '.ord.to_u8)
                      last = ' '.ord.to_u8
                    end
                  end
                end
                next
              end
            when '"'.ord, '\''.ord
              if (stop = scan_string_end(bytes, i, n)) >= 0
                stash(io, preserves, bytes[i, stop - i])
                last = 0_u8
                stmt_start = false
                i = stop
                next
              end
              # Unterminated literal: emit verbatim, like the old regex pass.
            when 'u'.ord, 'U'.ord
              if url = scan_url(bytes, i, url_end)
                stash(io, preserves, url.compact(bytes, i))
                i = url.stop
                last = 0_u8
                stmt_start = false
                next
              end
            end
            if b == 0
              stash(io, preserves, bytes[i, 1])
            else
              io.write_byte(b)
            end
            last = b
            if !escaped && (b == '{'.ord || b == '}'.ord || b == ';'.ord)
              stmt_start = true
              at_rule = false
            elsif stmt_start && !space_byte?(b)
              stmt_start = false
              at_rule = !escaped && b == '@'.ord
            end
            i += 1
          end
        end
      end

      MAX_RAW_NESTING = 100

      # Brace blocks in custom properties and CSS function result
      # descriptors keep their internal whitespace and semicolons.
      private def raw_brace_value_end(bytes : Bytes, start : Int32, n : Int32, url_end : Int32) : Int32?
        custom = bytes[start] == '-'.ord
        i = custom ? start + 2 : start
        name_start = i
        while i < n
          byte = bytes[i]
          if ident_byte?(byte)
            i += 1
          elsif byte == '\\'.ord
            i = hex_escape_space_end(bytes, i, n) || i + 2
          else
            break
          end
        end
        if custom
          return if i == name_start
        else
          size = i - name_start
          return unless size == 6 && String.new(bytes[start, size]).compare("result", case_insensitive: true) == 0
        end
        while i < n && space_byte?(bytes[i])
          i += 1
        end
        return unless bytes[i]? == ':'.ord && (first = bytes[i + 1]?)
        # A pseudo-class can appear after the colon in a type selector
        # such as `--theme:hover` or `result:hover`. A space or an opening
        # brace identifies the raw declaration emitted by Sass.
        return unless space_byte?(first) || first == '{'.ord

        i += 1
        closing = [] of UInt8
        has_brace = false
        while i < n
          byte = bytes[i]
          case byte
          when '\\'.ord
            i += 2
            next
          when '"'.ord, '\''.ord
            i = scan_string_end(bytes, i, n)
            return if i < 0
            next
          when '/'.ord
            if bytes[i + 1]? == '*'.ord
              i = skip_comment(bytes, i, n)
              next
            end
          when 'u'.ord, 'U'.ord
            if url = scan_url(bytes, i, url_end)
              i = url.stop
              next
            end
          when '('.ord
            closing << ')'.ord.to_u8
          when '['.ord
            closing << ']'.ord.to_u8
          when '{'.ord
            has_brace = true
            closing << '}'.ord.to_u8
          when ';'.ord
            return has_brace ? i : nil if closing.empty?
          when '}'.ord, ')'.ord, ']'.ord
            return has_brace ? i : nil if byte == '}'.ord && closing.empty?
            return unless closing.pop? == byte
          end
          # Unclosed, every `--a:{` in a run of them would be read to the end.
          return if closing.size > MAX_RAW_NESTING
          i += 1
        end
        n if has_brace && closing.empty?
      end

      # A hex escape consumes up to six digits and one CSS whitespace. CSS
      # treats CRLF as a single newline, so preserve both bytes together.
      private def hex_escape_space_end(bytes : Bytes, start : Int32, n : Int32) : Int32?
        i = start + 1
        while i < n && i - start <= 6 && bytes[i].unsafe_chr.hex?
          i += 1
        end
        return if i == start + 1 || i == n || !space_byte?(bytes[i])
        i += 1 if bytes[i] == '\r'.ord && bytes[i + 1]? == '\n'.ord
        i + 1
      end

      # The index of the `{`, `;` or `}` that ends the statement containing
      # `start`, and that byte — `{n, 0}` when none does. Strings and
      # comments are skipped, so a brace inside either does not count. A `{`
      # means the statement is a selector (or an at-rule prelude); `;`/`}`
      # a declaration.
      private def statement_end(bytes : Bytes, start : Int32, n : Int32) : {Int32, UInt8}
        i = start
        while i < n
          b = bytes[i]
          case b
          when '{'.ord, ';'.ord, '}'.ord
            return {i, b}
          when '\\'.ord
            i += 2
            next
          when '/'.ord
            if i + 1 < n && bytes[i + 1] == '*'.ord
              i = skip_comment(bytes, i, n)
              next
            end
          when '"'.ord, '\''.ord
            stop = scan_string_end(bytes, i, n)
            return {n, 0_u8} if stop < 0
            i = stop
            next
          end
          i += 1
        end
        {n, 0_u8}
      end

      # Runs never reorder or remove tokens. A single NUL per token is
      # enough to restore the original slices in order. Stash literal NULs
      # too, including ones following a backslash, so none can alias a token.
      private def stash(io : IO, preserves : Array(Bytes), text : Bytes) : Nil
        preserves << text
        io.write_byte(0_u8)
      end

      # Index just past the closing `*/`, or `n` when the comment is
      # unterminated. `start` points at the opening `/`.
      private def skip_comment(bytes : Bytes, start : Int32, n : Int32) : Int32
        i = start + 2
        while i + 1 < n
          return i + 2 if bytes[i] == '*'.ord && bytes[i + 1] == '/'.ord
          i += 1
        end
        n
      end

      # Index just past the closing quote of the literal starting at
      # `start`, or -1 when unterminated.
      private def scan_string_end(bytes : Bytes, start : Int32, n : Int32) : Int32
        quote = bytes[start]
        i = start + 1
        while i < n
          b = bytes[i]
          if b == '\\'.ord
            i += 2
            next
          end
          return i + 1 if b == quote
          i += 1
        end
        -1
      end

      record UrlToken, stop : Int32, quote : UInt8, value : String

      # Where the last url() can end. Passed as `n` below, it keeps each
      # unclosed `url(` from being read to the end of the stylesheet.
      def url_end(bytes : Bytes) : Int32
        (bytes.rindex(')'.ord.to_u8) || -1) + 1
      end

      # Read a standalone url() for minification or bundle URL rebasing.
      # Keep the raw escapes and the quoting context for the caller.
      def read_url(bytes : Bytes, start : Int32, n : Int32) : UrlToken?
        return unless url = scan_url(bytes, start, n)
        UrlToken.new(url.stop, url.quote, String.new(url.value))
      end

      # Minification can borrow the entire token when there is no
      # padding. Only URL rebasing needs the inner value as a String.
      private record UrlSpan, stop : Int32, quote : UInt8, value : Bytes do
        def compact(bytes : Bytes, start : Int32) : Bytes
          length = 5 + value.size + (quote == 0 ? 0 : 2)
          return bytes[start, length] if length == stop - start
          String.build(length) do |io|
            io.write(bytes[start, 4])
            io.write_byte(quote) unless quote == 0
            io.write(value)
            io.write_byte(quote) unless quote == 0
            io << ')'
          end.to_slice
        end
      end

      private def scan_url(bytes : Bytes, start : Int32, n : Int32) : UrlSpan?
        return unless start + 4 <= n
        return unless lower(bytes[start]) == 'u'.ord &&
                      lower(bytes[start + 1]) == 'r'.ord &&
                      lower(bytes[start + 2]) == 'l'.ord &&
                      bytes[start + 3] == '('.ord
        return if start > 0 && ident_byte?(bytes[start - 1])

        i = start + 4
        while i < n && space_byte?(bytes[i])
          i += 1
        end

        quote = 0_u8
        if i < n && (bytes[i] == '"'.ord || bytes[i] == '\''.ord)
          stop = scan_string_end(bytes, i, n)
          return if stop < 0
          quote = bytes[i]
          inner = bytes[i + 1, stop - i - 2]
          i = stop
        else
          j = i
          content_end = i
          while j < n && bytes[j] != ')'.ord
            if bytes[j] == '\\'.ord && j + 1 < n
              # An escape may include the closing parenthesis or whitespace.
              j = hex_escape_space_end(bytes, j, n) || j + 2
              content_end = j
              next
            elsif !space_byte?(bytes[j])
              content_end = j + 1
            end
            j += 1
          end
          return if j >= n
          inner = bytes[i, content_end - i]
          i = j
        end

        while i < n && space_byte?(bytes[i])
          i += 1
        end
        return unless i < n && bytes[i] == ')'.ord
        return if inner.empty?
        UrlSpan.new(i + 1, quote, inner)
      end

      private def lower(b : UInt8) : Int32
        (b | 0x20).to_i
      end

      private def space_byte?(b : UInt8) : Bool
        b == ' '.ord || b == '\t'.ord || b == '\r'.ord || b == '\n'.ord || b == '\f'.ord
      end

      private def ident_byte?(b : UInt8) : Bool
        (b >= 'a'.ord && b <= 'z'.ord) || (b >= 'A'.ord && b <= 'Z'.ord) ||
          (b >= '0'.ord && b <= '9'.ord) || b == '-'.ord || b == '_'.ord || b >= 0x80
      end

      # Collapse whitespace around `:` — but only where a `:` separates a
      # property from its value, never where it introduces a pseudo-class.
      #
      # The stylesheet is split into runs delimited by `{`, `}` and `;`,
      # and each run is classified by its terminator and brace depth:
      #
      #   * terminated by `{`  → a prelude (selector or at-rule condition)
      #   * `;`/`}` at depth 0 → a top-level at-rule statement (`@import …;`)
      #   * `;`/`}` deeper     → a declaration
      #
      # Only declarations get their colons tightened. Preludes keep theirs,
      # so the descendant combinator in `.card :hover` survives; the sole
      # exception is an at-rule prelude, where a colon inside parentheses is
      # a media/supports feature test (`@media (max-width: 600px)`).
      #
      # A depth-blind regex over `\{([^}]*)\}` cannot make this distinction:
      # inside `@media screen{.card :hover{…}}` the first `{`…`}` span
      # reaches into the *nested* selector, and `.card :hover` was being
      # rewritten to the (differently-matching) compound `.card:hover`.
      private def collapse_rules(css : String, preserves : Array(Bytes), capacity : Int32) : String
        bytes = css.to_slice
        String.build(capacity) do |io|
          depth = start = 0
          semicolon = -1
          bytes.each_with_index do |b, i|
            next unless b.in?('{'.ord, '}'.ord, ';'.ord)
            write_run(io, bytes[start, i - start], preserves, declaration: depth > 0 && b != '{'.ord)
            if b == '{'.ord
              depth += 1
            elsif b == '}'.ord
              depth -= 1 if depth > 0
              # Only drop a structural semicolon, never one from a
              # restored escape or string.
              io.back(1) if semicolon == io.bytesize
            end
            io.write_byte(b)
            semicolon = b == ';'.ord ? io.bytesize : -1
            start = i + 1
          end
          write_run(io, bytes[start..], preserves, declaration: false)
        end
      end

      # Runs already end at a structural delimiter. Hold whitespace until
      # the next byte so neither edge, nor either side of a comma or a
      # declaration colon, needs a second pass.
      private def write_run(io : String::Builder, run : Bytes, preserves : Array(Bytes), *, declaration : Bool) : Nil
        first = 0
        while first < run.size && space_byte?(run[first])
          first += 1
        end
        return if first == run.size
        run = run[first..]
        # As in the original parenthesised feature test, only tighten
        # from an opening parenthesis through the next closing one.
        last_close = -1
        if !declaration && run[0] == '@'.ord && run.includes?(':'.ord.to_u8) && feature_tests?(String.new(run))
          last_close = run.rindex(')'.ord.to_u8) || -1
        end
        feature = false

        space = false
        tight = true
        last = 0_u8
        run.each_with_index do |b, i|
          if space_byte?(b)
            space = !tight
            next
          end
          if i <= last_close
            feature = true if b == '('.ord
            feature = false if b == ')'.ord
          end
          tight = b == ','.ord || ((declaration || feature) && b == ':'.ord)
          io.write_byte(' '.ord.to_u8) if space && !tight
          if b == 0
            io.write(preserves.shift)
          else
            io.write_byte(b)
          end
          last = b
          space = false
        end

        # Empty custom properties need a space for older engines and Sass.
        if declaration && last == ':'.ord && run[0] == '-'.ord && run[1]? == '-'.ord
          io.write_byte(' '.ord.to_u8)
        end
      end

      # Selector / at-rule condition: only an at-rule's parenthesised
      # feature tests get their colons tightened.
      private def feature_tests?(run : String) : Bool
        # `@scope (.card :hover)` and `@supports selector(.card :hover)`
        # use parentheses for selectors, where a space can be a combinator.
        return false if run[1, 5].compare("scope", case_insensitive: true) == 0
        # Either name can contain CSS escapes, e.g. `s\65 lector(…)`.
        return false if run.includes?('\\')
        !run.matches?(SELECTOR_TEST)
      end
    end
  end
end
