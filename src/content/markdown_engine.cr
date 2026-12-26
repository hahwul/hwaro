# General Markdown parser and sinks. No dependency on the CLI, templates or
# any shards. All per-document state is owned by the current render.
require "./markdown_engine/html"

module Hwaro::Content::MarkdownEngine
  def self.to_html(source : String, options = Options.new) : String
    Html.new(options, Math.min(source.bytesize, 1_048_576) + 64).render(source)
  end

  def self.each_target(source : String, safe : Bool, &block : String, Bool -> Nil)
    visit(Blocks.new(source), Targets.new(safe, block))
  end
end
