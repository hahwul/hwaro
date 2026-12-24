# SassScript expression layer: lexer, Pratt parser, and evaluator.
#
# Expressions are parsed from the same `TextTemplate`s the statement
# parser already produces, so one machinery serves both worlds:
#
# - Lenient contexts (declaration/variable values, mixin arguments,
#   interpolation) call `Expr.parse` and only *use* the result when the
#   tree actually computes something (`Expr.computes?`) — otherwise the
#   legacy verbatim-text path runs and existing output stays
#   byte-identical. Parse or evaluation failures also fall back.
# - Strict contexts (@if/@while conditions, @each/@for headers, @return,
#   @use ... with) parse with `Expr.parse!` and surface every failure as
#   a located SyntaxError.
#
# `/` follows the classic Sass division rule (dart-sass 1.x semantics):
# it divides when either operand is "computed" (a variable, a known
# function call, parenthesized) or when the slash itself sits in a
# computing context (an operand of other arithmetic, a Sass function
# argument, a variable declaration, interpolation, control flow).
# Otherwise the operands render joined by a literal `/`, which is what
# keeps CSS shorthands like `font: 12px/1.5` and `grid-area: 1 / 2` safe.
#
# CSS-owned spans such as `url(...)` and `calc(...)` lex as raw tokens.
# Calculations can still fold or resolve a Sass call inside the span.

require "./ast"
require "./value"

module Hwaro
  module Assets
    module Sass
      module Expr
        # ---------------------------------------------------------------
        # Expression AST
        # ---------------------------------------------------------------

        abstract class Node
        end

        class Lit < Node
          getter value : Value

          def initialize(@value : Value)
          end
        end

        class VarE < Node
          getter name : String
          getter ns : String?

          def initialize(@name, @ns)
          end
        end

        class InterpE < Node
          getter template : Ast::TextTemplate

          def initialize(@template)
          end
        end

        # Quoted string; parts are raw text runs and interpolation
        # templates.
        class StrE < Node
          getter parts : Array(String | Ast::TextTemplate)
          getter quote : Char

          def initialize(@parts, @quote)
          end
        end

        # Adjacent atoms with no whitespace between them (`10px#{$u}`,
        # `-#{$a}x`). Evaluates to the concatenated text.
        class ConcatE < Node
          getter parts : Array(Node)

          def initialize(@parts)
          end
        end

        class ListE < Node
          getter items : Array(Node)
          getter sep : ListV::Sep
          getter bracketed : Bool

          def initialize(@items, @sep, @bracketed = false)
          end
        end

        # Key/value expression pair (a record — tuples of abstract class
        # elements crash Crystal's codegen).
        record MapPair, key : Node, value : Node

        class MapE < Node
          getter pairs : Array(MapPair)

          def initialize(@pairs)
          end
        end

        record KwargE, name : String, value : Node

        class ParenE < Node
          getter inner : Node

          def initialize(@inner)
          end
        end

        class Unary < Node
          getter op : Symbol # :minus, :plus, :not
          getter operand : Node

          def initialize(@op, @operand)
          end
        end

        class Binary < Node
          getter op : Symbol # :or, :and, :eq, :neq, :lt, :gt, :le, :ge, :plus, :minus, :times, :div, :mod
          getter left : Node
          getter right : Node

          def initialize(@op, @left, @right)
          end
        end

        class CallE < Node
          getter ns : String?
          getter name : String
          getter args : Array(Node)
          getter kwargs : Array(KwargE)
          getter spread : Node?

          def initialize(@ns, @name, @args, @kwargs, @spread)
          end
        end

        # A CSS-owned function span (`calc(...)`, `env(...)`, `url(...)`)
        # whose argument text is interrupted by interpolation or `$var`
        # pieces: `calc(#{$a} + 2px)`, `env(--#{$prefix}x)`. The span is
        # normally resolved by splicing dynamic pieces into the verbatim
        # span. Keeping the original pieces lets `calc()` evaluate a Sass
        # call with typed arguments.
        class RawSpanE < Node
          getter parts : Array(Ast::Piece)

          def initialize(@parts)
          end
        end

        # `&` as a SassScript value: the parent selector as a comma list,
        # or null at the root (dart-sass semantics). What makes the
        # `#{if(&, "&", "")}` mixin idiom work.
        class AmpE < Node
        end

        # ---------------------------------------------------------------
        # Tokens
        # ---------------------------------------------------------------

        # :nodoc:
        enum TokKind
          Number
          Ident     # includes and/or/not/true/false/null (parser decides)
          QualIdent # ns.name (only meaningful before a call paren)
          Str
          Var
          Interp
          Raw     # hex colors, u+ranges, url(...)/calc(...) spans
          RawSpan # url(...)/calc(...) span with interpolation/$var pieces
          Amp     # `&` parent-selector reference
          LParen
          RParen
          LBracket
          RBracket
          Comma
          Colon
          Slash
          Plus
          Minus
          Star
          Percent
          EqEq
          NotEq
          Lt
          Gt
          Le
          Ge
          Ellipsis
        end

        # :nodoc:
        class Tok
          getter kind : TokKind
          getter text : String
          getter space_before : Bool
          # Number payload
          getter num_value : Float64
          getter num_unit : String
          # Var payload
          getter ns : String?
          # Str payload
          getter str_parts : Array(String | Ast::TextTemplate)?
          getter span_parts : Array(Ast::Piece)?
          getter quote : Char
          # Interp payload
          getter template : Ast::TextTemplate?

          def initialize(@kind, @text, @space_before,
                         @num_value = 0.0, @num_unit = "", @ns = nil,
                         @str_parts = nil, @span_parts = nil, @quote = '"', @template = nil)
          end
        end

        class ParseFailure < Exception
        end

        # A ParseFailure raised specifically by the MAX_DEPTH guard.
        #
        # Distinguished from an ordinary unparsable expression because the two
        # deserve different handling in lenient contexts: an unparsable value
        # falls back to verbatim text on purpose (that fallback is what keeps
        # hwaro's Sass output byte-compatible), whereas hitting the depth cap
        # means the declaration ships literally — `a{width:((((…}` — which is
        # not valid CSS. The build must not do that silently just because it no
        # longer crashes.
        class DepthExceeded < ParseFailure
        end

        # ---------------------------------------------------------------
        # Lexer: TextTemplate pieces -> token list
        # ---------------------------------------------------------------

        # Function names whose parenthesized span belongs to CSS unless
        # a user function with the same name is in scope. `var()` is
        # deliberately NOT here: dart-sass parses its fallback argument as
        # SassScript (`var(--x, escape-svg($d))` must call the function),
        # and the computes? gate still passes plain `var(--x, 10px)`
        # through verbatim.
        SHADOWABLE_SPAN_FNS = %w[env attr counter counters format local calc]
        RAW_SPAN_FNS        = SHADOWABLE_SPAN_FNS + %w[url expression]

        # :nodoc:
        class Lexer
          def initialize(template : Ast::TextTemplate, @host : Host? = nil, @parse_calc : Bool = false)
            @pieces = template.pieces
            @piece_i = 0
            @char_i = 0
            @chars = nil.as(Array(Char)?)
            @toks = [] of Tok
            @space = false
            load_piece
          end

          def lex : Array(Tok)
            loop do
              piece = current_piece
              break unless piece
              case piece
              in String
                lex_string_piece
              in Ast::VarRef
                push(Tok.new(TokKind::Var, piece.name, @space, ns: piece.namespace))
                next_piece
              in Ast::Interp
                push(Tok.new(TokKind::Interp, "", @space, template: piece.inner))
                next_piece
              end
            end
            @toks
          end

          private def current_piece
            @piece_i < @pieces.size ? @pieces[@piece_i] : nil
          end

          private def next_piece
            @piece_i += 1
            @char_i = 0
            load_piece
          end

          # Indexing a String that is not ASCII walks it from the start.
          private def load_piece : Nil
            piece = current_piece
            @chars = piece.is_a?(String) && !piece.ascii_only? ? piece.chars : nil
          end

          private def push(tok : Tok)
            @toks << tok
            @space = false
          end

          private def text : String
            @pieces[@piece_i].as(String)
          end

          private def text_size : Int32
            @chars.try(&.size) || text.bytesize
          end

          private def peek(offset = 0) : Char?
            idx = @char_i + offset
            if chars = @chars
              idx < chars.size ? chars[idx] : nil
            else
              t = text
              idx < t.bytesize ? t.byte_at(idx).unsafe_chr : nil
            end
          end

          private def advance : Char
            c = peek || raise IndexError.new
            @char_i += 1
            c
          end

          private def eop? : Bool
            @char_i >= text_size
          end

          # The text from `start` up to `stop`.
          private def text_slice(start : Int32, stop : Int32 = @char_i) : String
            if chars = @chars
              String.build { |io| start.upto(stop - 1) { |i| io << chars[i] } }
            else
              text.byte_slice(start, stop - start)
            end
          end

          private def fail : NoReturn
            raise ParseFailure.new("unlexable")
          end

          private def lex_string_piece : Nil
            while c = peek
              if c.ascii_whitespace?
                advance
                @space = true
              elsif c.ascii_number? || (c == '.' && peek(1).try(&.ascii_number?))
                lex_number
              elsif c == '"' || c == '\''
                lex_quoted(c)
              elsif c == '#'
                lex_hash
              elsif ident_start?(c)
                lex_ident
              else
                lex_operator(c)
              end
            end
            # Whitespace does not exist at piece boundaries: `10#{$u}` is
            # adjacent, `10 #{$u}` had its space inside the string piece.
            next_piece
          end

          private def ident_start?(c : Char) : Bool
            return true if c.ascii_letter? || c == '_' || c.ord > 0x7F
            return escape_at?(0) if c == '\\'
            return false unless c == '-'
            n = peek(1)
            !n.nil? && (n.ascii_letter? || n == '_' || n == '-' || n.ord > 0x7F || (n == '\\' && escape_at?(1)))
          end

          # True when the backslash at `offset` starts a CSS escape (`\30`,
          # `\f101`, `\:`), which belongs to an identifier: Font Awesome's
          # `$fa-var-0: \30;` icon map. A backslash before a newline or the
          # end of the text is not one.
          private def escape_at?(offset : Int32) : Bool
            n = peek(offset + 1)
            !n.nil? && n != '\n' && n != '\r' && n != '\f'
          end

          private def lex_number : Nil
            start = @char_i
            while (c = peek) && c.ascii_number?
              advance
            end
            if peek == '.' && peek(1).try(&.ascii_number?)
              advance
              while (c = peek) && c.ascii_number?
                advance
              end
            end
            # Scientific notation (2e3, 1.5e-2).
            if (c = peek) && (c == 'e' || c == 'E')
              off = (peek(1) == '+' || peek(1) == '-') ? 2 : 1
              if peek(off).try(&.ascii_number?)
                advance
                advance if peek == '+' || peek == '-'
                while (c2 = peek) && c2.ascii_number?
                  advance
                end
              end
            end
            num_end = @char_i
            # Unit: letters only (px, em, dvh, ...) or a single %. `-`
            # after a number is an operator or sign, never a unit char.
            if peek == '%'
              advance
            else
              while (c = peek) && (c.ascii_letter? || c.ord > 0x7F)
                advance
              end
            end
            lexeme = text_slice(start)
            unit = text_slice(num_end)
            value = text_slice(start, num_end).to_f64? || fail
            push(Tok.new(TokKind::Number, lexeme, @space, num_value: value, num_unit: unit))
          end

          # Quoted string; may span pieces when interpolation splits it.
          private def lex_quoted(quote : Char) : Nil
            space = @space
            advance # opening quote
            parts = [] of String | Ast::TextTemplate
            buf = String::Builder.new
            loop do
              if eop?
                # The string continues past this piece: one or more Interp
                # pieces follow (`"--#{$a}#{$b}rest"`), then a String piece
                # with the rest.
                parts << buf.to_s
                buf = String::Builder.new
                loop do
                  next_piece
                  nxt = current_piece
                  fail unless nxt
                  case nxt
                  in String
                    break
                  in Ast::Interp
                    parts << nxt.inner
                  in Ast::VarRef
                    fail # `$var` is literal inside strings; never a piece here
                  end
                end
                next
              end
              c = advance
              if c == '\\'
                buf << c
                buf << advance unless eop?
              elsif c == quote
                break
              else
                buf << c
              end
            end
            tail = buf.to_s
            parts << tail if !tail.empty? || parts.empty?
            @toks << Tok.new(TokKind::Str, "", space, str_parts: parts, quote: quote)
            @space = false
          end

          # `#hex` colors pass through as raw tokens; anything else after
          # `#` is unlexable (`#{` never appears inside String pieces).
          private def lex_hash : Nil
            start = @char_i
            advance # '#'
            fail unless peek.try(&.ascii_alphanumeric?)
            while peek.try(&.ascii_alphanumeric?)
              advance
            end
            push(Tok.new(TokKind::Raw, text_slice(start), @space))
          end

          private def lex_ident : Nil
            start = @char_i
            while (c = peek) && (Scanner.ident_char?(c) || (c == '\\' && escape_at?(0)))
              advance
              advance if c == '\\' # the escaped character
            end
            name = text_slice(start)

            # `U+0025-00FF` unicode-range tokens.
            if (name == "u" || name == "U") && peek == '+' && (n = peek(1)) &&
               (n.ascii_alphanumeric? || n == '?')
              advance # '+'
              while (c = peek) && (c.ascii_alphanumeric? || c == '?' || c == '-')
                advance
              end
              push(Tok.new(TokKind::Raw, text_slice(start), @space))
              return
            end

            # CSS-owned spans: consume the balanced parens verbatim.
            if peek == '(' && raw_span_fn?(name)
              lex_raw_span(start)
              return
            end

            # `ns.name` qualified identifier (function calls).
            if peek == '.' && (n = peek(1)) && (n.ascii_letter? || n == '_' || n.ord > 0x7F)
              advance # '.'
              while Scanner.ident_char?(peek)
                advance
              end
              push(Tok.new(TokKind::QualIdent, text_slice(start), @space))
              return
            end

            push(Tok.new(TokKind::Ident, name, @space))
          end

          private def raw_span_fn?(name : String) : Bool
            down = name.downcase
            return false if @parse_calc && down == "calc"
            return false if (host = @host) && SHADOWABLE_SPAN_FNS.includes?(down) && host.expr_scoped_fn?(name)
            # `calc` and its vendor spellings (`-webkit-calc`), as dart-sass
            # strips the prefix. Not any name ending in "calc": Foundation's
            # own `rem-calc()` / `unitless-calc()` are Sass functions, and a
            # verbatim span shipped `rem-calc(0, $base: 16px)` as text.
            RAW_SPAN_FNS.includes?(down) || down.matches?(/\A-[a-z0-9]+-calc\z/)
          end

          # Balanced-paren verbatim span starting at `start` (cursor on
          # the opening paren). Interpolation or `$var` pieces inside the
          # span (`calc(#{$a} + 2px)`, `var(--#{$p}x)`) split the String
          # piece; the span then continues across those pieces and lexes
          # as a RawSpan token whose dynamic parts resolve at eval time.
          private def lex_raw_span(start : Int32) : Nil
            space = @space
            parts = [] of Ast::Piece
            buf = String::Builder.new
            buf << text_slice(start) # function name (cursor on '(')
            depth = 0
            done = false
            until done
              if eop?
                # The span continues in the next piece(s): flush the text
                # run and absorb dynamic pieces until text resumes.
                flushed = buf.to_s
                parts << flushed unless flushed.empty?
                buf = String::Builder.new
                loop do
                  next_piece
                  piece = current_piece
                  fail unless piece # unterminated span at template end
                  case piece
                  in String
                    break
                  in Ast::Interp, Ast::VarRef
                    parts << piece
                  end
                end
                next
              end
              c = advance
              buf << c
              case c
              when '"', '\''
                quote = c
                loop do
                  fail if eop? # interpolation inside a quoted span string
                  sc = advance
                  buf << sc
                  if sc == '\\'
                    buf << advance unless eop?
                  elsif sc == quote
                    break
                  end
                end
              when '('
                depth += 1
              when ')'
                depth -= 1
                done = true if depth == 0
              end
            end
            tail = buf.to_s
            parts << tail unless tail.empty?
            if parts.size == 1 && (only = parts[0]).is_a?(String)
              @toks << Tok.new(TokKind::Raw, only, space)
            else
              @toks << Tok.new(TokKind::RawSpan, "", space, span_parts: parts)
            end
            @space = false
          end

          private def lex_operator(c : Char) : Nil
            case c
            when '('
              advance
              push(Tok.new(TokKind::LParen, "(", @space))
            when ')'
              advance
              push(Tok.new(TokKind::RParen, ")", @space))
            when '['
              advance
              push(Tok.new(TokKind::LBracket, "[", @space))
            when ']'
              advance
              push(Tok.new(TokKind::RBracket, "]", @space))
            when ','
              advance
              push(Tok.new(TokKind::Comma, ",", @space))
            when ':'
              advance
              push(Tok.new(TokKind::Colon, ":", @space))
            when '/'
              advance
              push(Tok.new(TokKind::Slash, "/", @space))
            when '+'
              advance
              push(Tok.new(TokKind::Plus, "+", @space))
            when '-'
              lex_minus
            when '*'
              advance
              push(Tok.new(TokKind::Star, "*", @space))
            when '%'
              advance
              push(Tok.new(TokKind::Percent, "%", @space))
            when '&'
              advance
              push(Tok.new(TokKind::Amp, "&", @space))
            when '='
              advance
              fail unless peek == '='
              advance
              push(Tok.new(TokKind::EqEq, "==", @space))
            when '!'
              advance
              if peek == '='
                advance
                push(Tok.new(TokKind::NotEq, "!=", @space))
              else
                # `!important` as a SassScript value (dart-sass
                # ImportantExpression) — the utilities-API idiom
                # `$value if($enable-important, !important, null)`.
                # (A trailing `!important` flag never reaches this lexer;
                # the statement parser strips it first.)
                off = 0
                while peek(off).try(&.ascii_whitespace?)
                  off += 1
                end
                fail unless word_at?(off, "important")
                (off + 9).times { advance }
                push(Tok.new(TokKind::Ident, "!important", @space))
              end
            when '<'
              advance
              if peek == '='
                advance
                push(Tok.new(TokKind::Le, "<=", @space))
              else
                push(Tok.new(TokKind::Lt, "<", @space))
              end
            when '>'
              advance
              if peek == '='
                advance
                push(Tok.new(TokKind::Ge, ">=", @space))
              else
                push(Tok.new(TokKind::Gt, ">", @space))
              end
            when '.'
              if peek(1) == '.' && peek(2) == '.'
                advance
                advance
                advance
                push(Tok.new(TokKind::Ellipsis, "...", @space))
              else
                fail
              end
            else
              fail
            end
          end

          # `-` disambiguation: a sign when it starts a number and the
          # previous token can't end an operand (`(-5px`, `, -5px`); a
          # minus operator when a number follows an operand directly
          # (`10px-5px`). `-ident` always lexes as an identifier.
          private def lex_minus : Nil
            n = peek(1)
            if n && (n.ascii_number? || (n == '.' && peek(2).try(&.ascii_number?)))
              if prev_operand? && !@space
                advance
                push(Tok.new(TokKind::Minus, "-", false))
              else
                start = @char_i
                advance
                lex_number_after_sign(start)
              end
            elsif n && (n.ascii_letter? || n == '_' || n == '-' || n.ord > 0x7F)
              lex_ident
            else
              advance
              push(Tok.new(TokKind::Minus, "-", @space))
            end
          end

          private def lex_number_after_sign(start : Int32) : Nil
            space = @space
            lex_number
            last = @toks.pop
            lexeme = text_slice(start)
            @toks << Tok.new(TokKind::Number, lexeme, space,
              num_value: -last.num_value, num_unit: last.num_unit)
            @space = false
          end

          # Case-insensitive keyword match at `offset` chars ahead, ending
          # at a non-ident boundary.
          private def word_at?(offset : Int32, word : String) : Bool
            word.each_char_with_index do |wc, i|
              c = peek(offset + i)
              return false unless c && c.downcase == wc
            end
            !Scanner.ident_char?(peek(offset + word.size))
          end

          private def prev_operand? : Bool
            last = @toks.last?
            return false unless last
            case last.kind
            when TokKind::Number, TokKind::Ident, TokKind::Str, TokKind::Var,
                 TokKind::Interp, TokKind::Raw, TokKind::RawSpan, TokKind::Amp,
                 TokKind::RParen, TokKind::RBracket
              true
            else
              false
            end
          end
        end

        # ---------------------------------------------------------------
        # Parser (precedence climbing)
        # ---------------------------------------------------------------

        # Grammar, loosest first:
        #   comma-list > space-list > or > and >
        #   equality > relational > additive > multiplicative (*, /, %) >
        #   unary (-, +, not) > concat/primary
        # `/` parses at multiplicative precedence (dart-sass): whether it
        # divides or renders as a literal slash is decided at eval time.
        # :nodoc:
        class Parser
          # Cap on expression nesting depth. This is a recursive-descent
          # parser, so every level of `(`, `[`, call argument or unary
          # operator in the source maps 1:1 onto native stack frames — a
          # stylesheet with a few thousand nested parens
          # (`width: ((((…1…))))`) exhausted the stack and killed the whole
          # build with SIGSEGV, where every other Sass limit
          # (MAX_INCLUDE_DEPTH, MAX_CALL_DEPTH, MAX_WHILE_ITERATIONS in the
          # evaluator) reports a clean located error. Counted in parse_unary
          # because every path from parse_comma down to a primary passes
          # through it exactly once per nesting level, so one counter bounds
          # parens, brackets, call arguments and unary chains alike. 512 is
          # far past anything a hand-written or generated stylesheet nests,
          # and exceeding it degrades to the same outcome as any other
          # unparsable expression: verbatim text in lenient value contexts,
          # a located error where `parse!` is used.
          MAX_DEPTH = 512

          # `1 + 1 + 1…` parses in a loop, but its tree is as deep as the chain
          # is long and evaluating it recurses: 60,000 operators ended the
          # process.
          MAX_CHAIN = 2_000

          def initialize(@toks : Array(Tok), @storage : Bool = false)
            @pos = 0
            @depth = 0
            @chain = 0
          end

          def parse : Node
            node = parse_comma
            fail unless eof?
            node
          end

          private def fail : NoReturn
            raise ParseFailure.new("unparsable")
          end

          private def eof? : Bool
            @pos >= @toks.size
          end

          private def peek : Tok?
            @toks[@pos]?
          end

          private def advance : Tok
            tok = @toks[@pos]
            @pos += 1
            tok
          end

          private def match?(kind : TokKind) : Bool
            peek.try(&.kind) == kind
          end

          private def accept(kind : TokKind) : Bool
            if match?(kind)
              @pos += 1
              true
            else
              false
            end
          end

          private def parse_comma : Node
            first = parse_space
            return first unless match?(TokKind::Comma)
            items = [first]
            while accept(TokKind::Comma)
              break if eof? # trailing comma
              items << parse_space
            end
            ListE.new(items, ListV::Sep::Comma)
          end

          private def parse_space : Node
            first = parse_or
            return first unless operand_start?
            items = [first]
            while operand_start?
              items << parse_or
            end
            ListE.new(items, ListV::Sep::Space)
          end

          # True when the current token can begin a new space-list item.
          private def operand_start? : Bool
            tok = peek
            return false unless tok
            case tok.kind
            when TokKind::Number, TokKind::Ident, TokKind::QualIdent, TokKind::Str,
                 TokKind::Var, TokKind::Interp, TokKind::Raw, TokKind::RawSpan,
                 TokKind::Amp, TokKind::LParen, TokKind::LBracket
              true
            when TokKind::Minus, TokKind::Plus
              # `a -b` starts a new item; `a - b` is subtraction and was
              # consumed by parse_additive before we got here.
              tok.space_before && !next_space?
            else
              false
            end
          end

          private def next_space? : Bool
            nxt = @toks[@pos + 1]?
            nxt.nil? || nxt.space_before
          end

          # Depth of the operator tree under the item being parsed. The items of
          # a list do not add up: the deepest one counts.
          private def parse_or : Node
            outer = @chain
            @chain = 0
            node = parse_or_chain
            @chain = Math.max(outer, @chain)
            node
          end

          private def binary(op : Symbol, left : Node, right : Node) : Node
            @chain += 1
            raise DepthExceeded.new("expression chains more than #{MAX_CHAIN} operators") if @chain > MAX_CHAIN
            Binary.new(op, left, right)
          end

          private def parse_or_chain : Node
            left = parse_and
            while (tok = peek) && tok.kind.ident? && tok.text == "or"
              @pos += 1
              left = binary(:or, left, parse_and)
            end
            left
          end

          private def parse_and : Node
            left = parse_equality
            while (tok = peek) && tok.kind.ident? && tok.text == "and"
              @pos += 1
              left = binary(:and, left, parse_equality)
            end
            left
          end

          private def parse_equality : Node
            left = parse_relational
            loop do
              if accept(TokKind::EqEq)
                left = binary(:eq, left, parse_relational)
              elsif accept(TokKind::NotEq)
                left = binary(:neq, left, parse_relational)
              else
                break
              end
            end
            left
          end

          private def parse_relational : Node
            left = parse_additive
            loop do
              if accept(TokKind::Lt)
                left = binary(:lt, left, parse_additive)
              elsif accept(TokKind::Gt)
                left = binary(:gt, left, parse_additive)
              elsif accept(TokKind::Le)
                left = binary(:le, left, parse_additive)
              elsif accept(TokKind::Ge)
                left = binary(:ge, left, parse_additive)
              else
                break
              end
            end
            left
          end

          private def parse_additive : Node
            left = parse_multiplicative
            loop do
              tok = peek
              break unless tok
              if tok.kind.plus? && binary_shape?(tok)
                @pos += 1
                left = binary(:plus, left, parse_multiplicative)
              elsif tok.kind.minus? && binary_shape?(tok)
                @pos += 1
                left = binary(:minus, left, parse_multiplicative)
              else
                break
              end
            end
            left
          end

          # `a - b` and `a- b` and `10px-5px` (no space either side) are
          # binary; `a -b` is not (it starts a new space-list item).
          private def binary_shape?(tok : Tok) : Bool
            !(tok.space_before && !next_space?)
          end

          private def parse_multiplicative : Node
            left = parse_unary
            loop do
              if accept(TokKind::Star)
                left = binary(:times, left, parse_unary)
              elsif accept(TokKind::Slash)
                left = binary(:div, left, parse_unary)
              elsif (tok = peek) && tok.kind.percent?
                @pos += 1
                left = binary(:mod, left, parse_unary)
              else
                break
              end
            end
            left
          end

          # `not` is a unary operator binding tighter than every binary
          # operator except concatenation — `not 1 == 2` is `(not 1) == 2`,
          # not `not (1 == 2)`. Parsing it between `and` and `==` inverted
          # the result of any `not` applied to a comparison.
          private def parse_unary : Node
            # Sole recursion choke point — see MAX_DEPTH.
            # Not given back when parsing fails: that ends the parser.
            @depth += 1
            raise DepthExceeded.new("expression nesting exceeds #{MAX_DEPTH} levels") if @depth > MAX_DEPTH
            node =
              if (tok = peek) && tok.kind.ident? && tok.text == "not"
                @pos += 1
                Unary.new(:not, parse_unary)
              elsif accept(TokKind::Minus)
                Unary.new(:minus, parse_unary)
              elsif accept(TokKind::Plus)
                Unary.new(:plus, parse_unary)
              else
                parse_concat
              end
            @depth -= 1
            node
          end

          # Adjacent primaries with no whitespace merge into a concat
          # atom (`10#{$u}`, `#{$a}-suffix`). A lone primary stays itself.
          private def parse_concat : Node
            first = parse_primary
            parts = [first]
            while (tok = peek) && !tok.space_before && concat_continuer?(tok)
              parts << parse_primary
            end
            parts.size == 1 ? first : ConcatE.new(parts)
          end

          private def concat_continuer?(tok : Tok) : Bool
            case tok.kind
            when TokKind::Interp
              true
            when TokKind::Number, TokKind::Ident, TokKind::Str, TokKind::Var,
                 TokKind::Raw, TokKind::RawSpan
              # Only join runs that involve interpolation; `10px 5px`
              # spacing errors and the like should fail-fast instead.
              @toks[@pos - 1].kind.interp?
            else
              false
            end
          end

          private def parse_primary : Node
            tok = peek || fail
            case tok.kind
            when TokKind::Number
              @pos += 1
              lexeme = Number.precise_spelling?(tok.text) ? nil : tok.text
              Lit.new(Number.new(tok.num_value, tok.num_unit, lexeme))
            when TokKind::Str
              @pos += 1
              parts = tok.str_parts || fail
              StrE.new(parts, tok.quote)
            when TokKind::Var
              @pos += 1
              VarE.new(tok.text, tok.ns)
            when TokKind::Interp
              @pos += 1
              template = tok.template || fail
              InterpE.new(template)
            when TokKind::Raw
              @pos += 1
              Lit.new(Raw.new(tok.text))
            when TokKind::RawSpan
              @pos += 1
              parts = tok.span_parts || fail
              RawSpanE.new(parts)
            when TokKind::Amp
              @pos += 1
              AmpE.new
            when TokKind::Ident, TokKind::QualIdent
              parse_ident_primary
            when TokKind::LParen
              parse_paren
            when TokKind::LBracket
              parse_bracket
            else
              fail
            end
          end

          private def parse_ident_primary : Node
            tok = advance
            if (nxt = peek) && nxt.kind.l_paren? && !nxt.space_before
              return parse_call(tok)
            end
            fail if tok.kind.qual_ident? # bare ns.name without a call
            case tok.text
            when "true"  then Lit.new(BoolV.new(true))
            when "false" then Lit.new(BoolV.new(false))
            when "null"  then Lit.new(NullV.new)
            else              Lit.new(Str.new(tok.text, quoted: false))
            end
          end

          private def parse_call(name_tok : Tok) : Node
            ns = nil
            name = name_tok.text
            if name_tok.kind.qual_ident?
              ns, _, name = name.rpartition('.')
            end
            advance # '('
            args = [] of Node
            kwargs = [] of KwargE
            spread : Node? = nil
            loop do
              break if accept(TokKind::RParen)
              fail if eof?
              fail if spread # arguments after a spread
              if (v = peek) && v.kind.var? && @toks[@pos + 1]?.try(&.kind.colon?)
                kw = advance.text
                advance # ':'
                kwargs << KwargE.new(kw, parse_space)
              else
                value = parse_space
                if accept(TokKind::Ellipsis)
                  fail unless kwargs.empty?
                  spread = value
                else
                  fail unless kwargs.empty? # positional after keyword
                  args << value
                end
              end
              break if accept(TokKind::RParen)
              fail unless accept(TokKind::Comma)
            end
            CallE.new(ns, name, args, kwargs, spread)
          end

          # `(...)`: empty list, map literal, or grouping parens.
          private def parse_paren : Node
            advance # '('
            return Lit.new(ListV.new(Array(Value).new, ListV::Sep::Space)) if accept(TokKind::RParen)
            if empty = empty_stored_collection(TokKind::RParen, bracketed: false)
              return empty
            end

            first = parse_space
            if accept(TokKind::Colon)
              first_val = parse_space
              pairs = Array(MapPair).new
              pairs << MapPair.new(first, first_val)
              while accept(TokKind::Comma)
                break if match?(TokKind::RParen) # trailing comma
                key = parse_space
                fail unless accept(TokKind::Colon)
                pairs << MapPair.new(key, parse_space)
              end
              fail unless accept(TokKind::RParen)
              return MapE.new(pairs)
            end

            if match?(TokKind::Comma)
              items = [first]
              while accept(TokKind::Comma)
                break if match?(TokKind::RParen) # trailing comma
                items << parse_space
              end
              fail unless accept(TokKind::RParen)
              # Wrapped in ParenE so the parens count as work (`computes?`):
              # `(1, 2)` is Sass-only syntax — the verbatim path would ship
              # the parens into CSS, and `#{(1, 2)}` must interpolate as
              # `1, 2` (dart-sass parity).
              return ParenE.new(ListE.new(items, ListV::Sep::Comma))
            end

            fail unless accept(TokKind::RParen)
            ParenE.new(first)
          end

          private def parse_bracket : Node
            advance # '['
            if empty = empty_stored_collection(TokKind::RBracket, bracketed: true)
              return empty
            end
            items = [] of Node
            sep = ListV::Sep::Space
            unless match?(TokKind::RBracket)
              first = parse_space
              if match?(TokKind::Comma)
                items << first
                sep = ListV::Sep::Comma
                while accept(TokKind::Comma)
                  break if match?(TokKind::RBracket)
                  items << parse_space
                end
              elsif first.is_a?(ListE) && !first.bracketed
                # parse_space already consumed the whole space run as
                # one inner list — its items ARE the bracketed list's items
                # (`[1 2 3]` is a 3-element bracketed space list, not a
                # 1-element list holding `(1 2 3)`).
                items = first.items
                sep = first.sep
              else
                items << first
              end
            end
            fail unless accept(TokKind::RBracket)
            ListE.new(items, sep, bracketed: true)
          end

          # These markers occur only in value storage. Expanded CSS and
          # inspect() use the usual empty list or map notation.
          private def empty_stored_collection(close : TokKind, bracketed : Bool) : Lit?
            return unless @storage && @toks[@pos + 1]?.try(&.kind) == close
            value =
              case peek.try(&.kind)
              when TokKind::Colon
                return if bracketed
                MapV.new([] of MapEntry)
              when TokKind::Comma then ListV.new(Array(Value).new, ListV::Sep::Comma, bracketed)
              when TokKind::Slash then ListV.new(Array(Value).new, ListV::Sep::Slash, bracketed)
              else                     return
              end
            @pos += 2
            Lit.new(value)
          end
        end

        # ---------------------------------------------------------------
        # Public API
        # ---------------------------------------------------------------

        # Parses a template into an expression tree; nil when the text is
        # outside the expression grammar (lenient callers then use the
        # legacy verbatim path).
        def self.parse(template : Ast::TextTemplate, host : Host? = nil, *, parse_calc : Bool = false) : Node?
          toks = Lexer.new(template, host, parse_calc).lex
          return if toks.empty?
          Parser.new(toks).parse
        rescue ex : DepthExceeded
          # The lenient fallback ships the value's raw lexeme, which for a
          # deeply nested expression is `((((…1…))))` — syntactically invalid
          # CSS. Silence here is how an author deploys a broken stylesheet
          # after a build that exited 0 with no diagnostic at all.
          Logger.warn "Sass #{ex.message}; the value is emitted verbatim and may not be valid CSS. Simplify the nested parentheses/calls in this declaration."
          nil
        rescue ParseFailure
          nil
        end

        # Strict parse for control-flow contexts. Every ParseFailure —
        # the lexer's included — must convert to SoftEvalError here: a raw
        # ParseFailure escaping the compiler bypasses error classification
        # entirely and surfaces as an unlocated crash.
        def self.parse!(template : Ast::TextTemplate, host : Host? = nil) : Node
          toks = begin
            Lexer.new(template, host).lex
          rescue ParseFailure
            raise SoftEvalError.new("invalid expression")
          end
          raise SoftEvalError.new("expected expression") if toks.empty?
          begin
            Parser.new(toks).parse
          rescue ex : DepthExceeded
            raise SoftEvalError.new(ex.message || "invalid expression")
          rescue ParseFailure
            raise SoftEvalError.new("invalid expression")
          end
        end

        # True when this node, used as a `/` operand, forces the slash to
        # divide (the classic Sass rule): a variable reference, a function
        # call, or grouping parens. Unary wrappers force iff their operand
        # does (`-1/2` stays literal, `-$a/2` divides — dart-sass parity).
        def self.div_operand_forces?(node : Node) : Bool
          case node
          when VarE, CallE, ParenE
            true
          when Unary
            div_operand_forces?(node.operand)
          when Binary
            # A nested arithmetic result is a computed value.
            node.op != :div || div_operand_forces?(node.left) || div_operand_forces?(node.right)
          else
            false
          end
        end

        # Division with the math.div unit rules plus convertible-group
        # cancelling: same units (or convertible ones) cancel, a unitless
        # divisor keeps the numerator's unit.
        # Folds a verbatim `calc(...)` span to the single number dart-sass
        # would emit (`calc(10px + 5px * 2)` → `20px`, `calc(9 / 21 * 100%)`
        # → `42.8571428571%`). nil when the contents aren't statically
        # foldable — unknown functions (`var()`, `env()`), incompatible or
        # unitless↔united addition, keywords — in which case the span
        # passes through verbatim as before (valid CSS the browser
        # computes itself; a partial rewrite of working CSS buys nothing).
        #
        # Each `calc()` inside another is parsed on its own, `depth` counts them.
        def self.fold_calc(text : String, depth : Int32 = 0) : Number?
          return if depth > Parser::MAX_DEPTH
          return unless parts = calc_parts(text)
          _, inner = parts
          # CSS requires whitespace around binary +/-; dart-sass errors on
          # `calc(1px+2px)` and a browser drops the declaration. The Sass
          # expression grammar is laxer, so folding without this check
          # would silently ACTIVATE a declaration that never applied.
          return unless calc_operator_spacing_ok?(inner)
          template = Ast::TextTemplate.new([inner.as(Ast::Piece)], 1, 1)
          node = parse(template)
          return unless node
          result = fold_calc_node(node, depth)
          return unless result && result.value.finite?
          # A fresh Number: a lone literal keeps its lexeme (`calc(1e3px)`
          # must print `1000px`, not the lexeme).
          Number.new(result.value, result.unit)
        rescue SoftEvalError
          nil
        end

        # Parse the calculation only when its contents could have a call.
        # Leave native CSS calculations on the existing verbatim path.
        def self.calc_with_sass_calls(text : String, host : Host) : {String, Node}?
          return unless parts = calc_parts(text)
          name, inner = parts
          node = calc_sass_arguments([inner.as(Ast::Piece)], host)
          {name, node} if node
        end

        def self.calc_with_sass_calls(node : RawSpanE, host : Host) : {String, Node}?
          pieces = node.parts
          head = pieces.first?.as?(String)
          tail = pieces.last?.as?(String)
          return unless head && tail && head[0, 5].compare("calc(", case_insensitive: true) == 0

          args = pieces.dup
          args[0] = head[5..]
          args[-1] = tail.chomp(')')
          arguments = calc_sass_arguments(args, host)
          {head[0, 4], arguments} if arguments
        end

        private def self.calc_sass_arguments(pieces : Array(Ast::Piece), host : Host) : Node?
          return unless pieces.any? { |piece| piece.is_a?(String) && piece.includes?('(') }
          template = Ast::TextTemplate.new(pieces, 1, 1)
          node = parse(template, host, parse_calc: true)
          node if node && calc_calls_sass?(node, host)
        end

        private def self.calc_parts(text : String) : {String, String}?
          text = text.strip
          return unless text.ends_with?(')') && text[0, 5].compare("calc(", case_insensitive: true) == 0
          {text[0, 4], text[5...-1]}
        end

        private def self.calc_calls_sass?(node : Node, host : Host) : Bool
          case node
          when CallE
            return true if node.ns.nil? && host.expr_scoped_fn?(node.name)
            return true if host.expr_known_fn?(node.ns, node.name) &&
                           (node.ns || !Evaluator::SHADOWED_CSS_FNS.includes?(Sass.normalize_ident(node.name)))
            node.args.any? { |arg| calc_calls_sass?(arg, host) }
          when Binary then calc_calls_sass?(node.left, host) || calc_calls_sass?(node.right, host)
          when Unary  then calc_calls_sass?(node.operand, host)
          when ParenE then calc_calls_sass?(node.inner, host)
          when ListE  then node.items.any? { |item| calc_calls_sass?(item, host) }
          else             false
          end
        end

        # Every binary `+`/`-` must have whitespace on both sides. `-` is
        # binary when preceded by a value character; the scientific
        # exponent (`1e-2`) is exempt. Anything doubtful declines the fold
        # (verbatim is always safe).
        private def self.calc_operator_spacing_ok?(inner : String) : Bool
          chars = inner.chars
          chars.each_with_index do |c, i|
            next unless c == '+' || c == '-'
            prev = i > 0 ? chars[i - 1] : nil
            nxt = chars[i + 1]?
            # A sign at the start / after an operator or open paren is
            # unary — CSS allows `calc(-5px + 2px)`. After whitespace with
            # no space following, it is unary too (`1px -2px` — the Sass
            # side then parses a list, which never folds).
            prev_ws = prev.try(&.ascii_whitespace?) || false
            next_ws = nxt.try(&.ascii_whitespace?) || false
            next if prev.nil? || prev == '(' || prev == ',' ||
                    "+-*/".includes?(prev) || (prev_ws && !next_ws)
            # Scientific notation: digit e±digit.
            if (prev == 'e' || prev == 'E') && i >= 2 && chars[i - 2].ascii_number? &&
               nxt.try(&.ascii_number?)
              next
            end
            return false unless prev_ws && next_ws
          end
          true
        end

        private def self.fold_calc_node(node : Node, depth : Int32) : Number?
          case node
          when Lit
            case value = node.value
            when Number then value
            when Raw    then fold_calc(value.text, depth + 1) # a nested `calc(...)` span
            end
          when ParenE
            fold_calc_node(node.inner, depth)
          when Unary
            operand = fold_calc_node(node.operand, depth)
            return unless operand
            case node.op
            when :minus then Number.new(-operand.value, operand.unit)
            when :plus  then operand
            end
          when Binary
            left = fold_calc_node(node.left, depth)
            right = left ? fold_calc_node(node.right, depth) : nil
            return unless left && right
            case node.op
            when :plus, :minus
              # CSS calc rejects unitless↔united addition (dart-sass
              # errors there); decline the fold, keep the span verbatim.
              return if left.unit.empty? != right.unit.empty?
              return unless left.compatible_unit?(right)
              rv = left.unit.empty? ? right.value : left.coerce_value(right)
              Number.new(node.op == :plus ? left.value + rv : left.value - rv,
                left.result_unit(right))
            when :times
              return if !left.unit.empty? && !right.unit.empty?
              Number.new(left.value * right.value, left.unit.empty? ? right.unit : left.unit)
            when :div
              # Zero divides to Infinity (CSS calc semantics); the final
              # finite check in fold_calc declines the whole fold then,
              # but an infinite INTERMEDIATE may still lose a min/max.
              value, unit = divide_numbers(left, right)
              Number.new(value, unit)
            end
          when CallE
            fold_calc_call(node, depth)
          end
        end

        # `min`/`max`/`clamp` nested in (or wrapping) a foldable
        # calculation: fold when every argument folds and the units agree
        # (identical, all-unitless, or convertible).
        private def self.fold_calc_call(node : CallE, depth : Int32) : Number?
          return unless node.ns.nil? && node.kwargs.empty? && node.spread.nil?
          name = node.name.downcase
          return unless name == "min" || name == "max" || name == "clamp"
          return if node.args.empty?
          return if name == "clamp" && node.args.size != 3
          args = [] of Number
          node.args.each do |arg|
            folded = fold_calc_node(arg, depth)
            return unless folded
            args << folded
          end
          # `NaN < x` and `x < NaN` are both false, so min/max/clamp would
          # keep a finite sibling (`calc(min(1, 0/0))` folded to `1`).
          # Decline; Infinity still compares.
          return if args.any?(&.value.nan?)
          basis = args.find { |n| !n.unit.empty? }
          # clamp with mixed unitless/united operands is invalid CSS and a
          # dart-sass error — decline so the verbatim declaration stays
          # (and the browser drops it, as before). min/max DO fold across
          # the mix: dart folds `calc(min(5, 2px))` to `2px`.
          if name == "clamp" && basis && args.any?(&.unit.empty?)
            return
          end
          values = [] of Float64
          args.each do |n|
            if (b = basis) && !n.unit.empty?
              values << (n.unit == b.unit ? n.value : b.coerce_value(n))
            else
              # Unitless compares by raw value even against united
              # operands.
              values << n.value
            end
          end
          case name
          when "min"
            best = 0
            values.each_with_index { |v, i| best = i if v < values[best] }
            args[best]
          when "max"
            best = 0
            values.each_with_index { |v, i| best = i if v > values[best] }
            args[best]
          else
            # dart-sass clamps with <=/>=: at an exact boundary the BOUND
            # operand wins, unit spelling included (`clamp(96px, 1in,
            # 200px)` is `96px`, not `1in`).
            values[1] <= values[0] ? args[0] : (values[1] >= values[2] ? args[2] : args[1])
          end
        end

        # A slash run that was PARSED as `a / b` but never forced to
        # divide (`min(10 / 2, 8)`) folds to its division when every
        # element is a plain number — dart-sass's lazy-slash numbers
        # divide the moment a numeric context coerces them. nil for
        # constructed slash lists (`list.slash`; only lazy_slash pairs
        # divide — dart errors on math over a real slash list) and when
        # any element isn't a number. A zero divisor folds to Infinity,
        # exactly as dart's lazy division does (`min(10 / 0, 8)` is `8`).
        def self.slash_division?(list : ListV) : Number?
          return unless list.lazy_slash?
          return if list.bracketed || list.items.size < 2
          return unless list.sep == ListV::Sep::Slash
          result : Number? = nil
          list.items.each do |item|
            n = item.as?(Number)
            return unless n
            if prev = result
              value, unit = divide_numbers(prev, n)
              result = Number.new(value, unit)
            else
              result = n
            end
          end
          # `0 / 0` is NaN; letting it out crashes min/max's Float
          # comparison with an unlocated ArgumentError. Decline instead —
          # the caller falls back to the verbatim text. (Infinity from
          # `10 / 0` stays: it compares fine and loses a min/max the way
          # dart's lazy division does.)
          return if result && result.value.nan?
          result
        rescue SoftEvalError
          nil
        end

        def self.divide_numbers(ln : Number, rn : Number) : {Float64, String}
          if ln.unit == rn.unit
            {ln.value / rn.value, ""}
          elsif rn.unit.empty?
            {ln.value / rn.value, ln.unit}
          elsif ln.unit.empty?
            raise SoftEvalError.new("can't divide unitless by #{rn.to_css}")
          elsif factor = Number.conversion_factor(rn.unit, ln.unit)
            {ln.value / (rn.value * factor), ""}
          else
            raise SoftEvalError.new("incompatible units: #{ln.to_css} and #{rn.to_css}")
          end
        end

        # True when evaluating the tree would do real work: any operator,
        # `not`, or a call that resolves to a known (user or built-in)
        # function. Bare literals/variables/lists resolve identically via
        # the legacy path, so they don't count — that is what keeps
        # existing output byte-identical.
        #
        # `force_div` marks a division-forcing context (variable values,
        # interpolation): there a literal-operand `/` counts as work too.
        #
        # `amp` marks a value context, where a bare `&` is the parent
        # selector list (or null at the root) and must be evaluated. In
        # selector templates it stays verbatim for `substitute_parent`.
        def self.computes?(node : Node, host : Host, force_div : Bool = false,
                           fold_calc : Bool = true, amp : Bool = false) : Bool
          case node
          when Binary
            return true unless node.op == :div
            # A bare literal operand (including a foldable `calc()`) does
            # NOT make an un-forced slash compute: `font: calc(16px)/1.5`
            # is the font-shorthand slash and must ship verbatim, exactly
            # as it did before calc folding existed.
            force_div || div_operand_forces?(node.left) || div_operand_forces?(node.right) ||
              slash_operand_computes?(node.left, host, fold_calc, amp) ||
              slash_operand_computes?(node.right, host, fold_calc, amp)
          when Unary
            # Even a plain `-$a` / `+$a` counts: the verbatim path renders
            # `+5` for `+$a` where dart-sass emits the evaluated `5`.
            true
          when CallE
            return true if host.expr_known_fn?(node.ns, node.name)
            node.args.any? { |a| computes?(a, host, force_div, fold_calc, amp) } ||
              node.kwargs.any? { |kw| computes?(kw.value, host, force_div, fold_calc, amp) } ||
              node.spread.try { |s| computes?(s, host, force_div, fold_calc, amp) } || false
          when ListE
            node.items.any? { |i| computes?(i, host, force_div, fold_calc, amp) }
          when MapE
            # Map literals ALWAYS count as work, same rationale as ParenE:
            # `(a: b)` is Sass-only syntax with no CSS meaning. The verbatim
            # path also corrupts them — substituting a comma-list variable
            # into the map's text splices the list into the map's own comma
            # structure, and the storage round-trip no longer parses.
            true
          when ParenE
            # Grouping parens ALWAYS count as work, even around a bare literal
            # or a slash/space list: they are Sass syntax with no meaning in
            # CSS, so the legacy verbatim path emitted them into the stylesheet
            # (`width: (10px / 2)`, `margin: (1px 2px)`) — invalid declaration
            # values that no browser accepts. Evaluating consumes them.
            true
          when ConcatE
            node.parts.any? { |p| computes?(p, host, force_div, fold_calc, amp) }
          when Lit
            # Two literals count as real work: a static `calc(...)` that
            # folds to a number (dart-sass emits `20px` for
            # `calc(10px + 5px * 2)`), and a literal `null` — the verbatim
            # path ships the four letters where dart elides the value
            # (`#{null 1px}` is `1px`, `x: null 1px` emits `x: 1px`).
            # Every other literal resolves identically via verbatim.
            case value = node.value
            when NullV then true
            when Raw   then !!calc_with_sass_calls(value.text, host) || (fold_calc && !Expr.fold_calc(value.text).nil?)
            else            false
            end
          when RawSpanE
            !calc_with_sass_calls(node, host).nil?
          when AmpE
            amp
          else
            false
          end
        end

        private def self.slash_operand_computes?(node : Node, host : Host, fold_calc : Bool, amp : Bool) : Bool
          if node.is_a?(Lit)
            value = node.value
            return value.is_a?(Raw) && !calc_with_sass_calls(value.text, host).nil?
          end
          # The caller knows that no operand of this one forces it to divide;
          # asking again at each level of `1/1/1/…` was quadratic.
          if node.is_a?(Binary) && node.op == :div
            return slash_operand_computes?(node.left, host, fold_calc, amp) ||
              slash_operand_computes?(node.right, host, fold_calc, amp)
          end
          computes?(node, host, fold_calc: fold_calc, amp: amp)
        end

        # Host services the evaluator needs from the statement evaluator.
        module Host
          # Variable value as stored text; raises SoftEvalError when
          # undefined.
          abstract def expr_var(name : String, ns : String?) : String
          # Calls a known function; nil when no such function exists (the
          # call then reconstructs as verbatim CSS).
          abstract def expr_call(ns : String?, name : String, args : Array(Value),
                                 kwargs : Hash(String, Value)) : Value?
          abstract def expr_known_fn?(ns : String?, name : String) : Bool

          # Whether a CSS function name is explicitly bound in Sass scope.
          def expr_scoped_fn?(name : String) : Bool
            false
          end

          # Resolves an interpolation template to (unquoted) text.
          abstract def expr_interp(template : Ast::TextTemplate) : String
          # Enclosing rule's resolved selectors for `&` (nil at root).
          abstract def expr_parent_selectors : Array(String)?

          # `meta.keywords($args)` — the keyword arguments captured by the
          # variadic parameter `$name`, as a map; nil when the call does
          # not resolve to the built-in (the normal call path then runs).
          def expr_keywords(name : String, var_ns : String?, call_ns : String?) : Value?
            nil
          end

          # `count` more parts of expressions evaluated.
          def expr_step(count : Int) : Nil
          end

          # `bytes` of text about to be built in one go.
          def expr_grow(bytes : Int) : Nil
          end

          # One expression more, or fewer, being evaluated inside another.
          def expr_enter : Nil
          end

          def expr_leave : Nil
          end
        end

        # Coerces stored text back into a typed value ("1px" -> Number,
        # "(a: 1)" -> Map). Unparseable text stays Raw — lazily typed
        # strings are the storage model.
        def self.coerce(text : String) : Value
          stripped = text.strip
          return Raw.new(text) if stripped.empty?
          return coerce_unparsed(stripped) if unparseable?(stripped)
          node = parsed_storage(stripped)
          unless node
            template = Ast::TextTemplate.new([stripped.as(Ast::Piece)], 1, 1)
            node = empty_collection_marker?(stripped) ? parse_stored_collection(template) : parse(template)
            unless node
              remember_unparseable(stripped)
              return coerce_unparsed(stripped)
            end
            remember_parsed(stripped, node)
          end
          # coercing: true — slash text arriving through storage is always
          # a CONSTRUCTED list (a literal lazy pair would have divided at
          # its force_div declaration), so it must not re-acquire lazy
          # division here. dart-sass errors on math over such a list.
          Evaluator.new(CoerceHost.new, coercing: true).eval(node)
        rescue SoftEvalError
          remember_unparseable(text.strip)
          coerce_unparsed(text.strip)
        end

        def self.empty_collection_marker?(text : String) : Bool
          (text.includes?('(') || text.includes?('[')) && text.matches?(/\([,:\/]\)|\[[,\/]\]/)
        end

        private def self.parse_stored_collection(template : Ast::TextTemplate) : Node?
          Parser.new(Lexer.new(template).lex, storage: true).parse
        rescue ParseFailure
          nil
        end

        # Parse trees of storage text, which every variable read coerces
        # back to a value: re-lexing the same few strings was half of a
        # function-heavy compile. A tree depends on the text alone and is
        # never mutated, so it is shared; same size policy as UNPARSEABLE.
        # Its size is also limited by text: a tree is many times larger.
        PARSED           = {} of String => Node
        PARSED_LOCK      = Mutex.new
        PARSED_MAX_BYTES = 4_000_000
        @@parsed_bytes = 0

        private def self.parsed_storage(text : String) : Node?
          PARSED_LOCK.synchronize { PARSED[text]? }
        end

        private def self.remember_parsed(text : String, node : Node) : Nil
          return if text.bytesize > 1024
          PARSED_LOCK.synchronize do
            if PARSED.size >= UNPARSEABLE_LIMIT || @@parsed_bytes > PARSED_MAX_BYTES
              PARSED.clear
              @@parsed_bytes = 0
            end
            PARSED[text] = node
            @@parsed_bytes += text.bytesize
          end
        end

        # Storage text that failed to parse or evaluate. Coercion runs
        # against a context-free CoerceHost, so failure depends on the text
        # alone; remembering it spares a raised SoftEvalError per member
        # each time a stored list is read back — an append(..., comma) loop
        # over unparseable strings re-coerces every member per iteration.
        UNPARSEABLE       = Set(String).new
        UNPARSEABLE_LOCK  = Mutex.new
        UNPARSEABLE_LIMIT = 50_000

        private def self.unparseable?(text : String) : Bool
          UNPARSEABLE_LOCK.synchronize { UNPARSEABLE.includes?(text) }
        end

        private def self.remember_unparseable(text : String) : Nil
          # List members are what repeat; a whole long list is read back
          # once per change and would only pin memory in a long serve.
          return if text.bytesize > 1024
          UNPARSEABLE_LOCK.synchronize do
            UNPARSEABLE.clear if UNPARSEABLE.size >= UNPARSEABLE_LIMIT
            UNPARSEABLE << text
          end
        end

        # Storage text the expression grammar can't read — typically
        # unquoted strings holding selector syntax (`[type='text']`, `.a`)
        # — still keeps the comma-list structure storage spelled out:
        # `(x,)` is a one-element list and `, ` separates members. As one
        # Raw, Foundation's `text-inputs()` (a selector list built with
        # `append(..., comma)`) emitted `([type='text'],), [type='password']`,
        # an invalid selector. A comma without the space is part of a
        # string (`data:image/svg+xml,<svg …>`), never a list separator.
        private def self.coerce_unparsed(text : String) : Value
          if text.starts_with?('(') && text.ends_with?(",)") && closing_paren(text) == text.bytesize - 1
            return ListV.new([coerce(text.byte_slice(1, text.bytesize - 3)).as(Value)], ListV::Sep::Comma)
          end
          parts = split_storage_commas(text)
          return Raw.new(text) unless parts && parts.size >= 2 && parts.none?(&.empty?)
          ListV.new(parts.map { |part| coerce(part).as(Value) }, ListV::Sep::Comma)
        end

        # Byte index of the paren closing the one that opens `text`,
        # skipping quoted strings; nil when unbalanced. Scans bytes: every
        # delimiter is ASCII, and `String#[](i)` is O(i) on non-ASCII text,
        # which made long stored lists of such strings cubic.
        private def self.closing_paren(text : String) : Int32?
          bytes = text.to_slice
          depth = 0
          quote : UInt8? = nil
          i = 0
          while i < bytes.size
            c = bytes[i]
            if quote
              i += 1 if c == '\\'.ord
              quote = nil if c == quote
            elsif c == '"'.ord || c == '\''.ord
              quote = c
            elsif c == '('.ord
              depth += 1
            elsif c == ')'.ord
              depth -= 1
              return i if depth == 0
            end
            i += 1
          end
          nil
        end

        # `text` split on the `, ` storage separators outside quotes and
        # brackets; nil when the text cannot be a stored list — a top-level
        # comma without the space, or unbalanced quotes/brackets (a
        # `str-slice` cut through some string). Scans bytes like
        # closing_paren.
        private def self.split_storage_commas(text : String) : Array(String)?
          bytes = text.to_slice
          parts = [] of String
          depth = 0
          quote : UInt8? = nil
          start = 0
          i = 0
          while i < bytes.size
            c = bytes[i]
            if quote
              if c == '\\'.ord
                i += 1
              elsif c == quote
                quote = nil
              end
            elsif c == '"'.ord || c == '\''.ord
              quote = c
            elsif c == '('.ord || c == '['.ord
              depth += 1
            elsif c == ')'.ord || c == ']'.ord
              return if depth == 0
              depth -= 1
            elsif c == ','.ord && depth == 0
              return unless bytes[i + 1]? == ' '.ord
              parts << text.byte_slice(start, i - start).strip
              start = i + 1
            end
            i += 1
          end
          return if quote || depth != 0
          parts << text.byte_slice(start, bytes.size - start).strip
          parts
        end

        # Hands its work on to the stylesheet being compiled, if there is one.
        # :nodoc:
        class CoerceHost
          include Host

          @sass : Sass::Evaluator? = Fiber.current.hwaro_sass

          def expr_step(count : Int) : Nil
            @sass.try(&.expr_tick(count))
          end

          def expr_grow(bytes : Int) : Nil
            @sass.try(&.expr_grow(bytes))
          end

          def expr_enter : Nil
            @sass.try(&.expr_enter)
          end

          def expr_leave : Nil
            @sass.try(&.expr_leave)
          end

          def expr_var(name : String, ns : String?) : String
            raise SoftEvalError.new("no variables in stored values")
          end

          def expr_call(ns : String?, name : String, args : Array(Value),
                        kwargs : Hash(String, Value)) : Value?
            nil
          end

          def expr_known_fn?(ns : String?, name : String) : Bool
            false
          end

          def expr_interp(template : Ast::TextTemplate) : String
            raise SoftEvalError.new("no interpolation in stored values")
          end

          def expr_parent_selectors : Array(String)?
            nil
          end
        end

        # ---------------------------------------------------------------
        # Evaluator
        # ---------------------------------------------------------------

        # A min()/max()/clamp() operand or call kept as opaque CSS text
        # because its units can't be combined.
        class CalcRaw < Raw
        end

        class Evaluator
          # In lenient (value) contexts, `and`/`or` only operate on real
          # booleans/null: unquoted CSS idents like a hypothetical
          # `Franklin and Marshall` font stack must fall back to verbatim
          # text, never evaluate to one operand. Strict contexts
          # (@if/@while conditions) keep full Sass truthiness.
          #
          # `force_div` starts the evaluation in a division-forcing context
          # (variable declarations, interpolation, strict contexts): every
          # `/` in the tree divides. When it starts false (declaration
          # values), a `/` divides only when an operand is computed or the
          # slash sits under other arithmetic / a Sass function call — the
          # classic Sass division rule.
          def initialize(@host : Host, @strict : Bool = false, @force_div : Bool = false,
                         @coercing : Bool = false, @fold_calc : Bool = true)
          end

          # `rescue` and not `ensure`, here and wherever evaluation calls itself:
          # on Windows an exception takes more stack at every `ensure` it passes
          # and gives it back at a `rescue`, so an error below a thousand
          # operators ended the process with a stack overflow.
          def eval(node : Node) : Value
            @host.expr_enter
            @host.expr_step(1)
            value = eval_kind(node)
            @host.expr_leave
            value
          rescue ex
            @host.expr_leave
            raise ex
          end

          private def eval_kind(node : Node) : Value
            case node
            when Lit
              # A static `calc(...)` span folds to its number (dart-sass
              # simplification: `calc(10px + 5px * 2)` is `20px`) —
              # except where the caller preserves calc (@supports).
              value = node.value
              if value.is_a?(Raw)
                if calculation = Expr.calc_with_sass_calls(value.text, @host)
                  return eval_calculation(*calculation)
                end
                return Expr.fold_calc(value.text) || value if @fold_calc
              end
              value
            when VarE    then Expr.coerce(@host.expr_var(node.name, node.ns))
            when InterpE then Expr.coerce(@host.expr_interp(node.template))
            when StrE    then eval_str(node)
            when RawSpanE
              # Interpolated spans stay opaque text — dart-sass doesn't
              # simplify `calc(#{$w} * 2)` either.
              if calculation = Expr.calc_with_sass_calls(node, @host)
                return eval_calculation(*calculation)
              end
              Raw.new(node.parts.join do |part|
                case part
                in String      then part
                in Ast::Interp then @host.expr_interp(part.inner)
                in Ast::VarRef
                  @host.expr_interp(Ast::TextTemplate.new([part.as(Ast::Piece)], part.line, part.column))
                end
              end)
            when AmpE
              if parents = @host.expr_parent_selectors
                ListV.new(parents.map { |p| Str.new(p, quoted: false).as(Value) }, ListV::Sep::Comma)
              else
                NullV.new
              end
            when ConcatE then Raw.new(node.parts.map { |p| eval(p).to_css }.join)
            when ParenE  then eval_forced(node.inner) # parens force `/` division (Sass rule)
            when ListE   then ListV.new(node.items.map { |i| eval(i).as(Value) }, node.sep, node.bracketed)
            when MapE    then eval_map(node)
            when Unary   then eval_unary(node)
            when Binary  then eval_binary(node)
            when CallE   then eval_call(node)
            else
              raise SoftEvalError.new("unsupported expression")
            end
          end

          private def eval_calculation(name : String, arguments : Node) : Value
            text = "#{name}(#{calc_text(arguments, simplify: false)})"
            if @fold_calc && (folded = Expr.fold_calc(text))
              return folded
            end
            Raw.new(text)
          end

          # A key is a duplicate when an earlier key `eq?`s it. Two strings
          # are equal exactly when their decoded text is, and a string key
          # is checked in a set unless it represents a color. Color keys
          # share the comparison path with numbers and lists so equivalent
          # spellings compare equal.
          # Every reference to a map variable re-reads the literal, and
          # comparing each key with all earlier ones made an 800-key icon
          # map cost 320k comparisons per `map-get`. Number, color and list
          # keys are still compared pairwise.
          private def eval_map(node : MapE) : Value
            entries = Array(MapEntry).new
            strings = Set(String).new
            others = [] of Value
            node.pairs.each do |pair|
              key = eval(pair.key)
              Fiber.current.hwaro_sass.try(&.expr_step(others.size // 16)) if others.size >= 16
              duplicate = others.any?(&.eq?(key))
              if key.is_a?(Str) && !ColorV.coerce?(key)
                duplicate ||= !strings.add?(key.decoded)
              else
                others << key
              end
              raise DuplicateKeyError.new("Duplicate key") if duplicate
              entries << MapEntry.new(key, eval(pair.value))
            end
            MapV.new(entries)
          end

          private def eval_str(node : StrE) : Value
            text = String.build do |io|
              node.parts.each do |part|
                case part
                in String
                  io << part
                in Ast::TextTemplate
                  io << @host.expr_interp(part)
                  @host.expr_grow(io.bytesize) if io.bytesize > 4096
                end
              end
            end
            @host.expr_step(text.bytesize // 32)
            Str.new(text, quoted: true, quote_char: node.quote)
          end

          private def eval_unary(node : Unary) : Value
            operand = eval(node.operand)
            case node.op
            when :not
              BoolV.new(!operand.truthy?)
            when :minus
              if n = as_number?(operand)
                Number.new(-n.value, n.unit)
              else
                Raw.new("-" + operand.to_css)
              end
            when :plus
              if n = as_number?(operand)
                n
              else
                Raw.new("+" + operand.to_css)
              end
            else
              raise SoftEvalError.new("unsupported unary operator")
            end
          end

          private def eval_binary(node : Binary) : Value
            case node.op
            when :or
              left = eval(node.left)
              boolish!(left)
              left.truthy? ? left : eval(node.right)
            when :and
              left = eval(node.left)
              boolish!(left)
              left.truthy? ? eval(node.right) : left
            when :eq
              BoolV.new(loose_eq(eval_forced(node.left), eval_forced(node.right)))
            when :neq
              BoolV.new(!loose_eq(eval_forced(node.left), eval_forced(node.right)))
            when :lt, :gt, :le, :ge
              compare(node.op, eval_forced(node.left), eval_forced(node.right))
            when :plus
              add(eval_forced(node.left), eval_forced(node.right))
            when :minus
              arith(:minus, eval_forced(node.left), eval_forced(node.right))
            when :times
              multiply(eval_forced(node.left), eval_forced(node.right))
            when :div
              eval_div(node)
            when :mod
              arith(:mod, eval_forced(node.left), eval_forced(node.right))
            else
              raise SoftEvalError.new("unsupported operator")
            end
          end

          # Evaluates a subexpression in division-forcing position (an
          # arithmetic/comparison operand or a Sass function argument).
          private def eval_forced(node : Node) : Value
            saved = @force_div
            @force_div = true
            begin
              eval(node)
            ensure
              @force_div = saved
            end
          end

          # Mirror of eval_forced: a subexpression whose `/` is CSS, not math.
          private def eval_unforced(node : Node) : Value
            saved = @force_div
            @force_div = false
            begin
              eval(node)
            ensure
              @force_div = saved
            end
          end

          # The classic Sass `/` rule: divide when forced by context or by
          # a computed operand; otherwise the slash is a list separator
          # (`list.slash` round-trips through variable storage as
          # `4 / 5 / 6`). Literal CSS slashes (`font: 12px/30px`) never
          # reach here — `computes?` is false, so they stay verbatim.
          private def eval_div(node : Binary) : Value
            if @force_div || Expr.div_operand_forces?(node.left) || Expr.div_operand_forces?(node.right)
              ln = number!(eval_forced(node.left), "division")
              rn = number!(eval_forced(node.right), "division")
              raise SoftEvalError.new("division by zero") if rn.value == 0
              value, unit = Expr.divide_numbers(ln, rn)
              Number.new(value, unit)
            else
              slash_list(eval(node.left), eval(node.right))
            end
          end

          # Flattens adjacent unbracketed slash lists so `1 / 2 / 3`
          # round-trips as one 3-element slash list, not a nested pair.
          private def slash_list(left : Value, right : Value) : ListV
            items = [] of Value
            append_slash_items(items, left)
            append_slash_items(items, right)
            ListV.new(items, ListV::Sep::Slash, lazy_slash: !@coercing)
          end

          private def append_slash_items(items : Array(Value), value : Value) : Nil
            if value.is_a?(ListV) && value.sep == ListV::Sep::Slash && !value.bracketed
              items.concat(value.items)
            else
              items << value
            end
          end

          # `==` with Raw normalization: a value that reaches comparison as
          # unmodeled text (a function's raw return, a concat result) still
          # compares equal to its typed twin — `1rem == 1rem` must not
          # depend on which evaluation path each side took.
          private def loose_eq(left : Value, right : Value) : Bool
            return true if left.eq?(right)
            l = left.is_a?(Raw) ? Expr.coerce(left.text) : left
            r = right.is_a?(Raw) ? Expr.coerce(right.text) : right
            l.eq?(r)
          end

          private def compare(op : Symbol, left : Value, right : Value) : Value
            ln = number!(left, "comparison")
            rn = number!(right, "comparison")
            unless ln.compatible_unit?(rn)
              raise SoftEvalError.new("can't compare #{ln.to_css} with #{rn.to_css} (incompatible units)")
            end
            rv = ln.unit.empty? ? rn.value : ln.coerce_value(rn)
            result =
              case op
              when :lt then Number.fuzzy_lt?(ln.value, rv)
              when :gt then Number.fuzzy_lt?(rv, ln.value)
              when :le then Number.fuzzy_le?(ln.value, rv)
              else          Number.fuzzy_le?(rv, ln.value)
              end
            BoolV.new(result)
          end

          private def add(left : Value, right : Value) : Value
            if (ln = as_number?(left)) && (rn = as_number?(right))
              return arith_numbers(:plus, ln, rn)
            end
            # String concatenation; quotedness follows the left operand
            # when it IS a string, otherwise the right one (dart-sass:
            # `"a" + b` is quoted, `a + "b"` is not, `1 + "a"` is).
            if left.is_a?(Str) || right.is_a?(Str)
              lt = left.is_a?(Str) ? left.text : left.to_css
              rt = right.is_a?(Str) ? right.text : right.to_css
              @host.expr_grow(lt.bytesize + rt.bytesize)
              lead = left.is_a?(Str) ? left : right.as(Str)
              return Str.new(Str.join_text(lt, rt), quoted: lead.quoted, quote_char: lead.quote_char)
            end
            raise SoftEvalError.new("can't add #{left.to_css} and #{right.to_css}")
          end

          private def arith(op : Symbol, left : Value, right : Value) : Value
            ln = number!(left, "arithmetic")
            rn = number!(right, "arithmetic")
            arith_numbers(op, ln, rn)
          end

          private def arith_numbers(op : Symbol, ln : Number, rn : Number) : Value
            unless ln.compatible_unit?(rn)
              raise SoftEvalError.new("incompatible units: #{ln.to_css} and #{rn.to_css}")
            end
            unit = ln.result_unit(rn)
            # The left operand's unit wins; a convertible right operand is
            # re-expressed in it (`1in + 72pt` is `2in`, dart-sass parity).
            rv = ln.unit.empty? ? rn.value : ln.coerce_value(rn)
            value =
              case op
              when :plus  then ln.value + rv
              when :minus then ln.value - rv
              when :mod
                raise SoftEvalError.new("modulo by zero") if rv == 0
                ln.value % rv
              else
                raise SoftEvalError.new("unsupported arithmetic")
              end
            Number.new(value, unit)
          end

          private def multiply(left : Value, right : Value) : Value
            ln = number!(left, "multiplication")
            rn = number!(right, "multiplication")
            if !ln.unit.empty? && !rn.unit.empty?
              raise SoftEvalError.new("can't multiply #{ln.to_css} by #{rn.to_css} (two units)")
            end
            Number.new(ln.value * rn.value, ln.unit.empty? ? rn.unit : ln.unit)
          end

          # Built-ins that shadow real CSS functions. Their argument lists
          # may be plain CSS (`rgb(255 0 0 / 0.5)`, `min(10px, 5%/2)`), so
          # a `/` inside must stay literal — forcing division there would
          # corrupt the reconstructed passthrough.
          SHADOWED_CSS_FNS = %w[rgb rgba hsl hsla hwb min max clamp round abs
            invert grayscale greyscale opacity saturate]

          # The calc-like members of SHADOWED_CSS_FNS: their `/` is math.
          MATH_CSS_FNS = %w[min max clamp round abs]

          private def eval_call(node : CallE) : Value
            if !@fold_calc && node.ns.nil? && node.kwargs.empty? && node.spread.nil? &&
               MATH_CSS_FNS.includes?(node.name.downcase) && !@host.expr_scoped_fn?(node.name)
              # Feature queries test the CSS function and its syntax.
              # Keep the arithmetic while resolving Sass values and calls.
              args = node.args.map { |arg| calc_text(arg, simplify: false) }
              return Raw.new("#{node.name}(#{args.join(", ")})")
            end

            if node.ns.nil? && node.spread.nil? && node.kwargs.empty? &&
               node.args.size == 3 && Sass.normalize_ident(node.name) == "if"
              return eval_forced(node.args[0]).truthy? ? eval_forced(node.args[1]) : eval_forced(node.args[2])
            end
            # `meta.keywords($args)` needs the VARIABLE, not its value —
            # the keyword store is a side channel of the variadic binding
            # that doesn't survive evaluation of `$args` into a list.
            if Sass.normalize_ident(node.name) == "keywords" && node.kwargs.empty? &&
               node.spread.nil? && node.args.size == 1 && (ref = node.args[0]).is_a?(VarE)
              begin
                if result = @host.expr_keywords(ref.name, ref.ns, node.ns)
                  return result
                end
              rescue ex : NamespacedEvalError
                raise ex
              rescue ex : SoftEvalError
                # Same policy as expr_call: a namespaced `meta.keywords`
                # failure must not fall back to verbatim CSS.
                raise NamespacedEvalError.new(ex.message || "keywords() failed") if node.ns
                raise ex
              end
            end
            # Arguments of a known Sass function are a SassScript context:
            # `/` divides there (`percentage(1/4)` is `25%`). Unknown-
            # function arguments are CSS and keep the literal slash.
            force_args = @host.expr_known_fn?(node.ns, node.name) &&
                         !(node.ns.nil? && SHADOWED_CSS_FNS.includes?(Sass.normalize_ident(node.name)))
            # Plain-CSS function arguments (`rgb(0 0 0 / .5)`, `foo(1/2)`)
            # keep their literal slash even when the call sits in a
            # division-forcing context (variable value, @return, mixin arg,
            # interpolation). The calc-like math functions divide there.
            css_args = !force_args && !(node.ns.nil? && MATH_CSS_FNS.includes?(Sass.normalize_ident(node.name)))
            # min()/max()/clamp() with incompatible units are an opaque CSS
            # calculation (`clamp(2rem, 1rem + 3vw, 4rem)`), not an error: it
            # must survive inside maps, lists and function arguments instead
            # of unwinding the whole enclosing expression.
            calc_fn = node.ns.nil? && CALC_FALLBACK_FNS.includes?(Sass.normalize_ident(node.name))
            args = node.args.map do |a|
              if force_args
                eval_forced(a)
              elsif css_args
                eval_unforced(a)
              elsif calc_fn
                eval_calc_arg(a)
              else
                eval(a)
              end
            end
            spread_map = nil
            if spread = node.spread
              spread_val = force_args ? eval_forced(spread) : css_args ? eval_unforced(spread) : eval(spread)
              case spread_val
              when ListV
                args.concat(spread_val.items)
              when MapV
                spread_map = spread_val
              else
                args << spread_val
              end
            end
            kwargs = {} of String => Value
            # A map spread binds as keyword arguments, exactly as for mixins.
            if spread_map
              spread_map.entries.each do |entry|
                key = entry.key
                raise SoftEvalError.new("variable keyword argument map must have string keys") unless key.is_a?(Str)
                kwargs[Sass.normalize_ident(key.text)] = entry.value
              end
            end
            node.kwargs.each do |kw|
              key = Sass.normalize_ident(kw.name)
              raise SoftEvalError.new("duplicate argument $#{kw.name}") if kwargs.has_key?(key)
              kwargs[key] = force_args ? eval_forced(kw.value) : css_args ? eval_unforced(kw.value) : eval(kw.value)
            end
            if calc_fn && args.any?(CalcRaw)
              return CalcRaw.new(reconstruct_call(node.ns, node.name, args, kwargs).to_css)
            end
            begin
              if result = @host.expr_call(node.ns, node.name, args, kwargs)
                result
              else
                reconstruct_call(node.ns, node.name, args, kwargs)
              end
            rescue ex : SoftEvalError
              raise ex unless calc_fn && degradable_calc_error?(ex)
              CalcRaw.new(reconstruct_call(node.ns, node.name, args, kwargs).to_css)
            end
          end

          # min()/max()/clamp() fall back to their CSS text on a unit clash.
          CALC_FALLBACK_FNS = %w[min max clamp]

          # Only a unit clash degrades; undefined variables, wrong types and
          # namespaced (`math.min`) failures keep raising.
          private def degradable_calc_error?(ex : SoftEvalError) : Bool
            !ex.is_a?(NamespacedEvalError) && !ex.is_a?(DuplicateKeyError) &&
              (ex.message || "").includes?("incompatible units")
          end

          private def eval_calc_arg(node : Node) : Value
            eval(node)
          rescue ex : SoftEvalError
            raise ex unless degradable_calc_error?(ex)
            CalcRaw.new(calc_text(node))
          end

          # CSS text of a calculation operand. When simplifying a
          # calculation, evaluate any subtree with compatible units.
          private def calc_text(node : Node, simplify : Bool = true) : String
            @host.expr_enter
            text = calc_text_of(node, simplify)
            @host.expr_leave
            text
          rescue ex
            @host.expr_leave
            raise ex
          end

          private def calc_text_of(node : Node, simplify : Bool) : String
            if simplify
              begin
                return eval(node).to_css
              rescue ex : SoftEvalError
                raise ex unless degradable_calc_error?(ex)
              end
            end

            case node
            when Binary
              op = case node.op
                   when :plus  then "+"
                   when :minus then "-"
                   when :times then "*"
                   when :div   then "/"
                   end
              if op
                return "#{calc_text(node.left, simplify)} #{op} #{calc_text(node.right, simplify)}"
              end
            when ParenE
              return "(#{calc_text(node.inner, simplify)})"
            when CallE
              name = node.name.downcase
              if node.ns.nil? && node.kwargs.empty? && node.spread.nil? &&
                 (name == "calc" || MATH_CSS_FNS.includes?(name)) && !@host.expr_scoped_fn?(node.name)
                args = node.args.map { |arg| calc_text(arg, simplify: false) }
                text = "#{node.name}(#{args.join(", ")})"
                return Expr.fold_calc(text).try(&.to_css) || text if @fold_calc && name == "calc"
                return text
              end
            end
            eval(node).to_css
          end

          private def reconstruct_call(ns : String?, name : String, args : Array(Value),
                                       kwargs : Hash(String, Value)) : Value
            pieces = args.map(&.to_css)
            kwargs.each { |n, v| pieces << "$#{n}: #{v.to_css}" }
            prefix = ns ? "#{ns}.#{name}" : name
            Raw.new("#{prefix}(#{pieces.join(", ")})")
          end

          private def boolish!(value : Value) : Nil
            return if @strict
            return if value.is_a?(BoolV) || value.is_a?(NullV)
            raise SoftEvalError.new("and/or on non-boolean values")
          end

          private def as_number?(value : Value) : Number?
            case value
            when Number
              value
            when Raw
              Expr.coerce(value.text).as?(Number)
            when Str
              value.quoted || plain_word?(value.text) ? nil : Expr.coerce(value.text).as?(Number)
            when ListV
              Expr.slash_division?(value)
            end
          end

          # One identifier, which is never a number (bytes over 0x7F are letters). Parsing the growing left
          # side of `x + x + x…` each time was quadratic.
          private def plain_word?(text : String) : Bool
            bytes = text.to_slice
            return false unless (first = bytes[0]?) && (first > 0x7F || first.unsafe_chr.ascii_letter? || first == '_'.ord)
            bytes.all? { |byte| byte > 0x7F || byte.unsafe_chr.ascii_alphanumeric? || byte == '_'.ord || byte == '-'.ord }
          end

          private def number!(value : Value, context : String) : Number
            as_number?(value) ||
              raise SoftEvalError.new("#{context} requires numbers, got #{value.to_css.inspect}")
          end
        end
      end
    end
  end
end
