# @extend support: selector-level extension applied as a post-pass over
# the flat CSS tree, plus %placeholder scrubbing.
#
# Subset semantics (documented in features/sass.md):
# - Targets must be simple selectors (`.class`, `%placeholder`, `#id`,
#   `tag`, `:pseudo`); a compound or complex target never matches.
# - Extension removes the target from its compound and unifies the
#   extender's final compound with what remains; the extender's ancestor
#   compounds are prepended after the extended selector's own prefix.
#   dart-sass additionally "weaves" both prefix orders — hwaro emits the
#   first order only.
# - Extends apply document-wide. dart-sass scopes them per module and
#   forbids crossing @media boundaries; hand-written stylesheets don't
#   hit the difference, and erring on the side of applying keeps the
#   extended styles present rather than silently absent.
#
# Selector text here is fully resolved output text (interpolation and `&`
# already substituted), so parsing is a light tokenization — compounds
# split on combinators/whitespace, simple selectors split on sigils —
# with quotes, attribute brackets, and pseudo-class parens consumed as
# units.

require "./css"
require "./parser"

module Hwaro
  module Assets
    module Sass
      module Extend
        extend self

        SELECTOR_PSEUDOS = {"not", "is", "where", "has", "matches", "any", "-webkit-any", "-moz-any",
                            "host", "host-context", "slotted", "current"}
        NTH_PSEUDOS         = {"nth-child", "nth-last-child"}
        NTH_SELECTOR_CLAUSE = /\A(.+?\s+of)\b\s*(.+)\z/i
        MAX_PSEUDO_DEPTH    = 256
        # `:not(:not(…))` levels an `@extend` looks into. Each one writes out
        # everything inside it again: 500 levels took 14 seconds.
        MAX_EXTEND_DEPTH = 32

        # One `@extend` directive: the extending rule's resolved selectors,
        # one target selector, and the location for error reporting.
        record Request, extenders : Array(String), target : String,
          optional : Bool, path : String, line : Int32, column : Int32,
          # Line-break flags of the extending rule's selector list —
          # additions carry the extender's own line structure into the
          # extended rule (dart-sass: `.x,\n.y { @extend .t }` emits
          # `.t, .x,\n.y`). May be shorter than `extenders`; missing
          # entries read false.
          breaks : Array(Bool) = [] of Bool

        # One parsed piece of a complex selector.
        record Compound, simples : Array(String)
        record Combinator, text : String
        alias Item = Compound | Combinator

        # nil when `selector` does not contain `target` as a complete
        # simple selector; otherwise every extension of `selector` by
        # `extenders` (possibly empty when no extender unifies — the
        # target still counts as found).
        # Each result pairs the added selector with the index of the
        # extender that produced it (-1 for a pseudo-argument extension,
        # which rewrites the extended selector itself) so the caller can
        # carry the extender's line-break flag.
        def extend_selector(selector : String, target : String,
                            extenders : Array(String), depth : Int32 = 0) : Array({String, Int32})?
          items = parse_items(selector)
          return unless items
          found = false
          results = [] of {String, Int32}
          # Every pseudo-argument extension lands in ONE rewritten selector
          # (`.w:not(.a):not(.a)` gets both `:not()`s extended together), so
          # the caller can fold later requests into it without dropping one.
          pseudo_items = items.dup
          pseudo_at : Int32? = nil
          items.each_with_index do |item, idx|
            next unless item.is_a?(Compound)
            if slot = item.simples.index(target)
              found = true
              rest = item.simples.dup
              rest.delete_at(slot)
              extenders.each_with_index do |ext_sel, ext_i|
                ext_items = parse_items(ext_sel)
                next unless ext_items
                last = ext_items.last?
                next unless last.is_a?(Compound)
                merged = unify_compound(last.simples, rest)
                next unless merged
                prefix = merge_prefixes(items[0...idx], ext_items[0...-1])
                new_items = prefix + [Compound.new(merged).as(Item)] + items[idx + 1..]
                results << {serialize_items(new_items), ext_i}
              end
            end
            # A target inside a selector pseudo-class argument
            # (`:is(.b)`, `:not(.b)`) extends the argument list itself:
            # `:is(.b)` extended by `.c` → `:is(.b, .c)` (dart-sass
            # semantics for selector pseudos).
            item.simples.each_with_index do |simple, si|
              extended = extend_pseudo_args(simple, target, extenders, depth)
              next unless extended
              found = true
              next if extended == simple
              new_simples = pseudo_items[idx].as(Compound).simples.dup
              new_simples[si] = extended
              pseudo_items[idx] = Compound.new(new_simples)
              pseudo_at ||= results.size
            end
          end
          if at = pseudo_at
            results.insert(at, {serialize_items(pseudo_items), -1})
          end
          found ? results : nil
        end

        # Every simple selector `extend_selector` compares with a target:
        # those of `selector`, and of its selector pseudos' arguments.
        def simple_selectors(selector : String, depth : Int32 = 0) : Array(String)
          found = [] of String
          parse_items(selector).try &.each do |item|
            next unless item.is_a?(Compound)
            item.simples.each do |simple|
              found << simple
              next unless depth < MAX_EXTEND_DEPTH && (parts = selector_pseudo_parts(simple))
              Parser.split_top_level_commas(parts[2]).each { |arg| found.concat(simple_selectors(arg.strip, depth + 1)) }
            end
          end
          found
        end

        # nil when `simple` is not a pseudo whose argument list contains
        # the target; otherwise the pseudo with every extension appended
        # to its argument list (unchanged text when nothing unified).
        private def extend_pseudo_args(simple : String, target : String,
                                       extenders : Array(String), depth : Int32) : String?
          return unless depth < MAX_EXTEND_DEPTH && (parts = selector_pseudo_parts(simple))
          _, prefix, inner = parts
          args = Parser.split_top_level_commas(inner).map(&.strip).reject(&.empty?)
          found = false
          expanded = [] of String
          additions = [] of String
          seen = args.to_set
          args.each do |arg|
            expanded << arg
            results = extend_selector(arg, target, extenders, depth + 1)
            next unless results
            found = true
            # Placeholder arms will disappear from the output. Put their
            # replacements at the same position among the surviving arms.
            destination = target.starts_with?('%') ? expanded : additions
            results.each do |(sel, _)|
              destination << sel if seen.add?(sel)
            end
          end
          return unless found
          prefix + (expanded + additions).join(", ") + ")"
        end

        private def selector_pseudo_parts(simple : String) : {String, String, String}?
          return unless simple.starts_with?(':') && simple.ends_with?(')') && (open = simple.index('('))

          start = simple.starts_with?("::") ? 2 : 1
          name = simple[start...open].downcase
          prefix = simple[0..open]
          inner = simple[(open + 1)...-1]
          if SELECTOR_PSEUDOS.includes?(name)
            {name, prefix, inner}
          elsif NTH_PSEUDOS.includes?(name) && (clause = NTH_SELECTOR_CLAUSE.match(inner))
            {name, prefix + clause[1] + " ", clause[2]}
          end
        end

        # Combines the extended selector's prefix with the extender's
        # ancestors. When one is a leading subsequence of the other they
        # merge instead of concatenating — extending `%p` in `.nav %p`
        # by `.nav > .c` must yield `.nav > .c`, not `.nav .nav > .c`
        # (the head of dart-sass's prefix weave).
        private def merge_prefixes(own : Array(Item), ext : Array(Item)) : Array(Item)
          if leading?(own, ext)
            ext
          elsif leading?(ext, own)
            own
          else
            own + ext
          end
        end

        private def leading?(head : Array(Item), full : Array(Item)) : Bool
          head.size <= full.size && full[0...head.size] == head
        end

        # Merges the extender's final compound with what remains of the
        # extended compound: element selector first, then the other simple
        # selectors, pseudo-classes/-elements last. nil when the two need
        # different element selectors (`div` vs `span` can't both match).
        def unify_compound(ext : Array(String), rest : Array(String)) : Array(String)?
          ext_elem = ext.find { |s| element?(s) }
          rest_elem = rest.find { |s| element?(s) }
          if ext_elem && rest_elem && ext_elem != rest_elem
            return unless ext_elem == "*" || rest_elem == "*"
          end
          elem =
            if ext_elem && rest_elem
              ext_elem == "*" ? rest_elem : ext_elem
            else
              ext_elem || rest_elem
            end
          merged = [] of String
          merged << elem if elem
          (ext + rest).each do |s|
            next if element?(s) || pseudo?(s)
            merged << s unless merged.includes?(s)
          end
          # Pseudo-classes before pseudo-elements: `.icon::before` extending
          # `.btn:hover` is `.icon:hover::before` — a pseudo-class after a
          # pseudo-element matches nothing.
          (ext + rest).each do |s|
            next if !pseudo?(s) || pseudo_element?(s)
            merged << s unless merged.includes?(s)
          end
          (ext + rest).each do |s|
            next unless pseudo_element?(s)
            merged << s unless merged.includes?(s)
          end
          merged
        end

        # True when the selector references a `%placeholder` outside
        # quotes and attribute brackets — such selectors never reach the
        # output (dart-sass emits nothing for un-extended placeholders).
        def placeholder?(selector : String) : Bool
          chars = selector.chars
          i = 0
          while i < chars.size
            case chars[i]
            when '\\'
              # An escaped character is literal — `.sale\%-badge` is a
              # plain CSS class, not a placeholder.
              i = Scanner.css_escape_end(chars, i)
            when '"', '\''
              j = skip_string(chars, i)
              return false unless j
              i = j
            when '['
              j = skip_bracket(chars, i)
              return false unless j
              i = j
            when '%'
              n = chars[i + 1]?
              return true if n && (n.ascii_letter? || n == '_' || n == '-' || n == '\\' || n.ord > 0x7F)
              i += 1
            else
              i += 1
            end
          end
          false
        end

        # Removes placeholders and impossible selector-list arms from
        # every rule, skipping @keyframes bodies.
        def scrub_placeholders(nodes : Array(Css::Node)) : Nil
          nodes.reject! do |node|
            case node
            when Css::Rule
              if node.selectors.any? { |s| placeholder?(s) }
                # Remove selectors and their line-break flags in tandem —
                # a bare reject! would shift flags onto the wrong selector.
                kept = [] of String
                kept_breaks = [] of Bool
                node.selectors.each_with_index do |s, i|
                  next unless cleaned = without_placeholders(s)
                  kept << cleaned
                  kept_breaks << (node.breaks[i]? || false)
                end
                node.selectors.replace(kept)
                node.breaks.replace(kept_breaks)
              end
              node.selectors.empty?
            when Css::AtRule
              scrub_placeholders(node.children) unless Css.keyframes_name?(node.name)
              false
            else
              false
            end
          end
        end

        private def without_placeholders(selector : String, depth : Int32 = 0) : String?
          return selector unless placeholder?(selector)
          return if depth >= MAX_PSEUDO_DEPTH
          return unless items = parse_items(selector)
          cleaned = items.map do |item|
            next item unless item.is_a?(Compound)

            simples = [] of String
            item.simples.each do |simple|
              return if simple.starts_with?('%')
              parts = placeholder?(simple) ? selector_pseudo_parts(simple) : nil
              unless parts
                simples << simple
                next
              end

              name, prefix, inner = parts
              args = Parser.split_top_level_commas(inner).compact_map { |arg| without_placeholders(arg.lstrip, depth + 1) }
              if args.empty?
                return unless name == "not"
              else
                simples << prefix + args.join(", ") + ")"
              end
            end
            Compound.new(simples.empty? ? ["*"] : simples).as(Item)
          end
          serialize_items(cleaned)
        end

        # Parses a complex selector into compounds and combinators; nil
        # when the text is too exotic to model (unbalanced quotes/spans).
        def parse_items(selector : String) : Array(Item)?
          items = [] of Item
          chars = selector.chars
          offsets = char_offsets(selector)
          i = 0
          while i < chars.size
            c = chars[i]
            if c.ascii_whitespace?
              i += 1
            elsif c == '>' || c == '+' || c == '~'
              items << Combinator.new(c.to_s)
              i += 1
            else
              stop = scan_compound(chars, i)
              return if stop.nil? || stop <= i
              simples = split_compound(slice(selector, offsets, i, stop))
              return unless simples
              items << Compound.new(simples)
              i = stop
            end
          end
          items
        end

        # Byte offset of each character, nil when they are the same.
        # `String#[]` walks other text from its start each time.
        private def char_offsets(text : String) : Array(Int32)?
          return if text.ascii_only?
          offsets = Array(Int32).new(text.bytesize + 1)
          reader = Char::Reader.new(text)
          while reader.has_next?
            offsets << reader.pos
            reader.next_char
          end
          offsets << text.bytesize
        end

        private def slice(text : String, offsets : Array(Int32)?, from : Int32, to : Int32) : String
          from, to = offsets[from], offsets[to] if offsets
          text.byte_slice(from, to - from)
        end

        # Advances past one compound selector (stops at whitespace or a
        # top-level combinator); nil on an unbalanced span.
        private def scan_compound(chars : Array(Char), start : Int32) : Int32?
          i = start
          while i < chars.size
            c = chars[i]
            if c == '\\'
              # An escaped character (`.sm\:flex`, `.a\ b`) is part of the name.
              i = Scanner.css_escape_end(chars, i)
              next
            end
            break if c.ascii_whitespace? || c == '>' || c == '+' || c == '~'
            case c
            when '['
              j = skip_bracket(chars, i)
              return unless j
              i = j
            when '('
              j = skip_paren(chars, i)
              return unless j
              i = j
            when '"', '\''
              return # a bare string is not a selector we model
            else
              i += 1
            end
          end
          i
        end

        # Splits one compound into simple selectors (`.a:hover::before` →
        # [".a", ":hover", "::before"]).
        private def split_compound(text : String) : Array(String)?
          simples = [] of String
          chars = text.chars
          offsets = char_offsets(text)
          i = 0
          start = 0
          while i < chars.size
            case c = chars[i]
            when '\\'
              i = Scanner.css_escape_end(chars, i)
            when '['
              j = skip_bracket(chars, i)
              return unless j
              if i > start
                simples << slice(text, offsets, start, i)
              end
              simples << slice(text, offsets, i, j)
              start = j
              i = j
            when '('
              j = skip_paren(chars, i)
              return unless j
              i = j
            when '.', '#', '%', ':', '&'
              # The second colon of `::element` continues the previous
              # simple selector instead of starting a new one.
              if i > start && !(c == ':' && chars[i - 1] == ':')
                simples << slice(text, offsets, start, i)
                start = i
              end
              i += 1
            else
              i += 1
            end
          end
          simples << slice(text, offsets, start, chars.size) if start < chars.size
          simples
        end

        private def serialize_items(items : Array(Item)) : String
          items.join(" ") do |item|
            case item
            in Compound   then item.simples.join
            in Combinator then item.text
            end
          end
        end

        private def element?(simple : String) : Bool
          first = simple[0]?
          return false unless first
          first != '.' && first != '#' && first != '%' && first != ':' &&
            first != '[' && first != '&'
        end

        private def pseudo?(simple : String) : Bool
          simple.starts_with?(':')
        end

        # `::x` plus the four legacy single-colon pseudo-elements.
        private def pseudo_element?(simple : String) : Bool
          return true if simple.starts_with?("::")
          return false unless simple.starts_with?(':')
          {":before", ":after", ":first-line", ":first-letter"}.includes?(simple.downcase)
        end

        private def skip_string(chars : Array(Char), start : Int32) : Int32?
          quote = chars[start]
          i = start + 1
          while i < chars.size
            c = chars[i]
            if c == '\\'
              i += 2
            elsif c == quote
              return i + 1
            else
              i += 1
            end
          end
          nil
        end

        private def skip_bracket(chars : Array(Char), start : Int32) : Int32?
          i = start + 1
          while i < chars.size
            case chars[i]
            when '"', '\''
              j = skip_string(chars, i)
              return unless j
              i = j
            when ']'
              return i + 1
            else
              i += 1
            end
          end
          nil
        end

        private def skip_paren(chars : Array(Char), start : Int32) : Int32?
          depth = 0
          i = start
          while i < chars.size
            case chars[i]
            when '"', '\''
              j = skip_string(chars, i)
              return unless j
              i = j
            when '('
              depth += 1
              i += 1
            when ')'
              depth -= 1
              i += 1
              return i if depth == 0
            else
              i += 1
            end
          end
          nil
        end
      end
    end
  end
end
