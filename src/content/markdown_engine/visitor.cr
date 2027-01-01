require "./blocks"
require "./inline"

class Fiber
  property hwaro_markdown_workspace : Hwaro::Content::MarkdownEngine::Workspace?
end

module Hwaro::Content::MarkdownEngine
  # Reuse one small parser per render fiber. A renderer may invoke Markdown
  # recursively (e.g. a hook using markdownify). Take the workspace out of
  # the slot for the entire call and only return it after a successful walk.
  class Workspace
    getter document = Blocks.new
    getter inline : Inline

    def initialize
      @inline = Inline.new(@document.links)
    end

    def recycle? : Bool
      # Keep small, typical articles cheap without pinning large block,
      # reference or token buffers on a long-lived preview fiber.
      return false if @document.source.bytesize > 16_384 || @document.entries.size > 128
      return false if @document.links.oversized? || @inline.oversized?
      @inline.clear
      @document.clear
      true
    end
  end

  def self.render(source : String, sink, smart = false) : Nil
    fiber = Fiber.current
    workspace = fiber.hwaro_markdown_workspace || Workspace.new
    fiber.hwaro_markdown_workspace = nil
    workspace.document.parse(source)
    visit(workspace.document, workspace.inline, sink, smart)
    fiber.hwaro_markdown_workspace = workspace if workspace.recycle?
  end

  # Compile the walk for each sink. Paragraph tokens can be discarded
  # immediately because all definitions and list boundaries are known.
  private def self.visit(document : Blocks, inline : Inline, sink, smart)
    entries = document.entries
    i = 1
    while i < entries.size
      node = entries[i]
      case node.kind
      when .paragraph?, .heading?
        parent = entries[node.parent]
        tight = parent.kind.item? && entries[parent.parent].tight
        sink.start_text(node, tight)
        if !sink.is_a?(Targets) || sink.candidate?(node, document.source)
          inline.render(node, document.source, sink, smart)
        end
        sink.end_text(node, tight)
      when .code?
        sink.fence(node, document.source)
      when .raw?
        sink.raw_block(node.trimmed_text(document.source))
      when .rule?
        sink.rule
      when .quote?, .list?, .item?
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

    # Definitions have already been collected. Only brackets and angle
    # brackets can introduce a link or raw HTML in a paragraph or heading.
    def candidate?(node, source)
      bytes = node.value.try(&.to_slice) || source.to_slice[node.first...node.limit]
      bytes.includes?(']'.ord.to_u8) || bytes.includes?('<'.ord.to_u8)
    end

    def inline_link(link, entering)
      @emit.call(link.destination, false) if entering && @images == 0
    end

    def inline_image(link, entering)
      @images += entering ? 1 : -1
    end

    def raw_inline(text : Bytes)
      @emit.call(String.new(text), true) if !@safe && @images == 0
    end

    def raw_block(text)
      @emit.call(text, true) unless @safe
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
