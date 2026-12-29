# Markdown source regions that render as literal text, not markup.
#
# Content tools scan Markdown for links and raw HTML with regexes. Anything
# inside a code block, an inline code span or an HTML comment is shown (or
# hidden) verbatim by the build, never rendered as a link or an image, so the
# scanners blank those regions out first. `tool check-links` and
# `tool validate` share this one stripper so they agree on what counts.

require "./code_spans"
require "../content/processors/fence_tracker"

module Hwaro
  module Utils
    module MarkdownCode
      extend self

      ESCAPE_CODE_OR_COMMENT_RE = /\\[\\`]|`++|<!--/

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
          offset = 0
          if in_comment
            unless close = line.byte_index("-->")
              result << '\n'
              next
            end
            offset = close + 3
            in_comment = false
          elsif tracker.fence_line?(line)
            result << '\n'
            next
          end

          # Match spans and comment openers in source order. A backtick in
          # a comment cannot open a code span that consumes rendered text.
          valid = line.valid_encoding?
          if valid && !line.includes?('`') && !line.includes?("<!--")
            result.write(line.to_slice[offset..])
            next
          end
          options = valid ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
          spans = CodeSpans.new(line.to_slice)
          while match = ESCAPE_CODE_OR_COMMENT_RE.match_at_byte_index(line, offset, options)
            start = match.byte_begin(0)
            result.write(line.to_slice[offset, start - offset])
            offset = match.byte_end(0)
            unless match[0] == "<!--"
              ticks = match[0].bytesize
              if match[0].starts_with?('`') && (closer = spans.closer(offset, ticks))
                result << ' '
                offset = closer + ticks
              else
                result << match[0]
              end
              next
            end
            result << ' '

            unless close = line.byte_index("-->", offset)
              in_comment = true
              break
            end
            offset = close + 3
          end

          if in_comment
            result << '\n'
          else
            result.write(line.to_slice[offset..])
          end
        end

        result.to_s
      end
    end
  end
end
