# Frontmatter Converter Service
#
# This service provides functionality to convert frontmatter between
# YAML, TOML, and JSON formats in content files.

require "base64"
require "json"
require "yaml"
require "toml"
require "./content_lister"
require "../utils/frontmatter_scanner"
require "../utils/file_safe"
require "../utils/frontmatter_writer"
require "../utils/logger"
require "../utils/text_utils"

module Hwaro
  module Services
    # Frontmatter format types
    enum FrontmatterFormat
      YAML
      TOML
      JSON
      Unknown
    end

    # Result of a conversion operation
    struct ConversionResult
      include JSON::Serializable

      property success : Bool
      property message : String
      property converted_count : Int32
      property skipped_count : Int32
      property error_count : Int32
      # True when the run only previewed: `converted_count` then means
      # "would be converted" and no file was touched.
      property dry_run : Bool
      # The part of `error_count` caused by unparseable front matter (a run
      # that failed only on those is a content error, not an IO one). Not
      # part of the `--json` payload.
      @[JSON::Field(ignore: true)]
      property content_error_count : Int32

      def initialize(
        @success : Bool = true,
        @message : String = "",
        @converted_count : Int32 = 0,
        @skipped_count : Int32 = 0,
        @error_count : Int32 = 0,
        @dry_run : Bool = false,
        @content_error_count : Int32 = 0,
      )
      end
    end

    # Frontmatter Converter converts between YAML and TOML formats
    class FrontmatterConverter
      YAML_DELIMITER = "---"
      TOML_DELIMITER = "+++"

      # Frontmatter splitters. The closing-delimiter clause matches trailing
      # horizontal whitespace and exactly one newline (or end of file) — *not*
      # `\s*$\n?`, which would silently swallow a blank line between the
      # delimiter and the body. The body capture keeps any blank line as a
      # leading `\n`, so round-tripping TOML↔YAML preserves the author's
      # original spacing (regression: blank line was lost).
      YAML_FRONTMATTER_RE = /\A---\s*\n(.*?\n?)^---[ \t]*(?:\r?\n|\z)(.*)\z/m
      TOML_FRONTMATTER_RE = /\A\+\+\+\s*\n(.*?\n?)^\+\+\+[ \t]*(?:\r?\n|\z)(.*)\z/m

      private enum ConversionStatus
        Converted
        Skipped
        Failed
        Error
      end

      # Why a file was left alone. A bulk run reported only a bare
      # "N skipped", so an author whose whole tree was passed over had no way
      # to learn whether the files were already in the target format, carried
      # no front matter at all, or opened with a `---` pair the converter
      # REFUSED to touch because rewriting it would have deleted their prose.
      private enum SkipReason
        AlreadyTarget
        NoFrontmatter
        NotFrontmatter
      end

      # Top-level front-matter keys whose null is written to TOML by OMITTING
      # the key. TOML has no null and the default spelling, `""`, is a SET
      # value for these: the build reads a null `title`/`slug`/`image` as
      # unset ("Untitled", slug from the filename, no og:image) but `slug =
      # ""` collapsed the page onto its section index URL and dropped it.
      # It is `Processors::Markdown::KNOWN_FRONT_MATTER_KEYS` minus the
      # build's `ParseContent::CASCADABLE_KEYS`: for a cascadable key a null
      # still DECLARES the key and blocks a section's `[cascade]` (`draft:
      # ~` keeps a page out of a cascaded draft), which `""` preserves and
      # omission would not. Custom/extra keys and nested members keep `""`
      # too — the build turns their null into `""` with the key present.
      # Pinned against both lists by frontmatter_converter_spec.
      NULL_OMITTED_KEYS = Set{
        "title", "description", "image", "date", "updated", "expires", "slug",
        "path", "aliases", "transparent", "generate_feeds", "paginate",
        "paginate_by", "pagination_enabled", "sort_by", "reverse",
        "page_template", "paginate_path", "redirect_to", "weight", "categories",
        "series", "series_weight", "cascade", "menus", "menu", "translation_key",
      }

      # Content directory path
      @content_dir : String

      # A dry run performs the full detection/conversion pipeline — including
      # the dropped-comment warnings, which are the main reason to preview an
      # in-place bulk rewrite — but never writes a file back.
      def initialize(@content_dir : String = "content", @dry_run : Bool = false)
      end

      # Convert all content files to YAML format
      def convert_to_yaml : ConversionResult
        convert_files(FrontmatterFormat::YAML)
      end

      # Convert all content files to TOML format
      def convert_to_toml : ConversionResult
        convert_files(FrontmatterFormat::TOML)
      end

      # Convert all content files to JSON format
      def convert_to_json : ConversionResult
        convert_files(FrontmatterFormat::JSON)
      end

      # Opening delimiter matchers. The build parser accepts trailing
      # horizontal whitespace after the delimiter (`\A---\s*\n` in
      # FrontmatterScanner), so detection must too — a `--- \n` file used to
      # be skipped as "no frontmatter" while `hwaro build` parsed it fine.
      TOML_OPENER_RE = /\A\+\+\+[ \t]*\r?\n/
      YAML_OPENER_RE = /\A---[ \t]*\r?\n/

      # Detect the frontmatter format of a file
      def detect_format(content : String) : FrontmatterFormat
        if content.matches?(TOML_OPENER_RE)
          FrontmatterFormat::TOML
        elsif content.matches?(YAML_OPENER_RE)
          FrontmatterFormat::YAML
        elsif content.starts_with?('{') && json_frontmatter_object?(content)
          FrontmatterFormat::JSON
        else
          FrontmatterFormat::Unknown
        end
      end

      # A body that merely *starts* with `{` (e.g. a `{{< shortcode >}}` line)
      # can balance braces and fool the scanner; only claim JSON when the
      # leading block actually parses as a JSON object.
      private def json_frontmatter_object?(content : String) : Bool
        return false unless end_idx = Utils::FrontmatterScanner.find_json_end(content)
        JSON.parse(content.byte_slice(0, end_idx)).as_h? ? true : false
      rescue JSON::ParseException
        false
      end

      # Convert one file's frontmatter, tallying skips by reason.
      private def convert_file_with_status(
        file_path : String,
        target_format : FrontmatterFormat,
        skips : Hash(SkipReason, Int32),
      ) : ConversionStatus
        project_root = Utils::PathUtils.find_project_root(@content_dir)
        if File.symlink?(file_path) && !Utils::PathUtils.resolves_within?(file_path, project_root)
          Logger.warn "Skipped symlink outside project directory: #{file_path}"
          return ConversionStatus::Skipped
        end

        # Strip a BOM before detection so a BOM'd file isn't misread as
        # "no frontmatter" and skipped. The rewrite below drops the BOM too.
        content = Utils::TextUtils.strip_bom(File.read(file_path))
        current_format = detect_format(content)

        # Skip if already in target format or unknown format
        if current_format == target_format
          skips[SkipReason::AlreadyTarget] = (skips[SkipReason::AlreadyTarget]? || 0) + 1
          return ConversionStatus::Skipped
        end

        if current_format == FrontmatterFormat::Unknown
          # The build treats a leading JSON object opener as front matter
          # intent even when the object cannot be parsed. Do not report a
          # broken header as a successful "without front matter" skip.
          if Utils::FrontmatterScanner.json_start?(content)
            reason = Utils::FrontmatterScanner.find_json_end(content) ? "invalid JSON" : "unbalanced braces"
            Logger.error "  Failed to convert: #{file_path} — #{reason} in JSON front matter"
            return ConversionStatus::Failed
          end
          skips[SkipReason::NoFrontmatter] = (skips[SkipReason::NoFrontmatter]? || 0) + 1
          return ConversionStatus::Skipped
        end

        # A leading `---`/`+++` pair whose inside isn't a mapping (a horizontal
        # rule followed by prose, a stray list, an unclosed delimiter) is body
        # text, not frontmatter. Converting it used to REPLACE the block with
        # empty frontmatter, silently deleting the author's content — skip
        # such files instead of writing anything.
        unless frontmatter_mapping?(content, current_format)
          # Named, unlike the other skips: this is the skip that protects the
          # author's body text, and staying quiet about it reads as "nothing
          # to do here" for a file that may well have broken front matter.
          Logger.warn "#{file_path}: leading #{format_label(current_format)} block is not front matter — left unchanged."
          skips[SkipReason::NotFrontmatter] = (skips[SkipReason::NotFrontmatter]? || 0) + 1
          return ConversionStatus::Skipped
        end

        # The command already prints a blanket "comments are not preserved"
        # notice, but that fires on every run and says nothing about which
        # files are actually affected. Name the casualties so an author with
        # hundreds of files knows exactly what this in-place rewrite cost —
        # hwaro's own scaffolds ship commented frontmatter, so this is easy
        # to hit and easy to miss in a large `git diff`.
        if dropped = dropped_comment_count(content, current_format)
          Logger.warn "#{file_path}: dropping #{dropped} frontmatter comment line(s)."
        end

        converted_content = convert_content(content, current_format, target_format)

        if converted_content
          if @dry_run
            Logger.item("would convert: #{file_path}", glyph: :ok)
          else
            # An unwritable target (e.g. the path stopped resolving mid-run)
            # must surface as an error, not a false "converted".
            return ConversionStatus::Error unless write_in_place(file_path, converted_content)
            Logger.item(file_path, glyph: :ok)
          end
          ConversionStatus::Converted
        else
          reason = @last_error
          Logger.error "  Failed to convert: #{file_path}#{reason ? " — #{reason}" : ""}"
          ConversionStatus::Failed
        end
      rescue ex
        Logger.error "  Error converting #{file_path}: #{ex.message}"
        ConversionStatus::Error
      end

      private def convert_files(target_format : FrontmatterFormat) : ConversionResult
        unless Dir.exists?(@content_dir)
          return ConversionResult.new(
            success: false,
            message: "Content directory '#{@content_dir}' not found"
          )
        end

        converted = 0
        skipped = 0
        errors = 0
        content_errors = 0
        skips = {} of SkipReason => Int32

        format_name = format_label(target_format)

        find_content_files.each do |file_path|
          status = convert_file_with_status(file_path, target_format, skips)

          case status
          when ConversionStatus::Converted
            converted += 1
          when ConversionStatus::Skipped
            skipped += 1
          when ConversionStatus::Failed
            errors += 1
            content_errors += 1
          when ConversionStatus::Error
            errors += 1
          end
        end

        summary = "#{converted} files · #{skipped} skipped"
        summary += " (#{skip_breakdown(skips, target_format)})" if skipped > 0
        summary += " · #{errors} errors" if errors > 0
        Logger.info "" if Logger.color_enabled?
        Logger.outcome(@dry_run ? "would convert" : "converted", summary, glyph: errors > 0 ? :err : :result)

        ConversionResult.new(
          success: errors == 0,
          # On failure `message` is what the CLI surfaces as the error, so it
          # has to describe the failure — not the (partial) success.
          message: errors > 0 ? "#{errors} file(s) could not be converted to #{format_name}" : "#{@dry_run ? "Would convert" : "Converted"} #{converted} files to #{format_name}",
          converted_count: converted,
          skipped_count: skipped,
          error_count: errors,
          dry_run: @dry_run,
          content_error_count: content_errors
        )
      end

      # Human breakdown of the skip tally, in the order a reader cares about.
      private def skip_breakdown(skips : Hash(SkipReason, Int32), target_format : FrontmatterFormat) : String
        parts = [] of String
        if n = skips[SkipReason::AlreadyTarget]?
          parts << "#{n} already #{format_label(target_format)}"
        end
        if n = skips[SkipReason::NoFrontmatter]?
          parts << "#{n} without front matter"
        end
        if n = skips[SkipReason::NotFrontmatter]?
          parts << "#{n} not front matter"
        end
        parts.join(", ")
      end

      private def find_content_files : Array(String)
        ContentWalk.find_content_files(@content_dir)
      end

      # Why the last `convert_content` returned nil. The per-format converters
      # rescue their own parse errors (a malformed block must not abort a bulk
      # run), which used to swallow the reason entirely: the command printed a
      # bare "Failed to convert: <file>" while `hwaro build` and
      # `hwaro tool validate` both named the same parse error. Set on every
      # failure path, cleared at the start of each conversion.
      @last_error : String? = nil

      private def convert_content(content : String, from : FrontmatterFormat, to : FrontmatterFormat) : String?
        @last_error = nil
        case {from, to}
        when {FrontmatterFormat::YAML, FrontmatterFormat::TOML}
          yaml_to_toml(content)
        when {FrontmatterFormat::TOML, FrontmatterFormat::YAML}
          toml_to_yaml(content)
        when {FrontmatterFormat::YAML, FrontmatterFormat::JSON}
          yaml_to_json(content)
        when {FrontmatterFormat::JSON, FrontmatterFormat::YAML}
          json_to_yaml(content)
        when {FrontmatterFormat::TOML, FrontmatterFormat::JSON}
          toml_to_json(content)
        when {FrontmatterFormat::JSON, FrontmatterFormat::TOML}
          json_to_toml(content)
        end
      end

      # Remember a converter's parse error and signal failure (nil) to the
      # caller in one step, so every rescue arm stays a single line.
      private def record_error(ex : Exception, content : String) : Nil
        message = Utils::FrontmatterScanner.parse_error_message(ex, content)
        @last_error = message.presence
        Logger.debug "Front matter parse error: #{message}"
        nil
      end

      # True when the file's leading delimiter block both closes properly and
      # parses as a key/value mapping. Parse *errors* return true so they
      # surface as Failed (with a message) in the convert path rather than
      # being silently skipped here.
      private def frontmatter_mapping?(content : String, format : FrontmatterFormat) : Bool
        case format
        when FrontmatterFormat::YAML
          return false unless match = content.match(YAML_FRONTMATTER_RE)
          # The build's own decision: a mapping or an empty/comment-only
          # block is front matter (an empty one must convert, not be skipped
          # as "not front matter"); a block that fails to parse is front
          # matter only when it carries a `key:` line. Prose between two
          # thematic breaks that is not valid YAML (`*Note*: …`) used to be
          # reported as a conversion failure — failing the whole run — for
          # a page the build renders fine.
          Utils::FrontmatterScanner.yaml_front_matter?(match[1])
        when FrontmatterFormat::TOML
          # TOML.parse always yields a table; just require a closing delimiter.
          content.matches?(TOML_FRONTMATTER_RE)
        else
          # JSON detection already validated an object in detect_format.
          true
        end
      end

      # Replace a content file atomically (temp file + rename) so an
      # interrupt or full disk mid-conversion can't truncate the original.
      # rename(2) only needs directory permission, so check the file itself
      # first — a read-only file must fail instead of being silently replaced
      # — and carry its permissions onto the replacement.
      # The rename must land on the RESOLVED path: renaming over a symlink
      # replaces the symlink itself with a regular file, leaving the real
      # target unconverted and a diverging copy in its place.
      private def write_in_place(file_path : String, content : String) : Bool
        target = begin
          File.realpath(file_path)
        rescue File::Error
          Logger.warn "#{file_path}: could not resolve real path — left unchanged."
          return false
        end

        unless File::Info.writable?(target)
          raise File::Error.new("File not writable", file: target)
        end

        permissions = File.info(target).permissions
        # Not "<target>.suffix": a 233..255-byte file name would overflow NAME_MAX.
        tmp_path = Utils::FileSafe.temp_path(target)
        File.write(tmp_path, content)
        File.chmod(tmp_path, permissions)
        File.rename(tmp_path, target)
        true
      rescue ex
        File.delete(tmp_path) if tmp_path && File.exists?(tmp_path)
        raise ex
      end

      # Number of whole-line comments in the source frontmatter block, or nil
      # when there are none. Only full-line `#` comments count: a trailing `#`
      # can legally live inside a quoted value, and this drives a warning, not
      # a decision, so a conservative under-count beats false alarms. JSON has
      # no comment syntax, so it is never scanned.
      private def dropped_comment_count(content : String, from : FrontmatterFormat) : Int32?
        block = case from
                when FrontmatterFormat::TOML then content.match(TOML_FRONTMATTER_RE).try(&.[1])
                when FrontmatterFormat::YAML then content.match(YAML_FRONTMATTER_RE).try(&.[1])
                end
        return unless block

        count = block.each_line.count(&.lstrip.starts_with?('#'))
        count > 0 ? count : nil
      end

      private def format_label(fmt : FrontmatterFormat) : String
        case fmt
        when FrontmatterFormat::YAML then "YAML"
        when FrontmatterFormat::TOML then "TOML"
        when FrontmatterFormat::JSON then "JSON"
        else                              "Unknown"
        end
      end

      # Split JSON-frontmatter content into (json_string, body). Returns nil if
      # the file does not start with a balanced JSON object.
      private def split_json_frontmatter(content : String) : {String, String}?
        end_idx = Utils::FrontmatterScanner.find_json_end(content)
        return unless end_idx

        # find_json_end returns a BYTE offset; slice on bytes so multibyte
        # JSON frontmatter isn't corrupted/truncated mid-codepoint.
        json_str = content.byte_slice(0, end_idx)
        body = Utils::FrontmatterScanner.json_body(content.byte_slice(end_idx))
        {json_str, body}
      end

      private def parse_yaml_for_conversion(source : String) : YAML::Any
        if root = YAML::Nodes.parse(source).nodes.first?
          check_duplicate_yaml_keys(root)
        end
        parsed = YAML.parse(source)
        check_yaml_keys(parsed)
        parsed
      end

      # YAML.parse builds a hash and overwrites repeated keys. Check the
      # source nodes before materializing it so conversion can report the
      # duplicate without discarding either value.
      private def check_duplicate_yaml_keys(node : YAML::Nodes::Node, depth : Int32 = 0) : Nil
        Utils::Nesting.check!(depth)
        case node
        when YAML::Nodes::Mapping
          seen = Set(YAML::Any).new
          node.each do |key, child|
            check_duplicate_yaml_keys(key, depth + 1)
            check_duplicate_yaml_keys(child, depth + 1)
            next unless scalar = yaml_alias_target(key).as?(YAML::Nodes::Scalar)
            parsed = YAML::Any.new(YAML::Schema::Core.parse_scalar(scalar))
            next if parsed == "<<" && key.tag != "tag:yaml.org,2002:str" && yaml_merge_value?(child)
            key.raise("Duplicate YAML key #{parsed.inspect}") unless seen.add?(parsed)
          end
        when YAML::Nodes::Sequence
          node.each { |child| check_duplicate_yaml_keys(child, depth + 1) }
        end
      end

      private def yaml_alias_target(node : YAML::Nodes::Node) : YAML::Nodes::Node
        node.is_a?(YAML::Nodes::Alias) ? (node.value || node) : node
      end

      # A merge can supply defaults for explicit keys in the same mapping.
      # Only keys written directly in that mapping take part in the check.
      private def yaml_merge_value?(node : YAML::Nodes::Node) : Bool
        case target = yaml_alias_target(node)
        when YAML::Nodes::Mapping
          target.tag != "tag:yaml.org,2002:set"
        when YAML::Nodes::Sequence
          target.all? do |item|
            mapping = yaml_alias_target(item)
            mapping.is_a?(YAML::Nodes::Mapping) && mapping.tag != "tag:yaml.org,2002:set"
          end
        else
          false
        end
      end

      # JSON and TOML require string keys. Distinct YAML keys such as `1`
      # and `"1"` must not overwrite one another during an in-place rewrite.
      private def check_yaml_keys(value : YAML::Any, depth : Int32 = 0) : Nil
        Utils::Nesting.check!(depth)
        case raw = value.raw
        when Hash
          seen = Set(String).new
          raw.each do |key, child|
            text = Utils::FrontmatterWriter.key_string(key)
            unless seen.add?(text)
              raise ArgumentError.new("Distinct YAML keys convert to the same key #{text.inspect}")
            end
            check_yaml_keys(child, depth + 1)
          end
        when Array
          raw.each { |child| check_yaml_keys(child, depth + 1) }
        end
      end

      private def yaml_to_toml(content : String) : String?
        # Extract YAML frontmatter
        if match = content.match(YAML_FRONTMATTER_RE)
          yaml_str = match[1]
          body = match[2]

          begin
            yaml_data = parse_yaml_for_conversion(yaml_str)
            toml_str = convert_yaml_to_toml_string(yaml_data)

            "#{TOML_DELIMITER}\n#{toml_str}#{TOML_DELIMITER}\n#{body}"
          rescue ex
            record_error(ex, content)
          end
        end
      end

      private def toml_to_yaml(content : String) : String?
        # Extract TOML frontmatter
        if match = content.match(TOML_FRONTMATTER_RE)
          toml_str = match[1]
          body = match[2]

          begin
            toml_data = TOML.parse(toml_str)
            yaml_str = convert_toml_to_yaml_string(toml_data)

            "#{YAML_DELIMITER}\n#{yaml_str}#{YAML_DELIMITER}\n#{body}"
          rescue ex
            record_error(ex, content)
          end
        end
      end

      private def yaml_to_json(content : String) : String?
        if match = content.match(YAML_FRONTMATTER_RE)
          yaml_str = match[1]
          body = match[2]
          begin
            yaml_data = parse_yaml_for_conversion(yaml_str)
            json_str = yaml_to_json_string(yaml_data)
            "#{json_str}\n#{body}"
          rescue ex
            record_error(ex, content)
          end
        end
      end

      private def toml_to_json(content : String) : String?
        if match = content.match(TOML_FRONTMATTER_RE)
          toml_str = match[1]
          body = match[2]
          begin
            toml_data = TOML.parse(toml_str)
            json_str = toml_to_json_string(toml_data)
            "#{json_str}\n#{body}"
          rescue ex
            record_error(ex, content)
          end
        end
      end

      private def json_to_yaml(content : String) : String?
        return unless parts = split_json_frontmatter(content)
        json_str, body = parts
        begin
          json_data = parse_json_for_conversion(JSON::PullParser.new(json_str))
          yaml_body = convert_json_to_yaml_string(json_data)
          "#{YAML_DELIMITER}\n#{yaml_body}#{YAML_DELIMITER}\n#{body}"
        rescue ex
          record_error(ex, content)
        end
      end

      private def json_to_toml(content : String) : String?
        return unless parts = split_json_frontmatter(content)
        json_str, body = parts
        begin
          json_data = parse_json_for_conversion(JSON::PullParser.new(json_str))
          # Reuse the YAML→TOML builder by going through YAML::Any.
          yaml_any = json_to_yaml_any(json_data)
          toml_body = Utils::FrontmatterWriter::TomlBuilder.new(NULL_OMITTED_KEYS).build(yaml_any)
          "#{TOML_DELIMITER}\n#{toml_body}#{TOML_DELIMITER}\n#{body}"
        rescue ex
          record_error(ex, content)
        end
      end

      # JSON.parse keeps only the last occurrence of a key. Detect duplicates
      # while reading each object, before an in-place rewrite loses values.
      private def parse_json_for_conversion(pull : JSON::PullParser) : JSON::Any
        case pull.kind
        when .begin_object?
          fields = {} of String => JSON::Any
          pull.read_object do |key|
            raise ArgumentError.new("Duplicate JSON key #{key.inspect}") if fields.has_key?(key)
            fields[key] = parse_json_for_conversion(pull)
          end
          JSON::Any.new(fields)
        when .begin_array?
          items = [] of JSON::Any
          pull.read_array { items << parse_json_for_conversion(pull) }
          JSON::Any.new(items)
        else
          JSON::Any.new(pull)
        end
      end

      # Pretty-print a YAML::Any tree as a JSON object (2-space indent).
      private def yaml_to_json_string(yaml : YAML::Any) : String
        return "{}" unless yaml.as_h?
        yaml_any_to_json_any(yaml).to_pretty_json
      end

      # Pretty-print a TOML::Table as a JSON object (2-space indent).
      private def toml_to_json_string(toml : TOML::Table) : String
        root = JSON::Any.new({} of String => JSON::Any)
        hash = root.as_h
        toml.each do |key, value|
          hash[key] = toml_any_to_json_any(value)
        end
        root.to_pretty_json
      end

      # Serialize a frontmatter date/time value without corrupting the calendar day.
      #
      # Frontmatter dates are commonly written as TOML/YAML *local dates* such as
      # `2026-05-20`, which parse to midnight in the local time zone. Rendering
      # those through `to_rfc3339` (always UTC) rolls the day back in any
      # positive-offset zone — e.g. in KST `2026-05-20` becomes
      # `2026-05-19T15:00:00Z`, silently shifting the post's date on a format
      # round-trip. When the value carries no time-of-day we emit a bare
      # `YYYY-MM-DD` date and keep the day; genuine timestamps round-trip as RFC 3339.
      def self.serialize_time(time : Time) : String
        Utils::FrontmatterWriter.serialize_time(time)
      end

      # `depth` guards the cyclic-YAML case (a self-referencing anchor); see
      # `Utils::Nesting`. Every caller already rescues and returns nil, so the
      # conversion is skipped rather than crashing `hwaro tool convert`.
      private def yaml_any_to_json_any(yaml : YAML::Any, depth : Int32 = 0) : JSON::Any
        Utils::Nesting.check!(depth)
        raw = yaml.raw
        case raw
        when Bool    then JSON::Any.new(raw)
        when Int32   then JSON::Any.new(raw.to_i64)
        when Int64   then JSON::Any.new(raw)
        when Float32 then JSON::Any.new(raw.to_f64)
        when Float64 then JSON::Any.new(raw)
        when String  then JSON::Any.new(raw)
        when Time    then JSON::Any.new(FrontmatterConverter.serialize_time(raw))
        when Nil     then JSON::Any.new(nil)
        when Bytes   then JSON::Any.new(Base64.strict_encode(raw))
        when Array
          arr = yaml.as_a.map { |v| yaml_any_to_json_any(v, depth + 1) }
          JSON::Any.new(arr)
        when Hash
          hash = {} of String => JSON::Any
          yaml.as_h.each do |k, v|
            key_str = Utils::FrontmatterWriter.key_string(k)
            hash[key_str] = yaml_any_to_json_any(v, depth + 1)
          end
          JSON::Any.new(hash)
        else
          JSON::Any.new(yaml.to_s)
        end
      end

      private def toml_any_to_json_any(value : TOML::Any, depth : Int32 = 0) : JSON::Any
        Utils::Nesting.check!(depth)
        raw = value.raw
        case raw
        when Bool    then JSON::Any.new(raw)
        when Int64   then JSON::Any.new(raw)
        when Float64 then JSON::Any.new(raw)
        when String  then JSON::Any.new(raw)
        when Time    then JSON::Any.new(FrontmatterConverter.serialize_time(raw))
        when Array
          arr = raw.map do |item|
            item.is_a?(TOML::Any) ? toml_any_to_json_any(item, depth + 1) : JSON::Any.new(item.to_s)
          end
          JSON::Any.new(arr)
        when Hash
          if raw.is_a?(Hash(String, TOML::Any))
            hash = {} of String => JSON::Any
            raw.each do |k, v|
              hash[k] = toml_any_to_json_any(v, depth + 1)
            end
            JSON::Any.new(hash)
          else
            JSON::Any.new(raw.to_s)
          end
        else
          JSON::Any.new(value.to_s)
        end
      end

      # Convert JSON::Any to YAML::Any so the existing TomlBuilder can consume it.
      private def json_to_yaml_any(json : JSON::Any, depth : Int32 = 0) : YAML::Any
        Utils::Nesting.check!(depth)
        raw = json.raw
        case raw
        when Bool    then YAML::Any.new(raw)
        when Int64   then YAML::Any.new(raw)
        when Float64 then YAML::Any.new(raw)
        when String  then YAML::Any.new(raw)
        when Nil     then YAML::Any.new(nil)
        when Array
          arr = json.as_a.map { |v| json_to_yaml_any(v, depth + 1) }
          YAML::Any.new(arr)
        when Hash
          hash = {} of YAML::Any => YAML::Any
          json.as_h.each do |k, v|
            hash[YAML::Any.new(k)] = json_to_yaml_any(v, depth + 1)
          end
          YAML::Any.new(hash)
        else
          YAML::Any.new(json.to_s)
        end
      end

      # Produce the body of a YAML block (without the `---` fences) for a JSON
      # document by routing through the existing YAML converter.
      private def convert_json_to_yaml_string(json : JSON::Any) : String
        yaml_any = json_to_yaml_any(json)
        # Build a hash like the TOML path does so we get identical formatting.
        hash = {} of String => YAML::Any
        if h = yaml_any.as_h?
          h.each do |k, v|
            key_str = Utils::FrontmatterWriter.key_string(k)
            hash[key_str] = v
          end
        end
        # An empty mapping serializes as `--- {}`, which would end up
        # embedded verbatim inside the new fences; emit an empty block.
        return "" if hash.empty?
        hash.to_yaml.lchop("---\n")
      end

      private def convert_yaml_to_toml_string(yaml : YAML::Any, indent : Int32 = 0) : String
        Utils::FrontmatterWriter::TomlBuilder.new(NULL_OMITTED_KEYS).build(yaml)
      end

      private def convert_toml_to_yaml_string(toml : TOML::Table) : String
        yaml_hash = toml_to_hash(toml)
        # See convert_json_to_yaml_string: `{}` must not leak into the fences.
        return "" if yaml_hash.empty?
        yaml_hash.to_yaml.lchop("---\n")
      end

      private def toml_to_hash(toml : TOML::Table) : Hash(String, YAML::Any)
        result = {} of String => YAML::Any

        toml.each do |key, value|
          result[key] = toml_value_to_yaml(value)
        end

        result
      end

      private def toml_value_to_yaml(value : TOML::Any) : YAML::Any
        Utils::FrontmatterWriter.toml_to_yaml_any(value)
      end
    end
  end
end
