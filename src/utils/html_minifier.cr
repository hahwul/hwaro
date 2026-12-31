# HTML minification utilities
#
# Aggressively shrinks rendered HTML while staying visually equivalent
# to the input. The contract:
#
#   1. Whitespace-sensitive elements (<pre>, <textarea>, <script>,
#      <style>, <code>, <svg>, <math>, <noscript>) are extracted as
#      opaque, typed placeholders before any whitespace pass touches
#      the document and restored verbatim at the end, in document
#      order, each open tag paired only with a close tag of its own name.
#      Placeholders carry the element's default display classification
#      (block or inline) so the whitespace collapse can treat the
#      sealed block as if it were still its original tag for the
#      purpose of deciding whether neighbouring whitespace is visible.
#
#   2. Inter-token whitespace is collapsed by classifying both
#      neighbours (tags or placeholders) by HTML default display.
#      If either neighbour is a block-level tag the whitespace is
#      stripped entirely (browsers collapse whitespace at the start,
#      end, or between block siblings). Only when both neighbours are
#      inline do we keep a single space so adjacent inline siblings
#      like `<a>x</a> <a>y</a>` keep their visible gap.
#
#   3. Whitespace *inside* tag openings is collapsed with a
#      quote-aware scan: runs of whitespace between attributes
#      shrink to a single space and trailing whitespace before the
#      closing `>` is stripped. Quoted attribute values are passed
#      through untouched so `title="x  y"` retains its inner spacing.
#
# What is NOT done: variable renaming, attribute-value rewriting,
# or entity collapsing. For more aggressive output shrinking,
# post-process with a dedicated tool (`html-minifier-terser`,
# `minify-html`).

module Hwaro
  module Utils
    module HtmlMinifier
      extend self

      # HTML block-level elements. Whitespace adjacent to a block-level
      # neighbour has no visual effect:
      #   * between two block siblings the user agent renders them on
      #     separate lines anyway,
      #   * leading whitespace inside a block parent is collapsed by
      #     the browser before the first inline child,
      #   * trailing whitespace before a block close is collapsed
      #     after the last inline child.
      # Anything not listed here is treated as inline, where whitespace
      # between siblings collapses to a single rendered space and must
      # therefore be kept as one literal space. Replaced elements that
      # default to display:inline (iframe, video, audio, canvas, embed,
      # object — and `picture`, an inline wrapper around its `<img>`) are
      # deliberately NOT listed: whitespace adjacent to them renders as a
      # visible space and must be preserved.
      BLOCK_TAGS = Set{
        "address", "article", "aside", "blockquote", "body",
        "caption", "col", "colgroup", "dd", "details", "dialog",
        "div", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6",
        "head", "header", "hgroup", "hr", "html",
        "li", "main", "menu", "nav", "noscript",
        "ol", "p", "pre", "script", "section",
        "style", "summary", "table", "tbody", "td",
        "tfoot", "th", "thead", "title", "tr", "ul",
      }

      # Void elements that render nothing (display:none). Like a hidden
      # placeholder (PROTECTED_HIDDEN) they are no block boundary: a
      # microdata `<meta itemprop>` between two inline siblings
      # (`<span>Jane</span> <meta …> <span>wrote</span>`), or the `<source>`
      # opening an inline `<picture>`, leaves the space around it visible,
      # and classing them as block deleted it ("Janewrote"). Between two
      # hidden neighbours — the run of `<meta>`/`<link>` tags in `<head>` —
      # the whitespace is still stripped.
      HIDDEN_TAGS = Set{"base", "link", "meta", "source", "track"}

      # Tags whose content must be preserved verbatim. Extracted into
      # placeholders before any whitespace pass and restored afterward.
      # `code` is included because inline-code snippets often carry
      # whitespace that authors expect to ship unchanged.
      PROTECTED_TAGS = %w[pre textarea style script code svg math noscript title iframe xmp noembed noframes]

      # Classification of protected tags by default HTML display so
      # the inter-token whitespace pass can treat sealed blocks as if
      # they were their original tag.
      PROTECTED_INLINE = Set{"code", "svg", "math", "textarea", "iframe"}

      # Protected tags that render nothing (display:none; `noscript` while
      # scripting is on). They take no part in whitespace collapsing, so
      # the space beside one still separates the inline content around
      # it: `<b>a</b> <script>…</script> <b>c</b>` renders "a c", and
      # treating the script as block deleted that gap ("ac").
      PROTECTED_HIDDEN = Set{"script", "style", "noscript", "noembed", "noframes"}

      # Only a matching end tag is markup in raw text or RCDATA.
      private RAW_CLOSERS = %w[script style textarea title iframe xmp noembed noframes noscript].to_h do |name|
        {name, Regex.new("</#{name}[ \\t\\r\\n\\f]*>", Regex::Options::IGNORE_CASE)}
      end
      private PROTECTED_INITIALS = begin
        initials = StaticArray(Bool, 128).new(false)
        PROTECTED_TAGS.each do |name|
          initials[name.byte_at(0)] = true
          initials[name[0].upcase.ord] = true
        end
        initials
      end
      private PROTECTED_TAG = Regex.new(
        "</?(#{PROTECTED_TAGS.join('|')})(?=[ \\t\\r\\n\\f/>])",
        Regex::Options::IGNORE_CASE
      )

      # Sentinel format for protected blocks. `\x00` is illegal in HTML,
      # so the placeholder cannot collide with author content. The
      # `B`/`I`/`H` suffix lets the whitespace collapser look up the
      # original element's display class without re-parsing the body.
      private PRESERVE_PREFIX_BLOCK  = "\x00HW_HTML_PB_"
      private PRESERVE_PREFIX_INLINE = "\x00HW_HTML_PI_"
      private PRESERVE_PREFIX_HIDDEN = "\x00HW_HTML_PH_"
      private PRESERVE_SUFFIX        = "\x00"
      # Common prefix of every placeholder form, for cheap presence probes.
      private PRESERVE_TOKEN_PROBE = "\x00HW_HTML_P"

      # Regex constants
      # The `<!-- more -->` summary marker, which the minifier keeps. Matched
      # against a comment's whole body (between `<!--` and `-->`).
      private REGEX_MORE_MARKER = /\A\s*more\s*\z/
      # Match a structural token immediately followed by whitespace and
      # lookahead at the next structural token. A "token" here is
      # either a regular tag or one of our protected-block
      # placeholders. Captures:
      #   $1 = prior token (full text)
      #   $2 = whitespace run
      #   $3 = next token (full text, via lookahead)
      #
      # Known limitation: `[^>]*` does not understand quoted attribute
      # values, so a literal `>` inside an attribute (`title="x > y"`)
      # is treated as the tag's end. The intra-tag pass is quote-aware
      # and runs first, but it cannot rewrite the value text itself —
      # in those rare cases this pass simply leaves the surrounding
      # whitespace untouched (the prior conservative behaviour).
      #
      # The whitespace run is `[ \t\r\n\f]+`, NOT `\s+`. Crystal compiles
      # patterns with PCRE2's UCP flag, so `\s` also matches U+00A0
      # (NBSP), U+3000 and the other Unicode space separators — none of
      # which are HTML "space characters". Those are *content*: an
      # `&nbsp;` written between two tags decodes to a literal U+00A0 in
      # the rendered HTML, and collapsing it either downgraded it to a
      # breakable space (inline neighbours) or deleted it outright
      # (block neighbours), silently changing the rendered page.
      private REGEX_INTERTOKEN_WS  = /(<\/?[A-Za-z][\w-]*[^>]*>|\x00HW_HTML_P[BIH]_\d+\x00)([ \t\r\n\f]+)(?=(<\/?[A-Za-z][\w-]*[^>]*>|\x00HW_HTML_P[BIH]_\d+\x00))/
      private REGEX_TAG_NAME       = /^<\/?([A-Za-z][\w-]*)/
      private REGEX_PRESERVE_TOKEN = /\x00HW_HTML_P[BIH]_(\d{1,9})\x00/

      # Minify the given HTML.
      #
      # Example:
      #   minify("<div>\n  <p>Hello</p>\n</div>")
      #   # => "<div><p>Hello</p></div>"
      #
      #   minify("<span>x</span>\n<span>y</span>")
      #   # => "<span>x</span> <span>y</span>"
      # Drop every NUL byte from a rendered document.
      #
      # NUL is not valid in HTML text (parsers replace it with U+FFFD), and it
      # never appears in author input — but it does reach the rendered page
      # through a data-file value (data/x.json, data/x.yml), and its absence is
      # the ONLY thing that makes the `\x00`-delimited sentinels below
      # collision-proof: a forged `\x00HW_HTML_PB_0\x00` arriving that way made
      # restore_sensitive_blocks substitute a preserved block into itself, the
      # string grew by one copy per pass, and the fixed point never converged —
      # `hwaro build --minify` hung forever.
      #
      # Applied by the RENDER phase to every page, minified or not, so the two
      # build modes cannot disagree on page bytes: scrubbing only inside
      # `minify` made an optional whitespace pass silently delete a byte of
      # author-controlled content that a plain build emitted. Dropping (rather
      # than substituting U+FFFD) is deliberate — the byte carries no meaning
      # here and a replacement character in the page would be a worse surprise
      # than its absence.
      #
      # Filtered byte-wise rather than with `String#delete` so that invalid
      # UTF-8 elsewhere in the page survives verbatim instead of being folded
      # to U+FFFD; NUL never appears inside a multi-byte sequence, so this is
      # safe.
      def scrub_nul(html : String) : String
        # memchr (via Slice#index), not `String#byte_index`, whose
        # byte-at-a-time loop is ~15x slower — this probe runs over every
        # rendered page.
        return html unless html.to_slice.index(0_u8)
        String.build(html.bytesize) do |io|
          html.each_byte { |b| io.write_byte(b) unless b == 0 }
        end
      end

      # A worker often sees the same long navigation or listing at the end
      # of successive pages. Keep at most one pair of bounded, immutable
      # strings, before the current page's protected blocks are restored.
      class TailCache
        MAX_BYTES = 256 * 1024

        @input = ""
        @result = ""
        @input_start = 0
        @result_start = 0

        def checkpoint(size : Int32) : Int32
          return size unless 16 * 1024 <= size <= MAX_BYTES
          # Align from the end so changes in the article length are cheap.
          # On a large size change, pick a fresh point in the new document.
          start = size - (@input.bytesize - @input_start)
          size // 8 <= start <= size // 2 ? start : size // 4
        end

        def lookup(tail : Bytes) : Bytes?
          @result.to_slice[@result_start..] if tail == @input.to_slice[@input_start..]
        end

        def store(@input : String, @input_start : Int32, @result : String, @result_start : Int32)
        end
      end

      def minify(html : String) : String
        minify(html, nil).as(String)
      end

      # An immediate writer can borrow its worker's scratch buffer for the
      # last pass. Other callers still receive an owned string.
      def minify(html : String, output : IO::Memory?, cache : TailCache? = nil) : String | Bytes
        # Re-established here too, not only at the call site: this module's
        # placeholder scheme must not depend on a caller having scrubbed for
        # it. The probe is a single memchr on the common (clean) page.
        html = scrub_nul(html)
        # PCRE2 re-validates the UTF-8 of the rest of the page on every
        # match, so a gsub with many matches re-read the page per match.
        # Validate once; every pass below only edits ASCII between ASCII
        # delimiters, so what they hand on stays valid. Invalid input keeps
        # the checked matching (and its error) it always had.
        opts = utf8_opts(html)
        preserves = [] of {Int32, Int32}
        result = protect_sensitive_blocks(html, preserves, opts)
        # Removing a comment can join whitespace runs or even form a tag.
        # Keep that ordering. On comment-free pages trim line endings in
        # the tag scan itself, saving a whole-document copy.
        comments = ByteScan.includes?(result, "<!--")
        # A small placeholder string can still have a page-sized backing buffer.
        cache = nil if html.bytesize > TailCache::MAX_BYTES
        compact = compact_tag_gaps(result, cache) if !comments && opts == Regex::MatchOptions::NO_UTF_CHECK
        if compact
          result = compact
        else
          result = strip_comments_and_trailing_space(result) if comments
          result = collapse_intra_tag_whitespace(result, trim_lines: !comments)
          result = collapse_inter_token_whitespace(result)
        end
        # Tokens start/end in NUL and their replacements in < and >, so
        # stripping here trims the same edges without copying restored HTML.
        result = result.strip
        return result if preserves.empty?
        # Extraction records disjoint ranges of the NUL-free original. None
        # can introduce another placeholder, so one pass suffices.
        io = output || String::Builder.new(html.bytesize)
        io.clear if io.is_a?(IO::Memory)
        if compact
          # The compact scan preserves every complete token in input
          # order. No comments were removed and all other NULs were
          # scrubbed, so restore the ranges without rescanning UTF-8 or
          # parsing a decimal index for every protected block.
          bytes = result.to_slice
          copied = 0
          preserves.each do |start, length|
            token = bytes.index(0_u8, copied).not_nil!
            io.write(bytes[copied...token])
            io.write(html.to_slice[start, length])
            copied = bytes.index(0_u8, token + 1).not_nil! + 1
          end
          io.write(bytes[copied..])
        else
          restore_pass(result, preserves.size, io) do |index|
            start, length = preserves[index]
            io.write(html.to_slice[start, length])
          end
        end
        io.is_a?(IO::Memory) ? io.to_slice : io.to_s
      end

      # Most generated markup already has compact attributes. Walk its tags
      # once instead of trimming indentation, locating quoted spans and then
      # parsing both neighbours of every gap in separate passes. A gap made
      # only of HTML spaces has the same neighbours after line trimming.
      # Leave ambiguous tags and whitespace inside text to the full passes.
      private def compact_tag_gaps(html : String, cache : TailCache?) : String?
        bytes = html.to_slice
        n = bytes.size
        checkpoint = cache.try(&.checkpoint(n)) || n
        input_start = result_start = 0
        previous = -1
        copied = pos = next_tag = 0
        output = nil
        while pos < n
          start = pos
          while start < n && intertoken_ws?(bytes[start])
            start += 1
          end
          break if start == n

          if bytes[start] == 0_u8
            # Only the complete placeholders from protect_sensitive_blocks
            # can occur here, since the original HTML was NUL-scrubbed.
            stop = intertoken_end(bytes, start, n, n)
            return if stop < 0
          elsif bytes[start] == '<'.ord && start + 1 < n && tag_start_byte?(bytes[start + 1])
            letter = start + (bytes[start + 1] == '/'.ord ? 2 : 1)
            return unless letter < n && bytes[letter].unsafe_chr.ascii_letter?
            close = scan_tag(bytes, start, n) do |i, quoted|
              b = bytes[i]
              return if b == '<'.ord || b == '>'.ord
              next if quoted
              return if b == '\t'.ord || b == '\n'.ord || b == '\r'.ord || (b == ' '.ord && bytes[i - 1] == ' '.ord)
            end
            return if close < 0
            last = bytes[close - 1]
            return if last >= 0x80 || last == '/'.ord || last.unsafe_chr.ascii_whitespace?
            stop = close + 1
          else
            # A line break within prose can require trimming even though
            # it isn't between tokens. The general pass handles those.
            return if bytes[pos...start].index('\n'.ord.to_u8)
            # Search text spans in bulk. Remember the next angle bracket
            # across placeholders so a run of inline code stays linear.
            pos = start + 1
            next_tag = bytes.index('<'.ord.to_u8, pos) || n if next_tag < pos
            stop = bytes[0, next_tag].index(0_u8, pos) || next_tag
            while newline = bytes[0, stop].index('\n'.ord.to_u8, pos)
              return if bytes[newline - 1].in?('\n'.ord, ' '.ord, '\t'.ord)
              pos = newline + 1
            end
            pos = stop
            previous = -1
            next
          end

          if previous >= 0 && pos < start
            strip = intertoken_block?(bytes, previous, pos)
            return if strip.nil?
            strip ||= intertoken_block?(bytes, start, stop)
            return if strip.nil?
            return if !strip && intertoken_hidden?(bytes, previous, pos) && intertoken_hidden?(bytes, start, stop)
            if strip || start > pos + 1 || bytes[pos] != ' '.ord
              io = output ||= String::Builder.new(n)
              io.write(bytes[copied...pos])
              io << ' ' unless strip
              copied = start
              # The gap on the left is already resolved. From this whole
              # token onwards both scans have exactly the same state.
              if start >= checkpoint && cache
                if tail = cache.lookup(bytes[start..])
                  io.write(tail)
                  return io.to_s
                end
                input_start = start
                result_start = io.bytesize
                checkpoint = n
              end
            end
          end
          previous = start
          pos = stop
        end
        return html unless output
        output.write(bytes[copied..])
        result = output.to_s
        cache.try(&.store(html, input_start, result, result_start)) if input_start > 0
        result
      end

      # Walk complete tags so a quoted attribute, comment or raw-text
      # body cannot close an enclosing block. Only the outer name needs a
      # depth counter: we save the entire subtree in a single placeholder.
      private def protect_sensitive_blocks(html : String, preserves : Array({Int32, Int32}), opts : Regex::MatchOptions) : String
        bytes = html.to_slice
        n = bytes.size
        anchored = opts | Regex::MatchOptions::ANCHORED
        cursor = copied = block_start = depth = 0
        outer = ""
        output : String::Builder? = nil
        loop do
          break unless start = bytes.index('<'.ord.to_u8, cursor)
          cursor = start + 1
          break if cursor >= n
          if prefix_at?(bytes, start, "<!--")
            stop = comment_end(bytes, start + 4, n)
            break if stop < 0
            # Conditional comments may themselves contain protected HTML.
            cursor = stop unless depth == 0 && kept_comment?(bytes, start + 4, stop - 3)
            next
          end
          if depth > 0 && prefix_at?(bytes, start, "<![CDATA[")
            stop = ByteScan.byte_index(html, "]]>", start + 9)
            break unless stop
            cursor = stop + 3
            next
          end
          next unless tag_start_byte?(bytes[cursor]) || bytes[cursor] >= 0x80
          tag_end = find_tag_end(bytes, start, n)
          break if tag_end < 0
          cursor = tag_end + 1
          # Still walk every tag to skip quoted values. Avoid a regex call
          # for ordinary tags and unmatched closers. Keep Unicode folding
          # and invalid-encoding errors on the original PCRE path.
          if opts == Regex::MatchOptions::NO_UTF_CHECK
            # Even the shortest protected names (pre, svg, xmp) have
            # three letters. Skip ordinary <p> and <i> openings.
            next if tag_end - start < 4
            first = bytes[start + 1]
            next if first == '/'.ord && depth == 0
            next if first != '/'.ord && first < 0x80 && !PROTECTED_INITIALS[first]
          end
          next unless tag = PROTECTED_TAG.match_at_byte_index(html, start, anchored)
          name = tag[1].downcase(:fold)
          if bytes[start + 1] == '/'.ord
            next unless depth > 0 && name == outer
            depth -= 1
            next unless depth == 0
          else
            foreign = {"svg", "math"}.includes?(name) || {"svg", "math"}.includes?(outer)
            if foreign && bytes[tag_end - 1] == '/'.ord && foreign_self_closing?(bytes, tag.byte_end, tag_end - 1)
              next
            end
            if !foreign && (closer = RAW_CLOSERS[name]?)
              closing = closer.match_at_byte_index(html, cursor, opts)
              break unless closing
              cursor = closing.byte_end
              next if depth > 0
              block_start = start
            else
              if depth == 0
                outer = name
                block_start = start
              end
              depth += 1 if outer == name
              next
            end
          end

          prefix = if PROTECTED_INLINE.includes?(name)
                     PRESERVE_PREFIX_INLINE
                   elsif PROTECTED_HIDDEN.includes?(name)
                     PRESERVE_PREFIX_HIDDEN
                   else
                     PRESERVE_PREFIX_BLOCK
                   end
          stream = output ||= String::Builder.new(n)
          stream.write(bytes[copied, block_start - copied])
          stream << prefix << preserves.size << PRESERVE_SUFFIX
          preserves << {block_start, cursor - block_start}
          copied = cursor
          outer = ""
        end
        return html unless output
        output.write(bytes[copied, n - copied])
        output.to_s
      end

      # A foreign start tag's final slash is part of the value if it comes
      # after `=` or an unquoted value. Whitespace after `=` is allowed.
      private def foreign_self_closing?(bytes : Bytes, cursor : Int32, slash : Int32) : Bool
        after_eq = false
        unquoted = false
        while cursor < slash
          byte = bytes[cursor]
          if intertoken_ws?(byte)
            unquoted = false
          elsif after_eq
            if byte == '"'.ord || byte == '\''.ord
              cursor = bytes.index(byte, cursor + 1) || slash
            else
              unquoted = true
            end
            after_eq = false
          elsif !unquoted && byte == '='.ord
            after_eq = true
          end
          cursor += 1
        end
        !after_eq && !unquoted
      end

      # Copy unmatched bytes verbatim, including unknown or malformed tokens.
      private def restore_pass(html : String, count : Int32, io : IO, &) : Nil
        bytes = html.to_slice
        copied = 0
        html.scan(REGEX_PRESERVE_TOKEN, options: utf8_opts(html)) do |match|
          next unless index = match[1].to_i?
          next unless index < count
          io.write(bytes[copied, match.byte_begin - copied])
          yield index
          copied = match.byte_end
        end
        io.write(bytes[copied, bytes.size - copied])
      end

      # Restore in a fixed-point loop: a caller's preserved block may hold
      # another block's placeholder, which the first restore leaves behind.
      # (`minify` itself extracts in one non-overlapping pass, so its blocks
      # never nest.) Re-scan until no token remains; a dangling index returns
      # $0 unchanged. The original
      # termination argument — "restored content is author HTML, which cannot
      # contain a valid \x00-delimited token because NUL is illegal in author
      # input" — turned out to be false (NUL reaches the rendered page through
      # data-file values), so termination now rests on minify()'s NUL scrub
      # plus the hard pass cap below rather than on that invariant alone.
      #
      # Public (not private) so the counterfeit-token guards below stay
      # testable: with `minify`'s NUL scrub in front of it, no forged token can
      # reach this method through the public entry point any more, and a spec
      # that goes through `minify` therefore exercises neither guard — a
      # mutation that deletes both still passes. They are defence-in-depth for
      # any future caller, and dead guards nobody can test are how they rot.
      def restore_sensitive_blocks(html : String, preserves : Array(String)) : String
        return html if preserves.empty?
        # Hard bound on the fixed point, belt-and-braces behind the NUL
        # scrub in minify(). Legitimate re-expansion only ever chains
        # "outer block hands back an inner placeholder", and extraction
        # hands out strictly increasing indices, so a nesting chain is at
        # most `preserves.size` links long and that many passes always
        # suffice. Anything still substituting past it is a self-referential
        # token (a caller that reached this module with NUL still in the
        # document), which would otherwise grow the page by one copy per
        # pass forever — the same hazard the placeholder restore in
        # src/content/processors/markdown_extensions.cr caps at 2 passes.
        preserves.size.times do
          # memchr probe: once the last token is restored the loop used to
          # pay one full confirming regex pass over the document.
          break unless ByteScan.includes?(html, PRESERVE_TOKEN_PROBE)
          # Checked per pass: a caller's preserves need not be valid UTF-8.
          replaced = String.build(html.bytesize) do |io|
            restore_pass(html, preserves.size, io) { |index| io << preserves[index] }
          end
          break if replaced == html
          html = replaced
        end
        html
      end

      private def utf8_opts(html : String) : Regex::MatchOptions
        html.valid_encoding? ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
      end

      # Drop comments and the spaces/tabs that end a line — in TEXT only.
      # Tags are copied through verbatim (quote-aware, see find_tag_end): a
      # `<!-- … -->` or a line-final space inside an attribute value is part
      # of that value (`data-x="<!-- keep -->"`, a multi-line `content="…"`),
      # and the regex passes this replaces rewrote both.
      private def strip_comments_and_trailing_space(html : String) : String
        bytes = html.to_slice
        n = bytes.size
        String.build(n) do |io|
          # Spaces/tabs seen but not yet written. Kept as bytes, not as an
          # offset: a dropped comment can sit between two runs.
          pending = IO::Memory.new
          # Once a comment body starting at some offset has no `-->`, no later
          # one does either; remembering that keeps a run of unterminated
          # `<!--` linear instead of rescanning to the end for each.
          unterminated_from = n
          i = 0
          while i < n
            b = bytes[i]
            if b == ' '.ord || b == '\t'.ord
              pending.write_byte(b)
              i += 1
              next
            end
            if b == '\n'.ord
              pending.clear # line-final whitespace is dropped
              io.write_byte(b)
              i += 1
              next
            end
            if b == '<'.ord && i + 3 < n && bytes[i + 1] == '!'.ord && bytes[i + 2] == '-'.ord && bytes[i + 3] == '-'.ord
              close = i + 4 >= unterminated_from ? -1 : comment_end(bytes, i + 4, n)
              unterminated_from = i + 4 if close < 0 && i + 4 < unterminated_from
              if close >= 0
                unless kept_comment?(bytes, i + 4, close - 3)
                  i = close # dropped; pending whitespace stays pending
                  next
                end
                # A kept comment is copied whole. Re-scanning its body read
                # the `<!-->` that ends `<!--[if !IE]><!-->` as a new comment
                # and dropped everything up to the next `-->` — the content
                # every non-IE browser shows.
                unless pending.empty?
                  io.write(pending.to_slice)
                  pending.clear
                end
                io.write(bytes[i, close - i])
                i = close
                next
              end
            end
            unless pending.empty?
              io.write(pending.to_slice)
              pending.clear
            end
            if b == '<'.ord && i + 1 < n && tag_start_byte?(bytes[i + 1])
              tag_end = find_tag_end(bytes, i, n)
              if tag_end >= 0
                io.write(bytes[i, tag_end - i + 1])
                i = tag_end + 1
                next
              end
            end
            io.write_byte(b)
            i += 1
          end
          # Whitespace at the very end of the document is line-final too.
        end
      end

      # Index just past the `-->` closing a comment whose body starts at
      # `from`, or -1 when unterminated (left verbatim, like the old regex).
      private def comment_end(bytes : Bytes, from : Int32, n : Int32) : Int32
        # `<!-->` and `<!--->` are complete (empty) comments to an HTML parser.
        return from + 1 if from < n && bytes[from] == '>'.ord
        return from + 2 if from + 1 < n && bytes[from] == '-'.ord && bytes[from + 1] == '>'.ord
        i = from
        while i + 2 < n
          return i + 3 if bytes[i] == '-'.ord && bytes[i + 1] == '-'.ord && bytes[i + 2] == '>'.ord
          i += 1
        end
        -1
      end

      # True for a comment the minifier keeps: a conditional comment (`[if`),
      # an SSI directive (`#`) or the `<!-- more -->` summary marker. The
      # body is `bytes[from...body_end]`. The regex only ever sees that whole
      # body: both ends sit next to ASCII delimiters, so it is never a slice
      # cut through a multi-byte character (a fixed-size window was, and
      # PCRE2 raised "UTF-8 error", failing the whole `--minify` build).
      private def kept_comment?(bytes : Bytes, from : Int32, body_end : Int32) : Bool
        size = body_end - from
        return false if size <= 0
        first = bytes[from]
        return true if first == '#'.ord
        return true if first == '['.ord && size >= 3 && bytes[from + 1] == 'i'.ord && bytes[from + 2] == 'f'.ord
        # The `<!--<![endif]-->` closing a downlevel-revealed `<!--[if …]><!-->`.
        return true if size >= 7 && bytes[body_end - 7, 7] == "[endif]".to_slice
        # `more` plus any whitespace; skip the regex for anything shorter.
        return false if size < 4
        REGEX_MORE_MARKER.matches?(String.new(bytes[from, size]).scrub)
      end

      # Collapse whitespace between two structural tokens. The token
      # classification distinguishes block from inline so we can:
      #   * strip whitespace entirely when either neighbour is block
      #     (leading inside block / trailing inside block / between
      #     block siblings — all collapsed by browsers anyway), and
      #   * keep a single space only when both neighbours are inline,
      #     preserving the visible gap between adjacent inline elements
      #     like `<a>x</a> <a>y</a>`.
      # A hidden token (script/style/noscript placeholder, HIDDEN_TAGS) is
      # neither: next to an inline neighbour its space is kept, and between
      # two hidden ones (the usual run of tags in `<head>`) it is stripped —
      # unless it is the only gap between the inline content on either side
      # of the hidden run (see hidden_run_gap?).
      private def collapse_inter_token_whitespace(html : String) : String
        # A byte scan that makes REGEX_INTERTOKEN_WS's choices (same start
        # positions, same token extents, same retry on a failed start)
        # without a capture String per token. The regex stays the reference
        # and handles what the scan does not model: invalid UTF-8 (the
        # regex treats it differently) and non-ASCII where its UCP classes
        # look (`\w` in a tag name, `\d` in a placeholder).
        return collapse_inter_token_whitespace_regex(html) unless html.valid_encoding?
        bytes = html.to_slice
        n = bytes.size
        # Past the last `>` no tag can close: a run of unclosed `<` then
        # costs one probe each instead of a scan to the end.
        last_gt = bytes.rindex('>'.ord.to_u8) || -1
        values = tagged_value_spans(html)
        String.build(n) do |io|
          copied = 0
          i = 0
          while i < n
            b = bytes[i]
            unless b == '<'.ord || b == 0_u8
              i += 1
              next
            end
            prior_end = intertoken_end(bytes, i, n, last_gt)
            return collapse_inter_token_whitespace_regex(html) if prior_end == -2
            ws_end = prior_end
            while ws_end < n && intertoken_ws?(bytes[ws_end])
              ws_end += 1
            end
            if prior_end < 0 || ws_end == prior_end
              i += 1
              next
            end
            next_end = intertoken_end(bytes, ws_end, n, last_gt)
            return collapse_inter_token_whitespace_regex(html) if next_end == -2
            if next_end < 0
              i += 1
              next
            end
            # A match inside a quoted value is kept verbatim (see the regex
            # version); the scan resumes after its whitespace, as gsub does.
            if inside_span?(values, prior_end)
              i = ws_end
              next
            end
            prior_block = intertoken_block?(bytes, i, prior_end)
            next_block = intertoken_block?(bytes, ws_end, next_end)
            return collapse_inter_token_whitespace_regex(html) if prior_block.nil? || next_block.nil?
            io.write(bytes[copied, prior_end - copied])
            # One space survives unless a block neighbour, or a hidden pair
            # that is not the run's only gap, makes it invisible.
            stripped = prior_block || next_block ||
                       (intertoken_hidden?(bytes, i, prior_end) && intertoken_hidden?(bytes, ws_end, next_end) &&
                        !hidden_run_gap?(bytes, i, next_end, last_gt))
            io << ' ' unless stripped
            copied = ws_end
            i = ws_end
          end
          io.write(bytes[copied, n - copied])
        end
      end

      # `[ \t\r\n\f]` — REGEX_INTERTOKEN_WS's whitespace class.
      private def intertoken_ws?(b : UInt8) : Bool
        b == ' '.ord || b == '\t'.ord || b == '\n'.ord || b == '\r'.ord || b == 0x0c
      end

      # End (exclusive) of a REGEX_INTERTOKEN_WS token starting at `i`, -1
      # when none starts there, -2 when only the regex can tell.
      #   tag:         `<` `/`? [A-Za-z] [^>]* `>`  (`[\w-]*[^>]*` matches
      #                exactly what `[^>]*` does)
      #   placeholder: `\0HW_HTML_P` [BIH] `_` \d+ `\0`
      private def intertoken_end(bytes : Bytes, i : Int32, n : Int32, last_gt : Int32) : Int32
        return -1 if i >= n
        if bytes[i] == '<'.ord
          j = i + 1
          j += 1 if j < n && bytes[j] == '/'.ord
          return -1 unless j < n && bytes[j].unsafe_chr.ascii_letter? && last_gt > j
          close = bytes[j + 1, n - j - 1].index('>'.ord.to_u8)
          return close ? j + 1 + close + 1 : -1
        end
        probe = PRESERVE_TOKEN_PROBE.bytesize
        return -1 unless n - i > probe + 3 && prefix_at?(bytes, i, PRESERVE_TOKEN_PROBE)
        j = i + probe
        return -1 unless {'B'.ord, 'I'.ord, 'H'.ord}.includes?(bytes[j]) && bytes[j + 1] == '_'.ord
        j += 2
        start = j
        while j < n && bytes[j].unsafe_chr.ascii_number?
          j += 1
        end
        return -2 if j < n && bytes[j] >= 0x80
        return -1 unless j > start && j < n && bytes[j] == 0_u8
        j + 1
      end

      # `block_token?` over `bytes[start...stop]` without building the
      # token; nil when a non-ASCII tag-name byte needs the Unicode rules
      # (`\w`, `downcase`) of the String version.
      private def intertoken_block?(bytes : Bytes, start : Int32, stop : Int32) : Bool?
        if bytes[start] == 0_u8
          return prefix_at?(bytes, start, PRESERVE_PREFIX_BLOCK)
        end
        return unless key = tag_name_key(bytes, start, stop)
        BLOCK_TAG_KEYS.includes?(key)
      end

      # The lowercased name of the tag at `bytes[start...stop]` packed into
      # an integer the way BLOCK_TAG_KEYS / HIDDEN_TAG_KEYS are (0 when it is
      # longer than any name in either set), or nil when a non-ASCII byte
      # ends the ASCII run of the name.
      private def tag_name_key(bytes : Bytes, start : Int32, stop : Int32) : UInt128?
        j = start + 1
        j += 1 if bytes[j] == '/'.ord
        name_start = j
        while j < stop
          b = bytes[j]
          break unless b.unsafe_chr.ascii_alphanumeric? || b == '_'.ord || b == '-'.ord
          j += 1
        end
        return if j < stop && bytes[j] >= 0x80
        return 0_u128 if j - name_start > BLOCK_TAG_MAX
        key = 0_u128
        (name_start...j).each { |k| key = (key << 8) | bytes[k].unsafe_chr.downcase.ord }
        key
      end

      # True when the whitespace between two hidden tokens — the left one
      # starting at `start`, the right one ending at `stop` — is the only
      # gap between the inline content around their run. The run renders
      # nothing, so `a<script>…</script> <script>…</script>b` reads "a b",
      # and stripping that space joined the words. It is not the only gap
      # when whitespace sits right before the run (that one is kept, or a
      # block makes the gap invisible), and it is invisible when the run
      # starts or ends at a block boundary. A neighbour the byte scan cannot
      # classify counts as inline content, which keeps the space.
      private def hidden_run_gap?(bytes : Bytes, start : Int32, stop : Int32, last_gt : Int32) : Bool
        n = bytes.size
        k = start
        loop do
          return false if k == 0
          b = bytes[k - 1]
          return false if intertoken_ws?(b)
          # The token ending at `k`: a placeholder closes with NUL, a tag
          # with `>` (a `>` of text or of a quoted value fails the check).
          token = if b == 0_u8
                    k >= 2 ? bytes.rindex(0_u8, k - 2) : nil
                  elsif b == '>'.ord
                    bytes.rindex('<'.ord.to_u8, k - 1)
                  end
          break unless token && intertoken_end(bytes, token, n, last_gt) == k
          block = intertoken_block?(bytes, token, k)
          break if block.nil?
          return false if block
          break unless intertoken_hidden?(bytes, token, k)
          k = token
        end
        k = stop
        loop do
          while k < n && intertoken_ws?(bytes[k])
            k += 1
          end
          return false if k >= n
          token_end = intertoken_end(bytes, k, n, last_gt)
          return true if token_end < 0
          block = intertoken_block?(bytes, k, token_end)
          return true if block.nil?
          return false if block
          return true unless intertoken_hidden?(bytes, k, token_end)
          k = token_end
        end
      end

      # A hidden placeholder, or a HIDDEN_TAGS tag. Only asked once
      # `intertoken_block?` has classified the token, so a tag's name is
      # ASCII here.
      private def intertoken_hidden?(bytes : Bytes, start : Int32, stop : Int32) : Bool
        return prefix_at?(bytes, start, PRESERVE_PREFIX_HIDDEN) if bytes[start] == 0_u8
        HIDDEN_TAG_KEYS.includes?(tag_name_key(bytes, start, stop) || 0_u128)
      end

      private def prefix_at?(bytes : Bytes, start : Int32, prefix : String) : Bool
        bytes.size - start >= prefix.bytesize && bytes[start, prefix.bytesize] == prefix.to_slice
      end

      # BLOCK_TAGS names packed one byte each into an integer (they are at
      # most BLOCK_TAG_MAX ASCII bytes), so a token's name is looked up
      # without building a String.
      private BLOCK_TAG_MAX   = BLOCK_TAGS.max_of(&.bytesize)
      private BLOCK_TAG_KEYS  = BLOCK_TAGS.map { |tag| tag.each_byte.reduce(0_u128) { |key, b| (key << 8) | b } }.to_set
      private HIDDEN_TAG_KEYS = HIDDEN_TAGS.map { |tag| tag.each_byte.reduce(0_u128) { |key, b| (key << 8) | b } }.to_set

      private def collapse_inter_token_whitespace_regex(html : String) : String
        values = tagged_value_spans(html)
        bytes = html.to_slice
        last_gt = bytes.rindex('>'.ord.to_u8) || -1
        html.gsub(REGEX_INTERTOKEN_WS) do
          # Tag-shaped text inside a quoted value (`data-x='<div>  <p>'`)
          # is the value's own bytes, not markup.
          next $0 if inside_span?(values, $~.byte_begin(2))
          prior = $1
          # $2 = whitespace run (discarded except when we re-emit one space)
          nxt = $3
          if block_token?(prior) || block_token?(nxt) ||
             (hidden_token?(prior) && hidden_token?(nxt) && !hidden_run_gap?(bytes, $~.byte_begin(1), $~.byte_end(3), last_gt))
            prior
          else
            "#{prior} "
          end
        end
      end

      # True if the structural token is a block-level tag (or a
      # placeholder for a protected element whose default display is
      # block).
      private def block_token?(token : String) : Bool
        return true if token.starts_with?(PRESERVE_PREFIX_BLOCK)
        if m = REGEX_TAG_NAME.match(token)
          BLOCK_TAGS.includes?(m[1].downcase)
        else
          false
        end
      end

      # Byte spans of the quoted attribute values that contain a `<` — the
      # only ones REGEX_INTERTOKEN_WS can match inside. As in HTML, a quote
      # opens a value only right after `=` (an apostrophe in `alt=Bob's` is
      # no value). Sorted and disjoint.
      private def tagged_value_spans(html : String) : Array({Int32, Int32})
        spans = [] of {Int32, Int32}
        bytes = html.to_slice
        n = bytes.size
        i = 0
        while lt = bytes.index('<'.ord.to_u8, i)
          i = lt + 1
          next unless i < n && tag_start_byte?(bytes[i])
          after_eq = false
          while i < n && bytes[i] != '>'.ord
            b = bytes[i]
            if after_eq && (b == '"'.ord || b == '\''.ord)
              close = bytes.index(b, i + 1)
              break unless close
              spans << {i + 1, close} if bytes[i + 1, close - i - 1].includes?('<'.ord.to_u8)
              i = close
              after_eq = false
            elsif b == '='.ord
              after_eq = true
            elsif !(b == ' '.ord || b == '\t'.ord || b == '\n'.ord || b == '\r'.ord || b == '\f'.ord)
              after_eq = false
            end
            i += 1
          end
        end
        spans
      end

      private def inside_span?(spans : Array({Int32, Int32}), pos : Int32) : Bool
        return false if spans.empty?
        idx = spans.bsearch_index { |(_, stop)| stop > pos }
        !idx.nil? && spans[idx][0] <= pos
      end

      private def hidden_token?(token : String) : Bool
        return true if token.starts_with?(PRESERVE_PREFIX_HIDDEN)
        if m = REGEX_TAG_NAME.match(token)
          HIDDEN_TAGS.includes?(m[1].downcase)
        else
          false
        end
      end

      # Collapse whitespace runs *inside* tag openings to a single
      # space, and strip whitespace immediately before the closing
      # `>` or `/>`. The scan is quote-aware so attribute values
      # like `title="x  y"` survive unchanged. Comments, DOCTYPEs
      # (`<!...>`) and processing instructions (`<?...?>`) are
      # ignored. Protected-block placeholders are also ignored
      # (their bodies are already opaque).
      #
      # Runs of blank lines in TEXT collapse to one newline here too. A
      # quoted value keeps its own: a whole-document `\n{2,}` pass rewrote
      # `data-copy="a\n\nb"` and multi-paragraph `content="…"` values.
      private def collapse_intra_tag_whitespace(html : String, *, trim_lines : Bool) : String
        return html if html.empty?
        bytes = html.to_slice
        n = bytes.size
        # Copy unchanged spans only when an edit is needed. Most generated
        # tags are already compact, so check them while finding their end.
        output = nil
        copied = i = 0
        while i < n
          if bytes[i] == '<'.ord && i + 1 < n && tag_start_byte?(bytes[i + 1])
            verbatim = true
            tag_end = scan_tag(bytes, i, n) do |pos, quoted|
              next if quoted
              b = bytes[pos]
              if b == '\t'.ord || b == '\n'.ord || b == '\r'.ord || (b == ' '.ord && bytes[pos - 1] == ' '.ord)
                verbatim = false
              end
            end
            if tag_end >= 0
              last = bytes[tag_end - 1]
              if !verbatim || last >= 0x80 || last == '/'.ord || last.unsafe_chr.ascii_whitespace?
                io = output ||= String::Builder.new(n)
                io.write(bytes[copied, i - copied])
                emit_collapsed_tag(io, bytes, i, tag_end)
                copied = tag_end + 1
              end
              i = tag_end + 1
              next
            end
          end
          if bytes[i] == '\n'.ord
            # Only text reaches this branch. Whitespace before a newline
            # in a quoted attribute belongs to the value. Keep CR in CRLF.
            stop = trim_lines ? line_content_end(bytes, i) : i
            blank = stop > 0 && bytes[stop - 1] == '\n'.ord
            if stop < i || blank
              io = output ||= String::Builder.new(n)
              io.write(bytes[copied, stop - copied])
              copied = blank ? i + 1 : i
            end
          end
          i += 1
        end
        stop = trim_lines ? line_content_end(bytes, n) : n
        return html.byte_slice(0, stop) unless output
        output.write(bytes[copied, stop - copied])
        output.to_s
      end

      private def line_content_end(bytes : Bytes, stop : Int32) : Int32
        while stop > 0 && (bytes[stop - 1] == ' '.ord || bytes[stop - 1] == '\t'.ord)
          stop -= 1
        end
        stop
      end

      # The byte immediately following `<` must look like the start of
      # a real tag name or a closing tag. We deliberately exclude `!`
      # (DOCTYPE / declarations) and `?` (processing instructions).
      private def tag_start_byte?(b : UInt8) : Bool
        return true if (b >= 'a'.ord && b <= 'z'.ord) || (b >= 'A'.ord && b <= 'Z'.ord)
        b == '/'.ord
      end

      # Scan forward from `start` (pointing at `<`) to the matching
      # `>` while respecting single- and double-quoted attribute
      # values. Returns the index of the closing `>` or -1 if the
      # tag is unterminated (in which case the caller falls back to
      # emitting the byte literally and continues).
      private def find_tag_end(bytes : Bytes, start : Int32, n : Int32) : Int32
        scan_tag(bytes, start, n) { }
      end

      # Walk the tag opening at `bytes[start]` (`<`) the way an HTML
      # tokenizer reads its attributes, yielding each index after the `<`
      # with whether that byte is part of a quoted value and whether it is
      # part of an unquoted one, and return the
      # index of the closing `>` (-1 when unterminated). As in HTML, a quote
      # opens a value only where a value starts, right after `=`: the
      # apostrophe in `alt=Bob's` or `title=it's` is part of an unquoted
      # value. Toggling on every quote paired that apostrophe with the next
      # one in the document, so the "tag" ran on over the following markup
      # and the real quoted values in it were collapsed as tag whitespace
      # (`title='x > y'` became `title='x> y'`).
      private def scan_tag(bytes : Bytes, start : Int32, n : Int32, &) : Int32
        i = start + 1
        quote = 0_u8
        after_eq = false
        unquoted = false
        while i < n
          b = bytes[i]
          if quote != 0_u8
            yield i, true, false
            quote = 0_u8 if b == quote
          elsif b == '>'.ord
            return i
          else
            ws = intertoken_ws?(b)
            if unquoted
              unquoted = !ws
            elsif after_eq
              if b == '"'.ord || b == '\''.ord
                quote = b
              elsif !ws
                unquoted = true
              end
              after_eq = ws
            elsif b == '='.ord
              after_eq = true
            end
            yield i, quote != 0_u8, unquoted
          end
          i += 1
        end
        -1
      end

      # Write the tag at `bytes[start..tag_end]` to `io` with internal
      # whitespace collapsed. The tag-name run is copied verbatim;
      # then we collapse whitespace between attributes, preserve
      # quoted values, and strip any trailing whitespace before the
      # final `>` (or `/>` for self-closing).
      private def emit_collapsed_tag(io : IO, bytes : Bytes, start : Int32, tag_end : Int32) : Nil
        # Buffer the tag body (minus the closing `>`) into a slice so
        # we can collapse and trim, then emit `>` at the end.
        # We can't easily trim trailing whitespace from an already-
        # written IO, so do it in a local buffer.
        slash_ends_unquoted = false
        body = String.build(tag_end - start + 1) do |buf|
          # `<` and the tag name are copied as they are (neither holds
          # whitespace); in the attribute area whitespace collapses outside
          # quoted values.
          buf.write_byte(bytes[start])
          last_was_space = false
          last_unquoted = false
          scan_tag(bytes, start, tag_end + 1) do |i, quoted, unquoted|
            b = bytes[i]
            if !quoted && (b == ' '.ord || b == '\t'.ord || b == '\n'.ord || b == '\r'.ord)
              unless last_was_space
                buf.write_byte(' '.ord.to_u8)
                last_was_space = true
              end
            else
              if b == '/'.ord && !quoted
                # The tokenizer's own state, not the value's last character:
                # `alt=x'` is unquoted although it ends in a quote.
                slash_ends_unquoted = last_unquoted && !unquoted
              end
              last_unquoted = unquoted
              buf.write_byte(b)
              last_was_space = false
            end
          end
        end
        # Drop trailing whitespace before the `>`. For self-closing
        # tags `<br />` the `/` is the last byte of `body`; we then
        # also strip the single space we inserted between the
        # attributes and the `/` so the output is `<br/>`. `rchop`
        # is suffix-equality (byte-safe), so it works even when
        # the byte preceding the `" /"` is part of a multi-byte
        # UTF-8 sequence inside a quoted attribute value.
        # The space is kept when it is what ends an UNQUOTED value
        # (`<link href=/favicon.ico />`): `href=/favicon.ico/` makes the
        # slash part of the URL (a 404). A quoted value, a bare attribute
        # name or the tag name is ended by its own syntax, so `<br />` →
        # `<br/>` and `alt="x" />` → `alt="x"/>` stay safe.
        body = body.rstrip
        if body.ends_with?(" /") && !slash_ends_unquoted
          body = body.rchop(" /") + "/"
        end
        io << body
        io.write_byte('>'.ord.to_u8)
      end
    end
  end
end
