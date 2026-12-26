# Bounded matchers shared by both engines. No parser state is shared.
require "./grammar"

module Hwaro::Content::MarkdownEngine
  module Lexical
    # Possessive repetition bounds stack use on long attribute lists.
    OPEN_TAG_STRING = "<#{Grammar::TAG_NAME_STRING}#{Grammar::ATTRIBUTE}*+\\s*/?>"
    OPEN_TAG        = OPEN_TAG_STRING
    COMMENT_STRING  = "<!---->|<!--(?:-?[^>-])(?:-?[^-])*+-->"

    HTML_TAG_STRING = "(?:#{OPEN_TAG_STRING}|#{Grammar::CLOSE_TAG_STRING}|#{COMMENT_STRING}|" \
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

    HTML_TAG = Regex.new(NO_START_OPT + HTML_TAG_STRING, Regex::Options::IGNORE_CASE | Regex::Options::ANCHORED)

    LINK_DESTINATION_BRACES = Regex.new(
      NO_START_OPT + "(?:[<](?:[^<>\\t\\n\\\\\\x00]|" + Grammar::ESCAPED_CHAR_STRING + ")*+[>])",
      Regex::Options::ANCHORED)

    # Rule::CodeBlock::CODE_FENCE with the backtick run possessive: a shorter
    # run leaves a backtick in front of the `(?!.*`)` lookahead, so giving
    # backticks back can never produce a match — it only rescanned the rest of
    # the line once per backtick (quadratic in a long run that opens no fence).
    CODE_FENCE = /^`{3,}+(?!.*`)|^~{3,}/

    HTML_BLOCK_OPEN = Grammar::HTML_BLOCK_OPEN[0...-1] + [
      Regex.new("^(?:" + OPEN_TAG + "|" + Grammar::CLOSE_TAG + ")\\s*$", Regex::Options::IGNORE_CASE),
    ]

    AUTO_LINK = anchored(Grammar::AUTO_LINK)

    def self.anchored(regex : Regex) : Regex
      raise ArgumentError.new("expected a ^-anchored rule: #{regex.source}") unless regex.source.starts_with?('^')
      Regex.new(NO_START_OPT + regex.source.lchop('^'), regex.options | Regex::Options::ANCHORED)
    end

    # Rule::EMAIL_AUTO_LINK with its domain-label loop possessive: every
    # iteration starts with `.`, and giving one back (or shortening its label)
    # leaves a `.` or an alphanumeric where the closing `>` must be, so
    # backtracking can never produce a match.
    EMAIL_AUTO_LINK = Regex.new(
      NO_START_OPT + "<([a-zA-Z0-9.!#$%&'*+\\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?" \
                     "(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*+)>",
      Regex::Options::ANCHORED)

    # Upstream's own tag regexes, for the fallback below.
    UPSTREAM_HTML_TAG = anchored(Grammar::HTML_TAG)

    # A whitespace character outside ASCII. Crystal compiles regexes with
    # PCRE2 UCP, so markd's `\s` also matches U+00A0, U+3000, U+2000–U+200A,
    # U+202F, U+205F, U+1680, U+0085, U+2028 and U+2029 — and an unquoted
    # attribute value may contain those characters too.
    NON_ASCII_SPACE = /(?=[^\x00-\x7F])\s/

    def self.non_ascii_space?(text : String) : Bool
      NON_ASCII_SPACE.matches?(text)
    end

    # Match `regex` at byte `pos` of `text` without copying it. PCRE2 checks
    # the WHOLE subject for valid UTF-8 on every call unless told not to, so
    # matching in place once per bracket was still quadratic on a long line;
    # `valid` (the caller checked `text.valid_encoding?` once) lets it skip
    # that check. Invalid text keeps the check, and PCRE2's own error for it.
    def self.match_at(regex : Regex, text : String, pos : Int32, valid : Bool) : Regex::MatchData?
      options = valid ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
      regex.match_at_byte_index(text, pos, options)
    end

    # Byte length of the HTML tag at `pos`, exactly as Rule::HTML_TAG reads it.
    #
    # The possessive fast path takes the greedy path upstream tries first, so
    # when it matches, upstream matches the same text. It can only miss a tag
    # upstream finds by backtracking an unquoted value to end before a
    # NON-ASCII `\s` character (the only whitespace a value can contain), so
    # just then upstream's regex decides. `ucp` is whether the text contains
    # such a character (callers cache it per paragraph). A fallback that still
    # exhausts the JIT stack reads as "no tag", where upstream crashed.
    def self.html_tag_length(text : String, pos : Int32) : Int32?
      html_tag_length(text, pos, text.valid_encoding?) { non_ascii_space?(text) }
    end

    # `ucp` is asked only when the fast path misses, so callers can compute
    # (or cache) it lazily.
    def self.html_tag_length(text : String, pos : Int32, valid : Bool, & : -> Bool) : Int32?
      if m = match_at(HTML_TAG, text, pos, valid)
        return m.byte_end(0) - pos
      end
      return unless yield
      begin
        match_at(UPSTREAM_HTML_TAG, text, pos, valid).try { |upstream| upstream.byte_end(0) - pos }
      rescue Regex::Error
        nil
      end
    end

    # Whether `line` opens a type-7 HTML block, exactly as the last
    # Rule::HTML_BLOCK_OPEN pattern decides (same fast path and fallback).
    def self.html_block_open?(line : String) : Bool
      return true if line.matches?(HTML_BLOCK_OPEN.last)
      return false unless non_ascii_space?(line)
      begin
        line.matches?(Grammar::HTML_BLOCK_OPEN.last)
      rescue Regex::Error
        false
      end
    end

    # CommonMark's escapable ASCII punctuation (Rule::ESCAPABLE_STRING).
    ESCAPABLE_BYTES = Set(UInt8).new(%q(!"#$%&'()*+,./:;<=>?@[\]^_`{|}~-).bytes)

    # Byte length of the bracketed construct starting at `pos` — exactly the
    # match the upstream `open (ESC | body)* close` regex produces, including
    # its backtracking — or nil when there is none. `stops` are the bytes the
    # body cannot contain besides `close` (NUL for titles, `[` for labels).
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
    # The regex's search order at each position is: a `\X` escape pair (X
    # escapable), then a single body byte (a `\` is always one), and only
    # when no further iteration succeeds, the closer. So the result at `p`
    # depends only on the results at `p + 1` and `p + 2`, and one backward
    # pass computes all of them with no recursion and no stack. A `close` or
    # `stops` byte NOT preceded by `\` is where every parse stops: the loop
    # cannot step over it, so the result there is the closer or nothing.
    def self.bracketed_table(text : String, close : UInt8, stops : Tuple) : Array(Int32)
      bytes = text.to_slice
      size = bytes.size
      table = Array(Int32).new(size + 1, -1)
      p = size - 1
      while p >= 0
        byte = bytes[p]
        special = byte == close || stops.includes?(byte)
        if special && (p == 0 || bytes[p - 1] != '\\'.ord || byte == 0_u8)
          table[p] = byte == close ? p + 1 : -1
        else
          result = -1
          if byte == '\\'.ord
            result = table[p + 2] if p + 1 < size && ESCAPABLE_BYTES.includes?(bytes[p + 1])
            result = table[p + 1] if result < 0
          elsif !special
            result = table[p + 1]
          end
          result = p + 1 if result < 0 && byte == close
          table[p] = result
        end
        p -= 1
      end
      table
    end
  end
end
