# Markdown processor — post-render HTML passes (heading anchors, lazy images, emoji).
#
# Reopens `Processors::Markdown`; the part require order lives in
# ../markdown.cr. Parts only reopen the class: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Content
    module Processors
      class Markdown
        # Regex for matching h1-h6 tags with IDs to insert anchor links.
        # Attribute scans here and below are quote-aware (a `>` inside a
        # quoted value, e.g. title="a > b", is legal HTML5 and must not end
        # the tag) and the `id` key uses a `(?<![\w-])` guard so `data-id=`
        # never counts as the element's id. Possessive, so a long unquoted
        # value (an inline `data-x=…`) does not exhaust the PCRE JIT stack:
        # the prefix stops only at an `i` that starts a non-empty `id="…"`,
        # the first one the lazy `(?:…)*?id="…"` scan would have taken.
        ANCHOR_LINK_REGEX = /<(h[1-6])((?:[^>"'i]++|(?<![\w-])i(?!d="[^"]++")|(?<=[\w-])i|"[^"]*+"|'[^']*+')*+(?<![\w-])id="([^"]+)"#{Utils::TextUtils::HTML_TAG_ATTRS})>(.*?)<\/\1>/m

        # Regex for post_process_html — lightweight replacements for XML.parse_html
        # Matches <h1>…</h1> through <h6>…</h6>, capturing tag name, level digit, attributes, and inner HTML
        # The inner group is `.*?`, not `.+?`: an EMPTY heading (`##` with no
        # text, or one whose only content was a stripped `{#id}` block) must
        # still match on its own. With `.+?` the empty `<h2></h2>` could not
        # match, so the scan slid on and paired that opening tag with the NEXT
        # heading's `</h2>` — handing the empty heading the following
        # heading's id and leaving the real one with none, which also broke
        # the render-hooks convergence invariant (HookedRenderer#heading gets
        # this right).
        HEADING_TAG_REGEX = /<(h([1-6]))(\s#{Utils::TextUtils::HTML_TAG_ATTRS})?>(.*?)<\/h\2>/mi
        # Matches <img ...> tags that do NOT already have a loading= attribute
        # (the lookahead is quote-aware too, so a loading= sitting after a
        # quoted `>` is still seen, and `data-loading=` doesn't count).
        # Both scans are possessive, so a long unquoted value (an inline
        # `src=data:…`) does not exhaust the PCRE JIT stack: the lookahead
        # stops only at an `l` that starts `loading=`, and the capture stops
        # at the whitespace / `/` before the closing `>` as the lazy
        # `(?:…)*?\s*\/?>` did.
        IMG_LAZY_REGEX = /<img(?!(?:[^>"'l]++|(?<![\w-])l(?!oading\s*=)|(?<=[\w-])l|"[^"]*+"|'[^']*+')*+(?<![\w-])loading\s*=)((?:[^>"'\s\/]++|\s++(?!\/?>)|\/(?!>)|"[^"]*+"|'[^']*+')*+)\s*\/?>/i
        # Extracts id="value" from an attribute string
        ID_ATTR_REGEX = /(?<![\w-])id\s*=\s*["']([^"']+)["']/

        # Render with anchor links inserted into headings
        def render_with_anchors(content : String, highlight : Bool = true, safe : Bool = false, anchor_style : String = "heading", lazy_loading : Bool = false, emoji : Bool = false, markdown_config : Models::MarkdownConfig? = nil,
                                hooks : Content::Processors::RenderHooks::HookRenderContext? = nil, *, heading_labels : Hash(String, String)? = nil, collect_toc : Bool = true) : Tuple(String, Array(Models::TocHeader))
          html, toc = render(content, highlight, safe, lazy_loading, emoji, markdown_config, hooks: hooks, heading_labels: heading_labels, collect_toc: collect_toc)
          html_with_anchors = insert_anchor_links_to_html(html, anchor_style)
          {html_with_anchors, toc}
        end

        # Byte spans covered by `<!-- … -->` comments (and raw-text elements,
        # see below) in the rendered HTML.
        #
        # A heading that lives inside a comment is invisible in the browser, so
        # the heading passes below must leave it alone: otherwise a
        # commented-out section shows up in the VISIBLE table of contents and
        # links to an anchor the reader can never reach, and the comment body
        # gets an `id=` and a 🔗 anchor injected into it. Headings inside fenced
        # code blocks and code spans are already immune — the parser entity-escapes
        # `<` there, so `&lt;h2&gt;` never matches and `&lt;!--` never opens a
        # span here either.
        #
        # One scan finds both, as a browser parses them: a `"<!--"` JS string
        # opens no comment (a separate comment scan hid every heading up to
        # the next `-->`), a `<script` inside a comment opens no body, and an
        # `"<h2>…</h2>"` JS string gets no `id="…"` (which ends the string) or
        # TOC entry. An UNTERMINATED `<!--` or raw-text element masks nothing
        # (it is far more likely a stray sequence than a runaway comment).
        # The spans come sorted and disjoint, so `in_comment?` can
        # binary-search: a linear scan per heading was quadratic on a page
        # with thousands of headings and scripts.
        private def html_comment_spans(html : String) : Array(Range(Int32, Int32))
          return [] of Range(Int32, Int32) unless Utils::ByteScan.includes?(html, "<!--") || html.matches?(MarkdownExtensions::RAW_TEXT_OPEN_RE)
          MarkdownExtensions.raw_text_spans(html, comments: true)
        end

        # True when a match starting at `offset` (a BYTE offset, as reported by
        # `Regex::MatchData#byte_begin`) opens inside one of `spans` (sorted,
        # disjoint — see `html_comment_spans`).
        private def in_comment?(spans : Array(Range(Int32, Int32)), offset : Int32) : Bool
          span = spans.bsearch { |candidate| candidate.end > offset }
          !span.nil? && span.begin <= offset
        end

        # Insert anchor links into headings
        # Note: This modifies the HTML string directly since XML node manipulation is limited
        private def insert_anchor_links_to_html(html : String, style : String = "heading") : String
          return html unless style == "before" || style == "after"
          return html unless Utils::ByteScan.includes?(html, "<h")

          comment_spans = html_comment_spans(html)
          before = style == "before"
          copied = 0
          output = nil
          html.scan(ANCHOR_LINK_REGEX) do |match|
            next if in_comment?(comment_spans, match.byte_begin(0))
            at = before ? match.byte_begin(4) : match.byte_end(4)
            io = output ||= String::Builder.new(html.bytesize + 256)
            io.write(html.to_slice[copied, at - copied])
            io << ' ' unless before
            io << %(<a class="anchor" href="#)
            io.write(html.to_slice[match.byte_begin(3)...match.byte_end(3)])
            io << %(" aria-hidden="true">🔗</a>)
            io << ' ' if before
            copied = at
          end
          return html unless output
          output.write(html.to_slice[copied..])
          output.to_s
        end

        HEADING_OPEN_REGEX  = /<h([1-6])(?:\s#{Utils::TextUtils::HTML_TAG_ATTRS})?>/i
        HEADING_CLOSE_REGEX = /<\/h([1-6])>/i

        # Lightweight regex-based post-processing.
        # Replaces the previous XML.parse_html approach which constructed a full
        # DOM tree for every page — very expensive for large sites.
        private def post_process_html(html : String, has_headers : Bool, process_images : Bool, emoji : Bool, heading_labels : Hash(String, String)?, collect_toc : Bool) : Tuple(String, Array(Models::TocHeader))
          result = html

          # 1. Lazy-load images: add loading="lazy" to <img> tags missing it
          if process_images
            result = MarkdownExtensions.outside_raw_text(result) do |chunk|
              chunk.gsub(IMG_LAZY_REGEX) do |_|
                attrs = $1
                # Insert loading="lazy" before the closing /> or >
                "<img loading=\"lazy\"#{attrs} />"
              end
            end
          end

          # 2. Extract TOC headers and inject missing id attributes
          roots = [] of Models::TocHeader

          if has_headers
            # Heading IDs are part of the body even when no one uses the tree.
            stack = [] of Models::TocHeader if collect_toc
            used_ids = Set(String).new
            id_counters = Hash(String, Int32).new(0)

            # Spans are measured against the post-lazy-load `result`, which is
            # exactly the string the heading scan reads, so the byte offsets line up.
            comment_spans = html_comment_spans(result)

            # Keep the original HTML if every heading already has its ID.
            updated = nil
            copied = 0
            Utils::TextUtils.scan_headings(result, HEADING_TAG_REGEX, HEADING_OPEN_REGEX, HEADING_CLOSE_REGEX) do |match|
              # A commented-out heading is invisible: it gets no id, and no TOC
              # entry (see `html_comment_spans`).
              next if in_comment?(comment_spans, match.byte_begin(0))

              # Group 1 ends immediately before the attributes, if any.
              attrs = result.byte_at(match.byte_end(1)) == '>'.ord ? "" : match[3]

              # Use existing id or generate one
              existing_id = if !attrs.empty? && (id_match = attrs.match(ID_ATTR_REGEX))
                              id_match[1]
                            end

              # The TOC title keeps the escaped form — both consumers
              # (generate_toc_html and Crinja with autoescape off)
              # interpolate it into HTML verbatim; slugify/unescape happen
              # inside HeadingIds.assign.
              inner_html = match[4] if stack || !existing_id
              title = inner_html ? heading_text(inner_html, heading_labels) : ""
              id = HeadingIds.assign(title, existing_id, used_ids, id_counters)

              if stack
                level = result.byte_at(match.byte_begin(2)).to_i - '0'.ord
                permalink = "##{id}"

                # The id slugs the source text (stable anchors); the TOC title
                # shows what the heading shows, emoji included.
                toc_item = Models::TocHeader.new(
                  level: level,
                  id: id,
                  title: toc_title(inner_html || match[4], emoji, title),
                  permalink: permalink
                )

                # Build tree structure
                while stack.present? && stack.last.level >= level
                  stack.pop
                end

                if stack.empty?
                  roots << toc_item
                else
                  stack.last.children << toc_item
                end
                stack.push(toc_item)
              end

              next if existing_id == id
              # Even one generated ID makes the result larger than the
              # input. Leave room for common headings without doubling it.
              io = updated ||= String::Builder.new(result.bytesize + 128)
              # Copy through the opening tag name. Preserve its spelling
              # on the closing tag too, including mixed-case raw HTML.
              io.write(result.to_slice[copied...match.byte_end(1)])
              if existing_id
                # The author's ID can contain literal backreferences.
                io << attrs.sub(ID_ATTR_REGEX, %(id="#{id}"), backreferences: false)
              else
                io << attrs << %( id=") << id << '"'
              end
              io << '>' << (inner_html || match[4]) << "</"
              io.write(result.to_slice[match.byte_begin(1)...match.byte_end(1)])
              io << '>'
              copied = match.byte_end(0)
            end
            if updated
              updated.write(result.to_slice[copied..])
              result = updated.to_s
            end
          end

          {result, roots}
        end

        # A TOC entry's title: what the heading shows, emoji included. A
        # shortcode in the heading is still its placeholder comment here (its
        # output replaces it after rendering), which tag stripping would drop
        # — `## API {{ badge(text="beta") }}` listed as "API" — so the
        # placeholder is kept for the render pass to fill in
        # (`Builder#resolve_toc_shortcodes`).
        private def toc_title(inner_html : String, emoji : Bool, title : String) : String
          html = emoji ? apply_emoji(inner_html) : inner_html
          unless Utils::ByteScan.includes?(html, "<!--HWARO-SHORTCODE-PLACEHOLDER-")
            return html.same?(inner_html) ? title : heading_text(html)
          end
          placeholders = [] of String
          masked = html.gsub(InlineMarkdown::SHORTCODE_PLACEHOLDER_RE) do |placeholder|
            placeholders << placeholder
            "\0#{placeholders.size - 1}\0"
          end
          heading_text(masked).gsub(/\0(\d+)\0/) { placeholders[$1.to_i] }
        end

        # Plain text of a heading's inner HTML (tags stripped). Quote-aware:
        # a `>` inside a quoted attribute value must not end the tag, or the
        # value's tail leaks into the title.
        def heading_text(inner_html : String, shortcode_labels : Hash(String, String)? = nil) : String
          return inner_html.strip if !inner_html.to_slice.index('<'.ord.to_u8) && inner_html.valid_encoding?
          if shortcode_labels && Utils::ByteScan.includes?(inner_html, "<!--HWARO-SHORTCODE-PLACEHOLDER-")
            # Glossary output is restored after Markdown. Use the escaped
            # label for the slug without including the hidden definition.
            inner_html = inner_html.gsub(InlineMarkdown::SHORTCODE_PLACEHOLDER_RE) do |placeholder|
              shortcode_labels[placeholder]? || placeholder
            end
          end
          String.build(inner_html.bytesize) do |io|
            in_tag = false
            quote = nil.as(Char?)
            inner_html.each_char do |c|
              if in_tag
                if quote
                  quote = nil if c == quote
                elsif c == '"' || c == '\''
                  quote = c
                elsif c == '>'
                  in_tag = false
                end
              elsif c == '<'
                in_tag = true
              else
                io << c
              end
            end
          end.strip
        end

        # Apply emoji shortcode conversion to HTML text, skipping code, raw-text,
        # math and mermaid elements (see EMOJI_SKIP_RE).
        #
        # Scans by BYTE offset rather than char index. The tag/fence markers
        # ('<', '>', '<code', '<pre', '</code>', '</pre>') and the ':' shortcode
        # delimiters are all ASCII, so byte offsets land exactly on the same
        # boundaries even for UTF-8 text. Char-indexed scanning (`html[pos]`,
        # `html.index(_, pos)`) is O(n) per access on any string containing a
        # multibyte codepoint, which turned this loop into O(n^2) — a single
        # accented/CJK character on a long page caused a ~1500x slowdown.
        EMOJI_SKIP_RE = /<(?:(code|pre|script|style|textarea)\b|(span|div)\b[^>]*\bclass="(?:math|mermaid)\b)/

        private def apply_emoji(html : String) : String
          return html unless html.includes?(":")

          result = String::Builder.new(html.bytesize)
          bytes = html.to_slice
          len = bytes.size
          pos = 0
          lt = '<'.ord.to_u8
          # Close tags already found missing from some offset on: they are
          # missing from every later one too, so each unclosed opener does
          # not rescan to the end of the page.
          unclosed = Set(String).new
          # PCRE2 validates the whole subject on every call unless told not
          # to: once per '<' that made the pass quadratic in the tag count.
          skip_opts = Regex::MatchOptions::ANCHORED
          skip_opts |= Regex::MatchOptions::NO_UTF_CHECK if html.valid_encoding?

          while pos < len
            # Copy code, raw-text elements (script/style/textarea), math
            # spans and mermaid blocks verbatim: `a:link:hover` in CSS or
            # `$f:x:y$` must not become `a🔗hover` / `f❌y`.
            if bytes[pos] == lt && pos + 1 < len
              if m = EMOJI_SKIP_RE.match_at_byte_index(html, pos, skip_opts)
                close_tag = "</#{m[1]? || m[2]}>"
                # Assigned on every pass: a `while` keeps a local's value
                # across iterations, so a skipped assignment would reuse the
                # previous element's (now behind `pos`) close offset.
                end_pos = unclosed.includes?(close_tag) ? nil : html.byte_index(close_tag, pos)
                unclosed << close_tag unless end_pos
                if end_pos
                  block_end = end_pos + close_tag.bytesize
                  result.write(bytes[pos, block_end - pos])
                  pos = block_end
                  next
                end
              end
            end

            if bytes[pos] == lt
              # Inside a tag, don't transform
              # A `>` inside a quoted attribute is not the tag's end. Keep
              # the old first-`>` behavior for comments/declarations and
              # stray `<` text; only ordinary tags have HTML attributes.
              tag_end = if pos + 1 < len && (bytes[pos + 1].unsafe_chr.ascii_letter? ||
                           (bytes[pos + 1] == '/'.ord.to_u8 && pos + 2 < len && bytes[pos + 2].unsafe_chr.ascii_letter?))
                          emoji_tag_end(bytes, pos, len) || html.byte_index('>', pos)
                        else
                          html.byte_index('>', pos)
                        end
              if tag_end
                result.write(bytes[pos, tag_end - pos + 1])
                pos = tag_end + 1
              else
                result.write_byte(bytes[pos])
                pos += 1
              end
            else
              # Text content — apply emoji conversion. Boundaries sit on ASCII
              # '<' marks, so byte_slice never splits a multibyte codepoint.
              next_tag = html.byte_index('<', pos + 1)
              chunk_end = next_tag || len
              result << Emoji.emojize(html.byte_slice(pos, chunk_end - pos))
              pos = chunk_end
            end
          end

          result.to_s
        end

        private def emoji_tag_end(bytes : Bytes, start : Int32, len : Int32) : Int32?
          i = start + 1
          quote = 0_u8
          awaiting_value = false
          unquoted_value = false
          while i < len
            byte = bytes[i]
            if quote != 0_u8
              quote = 0_u8 if byte == quote
            elsif unquoted_value
              return i if byte == '>'.ord
              unquoted_value = false if byte.unsafe_chr.ascii_whitespace?
            elsif awaiting_value
              if byte == '>'.ord
                return i
              elsif byte.unsafe_chr.ascii_whitespace?
                # Whitespace between `=` and a quoted value is allowed.
              elsif byte == '"'.ord || byte == '\''.ord
                quote = byte
                awaiting_value = false
              else
                unquoted_value = true
                awaiting_value = false
              end
            elsif byte == '>'.ord
              return i
            elsif byte == '='.ord
              awaiting_value = true
            end
            i += 1
          end
          nil
        end
      end
    end
  end
end
