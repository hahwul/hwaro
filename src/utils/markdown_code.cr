# Markdown source regions that render as literal text, not markup.
#
# Content tools scan Markdown for links and raw HTML with regexes. Anything
# inside a code block, an inline code span or an HTML comment is shown (or
# hidden) verbatim by the build, never rendered as a link or an image, so the
# scanners blank those regions out first. `tool check-links` and
# `tool validate` share this one stripper so they agree on what counts.

require "../content/processors/fence_tracker"
require "../content/processors/inline_markdown"

module Hwaro
  module Utils
    module MarkdownCode
      extend self

      INLINE_CODE_SPAN_RE = Content::Processors::InlineMarkdown::INLINE_CODE_SPAN_RE

      # Markdown links inside fenced code blocks or inline code spans are
      # documentation examples (e.g. a `![Diagram](/images/diagram.png)`
      # snippet demonstrating image syntax), not real links. Strip them
      # before scanning so `check-links` doesn't report false-positive dead
      # links — mirrors the code-stripping the scaffold link-integrity spec
      # already performs.
      #
      # Use the build's fence tracker for fenced and indented code blocks.
      # Keep raw HTML available to the callers that scan HTML attributes.
      def strip(content : String) : String
        result = String::Builder.new
        tracker = Content::Processors::FenceTracker.new(raw_html_code: false)
        in_comment = false

        content.each_line(chomp: false) do |line|
          # HTML comments span lines and can open/close mid-line.
          if in_comment
            if idx = line.index("-->")
              in_comment = false
              result << line[(idx + 3)..].gsub(INLINE_CODE_SPAN_RE, "")
            else
              result << '\n'
            end
            next
          end

          if tracker.fence_line?(line)
            result << '\n'
            next
          end

          stripped = line.gsub(INLINE_CODE_SPAN_RE, "")
          # A comment opened on this line: keep the text before it.
          if idx = stripped.index("<!--")
            if close = stripped.index("-->", idx)
              stripped = stripped[0...idx] + stripped[(close + 3)..]
            else
              in_comment = true
              stripped = stripped[0...idx] + "\n"
            end
          end
          result << stripped
        end

        result.to_s
      end
    end
  end
end
