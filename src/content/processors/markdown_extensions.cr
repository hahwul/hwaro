require "html"
require "./fence_tracker"
require "./inline_markdown"
require "./markdown_attributes"
require "../../models/config"
require "../../utils/code_spans"
require "../../utils/text_utils"

require "./markdown_extensions/external_links"
require "./markdown_extensions/task_lists"
require "./markdown_extensions/containers"
require "./markdown_extensions/definition_lists"
require "./markdown_extensions/footnotes"
require "./markdown_extensions/math"
require "./markdown_extensions/mermaid"
require "./markdown_extensions/admonitions"
require "./markdown_extensions/custom_heading_ids"
require "./markdown_extensions/strikethrough"
require "./markdown_extensions/attributes"

module Hwaro
  module Content
    module Processors
      module MarkdownExtensions
        extend self

        # Pre-process markdown content before block parsing
        def preprocess(content : String, config : Models::MarkdownConfig) : String
          result = content

          # === Pass order matters ===
          # Structural extensions whose bodies render through InlineMarkdown
          # (which HTML-escapes) run FIRST, and the HTML-injecting passes
          # (strikethrough / footnote refs / math) run AFTER them — a <del>
          # or math span injected into a `: definition` line beforehand would
          # be escaped into visible literal markup. TableParser runs even
          # earlier (in Markdown#render) for the same reason. Math is split
          # into a stash phase before the combined pass and an expand phase
          # after it, so `$…$` inside already-escaped <td>/<dd> bodies still
          # gets wrapped while `~~`/`[ ]` inside formulas stays verbatim.
          # Containers run FIRST: their ::: marker lines become raw-HTML
          # wrapper lines, and everything between stays untouched for the
          # passes below (and the parser) to parse as ordinary markdown.
          #
          # Under safe mode every pass marks the markup it generates
          # (`trusted`, see `trust`) so the renderer keeps it while still
          # omitting the author's raw HTML.
          trusted = config.safe
          result = preprocess_containers(result, flags: inline_flags(config), trusted: trusted) if config.containers
          result = preprocess_definition_lists(result, flags: inline_flags(config), trusted: trusted) if config.definition_lists
          with_protected_inlines(result, config) { |masked, fragments| preprocess_inline(masked, config, fragments) }
        end

        private def task_marker?(text : String) : Bool
          pos = 0
          while left = text.byte_index('[', pos)
            return false if text.bytesize - left < 3
            return true if text.byte_at(left + 2) == ']'.ord && text.byte_at(left + 1).in?(' '.ord, 'x'.ord, 'X'.ord)
            pos = left + 1
          end
          false
        end

        private def preprocess_inline(result : String, config : Models::MarkdownConfig, fragments : Array(String)?) : String
          trusted = config.safe
          # Attribute values are data. Keep them out of the footnote,
          # math and emphasis passes, just like link destinations.
          result = preprocess_attributes(result, config, fragments)
          result = process_footnotes(result, trusted) if config.footnotes

          # Math spans become opaque placeholders before the combined pass —
          # `$~~x~~$` must reach KaTeX verbatim, not as `$<del>x</del>$`.
          math_store = nil
          if config.math
            result, math_store = stash_math(result)
          end

          # Combined single fence-aware pass for per-line safe extensions
          # (task_lists + strikethrough + F10 inline markup) —
          # reduces full document walks (#559).
          do_task_lists = config.task_lists

          # Whole-content marker pre-check: with none of the enabled
          # extensions' markers present, the line pass is the identity
          # transform and only rebuilds the string — skip it. The per-line
          # includes? guards below are unchanged, so any page that passes this
          # check transforms exactly as before.
          #
          # `ByteScan`, not `String#includes?`: this is up to ten
          # whole-document probes per page, and the stdlib's Rabin-Karp walks
          # every byte in Crystal (~75x slower than an anchored memchr scan on
          # a miss, which is the common case). Character probes already reach
          # memchr through `String#index(Char)`.
          scan = Utils::ByteScan
          markers_present = (do_task_lists && task_marker?(result)) ||
                            inline_markers?(result, config, attributes: false)

          if markers_present
            item_starts = nil
            ordered_end = 0
            result = process_lines_fence_aware(result) do |line, following, tracker, offset|
              transformed = line

              if do_task_lists && !tracker.html_block_line? &&
                 task_marker?(transformed)
                # At the document root, bullets and 1 can interrupt a
                # paragraph. Consecutive ordered items at column zero
                # need no second block parse either. Never carry this
                # shortcut past a skipped line or out of a nested list.
                first = line.byte_at(0).unsafe_chr
                ordered = first.ascii_number? && (offset == ordered_end || line.starts_with?("1.") || line.starts_with?("1)"))
                item = tracker.list_item_line? && (ordered || first.in?('-', '+', '*'))
                if !item && (marker = TASK_LIST_RE.match(line))
                  starts = item_starts ||= list_item_starts(result)
                  item = starts.includes?(offset + marker.byte_end(1))
                end
                if item
                  ordered_end = offset + line.bytesize if first.ascii_number?
                  transformed = preprocess_task_lists(transformed, trusted: trusted, following: following)
                end
              end

              if fragments && scan.includes?(transformed, WRAPPED_EDGE)
                # Keep delimiter pairs on the same side of a label even
                # when the other bracket is on another physical line.
                transformed.split(WRAPPED_EDGE).join(WRAPPED_EDGE) { |part| apply_inline_markup(part, config) }
              else
                apply_inline_markup(transformed, config)
              end
            end
          end

          # Expand the stashed math spans into final HTML now that the
          # transforming passes are done.
          result = expand_math(result, math_store, trusted: trusted, fragments: fragments) if math_store

          result
        end

        private def apply_inline_markup(transformed : String, config : Models::MarkdownConfig) : String
          scan = Utils::ByteScan
          trusted = config.safe
          if scan.includes?(transformed, "~~")
            transformed = rewrite_strikethrough_line(transformed, trusted: trusted)
          end

          # F10 opt-in inline markup — each flag gets its own guarded
          # branch (not merged with strikethrough's) so the flags-off
          # byte path above stays the untouched pre-F10 code exactly.
          # Fixed order: ins, mark, sub, sup.
          if config.ins && scan.includes?(transformed, "++")
            transformed = transform_outside_code_spans(transformed, separate_labels: true) do |stashed|
              InlineMarkdown.gsub_delimited(stashed, InlineMarkdown::INS) { |m| "#{trust("<ins>", trusted)}#{m[1]}</ins>" }
            end
          end

          if config.mark && scan.includes?(transformed, "==")
            transformed = transform_outside_code_spans(transformed, separate_labels: true) do |stashed|
              InlineMarkdown.gsub_delimited(stashed, InlineMarkdown::MARK) { |m| "#{trust("<mark>", trusted)}#{m[1]}</mark>" }
            end
          end

          if config.sub && transformed.includes?('~')
            transformed = transform_outside_code_spans(transformed, separate_labels: true) do |stashed|
              stashed.gsub(InlineMarkdown::INLINE_SUB_RE) { "#{trust("<sub>", trusted)}#{$1}</sub>" }
            end
          end

          if config.sup && transformed.includes?('^')
            transformed = transform_outside_code_spans(transformed, separate_labels: true) do |stashed|
              stashed.gsub(InlineMarkdown::INLINE_SUP_RE) { "#{trust("<sup>", trusted)}#{$1}</sup>" }
            end
          end

          transformed
        end

        private def inline_markers?(text : String, config : Models::MarkdownConfig, *, attributes : Bool = true) : Bool
          scan = Utils::ByteScan
          scan.includes?(text, "~~") ||
            (attributes && config.heading_ids && scan.includes?(text, "<!--HID:")) ||
            (config.ins && scan.includes?(text, "++")) || (config.mark && scan.includes?(text, "==")) ||
            (config.sub && text.includes?('~')) || (config.sup && text.includes?('^')) ||
            (attributes && image_attributes?(config) && (text.includes?('{') || scan.includes?(text, "<!--HATTR:")))
        end

        # Single-line link tails and code are handled in the line pass.
        # Use the block parser only when a line may not be self-contained
        # or there are backticks in link or tag data.
        private def literal_candidate?(content : String, first : Int32?) : Bool
          scan = Utils::ByteScan
          return true if scan.includes?(content, "](") || (first && content.includes?('<'))
          return true if scan.includes?(content, "]:") && content.matches?(/\[(?!\^)/)
          return false unless first && (newline = content.byte_index('\n', first))
          return false if newline + 1 == content.bytesize || !content.byte_index('`', newline + 1)

          start = newline + 1
          tick = true
          while start < content.bytesize
            stop = content.byte_index('\n', start) || content.bytesize
            if stop == start
              tick = false
            elsif content.to_slice[start...stop].includes?('`'.ord)
              return true if tick
              tick = true
            end
            start = stop + 1
          end
          false
        end

        # An image inside an image label becomes plain alt text. Mask the
        # outer label before the line pass can insert a marker for the inner
        # image. Also inspect examples inside inline HTML code elements.
        private def complex_image_candidate?(bytes : Bytes) : Bool
          return false unless bytes.includes?('{'.ord)
          bang = '!'.ord.to_u8
          first = bytes.index(bang)
          !!(first && (bytes.includes?('<'.ord) || bytes.index(bang, first + 1)))
        end

        # Hide both ends of a wrapped code span and any link data that
        # the later line-local passes cannot recognize on their own.
        private def with_protected_inlines(content : String, config : Models::MarkdownConfig? = nil, & : String, Array(String)? -> String) : String
          first = content.byte_index('`')
          return yield content, nil unless first || content.includes?('\n') ||
                                           (config && image_attributes?(config) && complex_image_candidate?(content.to_slice))
          notes = (config.nil? || config.footnotes) && Utils::ByteScan.includes?(content, "[^")
          math = !!config.try(&.math) && content.includes?('$')
          return yield content, nil unless notes || math || (config && inline_markers?(content, config))
          scan = literal_candidate?(content, first)
          return yield content, nil unless scan || (notes && math)

          fragments = [] of String
          masked = scan ? protect_link_data_and_code(content, fragments, notes, math, config) : content
          # Decide which notes are inside formulas only after dollars in
          # wrapped code and link titles have become opaque.
          if notes && math && Utils::ByteScan.includes?(masked, "[^")
            ranges = [] of Range(Int32, Int32)
            each_math_source(masked) do |offset, formula|
              protect_note_markers(formula.to_slice, offset, ranges)
            end
            masked = mask_inline_ranges(masked, ranges, fragments) unless ranges.empty?
          end
          return yield content, nil if fragments.empty?
          restore_inline_fragments(yield(masked, fragments), fragments)
        end

        private def protect_link_data_and_code(content : String, fragments : Array(String), notes : Bool, math : Bool, config : Models::MarkdownConfig?) : String
          definitions = [] of Range(Int32, Int32)
          blocks = MarkdownEngine::Blocks.new(definitions)
          blocks.parse(content)
          source = blocks.source
          # A one-word footnote body also looks like a reference URL.
          # Resolving it as a link can suppress a surrounding real link.
          blocks.links.reject_references!(&.starts_with?('^')) if notes
          ranges = [] of Range(Int32, Int32)
          if math && (source.includes?('`') || source.includes?(']'))
            formulas = [] of Range(Int32, Int32)
            each_math_source(source) do |start, formula|
              formulas << (start...start + formula.bytesize) if formula.includes?('`') || formula.includes?(']')
            end
          end
          references = {} of Range(Int32, Int32) => String unless definitions.empty?
          wrapped = collect_inline_ranges(blocks, ranges, formulas, notes, references, config)
          collect_reference_ranges(source, definitions, ranges, notes)
          ranges.empty? ? content : mask_inline_ranges(source, ranges, fragments, references, wrapped)
        end

        # Hide only the caret so other formatting still applies in a
        # link label. A footnote there would nest one anchor in another.
        private def protect_note_markers(bytes : Bytes, offset : Int32, ranges : Array(Range(Int32, Int32))) : Nil
          pos = 1
          while caret = bytes.index('^'.ord.to_u8, pos)
            if bytes[caret - 1] == '['.ord
              ranges << (offset + caret...offset + caret + 1)
            end
            pos = caret + 1
          end
        end

        private def collect_inline_ranges(blocks : MarkdownEngine::Blocks, ranges : Array(Range(Int32, Int32)),
                                          formulas : Array(Range(Int32, Int32))?, footnotes : Bool, references : Hash(Range(Int32, Int32), String)?,
                                          config : Models::MarkdownConfig?)
          wrapped = nil
          source = blocks.source
          inline = MarkdownEngine::Inline.new(blocks.links)
          formula_index = 0
          blocks.entries.each do |node|
            next unless (node.kind.paragraph? || node.kind.heading?) && node.first >= 0
            first = node.first
            bytes = source.to_slice[first...node.limit]
            ticks = bytes.includes?('`'.ord)
            next unless ticks || (bytes.includes?(']'.ord) &&
                        (references || bytes.includes?('\n'.ord) || (footnotes && bytes.includes?('^'.ord)) || complex_image_candidate?(bytes)))
            paragraph = source.byte_slice(first...node.limit)
            # The engine reads a leaf without its quote prefixes. Leave
            # spaces of equal byte length so offsets still index source.
            if node.value && paragraph.includes?('>')
              paragraph = paragraph.gsub(/\n[ \t]*+(?:>[ \t]*+)++/) { |prefix| "\n" + " " * (prefix.bytesize - 1) }
            end
            excluded = definition_lines(paragraph, node.value, footnotes)
            # Project formula ranges onto this leaf. Display math can
            # start in a previous block and extend past the current one.
            if formulas && formula_index < formulas.size
              while formula = formulas[formula_index]?
                break if formula.begin >= node.limit
                if formula.end > first
                  left = Math.max(first, formula.begin) - first
                  right = Math.min(node.limit, formula.end) - first
                  excluded << (left...right)
                end
                break if formula.end > node.limit
                formula_index += 1
              end
              excluded.sort_by!(&.begin)
            end
            # Raw code examples do not receive image attributes. Keep
            # scanning inside them for link data and wrapped backticks.
            html_code = if config && image_attributes?(config) && paragraph.includes?('{')
                          code_element_ranges(paragraph, inline, excluded)
                        end
            scanned = 0
            last_break = -1
            label_start = nil
            image = false
            unmatched = [] of Range(Int32, Int32) if ticks && references
            inline.each_literal(paragraph, excluded) do |start, finish, kind|
              if kind == :unmatched_ticks
                unmatched.try(&.push(first + start...first + finish))
                next
              end
              # The scanner emits a label followed by its destination
              # or reference. Single-line links use the fast line pass.
              if kind == :label || kind == :image
                label_start = start
                image = kind == :image
              elsif (kind == :destination || kind == :reference) && label_start && config
                # Destinations finish in source order, even for nested
                # images. Inspect each byte for a newline at most once.
                if newline = bytes[scanned...finish].rindex('\n'.ord.to_u8)
                  last_break = scanned + newline
                end
                scanned = finish
                if image
                  brace = finish + 1
                  if kind == :destination && image_attributes?(config) && bytes[brace]? === '{'
                    example = html_code && Utils::TextUtils.covered?(html_code, brace)
                    if (example || last_break >= label_start) && (attr = image_attribute_match(paragraph, brace))
                      range = first + brace...first + attr.byte_end(0)
                      ranges << range
                      # Keep the entire example opaque. Other attributes
                      # are resolved after footnote bodies are known.
                      (wrapped ||= Set(Range(Int32, Int32)).new) << range unless example
                    end
                  end
                elsif last_break >= label_start
                  closing = kind == :destination ? start - 2 : start - 1
                  {label_start - 1, closing}.each do |edge|
                    range = first + edge...first + edge + 1
                    ranges << range
                    (wrapped ||= Set(Range(Int32, Int32)).new) << range
                  end
                end
              end
              # Keep a reference key separate from its formatted label.
              # Shortcut and collapsed links need an explicit key if the
              # visible text changes. Images already have a masked label.
              if kind == :reference && references && label_start && !image && !bytes[start...finish].includes?('\n'.ord)
                if finish - start <= 2
                  # Plain shortcuts must stay intact, especially a task
                  # marker such as [x] that also names a reference.
                  label = paragraph.byte_slice(label_start - 1...start)
                  next unless label.matches?(/[~^$]|==|\+\+/)
                  key = label.gsub(/[ \t\r\n]+/, " ")
                  # Duplicating a shortcut key also duplicates any lone
                  # backticks. Escape only those in the visible label so
                  # they cannot pair across the new bracket boundary.
                  unmatched.try &.reverse_each do |run|
                    break if run.begin < first + label_start
                    references[run] = "\\`" * (run.end - run.begin)
                    ranges << run
                  end
                else
                  key = paragraph.byte_slice(start...finish)
                end
                range = first + start...first + finish
                references[range] = key
                ranges << range
                next
              end
              next if start >= finish
              span = bytes[start...finish]
              case kind
              when :code
                next unless span.includes?('\n'.ord)
              when :tag, :autolink
                # Leave <code> recognizable by the HTML code-span pass.
                next unless span.includes?('`'.ord)
                paragraph.byte_slice(start...finish).scan(/`+/) do |run|
                  ranges << (first + start + run.byte_begin(0)...first + start + run.byte_end(0))
                end
                next
              when :label
                protect_note_markers(bytes[(start - 1)...finish], first + start - 1, ranges) if footnotes
                next
              end
              ranges << (first + start...first + finish)
            end
          end
          wrapped
        end

        # Reference definitions may have no corresponding leaf left.
        # Hide both the key and its destination from inline formatting.
        private def collect_reference_ranges(source : String, definitions : Array(Range(Int32, Int32)),
                                             ranges : Array(Range(Int32, Int32)), footnotes : Bool) : Nil
          definitions.each do |range|
            text = source.byte_slice(range).chomp
            next if footnotes && FOOTNOTE_DEF_RE.matches?(text)
            ranges << (range.begin...range.begin + text.bytesize)
          end
        end

        private def mask_inline_ranges(source : String, ranges : Array(Range(Int32, Int32)), fragments : Array(String),
                                       references : Hash(Range(Int32, Int32), String)? = nil,
                                       wrapped : Set(Range(Int32, Int32))? = nil) : String
          # Image labels can enclose earlier code spans. Visit ranges
          # in source order and copy each byte only once.
          ranges.each_cons_pair do |a, b|
            if a.begin > b.begin
              ranges.sort_by!(&.begin)
              break
            end
          end
          String.build(source.bytesize) do |io|
            copied = 0
            ranges.each do |range|
              if range.begin >= copied && wrapped.try(&.includes?(range))
                io.write(source.to_slice[copied...range.begin])
                fragments << source.byte_slice(range)
                if source.byte_at(range.begin) === '{'
                  io << "#{WRAPPED_IMAGE}#{fragments.size - 1}Z"
                else
                  io << "#{WRAPPED_EDGE}#{TRUSTED_MARK}W#{fragments.size - 1}Z"
                end
                copied = range.end
                next
              end
              # A temporary inline destination lets the same delimiter
              # boundary rules handle reference and inline links.
              if range.begin >= copied && (key = references.try(&.[range]?))
                io.write(source.to_slice[copied...range.begin])
                fragments << key
                io << "(#{TRUSTED_MARK}R#{fragments.size - 1}Z)"
                copied = range.end
                next
              end
              left = Math.max(copied, range.begin)
              next if range.end <= left
              io.write(source.to_slice[copied...left])
              # Keep line breaks, indentation and quote prefixes in place.
              # Joining lines could make unrelated delimiters match.
              io << source.byte_slice(left...range.end).gsub(/[^> \t\r\n][^\r\n]*/) do |fragment|
                fragments << fragment
                "#{TRUSTED_MARK}W#{fragments.size - 1}Z"
              end
              copied = range.end
            end
            io.write(source.to_slice[copied..])
          end
        end

        private def restore_inline_fragments(text : String, fragments : Array(String)) : String
          text.gsub(INLINE_FRAGMENT_RE) { fragments[($1? || $2).to_i] }
        end

        # Skip leading link definitions stripped by the block parser and
        # footnote bodies, whose inline markup is rendered separately.
        private def definition_lines(paragraph : String, value : String?, footnotes : Bool)
          removed = value ? paragraph.count('\n') - value.count('\n') : 0
          ranges = [] of Range(Int32, Int32)
          body = false
          offset = 0
          paragraph.each_line(chomp: false) do |line|
            body = (body && (line.starts_with?("    ") || line.starts_with?('\t'))) || (footnotes && FOOTNOTE_DEF_RE.matches?(line))
            limit = offset + line.bytesize
            ranges << (offset...limit) if body || removed > 0
            removed -= 1
            offset = limit
          end
          ranges
        end

        # Post-process HTML after rendering
        def postprocess(html : String, config : Models::MarkdownConfig) : String
          result = html

          # === Aggressive pass reduction for postprocess (#559) ===
          # We combine as many HTML post-processors as possible.
          # Order: admonitions + heading_ids first (they can affect structure/ids),
          # then footnotes (which relies on pre-inserted markers), then mermaid.

          do_admonitions = config.admonitions
          do_heading_ids = config.heading_ids

          if do_admonitions || do_heading_ids
            # Combine admonitions and heading_ids into one HTML pass when both active
            if do_admonitions && do_heading_ids
              result = postprocess_admonitions(result, foldable: config.wikilinks)
              result = postprocess_heading_ids(result)
            elsif do_admonitions
              result = postprocess_admonitions(result, foldable: config.wikilinks)
            else
              result = postprocess_heading_ids(result)
            end
          end

          result = postprocess_attributes(result) if image_attributes?(config)
          result = postprocess_footnotes(result, flags: inline_flags(config).copy_with(footnotes: false)) if config.footnotes
          result = postprocess_mermaid(result) if config.mermaid
          result = postprocess_task_list_classes(result) if config.task_lists && config.task_list_classes
          # Last, so anchors from every producer above (the renderer, table cells,
          # footnote sections) get the site's external-link policy.
          result = postprocess_external_links(result, config)

          result
        end

        # Inline-markdown renderer used by definition lists (and now footnote
        # bodies). Delegates to the shared `InlineMarkdown` module so the same
        # rules apply across table cells, `<dt>/<dd>`, and `<section.footnotes>`.
        private def render_inline_md(text : String, flags : InlineMarkdown::Flags) : String
          InlineMarkdown.render(text, flags: flags)
        end

        # What goes between a document's last line and markup a pass appends
        # after it (a container's auto-close `</div>`, the footnote block),
        # given whether that line ended with a newline and the tracker that
        # walked the document. A last line with no newline gets one, so the
        # markup cannot join a raw HTML block ending there (safe mode omits
        # that block whole, appended markup included). A fence or raw-HTML
        # code block the document left open gets its closer
        # (`FenceTracker#open_block_closer`), or the markup would render as
        # text of that block.
        private def document_end_separator(last_line_ended : Bool, tracker : FenceTracker) : String
          closer = tracker.open_block_closer
          return "" if last_line_ended && closer.nil?
          String.build do |io|
            io << '\n' unless last_line_ended
            io << closer << '\n' if closer
          end
        end

        # Safe mode keeps hwaro's own markup through the parser's raw-HTML
        # stripping by marking it: every open tag and comment a pass
        # generates carries this per-process secret (`<del MARK>`,
        # `<!--HWARO-MARK…`), which author content cannot forge — it never
        # reaches any output. `HighlightingRenderer` keeps a marked construct
        # (and a close tag balancing one) and omits all other raw HTML;
        # `untrust` then drops the marks from the rendered HTML. Engine
        # comments keep their `ENGINE_MARKER_PREFIX`.
        TRUSTED_MARK       = "hwaro#{Random::Secure.hex(12)}"
        WRAPPED_EDGE       = "#{TRUSTED_MARK}B"
        WRAPPED_IMAGE      = "#{TRUSTED_MARK}I"
        WRAPPED_IMAGE_RE   = Regex.new("#{WRAPPED_IMAGE}([0-9]+)Z")
        INLINE_FRAGMENT_RE = Regex.new("(?:#{WRAPPED_EDGE})?#{TRUSTED_MARK}[WI]([0-9]+)Z|\\(#{TRUSTED_MARK}R([0-9]+)Z\\)")
        TRUST_RE           = /<!--HWARO-|<[A-Za-z][A-Za-z0-9-]*+/
        UNTRUST_RE         = Regex.new(" ?#{TRUSTED_MARK}")

        # Marks every open tag and engine comment of `html`, which must be
        # entirely hwaro-generated (any author text in it already escaped).
        def trust(html : String, trusted : Bool) : String
          return html unless trusted
          html.gsub(TRUST_RE) { |m| m == "<!--HWARO-" ? "<!--HWARO-#{TRUSTED_MARK}" : "#{m} #{TRUSTED_MARK}" }
        end

        def untrust(html : String) : String
          html.includes?(TRUSTED_MARK) ? html.gsub(UNTRUST_RE, "") : html
        end

        # `<script>`/`<style>`/`<textarea>` bodies are text, not markup: the
        # HTML passes must not rewrite an `"<img …>"` or `"<a href=…>"` JS
        # string (their double-quoted attributes would end it).
        RAW_TEXT_OPEN_RE = /<(script|style|textarea)(?=[\s\/>])/i
        # `$1` = a raw-text opener's name. `<!--` alternates so the scan steps
        # over comments (a commented-out `<!-- <script src="old.js"> -->`
        # opens nothing), and so does a tag one of whose quoted values holds a
        # `<` (`title="<textarea>"`): the last branch stops at that value's
        # `=` and the scan resumes past the whole tag. Every other tag fails
        # that branch at its `>` without a match being built.
        RAW_TEXT_SCAN_RE = /<(?:!--|(script|style|textarea)(?=[\s\/>])|[a-zA-Z][^\s\/<>]*+(?:[^<>=]++|=\s*+"[^"<]*+"|=\s*+'[^'<]*+'|=(?!\s*+["']))*+=\s*+["'])/i
        # A whole opening tag; a quote opens a value only right after `=`.
        RAW_TEXT_TAG_RE = /<[a-zA-Z][^\s\/<>]*+#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}>/
        # The end tag that closes a raw-text body, in any case (`</SCRIPT >`).
        RAW_TEXT_CLOSE_RES = {
          "script"   => /<\/script[\s\/>]/i,
          "style"    => /<\/style[\s\/>]/i,
          "textarea" => /<\/textarea[\s\/>]/i,
        }

        # Byte ranges of raw-text element bodies, from the end of the opening
        # tag up to the close tag, so the opener's own attributes stay markup.
        # An unterminated element ends the scan and an unterminated comment is
        # no comment; neither runs to the end. `comments: true` also lists
        # each comment (`<!--` through `-->`): only the ones outside the
        # bodies, as a browser parses them (`"<!--"` in a script opens none),
        # including those after an unterminated element.
        def raw_text_spans(html : String, comments : Bool = false) : Array(Range(Int32, Int32))
          spans = [] of Range(Int32, Int32)
          pos = 0
          comments_close = true
          tags_close = true
          # Without NO_UTF_CHECK PCRE2 validates the whole page on every call.
          opts = html.valid_encoding? ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
          anchored = opts | Regex::MatchOptions::ANCHORED
          bodies_close = true
          while m = RAW_TEXT_SCAN_RE.match_at_byte_index(html, pos, opts)
            if name = m[1]?
              opener = bodies_close ? RAW_TEXT_TAG_RE.match_at_byte_index(html, m.byte_begin(0), anchored) : nil
              close = opener.try { |o| RAW_TEXT_CLOSE_RES[name.downcase].match_at_byte_index(html, o.byte_end(0), opts) }
              if opener && close
                spans << (opener.byte_end(0)...close.byte_begin(0))
                pos = close.byte_begin(0)
              else
                # Unterminated: the body-only callers (link/image/AMP
                # rewrites) keep stopping here; the heading passes still
                # need the comments after it, so only the bodies stop.
                break unless comments
                bodies_close = false
                pos = m.byte_end(0)
              end
            elsif m[0] == "<!--"
              # No `-->` after one `<!--` means none after any later one.
              # From the `<!--`'s own dashes: `<!-->` and `<!--->` are whole
              # (empty) comments.
              close = Utils::ByteScan.byte_index(html, "-->", m.byte_begin(0) + 2) if comments_close
              comments_close = !close.nil?
              spans << (m.byte_begin(0)...close + 3) if close && comments
              pos = close ? close + 3 : m.byte_end(0)
            else
              # A tag that never ends would be rescanned from every later
              # one; after the first such miss, only step past the match.
              tag = RAW_TEXT_TAG_RE.match_at_byte_index(html, m.byte_begin(0), anchored) if tags_close
              tags_close = !tag.nil?
              pos = tag ? tag.byte_end(0) : m.byte_end(0)
            end
          end
          spans
        end

        # Yields every stretch of `html` outside raw-text bodies and joins the
        # results with those bodies kept verbatim. `scripts: true` yields each
        # `<script>` body too, as a stretch of its own: for a pass whose
        # rewrite is right for the HTML a script inserts
        # (`el.innerHTML = '<a href="/x/">'`), which still never matches
        # across a body's edge.
        def outside_raw_text(html : String, scripts : Bool = false, & : String -> String) : String
          return yield html unless html.matches?(RAW_TEXT_OPEN_RE)

          String.build(html.bytesize) do |io|
            pos = 0
            raw_text_spans(html).each do |span|
              io << yield html.byte_slice(pos, span.begin - pos)
              script = scripts && html.byte_slice(span.end + 2, 6).compare("script", case_insensitive: true) == 0
              if script
                io << yield html.byte_slice(span)
              else
                io.write(html.to_slice[span])
              end
              pos = span.end
            end
            io << yield html.byte_slice(pos)
          end
        end

        # `{…}` attribute blocks on images: the `attributes` switch, or
        # `wikilinks`, whose sized `![[img.png|300]]` embeds are emitted as
        # `![img.png](img.png){width=300}`. Heading blocks stay `attributes`-only.
        def image_attributes?(config : Models::MarkdownConfig) : Bool
          config.attributes || config.wikilinks
        end

        # Builds the shared `InlineMarkdown::Flags` for a markdown config —
        # math plus the F10 opt-in inline markup — so table cells,
        # definition lists, and footnote bodies all see the same set of
        # enabled transforms as the main per-line pass above.
        def inline_flags(config : Models::MarkdownConfig) : InlineMarkdown::Flags
          InlineMarkdown::Flags.new(
            math: config.math,
            ins: config.ins,
            mark: config.mark,
            sub: config.sub,
            sup: config.sup,
            footnotes: config.footnotes,
          )
        end
      end
    end
  end
end
