# Markdown extensions — footnotes.
#
# One file per `# --- X ---` pass of the pre/post-processing pipeline; the
# pass ORDER is fixed in ../markdown_extensions.cr (`preprocess` /
# `postprocess`). Parts only reopen the module: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Content
    module Processors
      module MarkdownExtensions
        # --- Footnotes ---
        # Pre-processing: extract footnote definitions and replace references with placeholders
        FOOTNOTE_DEF_RE = /\A {0,3}\[\^([^\]]+)\]:[ \t]*(.*)$/
        # The link pass stashes a valid inline destination as an LD
        # token. Keep `[^name](url)` a link even if a note shares its label.
        FOOTNOTE_REF_RE = /\[\^([^\]]+)\](?!\(\x00LD)/
        # Occurrence count rides on the number field as `NUM.OCC` (e.g. `1.3`).
        # The `.` separator can't appear in the legacy 3-field `NUM:` form, so a
        # 3-field comment whose text starts with digits+colon is never misread
        # as a count.
        FOOTNOTE_COMMENT_RE = /<!--HWARO-FN:([^:]+):(\d+)(?:\.(\d+))?:(.*?)-->/
        FOOTNOTE_BLOCK_RE   = /\n?<!--HWARO-FOOTNOTES-START-->.*?<!--HWARO-FOOTNOTES-END-->\n?/m

        # Derive an id-safe token from a footnote key. The key can contain ASCII
        # whitespace (`[^my note]`), which is invalid in an `id`/fragment, so
        # collapse runs of whitespace to a single `-` before HTML-escaping the
        # rest. Must be applied identically on the reference side and the
        # li/backref side so forward and backward anchors still match.
        def footnote_id_token(key : String) : String
          HTML.escape(key.gsub(/\s+/, "-"))
        end

        private def footnote_label(key : String) : String
          key.downcase(Unicode::CaseOptions::Fold).split.join(' ')
        end

        # Claim only IDs we actually emit. A label like `a-2025` keeps
        # its anchor unless `a` is really referenced 2,025 times. The
        # fallback suffix cannot itself be a numeric occurrence suffix.
        private def claim_footnote_id(used : Hash(String, Int32), base : String) : String
          token = base
          while used.has_key?(token)
            token = "#{base}-note#{used[base] += 1}"
          end
          used[token] = 1
          token
        end

        # Encode ampersands first so literal entity spellings in a code
        # sample cannot be mistaken for our comment separators on restore.
        private def footnote_payload(value : String) : String
          value.gsub("&", "&amp;").gsub("--", "&#45;&#45;").gsub(":", "&#58;").gsub("\n", "&#10;")
        end

        private def decode_footnote_payload(value : String) : String
          value.gsub("&#58;", ":").gsub("&#45;&#45;", "--").gsub("&#10;", "\n").gsub("&amp;", "&")
        end

        def preprocess_footnotes(content : String, *, trusted : Bool = false) : String
          # Whole-content marker pre-check (memchr-fast): without `[^` there is
          # no footnote definition or reference to process, and without the
          # HWARO comment markers the neutralization gsubs below are identity —
          # skipping keeps both the output AND the in-band-injection defense
          # exactly as before. Any page passing this check transforms as today.
          unless Utils::ByteScan.includes?(content, "[^") ||
                 Utils::ByteScan.includes?(content, "<!--HWARO-FN") ||
                 Utils::ByteScan.includes?(content, "<!--HWARO-FOOTNOTES-")
            return content
          end

          # Neutralize any author-typed HWARO FOOTNOTE markers up front so page
          # content that literally contains the engine's internal comment markers
          # (e.g. docs about hwaro, or a malicious multi-author contributor) can't
          # be promoted into a fabricated <section class="footnotes"> — in-band
          # signaling injection. Inserting a space keeps them valid, inert HTML
          # comments while preventing FOOTNOTE_*_RE from matching them; the engine
          # then emits its OWN markers (no space) below, which postprocess matches.
          # Scoped to the FN/FOOTNOTES markers so the unrelated shortcode
          # placeholder comment (<!--HWARO-SHORTCODE-...-->) is left untouched.
          content = content
            .gsub("<!--HWARO-FN", "<!-- HWARO-FN")
            .gsub("<!--HWARO-FOOTNOTES-", "<!-- HWARO-FOOTNOTES-")

          masked = protect_wrapped_footnotes(content)
          result = render_footnotes(masked, trusted)
          return result if masked.same?(content)
          result.gsub("[#{TRUSTED_MARK}^", "[^").gsub("\x00#{TRUSTED_MARK}\x00", "`")
        end

        # Skip the block scan when no paragraph can contain a reference
        # and backticks on two different lines. No per-line strings.
        private def wrapped_note_candidate?(content : String) : Bool
          return false unless content.byte_index('`')
          bytes = content.to_slice
          ticks = start = 0
          note = false
          while start < bytes.size
            stop = content.byte_index('\n', start) || bytes.size
            if stop == start
              ticks = 0
              note = false
            else
              line = bytes[start...stop]
              ticks += 1 if line.includes?('`'.ord)
              note ||= line.includes?('^'.ord)
              return true if note && ticks > 1
            end
            start = stop + 1
          end
          false
        end

        # Both passes below operate on individual lines. Hide a wrapped
        # span's ticks too: its closer could otherwise pair with the next
        # opening tick and hide a real note between them.
        private def protect_wrapped_footnotes(content : String) : String
          return content unless wrapped_note_candidate?(content)

          blocks = MarkdownEngine::Blocks.new
          blocks.parse(content)
          inline = MarkdownEngine::Inline.new(blocks.links)
          source = blocks.source
          output = nil
          copied = 0
          blocks.entries.each do |node|
            next unless (node.kind.paragraph? || node.kind.heading?) && node.first >= 0
            first = node.first
            bytes = source.to_slice[first...node.limit]
            next unless bytes.includes?('\n'.ord) && bytes.includes?('`'.ord) && bytes.includes?('^'.ord)
            paragraph = source.byte_slice(first...node.limit)
            excluded = definition_lines(paragraph, node.value)
            inline.each_code_span(paragraph, excluded) do |start, finish|
              next unless paragraph.to_slice[start...finish].includes?('\n'.ord)
              span = paragraph.byte_slice(start...finish)
              io = output ||= String::Builder.new(source.bytesize)
              io.write(source.to_slice[copied...first + start])
              io << span.gsub("`", "\x00#{TRUSTED_MARK}\x00").gsub("[^", "[#{TRUSTED_MARK}^")
              copied = first + finish
            end
          end
          return content unless io = output
          io.write(source.to_slice[copied..])
          io.to_s
        end

        # Skip leading link definitions stripped by the block parser and
        # footnote bodies, whose inline markup is rendered separately.
        private def definition_lines(paragraph : String, value : String?)
          removed = value ? paragraph.count('\n') - value.count('\n') : 0
          ranges = [] of Range(Int32, Int32)
          body = false
          offset = 0
          paragraph.each_line(chomp: false) do |line|
            body = (body && (line.starts_with?("    ") || line.starts_with?('\t'))) || FOOTNOTE_DEF_RE.matches?(line)
            limit = offset + line.bytesize
            ranges << (offset...limit) if body || removed > 0
            removed -= 1
            offset = limit
          end
          ranges
        end

        private def render_footnotes(content : String, trusted : Bool) : String
          # Extract and remove footnote definitions — but only OUTSIDE fenced code
          # blocks, so a ``` [^1]: ... ``` syntax example isn't silently eaten.
          # A definition collects 4-space/tab-indented continuation lines
          # (GFM/pandoc style), including blank-line-separated paragraphs:
          # soft-wrapped lines join with "\n", a held blank line becomes a
          # "\n\n" paragraph break when (and only when) the next non-blank
          # line is indented too. Lazy (unindented) continuation is NOT
          # supported — it would eat the regular paragraph after a
          # definition. Consumed lines are replaced with bare "\n" so the
          # surrounding CommonMark block structure is unchanged.
          footnotes = {} of String => String
          # Case-folded label → first definition key: GFM matches footnote
          # labels like link labels, so `[^Note]` finds `[^note]:`.
          labels = {} of String => String
          pending_key = nil.as(String?)
          body = nil.as(String::Builder?)
          duplicate = false
          pending_blank = false
          tracker = FenceTracker.new
          cleaned = String.build do |io|
            content.each_line(chomp: false) do |line|
              # Collection takes precedence over fence tracking: an indented
              # continuation after a held blank would otherwise read as an
              # indented-code run opener. Consumed lines are not fed to the
              # tracker — they are all blank or indented, so at worst its
              # blank/list state is stale-conservative (under-protective,
              # matching pre-collection behavior) for the line that ends
              # the collection.
              if key = pending_key
                if line.strip.empty?
                  pending_blank = true
                  io << line
                  next
                elsif line.starts_with?("    ") || line.starts_with?('\t')
                  # A bare `[^1]:` starts its body here, with no separator.
                  # Only allocate a builder on the first continuation.
                  # A duplicate consumes its lines without storing any text.
                  unless duplicate
                    buffer = body ||= String::Builder.new(footnotes[key])
                    buffer << (pending_blank ? "\n\n" : "\n") unless buffer.empty?
                    buffer << line.strip
                  end
                  pending_blank = false
                  io << "\n"
                  next
                end
                footnotes[key] = body.to_s if body
                body = nil
                pending_key = nil
                pending_blank = false
              end

              if tracker.fence_line?(line) || tracker.html_block_line?
                io << line
                next
              end

              if m = line.match(FOOTNOTE_DEF_RE)
                # The first definition of a key wins (cmark-gfm); a later
                # one is still consumed, with its continuation lines.
                key = m[1]
                duplicate = footnotes.has_key?(key)
                unless duplicate
                  # On CRLF input the capture carries a trailing CR.
                  footnotes[key] = m[2].rstrip
                  labels[footnote_label(key)] ||= key
                end
                pending_key = key
                io << "\n"
              else
                io << line
              end
            end
          end

          if (last_key = pending_key) && body
            footnotes[last_key] = body.to_s
          end
          return cleaned if footnotes.empty?

          # Replace references with superscript HTML placeholders — fence-aware
          # so a `[^1]` shown inside a code block stays verbatim, and inline
          # code spans are stashed so a literal `` `[^1]` `` survives too.
          ids = Hash(String, Int32).new(1)
          ref_order = {} of String => {Int32, String}
          # Per-key occurrence counter so repeated references of the same
          # footnote get unique ids (fnref-KEY, fnref-KEY-2, …) instead of
          # emitting duplicate `id` attributes (invalid HTML, ambiguous backref).
          ref_occurrences = Hash(String, Int32).new(0)
          result = process_lines_fence_aware(cleaned) do |line|
            next line unless line.includes?("[^")
            # A definition left here was a literal example in raw HTML.
            next line if FOOTNOTE_DEF_RE.matches?(line)

            transform_outside_code_spans(line) do |stashed|
              stashed.gsub(FOOTNOTE_REF_RE) do |full_match|
                next full_match if backslash_escaped?(stashed, $~.byte_begin(0))
                key = $~[1]
                unless footnotes.has_key?(key)
                  next full_match unless label_key = labels[footnote_label(key)]?
                  key = label_key
                end

                num, token = ref_order[key] ||= {ref_order.size + 1, claim_footnote_id(ids, key.gsub(/\s+/, "-"))}
                ref_occurrences[key] += 1
                occ = ref_occurrences[key]
                escaped_key = HTML.escape(token)
                ref_id = occ == 1 ? escaped_key : HTML.escape(claim_footnote_id(ids, "#{token}-#{occ}"))
                trust("<sup class=\"footnote-ref\"><a href=\"#fn-#{escaped_key}\" id=\"fnref-#{ref_id}\">[#{num}]</a></sup>", trusted)
              end
            end
          end

          # Store footnotes data in a special HTML comment for postprocessing
          # Appended with one builder: `result +=` per note recopied the whole
          # page each time, quadratic in the footnote count.
          return result if ref_order.empty?
          String.build(result.bytesize + ref_order.size * 64) do |io|
            # Outside a fence the page left open, on a line of its own.
            io << result << document_end_separator(result.ends_with?('\n'), tracker)
            io << trust("\n<!--HWARO-FOOTNOTES-START-->\n", trusted)
            ref_order.each do |key, (num, token)|
              text = footnotes[key]? || ""
              occ = ref_occurrences[key]? || 1
              safe_key = footnote_payload(token)
              safe_text = footnote_payload(text)
              io << trust("<!--HWARO-", trusted) << "FN:" << safe_key << ':' << num << '.' << occ << ':' << safe_text << "-->\n"
            end
            io << trust("<!--HWARO-FOOTNOTES-END-->\n", trusted)
          end
        end

        # Post-processing: convert footnote comments to HTML section.
        # `flags.math` renders `$…$` spans in footnote bodies as math, their
        # internals untouched by emphasis/strikethrough; `flags` also threads
        # the F10 opt-in inline markup (ins/mark/sub/sup).
        def postprocess_footnotes(html : String, *, flags : InlineMarkdown::Flags = InlineMarkdown::Flags.new) : String
          return html unless Utils::ByteScan.includes?(html, "<!--HWARO-FOOTNOTES-START-->")

          # Extract footnote data from comments
          footnotes = [] of {key: String, num: Int32, occ: Int32, text: String}
          html.scan(FOOTNOTE_COMMENT_RE) do |match|
            # Unescape the comment-safe encoding
            key = decode_footnote_payload(match[1])
            text = decode_footnote_payload(match[4])
            num = match[2].to_i? || 0
            # Occurrence count is optional: older/hand-written 3-field comments
            # (no count) fall back to a single backref.
            occ = match[3]?.try(&.to_i?) || 1
            next if num <= 0
            footnotes << {key: key, num: num, occ: occ, text: text}
          end

          return html if footnotes.empty?

          # First-reference tokens travel in the comments. Reserve them
          # before reconstructing repeat IDs. Each repeat has a distinct
          # numeric suffix, so repeats cannot conflict with one another.
          ids = Hash(String, Int32).new(1)
          if footnotes.any? { |fn| fn[:occ] > 1 }
            footnotes.each { |fn| claim_footnote_id(ids, fn[:key]) }
          end

          # Build footnotes section. Body text is rendered through the shared
          # inline-md helper so `` `code` ``/`*em*`/`[link](url)`/`~~del~~`
          # inside a footnote behave the same way they do in table cells and
          # definition lists.
          section = String.build do |str|
            str << "<section class=\"footnotes\">\n<hr>\n<ol>\n"
            footnotes.sort_by { |fn| fn[:num] }.each do |fn|
              escaped_key = footnote_id_token(fn[:key])
              str << "<li id=\"fn-#{escaped_key}\">\n"
              # One backref per reference occurrence so every `fnref-\u2026` id is
              # reachable (cmark-gfm/pandoc behavior): \u21A9, \u21A92, \u21A93, \u2026
              backrefs = String.build do |b|
                (1..fn[:occ]).each do |i|
                  target = i == 1 ? escaped_key : HTML.escape(claim_footnote_id(ids, "#{fn[:key]}-#{i}"))
                  label = i == 1 ? "\u21A9" : "\u21A9#{i}"
                  b << ' ' if i > 1
                  b << "<a href=\"#fnref-#{target}\" class=\"footnote-backref\">#{label}</a>"
                end
              end
              # Multi-paragraph bodies (blank-line-separated in the source)
              # render one <p> each, backrefs inside the LAST one (GFM
              # placement). A single-paragraph body produces exactly the
              # pre-multi-line output.
              paragraphs = fn[:text].split(/\n{2,}/)
              paragraphs.each_with_index do |para, idx|
                rendered_text = InlineMarkdown.render(para, flags: flags)
                rendered_text = wrap_rendered_math(rendered_text) if flags.math
                if idx == paragraphs.size - 1
                  str << "<p>#{rendered_text} #{backrefs}</p>\n"
                else
                  str << "<p>#{rendered_text}</p>\n"
                end
              end
              str << "</li>\n"
            end
            str << "</ol>\n</section>\n"
          end

          # Replace the comment block with the rendered section. gsub (not sub)
          # so the section is emitted once and any additional marker block is
          # removed rather than leaking the raw engine comments into output.
          first = true
          html.gsub(FOOTNOTE_BLOCK_RE) do
            if first
              first = false
              section
            else
              ""
            end
          end
        end
      end
    end
  end
end
