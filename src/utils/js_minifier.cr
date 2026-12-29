# JS minification utilities
#
# Provides conservative JS minification that removes comments and
# unnecessary whitespace. Does NOT rename variables or perform
# AST-level optimization.
#
# Operations:
# - Remove single-line comments (// ...) outside strings
# - Remove multi-line comments (/* ... */)
# - Collapse excessive whitespace
# - Remove leading/trailing whitespace on lines

module Hwaro
  module Utils
    module JsMinifier
      extend self

      # Perform conservative JS minification
      def minify(js : String) : String
        # The scanner indexes by char position. `String#[](Int32)` is O(1)
        # only on ascii-only strings — on any non-ASCII string it is
        # O(position), which made this loop O(n²) (measured: 0.2ms ASCII vs
        # 3+ seconds with CJK comments on an ~80KB input). Scan the String
        # directly for the common all-ASCII bundle (no copy), and materialize
        # an Array(Char) for O(1) access otherwise. `scan_source` is generic
        # over both, so neither path pays a union dispatch.
        if js.ascii_only?
          scan_source(js) || js
        else
          scan_source(js.chars) || js
        end
      end

      # Keep the end of the last non-blank line in bytes. On each LF,
      # rewind trailing whitespace (including CR) and leave one newline.
      # A second blank line rewinds to the same offset, so no line array,
      # stripped copies or final join are needed.
      private class LineWriter
        @content_end = 0

        def initialize(@io : String::Builder)
        end

        @[AlwaysInline]
        def <<(char : Char) : self
          write(char)
          self
        end

        # The scanner also needs this classification for slash handling.
        @[AlwaysInline]
        def write(char : Char) : Bool
          if char == '\n'
            trim
            @io << char unless @io.empty?
          elsif char.whitespace?
            @io << char unless @io.empty?
          else
            @io << char
            @content_end = @io.bytesize
            return true
          end
          false
        end

        # Template text, including nested interpolations, bypasses all
        # line cleanup. It can contain significant whitespace and NULs.
        def template(&) : Int32?
          stop = yield @io
          @content_end = @io.bytesize
          stop
        end

        def trim : Nil
          @io.back(@io.bytesize - @content_end)
        end
      end

      # The scanner is specialized for String and Array(Char).
      private def scan_source(chars) : String?
        # Most bundles retain much of their source. Bound the initial
        # reservation for large comments and early ambiguity bailouts.
        String.build({chars.size, 128 * 1024}.min) do |builder|
          io = LineWriter.new(builder)
          i = 0
          len = chars.size
          # The last significant source character before `i` — whitespace
          # and comments skipped — and whether it closed a string, template
          # or regex literal. What precedes a `/` tells a regex literal from
          # a division (see regex_context?); looking back from the slash
          # over spaces alone misread `n\n  / 2`, `8 /* half */ / 2` and
          # `'6' / 2` as a regex, and that "regex" could end inside a later
          # string, which then opened where it closed and stripped its
          # `//` text (`'http://x'`) as a comment.
          last_sig = -1
          after_value = false
          # One entry per open `(`: whether it opens the head of an `if`,
          # `while`, `for` or `with` statement. A `)` closing such a head
          # ends no expression, so a `/` after it starts a regex literal
          # (`if (x) /re/.test(y)`); after any other `)` it is a division.
          parens = [] of Bool
          after_head = false
          possible_of_end = -1
          for_await_end = -1

          while i < len
            c = chars[i]

            # String literals — pass through unchanged
            if c == '"' || c == '\''
              i = scan_quoted(chars, i, len, io)
              last_sig = i - 1
              after_value = true
              after_head = false
              next
            end

            # Track balanced braces, strings and nested templates inside
            # interpolations so comment removal resumes at the right byte.
            if c == '`'
              stop = io.template { |raw| scan_template_literal(chars, i, len, raw) }
              return unless stop
              i = stop
              last_sig = i - 1
              after_value = true
              after_head = false
              next
            end

            # Slash: could be comment (//, /*) or regex literal (/.../)
            if c == '/' && i + 1 < len
              next_c = chars[i + 1]

              if next_c == '/'
                # Single-line comment — skip until the line terminator (a
                # lone CR or U+2028/U+2029 ends it too; stopping only at LF
                # deleted the rest of a CR-only file)
                i += 2
                while i < len && !line_terminator?(chars[i])
                  i += 1
                end
                next
              end

              if next_c == '*'
                # Multi-line comment. Removing it must leave a separator
                # behind: a comment is a token boundary (`return/*x*/g`
                # must not fuse into `returng`), and a comment containing
                # a line terminator counts as one for automatic semicolon
                # insertion (`return /*\n*/ 42` must keep the line break).
                prev_char = i > 0 ? chars[i - 1] : nil
                i += 2
                had_newline = false
                while i + 1 < len
                  if chars[i] == '*' && chars[i + 1] == '/'
                    i += 2
                    break
                  end
                  had_newline = true if line_terminator?(chars[i])
                  i += 1
                end
                if had_newline
                  # Always re-emit the line break: adjacent spaces do not
                  # preserve ASI semantics. LineWriter preserves
                  # the break even when it drops adjacent blank lines.
                  io << '\n'
                else
                  # A single space, and only when both neighbours are
                  # non-whitespace tokens that would otherwise fuse — this
                  # keeps output byte-identical for the common
                  # `a = /* c */ 1` shape where separation already exists.
                  next_char = i < len ? chars[i] : nil
                  if prev_char && next_char && !prev_char.whitespace? && !next_char.whitespace?
                    io << ' '
                  end
                end
                next
              end

              # Closing braces and contextual keywords can each end an
              # expression or precede a regex, depending on the grammar.
              # Keep the bundle byte-for-byte if this scanner can't decide.
              if last_sig >= 0 && !after_value
                return if last_sig == possible_of_end || ambiguous_slash_context?(chars, last_sig)
              end

              # Check if this slash starts a regex literal.
              # A `/` is a regex when preceded by a token that expects an expression:
              # operators, punctuation, or keywords like return/typeof/in/etc.
              if after_head || regex_context?(chars, last_sig, after_value)
                # Regex literal — pass through unchanged
                i = scan_regex(chars, i, len, io)
                last_sig = i - 1
                after_value = true
                after_head = false
                next
              end
            end

            if io.write(c)
              possible_of_end = i + 1 if c == 'o' && possible_for_of?(chars, i, last_sig)
              if c == 'a' && i + 5 <= len && word_at?(chars, i, 5, "await") &&
                 last_sig >= 0 && keyword_before?(chars, last_sig, FOR_KEYWORD)
                for_await_end = i + 4
              end
              after_head = false
              if c == '('
                parens << ((last_sig >= 0 && last_sig == for_await_end) || statement_head?(chars, last_sig))
              elsif c == ')'
                after_head = parens.pop? || false
              end
              last_sig = i
              after_value = false
            end
            i += 1
          end
          io.trim
        end
      end

      # `of` may separate a binding or assignment target from its iterable.
      # The identifier in `x = of / 2` and the member in `x.of / 2` have no
      # binding or assignment target immediately before the word.
      private def possible_for_of?(chars, start : Int32, previous : Int32) : Bool
        return false if previous < 0 || chars[start + 1]? != 'f'
        prev = chars[previous]
        return true if prev == ']' || prev == '}' || prev == ')'
        previous < start - 1 && (prev.alphanumeric? || prev == '_' || prev == '$' || prev.ord >= 0x80)
      end

      FOR_KEYWORD               = Set{"for"}
      CONTEXTUAL_SLASH_KEYWORDS = Set{"await", "yield"}

      private def ambiguous_slash_context?(chars, last : Int32) : Bool
        prev = chars[last]
        prev == '}' || (prev.in?('t', 'd') && keyword_before?(chars, last, CONTEXTUAL_SLASH_KEYWORDS))
      end

      # Determine whether a `/` is likely a regex literal rather than a
      # division operator, from the last significant character before it
      # (`last`, -1 at the start of input) and whether that character closed
      # a string, template or regex literal (`after_value`). A literal, or a
      # token that can end an expression (identifier char, digit, `)`,
      # `]`), means division; otherwise (operator, `(`, `[`, `{`, `,`, `;`,
      # `!`, start of input) it's a regex.
      #
      # A word ending right before the slash is normally an identifier (so
      # division), except for the keywords after which an expression — and so
      # a regex literal — starts: `return /\/*$/.test(u)` must not read the
      # regex body's `/*` as a comment opener, which dropped everything after
      # it (the rest of the file and every later bundle entry). A keyword used
      # as a property name (`obj.return / 2`) is still division.
      #
      # A `)` reads as the end of an expression here; the scanner itself
      # tells a statement head's `)` (`if (x) /re/`) from a call's.
      private def regex_context?(chars, last : Int32, after_value : Bool) : Bool
        return true if last < 0 # start of input
        return false if after_value

        prev = chars[last]
        return false if prev == ')' || prev == ']'
        # A postfix `i++ / 2` ends an expression; `++` can never precede a
        # regex literal (a literal is not incrementable). Read as a regex,
        # the "literal" swallowed a template's opening backtick on the same
        # line and the template body was then stripped as code.
        return false if (prev == '+' || prev == '-') && last > 0 && chars[last - 1] == prev
        if prev.alphanumeric? || prev == '_' || prev == '$'
          return regex_keyword_before?(chars, last)
        end
        # Everything else (operators, punctuation) → regex
        true
      end

      # `of` is a valid identifier outside `for … of`, so `of / 2` must stay
      # a division. `yield` and `await` are too, but only in sloppy code
      # outside a generator / async function, where nobody names a variable
      # after them; inside one (and anywhere in a module) a regex follows
      # them (`yield /a'/`), and reading that as division let the quote in
      # its body open a string that ran on through the file.
      REGEX_PRECEDING_KEYWORDS = Set{
        "return", "typeof", "instanceof", "in", "new", "delete", "void",
        "throw", "case", "do", "else", "yield", "await", "default", "extends",
      }

      # Keywords whose parenthesised head is followed by a statement.
      STATEMENT_HEAD_KEYWORDS = Set{"if", "while", "for", "with"}

      # True when the `(` after chars[last] opens a statement head.
      private def statement_head?(chars, last : Int32) : Bool
        return false if last < 0
        prev = chars[last]
        # The last letters of `if`, `while`, `for`, `with`: most calls
        # (`f(`, `log(`) stop here without walking back over their name.
        return false unless prev == 'f' || prev == 'e' || prev == 'r' || prev == 'h'
        keyword_before?(chars, last, STATEMENT_HEAD_KEYWORDS)
      end

      # True when the identifier-like word ending at chars[last] is one of
      # REGEX_PRECEDING_KEYWORDS and not a member name (`a.return`) or a
      # private class member (`this.#in`, `#new`).
      private def regex_keyword_before?(chars, last : Int32) : Bool
        keyword_before?(chars, last, REGEX_PRECEDING_KEYWORDS)
      end

      # True when the identifier-like word ending at chars[last] is one of
      # `keywords` and not a member name or a private class member. The word
      # is compared in place: this runs for every `(` after an identifier
      # (every call), so building a String per lookup was measurable.
      private def keyword_before?(chars, last : Int32, keywords : Set(String)) : Bool
        start = last
        while start > 0 && (chars[start - 1].alphanumeric? || chars[start - 1] == '_' || chars[start - 1] == '$')
          start -= 1
          return false if last - start >= 10 # longer than any keyword above
        end
        return false if start > 0 && chars[start - 1] == '#'
        size = last - start + 1
        return false unless keywords.any? { |kw| word_at?(chars, start, size, kw) }
        k = start - 1
        while k >= 0 && chars[k].whitespace?
          k -= 1
        end
        !(k >= 0 && chars[k] == '.')
      end

      # True when chars[start, size] spells the ASCII word `kw`.
      private def word_at?(chars, start : Int32, size : Int32, kw : String) : Bool
        return false unless kw.bytesize == size
        size.times do |k|
          return false unless chars[start + k].ord == kw.byte_at(k)
        end
        true
      end

      # Template literals nested in each other's `${...}`. The two scanners
      # below recurse per level, and a stack overflow cannot be rescued.
      MAX_TEMPLATE_DEPTH = 200

      # Scan a template literal beginning at chars[i] == '`'. Appends the whole
      # literal — including every nested `${...}` interpolation — to `lb` and
      # returns the index just past the closing backtick, or nil if an
      # ambiguous slash makes an interpolation boundary unsafe to guess or the
      # nesting is too deep.
      private def scan_template_literal(chars, i : Int32, len : Int32, lb : String::Builder, depth : Int32 = 0) : Int32?
        return if depth > MAX_TEMPLATE_DEPTH
        lb << chars[i] # opening backtick
        i += 1
        while i < len
          c = chars[i]
          if c == '\\' && i + 1 < len
            lb << c << chars[i + 1]
            i += 2
          elsif c == '`'
            lb << c
            return i + 1 # closing backtick
          elsif c == '$' && i + 1 < len && chars[i + 1] == '{'
            lb << '$' << '{'
            return unless stop = scan_interpolation(chars, i + 2, len, lb, depth)
            i = stop
          else
            lb << c
            i += 1
          end
        end
        i
      end

      # Scan the body of a `${ ... }` interpolation; the opening `{` is already
      # emitted and `i` points just past it. Tracks nested braces, string
      # literals, comments, regex literals, and nested template literals so the
      # matching `}` is found correctly. Returns the index just past that `}`.
      # Comments and regex bodies are skipped verbatim because a `}`, backtick,
      # or quote inside them is content, not structure — interpreting it (e.g.
      # treating a comment's backtick as a nested template) misaligns the scan
      # and corrupts the literal's boundary.
      private def scan_interpolation(chars, i : Int32, len : Int32, lb : String::Builder, template_depth : Int32 = 0) : Int32?
        depth = 1
        last_sig = i - 1
        after_value = false
        possible_of_end = -1
        while i < len
          c = chars[i]
          value = false
          if c == '\\' && i + 1 < len
            lb << c << chars[i + 1]
            i += 2
          elsif c == '"' || c == '\''
            i = scan_quoted(chars, i, len, lb)
            value = true
          elsif c == '`'
            return unless stop = scan_template_literal(chars, i, len, lb, template_depth + 1)
            i = stop
            value = true
          elsif c == '/' && i + 1 < len && chars[i + 1] == '/'
            # Line comment (only reachable in a multiline template, where the
            # closing `}` sits on a later line) — copy verbatim to end of line.
            while i < len && !line_terminator?(chars[i])
              lb << chars[i]
              i += 1
            end
            next
          elsif c == '/' && i + 1 < len && chars[i + 1] == '*'
            # Block comment — copy verbatim through the closing `*/`.
            lb << '/' << '*'
            i += 2
            while i < len
              if chars[i] == '*' && i + 1 < len && chars[i + 1] == '/'
                lb << '*' << '/'
                i += 2
                break
              end
              lb << chars[i]
              i += 1
            end
            next
          elsif c == '/'
            # Interpolation doesn't track statement heads. A slash after
            # a closing parenthesis can therefore also start a regex.
            if !after_value && (chars[last_sig] == ')' || last_sig == possible_of_end || ambiguous_slash_context?(chars, last_sig))
              return
            end
            if regex_context?(chars, last_sig, after_value)
              i = scan_regex(chars, i, len, lb)
              value = true
            else
              lb << c
              i += 1
            end
          elsif c == '{'
            depth += 1
            lb << c
            i += 1
          elsif c == '}'
            depth -= 1
            lb << c
            i += 1
            return i if depth == 0
          else
            possible_of_end = i + 1 if c == 'o' && possible_for_of?(chars, i, last_sig)
            lb << c
            i += 1
          end
          unless c.whitespace?
            last_sig = i - 1
            after_value = value
          end
        end
        i
      end

      # ECMAScript LineTerminator: LF, CR, LS, PS.
      private def line_terminator?(c : Char) : Bool
        c == '\n' || c == '\r' || c == '\u2028' || c == '\u2029'
      end

      # Scan a quoted string beginning at chars[i] (a `"` or `'`). Appends it
      # verbatim (honoring backslash escapes) and returns the index just past
      # the closing quote.
      private def scan_quoted(chars, i : Int32, len : Int32, lb) : Int32
        quote = chars[i]
        lb << quote
        i += 1
        while i < len
          c = chars[i]
          lb << c
          if c == '\\' && i + 1 < len
            i += 1
            lb << chars[i]
          elsif c == quote
            return i + 1
          end
          i += 1
        end
        i
      end

      # Scan a regex literal beginning at chars[i] == '/'. Appends it (and its
      # flags) verbatim and returns the index just past the literal. Used by
      # the main loop and inside `${...}` interpolations alike.
      #
      # An unescaped `/` inside a `[...]` character class does not end the
      # literal (`/[^\\/]*\//`): ending it there left the class's tail to the
      # main loop, where the literal's closing `\//` read as a `//` comment and
      # swallowed the rest of the line. A line break always ends the scan — a
      # regex literal cannot contain one — so a misclassified division can
      # never run on past its own line.
      private def scan_regex(chars, i : Int32, len : Int32, lb) : Int32
        lb << chars[i] # opening /
        i += 1
        in_class = false
        while i < len
          c = chars[i]
          break if c == '\n' || c == '\r'
          lb << c
          if c == '\\' && i + 1 < len
            i += 1
            lb << chars[i]
          elsif c == '['
            in_class = true
          elsif c == ']'
            in_class = false
          elsif c == '/' && !in_class
            i += 1
            while i < len && chars[i].ascii_letter?
              lb << chars[i]
              i += 1
            end
            return i
          end
          i += 1
        end
        i
      end
    end
  end
end
