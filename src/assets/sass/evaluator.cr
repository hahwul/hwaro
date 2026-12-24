# Evaluator: SCSS AST → flat CSS tree.
#
# Handles variable scoping, selector nesting and `&` resolution,
# conditional at-rule bubbling (@media/@supports inside rules), mixin
# expansion with @content, control flow (@if/@each/@for/@while),
# @function/@return, and @use/@import/@forward module loading.
#
# Values are stored as verbatim strings after substitution and coerced
# into typed values only where expressions demand it: declaration and
# variable values go through the *lenient* expression path (compute when
# the tree contains operators or known functions, otherwise — and on any
# failure — fall back to the legacy verbatim text, keeping plain-CSS
# passthrough byte-identical). Control-flow headers, @return, and
# @use ... with are *strict*: failures surface as located SyntaxErrors.

require "./ast"
require "./environment"
require "./css"
require "./importer"
require "./parser"
require "./value"
require "./expr"
require "./extend"
require "./functions"
require "../../utils/logger"

class Fiber
  # The stylesheet this fiber is compiling, for built-in functions, which are
  # not told: what they do counts towards its limits.
  # :nodoc:
  property hwaro_sass : Hwaro::Assets::Sass::Evaluator? = nil
end

module Hwaro
  module Assets
    module Sass
      class Evaluator
        include Expr::Host

        MAX_INCLUDE_DEPTH    =     100
        MAX_CALL_DEPTH       =     100
        MAX_WHILE_ITERATIONS = 100_000
        # Total loop-body evaluations across `@for`/`@each`/`@while` in ONE
        # compile. `MAX_WHILE_ITERATIONS` bounds a single `@while` and nothing
        # bounded `@for` at all, so `@for $i from 1 through 100000000` — one
        # mistyped bound — emitted rules until the process ran out of memory,
        # and nesting two capped loops still multiplies. A shared budget is the
        # only form that survives nesting. Six figures of loop bodies is orders
        # of magnitude past any real stylesheet (palettes and grid systems land
        # in the hundreds).
        MAX_LOOP_ITERATIONS = 1_000_000
        # Mixin, function and `@content` calls in ONE compile. The depth limits above allow
        # 2^100 calls to a mixin that includes itself twice.
        MAX_CALLS = 500_000
        # `@import`s evaluated in ONE compile. Unlike `@use`, each one runs the
        # sheet again: 18 files importing the next one twice are 2^18.
        MAX_IMPORTS = 100_000
        # Statements and parts of expressions evaluated, and bytes of CSS
        # written, in ONE compile. The limits above count loops and calls, not
        # what each of them holds.
        MAX_STEPS        = 100_000_000_i64
        MAX_OUTPUT_BYTES = 300_000_000_i64
        # Bytes of ONE variable's value (`$s: $s + $s` in a loop took gigabytes
        # after 30 rounds), and of all values assigned and read in ONE compile.
        # A design system reads its map of tokens thousands of times, and one
        # that builds the map in a loop assigns it as often.
        MAX_VALUE_SIZE     =        16_000_000
        MAX_ASSIGNED_BYTES = 5_000_000_000_i64
        MAX_READ_BYTES     = 5_000_000_000_i64
        # Bytes of selectors `@extend` may read and write in ONE compile. The
        # limit per rule below does not help when each selector is itself long:
        # ten rules that extend each other inside `:not()` ran for minutes.
        MAX_EXTEND_BYTES = 100_000_000_i64
        # Blocks and expressions being evaluated inside one another. The parser
        # limits one expression and one file's blocks; a call adds its own.
        MAX_EVAL_DEPTH = 2_500
        # Time ONE compile may take, and memory it may add to the process.
        # Nothing real comes near either; the limits above tell the author more,
        # but cannot name every way to do a lot of work with few statements.
        MAX_COMPILE_TIME = 5.minutes
        MAX_HEAP_GROWTH  = 2_000_000_000_u64
        # Steps between two looks at the clock and the heap.
        CHECK_EVERY = 10_000
        # Bytes of `@warn` and `@debug` messages printed.
        MAX_MESSAGE_BYTES = 1_000_000
        # `&` slots per selector beyond which the parent cross-product is
        # not expanded (it grows as parents**slots).
        MAX_PARENT_REF_SLOTS = 4
        # Ceiling on the selectors ONE rule may expand to. `MAX_PARENT_REF_SLOTS`
        # bounds the exponent but not the base, and the base is the enclosing
        # rule's own expansion — so nesting compounds:
        #
        #     .a,.b,…,.j { & & { & & { & & { color: red } } } }
        #
        # is 10 → 10² → 10⁴ → 10⁸ selectors from eight lines of SCSS. The build
        # did not crash, it simply never finished, allocating the whole way.
        # No hand-written rule needs four figures of selectors, so cap it and
        # say so instead of hanging.
        MAX_RULE_SELECTORS = 8192

        # A `{ ... }` block passed to `@include`; evaluated at `@content`
        # with the caller's variable scope (dart-sass lexical semantics).
        # `params` are the `using ($a, $b: 1)` parameters that
        # `@content(...)` arguments bind to.
        # :nodoc:
        class ContentBlock
          getter nodes : Array(Ast::Node)
          getter env : Environment
          getter outer : ContentBlock?
          getter path : String
          getter params : Array(Ast::Param)

          def initialize(@nodes, @env, @outer, @path, @params = [] of Ast::Param)
          end
        end

        # An at-rule the evaluator is currently writing into, with the sink
        # that CONTAINS it. Needed to reopen the at-rule when later content
        # arrives after something else (a merged nested @media) was emitted
        # beside it, and to find enclosing @media preludes for merging.
        # :nodoc:
        class AtFrame
          property at : Css::AtRule
          getter container : Array(Css::Node)

          def initialize(@at, @container)
          end
        end

        @env : Environment
        @sink : Array(Css::Node)
        @current_rule : Css::Rule?
        @current_rule_sink : Array(Css::Node)?
        @at_frames : Array(AtFrame)
        @current_at : Css::AtRule?
        @parent_selectors : Array(String)?
        # Line-break flags for @parent_selectors (see Css::Rule#breaks);
        # saved/restored wherever @parent_selectors is.
        @parent_breaks : Array(Bool)?
        # The enclosing rule's selectors inside an `@at-root { }` block,
        # where rules stand at the root but `&` still means that rule.
        @at_root_parents : Array(String)? = nil
        @content : ContentBlock?
        @in_keyframes : Bool
        @include_depth : Int32
        @loop_iterations : Int64
        @calls : Int32
        @imports : Int32
        @steps : Int64
        @ticks : Int64
        @output_bytes : Int64
        # What is being evaluated, for errors that no single statement causes.
        @statement : Ast::Node?
        @assigned_bytes : Int64
        @read_bytes : Int64
        @extend_bytes : Int64
        @path : String

        def initialize(@importer : Importer, path : String)
          @env = Environment.new
          @sink = [] of Css::Node
          @current_rule = nil
          @current_at = nil
          @parent_selectors = nil
          @parent_breaks = nil
          @content = nil
          @in_keyframes = false
          @include_depth = 0
          @loop_iterations = 0_i64
          @calls = 0
          @imports = 0
          @steps = 0_i64
          @ticks = 0_i64
          @output_bytes = 0_i64
          @assigned_bytes = 0_i64
          @read_bytes = 0_i64
          @extend_bytes = 0_i64
          @eval_depth = 0
          @message_bytes = 0
          @started = Time.instant
          @heap_before = GC.stats.heap_size.to_u64
          @next_check = 0_i64
          @path = path
          # Sink the current rule was emitted into; when it is no longer
          # the sink's last node (a nested rule was emitted after it),
          # later declarations reopen a fresh rule with the same selectors
          # to preserve cascade order (dart-sass behavior).
          @current_rule_sink = nil
          # Enclosing at-rule stack (innermost last) — see AtFrame.
          @at_frames = [] of AtFrame
          @loaded_modules = {} of String => SassModule
          @load_stack = [] of String
          @in_function = false
          # Set by `@return`; every statement loop stops while it is set and
          # `call_user_function` takes it. A flag, not an exception: raising
          # per call (backtrace capture + unwind) was most of the compile
          # time of function-heavy frameworks such as Bulma.
          @return_value = nil.as(Value?)
          # Expression trees of this compile's templates (see `parse_expr`).
          @parsed_exprs = {} of Ast::TextTemplate => Expr::Node
          # Sheets parsed for `@import`, by path, with the text they came from.
          @imported_sheets = {} of String => {String, Ast::Stylesheet}
          @has_scoped_span_functions = false
          @call_depth = 0
          # Bumped when text spliced into a quoted string carries that
          # string's own quote (see `resolve_template`).
          @quote_conflicts = 0
          # Bumped when a null variable is elided from verbatim text (see
          # `resolve_template`).
          @null_elisions = 0
          @forward_variables = {} of String => VariableBinding
          @forward_mixins = {} of String => MixinClosure
          @forward_functions = {} of String => SassFn
          # The importing file's globals while a classic `@import` is being
          # evaluated — dart-sass's "implicit configuration". A `@forward`
          # reached through the import configures its module's `!default`
          # variables from it (see `forward_config`); nil outside an import
          # and inside any `@use` (which never inherits it).
          @import_config = nil.as(Hash(String, String)?)
          @reimported_forward_vars = Set(String).new
          # @extend requests, applied document-wide as a post-pass —
          # deliberately NOT saved/restored around module loads.
          @extends = [] of Extend::Request
          # Rest-parameter names whose `meta.keywords($args)` store was
          # read (or forwarded via `$args...`) during the current mixin /
          # function / @content body. Unused extra keywords error.
          @keywords_accessed = Set(String).new
        end

        # Registers the entry file's canonical path so a self-import cycle
        # is caught at the first hop.
        def seed_load_stack(canonical : String) : Nil
          @load_stack << canonical
        end

        def evaluate(sheet : Ast::Stylesheet) : Array(Css::Node)
          outer = Fiber.current.hwaro_sass
          Fiber.current.hwaro_sass = self
          eval_nodes(sheet.children)
          apply_extends
          Extend.scrub_placeholders(@sink)
          @sink
        ensure
          Fiber.current.hwaro_sass = outer
        end

        # Afterwards the enclosing statement is the current one again: an error
        # after a call into another file named that file's line with this path.
        private def eval_nodes(nodes : Array(Ast::Node)) : Nil
          enclosing = @statement
          expr_enter
          nodes.each do |node|
            eval_node(node)
            break if @return_value
          end
          expr_leave
          @statement = enclosing
        rescue ex # not `ensure`, see `Expr::Evaluator#eval`
          expr_leave
          @statement = enclosing
          raise ex
        end

        private def eval_node(node : Ast::Node) : Nil
          @statement = node
          expr_step(1)
          if @in_function
            case node
            when Ast::VarDeclNode, Ast::IfNode, Ast::EachNode, Ast::ForNode,
                 Ast::WhileNode, Ast::ReturnNode, Ast::MessageNode,
                 Ast::FunctionDefNode
              # allowed in @function bodies
            when Ast::CommentNode
              return # never emits CSS from inside a function
            else
              error_at(node.line, node.column,
                "@function bodies may only contain variable declarations, control flow, and @return")
            end
          end

          case node
          when Ast::VarDeclNode
            @env.assign_var(node.name, node.default, node.global) do
              value = resolve_value(node.value)
              @assigned_bytes += value.bytesize
              check_value(value, node.name, node.line, node.column)
            end
          when Ast::MixinDefNode
            @env.declare_mixin(node.name, MixinClosure.new(node, @env, @path))
          when Ast::FunctionDefNode
            @env.declare_function(node.name, FunctionClosure.new(node, @env, @path))
            @has_scoped_span_functions ||= Expr::SHADOWABLE_SPAN_FNS.includes?(node.name.downcase)
          when Ast::RuleNode
            # A top-level style rule's output forms a "group" — the
            # serializer puts a blank line after its last root node
            # (dart-sass's isGroupEnd). At-rule statements never mark one,
            # and rules nested in at-rules (@media children) don't either.
            top_level = @current_rule.nil? && @at_frames.empty? &&
                        @parent_selectors.nil? && !@in_keyframes
            eval_rule(node)
            if top_level && (last = @sink.last?)
              last.group_end = true
            end
          when Ast::DeclarationNode
            eval_declaration(node)
          when Ast::NestedPropsNode
            eval_nested_props(node)
          when Ast::IncludeNode
            eval_include(node)
          when Ast::ContentNode
            eval_content(node)
          when Ast::IfNode
            eval_if(node)
          when Ast::EachNode
            eval_each(node)
          when Ast::ForNode
            eval_for(node)
          when Ast::WhileNode
            eval_while(node)
          when Ast::ReturnNode
            error_at(node.line, node.column, "@return may only be used within a @function") unless @in_function
            @return_value = eval_expr!(node.value)
          when Ast::MessageNode
            eval_message(node)
          when Ast::AtRootNode
            eval_at_root(node)
          when Ast::ExtendNode
            eval_extend(node)
          when Ast::UseNode
            eval_use(node)
          when Ast::ImportNode
            eval_import(node)
          when Ast::ForwardNode
            eval_forward(node)
          when Ast::RawAtRuleNode
            eval_at_rule(node)
          when Ast::CommentNode
            emit_comment(comment_text(node))
          end
        end

        # Comments are the most lenient context of all: a `#{...}` that
        # fails to resolve (undefined variable in commented-out Sass, a
        # `#{...}` that was never meant as interpolation) keeps the
        # comment byte-identical instead of failing the build.
        private def comment_text(node : Ast::CommentNode) : String
          if template = node.template
            begin
              return resolve_template(template, allow_vars: true)
            rescue SyntaxError
              # fall through to the verbatim text
            end
          end
          node.text
        end

        # ---------------------------------------------------------------
        # Rules & declarations
        # ---------------------------------------------------------------

        private def eval_rule(node : Ast::RuleNode) : Nil
          text = resolve_template(node.selector, allow_vars: false)
          parts, part_breaks = selector_parts(text)
          error_at(node.line, node.column, "expected selector") if parts.empty?

          if @in_keyframes
            # dart-sass always joins keyframe selector lists onto one
            # line, author line breaks notwithstanding (`0%,\n100%` prints
            # `0%, 100%`).
            selectors, breaks = parts, [] of Bool
          else
            selectors, breaks = combine_selectors(parts, part_breaks, node)
          end
          rule = written(Css::Rule.new(selectors, breaks))
          emit(rule)

          with_rule_scope(rule, selectors, breaks) { eval_nodes(node.children) }
        end

        # Evaluate a rule body with `rule` as the current rule, `selectors` /
        # `breaks` as the parent selector context and a fresh variable scope
        # (each block is one), restoring all of it afterwards — also when the
        # body raises, so a caller that recovers from an evaluation error
        # never continues in the nested scope.
        private def with_rule_scope(rule : Css::Rule, selectors : Array(String), breaks : Array(Bool), &) : Nil
          saved_rule = @current_rule
          saved_rule_sink = @current_rule_sink
          saved_parents = @parent_selectors
          saved_breaks = @parent_breaks
          saved_at_root = @at_root_parents
          saved_env = @env
          @current_rule = rule
          @current_rule_sink = @sink
          @parent_selectors = selectors
          @parent_breaks = breaks
          @at_root_parents = nil
          @env = Environment.new(saved_env)
          begin
            yield
          ensure
            @current_rule = saved_rule
            @current_rule_sink = saved_rule_sink
            @parent_selectors = saved_parents
            @parent_breaks = saved_breaks
            @at_root_parents = saved_at_root
            @env = saved_env
          end
        end

        # Splits a selector list on top-level commas, remembering which
        # selectors had a line break in the whitespace around their
        # separating comma — the serializer preserves the author's line
        # structure (dart-sass behavior). The first selector's flag is
        # always false.
        private def selector_parts(text : String) : {Array(String), Array(Bool)}
          parts = [] of String
          breaks = [] of Bool
          carry = false
          Parser.split_top_level_commas(text).each do |segment|
            selector = collapse_ws(segment)
            if selector.empty?
              carry ||= segment.includes?('\n')
              next
            end
            lead = segment[0, segment.size - segment.lstrip.size]
            breaks << (parts.empty? ? false : (carry || lead.includes?('\n')))
            parts << selector
            carry = segment[segment.rstrip.size..].includes?('\n')
          end
          {parts, breaks}
        end

        # Emits a node into the current sink, reopening the innermost
        # enclosing at-rule first when something else (a bubbled/merged
        # @media) was emitted beside it in the meantime — later content
        # must not serialize above it, or cascade order flips
        # (dart-sass reopens the block the same way).
        private def emit(node : Css::Node) : Nil
          if (frame = @at_frames.last?) && @sink.same?(frame.at.children) &&
             !frame.container.last?.same?(frame.at)
            stale = frame.at
            fresh = written(Css::AtRule.new(stale.name, stale.prelude))
            frame.container << fresh
            frame.at = fresh
            @sink = fresh.children
            @current_at = fresh if @current_at.same?(stale)
          end
          @sink << node
        end

        private def combine_selectors(parts : Array(String), part_breaks : Array(Bool),
                                      node : Ast::RuleNode) : {Array(String), Array(Bool)}
          parents = @parent_selectors
          if parents.nil?
            if (root_parents = @at_root_parents) && parts.any? { |part| count_parent_refs(part) > 0 }
              return at_root_selectors(parts, part_breaks, root_parents, node.line, node.column)
            end
            parts.each do |part|
              if count_parent_refs(part) > 0
                error_at(node.line, node.column, "top-level selectors may not contain \"&\"")
              end
            end
            return {parts, part_breaks}
          end
          parent_breaks = @parent_breaks

          # A `&` inside a selector pseudo's argument (`:not(&)`) takes the
          # WHOLE parent list once instead of expanding per parent.
          pseudo_resolved = parts.map { |part| pseudo_parent_refs(part, parents) }
          parts = parts.map_with_index { |part, i| pseudo_resolved[i] || part }
          amps_by_part = parts.map { |part| count_parent_refs(part) }
          amps_by_part.each do |amps|
            next unless amps > 0
            # Cost-check BEFORE building the cross-product: materializing it
            # first is exactly the allocation this guard exists to prevent.
            # Past MAX_PARENT_REF_SLOTS there is no cross-product to size —
            # `parent_combinations` already degrades to a single combo — and
            # the running product is capped rather than raised to a power so
            # the check itself can't overflow.
            next unless amps <= MAX_PARENT_REF_SLOTS
            projected = 1_i64
            amps.times do
              projected *= parents.size
              break if projected > MAX_RULE_SELECTORS
            end
            if projected > MAX_RULE_SELECTORS
              error_at(node.line, node.column,
                "selector expands to more than #{MAX_RULE_SELECTORS} selectors " \
                "(#{parents.size} parent selectors, #{amps} \"&\" references); " \
                "reduce the nesting or the comma-separated parent list")
            end
          end

          # Parent-major ordering (dart-sass): `a, b { c, d {} }` resolves
          # to `a c, a d, b c, b d` — the parent varies slowest. For a
          # multi-`&` part the FIRST `&` slot is the one aligned with the
          # parent loop; the remaining slots run the full parent list.
          grow_selectors(parts, amps_by_part, parents)
          result = [] of String
          result_breaks = [] of Bool
          parents.each_with_index do |parent, parent_i|
            # Every combination inherits its parent's OR its child part's
            # line-break flag (dart-sass repeats the break on each
            # combination: `.a,\n.b { .c, .d }` breaks before `.b .c`
            # AND `.b .d`). The overall first selector has no separator.
            pbreak = parent_breaks.try(&.[parent_i]?) || false
            parts.each_with_index do |part, pi|
              # A part carrying `&` loses its own break in dart-sass
              # (`.q &,\n.r &` resolves onto one line); a plain nested
              # part keeps it.
              flag = pbreak || (amps_by_part[pi] == 0 && (part_breaks[pi]? || false))
              push = ->(sel : String) do
                result << sel
                result_breaks << (result.size != 1 && flag)
              end
              amps = amps_by_part[pi]
              if amps == 0 && pseudo_resolved[pi]
                push.call(part) if parent_i == 0
              elsif amps == 0
                push.call("#{parent} #{part}")
              elsif amps > MAX_PARENT_REF_SLOTS
                # Degraded single-combo expansion; emit once, on the first
                # parent pass, mirroring parent_combinations' fallback.
                push.call(substitute_parent(part, parents)) if parent_i == 0
              else
                parent_combinations(parents, amps - 1).each do |combo|
                  push.call(substitute_parent(part, [parent] + combo))
                end
              end
              if result.size > MAX_RULE_SELECTORS
                error_at(node.line, node.column,
                  "selector expands to more than #{MAX_RULE_SELECTORS} selectors; " \
                  "reduce the nesting or the comma-separated parent list")
              end
            end
          end
          {result, result_breaks}
        end

        # What `parts` come to with `parents` in place of each `&` (see
        # `expr_grow`), counted before it is built.
        private def grow_selectors(parts : Array(String), amps_by_part : Array(Int32), parents : Array(String)) : Nil
          longest = parents.max_of?(&.bytesize) || 0
          bytes = 0_i64
          parts.each_with_index do |part, i|
            amps = amps_by_part[i]
            each = part.bytesize.to_i64 + longest.to_i64 * Math.max(amps, 1)
            bytes += each * (amps > MAX_PARENT_REF_SLOTS ? 1_i64 : Math.min(parents.size.to_i64 ** Math.max(amps, 1), MAX_RULE_SELECTORS.to_i64))
            expr_grow(bytes) if bytes > MAX_VALUE_SIZE
          end
          expr_grow(bytes)
        end

        private def template_has_parent_ref?(template : Ast::TextTemplate) : Bool
          template.pieces.any? do |piece|
            case piece
            when String
              piece.includes?('&')
            when Ast::Interp
              # `@at-root #{&}__suffix` — the `&` lives inside the
              # interpolation body (the standard BEM idiom).
              template_has_parent_ref?(piece.inner)
            else
              false
            end
          end
        end

        # Every assignment of `parents` to `slots` independent `&` slots,
        # leftmost varying slowest (dart-sass order). Bounded because the
        # count is exponential in the number of `&` in one selector.
        private def parent_combinations(parents : Array(String), slots : Int32) : Array(Array(String))
          return [parents.dup] if slots > MAX_PARENT_REF_SLOTS
          combos = [[] of String]
          slots.times do
            grown = [] of Array(String)
            combos.each do |combo|
              parents.each { |parent| grown << combo + [parent] }
            end
            combos = grown
          end
          combos
        end

        # Rewrites every `&` sitting inside a selector pseudo's parentheses
        # (`:not(&)`, `:is(&, .h)`, `:not(&-x)`) with the parent list
        # substituted into that argument once. dart-sass interleaves the
        # per-argument expansions (`:is(&, .h)` over `.a, .b` is
        # `:is(.a, .h, .b)`). nil when the selector has no such `&`.
        private def pseudo_parent_refs(selector : String, parents : Array(String)) : String?
          return unless selector.includes?('&') && selector.includes?('(')
          chars = selector.chars
          changed = false
          out = String.build do |io|
            i = 0
            while i < chars.size
              c = chars[i]
              case c
              when '\\'
                io << c
                i += 1
                io << chars[i] if i < chars.size
              when '"', '\''
                io << c
                i += 1
                while i < chars.size
                  io << chars[i]
                  if chars[i] == '\\' && i + 1 < chars.size
                    i += 1
                    io << chars[i]
                  elsif chars[i] == c
                    break
                  end
                  i += 1
                end
              when '['
                i = write_selector_attribute(io, chars, i)
              when ':'
                io << c
                j = i + 1
                if chars[j]? == ':'
                  io << ':'
                  j += 1
                end
                name_start = j
                while (nc = chars[j]?) && (nc.ascii_alphanumeric? || nc == '-' || nc == '_')
                  j += 1
                end
                name = chars[name_start...j].join
                close = chars[j]? == '(' ? matching_delimiter(chars, j, '(', ')') : nil
                io << name
                if close && (argument = resolve_selector_pseudo(name, chars[(j + 1)...close].join, parents))
                  io << '(' << argument << ')'
                  changed = true
                  i = close
                else
                  i = j - 1
                end
              else
                io << c
              end
              i += 1
            end
          end
          changed ? out : nil
        end

        private def resolve_selector_pseudo(name : String, inner : String, parents : Array(String)) : String?
          return unless inner.includes?('&')
          name = name.downcase
          if Extend::NTH_PSEUDOS.includes?(name)
            # The An+B formula appears once. Only the list after `of`
            # participates in selector expansion.
            return unless clause = Extend::NTH_SELECTOR_CLAUSE.match(inner)
            selectors = clause[2]
            return if count_parent_refs(selectors) == 0
            "#{clause[1]} #{expand_pseudo_argument(selectors, parents)}"
          elsif Extend::SELECTOR_PSEUDOS.includes?(name) && count_parent_refs(inner) > 0
            expand_pseudo_argument(inner, parents)
          end
        end

        private def expand_pseudo_argument(inner : String, parents : Array(String)) : String
          lists = Parser.split_top_level_commas(inner).map { |arg| collapse_ws(arg) }.reject(&.empty?).map do |arg|
            next [arg] unless arg.includes?('&')
            arg = pseudo_parent_refs(arg, parents) || arg
            refs = count_parent_refs(arg)
            grow_selectors([arg], [refs], parents) if refs > 0
            if refs == 0
              [arg]
            elsif refs > MAX_PARENT_REF_SLOTS || parents.size.to_i64 ** refs > MAX_RULE_SELECTORS
              [substitute_parent(arg, parents)]
            else
              parent_combinations(parents, refs).map { |combo| substitute_parent(arg, combo) }
            end
          end
          interleaved = [] of String
          (lists.max_of?(&.size) || 0).times do |k|
            lists.each { |list| interleaved << list[k] if k < list.size }
          end
          interleaved.join(", ")
        end

        # Find the matching delimiter outside quoted strings and escapes.
        private def matching_delimiter(chars : Array(Char), open : Int32, opening : Char, closing : Char) : Int32?
          depth = 0
          i = open
          while i < chars.size
            case c = chars[i]
            when '\\'
              i += 1
            when '"', '\''
              i += 1
              while i < chars.size && chars[i] != c
                i += 1 if chars[i] == '\\'
                i += 1
              end
            when opening
              depth += 1
            when closing
              depth -= 1
              return i if depth == 0
            end
            i += 1
          end
          nil
        end

        private def write_selector_attribute(io : IO, chars : Array(Char), open : Int32) : Int32
          close = matching_delimiter(chars, open, '[', ']') || chars.size - 1
          (open..close).each { |i| io << chars[i] }
          close
        end

        # Counts `&` occurrences outside quoted strings and attribute
        # brackets — a scan-only twin of substitute_parent.
        private def count_parent_refs(selector : String) : Int32
          chars = selector.chars
          count = 0
          i = 0
          while i < chars.size
            case c = chars[i]
            when '\\'
              i += 1 # an escaped `\&` is a literal character
            when '"', '\''
              quote = c
              i += 1
              while i < chars.size
                sc = chars[i]
                if sc == '\\'
                  i += 1
                elsif sc == quote
                  break
                end
                i += 1
              end
            when '['
              i = matching_delimiter(chars, i, '[', ']') || chars.size - 1
            when '&'
              count += 1
            end
            i += 1
          end
          count
        end

        # Replaces top-level `&` with `replacements`, consumed left to
        # right — each occurrence resolves independently, so `& + &` over
        # a parent list yields every pairing. `&` inside quoted strings and
        # attribute brackets is literal.
        private def substitute_parent(selector : String, replacements : Array(String)) : String
          slot = 0
          chars = selector.chars
          String.build do |io|
            i = 0
            while i < chars.size
              c = chars[i]
              case c
              when '\\'
                io << c
                i += 1
                io << chars[i] if i < chars.size
              when '"', '\''
                quote = c
                io << c
                i += 1
                while i < chars.size
                  sc = chars[i]
                  io << sc
                  if sc == '\\' && i + 1 < chars.size
                    i += 1
                    io << chars[i]
                  elsif sc == quote
                    break
                  end
                  i += 1
                end
              when '['
                i = write_selector_attribute(io, chars, i)
              when '&'
                io << (replacements[slot]? || replacements.last)
                slot += 1
              else
                io << c
              end
              i += 1
            end
          end
        end

        private def eval_declaration(node : Ast::DeclarationNode) : Nil
          name = collapse_ws(resolve_template(node.name, allow_vars: false))
          null_value = false
          value =
            if node.raw_value
              resolve_template(node.value, allow_vars: true).strip
            else
              resolved = resolve_decl_value(node.value)
              null_value = resolved.null_value
              resolved.text
            end
          # A null (or computed-empty) value omits the declaration
          # (dart-sass semantics). Raw CSS values stay verbatim.
          if !node.raw_value && (null_value || value.empty?) && !node.important
            return
          end
          decl = written(Css::Decl.new(name, value, node.important))
          if rule = open_rule
            rule.items << decl
          elsif @current_at
            emit(decl)
          else
            error_at(node.line, node.column, "declarations may only appear within style rules")
          end
        end

        # The rule new declarations belong to. When nested rules were
        # emitted after the current rule in the same sink, a declaration
        # arriving now must NOT be hoisted back into it — that flips
        # cascade order against source order. Reopen a fresh rule with the
        # same selectors instead (dart-sass behavior).
        private def open_rule : Css::Rule?
          rule = @current_rule
          return unless rule
          sink = @current_rule_sink
          return rule if sink.nil? || sink.last?.same?(rule)
          fresh = written(Css::Rule.new(rule.selectors, rule.breaks))
          sink << fresh
          @current_rule = fresh
          fresh
        end

        private def emit_comment(text : String) : Nil
          if rule = open_rule
            rule.items << written(Css::Comment.new(text))
          else
            emit(written(Css::Comment.new(text)))
          end
        end

        # ---------------------------------------------------------------
        # At-rules
        # ---------------------------------------------------------------

        private def eval_at_rule(node : Ast::RawAtRuleNode) : Nil
          name = node.name.downcase
          template = name == "media" ? evaluate_media_ranges(node.prelude) : node.prelude
          prelude = resolve_prelude(template, name)

          children = node.children
          unless children
            text = prelude.empty? ? "@#{node.name};" : "@#{node.name} #{prelude};"
            statement = written(Css::Raw.new(name, text))
            # A statement like `@apply` belongs to the same selector as a
            # declaration. Reopen the rule after nested output to keep order.
            if rule = open_rule
              rule.items << statement
            else
              emit(statement)
            end
            return
          end

          # `@media` nested inside `@media` merges into one query and
          # bubbles beside the enclosing query it merged with. Queries
          # the merge can't express (`not …`) keep their nesting.
          # Only merge when every enclosing at-rule is a @media: with a
          # @supports (or unknown at-rule) in between, bubbling past it
          # would silently drop that condition — keep the nested form.
          container = @sink
          if node.name.compare("media", case_insensitive: true) == 0 && !@at_frames.empty? &&
             @at_frames.all? { |f| f.at.name.compare("media", case_insensitive: true) == 0 }
            # The enclosing frame carries any conditions it was able to
            # merge. Its container still enforces unmerged ancestors.
            parent = @at_frames.last
            if merged = merge_media_pair(parent.at.prelude, prelude, node)
              return if merged.empty?
              prelude = merged
              container = parent.container
            end
          end

          at = written(Css::AtRule.new(node.name, prelude))
          if container.same?(@sink)
            emit(at)
          else
            container << at
          end

          saved_sink = @sink
          saved_rule = @current_rule
          saved_rule_sink = @current_rule_sink
          saved_at = @current_at
          saved_parents = @parent_selectors
          saved_breaks = @parent_breaks
          saved_keyframes = @in_keyframes
          saved_env = @env

          @sink = at.children
          @current_at = at
          @env = Environment.new(saved_env)
          if Css.keyframes_name?(node.name)
            @current_rule = nil
            @current_rule_sink = nil
            @parent_selectors = nil
            @parent_breaks = nil
            @in_keyframes = true
          elsif (rule = saved_rule) && conditional_group?(name)
            # Conditional at-rule nested in a style rule: bubble the
            # at-rule out and re-wrap the declarations in the rule's
            # selector (`.a { @media (x) { color } }` →
            # `@media (x) { .a { color } }`). Descriptor at-rules
            # (@font-face, @page, @property, ...) never take a selector
            # wrapper — their declarations belong to the at-rule itself.
            synthetic = written(Css::Rule.new(rule.selectors, rule.breaks))
            at.children << synthetic
            @current_rule = synthetic
            @current_rule_sink = at.children
          else
            @current_rule = nil
            @current_rule_sink = nil
          end

          @at_frames << AtFrame.new(at, container)
          begin
            eval_nodes(children)
          ensure
            @at_frames.pop
          end

          @sink = saved_sink
          @current_rule = saved_rule
          @current_rule_sink = saved_rule_sink
          @current_at = saved_at
          @parent_selectors = saved_parents
          @parent_breaks = saved_breaks
          @in_keyframes = saved_keyframes
          @env = saved_env
        end

        private record MediaQuery, media_type : String?, only : Bool, features : Array(String)

        private def merge_media_pair(outer : String, inner : String, node : Ast::Node) : String?
          # If any branch cannot be represented by this merge, keep both
          # blocks. Dropping it would narrow a comma list's OR.
          outer_qs = parse_media_list(outer)
          inner_qs = parse_media_list(inner)
          return unless outer_qs && inner_qs
          if outer_qs.size.to_i64 * inner_qs.size > MAX_RULE_SELECTORS
            error_at(node.line, node.column, "nested @media rules combine to more than #{MAX_RULE_SELECTORS} queries")
          end

          combined = [] of String
          outer_qs.each do |o|
            inner_qs.each do |i|
              if (ot = o.media_type) && (it = i.media_type)
                next unless ot.compare(it, case_insensitive: true) == 0
              end
              parts = [] of String
              if type = o.media_type || i.media_type
                parts << ((o.only || i.only) ? "only #{type}" : type)
              end
              parts.concat(o.features).concat(i.features)
              combined << (parts.empty? ? "all" : parts.join(" and "))
            end
          end
          # An empty intersection is distinct from an unsupported query.
          combined.join(", ")
        end

        private def parse_media_list(prelude : String) : Array(MediaQuery)?
          Parser.split_top_level_commas(prelude).map do |part|
            query = parse_media_query(part)
            return unless query
            query
          end
        end

        # One query each side: `[only|not] [type] [and (feature)...]`.
        # Leave top-level negation and disjunction nested.
        private def parse_media_query(query : String) : MediaQuery?
          return if query.includes?('\\') || query.includes?('"') || query.includes?('\'')
          words = split_media_words(query)
          first = words.shift? || return
          only = first.compare("only", case_insensitive: true) == 0
          first = words.shift? || return if only

          type = nil
          features = [] of String
          if first.starts_with?('(')
            return if only
            features << first
          elsif first.matches?(/\A[-_a-zA-Z][-_a-zA-Z0-9]*\z/) && !first.downcase.in?("not", "and", "or", "only")
            type = first unless first.compare("all", case_insensitive: true) == 0
          else
            return
          end
          words.each_slice(2) do |pair|
            return unless pair.size == 2 && pair[0].compare("and", case_insensitive: true) == 0 && pair[1].starts_with?('(')
            features << pair[1]
          end
          MediaQuery.new(type, only && !type.nil?, features)
        end

        # Media query words: feature parens are single words.
        private def split_media_words(query : String) : Array(String)
          words = [] of String
          buf = String::Builder.new
          depth = 0
          query.each_char do |c|
            if c == '('
              depth += 1
              buf << c
            elsif c == ')'
              depth -= 1
              buf << c
            elsif c.ascii_whitespace? && depth == 0
              word = buf.to_s
              words << word unless word.empty?
              buf = String::Builder.new
            else
              buf << c
            end
          end
          word = buf.to_s
          words << word unless word.empty?
          words
        end

        # At-rules whose body is a descriptor block: the declarations belong
        # to the at-rule itself, so bubbling one out of a style rule must
        # NOT wrap them in the parent selector.
        #
        # This is a denylist on purpose. Everything else — @media,
        # @supports, @layer, @container, @starting-style, and any at-rule
        # newer than this compiler — is a grouping at-rule and keeps the
        # selector. An allowlist silently dropped the selector for anything
        # it hadn't heard of, emitting a selector-less declaration that
        # browsers discard.
        private def conditional_group?(name : String) : Bool
          !Parser::DESCRIPTOR_AT_RULES.includes?(name)
        end

        # ---------------------------------------------------------------
        # Mixins & @content
        # ---------------------------------------------------------------

        private def eval_include(node : Ast::IncludeNode) : Nil
          closure = lookup_mixin(node)
          count_call("mixin #{node.name}", node.line, node.column)

          @include_depth += 1
          if @include_depth > MAX_INCLUDE_DEPTH
            error_at(node.line, node.column, "too much recursion in @include")
          end

          call_env = Environment.new(closure.env)
          positional, kwargs, rest_sep = collect_args(node.args, "mixin #{node.name}", node.line, node.column)
          extra = bind_params(closure.node.params, positional, kwargs, call_env,
            "mixin #{node.name}", node.line, node.column, rest_sep: rest_sep)

          content =
            if body = node.body
              # dart-sass parity: passing a block to a mixin whose body never
              # reaches `@content` is an error — silently discarding the
              # block's styles (the alternative) loses user CSS on a typo'd
              # or refactored mixin with no signal at all.
              unless accepts_content?(closure.node.body)
                error_at(node.line, node.column,
                  "mixin #{node.name} doesn't accept a content block (no @content in its body)")
              end
              ContentBlock.new(body, @env, @content, @path, node.using_params)
            end

          saved_env = @env
          saved_content = @content
          saved_path = @path
          saved_kw = @keywords_accessed
          @env = call_env
          @content = content
          @path = closure.path
          @keywords_accessed = Set(String).new
          begin
            eval_nodes(closure.node.body)
            reject_unused_kwargs(extra, closure.node.params, "mixin #{node.name}",
              node.line, node.column)
          ensure
            @env = saved_env
            @content = saved_content
            @path = saved_path
            @keywords_accessed = saved_kw
            @include_depth -= 1
          end
        end

        private def lookup_mixin(node : Ast::IncludeNode) : MixinClosure
          if ns = node.namespace
            mod = @env.module?(ns)
            error_at(node.line, node.column, "there is no module namespace \"#{ns}\"") unless mod
            mod.mixins[Sass.normalize_ident(node.name)]? ||
              error_at(node.line, node.column, "undefined mixin: \"#{ns}.#{node.name}\"")
          else
            @env.lookup_mixin(node.name) ||
              error_at(node.line, node.column, "undefined mixin: \"#{node.name}\"")
          end
        end

        # Resolves call-site arguments (in the caller's scope) into
        # positional strings and keyword strings; `$value...` spreads
        # lists into positionals and maps into keywords. The third result
        # is the separator of a spread list, so a variadic parameter that
        # absorbs it keeps the original separator (`$lst: 4 5 6` spread
        # into `$rest...` must stay space-separated).
        private def collect_args(args : Array(Ast::Arg), what : String,
                                 line : Int32, column : Int32) : {Array(String), Hash(String, String), ListV::Sep?}
          positional = [] of String
          kwargs = {} of String => String
          rest_sep = nil.as(ListV::Sep?)

          args.each do |arg|
            value = resolve_value(arg.value) # evaluated in the caller's scope
            if arg.spread
              if sep = spread_into(value, positional, kwargs, line, column)
                rest_sep = sep
              end
              # Spreading a variadic arglist onward forwards its keyword
              # arguments too (`@include inner($args...)` — dart-sass
              # semantics). The keywords live in the hidden side-channel
              # the variadic binding wrote.
              if (pieces = arg.value.pieces).size == 1 && (ref = pieces[0].as?(Ast::VarRef)) && ref.namespace.nil?
                rest_name = Sass.normalize_ident(ref.name)
                if stored = @env.lookup_var(KEYWORDS_VAR_PREFIX + rest_name)
                  # Forwarding `$args...` counts as using the extra keywords.
                  @keywords_accessed << rest_name
                  if map = Expr.coerce(stored).as?(MapV)
                    map.entries.each do |entry|
                      key = entry.key
                      next unless key.is_a?(Str)
                      kwargs[Sass.normalize_ident(key.text)] ||= value_storage(entry.value)
                    end
                  end
                end
              end
            elsif name = arg.name
              name = Sass.normalize_ident(name)
              if kwargs.has_key?(name)
                error_at(line, column, "duplicate argument $#{name}")
              end
              kwargs[name] = value
            else
              unless kwargs.empty?
                error_at(line, column, "positional arguments must precede keyword arguments")
              end
              positional << value
            end
          end
          {positional, kwargs, rest_sep}
        end

        # Returns the spread list's separator (nil for maps/scalars).
        private def spread_into(value : String, positional : Array(String),
                                kwargs : Hash(String, String), line : Int32, column : Int32) : ListV::Sep?
          spread = Expr.coerce(value)
          case spread
          when MapV
            spread.entries.each do |entry|
              key = entry.key
              unless key.is_a?(Str)
                error_at(line, column, "map keys in a spread argument must be strings")
              end
              kwargs[Sass.normalize_ident(key.text)] = value_storage(entry.value)
            end
            nil
          when ListV
            unless kwargs.empty?
              error_at(line, column, "positional arguments must precede keyword arguments")
            end
            spread.items.each { |item| positional << value_storage(item) }
            spread.sep
          else
            unless kwargs.empty?
              error_at(line, column, "positional arguments must precede keyword arguments")
            end
            positional << value
            nil
          end
        end

        # Binds arguments to parameters (shared by mixins and functions).
        # `soft: true` raises SoftEvalError instead of located errors —
        # function calls happen inside expression evaluation, where
        # lenient contexts fall back and strict contexts add locations.
        # Hidden variable prefix carrying a variadic parameter's keyword
        # arguments (`meta.keywords($args)` / spread forwarding). `@` can
        # never appear in a user identifier, so the side-channel is
        # unreachable from stylesheet code.
        KEYWORDS_VAR_PREFIX = "@kw:"

        private def bind_params(params : Array(Ast::Param), positional : Array(String),
                                kwargs : Hash(String, String), call_env : Environment,
                                what : String, line : Int32, column : Int32,
                                soft : Bool = false, rest_sep : ListV::Sep? = nil) : Hash(String, String)
          param_names = params.map { |p| Sass.normalize_ident(p.name) }
          variadic = params.last?.try(&.variadic) || false
          fixed = variadic ? params.size - 1 : params.size

          # Keyword arguments no fixed parameter declares flow into the
          # variadic arglist's keyword store (dart-sass semantics) — only
          # a non-variadic signature rejects them.
          extra_kwargs = {} of String => String
          kwargs.each do |name, value|
            unless param_names.includes?(name)
              unless variadic
                bind_error("no parameter named $#{name} in #{what}", soft, line, column)
              end
              extra_kwargs[name] = value
            end
          end
          if variadic && kwargs.has_key?(param_names.last)
            bind_error("variadic parameter $#{params.last.name} can't be passed by name", soft, line, column)
          end
          if positional.size > fixed && !variadic
            bind_error("#{what} takes #{fixed} argument(s) but #{positional.size} were passed", soft, line, column)
          end

          params.each_with_index do |param, i|
            param_name = param_names[i]
            if param.variadic
              rest = positional.size > fixed ? positional[fixed..] : [] of String
              # Stored as a real list: joining the texts flattened a lone
              # `small only` argument into two members (Foundation's
              # `breakpoint(small only)` lost its media query) and merged a
              # comma-list argument into the arglist.
              arglist = ListV.new(rest.map { |item| Expr.coerce(item).as(Value) }, rest_sep || ListV::Sep::Comma)
              call_env.variables[param_name] = value_storage(arglist)
              call_env.variables[KEYWORDS_VAR_PREFIX + param_name] = keywords_storage(extra_kwargs)
              next
            end
            value =
              if i < positional.size
                if kwargs.has_key?(param_name)
                  bind_error("$#{param.name} was passed both by position and by name", soft, line, column)
                end
                positional[i]
              elsif kw = kwargs[param_name]?
                kw
              elsif default = param.default
                # Defaults see earlier parameters (dart-sass semantics).
                saved = @env
                @env = call_env
                begin
                  resolve_value(default)
                ensure
                  @env = saved
                end
              else
                bind_error("missing argument $#{param.name} for #{what}", soft, line, column)
              end
            call_env.variables[param_name] = value
          end
          extra_kwargs
        end

        private def reject_unused_kwargs(extra : Hash(String, String), params : Array(Ast::Param),
                                         what : String, line : Int32, column : Int32,
                                         soft : Bool = false) : Nil
          return if extra.empty?
          rest = params.last?
          return unless rest && rest.variadic
          rest_name = Sass.normalize_ident(rest.name)
          return if @keywords_accessed.includes?(rest_name)
          bind_error("no parameter named $#{extra.keys.first} in #{what}", soft, line, column)
        end

        private def bind_error(message : String, soft : Bool, line : Int32, column : Int32) : NoReturn
          raise SoftEvalError.new(message) if soft
          error_at(line, column, message)
        end

        # Serializes leftover keyword arguments as a map storage string.
        # Values containing top-level commas wrap in structural parens so
        # they survive the map's own comma separators on re-parse.
        private def keywords_storage(kwargs : Hash(String, String)) : String
          return "()" if kwargs.empty?
          "(" + kwargs.map { |k, v| "#{k}: #{v.includes?(',') ? "(#{v})" : v}" }.join(", ") + ")"
        end

        # True when the mixin body can reach `@content`: a lexically nested
        # `@content` anywhere except inside a nested `@mixin` definition
        # (whose `@content` belongs to that inner mixin — dart-sass scoping).
        # Include bodies DO count: `@mixin a { @include b { @content } }`
        # passes a's content through b.
        private def accepts_content?(nodes : Array(Ast::Node)) : Bool
          nodes.any? do |node|
            case node
            when Ast::ContentNode
              true
            when Ast::RuleNode
              accepts_content?(node.children)
            when Ast::IncludeNode
              node.body.try { |b| accepts_content?(b) } || false
            when Ast::RawAtRuleNode
              node.children.try { |c| accepts_content?(c) } || false
            when Ast::IfNode
              node.branches.any? { |branch| accepts_content?(branch.body) }
            when Ast::EachNode, Ast::ForNode, Ast::WhileNode
              accepts_content?(node.body)
            when Ast::AtRootNode
              accepts_content?(node.children)
            else
              false
            end
          end
        end

        private def eval_content(node : Ast::ContentNode) : Nil
          block = @content
          return unless block # @include without a body: @content emits nothing
          count_call("@content", node.line, node.column)

          # `@content(args)` arguments evaluate in the MIXIN body's scope
          # and bind to the include's `using (...)` parameters in the
          # content block's scope (dart-sass semantics).
          content_env = Environment.new(block.env)
          extra = {} of String => String
          if !node.args.empty? || !block.params.empty?
            positional, kwargs, rest_sep = collect_args(node.args, "@content", node.line, node.column)
            extra = bind_params(block.params, positional, kwargs, content_env,
              "the content block", node.line, node.column, rest_sep: rest_sep)
          end

          saved_env = @env
          saved_content = @content
          saved_path = @path
          saved_kw = @keywords_accessed
          @env = content_env
          @content = block.outer
          @path = block.path
          @keywords_accessed = Set(String).new
          begin
            eval_nodes(block.nodes)
            reject_unused_kwargs(extra, block.params, "the content block", node.line, node.column)
          ensure
            @env = saved_env
            @content = saved_content
            @path = saved_path
            @keywords_accessed = saved_kw
          end
        end

        # Nested property block: `font: 12px serif { family: sans; }`
        # emits `font: 12px serif` plus `font-family: sans`, prefixing
        # recursively. Only declarations (and nested blocks/comments) may
        # appear inside — anything else is an error, matching dart-sass.
        private def eval_nested_props(node : Ast::NestedPropsNode) : Nil
          if value = node.value
            eval_declaration(Ast::DeclarationNode.new(
              node.name, value, node.important, false, node.line, node.column))
          end
          node.children.each do |child|
            case child
            when Ast::DeclarationNode
              eval_declaration(Ast::DeclarationNode.new(
                prefix_property(node.name, child.name), child.value,
                child.important, child.raw_value, child.line, child.column))
            when Ast::NestedPropsNode
              eval_nested_props(Ast::NestedPropsNode.new(
                prefix_property(node.name, child.name), child.value,
                child.important, child.children, child.line, child.column))
            when Ast::CommentNode
              emit_comment(comment_text(child))
            when Ast::VarDeclNode, Ast::MessageNode
              eval_node(child)
            else
              # Control flow / includes inside a nested property block
              # would emit their declarations WITHOUT the prefix — a
              # silent misrender. Refuse instead.
              error_at(child.line, child.column,
                "only declarations are allowed inside a nested property block")
            end
          end
        end

        # `font` + `family` → `font-family`, preserving interpolation in
        # either template.
        private def prefix_property(outer : Ast::TextTemplate, inner : Ast::TextTemplate) : Ast::TextTemplate
          pieces = outer.pieces + [dash_piece] + inner.pieces
          Ast::TextTemplate.new(pieces, inner.line, inner.column)
        end

        private def dash_piece : Ast::Piece
          "-".as(Ast::Piece)
        end

        # ---------------------------------------------------------------
        # Control flow
        # ---------------------------------------------------------------

        # Flow-control bodies introduce a transparent variable scope:
        # new declarations stay local, but assignments to outer names —
        # globals included — write through (dart-sass flow-control
        # scoping; loop counters depend on it).
        private def scoped(& : -> Nil) : Nil
          saved = @env
          @env = Environment.new(saved, flow_control: true)
          begin
            yield
          ensure
            @env = saved
          end
        end

        private def eval_if(node : Ast::IfNode) : Nil
          node.branches.each do |branch|
            condition = branch.condition
            next unless condition.nil? || eval_expr!(condition).truthy?
            scoped { eval_nodes(branch.body) }
            break
          end
        end

        private def eval_each(node : Ast::EachNode) : Nil
          value = eval_expr!(node.list)
          items =
            case value
            when ListV
              value.items
            when MapV
              value.entries.map { |e| ListV.new([e.key, e.value], ListV::Sep::Space).as(Value) }
            when NullV
              # dart-sass iterates null once, as a single-item list. The
              # `$list: null !default` + `@each` guard is a normal idiom;
              # refusing it failed the whole build.
              [value]
            else
              [value]
            end
          items.each do |item|
            count_loop_iteration(node.line, node.column)
            scoped do
              bind_each_vars(node.vars, item)
              eval_nodes(node.body)
            end
            break if @return_value
          end
        end

        private def bind_each_vars(vars : Array(String), item : Value) : Nil
          if vars.size == 1
            @env.variables[Sass.normalize_ident(vars[0])] = value_storage(item)
            return
          end
          parts =
            case item
            when ListV then item.items
            else            [item]
            end
          vars.each_with_index do |name, i|
            @env.variables[Sass.normalize_ident(name)] = value_storage(parts[i]? || NullV.new)
          end
        end

        private def eval_for(node : Ast::ForNode) : Nil
          from_n = for_bound(node.from, node)
          to_n = for_bound(node.to, node)
          unless from_n.compatible_unit?(to_n)
            error_at(node.line, node.column,
              "@for range has incompatible units: #{from_n.to_css} and #{to_n.to_css}")
          end
          unit = from_n.unit
          from_i = int_bound(from_n, node)
          unless unit.empty? || to_n.unit.empty? || unit == to_n.unit
            # Unit conversion can leave a whole bound just below or above
            # its integer value, as when converting 7.62cm to inches.
            converted = from_n.coerce_value(to_n)
            nearest = converted.round
            converted = nearest if Number.fuzzy_eq?(converted, nearest)
            to_n = Number.new(converted, unit)
          end
          to_i = int_bound(to_n, node)
          name = Sass.normalize_ident(node.var)

          iterate = ->(i : Int32) do
            count_loop_iteration(node.line, node.column)
            scoped do
              @env.variables[name] = Number.format(i.to_f) + unit
              eval_nodes(node.body)
            end
          end

          if from_i <= to_i
            last = node.exclusive ? to_i - 1 : to_i
            from_i.upto(last) { |i| iterate.call(i); break if @return_value }
          else
            # dart-sass iterates downward when from > to.
            last = node.exclusive ? to_i + 1 : to_i
            from_i.downto(last) { |i| iterate.call(i); break if @return_value }
          end
        end

        private def for_bound(template : Ast::TextTemplate, node : Ast::ForNode) : Number
          value = eval_expr!(template)
          case value
          when Number
            value
          else
            error_at(node.line, node.column, "@for bounds must be numbers, got #{value.to_css.inspect}")
          end
        end

        private def int_bound(bound : Number, node : Ast::ForNode) : Int32
          bound.int_value("@for range")
        rescue ex : SoftEvalError
          error_at(node.line, node.column, ex.message || "invalid @for range")
        end

        private def eval_while(node : Ast::WhileNode) : Nil
          iterations = 0
          while eval_expr!(node.condition).truthy?
            iterations += 1
            if iterations > MAX_WHILE_ITERATIONS
              error_at(node.line, node.column,
                "@while exceeded #{MAX_WHILE_ITERATIONS} iterations (infinite loop?)")
            end
            count_loop_iteration(node.line, node.column)
            scoped { eval_nodes(node.body) }
            break if @return_value
          end
        end

        private def eval_message(node : Ast::MessageNode) : Nil
          text = message_text(node.value)
          unless node.kind == :error
            return unless show_message?(text, node.line, node.column)
          end
          location = "#{@path}:#{node.line}:#{node.column}"
          case node.kind
          when :debug
            Logger.debug "Sass: #{location}: DEBUG: #{text}"
          when :warn
            Logger.warn "Sass: #{location}: WARNING: #{text}"
          else
            error_at(node.line, node.column, text)
          end
        end

        # Counts a message that does not stop the compile (see MAX_MESSAGE_BYTES).
        private def show_message?(text : String, line : Int32, column : Int32) : Bool
          return false if @message_bytes > MAX_MESSAGE_BYTES
          return true if (@message_bytes += text.bytesize + 100) <= MAX_MESSAGE_BYTES
          Logger.warn "Sass: #{@path}:#{line}:#{column}: too many warnings and @debug messages; the rest are not shown."
          false
        end

        private def message_text(template : Ast::TextTemplate) : String
          value = Expr::Evaluator.new(self, strict: true, force_div: true).eval(parse_expr!(template))
          value.is_a?(Str) ? value.text : Builtins.inspect_value(value)
        rescue SoftEvalError
          resolve_value(template)
        end

        # `@at-root` re-evaluates its body outside style-rule nesting but
        # inside any surrounding at-rule (the flat sink makes that the
        # natural behavior). A query picks which contexts are escaped:
        # `(without: media)` keeps selector nesting but hoists out of
        # `@media`, `(with: rule)` keeps rules and escapes all at-rules.
        private def eval_at_root(node : Ast::AtRootNode) : Nil
          if query = node.query
            eval_at_root_query(node, query)
            return
          end
          saved_rule = @current_rule
          saved_parents = @parent_selectors
          saved_breaks = @parent_breaks
          # Inside an outer `@at-root { }` block the enclosing rule is
          # still the one `&` names.
          parents = saved_parents || @at_root_parents
          @current_rule = nil
          @parent_selectors = nil
          @parent_breaks = nil
          begin
            if selector = node.selector
              # `&` in an `@at-root` selector still refers to the enclosing
              # rule (`.parent { @at-root .child & { } }` → `.child
              # .parent`, `@at-root #{&}__suffix` → `.parent__suffix`) —
              # expose the parents for resolution. But the result is a
              # TOP-LEVEL rule: a selector without `&` left in it must not
              # be re-nested under the parents.
              if template_has_parent_ref?(selector)
                @parent_selectors = parents
                @parent_breaks = saved_breaks
              end
              eval_at_root_rule(selector, node, parents)
            else
              # A plain block scope, not `scoped`: `@at-root` is not a
              # flow-control rule, so assignments inside it must not write
              # through to the enclosing scope the way `@if`/`@while` do.
              # Its rules resolve like `@at-root <selector>`: `&.b` still
              # names the enclosing rule (Foundation's table mixin).
              saved_env = @env
              saved_at_root = @at_root_parents
              @env = Environment.new(saved_env)
              @at_root_parents = parents
              begin
                eval_nodes(node.children)
              ensure
                @env = saved_env
                @at_root_parents = saved_at_root
              end
            end
          ensure
            @current_rule = saved_rule
            @parent_selectors = saved_parents
            @parent_breaks = saved_breaks
          end
        end

        # The `@at-root .sel { }` rule: literal `&` substitutes the parent
        # selectors, but the resolved parts stand at the root as-is —
        # unlike a nested rule, a part without `&` takes no parent prefix.
        private def eval_at_root_rule(selector : Ast::TextTemplate, node : Ast::AtRootNode,
                                      parents : Array(String)?) : Nil
          text = resolve_template(selector, allow_vars: false)
          parts, part_breaks = selector_parts(text)
          error_at(node.line, node.column, "expected selector") if parts.empty?
          selectors, breaks = at_root_selectors(parts, part_breaks, parents, node.line, node.column)

          rule = written(Css::Rule.new(selectors, breaks))
          emit(rule)
          with_rule_scope(rule, selectors, breaks) { eval_nodes(node.children) }
          # A rule lifted to the root is its own output group — dart-sass
          # separates it from what follows with a blank line.
          if @at_frames.empty? && (last = @sink.last?)
            last.group_end = true
          end
        end

        # Selectors of a rule standing at the root: literal `&` substitutes
        # the parent selectors, but a part without `&` takes no parent
        # prefix (unlike a nested rule).
        private def at_root_selectors(parts : Array(String), part_breaks : Array(Bool),
                                      parents : Array(String)?, line : Int32, column : Int32) : {Array(String), Array(Bool)}
          selectors = [] of String
          breaks = [] of Bool
          parts.each_with_index do |part, part_i|
            # Each combination repeats its part's break flag (same rule as
            # combine_selectors); the overall first selector never breaks.
            push = ->(sel : String) do
              selectors << sel
              breaks << (selectors.size != 1 && (part_breaks[part_i]? || false))
            end
            if parents && (resolved = pseudo_parent_refs(part, parents))
              part = resolved
            end
            amps = count_parent_refs(part)
            if amps == 0
              push.call(part)
            elsif parents.nil?
              error_at(line, column, "top-level selectors may not contain \"&\"")
            else
              if amps <= MAX_PARENT_REF_SLOTS
                projected = 1_i64
                amps.times do
                  projected *= parents.size
                  break if projected > MAX_RULE_SELECTORS
                end
                if projected > MAX_RULE_SELECTORS
                  error_at(line, column,
                    "selector expands to more than #{MAX_RULE_SELECTORS} selectors " \
                    "(#{parents.size} parent selectors, #{amps} \"&\" references); " \
                    "reduce the nesting or the comma-separated parent list")
                end
              end
              grow_selectors([part], [amps], parents)
              combos =
                if amps <= MAX_PARENT_REF_SLOTS
                  parent_combinations(parents, amps)
                else
                  [parents.dup]
                end
              combos.each { |combo| push.call(substitute_parent(part, combo)) }
            end
            if selectors.size > MAX_RULE_SELECTORS
              error_at(line, column,
                "selector expands to more than #{MAX_RULE_SELECTORS} selectors; " \
                "reduce the comma-separated parent list")
            end
          end
          {selectors, breaks}
        end

        # Copy the retained at-rules after the first escaped one. Their
        # original blocks stay in place for the rest of the enclosing body.
        private def escape_at_root_frames(query : Ast::AtRootQuery) : Nil
          frames = @at_frames
          return unless first_escaped = frames.index { |frame| query.escapes_at?(frame.at.name) }

          @sink = frames[first_escaped].container
          @at_frames = frames.first(first_escaped)
          frames.each_with_index do |frame, index|
            next if index <= first_escaped || query.escapes_at?(frame.at.name)
            at = written(Css::AtRule.new(frame.at.name, frame.at.prelude))
            emit(at)
            @at_frames << AtFrame.new(at, @sink)
            @sink = at.children
          end
        end

        private def eval_at_root_query(node : Ast::AtRootNode, query : Ast::AtRootQuery) : Nil
          saved_sink = @sink
          saved_frames = @at_frames
          saved_rule = @current_rule
          saved_rule_sink = @current_rule_sink
          saved_parents = @parent_selectors
          saved_breaks = @parent_breaks
          saved_at = @current_at
          saved_at_root = @at_root_parents
          saved_keyframes = @in_keyframes
          saved_env = @env

          escape_at_root_frames(query)
          @current_at = @at_frames.last?.try(&.at)
          @in_keyframes = saved_keyframes && @at_frames.any? { |frame| Css.keyframes_name?(frame.at.name) }
          @current_rule = nil
          @current_rule_sink = nil
          @env = Environment.new(saved_env)
          begin
            if query.escapes_rules?
              @at_root_parents = saved_parents || saved_at_root
              @parent_selectors = nil
              @parent_breaks = nil
              eval_nodes(node.children)
            elsif saved_parents.nil?
              eval_nodes(node.children)
            else
              # Rules kept: re-wrap the body in the enclosing selectors so
              # declarations keep their rule (`e { @at-root (without:
              # media) { f {} } }` → `e f` outside the media).
              rule = written(Css::Rule.new(saved_parents, saved_breaks || [] of Bool))
              emit(rule)
              @current_rule = rule
              @current_rule_sink = @sink
              @parent_selectors = saved_parents
              @parent_breaks = saved_breaks
              eval_nodes(node.children)
              # Same group rule as eval_at_root_rule: content escaped to
              # the root separates from what follows.
              if @at_frames.empty? && (last = @sink.last?)
                last.group_end = true
              end
            end
          ensure
            @sink = saved_sink
            @at_frames = saved_frames
            @current_rule = saved_rule
            @current_rule_sink = saved_rule_sink
            @parent_selectors = saved_parents
            @parent_breaks = saved_breaks
            @current_at = saved_at
            @at_root_parents = saved_at_root
            @in_keyframes = saved_keyframes
            @env = saved_env
          end
        end

        # ---------------------------------------------------------------
        # @extend
        # ---------------------------------------------------------------

        # Records the enclosing rule's selectors as extenders of each
        # target; application happens document-wide after evaluation, once
        # every rule (own file, @use'd modules, @imports) is in the sink.
        private def eval_extend(node : Ast::ExtendNode) : Nil
          rule = @current_rule
          if rule.nil? || @in_keyframes
            error_at(node.line, node.column, "@extend may only be used within style rules")
          end
          text = resolve_template(node.selector, allow_vars: false)
          targets = Parser.split_top_level_commas(text).map { |s| collapse_ws(s) }.reject(&.empty?)
          error_at(node.line, node.column, "expected selector after @extend") if targets.empty?
          # Snapshot the selectors: the apply pass appends to rule selector
          # arrays, and a request must not iterate an extender list that is
          # growing under it (self-extension aliases the two). Chains still
          # resolve through the per-rule fixpoint.
          expr_step(rule.selectors.size)
          extenders = rule.selectors.dup
          extender_breaks = rule.breaks.dup
          targets.each do |target|
            @extends << Extend::Request.new(extenders, target, node.optional,
              @path, node.line, node.column, extender_breaks)
          end
        end

        private def apply_extends : Nil
          return if @extends.empty?
          matched = Array(Bool).new(@extends.size, false)
          @extends_by_target = {} of String => Array(Int32)
          @extends.each_with_index { |req, i| (@extends_by_target[req.target] ||= [] of Int32) << i }
          @extender_bytes = @extends.map(&.extenders.sum(&.bytesize))
          extend_nodes(@sink, matched)
          @extends.each_with_index do |req, i|
            next if req.optional || matched[i]
            raise SyntaxError.new(
              "@extend target #{req.target.inspect} was not found " \
              "(add \"!optional\" to tolerate a missing target)",
              req.path, req.line, req.column)
          end
        end

        private def extend_nodes(nodes : Array(Css::Node), matched : Array(Bool)) : Nil
          nodes.each do |node|
            case node
            when Css::Rule
              extend_rule(node, matched)
            when Css::AtRule
              extend_nodes(node.children, matched) unless Css.keyframes_name?(node.name)
            end
          end
        end

        # Requests by target, so that a selector is only tried against those
        # that name one of its parts.
        @extends_by_target = {} of String => Array(Int32)

        # Total size of each request's extending selectors.
        @extender_bytes = [] of Int32

        private def count_extend_bytes(req : Extend::Request, size : Int32) : Nil
          expr_step(size // 32)
          return if (@extend_bytes += size) <= MAX_EXTEND_BYTES
          raise SyntaxError.new(
            "@extend went through more than #{MAX_EXTEND_BYTES // 1_000_000} MB of selectors " \
            "(rules extending each other?)",
            req.path, req.line, req.column)
        end

        # Indices into `@extends`, ascending, of the requests that can apply.
        private def extends_for(selector : String) : Array(Int32)
          indices = [] of Int32
          Extend.simple_selectors(selector).each do |simple|
            @extends_by_target[simple]?.try { |found| indices.concat(found) }
          end
          indices.sort!.uniq!
        end

        # Grows the rule's selector list to a local fixpoint: selectors a
        # request adds are themselves candidates for other requests, which
        # is what makes chained extends (`.c {@extend .b} .b {@extend .a}`)
        # resolve. Terminates because additions are deduplicated and capped.
        private def extend_rule(rule : Css::Rule, matched : Array(Bool)) : Nil
          selectors = rule.selectors
          breaks = rule.breaks
          # Keep the flags index-aligned before inserting mid-list.
          while breaks.size < selectors.size
            breaks << false
          end
          seen = selectors.to_set
          # A target inside a selector pseudo's argument (`:not(.a)`) is
          # extended by appending to the argument list, so every request
          # for it must land in ONE rewritten selector. `variants` are the
          # rewrites made so far (later requests update them in place) and
          # `rewritten` the originals that already produced one — without
          # this each request spawned its own variant and the variants fed
          # each other, giving every ordered subset of the extenders.
          variants = Set(String).new
          rewritten = Set(String).new
          i = 0
          while i < selectors.size
            sel = selectors[i]
            pending = extends_for(sel)
            while ri = pending.shift?
              req = @extends[ri]
              count_extend_bytes(req, sel.bytesize + @extender_bytes[ri])
              results = Extend.extend_selector(sel, req.target, req.extenders)
              next unless results
              matched[ri] = true
              # The cursor resets PER REQUEST: each request's additions go
              # directly after the extended selector, so later requests
              # land closer to it and push earlier ones right — dart-sass
              # 1.103 emits `.b, .a` for `.a { @extend %p } .b { @extend
              # %p }` (verified empirically; per-selector source order is
              # NOT preserved).
              offset = 1
              tried = sel
              results.each do |(added, ext_i)|
                count_extend_bytes(req, added.bytesize)
                # Before placeholder pruning, replace the original pseudo
                # in place. Keeping it too would let `:not(%p)` become `*`
                # and match elements that extend the placeholder.
                if ext_i < 0 && Extend.placeholder?(sel)
                  seen << added
                  selectors[i] = added
                  sel = added
                  next
                end
                next if seen.includes?(added)
                if ext_i < 0
                  if variants.includes?(sel)
                    seen << added
                    variants << added
                    selectors[i] = added
                    sel = added
                    next
                  end
                  next if rewritten.includes?(sel)
                  rewritten << sel
                  variants << added
                end
                seen << added
                # Insert right after the selector that was extended —
                # dart-sass keeps the additions in place (the placeholder
                # scrub then leaves `.uses, .direct`, not `.direct, .uses`)
                # — with the extender's OR the extended selector's break
                # flag (same OR rule as selector resolution): a multi-line
                # extending rule keeps its structure (`.x,\n.y { @extend
                # .t }` emits `.t, .x,\n.y`), and extending a broken
                # selector stays broken.
                flag = (ext_i >= 0 && (req.breaks[ext_i]? || false)) || (breaks[i]? || false)
                selectors.insert(i + offset, added)
                breaks.insert(i + offset, flag)
                offset += 1
                if selectors.size > MAX_RULE_SELECTORS
                  raise SyntaxError.new(
                    "@extend expanded a rule to more than #{MAX_RULE_SELECTORS} selectors " \
                    "(mutually recursive extends?)",
                    req.path, req.line, req.column)
                end
              end
              # Rewritten in place: it may name other targets now.
              pending = extends_for(sel).select!(&.>(ri)) unless sel.same?(tried)
            end
            i += 1
          end
        end

        # ---------------------------------------------------------------
        # Functions
        # ---------------------------------------------------------------

        # `Expr.parse`, memoized per template: a function body, mixin or
        # loop re-evaluates the same templates on every call, and the tree
        # normally depends on the template alone. Identity
        # keys hold the template, so its address cannot be reused. Only
        # successes are kept — a failed parse (and its nesting warning)
        # happens again as before.
        private def parse_expr(template : Ast::TextTemplate) : Expr::Node?
          # A scoped function can claim a CSS span after this template was
          # first evaluated, or be visible in only one caller's scope.
          return Expr.parse(template, self) if @has_scoped_span_functions
          if node = @parsed_exprs[template]?
            return node
          end
          node = Expr.parse(template)
          @parsed_exprs[template] = node if node
          node
        end

        private def parse_expr!(template : Ast::TextTemplate) : Expr::Node
          return Expr.parse!(template, self) if @has_scoped_span_functions
          @parsed_exprs[template]? || (@parsed_exprs[template] = Expr.parse!(template))
        end

        # Strict expression evaluation for control-flow contexts: every
        # failure is a located error.
        private def eval_expr!(template : Ast::TextTemplate) : Value
          node = parse_expr!(template)
          Expr::Evaluator.new(self, strict: true, force_div: true).eval(node)
        rescue ex : SoftEvalError
          error_at(template.line, template.column, ex.message || "invalid expression")
        end

        # Calls a user @function body. Binding/arity failures raise
        # SoftEvalError so lenient value contexts fall back and strict
        # contexts report a located error.
        private def call_user_function(closure : FunctionClosure, name : String,
                                       args : Array(Value), kwargs : Hash(String, Value)) : Value
          count_call("function #{name}", closure.node.line, closure.node.column)
          @call_depth += 1
          if @call_depth > MAX_CALL_DEPTH
            @call_depth -= 1
            raise SoftEvalError.new("too much recursion in function #{name}")
          end
          begin
            call_env = Environment.new(closure.env)
            positional = args.map { |a| value_storage(a) }
            kw = {} of String => String
            kwargs.each { |k, v| kw[k] = value_storage(v) }
            extra = bind_params(closure.node.params, positional, kw, call_env,
              "function #{name}", closure.node.line, closure.node.column, soft: true)

            saved_env = @env
            saved_path = @path
            saved_in_function = @in_function
            saved_kw = @keywords_accessed
            @env = call_env
            @path = closure.path
            @in_function = true
            @keywords_accessed = Set(String).new
            begin
              eval_nodes(closure.node.body)
              value = @return_value
              raise SoftEvalError.new("function #{name} finished without @return") unless value
              @return_value = nil
              reject_unused_kwargs(extra, closure.node.params, "function #{name}",
                closure.node.line, closure.node.column, soft: true)
              value
            ensure
              @env = saved_env
              @path = saved_path
              @in_function = saved_in_function
              @keywords_accessed = saved_kw
            end
          ensure
            @call_depth -= 1
          end
        end

        # ---------------------------------------------------------------
        # @use / @import
        # ---------------------------------------------------------------

        private def eval_use(node : Ast::UseNode) : Nil
          config = {} of String => String
          node.config.each do |entry|
            name = Sass.normalize_ident(entry.name)
            if config.has_key?(name)
              error_at(node.line, node.column, "duplicate configuration $#{entry.name}")
            end
            # Evaluated in the caller's scope, before the module loads.
            config[name] = value_storage(eval_expr!(entry.value))
          end
          mod, _ = load_module(node.url, node.line, node.column, config)
          register_module(node, mod)
        end

        # Loads (or returns the cached) module for a @use/@forward url.
        # `sass:` urls resolve to the built-in modules. The second result
        # tells legacy imports whether the module was already loaded.
        #
        # `implicit` marks a configuration that came from an importing
        # file's globals rather than a `with (...)` clause (see
        # `@import_config`). dart-sass applies such a configuration only to
        # the names the module declares with `!default`, never errors on
        # names it does not declare, and silently ignores it when the
        # module was already loaded — an explicit `with` does all three.
        private def load_module(url : String, line : Int32, column : Int32,
                                config : Hash(String, String), implicit : Bool = false) : {SassModule, Bool}
          if url.starts_with?("sass:")
            name = url.lchop("sass:")
            mod = BUILTIN_MODULES[name]?
            error_at(line, column, "unknown built-in module \"sass:#{name}\"") unless mod
            error_at(line, column, "built-in modules can't be configured") unless config.empty? || implicit
            return {mod, true}
          end

          canonical, source = @importer.load(url, @path, @path, line, column)
          if mod = @loaded_modules[canonical]?
            unless config.empty? || implicit
              error_at(line, column,
                "#{@importer.display_path(canonical)} was already loaded and can't be configured a second time")
            end
            return {mod, true}
          end

          check_cycle(canonical, line, column)
          display = @importer.display_path(canonical)
          sheet = Parser.parse(source, display)
          seed = config
          if implicit
            # Only `!default` declarations consume an implicit configuration;
            # a name the module assigns unconditionally keeps its own value.
            # The unfiltered configuration still travels on through this
            # module's own `@forward`s (a forwarding index declares nothing
            # itself), so filter the seed, not `config`.
            defaults = Set(String).new
            collect_default_decls(sheet.children, defaults)
            seed = config.select { |var_name, _| defaults.includes?(var_name) }
          elsif !config.empty?
            validate_configurable(sheet, config, url, line, column)
          end

          saved_env = @env
          saved_sink = @sink
          saved_rule = @current_rule
          saved_at = @current_at
          saved_parents = @parent_selectors
          saved_parent_breaks = @parent_breaks
          saved_content = @content
          saved_keyframes = @in_keyframes
          saved_path = @path
          saved_fwd_vars = @forward_variables
          saved_fwd_mixins = @forward_mixins
          saved_fwd_fns = @forward_functions
          saved_reimported = @reimported_forward_vars
          saved_import_config = @import_config
          # A `@forward` inside this module passes the implicit configuration
          # on (dart-sass `Configuration#throughForward`); a `@use` starts
          # from nothing, even when reached through an import.
          @import_config = implicit ? config : nil

          module_env = Environment.new
          seed.each { |var_name, value| module_env.variables[var_name] = value }
          module_sink = [] of Css::Node
          @env = module_env
          @sink = module_sink
          @current_rule = nil
          @current_at = nil
          @parent_selectors = nil
          @parent_breaks = nil
          @content = nil
          @in_keyframes = false
          @path = display
          @forward_variables = {} of String => VariableBinding
          @forward_mixins = {} of String => MixinClosure
          @forward_functions = {} of String => SassFn
          @reimported_forward_vars = Set(String).new
          @load_stack << canonical
          begin
            eval_nodes(sheet.children)
            # Own root members win over forwarded ones on name collisions.
            mod = SassModule.new(
              export_members(module_env.variables),
              export_members(@forward_mixins.merge(module_env.mixins)),
              export_members(@forward_functions.merge(module_env.functions)),
              module_env,
              export_members(@forward_variables))
          ensure
            @load_stack.pop
            @env = saved_env
            @sink = saved_sink
            @current_rule = saved_rule
            @current_at = saved_at
            @parent_selectors = saved_parents
            @parent_breaks = saved_parent_breaks
            @content = saved_content
            @in_keyframes = saved_keyframes
            @path = saved_path
            @forward_variables = saved_fwd_vars
            @forward_mixins = saved_fwd_mixins
            @forward_functions = saved_fwd_fns
            @reimported_forward_vars = saved_reimported
            @import_config = saved_import_config
          end

          @loaded_modules[canonical] = mod
          # A module's CSS is emitted once, spliced in where the `@use` was
          # reached — which is before the code that uses it, since `@use`
          # precedes the using file's own rules. Collecting it into a
          # document-wide buffer instead would hoist it above rules that ran
          # *earlier* (e.g. when the `@use` is reached through an `@import`),
          # flipping the cascade winner between equal-specificity selectors.
          @sink.concat(module_sink)
          {mod, false}
        end

        # `@use ... with (...)` can only configure variables the module
        # itself declares with `!default`; modules that @forward are a
        # clear error rather than a silently ignored configuration.
        private def validate_configurable(sheet : Ast::Stylesheet, config : Hash(String, String),
                                          url : String, line : Int32, column : Int32) : Nil
          if sheet.children.any?(Ast::ForwardNode)
            error_at(line, column,
              "configuring \"#{url}\" is not supported because it uses @forward")
          end
          defaults = Set(String).new
          collect_default_decls(sheet.children, defaults)
          config.each_key do |name|
            unless defaults.includes?(name)
              error_at(line, column,
                "$#{name} is not declared with !default in \"#{url}\" and can't be configured")
            end
          end
        end

        private def collect_default_decls(nodes : Array(Ast::Node), set : Set(String)) : Nil
          nodes.each do |node|
            case node
            when Ast::VarDeclNode
              set << Sass.normalize_ident(node.name) if node.default
            when Ast::IfNode
              node.branches.each { |branch| collect_default_decls(branch.body, set) }
            when Ast::EachNode
              collect_default_decls(node.body, set)
            when Ast::ForNode
              collect_default_decls(node.body, set)
            when Ast::WhileNode
              collect_default_decls(node.body, set)
            end
          end
        end

        # @forward: load the module (emitting its CSS once) and stage its
        # members — filtered by show/hide, optionally prefixed — as the
        # current module's re-exports. Members do NOT enter local scope.
        # show/hide match the *prefixed* names (dart-sass semantics).
        private def eval_forward(node : Ast::ForwardNode) : Nil
          prefix = node.prefix
          config = forward_config(node, prefix)
          mod, cached = load_module(node.url, node.line, node.column, config, implicit: !config.empty?)
          count_members(mod)
          mod.variable_bindings.each do |name, binding|
            exported = prefix ? prefix + name : name
            next unless forward_visible?(node, "$" + exported)
            add_forwarded_member(@forward_variables, exported, binding, "variable", node)
            @reimported_forward_vars << exported if cached
          end
          mod.mixins.each do |name, closure|
            exported = prefix ? prefix + name : name
            next unless forward_visible?(node, exported)
            add_forwarded_member(@forward_mixins, exported, closure, "mixin", node)
          end
          mod.functions.each do |name, fn|
            exported = prefix ? prefix + name : name
            next unless forward_visible?(node, exported)
            add_forwarded_member(@forward_functions, exported, fn, "function", node)
          end
        end

        # A step is 32 bytes; a member of a table takes a few hundred.
        private def count_members(mod : SassModule) : Nil
          expr_step((mod.variable_bindings.size + mod.mixins.size + mod.functions.size) * 10)
        end

        private def add_forwarded_member(members : Hash(String, T), name : String, member : T,
                                         kind : String, node : Ast::ForwardNode) : Nil forall T
          if (previous = members[name]?) && previous != member
            label = kind == "variable" ? "$#{name}" : name
            error_at(node.line, node.column, "Two forwarded modules both define a #{kind} named #{label}")
          end
          members[name] = member
        end

        # The importing file's globals that reach the module behind this
        # `@forward` (dart-sass `Configuration#throughForward`): only the
        # names this rule shows, with its prefix stripped so `$btn-pad`
        # configures `$pad` behind `@forward "button" as btn-*`. Empty
        # outside a classic `@import` — a `@use`d forwarding index is never
        # configured by its user's globals.
        #
        # Without this, `$btn-pad: 99px; @import "components";` — the
        # classic "set the variables, then import the library" pattern —
        # lost the override: the forwarded module was loaded unconfigured,
        # its `$btn-pad: 8px !default` took the default, and
        # `bind_imported_forwards` then wrote that default over the
        # importer's own value. dart-sass keeps 99px.
        private def forward_config(node : Ast::ForwardNode, prefix : String?) : Hash(String, String)
          config = {} of String => String
          globals = @import_config
          return config unless globals
          globals.each do |name, value|
            next if value == "null"
            next unless forward_visible?(node, "$" + name)
            if prefix
              next unless name.starts_with?(prefix) && name.size > prefix.size
              config[name[prefix.size..]] = value
            else
              config[name] = value
            end
          end
          config
        end

        private def forward_visible?(node : Ast::ForwardNode, marker_name : String) : Bool
          if shown = node.shown
            shown.includes?(marker_name)
          elsif hidden = node.hidden
            !hidden.includes?(marker_name)
          else
            true
          end
        end

        private def register_module(node : Ast::UseNode, mod : SassModule) : Nil
          case ns = node.namespace
          when "*"
            count_members(mod)
            scope = @env.root
            # `as *` dumps members into the global scope, so a name already
            # bound to something else is a genuine ambiguity — silently
            # overwriting it loses whichever definition lost the race.
            # Re-registering the *same* module (the classic-@import merge
            # can reach one file from several places) rebinds identical
            # values and is not a collision.
            mod.variable_bindings.each do |name, binding|
              value = binding.value
              existing = scope.variables[name]?
              if existing && existing != value
                error_at(node.line, node.column,
                  "$#{name} is defined both here and in \"#{node.url}\"")
              end
              scope.variables[name] = value
            end
            mod.mixins.each do |name, closure|
              existing = scope.mixins[name]?
              if existing && existing != closure
                error_at(node.line, node.column,
                  "mixin #{name} is defined both here and in \"#{node.url}\"")
              end
              scope.mixins[name] = closure
            end
            mod.functions.each do |name, fn|
              existing = scope.functions[name]?
              if existing && existing != fn
                error_at(node.line, node.column,
                  "function #{name} is defined both here and in \"#{node.url}\"")
              end
              scope.functions[name] = fn
            end
          else
            namespace = ns || default_namespace(node.url)
            unless valid_module_namespace?(namespace)
              if ns
                error_at(node.line, node.column, "module namespace #{namespace.inspect} is not a valid Sass identifier")
              end
              error_at(node.line, node.column,
                "default namespace #{namespace.inspect} is not a valid Sass identifier. Use as to define an explicit namespace.")
            end
            unless @env.declare_module(namespace, mod)
              # Re-declaring the same module under the same namespace is
              # a no-op; a different module is a collision.
              unless @env.module?(namespace).same?(mod)
                error_at(node.line, node.column, "module namespace \"#{namespace}\" is already taken")
              end
            end
          end
        end

        # Members whose name starts with `-` or `_` are private to their
        # module and must never cross a module boundary — that prefix is
        # the only mechanism a partial has to keep helpers off its public
        # surface. `normalize_ident` has already folded `_` to `-`.
        private def export_members(members : Hash(String, V)) : Hash(String, V) forall V
          members.reject { |name, _| name.starts_with?("-") }
        end

        private def default_namespace(url : String) : String
          return url.lchop("sass:") if url.starts_with?("sass:")
          # The URL determines the name even when it resolves to a directory
          # index. `theme` and `theme/_index.scss` name different namespaces.
          File.basename(url).split('.', limit: 2).first.lchop("_")
        end

        private def valid_module_namespace?(name : String) : Bool
          first = name.starts_with?('-') ? name[1]? : name[0]?
          return false if first.nil? || first.ascii_number?
          name.each_char.all? { |char| Scanner.ident_char?(char) }
        end

        private def eval_import(node : Ast::ImportNode) : Nil
          if (@imports += 1) > MAX_IMPORTS
            error_at(node.line, node.column, "stylesheet exceeded #{MAX_IMPORTS} @imports (sheets importing each other repeatedly?)")
          end
          canonical, source = @importer.load(node.url, @path, @path, node.line, node.column, legacy_import: true)
          check_cycle(canonical, node.line, node.column)
          display = @importer.display_path(canonical)
          expr_step(source.bytesize // 32)
          cached = @imported_sheets[canonical]?
          unless cached && cached[0] == source
            cached = @imported_sheets[canonical] = {source, Parser.parse(source, display)}
          end
          sheet = cached[1]

          saved_path = @path
          @path = display
          @load_stack << canonical
          # `@forward` inside the imported sheet only STAGES members as the
          # enclosing module's re-exports (`eval_forward`), so nothing landed
          # in the importer's own scope: `@import "components"` — the classic
          # spelling for a `components/_index.scss` that only `@forward`s its
          # partials — left every forwarded `$var`/mixin/function undefined.
          # dart-sass gives the importing file access to them. Stage the
          # import's forwards into FRESH maps, bind everything it staged, and
          # only then fold them into the enclosing module's re-exports.
          #
          # Fresh maps rather than a before/after diff of the module-wide
          # ones: the diff saw a second import of the same index (another
          # block, a second `@include`, root after nested, or after the
          # importer's own `@forward` of the same partial) as "nothing new"
          # and bound nothing, so `$btn-pad` was undefined on the very
          # pattern #773 set out to fix.
          saved_fwd_vars = @forward_variables
          saved_fwd_mixins = @forward_mixins
          saved_fwd_fns = @forward_functions
          staged_vars = @forward_variables = {} of String => VariableBinding
          staged_mixins = @forward_mixins = {} of String => MixinClosure
          staged_fns = @forward_functions = {} of String => SassFn
          saved_reimported = @reimported_forward_vars
          reimported = @reimported_forward_vars = Set(String).new
          saved_import_config = @import_config
          # dart-sass "implicit configuration": the importer's variables, as
          # they stand when the import runs, configure the `!default`
          # variables of every module the imported sheet `@forward`s.
          @import_config = implicit_import_config
          begin
            # Classic import: evaluated inline in the current scope/sink.
            eval_nodes(sheet.children)
          ensure
            @load_stack.pop
            @path = saved_path
            @import_config = saved_import_config
            @forward_variables = saved_fwd_vars
            @forward_mixins = saved_fwd_mixins
            @forward_functions = saved_fwd_fns
            @reimported_forward_vars = saved_reimported
          end
          bind_imported_forwards(staged_vars, staged_mixins, staged_fns, reimported)
          # Only a root-level import re-exports what it forwarded (dart-sass
          # `importForwards`: nested imports go to `_nestedForwardedModules`
          # and never leave the module), so `.m { @import "components"; }`
          # inside a `@use`d sheet does not publish `$btn-pad` on it.
          if @env.root?
            @forward_variables.merge!(staged_vars)
            @forward_mixins.merge!(staged_mixins)
            @forward_functions.merge!(staged_fns)
          end
        end

        # The variables visible where an `@import` runs, innermost scope
        # winning — dart-sass `Environment#toImplicitConfiguration` walks
        # every enclosing scope, not just the root, so a block-local
        # `.wrap { $btn-pad: 99px; @import "components"; }` configures the
        # forwarded module the same way a global does. Snapshotting only the
        # root missed that override, and `bind_imported_forwards` then wrote
        # the module's `8px` default over the author's block-local value.
        private def implicit_import_config : Hash(String, String)
          chain = [] of Environment
          env : Environment? = @env
          while env
            chain << env
            env = env.parent
          end
          config = {} of String => String
          chain.reverse_each { |scope| config.merge!(scope.variables) }
          expr_tick(config.size) # each file of a chain of imports holds one
          config
        end

        # Bind the members an `@import` staged through its `@forward`s into
        # the importing scope.
        #
        # The CURRENT scope, not the root: a nested import (`.wrap { @import
        # "components"; }`) scopes its members to the block in dart-sass,
        # exactly as this evaluator already scopes the variables of a plain
        # nested import. Binding to the root leaked `$btn-pad` to rules
        # after the block that dart-sass rejects as undefined.
        #
        # `reimported` names the variables that came from a module this
        # compilation had ALREADY loaded. In dart-sass a root assignment to a
        # forwarded variable writes through to the module, so re-importing
        # the module hands back the importer's own latest value. Keep a
        # value already visible to the importer. A name that is absent in
        # the current scope still binds on repeat imports.
        private def bind_imported_forwards(vars : Hash(String, VariableBinding),
                                           mixins : Hash(String, MixinClosure),
                                           fns : Hash(String, SassFn),
                                           reimported : Set(String)) : Nil
          vars.each do |name, binding|
            next if reimported.includes?(name) && @env.lookup_var(name)
            @env.assign_var(name) { binding.value }
          end
          mixins.each { |name, closure| @env.declare_mixin(name, closure) }
          fns.each { |name, fn| @env.declare_function(name, fn) }
        end

        private def check_cycle(canonical : String, line : Int32, column : Int32) : Nil
          return unless @load_stack.includes?(canonical)
          chain = (@load_stack + [canonical]).map { |p| @importer.display_path(p) }.join(" → ")
          error_at(line, column, "circular @use/@import: #{chain}")
        end

        # ---------------------------------------------------------------
        # Template resolution
        # ---------------------------------------------------------------

        # Lenient value resolution: when the template parses as an
        # expression that actually computes (operators / known function
        # calls), evaluate it; otherwise — and on any soft failure — the
        # legacy verbatim path keeps output byte-identical.
        private def resolve_value(template : Ast::TextTemplate) : String
          # A bare `$var` propagates its storage text EXACTLY: "null" must
          # stay "null" (argument passing and `@if $x` depend on it — the
          # splicing path below elides null, which turned a null argument
          # into a truthy empty string), and structural parens of nested
          # lists must survive for later coercion.
          if template.pieces.size == 1 && (ref = template.pieces[0].as?(Ast::VarRef))
            return lookup_var_ref(ref)
          end
          if node = parse_expr(template)
            if Expr.computes?(node, self, force_div: true, amp: true)
              begin
                return value_storage(Expr::Evaluator.new(self, force_div: true).eval(node))
              rescue ex : NamespacedEvalError
                warn_namespaced(template, ex)
              rescue ex : DuplicateKeyError
                error_at(template.line, template.column, ex.message || "Duplicate key")
              rescue SoftEvalError
                # fall through to the verbatim path
              end
            end
          end
          conflicts = @quote_conflicts
          nulls = @null_elisions
          text = collapse_ws(resolve_template(template, allow_vars: true))
          # `'#{"Don't"}'`: only the typed path can re-quote the string.
          # `1px, $null, 2px`: only the typed path drops the null element —
          # the text path leaves an empty `1px, , 2px` member behind.
          if (@quote_conflicts != conflicts || (@null_elisions != nulls && comma_hole?(text))) && (node = parse_expr(template))
            begin
              return value_storage(Expr::Evaluator.new(self, force_div: true).eval(node))
            rescue SoftEvalError
              # keep the verbatim text
            end
          end
          text
        end

        # Declaration-value flavour of `resolve_value`: serializes as CSS
        # rather than as storage text, and reports whether the value was a
        # real null. The text can't carry that on its own — `inspect(null)`
        # legitimately yields the string "null", which must be emitted,
        # while a null-valued variable must omit the declaration.
        private def resolve_decl_value(template : Ast::TextTemplate,
                                       fold_calc : Bool = true) : ResolvedValue
          if node = parse_expr(template)
            if Expr.computes?(node, self, fold_calc: fold_calc, amp: true)
              begin
                value = Expr::Evaluator.new(self, fold_calc: fold_calc).eval(node)
                return ResolvedValue.new(value.to_css, value.is_a?(NullV))
              rescue ex : NamespacedEvalError
                warn_namespaced(template, ex)
              rescue ex : DuplicateKeyError
                error_at(template.line, template.column, ex.message || "Duplicate key")
              rescue SoftEvalError
                # fall through to the verbatim path
              end
            end
          end
          # The verbatim path only has text, where a stored null reads back
          # as "null" (see `value_storage`).
          conflicts = @quote_conflicts
          nulls = @null_elisions
          text = collapse_ws(resolve_template(template, allow_vars: true))
          if (@quote_conflicts != conflicts || (@null_elisions != nulls && comma_hole?(text))) && (node = parse_expr(template))
            begin
              return ResolvedValue.new(Expr::Evaluator.new(self, fold_calc: fold_calc).eval(node).to_css, false)
            rescue SoftEvalError
              # keep the verbatim text
            end
          end
          ResolvedValue.new(text, text == "null")
        end

        # Same lenient policy for `#{...}` bodies, minus the whitespace
        # collapsing (interpolation output is spliced into surrounding
        # text exactly as today when nothing computes).
        #
        # `amp` is set for value contexts (and quoted selector text), where
        # `#{&}` is the parent selector list; in a selector it stays the
        # verbatim `&` that `substitute_parent` rewrites per parent.
        private def resolve_interp(template : Ast::TextTemplate, amp : Bool = false) : String
          if node = parse_expr(template)
            if Expr.computes?(node, self, force_div: true, amp: amp)
              begin
                # `interp_css`, not `to_css`: inside `#{...}` dart-sass
                # unquotes strings at every nesting level, so a list of
                # quoted strings must render `a, b`. `unquote_interp` at the
                # call site only ever handled the single-string case.
                return Expr::Evaluator.new(self, force_div: true).eval(node).interp_css
              rescue ex : NamespacedEvalError
                warn_namespaced(template, ex)
              rescue SoftEvalError
                # fall through to the verbatim path
              end
            end
          end
          unquote_list_interp(resolve_template(template, allow_vars: true))
        end

        # The verbatim path substitutes a variable's STORAGE text, which
        # keeps strings quoted — correct for a value context, wrong inside
        # `#{...}`. `#{$stack}` for `$stack: ("a", "b")` has to render
        # `a, b`; the stored `"a", "b"` produced `content: ""a", "b""`.
        # Only a text that round-trips exactly through a list is rewritten,
        # so every other verbatim substitution stays byte-identical.
        # (A lone quoted string is already handled by `unquote_interp`.)
        private def unquote_list_interp(text : String) : String
          return text unless text.includes?('"') || text.includes?('\'')
          value = Expr.coerce(text)
          return text unless value.is_a?(ListV)
          return text unless value.to_css == text
          value.interp_css
        end

        private alias PreludeAtom = Char | Ast::VarRef | Ast::Interp

        private record MediaRangeFrame, start : Int32, comparisons : Array(Int32)?

        # Split media range operands before substitution so the expression
        # evaluator can still distinguish a variable from a literal (as in
        # `$width / 2` versus `3/2`). Keep separators and other queries intact.
        private def evaluate_media_ranges(template : Ast::TextTemplate) : Ast::TextTemplate
          return template unless template.pieces.any? { |p| p.is_a?(String) && p.matches?(/[<>=]/) }

          atoms = [] of PreludeAtom
          template.pieces.each do |piece|
            if piece.is_a?(String)
              piece.each_char { |char| atoms << char }
            else
              atoms << piece
            end
          end

          frames = [] of MediaRangeFrame
          pieces = [] of Ast::Piece
          quote : Char? = nil
          skip_next = false
          cursor = 0
          atoms.each_with_index do |atom, index|
            if skip_next
              skip_next = false
              next
            end
            next unless atom.is_a?(Char)
            if atom == '\\'
              skip_next = true
              next
            elsif quote
              quote = nil if atom == quote
              next
            end

            case atom
            when '"', '\''
              quote = atom
            when '(', '['
              previous = index > 0 ? atoms[index - 1].as?(Char) : nil
              # Function arguments and brackets have their own expression
              # syntax. Only query parentheses can introduce a range.
              condition = atom == '(' && !Scanner.ident_char?(previous) &&
                          (frames.empty? || !frames.last.comparisons.nil?)
              frames << MediaRangeFrame.new(index + 1, condition ? [] of Int32 : nil)
            when ':'
              if frame = frames.last?
                frames[-1] = MediaRangeFrame.new(frame.start, nil)
              end
            when '<', '>', '='
              if comparisons = frames.last?.try(&.comparisons)
                if atom == '=' && atoms[index + 1]? == '='
                  frames[-1] = MediaRangeFrame.new(frames.last.start, nil)
                else
                  comparisons << index
                end
                skip_next = atoms[index + 1]? == '='
              end
            when ')', ']'
              next unless frame = frames.pop?
              next unless (comparisons = frame.comparisons) && comparisons.size.in?(1..2) && frame.start >= cursor
              cursor = append_media_range(pieces, atoms, template, frame.start, comparisons + [index], cursor)
            end
          end
          return template if cursor == 0
          append_prelude_atoms(pieces, atoms, cursor, atoms.size)
          Ast::TextTemplate.new(pieces, template.line, template.column)
        end

        # Leave spaces and comparison signs outside the SassScript operands.
        private def append_media_range(pieces : Array(Ast::Piece), atoms : Array(PreludeAtom), template : Ast::TextTemplate,
                                       start : Int32, ends : Array(Int32), cursor : Int32) : Int32
          ends.each do |stop|
            while start < stop && atoms[start].as?(Char).try(&.ascii_whitespace?)
              start += 1
            end
            finish = stop
            while finish > start && atoms[finish - 1].as?(Char).try(&.ascii_whitespace?)
              finish -= 1
            end
            append_prelude_atoms(pieces, atoms, cursor, start)
            operand = [] of Ast::Piece
            append_prelude_atoms(operand, atoms, start, finish)
            pieces << resolve_decl_value(Ast::TextTemplate.new(operand, template.line, template.column)).text
            cursor = finish
            start = stop + 1
            start += 1 if (atoms[stop] == '<' || atoms[stop] == '>') && atoms[start]? == '='
          end
          cursor
        end

        private def append_prelude_atoms(pieces : Array(Ast::Piece), atoms : Array(PreludeAtom),
                                         start : Int32, stop : Int32) : Nil
          buf = String::Builder.new
          (start...stop).each do |index|
            atom = atoms[index]
            if atom.is_a?(Char)
              buf << atom
            else
              pieces << buf.to_s unless buf.empty?
              buf = String::Builder.new
              pieces << atom
            end
          end
          pieces << buf.to_s unless buf.empty?
        end

        # At-rule preludes evaluate expressions inside feature
        # values — the `(feature: VALUE)` spans of @media/@supports —
        # so `@media (min-width: map-get($bp, md))` and breakpoint
        # arithmetic work (dart-sass parity) while the query structure
        # itself stays verbatim.
        private def resolve_prelude(template : Ast::TextTemplate, name : String) : String
          # CSS math inside a feature test is part of the syntax being tested.
          fold_calc = !name.in?("supports", "import")
          segments = [] of {Bool, Ast::TextTemplate} # {is_value, sub-template}
          current = [] of Ast::Piece
          buf = String::Builder.new
          buf_size = 0
          in_value = false
          value_depth = 0
          depth = 0
          supports_depth = name == "supports" ? 0 : nil
          custom_property_depth : Int32? = nil
          style_depth : Int32? = nil

          template.pieces.each do |piece|
            unless piece.is_a?(String)
              if piece.is_a?(Ast::VarRef) && (style_depth || (in_value && value_depth == custom_property_depth))
                literal = piece.lexeme
                buf << literal
                buf_size += literal.size
                next
              end
              if buf_size > 0
                current << buf.to_s
                buf = String::Builder.new
                buf_size = 0
              end
              current << piece
              next
            end
            chars = piece.chars
            i = 0
            while i < chars.size
              c = chars[i]
              case c
              when '"', '\''
                quote = c
                buf << c
                buf_size += 1
                i += 1
                while i < chars.size
                  sc = chars[i]
                  buf << sc
                  buf_size += 1
                  if sc == '\\' && i + 1 < chars.size
                    i += 1
                    buf << chars[i]
                    buf_size += 1
                  elsif sc == quote
                    break
                  end
                  i += 1
                end
              when '('
                depth += 1
                # Container style tests take CSS tokens. Explicit
                # interpolation still works inside their condition.
                if name == "container" && !in_value && !style_depth && prelude_function?(chars, i, "style")
                  style_depth = depth
                end
                import_supports = name == "import" && depth == 1 && prelude_function?(chars, i, "supports")
                supports_depth = depth if import_supports
                if supports_depth && !in_value && (import_supports || i == 0 || !Scanner.ident_char?(chars[i - 1])) &&
                   custom_property_test?(chars, i + 1)
                  custom_property_depth = depth
                end
                buf << c
                buf_size += 1
              when ')'
                if in_value && depth == value_depth
                  # Close the value span before this paren.
                  if buf_size > 0
                    current << buf.to_s
                    buf = String::Builder.new
                    buf_size = 0
                  end
                  segments << {depth != custom_property_depth, Ast::TextTemplate.new(current, template.line, template.column)}
                  current = [] of Ast::Piece
                  in_value = false
                end
                custom_property_depth = nil if depth == custom_property_depth
                supports_depth = nil if depth == supports_depth
                style_depth = nil if depth == style_depth
                depth -= 1
                buf << c
                buf_size += 1
              when ':'
                buf << c
                buf_size += 1
                if !style_depth && !in_value && depth >= 1
                  # Keep the whitespace after ':' on the verbatim side so
                  # original spacing survives when nothing computes.
                  while i + 1 < chars.size && chars[i + 1].ascii_whitespace?
                    i += 1
                    buf << chars[i]
                    buf_size += 1
                  end
                  current << buf.to_s if buf_size > 0
                  buf = String::Builder.new
                  buf_size = 0
                  segments << {false, Ast::TextTemplate.new(current, template.line, template.column)}
                  current = [] of Ast::Piece
                  in_value = true
                  value_depth = depth
                end
              else
                buf << c
                buf_size += 1
              end
              i += 1
            end
          end
          current << buf.to_s if buf_size > 0
          segments << {false, Ast::TextTemplate.new(current, template.line, template.column)} unless current.empty?

          text = String.build do |io|
            segments.each do |is_value, sub|
              # Feature values render like declaration values (CSS text,
              # not storage text) — the storage spellings `(10px,)` and
              # `(a b), (c d)` must not leak into a media query.
              io << (is_value ? resolve_decl_value(sub, fold_calc: fold_calc).text : resolve_template(sub, allow_vars: true))
            end
          end
          collapse_ws(text)
        end

        private def prelude_function?(chars : Array(Char), opener : Int32, name : String) : Bool
          start = opener - name.size
          start >= 0 && (start == 0 || !Scanner.ident_char?(chars[start - 1])) &&
            chars[start...opener].join.compare(name, case_insensitive: true) == 0
        end

        private def custom_property_test?(chars : Array(Char), start : Int32) : Bool
          while chars[start]?.try(&.ascii_whitespace?)
            start += 1
          end
          chars[start]? == '-' && chars[start + 1]? == '-'
        end

        # Serializes a computed value for storage in a variable or a
        # declaration. Null and the empty list keep parseable spellings
        # so they survive the string round-trip.
        private def value_storage(value : Value) : String
          value.inspect_css(storage: true)
        end

        # Text to emit for a declaration value, plus whether it was a real
        # null (see `resolve_decl_value`).
        private record ResolvedValue, text : String, null_value : Bool

        # ---------------------------------------------------------------
        # Expr::Host — services for expression evaluation
        # ---------------------------------------------------------------

        # :nodoc:
        def expr_var(name : String, ns : String?) : String
          if ns
            mod = @env.module?(ns)
            raise NamespacedEvalError.new("there is no module namespace \"#{ns}\"") unless mod
            value = mod.variable?(Sass.normalize_ident(name)) ||
                    raise NamespacedEvalError.new("undefined variable: \"#{ns}.$#{name}\"")
          else
            value = @env.lookup_var(name) ||
                    raise SoftEvalError.new("undefined variable: \"$#{name}\"")
          end
          count_value(value, name)
        end

        # :nodoc:
        def expr_parent_selectors : Array(String)?
          @parent_selectors || @at_root_parents
        end

        # sass:meta functions that need evaluator state (scopes, mixins,
        # @content) and therefore can't live in the static builtin tables.
        META_HOST_FNS = %w[variable-exists global-variable-exists
          function-exists mixin-exists content-exists get-function call keywords]

        # :nodoc: — see Expr::Host#expr_keywords.
        def expr_keywords(name : String, var_ns : String?, call_ns : String?) : Value?
          return if var_ns # a module variable is never an arglist
          norm = Sass.normalize_ident(name)
          # Only when the call actually resolves to the meta built-in.
          return unless host_meta_fn?(call_ns, "keywords")
          stored = @env.lookup_var(KEYWORDS_VAR_PREFIX + norm)
          unless stored
            raise SoftEvalError.new("keywords(): $#{name} is not an argument list")
          end
          @keywords_accessed << norm
          Expr.coerce(stored).as?(MapV) || MapV.new([] of MapEntry)
        end

        # :nodoc:
        def expr_call(ns : String?, name : String, args : Array(Value),
                      kwargs : Hash(String, Value)) : Value?
          norm = Sass.normalize_ident(name)
          if host_meta_fn?(ns, norm)
            begin
              return call_meta_host_fn(norm, args, kwargs)
            rescue ex : NamespacedEvalError
              raise ex
            rescue ex : SoftEvalError
              # Same policy as every other namespaced builtin: a failure
              # inside `meta.…` must not fall back to verbatim CSS.
              raise NamespacedEvalError.new(ex.message || "call failed") if ns
              raise ex
            end
          end
          if ns
            mod = @env.module?(ns)
            raise NamespacedEvalError.new("there is no module namespace \"#{ns}\"") unless mod
            fn = mod.functions[norm]? ||
                 raise NamespacedEvalError.new("undefined function: \"#{ns}.#{name}\"")
            begin
              invoke_fn(fn, name, args, kwargs)
            rescue ex : NamespacedEvalError
              raise ex
            rescue ex : SoftEvalError
              # A failure *inside* a namespaced built-in (`math.div(1px, 0)`,
              # `math.percentage(1px)`, …) must not fall back either — the
              # fallback emits `math.div(1px, 0)` as a CSS value.
              raise NamespacedEvalError.new(ex.message || "call failed")
            end
          elsif fn = @env.lookup_function(norm)
            invoke_fn(fn, name, args, kwargs)
          elsif builtin = Builtins::GLOBAL_FNS[norm]?
            count_result(builtin.call(args, kwargs))
          end
        rescue ShapeMismatch
          # A CSS-shadowing built-in declining this call shape. Answering
          # nil reconstructs just this call as verbatim CSS and leaves the
          # rest of the declaration evaluating normally.
          nil
        end

        private def invoke_fn(fn : SassFn, name : String, args : Array(Value),
                              kwargs : Hash(String, Value)) : Value
          case fn
          in FunctionClosure
            call_user_function(fn, name, args, kwargs)
          in Builtins::Fn
            count_result(fn.call(args, kwargs))
          end
        end

        # What a built-in returns took it at least that long to build.
        private def count_result(value : Value) : Value
          case value
          when Str, Raw then expr_step(value.text.bytesize // 32)
          when ListV    then expr_step(value.items.size)
          when MapV     then expr_step(value.entries.size)
          end
          value
        end

        # :nodoc:
        def expr_known_fn?(ns : String?, name : String) : Bool
          # Namespaced calls always count as computing — a missing module
          # or function then soft-fails (lenient: verbatim, strict: loud).
          return true if ns
          norm = Sass.normalize_ident(name)
          !@env.lookup_function(norm).nil? || Builtins::GLOBAL_FNS.has_key?(norm) ||
            META_HOST_FNS.includes?(norm)
        end

        # :nodoc:
        def expr_scoped_fn?(name : String) : Bool
          !@env.lookup_function(name).nil?
        end

        # True when this call resolves to a host-backed sass:meta function:
        # the legacy global spelling (unless shadowed by a user @function)
        # or a namespaced call whose namespace is the built-in meta module.
        private def host_meta_fn?(ns : String?, norm : String) : Bool
          return false unless META_HOST_FNS.includes?(norm)
          if ns
            mod = @env.module?(ns)
            !mod.nil? && mod.same?(BUILTIN_MODULES["meta"]?)
          else
            @env.lookup_function(norm).nil?
          end
        end

        private def call_meta_host_fn(norm : String, args : Array(Value),
                                      kwargs : Hash(String, Value)) : Value
          case norm
          when "content-exists"
            unless args.empty? && kwargs.empty?
              raise SoftEvalError.new("content-exists() takes no arguments")
            end
            return BoolV.new(!@content.nil?)
          when "get-function"
            return meta_get_function(args, kwargs)
          when "call"
            return meta_call(args, kwargs)
          when "keywords"
            # The VarE fast path in Expr's eval_call handles the real
            # `keywords($args)` shape; anything else isn't an arglist.
            raise SoftEvalError.new("keywords() expects an argument-list variable ($args)")
          end
          raise SoftEvalError.new("#{norm}() takes one argument, $name") unless args.size <= 1
          kwargs.each_key do |key|
            next if key == "name"
            next if key == "module" && norm != "variable-exists"
            raise SoftEvalError.new("#{norm}(): no parameter named $#{key}")
          end
          value = args[0]? || kwargs["name"]?
          member =
            case value
            when Str then value.text
            when Raw then value.text
            else
              raise SoftEvalError.new("#{norm}() expects a string, got #{value.try(&.to_css).inspect}")
            end
          member = Sass.normalize_ident(member.lchop('$'))
          if mod_arg = kwargs["module"]?
            mod = @env.module?(module_arg_text(mod_arg))
            raise SoftEvalError.new("#{norm}(): no module named #{mod_arg.to_css.inspect}") unless mod
            exists =
              case norm
              when "global-variable-exists" then mod.variable_bindings.has_key?(member)
              when "function-exists"        then mod.functions.has_key?(member)
              else # mixin-exists
                mod.mixins.has_key?(member)
              end
            return BoolV.new(exists)
          end
          exists =
            case norm
            when "variable-exists"
              !@env.lookup_var(member).nil?
            when "global-variable-exists"
              @env.root.variables.has_key?(member)
            when "function-exists"
              !named_function(member).nil?
            else # mixin-exists
              !@env.lookup_mixin(member).nil?
            end
          BoolV.new(exists)
        end

        # Resolves a function name the way a call site would: user
        # @functions win, then the host-backed meta functions (wrapped so
        # they are first-class values for get-function/call), then the
        # global builtins.
        private def named_function(norm : String) : SassFn?
          if fn = @env.lookup_function(norm)
            return fn
          end
          if META_HOST_FNS.includes?(norm)
            return Builtins::Fn.new { |a, k| call_meta_host_fn(norm, a, k) }
          end
          Builtins::GLOBAL_FNS[norm]?
        end

        private def meta_get_function(args : Array(Value), kwargs : Hash(String, Value)) : Value
          if kwargs["css"]?.try(&.truthy?)
            raise SoftEvalError.new("get-function($css: true) is not supported")
          end
          value = args[0]? || kwargs["name"]?
          name =
            case value
            when Str then value.text
            when Raw then value.text
            else
              raise SoftEvalError.new("get-function() expects a function name string")
            end
          norm = Sass.normalize_ident(name)
          fn = if mod_name = kwargs["module"]?
                 mod = @env.module?(module_arg_text(mod_name))
                 raise SoftEvalError.new("get-function(): no module named #{mod_name.to_css.inspect}") unless mod
                 mod.functions[norm]?
               else
                 named_function(norm)
               end
          raise SoftEvalError.new("get-function(): no function named #{name.inspect}") unless fn
          FnRefV.new(norm, fn)
        end

        private def module_arg_text(value : Value) : String
          value.is_a?(Str) ? value.text : value.to_css
        end

        private def meta_call(args : Array(Value), kwargs : Hash(String, Value)) : Value
          ref = args[0]?
          raise SoftEvalError.new("call() expects a function reference") unless ref
          rest = args[1..]
          name =
            case ref
            when FnRefV
              return invoke_fn(ref.fn, ref.name, rest, kwargs)
            when Str
              # Legacy spelling: call("name", args...).
              ref.text
            when Raw
              # A reference that round-tripped through string storage
              # degrades to its `get-function("name")` spelling
              # (`$f: get-function("darken"); call($f, …)`) — re-resolve
              # it by name.
              match = ref.text.match(/\Aget-function\(\s*"([^"]*)"\s*\)\z/)
              raise SoftEvalError.new("call() expects a function reference, got #{ref.to_css.inspect}") unless match
              match[1]
            else
              raise SoftEvalError.new("call() expects a function reference, got #{ref.to_css.inspect}")
            end
          norm = Sass.normalize_ident(name)
          fn = named_function(norm)
          raise SoftEvalError.new("call(): no function named #{name.inspect}") unless fn
          invoke_fn(fn, norm, rest, kwargs)
        end

        # :nodoc:
        def expr_interp(template : Ast::TextTemplate) : String
          unquote_interp(resolve_interp(template, amp: true))
        end

        private def resolve_template(template : Ast::TextTemplate, allow_vars : Bool) : String
          pieces = template.pieces
          # Quote state of the text so far: `[data-x="#{&}"]` interpolates
          # the parent list into a string, which is never a parent
          # reference.
          quote : Char? = nil
          String.build do |io|
            pieces.each_with_index do |piece, idx|
              case piece
              in String
                io << piece
                esc = false
                piece.each_char do |ch|
                  if esc
                    esc = false
                  elsif ch == '\\'
                    esc = true
                  elsif quote.nil? && (ch == '"' || ch == '\'')
                    quote = ch
                  elsif ch == quote
                    quote = nil
                  end
                end
              in Ast::VarRef
                unless allow_vars
                  error_at(piece.line, piece.column,
                    "variables aren't allowed here (use \#{#{piece.lexeme}} interpolation)")
                end
                if keyword_label?(pieces, idx)
                  io << piece.lexeme
                else
                  # A null variable substitutes as nothing. Storage spells
                  # it "null" (see `value_storage`), and that spelling must
                  # not leak into a selector or value as literal text — the
                  # optional-modifier idiom `.btn#{$mod}` with `$mod: null`
                  # has to yield `.btn`, not `.btnnull`.
                  var_text = lookup_var_ref(piece)
                  if var_text == "null"
                    @null_elisions += 1
                  else
                    io << var_display_text(var_text)
                    count_piece(var_text, io)
                  end
                end
              in Ast::Interp
                spliced = unquote_interp(resolve_interp(piece.inner, amp: allow_vars || !quote.nil?))
                @quote_conflicts += 1 if quote && Str.contains_unescaped?(spliced, quote)
                io << spliced
                count_piece(spliced, io)
              end
            end
          end
        end

        # `piece` added to the text built in `io` (see MAX_VALUE_SIZE).
        private def count_piece(piece : String, io : String::Builder) : Nil
          too_large if io.bytesize > MAX_VALUE_SIZE
          expr_step(piece.bytesize // 32)
        end

        # True when this `$name` is a keyword-argument label (`f($x: 1)`)
        # rather than a variable reference. The typed path binds it as a
        # kwarg; when that path declines — unknown function, or a builtin
        # that doesn't take keyword arguments — the verbatim fallback has
        # to reproduce the label as written. Substituting instead either
        # emits garbage (`str-slice("ab", 99: 2)` when a variable of that
        # name happens to exist) or raises a bogus "undefined variable"
        # for a name the author never used as a variable.
        private def keyword_label?(pieces : Array(Ast::Piece), idx : Int32) : Bool
          nxt = pieces[idx + 1]?
          nxt.is_a?(String) && nxt.lstrip.starts_with?(':')
        end

        # dart-sass semantics: `#{...}` substitutes the UNQUOTED value of a
        # string — `$q: "x"` interpolates as `x`, never `"x"` (a quoted
        # substitution terminates the surrounding string early and ships
        # invalid CSS, e.g. `content: "say "x""`). Only a result that is one
        # complete quoted string unquotes; anything else — already unquoted,
        # or multiple tokens like `"a" "b"` — passes through verbatim.
        private def unquote_interp(text : String) : String
          return text if text.size < 2
          quote = text[0]
          return text unless quote == '"' || quote == '\''
          return text unless text[-1] == quote
          inner = text[1..-2]
          i = 0
          while i < inner.size
            c = inner[i]
            if c == '\\'
              i += 2
              next
            end
            # An unescaped same-quote char inside means this is not ONE
            # quoted string ("a" + "b" territory) — leave it alone.
            return text if c == quote
            i += 1
          end
          inner
        end

        # Storage text is `inspect_css` — nested unbracketed lists carry
        # structural parens (`(inset 0 1px #fff), (0 1px #000)`) and a
        # single-element comma list spells itself `(10px,)` so they
        # survive the string round-trip. Those spellings are NOT valid
        # CSS, so a verbatim `$var` substitution must render such values
        # with `to_css` instead. Every other storage text (including
        # verbatim never-computed source) passes through untouched, which
        # is what keeps plain-CSS output byte-identical.
        private def var_display_text(storage : String) : String
          precise = Number.precise_spelling?(storage)
          empty_marker = Expr.empty_collection_marker?(storage)
          bracketed_comma = storage.includes?(",]")
          return storage unless precise || empty_marker || bracketed_comma || storage.includes?('(') || storage.includes?("null")
          value = Expr.coerce(storage)
          # Full-precision storage numbers print in CSS's ten digits.
          return value.to_css if precise && !value.is_a?(MapV)
          return value.inspect_css if empty_marker && value.is_a?(MapV)
          # Storage also keeps a list's null members (`append(null, 1px)`
          # stores `null 1px`); CSS output drops them.
          if value.is_a?(ListV) &&
             (empty_marker || bracketed_comma || value.items.any? { |i| (i.is_a?(ListV) && !i.bracketed) || i.is_a?(NullV) } ||
             (value.sep == ListV::Sep::Comma && value.items.size == 1))
            value.to_css
          else
            storage
          end
        end

        # True when eliding a null variable left an empty comma-list member
        # behind (`1px, , 2px`, `, 2px`). Space lists need no repair: the
        # whitespace collapse already closes their gap.
        private def comma_hole?(text : String) : Bool
          text.starts_with?(',') || text.ends_with?(',') || text.includes?(", ,") || text.includes?(",,")
        end

        private def lookup_var_ref(ref : Ast::VarRef) : String
          if ns = ref.namespace
            mod = @env.module?(ns)
            error_at(ref.line, ref.column, "there is no module namespace \"#{ns}\"") unless mod
            value = mod.variable?(Sass.normalize_ident(ref.name)) ||
                    error_at(ref.line, ref.column, "undefined variable: \"#{ns}.$#{ref.name}\"")
          else
            value = @env.lookup_var(ref.name) ||
                    error_at(ref.line, ref.column, "undefined variable: \"$#{ref.name}\"")
          end
          count_value(value, ref.name, ref.line, ref.column)
        end

        # Collapse whitespace between tokens, preserving quoted strings
        # and whitespace that belongs to an escape.
        private def collapse_ws(text : String) : String
          chars = text.chars
          result = String.build do |io|
            emitted = false
            pending = false
            i = 0
            while i < chars.size
              c = chars[i]
              if c.ascii_whitespace?
                pending = true
              else
                io << ' ' if pending && emitted
                pending = false
                io << c
                case c
                when '"', '\''
                  i += 1
                  while i < chars.size
                    sc = chars[i]
                    io << sc
                    if sc == '\\' && i + 1 < chars.size
                      i += 1
                      io << chars[i]
                    elsif sc == c
                      break
                    end
                    i += 1
                  end
                when '\\'
                  stop = Scanner.css_escape_end(chars, i)
                  while i + 1 < stop
                    i += 1
                    io << chars[i]
                  end
                end
                emitted = true
              end
              i += 1
            end
          end
          result
        end

        private def error_at(line : Int32, column : Int32, message : String) : NoReturn
          raise SyntaxError.new(message, @path, line, column)
        end

        private def count_call(name : String, line : Int32, column : Int32) : Nil
          return if (@calls += 1) <= MAX_CALLS
          error_at(line, column, "stylesheet exceeded #{MAX_CALLS} calls at #{name} (runaway recursion?)")
        end

        # `value` on its way out of a variable (see MAX_VALUE_SIZE).
        private def count_value(value : String, name : String, line : Int32? = nil, column : Int32? = nil) : String
          @read_bytes += value.bytesize
          check_value(value, name, line || @statement.try(&.line) || 1, column || @statement.try(&.column) || 1)
        end

        private def check_value(value : String, name : String, line : Int32, column : Int32) : String
          if value.bytesize > MAX_VALUE_SIZE
            error_at(line, column, "the value of $#{name} is too large (runaway loop?)")
          elsif @assigned_bytes > MAX_ASSIGNED_BYTES
            error_at(line, column, "variables are set too often, last $#{name} (runaway loop?)")
          elsif @read_bytes > MAX_READ_BYTES
            error_at(line, column, "variables are read too often, last $#{name} (runaway loop?)")
          end
          value
        end

        # Work done evaluating an expression, or one statement (see MAX_STEPS).
        # What makes text counts one per 32 bytes.
        def expr_step(count : Int) : Nil
          runaway("stylesheet takes too many steps to evaluate (runaway loop?)") if (@steps += count) > MAX_STEPS
          expr_tick(count)
        end

        # Reading a stored value back. A map of icons is read whole for each
        # icon, so this counts toward no limit but the clock and the heap.
        def expr_tick(count : Int) : Nil
          return if (@ticks += count) < @next_check
          @next_check = @ticks + CHECK_EVERY
          runaway("stylesheet takes more than #{MAX_COMPILE_TIME.total_minutes.to_i} minutes to compile (runaway loop?)") if @started.elapsed > MAX_COMPILE_TIME
          runaway("stylesheet takes more than #{MAX_HEAP_GROWTH // 1_000_000_000} GB of memory to compile (runaway loop?)") if GC.stats.heap_size.to_u64 > @heap_before + MAX_HEAP_GROWTH
        end

        # Before `bytes` of text are built in one go (see MAX_VALUE_SIZE).
        def expr_grow(bytes : Int) : Nil
          too_large if bytes > MAX_VALUE_SIZE
          expr_step(bytes // 32)
        end

        private def too_large : NoReturn
          runaway("a value or selector is too large, over #{MAX_VALUE_SIZE // 1_000_000} MB (runaway loop?)")
        end

        def expr_enter : Nil
          runaway("calls, blocks and expressions are nested too deeply (runaway recursion?)") if (@eval_depth += 1) > MAX_EVAL_DEPTH
        end

        def expr_leave : Nil
          @eval_depth -= 1
        end

        # `node` on its way into the stylesheet (see MAX_OUTPUT_BYTES), counted
        # as its text, which exists three times by the time it is written, and
        # the memory of the node itself. Each at-rule around it indents its
        # lines: two, or one for each selector of a rule and one more.
        private def written(node : T) : T forall T
          lines = node.is_a?(Css::Rule) ? node.selectors.size + 1 : 2
          @output_bytes += node.text_size.to_i64 * 3 + @at_frames.size.to_i64 * lines * 6 + 100
          expr_step(node.text_size // 32)
          runaway("stylesheet writes more than #{MAX_OUTPUT_BYTES // 1_000_000} MB of CSS (runaway loop?)") if @output_bytes > MAX_OUTPUT_BYTES
          node
        end

        def runaway(message : String) : NoReturn
          error_at(@statement.try(&.line) || 1, @statement.try(&.column) || 1, message)
        end

        # One tick of the shared loop budget (see MAX_LOOP_ITERATIONS).
        private def count_loop_iteration(line : Int32, column : Int32) : Nil
          @loop_iterations += 1
          return if @loop_iterations <= MAX_LOOP_ITERATIONS
          error_at(line, column,
            "stylesheet exceeded #{MAX_LOOP_ITERATIONS} total @for/@each/@while iterations " \
            "(runaway loop bounds?)")
        end

        # A namespaced reference that fails still takes the documented lenient
        # fallback (see the `math.div` passthrough spec), but the fallback
        # splices `math.div(1px, 0)` into the stylesheet — and no CSS function
        # name may contain a `.`, so that declaration is dead on arrival in
        # every browser. Leniency exists to preserve *valid* CSS the compiler
        # doesn't model (`-webkit-…()`, `progid:…`), which is never namespaced,
        # so this particular fallback is always a silent breakage: say so.
        private def warn_namespaced(template : Ast::TextTemplate, ex : NamespacedEvalError) : Nil
          message = ex.message || ""
          message = "#{message[0, 500]}…" if message.size > 500 # it quotes the value
          return unless show_message?(message, template.line, template.column)
          Logger.warn "Sass: #{@path}:#{template.line}:#{template.column}: " \
                      "#{message} — emitted as literal text, which is not valid CSS."
        end
      end
    end
  end
end
