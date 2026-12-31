# Shared date parsing for content dates.
#
# Two parsers live here on purpose — they accept different inputs and must
# not be merged:
#
# - `parse_lenient` is the RFC-3339-first, format-table parser used by
#   importers, which read dates written by OTHER tools.
# - `parse_content_date` mirrors the build's front-matter parser
#   (`Processors::Markdown#parse_time` delegates here), which defines what
#   a hwaro site itself accepts — so the content tools that report what a
#   build will do (`tool list` / `tool stats`) use it too.

module Hwaro
  module Utils
    module DateUtils
      extend self

      # Formats accepted by `parse_lenient`. Zone-bearing formats come
      # FIRST: Crystal's `Time.parse` ignores trailing input, so a zone-less
      # pattern would happily match `2026-07-01T10:00:00+09:00`, silently
      # drop the `+09:00`, and shift the instant by the whole offset.
      CONTENT_FORMATS = [
        "%Y-%m-%dT%H:%M:%S%:z",
        "%Y-%m-%dT%H:%M:%S%z",
        # Jekyll's conventional `2024-01-15 10:00:00 +0900`
        "%Y-%m-%d %H:%M:%S %:z",
        "%Y-%m-%d %H:%M:%S %z",
        "%Y-%m-%dT%H:%M:%S",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%d",
      ]

      # Importers additionally accept minute-precision, slash and RFC 822
      # dates (and prose dates, see `parse_import`) — what Jekyll, Hexo and Astro accept in front matter.
      # The minute-precision formats must precede the bare `%Y-%m-%d` (the
      # last CONTENT_FORMATS entry): it ignores trailing input, so it matched
      # `2024-01-15 10:30` and silently dropped the time.
      IMPORT_FORMATS = CONTENT_FORMATS[0...-1] + [
        "%Y-%m-%dT%H:%M%:z",
        "%Y-%m-%d %H:%M %:z",
        "%Y-%m-%d %H:%M %z",
        "%Y-%m-%dT%H:%M",
        "%Y-%m-%d %H:%M",
        CONTENT_FORMATS.last,
        # Hexo's `2024/01/20 14:00:00` — zone-bearing forms first, for the
        # same trailing-input reason as above.
        "%Y/%m/%d %H:%M:%S %:z",
        "%Y/%m/%d %H:%M:%S %z",
        "%Y/%m/%d %H:%M %:z",
        "%Y/%m/%d %H:%M %z",
        "%Y/%m/%d %H:%M:%S",
        "%Y/%m/%d %H:%M",
        "%Y/%m/%d",
        # RFC 822 (WordPress <pubDate>, RSS feeds)
        "%a, %d %b %Y %H:%M:%S %z",
      ]

      # Prose dates (`July 8, 2022`, and `Jul 08 2022` from Astro's blog
      # template, a JS Date string). Tried only on input shaped like
      # `Month D YYYY`: unguarded, `%B %d %Y` read `May 2022` as day 20 of
      # the year 22.
      PROSE_DATE_RE      = /\A[A-Za-z]+\.? \d{1,2},? \d{4}\b/
      PROSE_DATE_FORMATS = ["%B %d, %Y", "%B %d %Y"]

      # The importers' parser: `parse_lenient` over IMPORT_FORMATS, then the
      # guarded prose formats.
      def parse_import(date_str : String) : Time?
        str = date_str.strip
        # A plain post date otherwise raises a dozen format errors per file.
        # Only bypass the zone-first order for complete, unzoned inputs.
        if (str.bytesize == 10 || str.bytesize == 19) && str.matches?(/\A[0-9]{4}-[0-9]{2}-[0-9]{2}(?: [0-9]{2}:[0-9]{2}:[0-9]{2})?\z/)
          format = str.bytesize == 10 ? "%Y-%m-%d" : "%Y-%m-%d %H:%M:%S"
          begin
            return Time.parse(str, format, Time::Location::UTC)
          rescue Time::Format::Error | Time::Error | ArgumentError
            # Preserve the table's fallback for out-of-range clock values.
          end
        end

        parse_lenient(str, IMPORT_FORMATS) ||
          (str.matches?(PROSE_DATE_RE) ? parse_lenient(str, PROSE_DATE_FORMATS) : nil)
      end

      # Parse a date string in common formats, returns nil on failure.
      # RFC 3339 is probed first, then the format table in UTC.
      def parse_lenient(date_str : String, formats : Array(String) = CONTENT_FORMATS) : Time?
        str = date_str.strip

        begin
          return Time.parse_rfc3339(str)
        rescue Time::Format::Error | Time::Error | ArgumentError
          # Time::Format::Error → not RFC 3339 at all. ArgumentError → the
          # shape is RFC 3339 but the value is impossible ("2024-02-30").
          # Either way, fall through to the lenient formats.
        end

        formats.each do |fmt|
          return Time.parse(str, fmt, Time::Location::UTC)
        rescue Time::Format::Error | Time::Error | ArgumentError
          next
        end

        nil
      end

      # A preview represents a single instant regardless of the machine's
      # time zone. Keep the offset mandatory, including for ISO 8601 values
      # whose seconds are omitted.
      ZONED_TIMESTAMP = /\A\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):[0-5]\d)\z/

      def parse_zoned_timestamp(value : String) : Time?
        return unless value.matches?(ZONED_TIMESTAMP)
        Time.parse_iso8601(value.upcase)
      rescue Time::Format::Error | Time::Error | ArgumentError
        nil
      end

      # Time#to_rfc3339 formats in UTC. Keep the chosen offset and local
      # calendar values when reporting or writing an authored timestamp.
      def format_zoned_timestamp(time : Time) : String
        offset = time.offset.zero? ? "Z" : time.to_s("%:z")
        "#{format_local_timestamp(time)}#{offset}"
      end

      def format_local_timestamp(time : Time) : String
        fraction = time.nanosecond.zero? ? "" : ".#{time.nanosecond.to_s.rjust(9, '0').rstrip('0')}"
        "#{time.to_s("%Y-%m-%dT%H:%M:%S")}#{fraction}"
      end

      # Used only during same-format edits, so a zero offset never has to
      # distinguish a floating calendar value from an authored UTC instant.
      LOCAL_DATE_LITERAL     = Time::Location.fixed("local date literal", 0)
      LOCAL_DATETIME_LITERAL = Time::Location.fixed("local datetime literal", 0)

      # The shape of a date the build reads: a four-digit year, optionally a
      # time of day (`T`, `t` or a space, then `HH:MM:SS` and a fraction) and
      # a zone (`Z`, `+09`, `+0900` or `+09:00`, also after a space). The whole
      # string must match: `Time.parse` ignores trailing input, so any looser
      # route dropped a written offset it did not recognise (`+09`,
      # `.5 +09:00`) and read the value as local time — a different instant
      # on every machine, with no warning.
      CONTENT_DATE_SHAPE = /\A(\d{4})-(\d{1,2})-(\d{1,2})(?:[Tt ](\d{1,2}):(\d{1,2}):(\d{1,2})(\.\d+)?\s*(?:([Zz])|([+-])(\d{2})(?::?(\d{2}))?)?)?\z/

      # The build's front-matter date parser (see `CONTENT_DATE_SHAPE`).
      # A written UTC offset is honoured; a date or time without one is read
      # in the machine's local zone. nil means "not a usable date" (the
      # caller warns): a shape mismatch, an impossible value (`2024-02-30`)
      # or an offset past ±23:59.
      def parse_content_date(time_str : String?) : Time?
        return unless time_str
        text = time_str.strip
        # The only ten-byte shape is YYYY-MM-DD. Validate its digits
        # once, then use the same local calendar constructor as Time.parse.
        if text.bytesize == 10
          date = 0
          text.to_slice.each_with_index do |byte, i|
            if i == 4 || i == 7
              return unless byte == '-'.ord
            else
              return unless byte.unsafe_chr.ascii_number?
              date = date * 10 + (byte.to_i - '0'.ord)
            end
          end
          return Time.local(date // 10000, date // 100 % 100, date % 100)
        end

        m = CONTENT_DATE_SHAPE.match(text) || return
        day = "%04d-%02d-%02d" % {m[1].to_i, m[2].to_i, m[3].to_i}
        return Time.parse(day, "%Y-%m-%d", Time::Location.local) unless m[4]?

        clock = "#{day}T%02d:%02d:%02d" % {m[4].to_i, m[5].to_i, m[6].to_i}
        if m[8]?
          Time.parse_rfc3339("#{clock}#{m[7]?}Z")
        elsif sign = m[9]?
          minutes = (m[11]? || "00").to_i
          return if m[10].to_i > 23 || minutes > 59
          Time.parse_rfc3339("#{clock}#{m[7]?}#{sign}#{m[10]}:#{"%02d" % minutes}")
        elsif fraction = m[7]?
          Time.parse("#{clock}#{fraction}", "%Y-%m-%dT%H:%M:%S.%N", Time::Location.local)
        else
          Time.parse(clock, "%Y-%m-%dT%H:%M:%S", Time::Location.local)
        end
      rescue Time::Format::Error | Time::Error | ArgumentError
        # Impossible value ("2024-13-45", "2024-02-30"): no usable date, so
        # the caller can treat it as absent.
        nil
      end
    end
  end
end
