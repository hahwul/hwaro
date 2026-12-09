require "json"
require "../models/config"
require "../utils/build_output"
require "../utils/errors"
require "../utils/path_utils"
require "../utils/text_utils"

module Hwaro
  module Services
    class OutputBudget
      private record Rule, pattern : String, max_bytes : Int64

      record Violation, path : String, pattern : String, bytes : Int64, max_bytes : Int64, over_bytes : Int64 do
        include JSON::Serializable
      end

      record Report, output_dir : String, checked_files : Int32, matched_files : Int32, violations : Array(Violation) do
        include JSON::Serializable
      end

      def initialize(@config : Models::Config, @output_dir : String)
      end

      def run : Report
        if @output_dir.blank?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Pass a nonempty build output directory.")
        end
        rules = load_rules
        root = Path[@output_dir].expand
        output = Utils::BuildOutput.oracle(root.to_s, tool: "stats --budgets")
        unless output.usable?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
            message: output.hint || "No build output to measure.")
        end

        checked = matched = 0
        violations = [] of Violation
        Utils::BuildOutput.each_regular_file(root.to_s) do |path, info|
          checked += 1
          relative = Path[path].relative_to(root).to_posix.to_s
          next unless rule = rules.find { |entry| Utils::PathUtils.glob_match?(entry.pattern, relative) }
          matched += 1
          bytes = info.size
          next if bytes <= rule.max_bytes
          violations << Violation.new(relative.scrub, rule.pattern.scrub, bytes, rule.max_bytes, bytes - rule.max_bytes)
        end
        if checked.zero?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
            message: "No regular files found in #{@output_dir.inspect}.", hint: "Run `hwaro build` or pass --output DIR.")
        end

        violations.sort_by! { |item| {-item.over_bytes, item.path} }
        Report.new(@output_dir.scrub, checked, matched, violations)
      rescue ex : File::Error
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO,
          message: "Could not measure build output #{@output_dir.inspect}: #{Utils::TextUtils.strip_control(ex.message.to_s)}")
      end

      private def load_rules : Array(Rule)
        raw = @config.raw["build"]?.try(&.as_h?).try &.["budgets"]?
        entries = raw.try(&.as_a?)
        if entries.nil? || entries.empty?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Configure at least one [[build.budgets]] rule for --budgets.")
        end

        entries.map_with_index do |entry, index|
          table = entry.as_h?
          pattern = table.try(&.["pattern"]?).try(&.as_s?).try(&.strip.presence)
          limit = table.try(&.["max_bytes"]?).try(&.as_i64?)
          label = "[[build.budgets]] entry ##{index + 1}"
          unless pattern && limit && limit >= 0
            raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG,
              message: "#{label} requires a nonempty pattern and a non-negative integer max_bytes.")
          end
          if error = Utils::PathUtils.glob_syntax_error(pattern)
            raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG,
              message: "#{label} has an invalid pattern: #{error}.")
          end
          Rule.new(pattern, limit)
        end
      end
    end
  end
end
