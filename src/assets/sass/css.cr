# Flat CSS output tree + expanded-style serializer.
#
# The evaluator flattens SCSS nesting into this small model: style rules
# hold declarations (and passthrough comments); at-rules hold either
# declarations (@font-face), nested rules (@media after bubbling), or
# both in source order. Compiled output flows through the existing
# Utils::CssMinifier when [sass] minify is on.

module Hwaro
  module Assets
    module Sass
      module Css
        def self.keyframes_name?(name : String) : Bool
          name = name.downcase
          name == "keyframes" || name.ends_with?("-keyframes")
        end

        abstract class Node
          # True on the last root node produced by a top-level style rule:
          # the serializer separates such groups with a blank line
          # (dart-sass's `isGroupEnd`). At-rule statements never set it.
          property group_end : Bool = false

          # Bytes of its own text, without the nodes inside it.
          abstract def text_size : Int32
        end

        class Decl < Node
          getter name : String
          getter value : String
          getter important : Bool

          def initialize(@name, @value, @important)
          end

          def text_size : Int32
            name.bytesize + value.bytesize
          end
        end

        class Comment < Node
          getter text : String

          def initialize(@text)
          end

          def text_size : Int32
            text.bytesize
          end
        end

        class Rule < Node
          getter selectors : Array(String)
          # Line-break flags parallel to `selectors`: true when the source
          # had a newline in the whitespace before that selector — the
          # serializer preserves the author's selector-list line structure
          # (dart-sass behavior). May be shorter than `selectors` (extend
          # appends without flags); a missing entry reads as false.
          getter breaks : Array(Bool)

          def initialize(@selectors, @breaks = [] of Bool)
          end

          getter items = [] of Node

          def text_size : Int32
            selectors.sum { |selector| selector.bytesize + 16 }
          end
        end

        class AtRule < Node
          getter name : String
          getter prelude : String
          getter children = [] of Node

          def initialize(@name, @prelude)
          end

          def text_size : Int32
            name.bytesize + prelude.bytesize
          end
        end

        # Statement at-rule kept verbatim (@charset, plain-CSS @import, ...).
        class Raw < Node
          getter name : String
          getter text : String

          def initialize(@name, @text)
          end

          def text_size : Int32
            text.bytesize
          end
        end

        module Serializer
          extend self

          UTF8_CHARSET = %(@charset "UTF-8";)

          def serialize(nodes : Array(Node)) : String
            # Source `@charset` declarations are dropped (a merged sheet
            # can carry one per imported file); the single output charset
            # is decided below from the bytes actually emitted.
            nodes = nodes.reject { |n| charset?(n) }
            text = String.build do |io|
              write_nodes(io, hoist_statements(nodes), 0)
            end
            return text if text.empty?
            text = text.chomp + "\n"
            # Non-ASCII output needs an encoding declaration or browsers
            # fall back to the response/platform charset and garble it
            # (dart-sass emits this too).
            text = "#{UTF8_CHARSET}\n" + text unless text.ascii_only?
            text
          end

          private def charset?(node : Node) : Bool
            node.is_a?(Raw) && node.name == "charset"
          end

          # Move late CSS imports ahead of style rules, where browsers will
          # load them. Keep the legal prefix in place: a leading @layer
          # statement sets cascade priority before imports name any layers.
          private def hoist_statements(nodes : Array(Node)) : Array(Node)
            return nodes unless nodes.any? { |node| import_statement?(node) }
            boundary = nodes.index do |node|
              emit?(node) && !node.is_a?(Comment) && !(node.is_a?(Raw) && node.name.in?("import", "layer"))
            end
            return nodes unless boundary

            imports, rest = nodes[boundary..].partition { |node| import_statement?(node) }
            nodes.first(boundary) + imports + rest
          end

          private def import_statement?(node : Node) : Bool
            node.is_a?(Raw) && node.name == "import"
          end

          # Empty style rules and conditional @media/@supports blocks are
          # omitted. Other at-rules can define or replace CSS even when
          # their blocks are empty, such as @layer and @keyframes.
          private def emit?(node : Node) : Bool
            case node
            when Rule
              !node.items.empty?
            when AtRule
              !node.name.downcase.in?("media", "supports") || node.children.any? { |c| emit?(c) }
            else
              true
            end
          end

          private def write_nodes(io : IO, nodes : Array(Node), indent : Int32) : Nil
            previous = nil.as(Node?)
            nodes.each do |node|
              next unless emit?(node)
              # A blank line only after the output group of a top-level
              # style rule (dart-sass). Adjacent rules from one group, and
              # at-rule statements, join without one.
              io << "\n" if previous && previous.group_end
              write_node(io, node, indent)
              previous = node
            end
          end

          private def write_node(io : IO, node : Node, indent : Int32) : Nil
            pad = "  " * indent
            case node
            when Rule
              io << pad
              node.selectors.each_with_index do |selector, index|
                io << (node.breaks[index]? ? ",\n#{pad}" : ", ") unless index == 0
                io << selector
              end
              io << " {\n"
              write_nodes(io, node.items, indent + 1)
              io << pad << "}\n"
            when AtRule
              io << pad << "@" << node.name
              io << " " << node.prelude unless node.prelude.empty?
              io << " {\n"
              write_nodes(io, node.children, indent + 1)
              io << pad << "}\n"
            when Raw
              io << pad << node.text << "\n"
            when Decl
              io << pad << node.name << ":"
              # A null value kept alive by !important is empty — don't
              # print the value's leading space or the output carries a
              # double space (`y:  !important`); dart emits `y: !important`.
              # An empty value WITHOUT !important keeps the space: the
              # custom-property `--empty: ;` serializes with it (dart).
              io << " " unless node.value.empty? && node.important
              io << node.value
              io << " !important" if node.important
              io << ";\n"
            when Comment
              io << pad << node.text << "\n"
            end
          end
        end
      end
    end
  end
end
