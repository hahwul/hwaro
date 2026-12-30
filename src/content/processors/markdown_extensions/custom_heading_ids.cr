# Markdown extensions — custom heading ids ({#id}) and fence-aware line passes.
#
# One file per `# --- X ---` pass of the pre/post-processing pipeline; the
# pass ORDER is fixed in ../markdown_extensions.cr (`preprocess` /
# `postprocess`). Parts only reopen the module: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Content
    module Processors
      module MarkdownExtensions
        # --- Custom Heading IDs ---
        # `## My Heading {#custom-id}` → `## My Heading <!--HID:custom-id-->`
        # The marker survives rendering and is converted to an `id="..."`
        # attribute in `postprocess_heading_ids`.
        # Restricting the id charset to `[\w][\w:-]*` keeps it valid as an
        # HTML id without further escaping (no quote, `<` or `&` can occur
        # in it). A leading digit is deliberately allowed: that's the HTML5
        # rule, and hwaro's own auto-slugs already produce digit-leading ids
        # like `1-create-a-project` for `## 1. Create a project`, so a
        # translated heading has to be able to pin that same anchor (#792).
        # CommonMark allows up to 3 leading spaces before an ATX heading, which
        # we capture and preserve so the parser still recognises the line as a heading.
        # Permit a space-separated closing hash run after the block.
        # `\r?` before `$`: CRLF content otherwise never matches and the id is
        # silently dropped.
        HEADING_ID_RE = /^((?: {0,3}>[ \t]?)*+ {0,3})(\#{1,6})[ \t]++(.*?)\{\#([\w][\w:-]*+)\}(?:[ \t]++\#++)?+[ \t]*+\r?$/

        # --- Custom Attributes (F9) ---
        # Generalized `{#id .class key=val}` attribute blocks — headings and
        # inline images. See `markdown_attributes.cr` for the token grammar.
        # Deliberately broader than HEADING_ID_RE's brace group
        # (`[^{}]+` vs `\#[\w][\w:-]*`): this is what makes the two
        # regexes disjoint on `## H {#id}` (HEADING_ID_RE wins) while still
        # catching `## H {#id .class}` (falls through to this one, since
        # HEADING_ID_RE requires the braces to contain ONLY `#id`).
        HEADING_ATTR_RE = /^((?: {0,3}>[ \t]?)*+ {0,3})(\#{1,6})[ \t]++(.*?)\{([^{}]++)\}(?:[ \t]++\#++)?+[ \t]*+\r?$/
        # Anchored just after an inline image's closing parenthesis.
        IMAGE_ATTR_RE = /\{([^{}]++)\}/

        # A list marker or its continuation indentation may precede the
        # opening hashes. Ask the block parser which lines really open ATX
        # headings so "2. ## ..." in a paragraph stays text.
        private def heading_offsets(content : String) : Hash(Int32, Int32)
          blocks = MarkdownEngine::Blocks.new
          blocks.parse(content)
          offsets = {} of Int32 => Int32
          bytes = blocks.source.to_slice
          blocks.entries.each do |node|
            next unless node.kind.heading? && node.first > 0
            pos = node.first
            while pos > 0 && (bytes[pos - 1] === ' ' || bytes[pos - 1] === '\t')
              pos -= 1
            end
            next unless pos >= node.number && bytes[pos - 1] === '#'
            marker = pos - node.number
            start = marker
            while start > 0 && !(bytes[start - 1] === '\n')
              start -= 1
            end
            offsets[start] = marker - start
          end
          offsets
        end

        private def preprocess_attributes(content : String, config : Models::MarkdownConfig, fragments : Array(String)?) : String
          scan = Utils::ByteScan
          images = image_attributes?(config)
          wrapped = images && fragments && scan.includes?(content, WRAPPED_IMAGE)
          return content unless wrapped || (config.heading_ids && (scan.includes?(content, "{#") || scan.includes?(content, "<!--HID:"))) ||
                                (images && (content.includes?('{') || scan.includes?(content, "<!--HATTR:")))
          # Keep the offsets used for list headings in the same source
          # coordinates as the parser, including for standalone callers.
          content = MarkdownEngine::Lexical.normalize_breaks(content)
          content = content.gsub('\0', '\uFFFD') if content.includes?('\0')
          offsets = nil
          inline = nil
          note_end = 0
          if config.math && content.includes?('$')
            formulas = [] of Range(Int32, Int32)
            each_math_source(content) do |start, formula|
              formulas << (start...start + formula.bytesize)
            end
          end
          process_lines_fence_aware(content) do |line, _, tracker, offset|
            transformed = line
            # Author-typed engine markers are neutralized before the
            # branches below inject the real ones — same in-band-signaling
            # protection footnotes get (see preprocess_footnotes), but
            # per-line and code-span-safe: a literal `<!--HID:x-->` in
            # inline code or a fenced example stays byte-identical (it's
            # inert there — the parser entity-escapes it), while one typed in
            # prose can no longer smuggle an id or attributes onto a
            # heading.
            if config.heading_ids && scan.includes?(transformed, "<!--HID:")
              transformed = transform_outside_code_spans(transformed) do |stashed|
                stashed.gsub("<!--HID:", "<!-- HID:")
              end
            end

            if images && scan.includes?(transformed, "<!--HATTR:")
              transformed = transform_outside_code_spans(transformed) do |stashed|
                stashed.gsub("<!--HATTR:", "<!-- HATTR:")
              end
            end

            # Footnote bodies have their own inline renderer. A marker
            # created here would become literal text in that renderer.
            if config.footnotes
              next transformed if offset < note_end
              if !tracker.html_block_line? && FOOTNOTE_DEF_RE.matches?(line)
                note_end = footnote_end(content, offset + line.bytesize)
                next transformed
              end
            end
            next transformed if tracker.html_block_line?
            # Inside a note the original attribute block is restored
            # with the other fragments. Elsewhere apply the same policy
            # used for images that fit on a single line.
            if wrapped && fragments && scan.includes?(transformed, WRAPPED_IMAGE)
              transformed = transformed.gsub(WRAPPED_IMAGE_RE) do
                block = fragments[$1.to_i]
                image_attribute_marker(block.byte_slice(1, block.bytesize - 2), config.safe, nil) || block
              end
            end
            next transformed unless transformed.includes?('{')

            # An attached block on the last image belongs to that image.
            # Consume it before matching a heading suffix on the same line.
            if images && scan.includes?(transformed, "![")
              scanner = inline ||= MarkdownEngine::Inline.new(MarkdownEngine::Links.new)
              transformed = image_attribute_blocks(transformed, offset, config.safe, scanner, fragments, formulas)
            end
            next transformed unless transformed.includes?('#') && transformed.includes?('{')
            column = 0
            unless line.starts_with?('#')
              starts = offsets ||= heading_offsets(content)
              next transformed unless column = starts[offset]?
            end
            next transformed if formulas && Utils::TextUtils.covered?(formulas, offset + column)
            heading = transformed.byte_slice(column..)
            if config.heading_ids && (m = heading.match(HEADING_ID_RE))
              next transformed if escaped_brace?(heading, m.byte_begin(4) - 2)
              marker = "<!--HID:#{m[4]}-->"
            elsif config.attributes && (m = heading.match(HEADING_ATTR_RE))
              next transformed if escaped_brace?(heading, m.byte_begin(4) - 1)
              next transformed unless payload = attribute_payload(m[4], fragments)
              marker = "<!--HATTR:#{payload}-->"
            else
              next transformed
            end
            suffix = config.safe ? "" : " #{marker}"
            "#{transformed.byte_slice(0...column)}#{m[1]}#{m[2]} #{m[3].rstrip}#{suffix}#{heading.byte_slice(m.byte_end(0)..)}"
          end
        end

        # Let the inline parser distinguish HTML tags from code spans,
        # comments and angle-bracket destinations. The example between
        # two code tags may itself contain '<' or nested markup.
        private def code_element_ranges(text, scanner, excluded) : Array(Range(Int32, Int32))?
          return unless text.includes?('<') && text.matches?(/<code(?=[\s>])/i)
          spans = [] of Range(Int32, Int32)
          depth = opening = 0
          scanner.each_literal(text, excluded) do |start, finish, kind|
            next unless kind == :tag
            tag = text.byte_slice(start...finish)
            if tag.matches?(/\A<code(?=[\s>])/i) && !tag.ends_with?("/>")
              opening = start if depth == 0
              depth += 1
            elsif depth > 0 && tag.matches?(/\A<\/code\s*>\z/i)
              depth -= 1
              spans << (opening...finish) if depth == 0
            end
          end
          spans
        end

        # Only a real image can own a block. In particular, skip escaped
        # openers, code, comments and literal examples in math.
        private def image_attribute_blocks(line, offset, safe, scanner, fragments, formulas)
          destination = -1
          output = nil
          copied = 0
          excluded = [] of Range(Int32, Int32)
          excluded = code_element_ranges(line, scanner, excluded) || excluded
          scanner.each_literal(line, excluded) do |start, finish, kind|
            if kind == :image
              destination = finish + 2
              next
            end
            next unless kind == :destination && start == destination
            brace = finish + 1
            next unless line.byte_at?(brace) === '{'
            next if formulas && Utils::TextUtils.covered?(formulas, offset + brace)
            next unless attr = image_attribute_match(line, brace)
            next unless marker = image_attribute_marker(attr[1], safe, fragments)
            io = output ||= String::Builder.new(line.bytesize)
            io.write(line.to_slice[copied...brace])
            io << marker
            copied = attr.byte_end(0)
          end
          return line unless output
          output.write(line.to_slice[copied..])
          output.to_s
        end

        private def image_attribute_match(line : String, brace : Int32) : Regex::MatchData?
          options = Regex::MatchOptions::ANCHORED | Regex::MatchOptions::NO_UTF_CHECK
          return unless match = IMAGE_ATTR_RE.match_at_byte_index(line, brace, options)
          return if match[1].includes?('\n')
          match
        end

        private def image_attribute_marker(value : String, safe : Bool, fragments : Array(String)?) : String?
          return unless payload = attribute_payload(value, fragments)
          safe ? "" : "<!--HATTR:i#{payload}-->"
        end

        private def attribute_payload(value : String, fragments : Array(String)?) : String?
          value = restore_inline_fragments(value, fragments) if fragments
          MarkdownAttributes.encode(value) if MarkdownAttributes.parse(value)
        end

        # True when the attribute block's `{` at byte `brace` of `line` is
        # backslash-escaped (an odd run of `\` right before it): `\{#id}` is
        # literal text, `\\{#id}` still an id block. Checked here, not in
        # HEADING_ID_RE / HEADING_ATTR_RE: a per-character escape alternation
        # in their text group exhausts the JIT stack on long heading lines.
        # Also read by Includes, whose heading lookups must agree with the id.
        def escaped_brace?(line : String, brace : Int32) : Bool
          backslash_escaped?(line, brace)
        end

        private def backslash_escaped?(line : String, offset : Int32) : Bool
          run = 0
          while offset - run > 0 && line.byte_at(offset - run - 1) == '\\'.ord
            run += 1
          end
          run.odd?
        end

        # Engine-generated marker comments (footnote data blocks, shortcode
        # placeholders) start with this prefix and must pass through the
        # transforming passes verbatim: a footnote body containing `~~x~~` or
        # `$x$` lives inside a `<!--HWARO-FN:…-->` line until postprocess,
        # and rewriting it there corrupts the data. Author-typed lookalikes
        # are neutralized to `<!-- HWARO-` (with a space) by
        # preprocess_footnotes before this prefix check can match them.
        ENGINE_MARKER_PREFIX = "<!--HWARO-"

        # A line the transforming passes leave verbatim. A shortcode
        # placeholder followed by text is not one: that text is the author's
        # Markdown, as it would be with the call mid-line.
        private def engine_marker_line?(line : String) : Bool
          line.starts_with?(ENGINE_MARKER_PREFIX) && !InlineMarkdown::SHORTCODE_PLACEHOLDER_LEADS_TEXT_RE.matches?(line)
        end

        # Unified fence-aware line processor.
        # This allows multiple extensions (task lists, strikethrough, etc.)
        # to be applied in a *single* pass over the document instead of
        # separate full-string walks. This is the main optimization for
        # reducing regex passes in MarkdownExtensions (see issue #559).
        # Fence state (nested fences, indented code, closing-fence rules)
        # lives in the shared FenceTracker.
        #
        # Keep only one line of lookahead for task lists. Fence delimiters,
        # fence content and engine marker lines pass through verbatim.
        private def process_lines_fence_aware(content : String, &) : String
          tracker = FenceTracker.new
          lines = content.each_line(chomp: false)
          line = lines.next
          output = nil
          copied = offset = 0
          while line.is_a?(String)
            following = lines.next
            unless tracker.fence_line?(line) || engine_marker_line?(line)
              replacement = yield(line, following.as?(String), tracker, offset)
              unless replacement.same?(line)
                io = output ||= String::Builder.new(content.bytesize)
                io.write(content.to_slice[copied...offset])
                io << replacement
                copied = offset + line.bytesize
              end
            end
            offset += line.bytesize
            line = following
          end
          return content unless io = output
          io.write(content.to_slice[copied..])
          io.to_s
        end

        HID_MARKER_RE = /<!--HID:([\w][\w:-]*)-->/

        # Step over complete tags, including their quoted attributes. Treat a
        # comment or a raw-text body as a single opaque range, even when it
        # contains an unmatched opening or closing heading tag.
        def each_markup(html : String, & : Int32, Int32, Bool ->) : Nil
          if Utils::ByteScan.includes?(html, "<!--") || html.matches?(RAW_TEXT_OPEN_RE)
            hidden = raw_text_spans(html, comments: true)
          end
          index = pos = 0
          while pos < html.bytesize
            start = html.byte_index('<', pos) || html.bytesize
            while (span = hidden.try(&.[index]?)) && span.begin < pos
              index += 1
            end
            if span && span.begin <= start
              yield span.begin, span.end, true
              pos = span.end
              index += 1
            elsif start == html.bytesize
              break
            else
              pos = start + 1
              next unless byte = html.byte_at?(pos)
              next unless byte.unsafe_chr.ascii_letter? || byte === '/' || byte === '!' || byte === '?'
              # An unterminated comment has no range. Do not let it hide
              # all later headings.
              next if byte === '!' && html.byte_at?(pos + 1) === '-' && html.byte_at?(pos + 2) === '-'
              pos, _ = Utils::TextUtils.scan_html_tag(html, start)
              yield start, pos, false
            end
          end
        end

        # Byte offsets let every consumer preserve the spelling of the tags
        # and skip copying unchanged sections of a document.
        record HeadingSpan, level : Int32, name_end : Int32, body_start : Int32, body_end : Int32 do
          def attributes(html : String) : String
            html.byte_slice(name_end...body_start - 1)
          end

          def inner(html : String) : String
            html.byte_slice(body_start...body_end)
          end
        end

        def each_heading(html : String, & : HeadingSpan ->) : Nil
          opening = nil
          each_markup(html) do |start, finish, hidden|
            next if hidden
            close = html.byte_at(start + 1) === '/'
            name = start + (close ? 2 : 1)
            next unless html.byte_at?(name).in?('h'.ord, 'H'.ord)
            next unless digit = html.byte_at?(name + 1)
            next unless '1'.ord <= digit <= '6'.ord
            next unless delimiter = html.byte_at?(name + 2)
            next unless delimiter === '>' || delimiter.unsafe_chr.ascii_whitespace?
            level = digit.to_i - '0'.ord
            if close
              if (tag = opening) && tag.level == level
                yield tag.copy_with(body_end: start)
                opening = nil
              end
            else
              opening = HeadingSpan.new(level, name + 2, finish, finish)
            end
          end
        end

        # Replace only the attributes and body. A hook can choose mixed-case
        # tag names, or add markup on either side of the heading text.
        private def rewrite_headings(html : String, & : String, String -> String?) : String
          output = nil
          copied = 0
          each_heading(html) do |heading|
            next unless replacement = yield heading.attributes(html), heading.inner(html)
            io = output ||= String::Builder.new(html.bytesize)
            io.write(html.to_slice[copied...heading.name_end])
            io << replacement
            copied = heading.body_end
          end
          return html unless output
          output.write(html.to_slice[copied..])
          output.to_s
        end

        def postprocess_heading_ids(html : String) : String
          return html unless Utils::ByteScan.includes?(html, "<!--HID:")

          rewrite_headings(html) do |attrs, inner|
            next unless hid_match = inner.match(HID_MARKER_RE)
            cleaned_inner = inner.sub(hid_match[0], "").rstrip
            new_attrs = MarkdownAttributes.set_attribute(attrs, "id", hid_match[1])
            "#{new_attrs}>#{cleaned_inner}"
          end
        end
      end
    end
  end
end
