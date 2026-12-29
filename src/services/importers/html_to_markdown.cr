require "html"
require "xml"
require "../../utils/logger"
require "../../content/processors/inline_markdown"

module Hwaro
  module Services
    module Importers
      # Lightweight HTML-to-Markdown converter.
      # Handles common HTML elements produced by WordPress and other CMS exports.
      module HtmlToMarkdown
        # Above this size the regex pipeline's lazy quantifiers (e.g. the anchor
        # body `(.*?)</a>`) degrade to O(n^2) on adversarial markup (many
        # unclosed tags). Imported exports are untrusted, so fall back to a
        # cheap linear tag-strip rather than spend minutes of CPU on a single
        # crafted item. The threshold is far above any real blog post.
        MAX_REGEX_HTML_BYTES = 4 * 1024 * 1024

        # Longest anchor TEXT the link conversion will match. Bounding the lazy
        # body is what actually makes an unclosed-anchor document linear — see
        # the anchor pass below. Far above any real inline link.
        #
        # The bound is needed exactly where a pass's tail carries MORE THAN
        # ONE closing literal (the anchor pass: `["'][^>]*>` then `</a>`;
        # the pre+code pass: `</code>` then `</pre>`). A failed attempt then
        # rescans between the literals from every opening tag — measured
        # O(n^2), minutes of CPU inside the 4 MB cap. Passes whose tail is a
        # SINGLE closing literal (`(.*?)</p>` and friends) are deliberately
        # left open: PCRE2 satisfies those in linear time (the required-
        # literal scan is memoized across bump-along attempts), and bounding
        # them defeats that optimization — measured ~200x SLOWER on
        # unclosed-tag spam with a `{0,n}?` body than with `(.*?)`.
        MAX_INLINE_BODY_CHARS = 4096

        # Innermost-list matcher (see the list pass below). The body is
        # consumed in CHUNKS — possessive runs of non-`<` plus single `<`
        # guarded against opening a nested list — rather than the previous
        # per-character `(?:(?!<[uo]l[^>]*>).)*?`: PCRE2's JIT pushes a
        # backtrack frame per lazy iteration onto a fixed-size JIT stack,
        # and per-character iteration crashed the whole conversion with
        # "JIT stack limit reached" on list bodies only a few thousand
        # characters long. Chunking makes the frame count scale with the
        # number of tags instead of characters; the language matched is
        # identical (only `<` could ever start a nested-list open, and a
        # match can only ever end before the `<` of the closing tag, which
        # is always a chunk boundary). A `{0,n}` bound is no alternative —
        # PCRE2 unrolls bounded GROUP repeats and the pattern blows the
        # compile-size limit. A tag-spam body can still overflow the JIT
        # stack, which raises Regex::Error — `convert` catches that and
        # falls back to the linear tag strip.
        INNERMOST_LIST_RE = /<(ul|ol)([^>]*)>((?:[^<]++|<(?![uo]l[^>]*>))*?)<\/\1>/mi

        # Maximum innermost-list conversion passes (one per nesting level).
        # Real content nests a handful of levels; a crafted thousand-deep
        # nest costs a full-document gsub per level, so cap it — deeper
        # levels fall through to `strip_tags`, which keeps their text.
        MAX_LIST_PASSES = 64

        # Cheap short-circuit for the anchor pass: a document with no closing
        # anchor tag has no link to convert.
        ANCHOR_CLOSE_RE = /<\/a>/i
        ANCHOR_RE       = Regex.new(
          "<a[^>]*\\bhref=[\"']([^\"']+)[\"'][^>]*>(.{0,#{MAX_INLINE_BODY_CHARS}}?)</a>",
          Regex::Options::IGNORE_CASE | Regex::Options::MULTILINE
        )

        def self.convert(html : String) : String
          return "" if html.empty?

          if html.bytesize > MAX_REGEX_HTML_BYTES
            Logger.warn "HTML content is very large (#{html.bytesize} bytes); converting as plain text to avoid excessive processing time."
            return strip_to_text(html)
          end

          convert_via_regexes(html)
        rescue Regex::Error
          # Belt and suspenders: pathological markup can still error inside
          # PCRE2 (e.g. "JIT stack limit reached") despite the bounded
          # passes. Fall back to the same linear tag strip as the size cap
          # rather than dropping the whole item.
          Logger.warn "HTML content is too complex to convert; converting as plain text."
          strip_to_text(html)
        end

        # The plain-text fallback shared by the size cap and the
        # Regex::Error rescue in `convert`: linear tag strip, no Markdown.
        private def self.strip_to_text(html : String) : String
          escape_typed_markup(html.gsub(/<[^>]*>/, " ").gsub(/[ \t]+/, " ").strip)
        end

        # Text that Markdown would read as an HTML tag, or as a link or link
        # or footnote definition: `[click](javascript:…)` in a post is what its
        # author typed, not a link. Nor is `{{ include_code("config.toml") }}` a
        # call of this site's shortcode.
        private def self.escape_typed_markup(text : String) : String
          text
            .gsub(/<(?=[A-Za-z\/!?])/, "&lt;")
            .gsub(/(?<!\\)((?:\\\\)*)\](?=[(\[:])/) { "#{$1}\\]" }
            .gsub(/\[(?=\^[^\[\]\\\0]++\\?\]:)/, "\\[")
            .gsub(/\{(?=[{%#])/, "&#123;")
        end

        # Keep the pass order for nested markup, but compile these fixed
        # patterns once instead of rebuilding them for every WordPress item.
        private HEADINGS = (1..6).map { |level| {"#" * level, /<h#{level}[^>]*>(.*?)<\/h#{level}>/mi} }
        private EMBEDS   = {"iframe", "video", "audio"}.map { |tag| {tag, /<#{tag}\b([^>]*)>(.*?)<\/#{tag}\s*>/mi} }

        private def self.convert_via_regexes(html : String) : String
          # NUL marks what the passes below write (see `code_placeholder` and
          # CONTAINER_PREFIX_RE), so none may come from the post.
          result = html.delete('\0').tr("\f\v", " ")

          # Normalize line endings
          result = result.gsub("\r\n", "\n")

          # Script and style elements are not content: drop them with their
          # bodies. `strip_tags` alone kept the CSS/JS text, and a literal `<`
          # inside a script made its tag regex swallow the real text after it.
          # One pass per tag, so each has a single closing literal (linear).
          result = result.gsub(/<script\b[^>]*>.*?<\/script\s*>/mi, "")
          result = result.gsub(/<style\b[^>]*>.*?<\/style\s*>/mi, "")

          # Finished code and embeds, behind placeholders until the very end:
          # every pass below (lists, <p>, <a>, strip_tags, the final entity
          # decode) would otherwise run INSIDE the code sample, converting or
          # stripping the HTML it demonstrates and double-decoding entities.
          code_stash = [] of String
          # Index of each stashed `<pre>` => its language and code. How it is
          # written depends on the line it lands in (see `restore_code`).
          fences = {} of Int32 => {String?, String}
          # Likewise, index of each stashed `<code>` => its text.
          spans = {} of Int32 => String

          # Prose is escaped while tags still delimit it, so the Markdown the
          # passes below generate is never touched. Code is taken out by the
          # same scan: where two passes disagreed on where a `<pre>` ends,
          # escaped text became live markup and code became prose.
          result = escape_prose(result) do |name, attrs, body|
            if name == "pre"
              # The language and code of `<pre><code>…</code></pre>`.
              code_attrs = body[/\A\s*+<code\b([^>]*+)>/i, 1]?
              body = body.sub(/\A\s*+<code\b[^>]*+>/i, "").sub(/<\/code\s*+>\s*\z/i, "") if code_attrs
              code = decode_html_entities(body).strip
              # Without a trace, so the text on both sides is escaped as one.
              next "" if code.empty?
              fences[code_stash.size] = {code_attrs.try { |a| code_language(a) } || code_language(attrs), code}
            else
              # Decoded exactly once, and never escaped: Markdown shows
              # `&lt;` inside a code span verbatim.
              code = decode_html_entities(strip_tags(body))
              next "" if code.empty?
              spans[code_stash.size] = code
            end
            code_stash << ""
            code_placeholder(code_stash.size - 1)
          end

          # Convert block elements first (order matters).
          #
          # Lazy-body policy: a pass whose tail is a single closing literal
          # keeps an open `(.*?)` body — linear under PCRE2, and bounding it
          # is a measured ~200x regression. A pass with a multi-literal tail
          # is bounded. See the MAX_INLINE_BODY_CHARS comment.

          # Headings
          HEADINGS.each do |prefix, pattern|
            result = result.gsub(pattern) { "\0#{prefix} #{$1.strip}\n\n" }
          end

          # Embeds (YouTube iframes, <video>, <audio>) have no Markdown form
          # and were stripped without a trace. Hwaro passes raw HTML through,
          # so keep them — but rebuilt from the validated `src` alone, never
          # the original attributes, so an untrusted export cannot smuggle
          # event handlers or a `javascript:` source into the page.
          EMBEDS.each do |tag, pattern|
            result = result.gsub(pattern) do
              embed = rebuild_embed(tag, $1, $2)
              next "" unless embed
              code_stash << embed
              code_placeholder(code_stash.size - 1)
            end
          end

          # WordPress's "Read more" tag (`<!--more-->`, optionally with custom
          # link text) is the post's excerpt separator. hwaro reads the same
          # marker as `<!-- more -->`, so keep it instead of letting
          # `strip_tags` delete it with every other comment. Only that tag:
          # an author's `<!-- more of the same -->` is just a comment.
          result = result.gsub(MORE_TAG_RE, MORE_PLACEHOLDER)

          # `[caption]` shortcode (classic-editor images): unwrap it, putting
          # the caption text in its own paragraph under the image. Left as
          # is, the shortcode rendered as literal `[caption id=…]` text.
          # Pre-3.4 exports carry the text in a `caption="…"` attribute instead.
          # Its attributes hold no tag: from inside one, `[caption` would eat
          # the start and leave the rest as text.
          result = result.gsub(/\[caption\b([^\]<>]*+)\](.*?)\[\/caption\]/mi) do
            attrs = $1
            inner = $2.strip
            if m = inner.match(/\A((?:<a\b[^>]*>\s*)?<img\b[^>]*>(?:\s*<\/a>)?)\s*(.*)\z/mi)
              caption = m[2].strip
              caption = attrs.match(/\bcaption=["']([^"']*)["']/i).try(&.[1].strip) || "" if caption.empty?
              caption.empty? ? "#{m[1]}\n\n" : "#{m[1]}\n\n#{caption}\n\n"
            else
              "#{inner}\n\n"
            end
          end

          # Blockquotes. Paragraph boundaries inside the quote (and a
          # Gutenberg `<cite>`) become quoted blank lines — deleting the
          # `<p>` tags outright glued every paragraph into one run-on line.
          result = result.gsub(/<blockquote[^>]*>(.*?)<\/blockquote>/mi) do
            # An excerpt marker can't split a quote (nor, below, a list
            # item or a table cell) without breaking it apart; drop it there.
            inner = $1.strip
              .gsub(MORE_PLACEHOLDER, "")
              .gsub(/<\/p\s*>/i, "\n\n")
              .gsub(/<p\b[^>]*>/i, "")
              .gsub(/<cite\b[^>]*>/i, "\n\n")
              .strip
              .gsub(/\n[ \t]*(?:\n[ \t]*)+/, "\n\n")
            lines = inner.split("\n").map { |l| l.strip.empty? ? "\0>" : "\0> #{l.strip}" }
            lines.join("\n") + "\n\n"
          end

          # Lists — innermost first, so a nested <ul> inside an <li> is
          # converted before its parent. The old single outer pass stopped at
          # the INNER </ul>, garbling nested lists and dropping trailing items.
          # A converted list opens with a newline and each item's continuation
          # lines are indented: by the time an OUTER list is converted, the
          # inner one is already Markdown sitting inside the parent `<li>`,
          # so without those two things `<li>b<ul><li>b1</li></ul></li>`
          # collapsed to the single line `- b- b1` (and `2. second1. s1` for
          # ordered lists), which renders as literal text.
          innermost_list = INNERMOST_LIST_RE
          passes = 0
          while (passes += 1) <= MAX_LIST_PASSES && result.matches?(innermost_list)
            result = result.gsub(innermost_list) do
              kind, list_attrs, list_body = $1.downcase, $2, $3
              # `<ol start="3">` continues an earlier list; numbering it from
              # 1 changed what the reader sees. CommonMark takes the first
              # item's number as the start (at most 9 digits, never negative).
              start = attr_value(list_attrs, "start").try(&.strip.to_i?).try(&.clamp(0, 999_999_999)) || 1
              # Split on the opening tags instead of pairing them with `</li>`:
              # the end tag is optional in HTML, and a list written without it
              # matched no item at all and vanished from the page.
              items = list_body.split(/<li\b[^>]*>/i).skip(1).map(&.sub(/<\/li\s*>.*\z/mi, ""))
              first_empty = false
              lines = items.map_with_index do |body, i|
                marker = kind == "ol" ? "#{start + i}. " : "- "
                # Inline markup first: a bare `strip_tags` here ran before
                # the document-wide inline passes, so every link, image and
                # emphasis inside a list item was flattened to plain text.
                item = strip_tags(convert_inline(line_breaks(body, "  \n", "\n\n"))).gsub(MORE_PLACEHOLDER, "").strip
                first_empty = true if i.zero? && item.empty?
                "\0#{marker}#{indent_continuation(item, marker.size)}"
              end
              # Only a list that starts at 1 and with text can follow a line
              # of a paragraph.
              blank = (kind == "ol" && start != 1) || first_empty
              "#{"\n" if blank}\n#{lines.join("\n")}\n\n"
            end
          end

          # Tables — convert <table> into Markdown pipe-tables. Uses the
          # first row as the header (typical for WXR exports, which wrap
          # headers in <thead><tr><th>). If no <th> is present the first
          # row is still promoted to a header so the table is legal
          # Markdown. Nested tables fall through strip_tags (the inner
          # table text is flattened) — WP blog posts rarely nest tables.
          result = result.gsub(/<table[^>]*>(.*?)<\/table>/mi) do
            inner = $1
            rows = inner.scan(/<tr[^>]*>(.*?)<\/tr>/mi).map do |m|
              m[1].scan(/<(?:th|td)[^>]*>(.*?)<\/(?:th|td)>/mi).map do |cell|
                # Same as list items: convert inline markup before stripping.
                strip_tags(convert_inline(line_breaks(cell[1], " ", " "))).gsub(MORE_PLACEHOLDER, "").strip.gsub(/\s+/, " ").gsub("|", "\\|")
              end
            end
            rows.reject!(&.empty?)
            if rows.empty?
              ""
            else
              width = rows.max_of(&.size)
              header = rows.shift
              header += [""] * (width - header.size)
              lines = [] of String
              lines << "\0| #{header.join(" | ")} |"
              lines << "| #{(["---"] * width).join(" | ")} |"
              # A short row is legal Markdown; padding many of them to one
              # very wide row multiplies the output.
              pad = rows.sum(0_i64) { |row| (width - row.size).to_i64 } <= 10_000
              rows.each do |row|
                row += [""] * (width - row.size) if pad
                lines << "\0| #{row.join(" | ")} |"
              end
              lines.join("\n") + "\n\n"
            end
          end

          # Horizontal rules (attribute-bearing and uppercase forms included —
          # Gutenberg emits `<hr class="wp-block-separator …"/>`)
          result = result.gsub(/<hr\b[^>]*>/i, "\n---\n\n")

          # Paragraphs
          result = result.gsub(/<p[^>]*>(.*?)<\/p>/mi) { "#{escape_block_start($1.strip)}\n\n" }

          # Line breaks
          result = result.gsub(/<br\b[^>]*>/i, "  \n")

          # Inline elements
          result = convert_inline(result)

          # Strip remaining HTML tags
          result = strip_tags(result)

          # Decode HTML entities
          result = decode_prose_entities(result)

          # Restore stashed code (already entity-decoded exactly once) and
          # the excerpt marker.
          result = restore_code(result, code_stash, fences, spans) unless code_stash.empty?
          result = result.gsub(MORE_PLACEHOLDER, "\n\n<!-- more -->\n\n").delete('\0')

          # Clean up whitespace
          result = result.gsub(/\n{3,}/, "\n\n") # Max 2 consecutive newlines
          result.strip
        end

        # The inline passes (images, links, emphasis, strikethrough). Run on
        # the whole document and, before their own `strip_tags`, on list
        # items and table cells.
        private def self.convert_inline(html : String) : String
          result = html

          # Images (before links to avoid nested match issues).
          # Drop the URL (keep the alt text) when the scheme is unsafe so an
          # untrusted export can't smuggle a live `javascript:`/`data:` src
          # into content — the importer stays safe regardless of the markdown
          # renderer's `safe` flag.
          # Attributes are read by `attr_value`, which closes a value on its
          # own opening quote: `["']…["']` cut `alt="Bob's dog"` at the
          # apostrophe. A lazy-load `data-src` (which the old `\bsrc=` also
          # matched) stands in for a missing `src`.
          # Stash the image markdown across the link pass. A linked image is
          # `[![](src)](href)`, and escaping every `](` in that body would
          # break the image. The stash is restored before emphasis, so an
          # alt is still visible to those passes. Author-typed `](` is not
          # an `<img>` and is still escaped.
          media = [] of String
          result = result.gsub(/<img\b[^>]*>/i) do |tag|
            src = attr_value(tag, "src").presence || attr_value(tag, "data-src")
            piece = src.nil? || src.empty? ? tag : safe_media(src, attr_value(tag, "alt") || "", image: true)
            media << piece
            media_placeholder(media.size - 1)
          end

          # Links — likewise drop a dangerous href but keep the link text.
          #
          # The body is BOUNDED (`{0,MAX_INLINE_BODY_CHARS}?`) rather than an
          # open `(.*?)`. An open lazy body rescans every remaining character
          # from each `<a href=…>` that never closes, so a document of n
          # unclosed anchors costs O(n^2): measured 1.4 s for 20k anchors and
          # 6.0 s for 40k, while the same count of CLOSED anchors — a 1.4x
          # LARGER document — takes 0.07 s. `MAX_REGEX_HTML_BYTES` did not
          # bound that as its comment claims: ~175k unclosed anchors still fit
          # under the 4 MB cap, i.e. minutes of CPU inside one import of an
          # untrusted WXR export. With the bound, each anchor start costs a
          # fixed scan instead of a scan to end-of-document.
          #
          # The `</a>` probe stays as a cheap short-circuit for the common
          # no-anchor document, but it is an optimization, not the guard: a
          # single `</a>` anywhere re-enables the pass, which is why the bound
          # has to carry the cost argument. It is case-insensitive because the
          # conversion is: `</A>` closes a real anchor.
          #
          # Trade-off: an anchor whose text runs longer than the bound is left
          # as HTML and its text is kept by `strip_tags` below — the link
          # markup is lost, no content is. Real inline anchors are orders of
          # magnitude shorter.
          if result.matches?(ANCHOR_CLOSE_RE)
            result = result.gsub(ANCHOR_RE) { safe_media($1, $2, image: false) }
          end
          result = restore_media(result, media) unless media.empty?

          # Bold
          result = result.gsub(/<(?:strong|b)>(.*?)<\/(?:strong|b)>/mi) { emphasize($1, "**") }

          # Italic
          result = result.gsub(/<(?:em|i)>(.*?)<\/(?:em|i)>/mi) { emphasize($1, "*") }

          # Strikethrough
          result = result.gsub(/<(?:del|s|strike)>(.*?)<\/(?:del|s|strike)>/mi) { emphasize($1, "~~") }

          result
        end

        # Wrap `inner` in an emphasis delimiter, moving its edge whitespace
        # outside: WordPress's visual editor routinely leaves the space
        # inside the tag (`<strong>bold </strong>text`), and `**bold **text`
        # is not emphasis in Markdown — the asterisks render literally.
        # A no-break space (`&nbsp;`, `&#160;`, U+00A0) counts as edge
        # whitespace too — the editor inserts it just as often.
        private def self.emphasize(inner : String, delim : String) : String
          lead = inner[EDGE_SPACE_LEAD_RE]? || ""
          rest = inner[lead.size..]
          trail = rest[EDGE_SPACE_TRAIL_RE]? || ""
          core = rest[0, rest.size - trail.size]
          return inner if core.empty?
          "#{lead}#{delim}#{core}#{delim}#{trail}"
        end

        EDGE_SPACE          = "(?:\\s|\\x{A0}|&nbsp;|&#0*160;|&#x0*a0;)"
        EDGE_SPACE_LEAD_RE  = Regex.new("\\A#{EDGE_SPACE}+", Regex::Options::IGNORE_CASE)
        EDGE_SPACE_TRAIL_RE = Regex.new("#{EDGE_SPACE}+\\z", Regex::Options::IGNORE_CASE)

        # `<tag src="…">` for an embed, from its safe `src` (its own attribute,
        # or a nested `<source>`), or nil when it has none or an unsafe one.
        private def self.rebuild_embed(tag : String, attrs : String, inner : String) : String?
          src = attr_value(attrs, "src") || inner[/<source\b[^>]*>/i]?.try { |source| attr_value(source, "src") }
          return unless src
          # A line break would end the HTML block, and what follows it in the
          # attribute be Markdown.
          src = decode_html_entities(src).strip.gsub { |char| breaks_destination?(char) ? percent_encoded(char) : char }
          return unless Hwaro::Content::Processors::InlineMarkdown.safe_url?(src)
          extra = tag == "iframe" ? " allowfullscreen" : " controls"
          dims = ["width", "height"].compact_map do |name|
            value = attr_value(attrs, name)
            %( #{name}="#{value}") if value && value.matches?(/\A\d+%?\z/)
          end.join
          %(<#{tag} src="#{HTML.escape(src).gsub('{', "%7B")}"#{dims}#{extra}></#{tag}>)
        end

        # Backslash-escape the characters Markdown reads as inline markup in
        # the prose of `html`: text outside tags and outside `<pre>`/`<code>`
        # elements (which become code, where a backslash is literal). A post
        # saying `2*3*4 = 24` imported as `2<em>3</em>4`. `_` is escaped only
        # where it could delimit emphasis, so `snake_case` stays readable.
        #
        # What is inside a tag stays as it is, so only a complete tag is one:
        # a later pass finds the `<code>` in `<y \<code>`, and the backslash
        # would escape its backtick. Comments go, as they show nothing.
        #
        # A byte scan rather than a regex: every search starts where the last
        # ended, and a closer once found missing is never searched for again,
        # so unclosed-tag spam stays linear.
        #
        # Yields the name, attributes and text of each `<pre>` and `<code>`
        # element, and writes the block's answer in its place.
        private def self.escape_prose(html : String, & : String, String, String -> String) : String
          lower = html.downcase(Unicode::CaseOptions::ASCII)
          missing = Set(String).new
          ends = {} of String => {Int32, Int32}
          next_pre = -1
          next_pre_end = nil.as(Int32?)
          String.build(html.bytesize) do |io|
            pos = 0
            gt = -1.as(Int32?)
            while pos < html.bytesize
              lt = lower.byte_index('<'.ord.to_u8, pos)
              gt = lower.byte_index('>'.ord.to_u8, lt) if lt && gt && gt < lt
              unless lt && gt
                escape_prose_text(html.byte_slice(pos), io)
                break
              end
              escape_prose_text(html.byte_slice(pos, lt - pos), io)
              if !missing.includes?("-->") && lower.byte_slice(lt, 4) == "<!--"
                if close = lower.byte_index("-->", lt + 2)
                  pos = close + 3
                  io << "<!--more-->" if html.byte_slice(lt, pos - lt).matches?(MORE_COMMENT_RE)
                  next
                end
                missing << "-->"
              end
              pos = gt + 1
              if (inner = lower.byte_index('<'.ord.to_u8, lt + 1)) && inner < gt
                unless quoted = quoted_tag(html, lt)
                  io << "&lt;"
                  pos = lt + 1
                  next
                end
                tag = "<#{quoted[1...-1].gsub('<', "&lt;").gsub('>', "&gt;")}>"
                pos = lt + quoted.bytesize
              else
                tag = html.byte_slice(lt, pos - lt)
              end
              name = {"pre", "code"}.find do |word|
                lower.byte_slice(lt + 1, word.bytesize) == word &&
                  !lower.byte_at?(lt + 1 + word.bytesize).try(&.unsafe_chr.ascii_alphanumeric?)
              end
              if name && !missing.includes?(name)
                close = ends[name]?
                close = end_tag(lower, name, pos) if close.nil? || close[0] < pos
                if close
                  ends[name] = close
                  # A `<pre>` that opens before that end is another block, so
                  # this element was never closed, unless it is a `<code>`
                  # around that block.
                  if next_pre < pos
                    next_pre = start_tag(lower, "pre", pos) || Int32::MAX
                    # A later opener can share the same closer, including
                    # the end-of-input sentinel. Search again only once we
                    # have passed that closer.
                    next_pre_end = nil if next_pre_end && next_pre_end < next_pre
                  end
                  if next_pre < close[0]
                    next_pre_end ||= end_tag(lower, "pre", next_pre).try(&.[0]) || Int32::MAX if name == "code"
                    if name == "pre" || next_pre_end.try(&.> close[0])
                      io << tag
                      next
                    end
                  end
                  io << yield(name, tag[(1 + name.size)...-1], html.byte_slice(pos, close[0] - pos))
                  pos = close[1]
                  next
                end
                missing << name
              end
              io << tag
            end
          end
        end

        # Where the next `<name …>` starts.
        private def self.start_tag(lower : String, name : String, pos : Int32) : Int32?
          while start = lower.byte_index("<#{name}", pos)
            pos = start + 1 + name.bytesize
            return start if lower.byte_at?(pos).nil? || lower.byte_at(pos).unsafe_chr.in?(' ', '\t', '\n', '\r', '/', '>')
          end
        end

        # Where the next `</name …>` starts and ends.
        private def self.end_tag(lower : String, name : String, pos : Int32) : {Int32, Int32}?
          while start = lower.byte_index("</#{name}", pos)
            pos = start + 2 + name.bytesize
            next if lower.byte_at?(pos).try { |byte| !byte.unsafe_chr.in?(' ', '\t', '\n', '\r', '/', '>') }
            stop = lower.byte_index('>'.ord.to_u8, pos)
            return stop && {start, stop + 1}
          end
        end

        # The tag at `start` when each `<` in it is in a quoted value. Not read
        # past MAX_TAG_BYTES: one after another, unclosed ones would each go on
        # to the end of the text.
        private def self.quoted_tag(html : String, start : Int32) : String?
          stop = Math.min(start + MAX_TAG_BYTES, html.bytesize)
          while stop < html.bytesize && (html.byte_at(stop) & 0xC0) == 0x80
            stop -= 1
          end
          html.byte_slice(start, stop - start)[QUOTED_TAG_RE]?
        end

        MAX_TAG_BYTES = 8192
        QUOTED_TAG_RE = /\A<\/?[a-z](?:=\s*+(?:"[^"]*+"|'[^']*+')|[^<>])*+>/i

        private def self.escape_prose_text(text : String, io : IO) : Nil
          escaped = String.build(text.bytesize) { |buffer| escape_inline_markup(text.gsub(ENCODED_MARKUP_RE) { ($1?.try(&.to_i) || $2.to_i(16)).chr.to_s.tr("\v\f\r", " ") }, buffer) }
          # Indentation means nothing in HTML and "code block" in Markdown.
          # Without it, a line can open a block of its own.
          io << escaped.gsub(/\n[ \t]++([^\n]*+)/) { "\n#{escape_block_start($1)}" }
        end

        private def self.escape_inline_markup(text : String, io : IO) : Nil
          prev = '\0'
          reader = Char::Reader.new(text)
          while reader.has_next?
            char = reader.current_char
            nxt = reader.peek_next_char
            case char
            when '*', '`'
              io << '\\'
            when '\\'
              # Before punctuation it would escape it, at the end of a line it
              # is a line break, and at the end of the text it would escape the
              # markup generated next.
              io << '\\' if nxt.in?('\0', '\n') || (nxt.ord.in?(33..126) && !nxt.ascii_alphanumeric?)
            when '_'
              io << '\\' unless prev.alphanumeric? && nxt.alphanumeric?
            when '~'
              # Two strike text through and three open a code block. At either
              # end of the text, more may follow on the other side of a tag.
              io << '\\' if {'~', '\0'}.any?(&.in?(prev, nxt))
            end
            io << char
            prev = char
            reader.next_char
          end
        end

        # `*`, `\`, `_`, `` ` ``, `~` and white space spelled as entities.
        ENCODED_MARKUP_RE = /&#(?:0*+(9|1[0-3]|32|42|92|95|96|126)|[xX]0*+([9a-dA-D]|20|2[aA]|5[cCfF]|60|7[eE]));/

        # A paragraph or line opening with what Markdown reads as a block marker
        # (`- `, `+ `, `# `, `>`, `2024. `, `---`, `===`) is escaped so it stays
        # text instead of turning into a list, heading or quote.
        private def self.escape_block_start(text : String) : String
          text
            .sub(/\A(>|(?:[-+]|\#{1,6})(?=[ \t]|\z)|(?:-++|=++)(?=[ \t]*+(?:\n|\z)))/) { "\\#{$1}" }
            .sub(/\A&gt;/) { "\\>" }
            .sub(/\A(\d{1,9})([.)])(?=[ \t]|\z)/) { "#{$1}\\#{$2}" }
        end

        # The fence info string for a code block: the `language-ruby` /
        # `lang-ruby` class highlighters (Prism, highlight.js, Gutenberg
        # code-block plugins) put on `<code>` or `<pre>`. Dropping it left
        # every imported sample unhighlighted.
        private def self.code_language(attrs : String) : String?
          attr_value(attrs, "class").try(&.[/(?<![\w-])lang(?:uage)?-([\w+#.-]+)/i, 1]?)
        end

        # The quote and list markers this converter opened a line with, and
        # the indent of a line that continues an item. Each has a NUL in
        # front, like a heading's `#` and a table row's `|`: a `2. ` the
        # author typed is text, and a sample does not belong to it.
        CONTAINER_PREFIX_RE = /\A(?:\0(?:> ?|- |\d{1,9}\. | +))*+/

        # Puts the stashed code back. A fence has to start its line and repeat
        # the quote or list prefix on every line, or it does not hold the
        # sample: `Example:<pre>&lt;img onerror=…&gt;</pre>` became a live tag.
        # A table row or heading is one line, so there it is a code span.
        # Spans without anything between them become one: the backticks of
        # `` `a``b` `` would pair up differently.
        private def self.restore_code(text : String, stash : Array(String), fences : Hash(Int32, {String?, String}), spans : Hash(Int32, String)) : String
          String.build(text.bytesize) do |io|
            text.each_line(chomp: false) do |line|
              unless line.includes?("\0hwaro-code-")
                io << line
                next
              end
              lead = line[CONTAINER_PREFIX_RE]
              pad = lead.gsub(/[^ >\0]/, ' ')
              table = line.byte_slice(lead.bytesize).starts_with?("\0|")
              one_line = table || line.byte_slice(lead.bytesize).starts_with?("\0#")
              io << lead
              pos = lead.bytesize
              fresh = true # only the prefix is on the output line
              span = ""    # code of the span being collected
              line.scan(CODE_PLACEHOLDER_RE) do |m|
                before = line.byte_slice(pos, m.byte_begin - pos)
                pos = m.byte_end
                index = m[1].to_i
                fence = fences[index]?
                code = spans[index]? || (fence[1] if fence && one_line)
                unless code && before.empty?
                  write_span(io, span, table)
                  span = ""
                end
                if code
                  io << before
                  span += code
                  fresh = false
                  next
                end
                unless fence
                  io << before << stash[index]
                  fresh = false
                  next if one_line
                  io << '\n' << blank_line(pad) << '\n' << pad
                  pos += line.byte_slice(pos)[/\A +/]?.try(&.size) || 0
                  fresh = !pad.empty?
                  next
                end
                io << before.rstrip << '\n' << pad unless fresh && before.blank?
                write_fence(io, *fence, pad)
                if line.byte_slice(pos).blank?
                  io << '\n' if pad.empty?
                  pos = line.bytesize
                else
                  io << blank_line(pad) << '\n' << pad
                end
                fresh = true
              end
              write_span(io, span, table)
              io << line.byte_slice(pos)
            end
          end
        end

        private def self.write_span(io : IO, code : String, table : Bool) : Nil
          return if code.empty?
          span = code_span(code)
          io << (table ? span.gsub("|", "\\|") : span)
        end

        # A fence one backtick longer than any run inside the code (at least
        # three): a sample showing a ``` line closed a plain ``` fence early.
        private def self.write_fence(io : IO, lang : String?, code : String, pad : String) : Nil
          fence = "`" * Math.max(3, longest_backtick_run(code) + 1)
          io << fence << lang << '\n'
          code.each_line { |line| io << (line.empty? ? blank_line(pad) : pad) << line << '\n' }
          io << pad << fence << '\n'
        end

        # A blank line inside a container: its markers without the indentation
        # behind them.
        private def self.blank_line(pad : String) : String
          pad.rstrip(&.in?(' ', '\0'))
        end

        # Delimited by more backticks than the code holds, padded when it
        # starts or ends with one (CommonMark strips one space each side).
        # One line: a blank line in it would end the paragraph and the span.
        private def self.code_span(code : String) : String
          code = code.tr("\n", " ")
          ticks = "`" * (longest_backtick_run(code) + 1)
          pad = code.starts_with?('`') || code.ends_with?('`') ? " " : ""
          "#{ticks}#{pad}#{code}#{pad}#{ticks}"
        end

        private def self.longest_backtick_run(text : String) : Int32
          text.scan(/`+/).max_of?(&.[0].size) || 0
        end

        # `<br>` and paragraph boundaries inside a list item or table cell:
        # `strip_tags` deleted them before the document-wide `<br>`/`<p>`
        # passes ran, gluing the words on either side together.
        private def self.line_breaks(html : String, br : String, paragraph : String) : String
          html.gsub(/<br\b[^>]*>/i, br).gsub(/<\/p\s*>\s*<p\b[^>]*>/i, paragraph)
        end

        private def self.attr_value(attrs : String, name : String) : String?
          match = attrs.match(/(?<![\w-])#{name}\s*=\s*(?:"([^"]*)"|'([^']*)')/i)
          match && (match[1]? || match[2]?)
        end

        # NUL-delimited placeholder: survives every regex pass (no `<>`, no
        # `&…;`) and can't occur in real exported content (XML forbids NUL).
        private def self.code_placeholder(index : Int32) : String
          "\u0000hwaro-code-#{index}\u0000"
        end

        private def self.media_placeholder(index : Int32) : String
          "\u0000hwaro-media-#{index}\u0000"
        end

        MEDIA_PLACEHOLDER_RE = /\x{0}hwaro-media-(\d+)\x{0}/

        private def self.restore_media(text : String, media : Array(String)) : String
          text.gsub(MEDIA_PLACEHOLDER_RE) do
            index = $1.to_i?
            index ? (media[index]? || $0) : $0
          end
        end

        CODE_PLACEHOLDER_RE = /\x{0}hwaro-code-(\d+)\x{0}/
        MORE_PLACEHOLDER    = "\u0000hwaro-more\u0000"
        MORE_COMMENT_RE     = /\A<!--(?:more(?:\s.*)?|\s*+more\s*)-->\z/mi
        MORE_TAG_RE         = /<!--more(?:\s(?:(?!-->|<!--).)*+)?-->|<!--\s*+more\s*-->/mi

        # Entity-decode prose for Markdown. Decoding is what makes the output
        # readable, but a decoded `&lt;script&gt;` — text the author wrote to
        # be SHOWN — turned into a live `<script>` tag that swallowed the
        # rest of the page. Re-escape exactly the characters Markdown would
        # read as markup: a `<` that could open an HTML tag, comment or
        # declaration, and an `&amp;` whose decoded `&` would start an entity
        # reference (`&amp;copy;` is the literal text "&copy;"). Named
        # entities this decoder doesn't know stay encoded; Markdown decodes
        # those itself.
        private def self.decode_prose_entities(text : String) : String
          decoded = decode_html_entities(text.gsub(AMP_BEFORE_ENTITY, AMP_PLACEHOLDER))
          escape_typed_markup(decoded).gsub(LINK_CLOSE, "]").gsub(AMP_PLACEHOLDER, "&amp;")
        end

        # The `]` of a link or image this converter wrote, until the prose
        # around it has been escaped.
        LINK_CLOSE = "\u0000hwaro-link\u0000"

        AMP_PLACEHOLDER = "\u0000hwaro-amp\u0000"

        # Every spelling of an encoded `&`: WordPress writes `&#038;` often.
        AMP_ENTITY        = /&(?:amp|#0*38|#x0*26);/i
        private AMP_BEFORE_ENTITY = /#{AMP_ENTITY}(?=#?[A-Za-z0-9]+;)/i

        private def self.strip_tags(html : String) : String
          html.gsub(/<[^>]*>/, "")
        end

        # Indent every line after the first to the item's content column so an
        # already converted nested list stays nested under its parent item.
        # The width is the marker's own width (`- ` → 2, `10. ` → 4), which is
        # what CommonMark requires for a child block. Blank lines are left
        # alone (trailing whitespace would survive into the imported Markdown).
        private def self.indent_continuation(text : String, width : Int32) : String
          return text unless text.includes?('\n')
          pad = "\0#{" " * width}"
          text.lines(chomp: false).map_with_index do |line, i|
            i.zero? || line.strip.empty? ? line : "#{pad}#{line}"
          end.join
        end

        # Emit a markdown link/image only when the URL scheme is safe; otherwise
        # drop the URL and keep just the text/alt. Reuses the single source of
        # truth for URL-scheme sanitisation so imported content can never carry
        # a live `javascript:`/`vbscript:`/`file:`/non-image-`data:` reference.
        #
        # The label and destination are escaped the way CommonMark reads them.
        # A raw `]` in the alt (`alt="](https://evil.example/x.png)"`) closed
        # the label early and made the imported image point at the attacker's
        # URL. A `)` the destination cannot balance, or whitespace, ended the
        # URL early. Those characters are percent-encoded (angle brackets
        # would be eaten by the later tag strip). Balanced brackets and
        # parentheses stay as written, so ordinary links do not move.
        private def self.safe_media(url : String, text : String, image : Bool) : String
          # One structural decode, matching the later prose pass, so
          # `&#93;` / `&#41;` are escaped as the characters they become.
          # `&amp;` stays for that pass (`&amp;#93;` must not unwrap into a
          # raw bracket after this escape). The scheme check uses a full
          # decode, or `java&#115;cript:` survives into the file.
          # So do angle brackets, or `strip_tags` removes `List&lt;String&gt;`.
          text = decode_html_entities(text, keep: "&<>")
          # A link's text went through `escape_prose`, an `alt` did not.
          text = String.build { |io| escape_prose_text(text.gsub(/\s+/, " "), io) } if image
          url = decode_html_entities(url, keep: "&")
          return text unless Hwaro::Content::Processors::InlineMarkdown.safe_url?(fully_decoded(url))
          label = escape_link_label(text)
          dest = markdown_destination(url)
          "#{'!' if image}[#{label}#{LINK_CLOSE}(#{dest})"
        end

        private def self.fully_decoded(text : String) : String
          4.times do
            decoded = decode_html_entities(text)
            return text if decoded == text
            text = decoded
          end
          text
        end

        # CommonMark ASCII punctuation. A `\` before one of these is an escape.
        private MARKDOWN_PUNCT = {
          '!', '"', '#', '$', '%', '&', '\'', '(', ')', '*', '+', ',', '-', '.', '/',
          ':', ';', '<', '=', '>', '?', '@', '[', '\\', ']', '^', '_', '`', '{', '|', '}', '~',
        }

        private def self.escape_link_label(text : String) : String
          return text unless text.includes?(']')
          depth = 0
          chars = text.chars
          String.build(text.bytesize) do |io|
            chars.each_with_index do |char, index|
              if char == ']' && (depth.zero? || closes_link?(chars, index))
                # A `]` followed by `(` is a CommonMark closer even when a
                # `[` earlier in the label appeared to balance it, so
                # `[click](https://evil.example/)` would steal the href.
                io << '\\' << char
                depth -= 1 if depth > 0
              else
                depth += 1 if char == '['
                depth -= 1 if char == ']' && depth > 0
                io << char
              end
            end
          end
        end

        # Percent-encode a destination CommonMark would cut. A raw destination
        # may contain parentheses only while they stay balanced, and never
        # whitespace. Encoding (rather than `<...>`) survives the later tag
        # strip, which would delete an angle-bracketed URL.
        private def self.markdown_destination(url : String) : String
          awkward_destination?(url) ? encode_awkward_destination(url) : url
        end

        # `](` starts a nested destination. Whitespace between them still counts.
        private def self.closes_link?(chars : Array(Char), index : Int32) : Bool
          nxt = index + 1
          while nxt < chars.size && chars[nxt].ascii_whitespace?
            nxt += 1
          end
          nxt < chars.size && chars[nxt] == '('
        end

        private def self.awkward_destination?(url : String) : Bool
          depth = 0
          chars = url.chars
          chars.each_with_index do |char, index|
            return true if breaks_destination?(char)
            if char == '\\'
              nxt = chars[index + 1]?
              return true if nxt.nil? || MARKDOWN_PUNCT.includes?(nxt)
            end
            case char
            when '('
              depth += 1
            when ')'
              return true if depth.zero?
              depth -= 1
            end
          end
          !depth.zero?
        end

        private def self.breaks_destination?(char : Char) : Bool
          char.ord < 0x20 || char == '\u007F' || char.ascii_whitespace? ||
            char.in?('<', '>', '`')
        end

        private def self.percent_encoded(char : Char) : String
          String.build { |io| char.each_byte { |byte| io << '%' << "0123456789ABCDEF"[byte >> 4] << "0123456789ABCDEF"[byte & 0x0F] } }
        end

        private def self.encode_awkward_destination(url : String) : String
          chars = url.chars
          String.build(url.bytesize) do |io|
            chars.each_with_index do |char, index|
              prev = index > 0 ? chars[index - 1] : nil
              nxt = chars[index + 1]?
              # `\@` is an escape, so the `@` would become the userinfo
              # separator and move the host. Encode both.
              slash_escape = char == '\\' && (nxt.nil? || MARKDOWN_PUNCT.includes?(nxt))
              hidden_at = char == '@' && prev == '\\'
              if slash_escape || hidden_at || breaks_destination?(char) ||
                 char == '(' || char == ')'
                io << percent_encoded(char)
              else
                io << char
              end
            end
          end
        end

        # References to the characters in `keep` stay as they are.
        private def self.decode_html_entities(text : String, *, keep : String? = nil) : String
          text.gsub(ENTITY_RE) do |reference|
            code = if name = $3?
                     NAMED_CHARACTERS[name.downcase]
                   elsif reference == "&"
                     38
                   else
                     $1?.try(&.to_i?) || $2?.try(&.to_i?(16)) || 0
                   end
            char = case code
                   when 8211                        then "-"
                   when 8212                        then "--"
                   when 8216, 8217                  then "'"
                   when 8220, 8221                  then "\""
                   when 8230                        then "..."
                   when 1..0xD7FF, 0xE000..0x10FFFF then code.chr.to_s
                   else                                  "" # no such character
                   end
            next char unless keep && char.size == 1 && keep.includes?(char)
            reference == "&" ? "&amp;" : reference
          end
        end

        # A no-break space becomes a plain one.
        NAMED_CHARACTERS = {"lt" => 60, "gt" => 62, "amp" => 38, "quot" => 34, "apos" => 39, "nbsp" => 32}

        # Every spelling is decoded in one go: what `&&#35;x60;` decodes to is
        # text again. A bare `&` counts for a caller that decodes twice.
        ENTITY_RE = /&(?:#(\d++);|#[xX]([0-9a-fA-F]++);|(lt|gt|amp|AMP|quot|apos|nbsp);|(?!#?\w++;))/
      end
    end
  end
end
