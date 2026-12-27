require "crinja"
require "../../markdown_engine"
require "../../../utils/text_utils"

module Hwaro
  module Content
    module Processors
      module Filters
        module HtmlFilters
          def self.register(env : Crinja)
            # Strip HTML tags filter (delegates to TextUtils for robust tag handling).
            # Under autoescape the result is plain text, entities decoded, as
            # Jinja2's `striptags` gives: it is escaped once when printed (a
            # kept `&amp;` printed as `&amp;amp;`).
            env.filters["strip_html"] = Crinja.filter do
              text = Hwaro::Utils::TextUtils.strip_html(target.to_s)
              Crinja::Markup.active?(env) ? HTML.unescape(text) : text
            end

            # Markdownify filter. Honors the site's [markdown] safe and
            # smart_punctuation settings (published once per build via
            # Processor::Markdown.filter_markdown_config); with no site
            # config — library/spec contexts — it keeps the bare
            # defaults. The full extension pipeline (tables, heading ids,
            # highlighting) is deliberately NOT applied here: routing it
            # would change bytes for every existing `| markdownify` call.
            env.filters["markdownify"] = Crinja.filter do
              cfg = Hwaro::Processor::Markdown.filter_markdown_config
              text = target.to_s
              safe = cfg.try(&.safe) || false
              smart = cfg.try(&.smart_punctuation) || false
              # A nested shortcode in a block body survives safe mode.
              keep = safe && text.includes?("<!--HWARO-SHORTCODE-PLACEHOLDER-")
              options = MarkdownEngine::Options.new(safe: safe, smart: smart)
              html = keep ? HighlightingRenderer.new(options, false).render(text) : MarkdownEngine.to_html(text, options)
              # HTML hwaro renders: safe under autoescape, and marked as
              # `content` is (0.x returned a String, so `| e` escapes it).
              Crinja::Markup.active?(env) ? Crinja::SafeString.new(html, false, true) : html
            end

            # XML escape filter (single-pass via TextUtils)
            # Escapes safe input too (it is how a feed puts `content` in XML),
            # and under autoescape returns the result safe, so it is not
            # escaped a second time.
            env.filters["xml_escape"] = Crinja.filter do
              escaped = Hwaro::Utils::TextUtils.escape_xml(target.to_s)
              Crinja::Markup.active?(env) ? Crinja::Markup.derived(escaped, target) : escaped
            end

            # Safe filter
            env.filters["safe"] = Crinja.filter do
              # Value#to_s copies a SafeString through String.build. Reuse
              # its bytes, but still reset the rendered-HTML mark as before.
              raw = target.raw
              text = raw.is_a?(Crinja::SafeString) ? raw.to_s : target.to_s
              Crinja::Value.new(Crinja::SafeString.new(text))
            end
          end
        end
      end
    end
  end
end
