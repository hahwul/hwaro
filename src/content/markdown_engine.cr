# General Markdown parser and sinks. No dependency on the CLI, templates or
# any shards. All per-document state is owned by the current render.
require "./markdown_engine/html"
require "./markdown_engine/prose"

module Hwaro::Content::MarkdownEngine
  def self.to_html(source : String, options = Options.new) : String
    unless options.smart
      if html = Prose.render(source) { nil }
        return html
      end
    end
    size = Math.min(source.bytesize, 1_048_576)
    Html.new(options, size + size // 4 + 64).render(source)
  end

  def self.each_target(source : String, safe : Bool, &block : String, Bool -> Nil)
    render(source, Targets.new(safe, block))
  end
end
