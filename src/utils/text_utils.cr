# Text utility functions for common string operations
#
# Provides reusable text processing utilities:
# - slugify: Convert text to URL-friendly slugs
# - escape_xml: Escape XML special characters

require "digest/sha1"
require "html"
require "uri"
require "./byte_scan"

module Hwaro
  module Utils
    module TextUtils
      extend self

      # ASCII delimiters never split a UTF-8 sequence. Yield byte offsets
      # so consumers can slice candidates without rescanning the prefix.
      def each_srcset_url(value : String, & : Int32, Int32 ->) : Nil
        bytes = value.to_slice
        n = bytes.size
        i = 0
        while i < n
          while i < n && (bytes[i].unsafe_chr.ascii_whitespace? || bytes[i] === ',')
            i += 1
          end
          break if i >= n
          start = i
          while i < n && !bytes[i].unsafe_chr.ascii_whitespace?
            i += 1
          end
          stop = i
          if bytes[stop - 1] === ','
            while stop > start && bytes[stop - 1] === ','
              stop -= 1
            end
            yield start, stop if stop > start
            next
          end
          yield start, stop
          depth = 0
          while i < n
            c = bytes[i]
            i += 1
            if c === '('
              depth += 1
            elsif c === ')'
              depth -= 1 if depth > 0
            elsif c === ',' && depth == 0
              break
            end
          end
        end
      end

      def srcset_byte_spans(value : String) : Array({Int32, Int32})
        spans = [] of {Int32, Int32}
        each_srcset_url(value) { |start, stop| spans << {start, stop} }
        spans
      end

      # Keep character offsets for callers that slice with String#[].
      # Advance a single reader instead of recounting each URL's prefix.
      def srcset_url_spans(value : String) : Array({Int32, Int32})
        spans = srcset_byte_spans(value)
        return spans if value.ascii_only? || spans.empty?

        reader = Char::Reader.new(value)
        offset = 0
        spans.map! do |first, last|
          while reader.pos < first
            reader.next_char
            offset += 1
          end
          start = offset
          while reader.pos < last
            reader.next_char
            offset += 1
          end
          {start, offset}
        end
      end

      # Longest error message any console emitter prints on one line.
      #
      # A template error carries Crinja's source excerpt, so a single
      # minified/one-line template turns one failure into a multi-megabyte
      # console line: a 3 MB `{% if %}` line produced a 6 MB log, and in serve
      # mode every rebuild repeated it. The clamp has to be applied by each
      # emitter (rather than inside Logger) because the machine-readable
      # contracts hwaro prints elsewhere are byte-preserved.
      MAX_ERROR_CHARS = 4000

      # A URL, or a command naming some, for a message: without the
      # credentials of `https://user:token@host/…`, which `$VAR` often puts
      # there. A token may hold a raw `/`; `host:8080/@scope` is no token.
      def hide_userinfo(url : String) : String
        url.gsub(/:\/\/(?:[^\/\s]*@|[^\/\s:@]*:(?!\d*+(?:\/|\z))\S*@)/, "://***@")
      end

      # Clamp `message` to `max` CHARACTERS (not bytes — the count is what the
      # suffix reports, and slicing on a character boundary can never split a
      # codepoint in the terminal). Returns the message untouched when it fits,
      # which is every ordinary error.
      def truncate_error(message : String, max : Int32 = MAX_ERROR_CHARS) : String
        # A negative budget is nonsense, but `String#[0, negative]` answers it
        # with `ArgumentError: Negative count` — turning a caller's bad cap
        # into a crash while it was busy REPORTING another error, which is the
        # worst possible moment to raise. Clamp to "keep nothing" instead.
        max = 0 if max < 0
        return message if message.size <= max
        "#{message[0, max]}… (truncated, #{message.size} characters)"
      end

      # `text` in Unicode normalization form C (precomposed Hangul and Latin).
      # ASCII, the common case, is returned as is. Search indexes store NFC
      # because that is what a keyboard types, whatever form the page was
      # saved in (macOS tools and copy-paste from file names produce NFD).
      def nfc(text : String) : String
        text.ascii_only? ? text : text.unicode_normalize(:nfc)
      end

      # The grapheme-cluster boundary (a CHARACTER index) nearest to `idx` that
      # does not lie after it: a cut there never separates a base from its
      # combining marks, the parts of a ZWJ emoji / flag / skin-tone sequence,
      # a variation selector, or Hangul conjoining jamo. Every shortening of
      # user text (`truncate`, feed/search/meta excerpts, OG lines) goes
      # through here so the unit is one thing site-wide. When the first
      # cluster alone is longer than `idx` the cluster is kept whole (one
      # cluster is the smallest piece that can be shown). ASCII text is
      # returned untouched without iterating.
      def cluster_cut(text : String, idx : Int32) : Int32
        return idx if idx <= 0 || idx >= text.size
        if text.ascii_only?
          # CR LF is the one ASCII pair that is a single cluster.
          return text.byte_at(idx - 1) == 13_u8 && text.byte_at(idx) == 10_u8 ? idx - 1 : idx
        end
        chars = 0
        text.each_grapheme do |g|
          n = g.size
          return chars if chars + n > idx && chars > 0
          return chars + n if chars + n > idx
          chars += n
          return chars if chars == idx
        end
        idx
      end

      # `text[0, count]`, moved back to a cluster boundary (`cluster_cut`),
      # and with any bidi override/embedding/isolate the cut left open closed
      # again so it cannot reorder the ellipsis or the text that follows.
      def safe_prefix(text : String, count : Int32) : String
        return text if count >= text.size
        head = text[0, cluster_cut(text, count)]
        head.ascii_only? ? head : close_bidi(head)
      end

      # Append the terminators for bidi controls still open at the end of `s`.
      def close_bidi(s : String) : String
        stack = nil
        s.each_char do |c|
          case c
          when '‪', '‫', '‭', '‮' then (stack ||= [] of Char) << '‬'
          when '⁦', '⁧', '⁨'      then (stack ||= [] of Char) << '⁩'
          when '‬'                then stack.try(&.pop?)
          when '⁩'
            if st = stack
              while (top = st.pop?) && top != '⁩'
              end
            end
          end
        end
        return s if stack.nil? || stack.empty?
        String.build do |io|
          io << s
          stack.reverse_each { |c| io << c }
        end
      end

      # Display names for common language codes, used by scaffold configs
      # for `--include-multilingual`. Unknown codes fall back to upcase.
      LANGUAGE_DISPLAY_NAMES = {
        "en" => "English",
        "ko" => "한국어",
        "ja" => "日本語",
        "zh" => "中文",
        "es" => "Español",
        "fr" => "Français",
        "de" => "Deutsch",
        "pt" => "Português",
        "ru" => "Русский",
        "it" => "Italiano",
        "nl" => "Nederlands",
        "pl" => "Polski",
        "vi" => "Tiếng Việt",
        "th" => "ไทย",
        "ar" => "العربية",
        "hi" => "हिन्दी",
      }

      def language_display_name(code : String) : String
        LANGUAGE_DISPLAY_NAMES[code.downcase]? || code.upcase
      end

      # Strip a leading UTF-8 byte order mark.
      #
      # Windows editors (Notepad, PowerShell `>` redirection, "UTF-8 with BOM"
      # in VS Code) prepend U+FEFF. Every parser hwaro hands file text to
      # anchors on the first character — the front matter fences (`\A\+\+\+`,
      # `\A---`, a leading `{`), TOML's first token, JSON's first token — so a
      # BOM silently turns front matter into body text and makes config.toml
      # and data files unparseable. Strip it once at the point of read.
      def strip_bom(content : String) : String
        content.lchop('\uFEFF')
      end

      # A taxonomy term as the build identifies it: stripped and NFC-normalised.
      # macOS filenames, IMEs and the clipboard produce NFD text, and `slugify`
      # drops the combining marks of an NFD `\u00E9` (so `/tags/cafe/` next to
      # `/tags/caf\u00E9/`) while NFD and NFC Hangul share one directory on APFS \u2014
      # visually identical tags must be one term. NFC is the identity for ASCII.
      def normalize_term(term : String) : String
        term = term.strip
        term.ascii_only? ? term : term.unicode_normalize(:nfc)
      end

      # Remove terminal control characters (ANSI escapes, CR, BEL, \u2026) plus the
      # Unicode line/paragraph separators.
      #
      # Titles, tags and link targets come from semi-trusted content \u2014 a docs
      # or blog PR \u2014 and end up printed to a maintainer's terminal by the
      # `tool` reports. Raw escape bytes there can repaint or spoof the
      # console, and they wreck column alignment even when benign.
      #
      # Scope is deliberately Cc only. `Char#control?` is ALSO true for the Cf
      # format category, and stripping that mangles real words: U+200C ZWNJ
      # turns Persian `\u0645\u06cc\u200c\u0631\u0648\u062f` into the different word `\u0645\u06cc\u0631\u0648\u062f`, U+200D ZWJ
      # splits `\ud83d\udc68\u200d\ud83d\udc69\u200d\ud83d\udc67` into three separate people, and dropping U+200F RLM
      # flips where punctuation lands in a Hebrew line. Those codepoints are
      # invisible, not dangerous \u2014 they carry no cursor movement \u2014 so they
      # stay. Apply this at the RENDER layer only; a model or JSON payload
      # must keep the author's bytes intact.
      def strip_control(s : String) : String
        return s unless s.each_char.any? { |c| strippable_control?(c) }
        s.gsub { |c| strippable_control?(c) ? "" : c }
      end

      # C0 (U+0000\u2013001F), DEL + C1 (U+007F\u2013009F), and the LINE/PARAGRAPH
      # SEPARATORs, which terminals treat as line breaks.
      private def strippable_control?(c : Char) : Bool
        ord = c.ord
        ord <= 0x1F || (0x7F <= ord <= 0x9F) || ord == 0x2028 || ord == 0x2029
      end

      # Codepoint ranges that occupy two terminal columns: East Asian Wide (W)
      # and Fullwidth (F) per UAX #11, plus the emoji blocks terminals render
      # double-width. Ascending and non-overlapping, so `wide_char?` can stop
      # as soon as a range starts past the codepoint. Anything outside is one
      # column.
      WIDE_RANGES = [
        0x1100..0x115F,   # Hangul Jamo initial consonants
        0x231A..0x231B,   # ⌚ ⌛
        0x2329..0x232A,   # 〈 〉
        0x23E9..0x23EC,   # ⏩–⏬
        0x23F0..0x23F0,   # ⏰
        0x23F3..0x23F3,   # ⏳
        0x25FD..0x25FE,   # ◽ ◾
        0x2614..0x2615,   # ☔ ☕
        0x2648..0x2653,   # zodiac
        0x267F..0x267F,   # ♿
        0x2693..0x2693,   # ⚓
        0x26A1..0x26A1,   # ⚡
        0x26AA..0x26AB,   # ⚪ ⚫
        0x26BD..0x26BE,   # ⚽ ⚾
        0x26C4..0x26C5,   # ⛄ ⛅
        0x26CE..0x26CE,   # ⛎
        0x26D4..0x26D4,   # ⛔
        0x26EA..0x26EA,   # ⛪
        0x26F2..0x26F3,   # ⛲ ⛳
        0x26F5..0x26F5,   # ⛵
        0x26FA..0x26FA,   # ⛺
        0x26FD..0x26FD,   # ⛽
        0x2705..0x2705,   # ✅
        0x270A..0x270B,   # ✊ ✋
        0x2728..0x2728,   # ✨
        0x274C..0x274C,   # ❌
        0x274E..0x274E,   # ❎
        0x2753..0x2755,   # ❓–❕
        0x2757..0x2757,   # ❗
        0x2795..0x2797,   # ➕–➗
        0x27B0..0x27B0,   # ➰
        0x27BF..0x27BF,   # ➿
        0x2B1B..0x2B1C,   # ⬛ ⬜
        0x2B50..0x2B50,   # ⭐
        0x2B55..0x2B55,   # ⭕
        0x2E80..0x303E,   # CJK radicals, Kangxi, CJK symbols & punctuation
        0x3041..0x33FF,   # Hiragana, Katakana, Bopomofo, Hangul compat, CJK compat
        0x3400..0x4DBF,   # CJK unified ideographs extension A
        0x4E00..0x9FFF,   # CJK unified ideographs
        0xA000..0xA4CF,   # Yi syllables & radicals
        0xA960..0xA97F,   # Hangul Jamo extended-A
        0xAC00..0xD7A3,   # Hangul syllables
        0xD7B0..0xD7C6,   # Hangul Jamo extended-B (vowels)
        0xD7CB..0xD7FB,   # Hangul Jamo extended-B (trailing consonants)
        0xF900..0xFAFF,   # CJK compatibility ideographs
        0xFE10..0xFE19,   # Vertical forms
        0xFE30..0xFE6F,   # CJK compatibility & small form variants
        0xFF00..0xFF60,   # Fullwidth ASCII variants
        0xFFE0..0xFFE6,   # Fullwidth signs
        0x16FE0..0x16FE4, # Tangut/Nushu marks
        0x17000..0x18AFF, # Tangut
        0x1B000..0x1B12F, # Kana supplement / extended
        0x1F004..0x1F004, # 🀄
        0x1F0CF..0x1F0CF, # 🃏
        0x1F18E..0x1F18E, # 🆎
        0x1F191..0x1F19A, # 🆑–🆚
        0x1F200..0x1F2FF, # Enclosed ideographic supplement (🈚 …)
        0x1F300..0x1F64F, # Misc symbols & pictographs, emoticons
        0x1F680..0x1F6FF, # Transport & map symbols
        0x1F7E0..0x1F7EB, # 🟠–🟫 coloured shapes
        0x1F900..0x1F9FF, # Supplemental symbols & pictographs
        0x1FA70..0x1FAFF, # Symbols & pictographs extended-A (🩴 …)
        0x20000..0x2FFFD, # CJK extension B and beyond
        0x30000..0x3FFFD,
      ]

      # Emoji modifiers (Fitzpatrick skin tones). They are category So, not a
      # combining mark, but they recolour the preceding emoji rather than
      # adding a cell: `👍🏽` renders in two columns, not four.
      SKIN_TONE_RANGE = 0x1F3FB..0x1F3FF

      # Zero-width joiner. `👨‍👩‍👧` is three wide emoji plus two joiners but
      # renders as a single two-column glyph, so a joiner makes the codepoint
      # that follows it contribute nothing.
      ZWJ = 0x200D

      # How many terminal columns a string occupies.
      #
      # `String#size` counts codepoints, which is the wrong unit for padding a
      # column: a Hangul or CJK title renders twice as wide as its codepoint
      # count, a combining mark renders in the previous cell, and a control
      # byte renders as nothing — so `ljust` left every table row after a
      # non-ASCII cell visibly misaligned.
      #
      # Printable ASCII returns exactly `size`, so ASCII-only output — every
      # existing table — is unchanged. A TAB is deliberately counted as one
      # column (what `ljust` charged it) rather than zero: its real width
      # depends on the terminal's tab stops, and one keeps the "ASCII measures
      # like `String#size`" invariant total rather than only-for-printable.
      def display_width(s : String) : Int32
        return s.bytesize if printable_ascii?(s)

        width = 0
        joined = false
        s.each_char do |c|
          ord = c.ord

          if ord == ZWJ
            joined = true
            next
          end

          next if SKIN_TONE_RANGE.includes?(ord)
          # `Char#control?` covers Cc *and* Cf, so ZWSP / RLM / BOM are zero
          # too; `mark?` covers combining marks and variation selectors. Both
          # are correct for WIDTH even though `strip_control` deliberately
          # keeps Cf — an invisible character occupies no column either way.
          next if ord == 0x2028 || ord == 0x2029
          next if (c.control? && ord != 0x09) || c.mark?

          wide = wide_char?(c)
          # A joiner merges the following EMOJI into the preceding glyph
          # (`👨‍👩‍👧` is one two-column cluster). It does not merge ordinary
          # letters: `a‍b` still renders as two characters, so only a wide
          # codepoint is absorbed.
          if joined
            joined = false
            next if wide
          end

          width += wide ? 2 : 1
        end
        width
      end

      # Widest padding run `pad_display` will emit. Far past any real terminal,
      # so alignment is unaffected; it only bounds a nonsense width.
      MAX_PAD_COLUMNS = 10_000

      # Left-align `s` in a field `width` terminal columns across. The
      # display-width counterpart of `String#ljust`; identical to it for
      # ASCII-only input.
      def pad_display(s : String, width : Int32) : String
        # Int64 subtraction: `width - display_width(s)` overflows Int32 for a
        # width near either extreme (a terminal width read as Int32::MIN, a
        # column computed from a pathological label), and `String#*` then gets
        # a negative or absurd count. Both raise out of a pure FORMATTING
        # helper. Cap the padding at a full screen's worth instead.
        pad = width.to_i64 - display_width(s).to_i64
        return s unless pad > 0
        "#{s}#{" " * pad.clamp(0_i64, MAX_PAD_COLUMNS.to_i64)}"
      end

      # Space through `~`: one byte, one codepoint, one column each — the
      # overwhelmingly common case, and the one that must stay exact.
      private def printable_ascii?(s : String) : Bool
        s.each_byte { |b| return false if b < 0x20 || b > 0x7E }
        true
      end

      # `WIDE_RANGES` is ascending and disjoint, so the scan can stop at the
      # first range that begins past `ord` instead of testing all of them.
      private def wide_char?(c : Char) : Bool
        ord = c.ord
        return false if ord < 0x1100
        WIDE_RANGES.each do |range|
          return false if range.begin > ord
          return true if range.includes?(ord)
        end
        false
      end

      # Count words the way the build does.
      #
      # Single pass: skip HTML tags, and treat Markdown punctuation as a
      # separator rather than a word so `## Heading` counts one word and a
      # table row's pipes count none. This is the single source of truth
      # behind both `page.word_count` / `page.reading_time` and
      # `hwaro tool stats`, which previously split on whitespace alone and
      # reported ~30% more words than the site itself rendered.
      #
      # Chinese and Japanese are written without spaces, so each Han,
      # Hiragana or Katakana character counts as one word (Hangul keeps
      # space-based counting: Korean separates words with spaces). Any
      # Unicode whitespace (NBSP, U+3000 ideographic space) splits words.
      def count_words(text : String) : Int32
        count_words_and_cjk(text)[0]
      end

      # `{words, cjk}`: the `count_words` total, and how many of those words
      # are single Han/Kana characters (reading time weighs them apart).
      def count_words_and_cjk(text : String) : {Int32, Int32}
        # Count word starts in plain ASCII without first scanning for
        # Unicode and angle brackets. At the first byte needing stateful
        # handling, carry the current word into the general scanner.
        bytes = text.to_slice
        size = bytes.size
        pos = count = 0
        previous_break = 1_u8
        while pos < size
          boundary = WORD_BYTE_KIND[bytes.unsafe_fetch(pos)]
          break if boundary == 2
          # A word starts on a 1 (separator) -> 0 (text) transition.
          count += previous_break & (boundary ^ 1_u8)
          previous_break = boundary
          pos += 1
        end
        return {count, 0} if pos == size

        in_tag = false
        in_word = previous_break == 0
        cjk = 0

        last_comment_close = nil.as(Int32?)
        looked_for_comment_close = false

        # Byte-indexed: every character this pass acts on by value is ASCII
        # (`<`, `>`, whitespace, Markdown punctuation), so only a non-ASCII
        # lead byte is decoded. Decoding every character of an English page
        # just to learn it is a letter was ~10 % of a prose-heavy cold build.
        while pos < size
          byte = bytes.unsafe_fetch(pos)
          width = 1
          if byte < 0x80
            char = byte.unsafe_chr
          else
            reader = Char::Reader.new(text, pos)
            char = reader.current_char
            width = reader.current_char_width
          end
          if char == '<'
            # Only enter tag mode for a real HTML tag start (`<a`, `</p`, `<!--`)
            # that is actually closed. A bare `<` in prose/math ("n < 1000",
            # "if 0 < x", "a<b", "i<n;") is a literal less-than, not a tag \u2014
            # treating it as one set in_tag with no closing `>` and swallowed
            # the rest of the document, collapsing the count. The closer must
            # come before the next `<` (a tag may span lines); a comment needs
            # a `-->` somewhere after it. Each `<` scans only up to the next
            # `<`, so the whole pass stays linear.
            # The next BYTE is enough: a non-ASCII lead byte is none of these.
            nxt = pos + 1 < size ? bytes.unsafe_fetch(pos + 1).unsafe_chr : '\0'
            if nxt.ascii_letter? || nxt == '/' || nxt == '!'
              start = pos
              if nxt == '!' && bytes.size >= start + 4 && bytes[start + 2] === '-' && bytes[start + 3] === '-'
                unless looked_for_comment_close
                  looked_for_comment_close = true
                  i = bytes.size - 3
                  while i >= 0
                    if bytes[i] === '-' && bytes[i + 1] === '-' && bytes[i + 2] === '>'
                      last_comment_close = i
                      break
                    end
                    i -= 1
                  end
                end
                in_tag = true if (close = last_comment_close) && close >= start + 4
              else
                scan = start + 1
                while scan < bytes.size && bytes[scan] != '<'.ord && bytes[scan] != '>'.ord
                  scan += 1
                end
                in_tag = true if scan < bytes.size && bytes[scan] == '>'.ord
              end
            end
            in_word = false
          elsif char == '>'
            in_tag = false
          elsif !in_tag
            if byte >= 0x80 && cjk_word_char?(char)
              count += 1
              cjk += 1
              in_word = false
            elsif byte < 0x80 ? WORD_BYTE_KIND.unsafe_fetch(byte) == 1 : (char.whitespace? || cjk_punctuation?(char))
              in_word = false
            else
              count += 1 unless in_word
              in_word = true
            end
          end
          pos += width
        end

        {count, cjk}
      end

      # 0 = word byte, 1 = separator, 2 = HTML or UTF-8 handling.
      private WORD_BYTE_KIND = begin
        table = StaticArray(UInt8, 256).new(0_u8)
        " \t\n\v\f\r#*_`[]()~|".each_byte { |byte| table[byte] = 1_u8 }
        table['<'.ord] = table['>'.ord] = 2_u8
        (128..255).each { |byte| table[byte] = 2_u8 }
        table
      end

      # Han ideographs (with 々〆〇), Hiragana and Katakana (incl. halfwidth).
      private def cjk_word_char?(c : Char) : Bool
        ord = c.ord
        return false if ord < 0x3005
        (0x3005 <= ord <= 0x3007) || (0x3040 <= ord <= 0x30FF) || (0x31F0 <= ord <= 0x31FF) ||
          (0x3400 <= ord <= 0x4DBF) || (0x4E00 <= ord <= 0x9FFF) || (0xF900 <= ord <= 0xFAFF) ||
          (0xFF66 <= ord <= 0xFF9F) || (0x20000 <= ord <= 0x3FFFF)
      end

      # CJK punctuation (。、「」) and fullwidth punctuation (，！？（）)
      # separate words like ASCII whitespace; fullwidth letters and digits
      # stay word characters.
      private def cjk_punctuation?(c : Char) : Bool
        ord = c.ord
        return false if ord < 0x3000
        (ord <= 0x303F) || (0xFF00 <= ord <= 0xFF65 && !c.alphanumeric?)
      end

      # Convert text to a URL-friendly slug
      #
      # Supports Unicode characters (CJK, Hangul, etc.) in addition to ASCII.
      #
      # Examples:
      #   slugify("Hello World!")  # => "hello-world"
      #   slugify("My Blog Post")  # => "my-blog-post"
      #   slugify("한글 제목")      # => "한글-제목"
      #   slugify("CJK 테스트!")   # => "cjk-테스트"
      #   slugify("日本語　テスト") # => "日本語-テスト"  (U+3000)
      #   slugify("CI/CD")         # => "ci-cd"
      #   slugify("보안—우회")      # => "보안-우회"  (em dash)
      #
      def slugify(text : String) : String
        # Single-pass: directly emit hyphens for separators, collapsing runs.
        # Avoids intermediate String allocation + regex gsub.
        # NFC first: macOS file names and copy-paste often carry NFD text, and
        # "cafe\u0301" must land on the same slug as "café".
        return ascii_slug(text) if text.ascii_only?
        text = text.unicode_normalize(:nfc)
        String.build(text.bytesize) do |io|
          last_was_sep = true # suppress leading hyphen
          prev = ' '
          # Separator test is `whitespace?`, not `ascii_whitespace?`: the
          # ideographic space U+3000 is the ordinary word separator in CJK
          # titles, and an `&nbsp;` in a title decodes to U+00A0. Neither is
          # a letter, so the old test dropped them entirely and welded the
          # surrounding words together ("日本語　テスト" → "日本語テスト").
          text.each_char do |char|
            if char.ascii_letter? || char.ascii_number?
              io.write_byte(char.downcase.ord.to_u8)
              last_was_sep = false
            elsif char.whitespace? || char == '-' || char == '_' || slug_separator?(char)
              unless last_was_sep
                io << '-'
                last_was_sep = true
              end
            elsif cjk_char?(char) || unicode_letter?(char) || (word_mark?(char) && (prev.alphanumeric? || word_mark?(prev)))
              # Combining marks (vowel signs, virama, tone marks) are part of
              # the word they follow. One after a dropped character has
              # nothing to attach to.
              io << char.downcase
              last_was_sep = false
            end
            # All other characters (punctuation, symbols) are dropped
            prev = char
          end
          # Runs collapse to one separator, so trim it before finalizing.
          io.chomp!('-'.ord.to_u8)
        end
      end

      # Fold case and classify separators once for the ASCII subset.
      # A zero entry drops punctuation without breaking a word.
      private ASCII_SLUG = StaticArray(UInt8, 128).new do |byte|
        char = byte.unsafe_chr
        if char.ascii_letter? || char.ascii_number?
          char.downcase.ord.to_u8
        elsif char.whitespace? || char == '-' || char == '_' || char == '/' || char == '\\'
          '-'.ord.to_u8
        else
          0_u8
        end
      end

      private def ascii_slug(text : String) : String
        String.build(text.bytesize) do |io|
          separator = true
          text.each_byte do |byte|
            mapped = ASCII_SLUG[byte]
            next if mapped == 0 || (separator && mapped == '-'.ord)
            io.write_byte(mapped)
            separator = mapped == '-'.ord
          end
          io.chomp!('-'.ord.to_u8)
        end
      end

      # Punctuation that joins two words WITHOUT surrounding spaces and so
      # must become a hyphen rather than vanish. Dropping these welded the
      # words together: "CI/CD" → "cicd", "security/xss" → "securityxss",
      # "보안—우회" → "보안우회" — while every slug convention (and Hwaro's own
      # `Creator.slugify` for filenames) separates them ("ci-cd").
      # Deliberately narrow: slash, backslash, and the Unicode dash block
      # (hyphen U+2010 … horizontal bar U+2015) plus minus sign U+2212.
      # Other punctuation ('.', '&', apostrophes, …) keeps the historical
      # drop behavior so existing heading anchors and term URLs don't move.
      private def slug_separator?(char : Char) : Bool
        char == '/' || char == '\\' || char.in?('‐'..'―') || char == '−'
      end

      # Longest slug `safe_slugify` returns, in bytes.
      #
      # A taxonomy term becomes one path segment (`public/tags/<slug>/`), and
      # nothing bounded it: pasting a phrase into `tags` produced a 300-byte
      # directory name and the build died at the first mkdir with ENAMETOOLONG.
      # The two filesystem limits that matter disagree on their UNIT — ext4
      # caps a name at 255 bytes, APFS at 255 characters — which is why a
      # 264-byte / 88-character Korean tag builds on macOS but not on Linux. A
      # byte bound satisfies both, because a string's character count is never
      # greater than its byte count.
      #
      # The bound is set as close to 255 as the `-N` disambiguation suffix
      # `disambiguated_slugs` may append allows (10 bytes of headroom, enough
      # for `-999999999`), deliberately NOT lower: a slug of 201..245 bytes
      # publishes fine on every mainstream filesystem, so a tighter cap would
      # silently move the URL of a term that works today — `page.url`, the
      # sitemap `<loc>`, the feeds and every `get_taxonomy_url` link with it —
      # and 404 anything already indexed. Only terms that could not have been
      # written at all are rewritten.
      MAX_SLUG_BYTES = 245

      # Hex characters of the term digest appended to a truncated slug — enough
      # that two terms sharing a long prefix keep separate URLs.
      SLUG_DIGEST_CHARS = 8

      # Like `slugify` but never returns "" and never exceeds `MAX_SLUG_BYTES`.
      # An all-symbol/emoji input (e.g. a tag of "!!!" or "🎉") slugifies to "",
      # which would make distinct terms collide onto the same URL/output path
      # and create a `//` path segment. Falls back to a deterministic, stable
      # token derived from the input's UTF-8 bytes so distinct inputs stay
      # distinct and the slug is identical across builds (unlike `String#hash`,
      # which is per-process seeded).
      def safe_slugify(text : String) : String
        s = slugify(text)
        # Two hex characters per input byte, so this fallback is the *longer*
        # of the two paths for a long emoji-only term — it needs bounding too.
        s = "term-#{text.to_slice.hexstring}" if s.empty?
        bound_slug(s, text)
      end

      # Cap `slug` at `MAX_SLUG_BYTES`, keeping distinct terms on distinct URLs.
      #
      # Truncating alone would fold every term sharing a long prefix onto one
      # slug — two tags silently rendering as one page — so the kept head is
      # followed by a digest of the WHOLE source term. SHA-1 is an identifier
      # here, not a security primitive; what it buys is determinism across
      # runs, processes and platforms, which `String#hash` (per-process seeded)
      # does not give. That matters because this is the single source of truth
      # for term slugs: bounding here means the on-disk path, `page.url`, the
      # sitemap, the feeds and the `get_taxonomy_url` helper all shorten
      # together. Bounding at the filesystem layer instead would leave every
      # generated link pointing at the un-truncated path — a site of dead
      # links, worse than the crash.
      #
      # Slugs at or under the bound — every term on every existing site — are
      # returned untouched, so no published URL moves.
      # True when `safe_slugify(term)` had to shorten the term to fit
      # `MAX_SLUG_BYTES`, i.e. its published URL is not derived from the whole
      # term. `safe_slugify` itself is called many times per term (index links,
      # term pages, template helpers), so it must stay silent; callers that
      # enumerate the term set ONCE per build use this to warn exactly once.
      def slug_truncated?(term : String) : Bool
        s = slugify(term)
        s = "term-#{term.to_slice.hexstring}" if s.empty?
        s.bytesize > MAX_SLUG_BYTES
      end

      # Other generated file names (OG images) bound theirs with a tighter
      # *max_bytes* that leaves room for their extension.
      def bound_slug(slug : String, source : String, max_bytes : Int32 = MAX_SLUG_BYTES) : String
        return slug if slug.bytesize <= max_bytes

        suffix = "-#{Digest::SHA1.hexdigest(source)[0, SLUG_DIGEST_CHARS]}"
        head = truncate_bytes(slug, max_bytes - suffix.bytesize)
        # The cut can land right after a separator ("...-word-"); dropping it
        # keeps the result shaped like any other slug, which never ends in "-".
        "#{head.rstrip('-')}#{suffix}"
      end

      # Longest prefix of `s` that fits in `max_bytes`, cut on a character
      # boundary. Slicing UTF-8 at an arbitrary byte offset would leave half a
      # codepoint in a directory name and in every link that points at it, so
      # the width of each character is charged whole or not at all.
      private def truncate_bytes(s : String, max_bytes : Int32) : String
        kept = 0
        s.each_char do |char|
          width = char.bytesize
          break if kept + width > max_bytes
          kept += width
        end
        s.byte_slice(0, kept)
      end

      # Map a set of terms to UNIQUE slugs. Distinct terms can slugify to the
      # same value ("C++"/"C#" → "c", "Hello World"/"hello-world" → "hello-world");
      # on a clash the later term (in sorted order) gets a numeric suffix, and the
      # candidate is re-checked so it never collides with another generated slug or
      # a real term whose base slug already ends in "-2". Sorting makes the result
      # deterministic across builds regardless of input order.
      #
      # This is the single source of truth for taxonomy term slugs: the taxonomy
      # generator (term-page paths + index links) and the `get_taxonomy` /
      # `get_taxonomy_url` template helpers must all run terms through here so the
      # links they emit point at the pages that were actually written.
      #
      # Bases arrive already capped by `safe_slugify`; the few bytes a `-N`
      # suffix adds on top are what `MAX_SLUG_BYTES`' headroom under 255 is for.
      def disambiguated_slugs(terms : Array(String)) : Hash(String, String)
        slug_map = Hash(String, String).new(initial_capacity: terms.size)
        used = Set(String).new(terms.size)
        # Distinct terms can normalize to one slug. Already claimed
        # suffixes never become available during this pass.
        suffixes = Hash(String, Int32).new(2)
        terms.sort.each do |term|
          base = safe_slugify(term)
          slug = base
          unless used.add?(slug)
            n = suffixes[base]
            loop do
              slug = "#{base}-#{n}"
              n += 1
              break if used.add?(slug)
            end
            suffixes[base] = n
          end
          slug_map[term] = slug
        end
        slug_map
      end

      # Check if a character is a Unicode letter (non-ASCII)
      private def unicode_letter?(char : Char) : Bool
        !char.ascii? && char.letter?
      end

      # Escape XML special characters
      #
      # Escapes: & < > " '
      #
      # Example:
      #   escape_xml("Tom & Jerry")  # => "Tom &amp; Jerry"
      #   escape_xml("<script>")     # => "&lt;script&gt;"
      #
      def escape_xml(text : String) : String
        # Fast path: most inputs (URLs, slug-like titles, dates) contain none
        # of the XML special chars, so the loop below would just copy bytes
        # into a fresh String.build. Bailing out here saves an allocation
        # per call — this function is on the per-page hot path for sitemaps,
        # feeds, and llms.txt, so the savings stack up on large builds.
        return text unless contains_xml_special?(text)
        String.build(text.bytesize) { |io| escape_xml(text, io) }
      end

      # Write unmodified spans in bulk. RSS descriptions are HTML text
      # inside XML, so only &, < and > need a second layer of escaping.
      def escape_xml(text : String, io : IO, *, html_text : Bool = false) : Nil
        # The previous character walk replaced malformed UTF-8. The
        # string fast path passes it through if nothing needs escaping.
        if html_text && !contains_xml_special?(text)
          io << text
          return
        end
        text = text.scrub unless text.valid_encoding?
        bytes = text.to_slice
        start = 0
        bytes.each_with_index do |b, i|
          replacement = case b
                        when '&'.ord  then html_text ? "&amp;amp;" : "&amp;"
                        when '<'.ord  then html_text ? "&amp;lt;" : "&lt;"
                        when '>'.ord  then html_text ? "&amp;gt;" : "&gt;"
                        when '"'.ord  then "&quot;"
                        when '\''.ord then "&apos;"
                        else
                          next unless xml_illegal?(bytes, i)
                          nil
                        end
          io.write(bytes[start...i]) if start < i
          io << replacement if replacement
          start = i + (b == 0xEF ? 3 : 1)
        end
        io.write(bytes[start..]) if start < bytes.size
      end

      # XML 1.0 forbids C0 controls other than tab, LF and CR, and
      # U+FFFE / U+FFFF. DEL is a legal XML character.
      private def xml_illegal?(bytes : Bytes, i : Int32) : Bool
        case bytes[i]
        when 0x00..0x08, 0x0B, 0x0C, 0x0E..0x1F
          true
        when 0xEF
          i + 2 < bytes.size && bytes[i + 1] == 0xBF && bytes[i + 2] >= 0xBE
        else
          false
        end
      end

      # Most feed bodies are already legal XML character data. Avoid
      # entering the regex engine on every such article.
      def clean_xml_chars(text : String) : String
        bytes = text.to_slice
        return text if text.valid_encoding? && bytes.size.times.none? { |i| xml_illegal?(bytes, i) }
        text.gsub(/[\x00-\x08\x0B\x0C\x0E-\x1F\x{FFFE}\x{FFFF}]/, "")
      end

      # A conservative subset that passes through URL encoding, XML text
      # and Markdown link destinations unchanged. If both parts qualify,
      # writers can append the base and path without allocating a joined URL.
      def plain_url_part?(part : String) : Bool
        # The iterator form of each_byte allocates once per part.
        part.each_byte do |b|
          return false unless b == '/'.ord || b == ':'.ord || URI.unreserved?(b)
        end
        true
      end

      # Percent-encode the path component of a URL for spec-strict XML
      # outputs (sitemap `<loc>`, RSS/Atom `<link>`/`<id>`): the sitemap
      # protocol and RSS require RFC 3986 URIs, so non-ASCII paths like
      # `/posts/한글/` must become `/posts/%ED%95%9C%EA%B8%80/`.
      #
      # The scheme/host prefix (if any) is left untouched, and escapes that are
      # already present are stepped over so pre-encoded URLs don't get
      # double-encoded.
      def encode_url_path(url : String) : String
        if url.ascii_only? && !url.to_slice.index(' '.ord.to_u8)
          start, stop = path_bounds(url)
          return url unless illegal_ascii_in_path?(url, start, stop)
          return encode_path_range(url, start, stop)
        end

        start = 0
        if scheme_end = ByteScan.byte_index(url, "://")
          start = url.to_slice.index('/'.ord.to_u8, scheme_end + 3) || return url
        end
        encode_path_range(url, start, url.bytesize)
      end

      # Byte index where the path of `url` starts and where it ends (before
      # the first `?`/`#`). A scheme/host prefix and a query are not path.
      private def path_bounds(url : String) : {Int32, Int32}
        start = 0
        # `://` only opens an authority when nothing path-like precedes it: a
        # relative URL whose query carries a URL (`/x?u=http://y/z[1]`) has no
        # host, and its query must not be mistaken for a path.
        bytes = url.to_slice
        if (scheme_end = ByteScan.byte_index(url, "://")) && !url.starts_with?('/')
          prefix = bytes[0, scheme_end]
          unless prefix.index('/'.ord.to_u8) || prefix.index('?'.ord.to_u8) || prefix.index('#'.ord.to_u8)
            start = bytes.index('/'.ord.to_u8, scheme_end + 3) || bytes.size
          end
        end
        {start, suffix_start(bytes, start)}
      end

      def without_query_or_fragment(url : String) : String
        stop = suffix_start(url.to_slice)
        stop == url.bytesize ? url : url.byte_slice(0, stop)
      end

      private def suffix_start(bytes : Bytes, start : Int32 = 0) : Int32
        query = bytes.index('?'.ord.to_u8, start) || bytes.size
        bytes[0, query].index('#'.ord.to_u8, start) || query
      end

      # RFC 3986 forbids these ASCII characters in a path, and a `%` that does
      # not start a `%XX` escape. `100%`, `[b]`, `{c}` and `a|b` file names
      # used to reach a sitemap `<loc>` / RSS `<link>` raw, while the same
      # characters beside a non-ASCII one were encoded.
      private def illegal_ascii_in_path?(url : String, start : Int32, stop : Int32) : Bool
        bytes = url.to_slice
        i = start
        while i < stop
          case bytes[i]
          when '"'.ord, '<'.ord, '>'.ord, '['.ord, ']'.ord, '{'.ord, '}'.ord, '|'.ord, '^'.ord, '`'.ord, '\\'.ord
            return true
          when '%'.ord
            return true unless i + 2 < stop && bytes[i + 1].unsafe_chr.hex? && bytes[i + 2].unsafe_chr.hex?
          end
          i += 1
        end
        false
      end

      # Write the unmodified prefix and suffix from the original URL.
      private def encode_path_range(url : String, start : Int32, stop : Int32) : String
        String.build(url.bytesize) do |io|
          io.write(url.to_slice[0, start])
          encode_path_preserving_escapes(io, url.to_slice[start...stop])
          io.write(url.to_slice[stop..])
        end
      end

      # `encode_url_path` for a URL that may carry a `?query` or `#fragment`
      # (an author-written image path such as `/img/사진.png?v=2`): only the
      # part before the first `?`/`#` is encoded, the rest is kept as
      # written. `encode_url_path` alone escaped the delimiters themselves
      # (`…png%3Fv%3D2`, a 404).
      def encode_url_path_keep_query(url : String) : String
        cut = suffix_start(url.to_slice)
        return encode_url_path(url) if cut == url.bytesize
        path = url.byte_slice(0, cut)
        encoded = encode_url_path(path)
        return url if encoded.same?(path)
        String.build do |io|
          io << encoded
          io.write(url.to_slice[cut..])
        end
      end

      # `URI.encode_path`, except that a `%XX` escape already in the input is
      # copied through instead of having its `%` escaped again.
      #
      # The old rule bailed out of encoding entirely at the first escape it
      # saw. That is right for a fully pre-encoded URL, but "contains an
      # escape" is not "is fully escaped": a page whose filename holds both a
      # non-ASCII word and a `#` reaches here as `/posts/한글%23x/`, and
      # passing that straight through emitted raw UTF-8 into a sitemap `<loc>`
      # and an RSS `<link>`, which the sitemap protocol and RFC 3986 forbid.
      # Same for a URL mixing a raw space with an escape (`/a b%20c/`).
      private PATH_HEX = "0123456789ABCDEF"

      private def encode_path_preserving_escapes(io : IO, bytes : Bytes) : Nil
        start = 0
        bytes.each_with_index do |byte, i|
          next if byte == '/'.ord || URI.unreserved?(byte)
          next if byte == '%'.ord && i + 2 < bytes.size &&
                  bytes[i + 1].unsafe_chr.hex? && bytes[i + 2].unsafe_chr.hex?
          io.write(bytes[start...i]) if start < i
          io << '%'
          io.write_byte(PATH_HEX.byte_at(byte >> 4))
          io.write_byte(PATH_HEX.byte_at(byte & 15))
          start = i + 1
        end
        io.write(bytes[start..]) if start < bytes.size
      end

      # Most URLs and titles need no escaping. Check one table entry
      # per byte on this path. Only the EF lead byte needs a closer look
      # to distinguish U+FFFE / U+FFFF from ordinary UTF-8 text.
      private XML_SPECIAL_BYTE = begin
        table = StaticArray(Bool, 256).new(false)
        (0x00..0x1F).each { |b| table[b] = true unless b.in?(0x09, 0x0A, 0x0D) }
        "&<>\"'".each_byte { |b| table[b] = true }
        table[0xEF] = true
        table
      end

      private def contains_xml_special?(text : String) : Bool
        bytes = text.to_slice
        bytes.each_with_index do |b, i|
          next unless XML_SPECIAL_BYTE[b]
          return true if b != 0xEF || xml_illegal?(bytes, i)
        end
        false
      end

      # The attribute run of an opening tag: anything but `>`, except that a
      # quoted value may contain `>` (`alt="Home > Docs"`). Possessive all the
      # way out, so neither a long data: URI value nor a long run of
      # attributes costs a PCRE JIT stack frame per step. A user follows it
      # with the tag's `>` (or `\/?>`), which it only reaches at its own end,
      # so giving nothing back changes no match.
      HTML_TAG_ATTRS = %q((?:[^>"']++|"[^"]*+"|'[^']*+')*+)

      # Like HTML_TAG_ATTRS, but a quote opens a value only right after the `=`
      # of an attribute, as in HTML: a stray quote (`alt=Bob's`, `alt="55" TV"`,
      # `href=x?y="z`, `<a =">`) is plain text, so the tag still ends at its `>`
      # exactly as a `[^>]*` scan did.
      HTML_TAG_ATTRS_QUOTED_VALUES = %q((?:[\s\/]++|=?[^\s\/>=]++(?:\s*+=\s*+(?:"[^"]*+"|'[^']*+'|[^\s"'>][^\s>]*+))?+|=)*+)

      # Match `<hN …>…</hN>` without scanning to the end for every unclosed
      # heading. Anchor `heading` at the opening tag with `\G`. Group 1 of
      # `open` and `close` is the level.
      def scan_headings(html : String, heading : Regex, open : Regex, close : Regex, &) : Nil
        last_close = StaticArray(Int32, 10).new(-1)
        level = ->(match : Regex::MatchData) { html.byte_at(match.byte_begin(1)).to_i - '0'.ord }
        checked_closers = false
        last_tag_end = html.to_slice.rindex('>'.ord.to_u8) || -1
        # Without it every match checks the whole page's encoding again.
        options = html.valid_encoding? ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
        pos = 0
        while pos <= last_tag_end && (tag = open.match_at_byte_index(html, pos, options))
          pos = tag.byte_end
          next if checked_closers && last_close[level.call(tag)] < pos
          # Try this opening only. A missing closer must not start a new
          # full-heading search at every following open tag. Pay for the
          # extra closing-tag scan only on malformed input.
          if match = heading.match_at_byte_index(html, tag.byte_begin, options)
            yield match
            pos = match.byte_end
          elsif !checked_closers
            html.scan(close, options: options) { |m| last_close[level.call(m)] = m.byte_begin }
            checked_closers = true
          end
        end
      end

      # Whether one of `ranges` holds `pos`. They must be in order and not
      # overlap; a linear search per match is quadratic on a long line.
      def covered?(ranges : Array(Range(Int32, Int32)), pos : Int32) : Bool
        ranges.bsearch { |range| (range.excludes_end? ? range.end - 1 : range.end) >= pos }.try(&.includes?(pos)) || false
      end

      # One HTML attribute: name in $1 and the double-quoted, single-quoted,
      # or unquoted value in $2, $3, or $4. Scan from the start of the
      # attribute list so quoted values are consumed whole.
      # Only ASCII HTML whitespace separates attributes. Nonbreaking
      # spaces can be part of an unquoted value.
      HTML_ATTRIBUTE_RE = /[ \t\r\n\f]([^ \t\r\n\f"'<>\/=]+)(?:[ \t\r\n\f]*=[ \t\r\n\f]*(?:"([^"]*)"|'([^']*)'|([^ \t\r\n\f"'=<>`]+)))?/

      # Raw-text HTML elements whose *content* is code, not display text.
      # `<style>`/`<script>` bodies must be dropped along with their tags;
      # otherwise the CSS/JS source survives tag-stripping and pollutes
      # search indexes, feed summaries, and excerpts (a page with an inline
      # `<style>` gallery block had its whole search entry replaced by CSS).
      # `[\s\S]` matches across newlines (CSS/JS span multiple lines) without
      # relying on a dotall flag; `\1` ties the close tag to the open tag.
      # A self-closing or unterminated tag won't match and is left to the
      # tag stripper below.
      RAW_TEXT_ELEMENT = /<(script|style)(?:\s#{HTML_TAG_ATTRS})?>/i

      # Elements the author marked `aria-hidden="true"` are decoration, not
      # text: a screen reader skips them and so must every plain-text
      # projection of the page. Two live in rendered content and both leaked
      # into the search index and feed summaries — the heading anchor link
      # (`insert_anchor_links`, a 🔗 after every heading) and the code-block
      # line-number gutter (`[highlight] line_numbers`, which indexed
      # `1 2 3 4 …` alongside the code). Same lazy `[\s\S]*?` shape as
      # RAW_TEXT_ELEMENT: an unterminated or same-tag-nested element just
      # falls through to the tag stripper, which is harmless here because the
      # result is text either way.
      ARIA_HIDDEN_ELEMENT = /<([a-zA-Z][a-zA-Z0-9]*)\s(?:(?=[^>]*+>)[^>]*aria-hidden=["']true["'][^>]*>|[^>]*+(*SKIP)(*F))/

      # Raw text and excerpt removal recognize a fixed set of elements.
      # Compile their closing tags once. A per-page Regex owns native PCRE
      # state and needs a finalizer even for a single Markdown heading.
      private TEXT_CLOSERS = %w[script style pre figure h1 h2 h3 h4 h5 h6 span div sup section].to_h do |name|
        {name, Regex.new("</#{name}\\s*>", Regex::Options::IGNORE_CASE)}
      end

      # Replace each `opener` match (capture 1 = tag name) and everything up to
      # the first matching `</tag>` with a space; an opener with no closer is
      # left to the tag stripper. A lazy `[\s\S]*?</\1>` regex rescans to the
      # end for every unclosed opener (quadratic on `<script>` x 20k), so the
      # closer is searched here and a tag with no closer left is not retried.
      # Nor is every `<script` in the attributes of such a tag: past a few,
      # the scan goes on after it.
      private def drop_elements(text : String, opener : Regex, ignore_case : Bool) : String
        match = opener.match(text) || return text
        # That match validated the UTF-8 (or raised); PCRE2 would redo it over
        # the whole subject on every later call, quadratic in the match count.
        opts = Regex::MatchOptions::NO_UTF_CHECK
        closers = {} of String => Regex
        dead = Set(String).new
        dead_end = nested = 0
        pos = 0
        copied = 0
        String.build do |io|
          loop do
            m = match
            start = m.byte_begin
            name = m[1]
            tag = ignore_case ? name.downcase : name
            # aria-hidden names are case-sensitive and unbounded. Keep
            # those and any unusual spellings local to the document.
            closer = if ignore_case && name.ascii_only? && (shared = TEXT_CLOSERS[tag]?)
                       shared
                     else
                       closers[tag] ||= Regex.new("</#{Regex.escape(name)}\\s*>", ignore_case ? Regex::Options::IGNORE_CASE : Regex::Options::None)
                     end
            if !dead.includes?(tag) && (c = closer.match_at_byte_index(text, m.byte_end, opts))
              io.write(text.to_slice[copied, start - copied])
              io << ' '
              copied = pos = c.byte_end
            else
              dead << tag
              nested = start < dead_end ? nested + 1 : 0
              dead_end = m.byte_end if start >= dead_end
              pos = nested > 10 ? dead_end : start + 1
            end
            match = opener.match_at_byte_index(text, pos, opts) || break
          end
          io.write(text.to_slice[copied, text.bytesize - copied])
        end
      end

      # Rendered HTML as plain text: tags stripped, entities decoded, edges
      # trimmed. The one spelling for excerpts and feed descriptions.
      def html_to_plain_text(html : String) : String
        HTML.unescape(strip_html(html)).strip
      end

      # Strip HTML tags from text (single-pass)
      #
      # Example:
      #   strip_html("<p>Hello <b>World</b></p>")  # => "Hello World"
      #
      def strip_html(text : String) : String
        # Heading text and short labels often have no markup or whitespace
        # to normalize. A bare '>' still has to pass through the stripper.
        if !text.to_slice.includes?('<'.ord.to_u8) && !text.to_slice.includes?('>'.ord.to_u8) && collapsed_whitespace?(text)
          return text
        end
        # Remove raw-text element bodies (<style>/<script>) before stripping
        # tags so their CSS/JS contents don't leak through as "text".
        text = drop_elements(text, RAW_TEXT_ELEMENT, true)
        # Then the decorative ones. Guarded by a substring probe so a page
        # with no aria-hidden markup never pays for the scan.
        text = drop_elements(text, ARIA_HIDDEN_ELEMENT, false) if ByteScan.includes?(text, "aria-hidden")
        size = text.bytesize
        String.build(size) do |io|
          started = false
          whitespace = false
          boundary = false
          pos = 0
          bytes = text.to_slice
          while pos < size
            byte = bytes[pos]
            if byte == '<'.ord && html_tag_start?(text.byte_at?(pos + 1))
              tag_end, inline = scan_html_tag(text, pos)
              # A block/void/unknown tag or a comment may separate words;
              # inline markup (`H<sub>2</sub>O`, `**한글**은`) must not.
              boundary = true unless inline
              pos = tag_end
              next
            elsif byte == '>'.ord
              # A bare `>` outside any tag is dropped (pinned by the specs).
            elsif byte.unsafe_chr.ascii_whitespace?
              # Delay this space until the next word. Rendered HTML usually
              # ends in a newline, which would force a full copy on strip.
              whitespace = true
            else
              # Emit the deferred space unless the next char closes the
              # sentence or a bracket ("Visible.<!-- -->" stays "Visible."):
              # an opening quote, bracket or emoji after a block boundary
              # starts a new word (`<li>a</li><li>"b"</li>` was `a"b"`).
              if started && whitespace
                io << ' '
              elsif started && boundary
                char = byte < 128 ? byte.unsafe_chr : Char::Reader.new(text, pos).current_char
                io << ' ' unless closing_punct?(char)
              end
              started = true
              whitespace = boundary = false
              # The raw-text regex above has already validated UTF-8.
              # A run can only end at an ASCII delimiter, never inside a
              # multibyte codepoint. Only its first character affects spacing.
              run_end = pos + 1
              while run_end < size
                byte = text.to_unsafe[run_end]
                break if byte == '<'.ord || byte == '>'.ord || byte.unsafe_chr.ascii_whitespace?
                run_end += 1
              end
              io.write(bytes[pos, run_end - pos])
              pos = run_end
              next
            end
            pos += 1
          end
        end.strip
      end

      # Punctuation that attaches to the word before it.
      private def closing_punct?(char : Char) : Bool
        char.in?('.', ',', ';', ':', '!', '?', ')', ']', '}', '、', '。', '）', '，', '！', '？', '：', '；', '」', '』')
      end

      # A `<` opens a tag/comment only before a letter, `/`, `!` or `?`;
      # anywhere else ("a < b", "x<3") it is plain text.
      private def html_tag_start?(byte : UInt8?) : Bool
        return false unless byte
        byte.chr.ascii_letter? || byte == '/'.ord || byte == '!'.ord || byte == '?'.ord
      end

      # Scans the tag or comment starting at the `<` at byte *start* and
      # returns the byte index just past it plus whether it is inline markup.
      # Comments run to `-->` (or to the end when unterminated, like a
      # browser). Inside a tag a `>` does not end it while it sits in a quoted
      # attribute value (`alt="Home > Docs"`); quotes only count right after
      # `=`, so a stray apostrophe in an unquoted attribute cannot swallow the
      # text that follows.
      def scan_html_tag(text : String, start : Int32) : {Int32, Bool}
        size = text.bytesize
        i = start + 1
        if text.byte_at?(i) == '!'.ord && text.byte_at?(i + 1) == '-'.ord && text.byte_at?(i + 2) == '-'.ord
          close = ByteScan.byte_index(text, "-->", i + 1)
          return {close ? close + 3 : size, false}
        end

        i += 1 if text.byte_at?(i) == '/'.ord
        name_start = i
        uppercase = false
        while i < size && (b = text.byte_at(i)) && (b.chr.ascii_alphanumeric? || b == '-'.ord)
          uppercase = true if b.unsafe_chr.ascii_uppercase?
          i += 1
        end
        inline = html_inline_tag?(text.to_slice[name_start, i - name_start], uppercase)
        return {i + 1, inline} if text.byte_at?(i) == '>'.ord

        quote = 0_u8
        after_eq = false
        while i < size
          b = text.byte_at(i)
          if quote != 0
            quote = 0_u8 if b == quote
          else
            case b
            when '>'.ord
              return {i + 1, inline}
            when '='.ord
              after_eq = true
            when '"'.ord, '\''.ord
              quote = b if after_eq
              after_eq = false
            when ' '.ord, '\t'.ord, '\n'.ord, '\r'.ord, '\f'.ord
              # whitespace between `=` and the value is allowed
            else
              after_eq = false
            end
          end
          i += 1
        end
        {size, inline}
      end

      # Phrasing elements that sit inside a word's line without a visual
      # break. Anything else — block, void (`br`, `img`), custom or unknown
      # — keeps the word-separating space.
      private def html_inline_tag?(tag : Bytes, uppercase : Bool) : Bool
        return false unless 1 <= tag.size <= 6
        if uppercase
          # Generated tags are lowercase. Fold mixed-case author markup
          # on the stack, leaving the source bytes untouched.
          lower = uninitialized UInt8[6]
          tag.each_with_index { |byte, i| lower[i] = byte.unsafe_chr.downcase(:ascii).ord.to_u8 }
          tag = lower.to_slice[0, tag.size]
        end
        case tag.size
        when 1 then tag[0].unsafe_chr.in?('a', 'b', 'i', 'q', 's', 'u')
        when 2 then tag == "em".to_slice
        when 3
          tag.in?("bdi".to_slice, "del".to_slice, "ins".to_slice, "kbd".to_slice,
            "sub".to_slice, "sup".to_slice, "var".to_slice, "wbr".to_slice)
        when 4
          tag.in?("span".to_slice, "code".to_slice, "abbr".to_slice, "cite".to_slice,
            "data".to_slice, "mark".to_slice, "time".to_slice)
        when 5 then tag == "small".to_slice
        else        tag == "strong".to_slice
        end
      end

      # Elements whose CONTENT is not prose and must not seed an automatic
      # summary: code blocks (`<pre>`), raw-text elements, figures/images
      # (captions and alt text read badly out of context) and headings (a
      # summary that opens with the page's own title is noise). Inline
      # `<code>` is part of the sentence and stays. Matched with a lazy
      # `[\s\S]*?` so multi-line blocks are removed whole; the `<code>`
      # inside `<pre>` is consumed by the outer match. Unterminated tags
      # fall through to the generic tag stripper.
      EXCERPT_SKIP_ELEMENT = /<(pre|script|style|figure|h[1-6])(?:\s#{HTML_TAG_ATTRS})?>/i
      EXCERPT_SKIP_VOID    = /<img(?:\s#{HTML_TAG_ATTRS})?\/?>/i
      # Markup the Markdown extensions emit whose text is not prose either:
      # display math (TeX source until KaTeX/MathJax runs in the browser),
      # mermaid diagrams (a code fence, like `<pre>`), footnote reference
      # markers (`[1]`) and the trailing footnotes section. Inline math
      # (`math-inline`) is part of the sentence and keeps its `\(x\)` source.
      EXCERPT_SKIP_CLASSED = /<(span|div|sup|section)\s+class="(?:math(?! math-inline)|mermaid|footnote-ref|footnotes)[^"]*"[^>]*>/i

      # Plain prose of a rendered HTML body, for the automatic summary:
      # code-block/figure/heading/display-math/footnote blocks dropped, tags stripped,
      # entities decoded
      # (after stripping, so `&lt;p&gt;` can never be read as markup), and
      # whitespace collapsed to single spaces. The result is TEXT — a
      # consumer that embeds it in HTML must escape it again.
      def excerpt_text(html : String) : String
        cleaned = html
        if html.byte_index('<')
          cleaned = drop_elements(drop_elements(html, EXCERPT_SKIP_ELEMENT, true), EXCERPT_SKIP_CLASSED, true).gsub(EXCERPT_SKIP_VOID, " ")
        end
        text = HTML.unescape(strip_html(cleaned))
        collapse_whitespace(text)
      end

      # Trailing characters dropped before the ellipsis so a cut never ends
      # in `word,…` / `word;…`. Covers ASCII and the full-width CJK forms.
      EXCERPT_TRAILING_PUNCT = {',', ';', ':', '&', '\uFF0C', '\uFF1B', '\uFF1A', '\u3001', '(', '\uFF08', '[', '-', '\u2013', '\u2014'}

      # Truncate plain text for an automatic summary. Returns the excerpt
      # and whether anything was cut.
      #
      # Units: space-delimited text is measured in WORDS. Text whose
      # non-space characters are mostly CJK (Chinese/Japanese have no word
      # boundaries; Korean has them but sentences pack far more meaning
      # per word) is measured in CHARACTERS with the same numeric setting
      # scaled ×2, so `length = 70` reads as ~70 words or ~140 CJK
      # characters. The character cut is never placed inside a Latin word
      # embedded in CJK text (it backs up to the preceding boundary), and
      # every index is a Char index, so a multibyte sequence cannot be
      # split. Entities are not a concern: callers pass decoded text.
      # `length <= 0` means "no limit" — callers gate the feature on it.
      def truncate_excerpt(text : String, length : Int32, ellipsis : String) : {String, Bool}
        truncate_collapsed_excerpt(collapse_whitespace(text), length, ellipsis)
      end

      # The build already normalized whitespace in excerpt_text.
      def truncate_collapsed_excerpt(text : String, length : Int32, ellipsis : String) : {String, Bool}
        return {text, false} if text.empty? || length <= 0

        cut = if cjk_dominant?(text)
                truncate_excerpt_chars(text, length > Int32::MAX // 2 ? Int32::MAX : length * 2)
              else
                truncate_excerpt_words(text, length)
              end
        return {text, false} unless cut

        cut = cut.rstrip { |c| c.ascii_whitespace? || EXCERPT_TRAILING_PUNCT.includes?(c) }
        # Degenerate input (all punctuation before the cut): keep the raw
        # cut rather than emitting a bare ellipsis.
        cut = safe_prefix(text, length).rstrip if cut.empty?
        {"#{cut}#{ellipsis}", true}
      end

      # CJK-dominant: more than half of the non-whitespace characters are
      # CJK (same ranges `tokenize_cjk`/`slugify` use).
      def cjk_dominant?(text : String) : Bool
        return false if text.ascii_only?
        cjk = 0
        total = 0
        text.each_char do |c|
          next if c.ascii_whitespace?
          total += 1
          cjk += 1 if cjk_char?(c)
        end
        total > 0 && cjk * 2 > total
      end

      # The text before the max_words-th space — what
      # `text.split(' ')[0, max_words].join(' ')` builds — without splitting
      # the whole body into words to keep the first few.
      private def truncate_excerpt_words(text : String, max_words : Int32) : String?
        bytes = text.to_slice
        cut = -1
        max_words.times do
          cut = bytes.index(' '.ord.to_u8, cut + 1) || return
        end
        text.byte_slice(0, cut)
      end

      private def truncate_excerpt_chars(text : String, max_chars : Int32) : String?
        return if text.size <= max_chars
        # Remember the start of a Latin run without materializing the body.
        idx = max_chars
        run = 0
        text.each_char_with_index do |char, i|
          if i == max_chars
            idx = run if run > 0 && latin_word_char?(char)
            break
          end
          run = i + 1 unless latin_word_char?(char)
        end
        text[0, cluster_cut(text, idx)]
      end

      private def latin_word_char?(c : Char) : Bool
        !c.ascii_whitespace? && !cjk_char?(c) && (c.alphanumeric? || c == '\'' || c == '_')
      end

      def collapse_whitespace(text : String) : String
        # Keep already-normalized runs as slices of the input. Only a
        # changed *interior* separator needs a builder. Leading/trailing
        # whitespace alone can be removed with a single slice.
        bytes = text.to_slice
        reader = Char::Reader.new(text)
        output = nil
        start = 0
        finish = bytes.size
        while reader.has_next?
          return collapse_whitespace(text.scrub) if reader.error
          unless excerpt_whitespace?(reader.current_char)
            reader.next_char
            next
          end

          pos = reader.pos
          reader.next_char
          while reader.has_next? && excerpt_whitespace?(reader.current_char)
            reader.next_char
          end
          if pos == start
            start = reader.pos
          elsif !reader.has_next?
            finish = pos
            break
          elsif reader.pos != pos + 1 || bytes[pos] != ' '.ord
            io = output ||= String::Builder.new(bytes.size)
            io.write(bytes[start...pos])
            io << ' '
            start = reader.pos
          end
        end
        return text if start == 0 && finish == bytes.size && !output
        return text.byte_slice(start, finish - start) unless output
        output.write(bytes[start...finish])
        output.to_s
      end

      # U+3000 IDEOGRAPHIC SPACE is the last Unicode whitespace character.
      private def excerpt_whitespace?(char : Char) : Bool
        char.ord <= 0x3000 && char.whitespace?
      end

      # Already collapse_whitespace's output: no edge whitespace and every
      # whitespace run a single ASCII space. Text excerpt_text produced
      # always is, so truncate_excerpt's second pass allocates nothing. An
      # invalid byte (read as U+FFFD, which the rebuild writes out) or a
      # literal U+FFFD takes the rebuild.
      private def collapsed_whitespace?(text : String) : Bool
        prev_space = true
        text.each_char do |c|
          return false if c == Char::REPLACEMENT
          if excerpt_whitespace?(c)
            return false if prev_space || c != ' '
            prev_space = true
          else
            prev_space = false
          end
        end
        !prev_space || text.empty?
      end

      # A combining mark that is part of a word (vowel signs, virama, tone and
      # accent marks). Emoji presentation machinery is not: variation
      # selectors and the keycap enclosure stay out of slugs, so "1️⃣ Step"
      # and "ℹ️ Info" slugify as "1-step" and "ℹ-info" as before.
      def word_mark?(char : Char) : Bool
        char.mark? && !(0xFE00..0xFE0F).includes?(char.ord) && !(0xE0100..0xE01EF).includes?(char.ord) && char.ord != 0x20E3
      end

      # Check if a character is in a CJK Unicode range
      def cjk_char?(char : Char) : Bool
        code = char.ord
        (code >= 0x4E00 && code <= 0x9FFF) ||   # CJK Unified Ideographs
          (code >= 0x3040 && code <= 0x309F) || # Hiragana
          (code >= 0x30A0 && code <= 0x30FF) || # Katakana
          (code >= 0xAC00 && code <= 0xD7AF) || # Hangul Syllables
          (code >= 0x1100 && code <= 0x11FF) || # Hangul Jamo
          (code >= 0x3400 && code <= 0x4DBF) || # CJK Extension A
          (code >= 0x3300 && code <= 0x33FF) || # CJK Compatibility
          (code >= 0xFE30 && code <= 0xFE4F)    # CJK Compatibility Forms
      end

      # Tokenize CJK text into overlapping bigrams for search indexing
      #
      # CJK languages (Chinese, Japanese, Korean) often lack spaces between words.
      # This splits CJK character runs into overlapping 2-character pairs (bigrams)
      # so search libraries can match substrings.
      #
      # Example:
      #   tokenize_cjk("검색엔진")  # => "검색 색엔 엔진"
      #   tokenize_cjk("hello世界测试")  # => "hello世界 界测 测试"
      #
      def tokenize_cjk(text : String) : String
        return text if text.ascii_only?

        # The first two characters already form a bigram. Copy whole
        # spans only when a third character needs the previous one again.
        # Short labels and non-CJK text never need a builder.
        output = nil
        bytes = text.to_slice
        start = previous = run_length = 0
        reader = Char::Reader.new(text)
        while reader.has_next?
          # Match each_char's replacement of malformed UTF-8.
          return tokenize_cjk(text.scrub) if reader.error
          if cjk_char?(reader.current_char)
            if run_length >= 2
              io = output ||= String::Builder.new(text.bytesize * 2)
              io.write(bytes[start...reader.pos])
              io << ' '
              start = previous
            end
            previous = reader.pos
            run_length += 1
          else
            run_length = 0
          end
          reader.next_char
        end
        return text unless output
        output.write(bytes[start..])
        output.to_s
      end
    end
  end
end
