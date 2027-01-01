# Bounded matchers for inline and block parsing.
require "./grammar"

module Hwaro::Content::MarkdownEngine
  module Lexical
    # Keep the common ASCII check branch-free so LLVM can vectorize it.
    def self.valid_utf8?(text : String) : Bool
      mask = 0_u8
      text.to_slice.each { |byte| mask |= byte }
      mask < 128 || text.valid_encoding?
    end

    # Regexes require UTF-8. Repair the source before collecting byte
    # offsets so links, rendered text and callbacks see the same bytes.
    def self.scrub_source(text : String) : String
      valid_utf8?(text) ? text : text.scrub
    end

    # CRLF and bare CR can occur together. Copy each unchanged run once,
    # without a second document-sized string for the remaining CRs.
    def self.normalize_breaks(input : String) : String
      cr = input.byte_index('\r') || return input
      bytes = input.to_slice
      String.build(input.bytesize) do |io|
        first = 0
        loop do
          io.write(bytes[first...cr])
          io << '\n'
          first = cr + 1
          first += 1 if bytes[first]? == '\n'.ord
          cr = input.byte_index('\r', first) || break
        end
        io.write(bytes[first..])
      end
    end

    # CommonMark padding consists of spaces and tabs. Other Unicode
    # spaces are visible text, including at the edges of a heading.
    def self.trim_padding(bytes : Bytes) : Bytes
      first = 0
      limit = bytes.size
      while first < limit && bytes[first].in?(' '.ord, '\t'.ord)
        first += 1
      end
      while limit > first && bytes[limit - 1].in?(' '.ord, '\t'.ord)
        limit -= 1
      end
      bytes[first...limit]
    end

    # Both the block parser and extension walkers need to know whether
    # a paragraph is still open on the next line. The input starts at
    # the first nonspace byte and excludes the line ending.
    def self.setext_underline?(line : Bytes) : Bool
      marker = line.first?
      return false unless marker.in?('='.ord, '-'.ord)
      i = 1
      while line[i]? == marker
        i += 1
      end
      line[i..].all?(&.in?(' '.ord, '\t'.ord))
    end

    def self.thematic_break?(line : Bytes) : Bool
      marker = line.first?
      return false unless marker.in?('*'.ord, '_'.ord, '-'.ord)
      count = 0
      line.each do |b|
        if b == marker
          count += 1
        elsif !b.in?(' '.ord, '\t'.ord)
          return false
        end
      end
      count >= 3
    end

    # Possessive repetition bounds stack use on long attribute lists.
    OPEN_TAG = "<#{Grammar::TAG_NAME_STRING}#{Grammar::ATTRIBUTE}*+#{Grammar::TAG_SPACE}/?>"

    HTML_TAG_STRING = "(?:#{OPEN_TAG}|#{Grammar::CLOSE_TAG}|#{Grammar::COMMENT_STRING}|" \
                      "#{Grammar::PROCESSING_INSTRUCTION_STRING}|#{Grammar::DECLARATION_STRING}|" \
                      "#{Grammar::CDATA_STRING})"
    # Compile-time ANCHORED: matches only at the start offset handed to
    # `match_at_byte_index`, so the parser never has to copy the rest of the
    # paragraph to anchor a `^` pattern.
    #
    # `(*NO_START_OPT)`: before an anchored match PCRE2 first searches the
    # subject for the pattern's required character (the `>` of a tag or
    # autolink, the `;` of an entity) — to the end of the paragraph when
    # there is none, once per `<` / `&`, so `<<<…` or `&amp&amp…` without a
    # closer was quadratic. The start optimizations never change a result.
    NO_START_OPT = "(*NO_START_OPT)"

    # Tag and declaration names already accept both ASCII cases. CDATA
    # must retain the exact spelling of its opener.
    HTML_TAG = Regex.new(NO_START_OPT + HTML_TAG_STRING, Regex::Options::ANCHORED)

    LINK_DESTINATION_BRACES = Regex.new(
      NO_START_OPT + "<(?:[^<>\\r\\n\\\\\\x00]|\\\\[^\\r\\n\\x00])*+>",
      Regex::Options::ANCHORED)

    # Code fence with the backtick run possessive: a shorter
    # run leaves a backtick in front of the `(?!.*`)` lookahead, so giving
    # backticks back can never produce a match — it only rescanned the rest of
    # the line once per backtick (quadratic in a long run that opens no fence).
    CODE_FENCE = /^`{3,}+(?!.*`)|^~{3,}/

    HTML_BLOCK_OPEN = Grammar::HTML_BLOCK_OPEN[0...-1] + [
      Grammar.lone_tag(OPEN_TAG),
    ]

    AUTO_LINK = anchored(Grammar::AUTO_LINK)

    def self.anchored(regex : Regex) : Regex
      raise ArgumentError.new("expected a ^-anchored rule: #{regex.source}") unless regex.source.starts_with?('^')
      Regex.new(NO_START_OPT + regex.source.lchop('^'), regex.options | Regex::Options::ANCHORED)
    end

    # Email autolink with its domain-label loop possessive: every
    # iteration starts with `.`, and giving one back (or shortening its label)
    # leaves a `.` or an alphanumeric where the closing `>` must be, so
    # backtracking can never produce a match.
    EMAIL_AUTO_LINK = Regex.new(
      NO_START_OPT + "<([a-zA-Z0-9.!#$%&'*+\\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?" \
                     "(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*+)>",
      Regex::Options::ANCHORED)

    # Match `regex` at byte `pos` of `text` without copying it. PCRE2 checks
    # the WHOLE subject for valid UTF-8 on every call unless told not to, so
    # matching in place once per bracket was still quadratic on a long line;
    # `valid` (the caller checked `text.valid_encoding?` once) lets it skip
    # that check. Invalid text keeps the check, and PCRE2's own error for it.
    def self.match_at(regex : Regex, text : String, pos : Int32, valid : Bool) : Regex::MatchData?
      options = valid ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
      regex.match_at_byte_index(text, pos, options)
    end

    # Attribute separators cannot occur in unquoted values, so the
    # possessive attribute loop never has to give a character back.
    def self.html_tag_length(text : String, pos : Int32, valid : Bool = text.valid_encoding?) : Int32?
      match_at(HTML_TAG, text, pos, valid).try { |match| match.byte_end(0) - pos }
    end

    def self.html_block_open?(line : String) : Bool
      line.matches?(HTML_BLOCK_OPEN.last)
    end

    # CommonMark's escapable ASCII punctuation (Grammar::ESCAPABLE_STRING).
    ESCAPABLE_BYTES = Set(UInt8).new(%q(!"#$%&'()*+,./:;<=>?@[\]^_`{|}~-).bytes)

    # Byte length including both delimiters, or nil if a forbidden byte or
    # the end of the paragraph occurs before an unescaped closer.
    def self.bracketed_length(text : String, pos : Int32, close : UInt8, stops : Tuple) : Int32?
      bracketed_length(bracketed_table(text, close, stops), pos)
    end

    def self.bracketed_length(table : Array(Int32), pos : Int32) : Int32?
      finish = table[pos + 1]? || -1
      finish < 0 ? nil : finish - pos
    end

    # For every position `p`, where the regex's body loop, entered at `p`,
    # finally matches the closer (the index just past it), or -1 for no match.
    # The result for a bracket opening at `pos` is `table[pos + 1]`, and it
    # does not depend on `pos` itself — so one table answers every attempt in
    # a paragraph, and a line of thousands of unclosed titles costs one pass
    # instead of one pass per title.
    #
    # Each escape consumes both bytes, even if no later closer exists.
    def self.bracketed_table(text : String, close : UInt8, stops : Tuple) : Array(Int32)
      bytes = text.to_slice
      size = bytes.size
      table = Array(Int32).new(size + 1, -1)
      p = size - 1
      while p >= 0
        byte = bytes[p]
        if byte == close
          table[p] = p + 1
        elsif byte == '\\'.ord && p + 1 < size && ESCAPABLE_BYTES.includes?(bytes[p + 1])
          table[p] = table[p + 2]
        elsif !stops.includes?(byte)
          table[p] = table[p + 1]
        end
        p -= 1
      end
      table
    end
  end
end
