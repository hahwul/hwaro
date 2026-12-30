# Markdown extensions — definition lists.
#
# One file per `# --- X ---` pass of the pre/post-processing pipeline; the
# pass ORDER is fixed in ../markdown_extensions.cr (`preprocess` /
# `postprocess`). Parts only reopen the module: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Content
    module Processors
      module MarkdownExtensions
        # --- Definition Lists ---
        # Converts Term\n: Definition syntax to <dl><dt><dd> HTML.
        # Fence-aware: `Term` / `: def` lines shown inside a ```/~~~ example
        # stay verbatim instead of becoming <dl> markup inside the code block.
        # `flags` threads math (keeps `$…$` spans in <dt>/<dd> bodies
        # untransformed for the later math pass) and the F10 opt-in inline
        # markup (ins/mark/sub/sup) into term/definition bodies.
        def preprocess_definition_lists(content : String, *, flags : InlineMarkdown::Flags = InlineMarkdown::Flags.new, trusted : Bool = false) : String
          return content unless definition_marker?(content)

          protected_lines = Set(Int32).new
          if content.includes?('`') || Utils::ByteScan.includes?(content, "](") || Utils::ByteScan.includes?(content, "]:")
            definitions = [] of Range(Int32, Int32)
            blocks = MarkdownEngine::Blocks.new(definitions)
            blocks.parse(content)
            # Use the scanner's normalized source for all byte offsets.
            content = blocks.source
            spans = definition_literal_ranges(blocks)
          end
          lines = content.split("\n")

          # This extension treats a raw-HTML line used as term text as content
          # and escapes it; preserve that established behavior here. Lines
          # inside `<pre>`/`<script>`/`<style>`/`<textarea>` stay verbatim (a
          # multi-line JS ternary's `  : b` is not a definition).
          tracker = FenceTracker.new(html_blocks: false)
          fenced = Array(Bool).new(lines.size)
          columns = Array(Int32).new(lines.size)
          offset = 0
          lines.each_with_index do |line, index|
            fenced << tracker.fence_line?(line)
            columns << tracker.line_container_column
            # Link definitions occupy whole lines, even when indented.
            # An inline continuation may still belong to the current dd.
            # Check the preceding newline so a term may start with code.
            if definitions && (ref = definitions.bsearch { |range| range.end > offset }) && ref.begin < offset + line.bytesize
              fenced[index] = true
            elsif spans && offset > 0 && Utils::TextUtils.covered?(spans, offset - 1)
              protected_lines << index
            end
            offset += line.bytesize + 1
          end

          result = [] of String
          i = 0

          while i < lines.size
            line = lines[i]

            if fenced[i] || protected_lines.includes?(i)
              result << line
              i += 1
              next
            end

            # Check if next line starts with ": " (definition). The term line
            # (lines[i]) must be non-empty: a blank line followed by a ": "
            # line is an orphan definition, not a definition list — entering
            # the branch there emitted a stray empty <dl></dl> and leaked the
            # ": " line through as literal text.
            if i + 1 < lines.size && !fenced[i + 1] && !protected_lines.includes?(i + 1) &&
               !line.strip.empty? && lines[i + 1].lstrip.starts_with?(": ")
              # This is a definition list
              # The list starts at the content column of the list item its
              # first term is written in, so it stays in that item: at column
              # 0 the `<dl>` ended the item and the list, splitting it in two
              # around the definition list. Not at the term's own indentation:
              # four columns past its container that is indented code, or
              # paragraph continuation (a `<dl>` inside a `<p>`).
              indent = " " * columns[i]
              result << "#{indent}#{trust("<dl>", trusted)}"
              while i < lines.size && !fenced[i]
                term = lines[i].strip
                if term.empty?
                  i += 1
                  break
                end

                result << "#{indent}#{trust("<dt>#{render_inline_md(term, flags)}</dt>", trusted)}"
                i += 1

                # Collect definitions for this term
                while i < lines.size && !fenced[i] && lines[i].lstrip.starts_with?(": ")
                  definition = lines[i].lstrip.lchop(": ").strip
                  i += 1
                  # PHP-Markdown-Extra soft wrap: 4-space/tab-indented
                  # continuation lines join the same <dd> with a space. An
                  # indented `: …` stays a new definition, and a blank line
                  # still ends the group as before (multi-paragraph <dd> is
                  # deliberately out of scope).
                  wrapped = nil
                  while i < lines.size && !fenced[i] && (protected_lines.includes?(i) || dd_continuation?(lines[i]))
                    wrapped ||= String::Builder.new(definition)
                    wrapped << ' ' << lines[i].strip
                    i += 1
                  end
                  definition = wrapped.to_s if wrapped
                  result << "#{indent}#{trust("<dd>#{render_inline_md(definition, flags)}</dd>", trusted)}"
                end

                # Skip one or more blank lines between term groups within the same dl
                peek = i
                while peek < lines.size && !fenced[peek] && lines[peek].strip.empty?
                  peek += 1
                end
                if peek > i && peek + 1 < lines.size && !fenced[peek] && !fenced[peek + 1] &&
                   !protected_lines.includes?(peek) && !protected_lines.includes?(peek + 1) && lines[peek + 1].lstrip.starts_with?(": ")
                  i = peek
                  next
                end
                break
              end
              result << "#{indent}</dl>"
              # `<dl>` opens a type-6 HTML block that runs to the next blank
              # line, so a line right after the list (a paragraph, `- item`,
              # a fence) was swallowed into it and shipped as raw, unparsed
              # Markdown. The blank line ends the block; the parser drops it from
              # the block's literal, so a list followed by a blank line (or
              # the end of the page) renders as before.
              result << "" if i < lines.size && !lines[i].strip.empty?
            else
              result << line
              i += 1
            end
          end

          result.join("\n")
        end

        # A colon on a continuation line can belong to code, a link
        # label or a title. Only consider spans resolved in a single leaf,
        # so unmatched brackets or ticks cannot hide a later definition.
        private def definition_literal_ranges(blocks : MarkdownEngine::Blocks) : Array(Range(Int32, Int32))
          spans = [] of Range(Int32, Int32)
          inline = MarkdownEngine::Inline.new(blocks.links)
          blocks.entries.each do |node|
            next unless (node.kind.paragraph? || node.kind.heading?) && node.first >= 0
            first = node.first
            bytes = blocks.source.to_slice[first...node.limit]
            next unless bytes.includes?('\n'.ord) && bytes.includes?(':'.ord)
            paragraph = blocks.source.byte_slice(first...node.limit)
            inline.each_literal(paragraph, definition_lines(paragraph, node.value, false)) do |start, finish, kind|
              next unless kind.in?(:code, :label, :image, :destination, :reference) && start < finish
              # An outer label closes after its children. Replace the
              # enclosed ranges so each marker needs only one lookup.
              while (last = spans.last?) && last.begin >= first + start
                spans.pop
              end
              spans << (first + start...first + finish)
            end
          end
          spans
        end

        # A colon in prose or a style attribute is common. Only split
        # the document and track fences for a possible definition line.
        # Match String#lstrip's Unicode whitespace. Backward probes cannot
        # overlap because each preceding colon stops the next probe.
        private def definition_marker?(content : String) : Bool
          from = 0
          while colon = content.byte_index(':', from)
            from = colon + 1
            next unless content.byte_at?(from) == ' '.ord
            reader = Char::Reader.new(content, colon)
            loop do
              char = reader.previous_char?
              return true if !char || char == '\n'
              break unless char.whitespace?
            end
          end
          false
        end

        private def dd_continuation?(line : String) : Bool
          return false if line.strip.empty?
          return false unless line.starts_with?("    ") || line.starts_with?('\t')
          !line.lstrip.starts_with?(": ")
        end
      end
    end
  end
end
