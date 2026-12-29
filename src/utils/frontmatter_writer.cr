# Frontmatter Writer
#
# Shared serialization helpers for tools that WRITE frontmatter back to disk
# (`tool convert`, `tool export`, importers). Centralised here so the TOML
# emission rules — key quoting, string escaping, date formatting — stay
# identical across every tool that produces content files.

require "base64"
require "yaml"
require "json"
require "toml"
require "time"
require "./date_utils"

module Hwaro
  module Utils
    module FrontmatterWriter
      # Serialize a frontmatter date/time value without corrupting the
      # calendar day or the author's zone.
      #
      # Frontmatter dates are commonly written as TOML/YAML *local dates* such
      # as `2026-05-20`, which parse to midnight in the local time zone.
      # Rendering those through `to_rfc3339` (always UTC) rolls the day back
      # in any positive-offset zone — e.g. in KST `2026-05-20` becomes
      # `2026-05-19T15:00:00Z`. When the value carries no time-of-day we emit
      # a bare `YYYY-MM-DD`; genuine timestamps keep their own offset
      # (`to_rfc3339` would silently convert `08:00+09:00` to the previous
      # day's `23:00Z`).
      #
      # The bare-date shortcut applies only to a UTC or LOCAL-ZONE midnight —
      # the shapes a parsed bare date actually takes (local midnight; YAML
      # gave UTC midnight before ext/yaml_local_time_fix) — so authored bare
      # dates round-trip unchanged through their own format. Note the UTC branch is
      # deliberately lossy for an *authored* `...T00:00:00Z` timestamp when
      # the file is later reparsed as TOML (local zone); that trade-off keeps
      # YAML bare dates stable and predates this rule. A midnight with any
      # other fixed offset is a genuine timestamp: collapsing it to
      # `YYYY-MM-DD` silently shifted the instant, so it keeps its offset.
      # Fractional seconds are preserved in both timestamp forms.
      #
      # Any other local-zone value is a zone-less date-time as authored
      # (`2024-01-02T03:04:05`, which TOML and YAML both parse in the local
      # zone), so it is written without an offset rather than pinning the
      # converting machine's zone. On a UTC machine it can't be told from an
      # authored `Z`, so it stays `Z` there.
      def self.serialize_time(time : Time) : String
        midnight = time.hour == 0 && time.minute == 0 && time.second == 0 && time.nanosecond == 0
        if midnight && (time.offset == 0 || time.location == Time::Location.local)
          time.to_s("%Y-%m-%d")
        elsif time.location == Time::Location.local && !time.location.utc?
          "#{time.to_s("%Y-%m-%dT%H:%M:%S")}#{second_fraction(time.nanosecond)}"
        elsif time.offset == 0
          time.to_rfc3339(fraction_digits: rfc3339_fraction_digits(time.nanosecond))
        else
          "#{time.to_s("%Y-%m-%dT%H:%M:%S")}#{second_fraction(time.nanosecond)}#{time.to_s("%:z")}"
        end
      end

      # The editing parsers mark local literals before they lose their
      # distinction from explicit offsets or from midnight timestamps.
      def self.serialize_edited_time(time : Time) : String
        location = time.location
        if location.name == DateUtils::LOCAL_DATE_LITERAL.name
          time.to_s("%Y-%m-%d")
        elsif location.name == DateUtils::LOCAL_DATETIME_LITERAL.name
          DateUtils.format_local_timestamp(time)
        else
          DateUtils.format_zoned_timestamp(time)
        end
      end

      # Fraction width for `to_rfc3339`, which only accepts 0/3/6/9 digits.
      private def self.rfc3339_fraction_digits(nanosecond : Int32) : Int32
        return 0 if nanosecond == 0
        return 3 if nanosecond % 1_000_000 == 0
        return 6 if nanosecond % 1_000 == 0
        9
      end

      # `.NNN` suffix for the offset format, at the same widths RFC 3339 uses.
      private def self.second_fraction(nanosecond : Int32) : String
        return "" if nanosecond == 0
        if nanosecond % 1_000_000 == 0
          ".#{(nanosecond // 1_000_000).to_s.rjust(3, '0')}"
        elsif nanosecond % 1_000 == 0
          ".#{(nanosecond // 1_000).to_s.rjust(6, '0')}"
        else
          ".#{nanosecond.to_s.rjust(9, '0')}"
        end
      end

      # Escape a string for a double-quoted TOML basic string. Unlike Crystal's
      # `String#inspect`, this never emits TOML-invalid escapes (`\a`, `\e`,
      # `\v`) and leaves non-ASCII text raw (`\u` is exactly four digits —
      # ext/toml_unicode_escape_fix.cr — so a following hex digit is literal).
      def self.escape_toml_string(str : String) : String
        # Match the original bytes once so replacement backslashes never
        # pass through another escape step.
        str.gsub(/[\x00-\x1F\x7F"\\]/) do |s|
          case s
          when "\\" then "\\\\"
          when "\"" then "\\\""
          when "\n" then "\\n"
          when "\t" then "\\t"
          when "\r" then "\\r"
          else           "\\u%04X" % s.byte_at(0)
          end
        end
      end

      # Convert a parsed TOML value into the YAML::Any tree the emitters
      # consume. Cross-format conversion turns Time leaves into date strings
      # (see `serialize_time`); same-dialect edits can retain native timestamps.
      def self.toml_to_yaml_any(value : TOML::Any, depth : Int32 = 0, *, preserve_times : Bool = false) : YAML::Any
        Nesting.check!(depth)
        raw = value.raw

        case raw
        when String
          YAML::Any.new(raw)
        when Int64
          YAML::Any.new(raw)
        when Float64
          YAML::Any.new(raw)
        when Bool
          YAML::Any.new(raw)
        when Time
          preserve_times ? YAML::Any.new(raw) : YAML::Any.new(serialize_time(raw))
        when Array
          arr = raw.map { |item|
            if item.is_a?(TOML::Any)
              toml_to_yaml_any(item, depth + 1, preserve_times: preserve_times)
            else
              YAML::Any.new(item.to_s)
            end
          }
          YAML::Any.new(arr)
        when Hash
          if raw.is_a?(Hash(String, TOML::Any))
            hash = {} of YAML::Any => YAML::Any
            raw.each do |k, v|
              hash[YAML::Any.new(k)] = toml_to_yaml_any(v, depth + 1, preserve_times: preserve_times)
            end
            YAML::Any.new(hash)
          else
            YAML::Any.new(raw.to_s)
          end
        else
          YAML::Any.new(raw.to_s)
        end
      end

      # YAML 1.1 words that reparse as booleans/null when left bare (Jekyll
      # runs on Psych). `y`/`n` included defensively.
      YAML_RESERVED_WORDS = %w[true false yes no on off null none y n ~]

      # Render a string as a YAML flow scalar, leaving simple values bare and
      # double-quoting anything YAML would reinterpret — `beta: gamma` parses
      # as a mapping, `NO` as false, `2024-01-15` as a date, `*x` as an alias.
      def self.yaml_scalar(str : String) : String
        bare_safe = str.matches?(/\A[A-Za-z_](?:[A-Za-z0-9 _.\/-]*[A-Za-z0-9_.\/-])?\z/) &&
                    !YAML_RESERVED_WORDS.includes?(str.downcase)
        return str if bare_safe

        # Not `String#inspect`: Crystal escapes unprintable codepoints with the
        # brace form (`\u{E0001}`), which YAML rejects — it only accepts the
        # fixed-width `\xXX` / `\uXXXX` / `\UXXXXXXXX` forms.
        String.build do |io|
          io << '"'
          str.each_char do |ch|
            case ch
            when '"'  then io << "\\\""
            when '\\' then io << "\\\\"
            when '\n' then io << "\\n"
            when '\t' then io << "\\t"
            when '\r' then io << "\\r"
            else
              # U+FFFE/U+FFFF count as printable to Crystal, but YAML's
              # character set excludes them: written raw, one made the whole
              # front matter unparseable.
              if ch.printable? && ch.ord != 0xFFFE && ch.ord != 0xFFFF
                io << ch
              elsif ch.ord <= 0xFF
                io << "\\x" << ch.ord.to_s(16, upcase: true).rjust(2, '0')
              elsif ch.ord <= 0xFFFF
                io << "\\u" << ch.ord.to_s(16, upcase: true).rjust(4, '0')
              else
                io << "\\U" << ch.ord.to_s(16, upcase: true).rjust(8, '0')
              end
            end
          end
          io << '"'
        end
      end

      # A parsed YAML mapping key as the string front matter exposes. An
      # unquoted `2024-01-01: v` key is a timestamp to the YAML reader, and its
      # `to_s` ("2024-01-01 00:00:00 +09:00") renamed the key — to a different
      # string on every machine zone. Render it as `serialize_time` does.
      def self.key_string(key : YAML::Any) : String
        if str = key.as_s?
          str
        elsif time = key.raw.as?(Time)
          serialize_time(time)
        else
          key.to_s
        end
      end

      # Quote a frontmatter key that isn't a safe bare TOML key (spaces, dots,
      # non-ASCII — all valid in YAML/JSON source). "Safe" is narrower than
      # the TOML grammar: the bundled reader lexes a bare key that starts with
      # a digit or `-` as a NUMBER (`0x1` reads back as key `1`, `1_0` as
      # `10`, `-dash`/`1e3`/`007` fail to parse) and `inf`/`nan` as float
      # constants, so those are quoted. `\A…\z`, not `^…$`: a key holding a
      # newline matched line-wise and was written raw.
      def self.format_toml_key(key : String) : String
        if key.matches?(/\A[A-Za-z_][A-Za-z0-9_-]*\z/) && key != "inf" && key != "nan"
          key
        else
          "\"#{escape_toml_string(key)}\""
        end
      end

      # Emits a TOML document body (no `+++` fences) from a parsed frontmatter
      # tree: scalars first, then `[table]` sections, then `[[array-of-table]]`
      # sections, preserving source key order within each group.
      class TomlBuilder
        # `omit_null_keys`: TOP-LEVEL keys dropped when their value is null.
        # TOML has no null, so a null is otherwise written as `""` — which
        # keeps the key declared (it still shadows a section `[cascade]`) and
        # matches what the build makes of a null custom/extra value. For a
        # key whose `""` is a meaningful SET value (`slug = ""` collides with
        # the section index) a caller can name it here instead.
        def initialize(@omit_null_keys : Set(String) = Set(String).new, *, @preserve_times : Bool = false)
          @output = String::Builder.new
        end

        def build(yaml : YAML::Any) : String
          return "" unless yaml.as_h?
          process_table(yaml, [] of String, true, 0)
          @output.to_s
        end

        # Keep document order when editing existing front matter. The last
        # occurrence of an extra key (bare or in [extra]) is significant.
        def build_inline(document : YAML::Any) : String
          String.build do |io|
            document.as_h.each do |key, value|
              io << format_key(FrontmatterWriter.key_string(key)) << " = " << to_toml_value(value) << '\n'
            end
          end
        end

        # Convenience for callers holding a string-keyed field map (exporters).
        def build(fields : Hash(String, YAML::Any)) : String
          wrapped = {} of YAML::Any => YAML::Any
          fields.each { |k, v| wrapped[YAML::Any.new(k)] = v }
          build(YAML::Any.new(wrapped))
        end

        # `depth` guards a cyclic YAML::Any (self-referencing anchor); see
        # `Utils::Nesting`. Callers already rescue conversion failures.
        private def process_table(yaml : YAML::Any, path : Array(String), print_header : Bool, depth : Int32 = 0)
          Nesting.check!(depth)
          return unless hash = yaml.as_h?
          if path.empty? && !@omit_null_keys.empty?
            hash = hash.reject { |key, value| value.raw.nil? && @omit_null_keys.includes?(FrontmatterWriter.key_string(key)) }
          end

          # An empty table (`extra: {}`) has no values to force a header out,
          # but dropping the key entirely would silently lose it.
          if hash.empty?
            if print_header && !path.empty?
              @output << "\n" unless @output.empty?
              @output << "[" << format_path(path) << "]\n"
            end
            return
          end

          simple_values = {} of String => YAML::Any
          tables = {} of String => YAML::Any
          array_tables = {} of String => YAML::Any

          hash.each do |key, value|
            key_str = FrontmatterWriter.key_string(key)

            if value.as_h?
              tables[key_str] = value
            elsif array_of_tables?(value)
              array_tables[key_str] = value
            else
              simple_values[key_str] = value
            end
          end

          if !simple_values.empty? && print_header && !path.empty?
            @output << "\n" unless @output.empty?
            @output << "[" << format_path(path) << "]\n"
          end

          simple_values.each do |k, v|
            @output << format_key(k) << " = " << to_toml_value(v, depth + 1) << "\n"
          end

          tables.each do |k, v|
            process_table(v, path + [k], true, depth + 1)
          end

          array_tables.each do |k, v|
            v.as_a.each do |item|
              new_path = path + [k]
              @output << "\n" unless @output.empty?
              @output << "[[" << format_path(new_path) << "]]\n"
              process_table(item, new_path, false, depth + 1)
            end
          end
        end

        private def array_of_tables?(value : YAML::Any) : Bool
          return false unless value.as_a?
          return false if value.as_a.empty?
          value.as_a.all?(&.as_h?)
        end

        private def format_path(path : Array(String)) : String
          path.map { |k| format_key(k) }.join(".")
        end

        private def format_key(key : String) : String
          FrontmatterWriter.format_toml_key(key)
        end

        private def to_toml_value(value : YAML::Any, depth : Int32 = 0) : String
          Nesting.check!(depth)
          raw = value.raw

          case raw
          when Bool
            raw.to_s
          when Int32, Int64
            # Every Int64 is a TOML integer, Int64::MIN included: the reader
            # re-parses the literal's text (ext/toml_float_fix.cr), so it no
            # longer has to travel as a quoted string.
            raw.to_s
          when Float32, Float64
            # TOML spells non-finite floats `inf`/`nan`; Crystal's `to_s`
            # ("Infinity"/"NaN") doesn't reparse.
            if raw.nan?
              "nan"
            elsif raw.infinite?
              raw > 0 ? "inf" : "-inf"
            else
              raw.to_s
            end
          when Time
            @preserve_times ? FrontmatterWriter.serialize_edited_time(raw) : FrontmatterWriter.serialize_time(raw)
          when Bytes
            "\"#{Base64.strict_encode(raw)}\""
          when Array
            # Element by element: TOML 1.0 arrays may mix types, and the
            # bundled reader accepts them (ext/toml_parser_fix.cr). Coercing a
            # mix to one type (`[1, 2.5]` → `[1.0, 2.5]`, `[true, "x"]` →
            # `["true", "x"]`, a table to its JSON text) changed what the
            # converted page rendered — a bool that the build ignored as a tag
            # became a published `/tags/true/` term page.
            "[#{value.as_a.join(", ") { |v| to_toml_value(v, depth + 1) }}]"
          when Hash
            # A hash reached from inside an array (mixed or nested) can't be
            # a `[table]` section; emit it as an inline table.
            pairs = value.as_h.map do |k, v|
              "#{format_key(FrontmatterWriter.key_string(k))} = #{to_toml_value(v, depth + 1)}"
            end
            "{#{pairs.join(", ")}}"
          when String
            "\"#{FrontmatterWriter.escape_toml_string(raw)}\""
          when Nil
            "\"\""
          else
            "\"#{FrontmatterWriter.escape_toml_string(value.to_s)}\""
          end
        end
      end
    end
  end
end
