require "./blocks"
require "./inline"

module Hwaro::Content::MarkdownEngine
  # Compile the walk for each sink. Paragraph tokens can be discarded
  # immediately because all definitions and list boundaries are known.
  def self.visit(document : Blocks, sink, smart = false)
    entries = document.entries
    inline = Inline.new(document.links, smart)
    i = 1
    while i < entries.size
      node = entries[i]
      case node.kind
      when .paragraph?, .heading?
        parent = entries[node.parent]
        tight = parent.kind.item? && entries[parent.parent].tight
        sink.start_text(node, tight)
        inline.render(node.text(document.source), sink)
        sink.end_text(node, tight)
      when .code?
        sink.fence(node, document.source)
      when .raw?
        sink.raw_block(node.trimmed_text(document.source))
      when .rule?
        sink.rule
      else
        sink.container(node, true)
      end
      i += 1
      # Ascend through completed containers without walking siblings again.
      while node.finish == i
        if node.kind.in?(Kind::Quote, Kind::List, Kind::Item)
          sink.container(node, false)
        end
        break if node.parent == 0
        node = entries[node.parent]
      end
    end
  end

  # The content graph consumes resolved URLs and raw HTML in source order.
  # A link in an image description never contributes a navigable edge.
  class Targets
    @images = 0

    def initialize(@safe : Bool, @emit : Proc(String, Bool, Nil))
    end

    def inline_link(link, entering)
      @emit.call(link.destination, false) if entering && @images == 0
    end

    def inline_image(link, entering)
      @images += entering ? 1 : -1
    end

    def raw_inline(text)
      @emit.call(text, true) if !@safe && @images == 0
    end

    def raw_block(text)
      raw_inline(text)
    end

    def start_text(node, tight)
    end

    def end_text(node, tight)
    end

    def text(bytes)
    end

    def inline_code(text)
    end

    def emphasis(strong, entering)
    end

    def break_line(hard)
    end

    def container(node, entering)
    end

    def rule
    end

    def fence(node, source)
    end
  end
end
