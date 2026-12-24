# Monkey-patch for Markd's ordered-list marker scanner — kept here so we
# don't fork the vendored library, mirroring ext/markd_entity_fix.cr and
# ext/crinja_resolve_fix.cr.
#
# Upstream `Markd::Rule::List#parse_list_marker` (markd 0.5.0,
# src/markd/rules/list.cr:93) converts the leading digit run to an Int32
# BEFORE it checks whether that run could be a list marker at all:
#
#   number = pos >= 1 ? line[0..pos - 1].to_i : -1
#   if pos >= 1 && pos <= 9 && ORDERED_LIST_MARKERS.includes?(line[start + pos]?) &&
#      (!container.type.paragraph? || number == 1)
#
# `String#to_i` is the raising form, so a digit run whose VALUE exceeds
# Int32::MAX aborts the render with `ArgumentError: Invalid Int32:
# "12345678901"`. The block parser offers every line of every document to
# this rule, so it does not take a list to trigger — ordinary prose whose
# first token is a large number followed by `.` or `)` is enough:
#
#   12345678901.50 USD in revenue this year.
#   3000000000. first record
#   > 9999999999 requests/sec
#
# Each of those killed the whole build (HWARO_E_TEMPLATE, exit 4) with the
# offending page unwritten and the pages rendered before it already
# published — a half-published site from one sentence of prose.
#
# The fix is to run the shape check first. CommonMark 0.31.2 ("List items")
# caps an ordered-list marker at 9 digits, which upstream already encodes as
# `pos <= 9`; a longer run is not a marker at all and must simply
# fall through as a non-marker. List#match accepts nil for that case.
# Limit the scan to ten characters even for very long numeric runs and
# allocate the data hash only after the spacing checks succeed.
#
# Remove when: upstream bounds the digit run before converting it, or
# converts with `to_i?`.

require "markd"

# This patch REPLACES the upstream method wholesale (no `previous_def`), so a
# shard bump that changes `parse_list_marker` would be silently reverted by the
# copy below — no compile error, no failing spec, and every upstream fix in
# that method quietly undone. Fail the build loudly instead; re-verify the copy
# against the new source, then bump the pin here.
{% if Markd::VERSION != "0.5.0" %}
  {% raise "src/ext/markd_list_fix.cr replaces Markd::Rule::List#parse_list_marker from markd 0.5.0, but markd #{Markd::VERSION} is vendored. Re-check the patch against the new upstream source and update the version pin." %}
{% end %}

module Hwaro::MarkdListFix
  # List items and quotes one line may open inside each other (`- - > a`).
  # Every level rescans the line, so 50 KB of `- ` took seconds; browsers stop
  # nesting elements at 512 anyway. The rest of such a line is text.
  MAX_PER_LINE = 200
end

module Markd::Parser
  class Block
    @hwaro_opened_line : String?
    @hwaro_opened = 0

    # Counts a block opened on the current line; false once there are too many.
    def hwaro_open_block? : Bool
      unless @hwaro_opened_line.same?(@line)
        @hwaro_opened_line = @line
        @hwaro_opened = 0
      end
      (@hwaro_opened += 1) <= Hwaro::MarkdListFix::MAX_PER_LINE
    end
  end
end

module Markd::Rule
  struct BlockQuote
    def match(parser : Parser, container : Node) : MatchValue
      # hwaro: see MAX_PER_LINE
      if match?(parser) && parser.hwaro_open_block?
        seek(parser)
        parser.close_unmatched_blocks
        parser.add_child(Node::Type::BlockQuote, parser.next_nonspace)

        MatchValue::Container
      else
        MatchValue::None
      end
    end
  end

  struct List
    private def parse_list_marker(parser : Parser, container : Node) : Node::DataType?
      return if parser.indent >= 4

      line = parser.line
      start = parser.next_nonspace
      first = line[start]? || return

      if BULLET_LIST_MARKERS.includes?(first)
        bullet = first
        first_match_size = 1
      else
        pos = 0
        while pos < 10 && line[start + pos]?.try(&.ascii_number?)
          pos += 1
        end

        # Shape first, conversion second (see the header): a run of more than
        # 9 digits is not an ordered-list marker per CommonMark, so it must
        # never reach the Int32 conversion below.
        unless pos >= 1 && pos <= 9 && ORDERED_LIST_MARKERS.includes?(line[start + pos]?)
          return
        end

        # `to_i?`, not `to_i`: at most 9 digits always fits in Int32, so this
        # cannot fail — but a marker we cannot turn into a number is simply
        # not a list, never a crash.
        number = line[start, pos].to_i? || return
        return if container.type.paragraph? && number != 1

        delimiter = line[start + pos]
        first_match_size = pos + 1
      end

      next_char = parser.line[parser.next_nonspace + first_match_size]?
      unless next_char.nil? || space_or_tab?(next_char)
        return
      end

      if container.type.paragraph? &&
         parser.line[(parser.next_nonspace + first_match_size)..-1].each_char.all? &.ascii_whitespace?
        return
      end
      return unless parser.hwaro_open_block?

      # Build the marker only after the whitespace tests accept it.
      data = {
        "delimiter"     => delimiter.try(&.to_s) || 0,
        "marker_offset" => parser.indent,
        "bullet_char"   => bullet.try(&.to_s) || "",
        "tight"         => true,
        "start"         => number || 1,
        "type"          => bullet ? "bullet" : "ordered",
      } of String => Node::DataValue

      parser.advance_next_nonspace
      parser.advance_offset(first_match_size, true)
      spaces_start_column = parser.column
      spaces_start_offset = parser.offset

      loop do
        parser.advance_offset(1, true)
        next_char = parser.line[parser.offset]?

        break unless parser.column - spaces_start_column < 5 && space_or_tab?(next_char)
      end

      blank_item = parser.line[parser.offset]?.nil?
      spaces_after_marker = parser.column - spaces_start_column
      if spaces_after_marker >= 5 || spaces_after_marker < 1 || blank_item
        data["padding"] = first_match_size + 1
        parser.column = spaces_start_column
        parser.offset = spaces_start_offset

        parser.advance_offset(1, true) if space_or_tab?(parser.line[parser.offset]?)
      else
        data["padding"] = first_match_size + spaces_after_marker
      end

      data
    end
  end
end
