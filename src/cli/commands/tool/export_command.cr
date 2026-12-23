# Export command for exporting content to other platforms
#
# This command exports hwaro content to other static site generator formats.
# Usage:
#   hwaro tool export <target-type> [options]

require "option_parser"
require "../../metadata"
require "../../../config/options/export_options"
require "../../../services/exporters/base"
require "../../../services/exporters/hugo_exporter"
require "../../../services/exporters/jekyll_exporter"
require "../../../utils/errors"
require "../../../utils/source_root"
require "../../../utils/logger"

module Hwaro
  module CLI
    module Commands
      module Tool
        class ExportCommand
          NAME               = "export"
          DESCRIPTION        = "Export content to other platforms"
          POSITIONAL_ARGS    = ["target-type"]
          POSITIONAL_CHOICES = ["hugo", "jekyll"]

          FLAGS = [
            FlagInfo.new(short: "-o", long: "--output", description: "Output directory (default: export)", takes_value: true, value_hint: "DIR"),
            CONTENT_DIR_FLAG,
            DRAFTS_FLAG,
            DRY_RUN_FLAG,
            VERBOSE_FLAG,
            JSON_FLAG,
            QUIET_FLAG,
            HELP_FLAG,
          ]

          def self.metadata : CommandInfo
            CommandInfo.new(
              name: NAME,
              description: DESCRIPTION,
              flags: FLAGS,
              positional_args: POSITIONAL_ARGS,
              positional_choices: POSITIONAL_CHOICES
            )
          end

          def run(args : Array(String))
            options, json_output = parse_options(args)

            Runner.enable_json_mode! if json_output

            supported = POSITIONAL_CHOICES.join(", ")

            if options.target_type.empty?
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: "missing <target-type> argument",
                hint: "Usage: hwaro tool export <target-type> — supported: #{supported}.",
              )
            end

            exporter = case options.target_type
                       when "hugo"
                         Services::Exporters::HugoExporter.new
                       when "jekyll"
                         Services::Exporters::JekyllExporter.new
                       else
                         raise Hwaro::HwaroError.new(
                           code: Hwaro::Errors::HWARO_E_USAGE,
                           message: "unknown target type: #{options.target_type}",
                           hint: "Supported: #{supported}.",
                         )
                       end

            # `-o` was stored verbatim, so `-o .` (or `-o ""`, or `-o content`)
            # made every destination collapse back onto the source file the
            # exporter had just read — rewriting the project's own content/ in
            # place and still exiting 0. Validate before the receipt so the
            # failure is reported instead of a bogus "exported" header.
            Services::Exporters::Base.guard_output_dir!(options.output_dir, options.content_dir)
            Utils::SourceRoot.guard!(options.content_dir)

            receipt = Logger::Receipt.new(NAME, options.target_type)
              .row("source", options.content_dir)
              .row("output", options.output_dir)
            receipt.row("mode", "dry run — nothing will be written") if options.dry_run
            receipt.emit

            exporter.dry_run = options.dry_run
            result = exporter.run(options)

            if json_output
              # A run that failed before looking at any file (no content
              # files) is a plain error: the standard envelope. Per-file
              # failures keep the manifest (it lists what was written) and
              # exit with the same classified status the human path raises.
              Runner.exit_with_error_payload(failure(result)) if !result.success && result.error_count == 0
              puts({
                "success"        => result.success,
                "dry_run"        => options.dry_run,
                "exported_count" => result.exported_count,
                "skipped_count"  => result.skipped_count,
                "error_count"    => result.error_count,
                "files"          => exporter.file_actions,
              }.to_json)
              exit(failure(result).exit_code) unless result.success
              return
            end

            unless result.success
              # A classified error instead of the old bare `exit(1)`: every
              # sibling tool command reports failures through HwaroError, so
              # the exit code lands in the documented IO class. A run with
              # ANY per-file error fails here — `success` no longer reports
              # a partial export as clean.
              raise failure(result)
            end

            summary = "#{result.exported_count} files · #{result.skipped_count} skipped"
            summary += " · #{result.error_count} errors" if result.error_count > 0
            Logger.info "" if Logger.color_enabled?
            Logger.outcome(options.dry_run ? "would export" : "exported", summary, glyph: result.error_count > 0 ? :err : :result)

            overwritten = exporter.file_actions.count { |a| a.action == "overwritten" }
            if overwritten > 0
              Logger.warn "#{overwritten} existing file(s) #{options.dry_run ? "would be" : "were"} overwritten in #{options.output_dir} (re-exports replace previous output)."
            end
          end

          private def failure(result : Services::Exporters::ExportResult) : Hwaro::HwaroError
            Hwaro::Errors.per_file_failure(result.message, result.error_count, result.content_error_count)
          end

          private def parse_options(args : Array(String)) : {Config::Options::ExportOptions, Bool}
            output_dir = "export"
            content_dir = "content"
            drafts = false
            verbose = false
            dry_run = false
            json_output = false
            positional = [] of String

            supported_targets = POSITIONAL_CHOICES.join("|")

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool export <#{supported_targets}> [options]"
              parser.on("-o DIR", "--output DIR", "Output directory (default: export)") { |dir| output_dir = dir }
              CLI.register_flag(parser, CONTENT_DIR_FLAG) { |v| content_dir = v }
              CLI.register_flag(parser, DRAFTS_FLAG) { |_| drafts = true }
              CLI.register_flag(parser, DRY_RUN_FLAG) { |_| dry_run = true }
              CLI.register_flag(parser, VERBOSE_FLAG) { |_| verbose = true }
              CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) do |_|
                Logger.result parser.to_s
                Logger.result ""
                Logger.result "Supported targets: #{POSITIONAL_CHOICES.join(", ")}"
                exit
              end
              parser.unknown_args do |before_dash, after_dash|
                CLI.reject_unknown_flag!(before_dash)
                positional = before_dash + after_dash
              end
            end

            target_type = positional.shift? || ""

            # Mirror `tool import`: a second positional is almost always an
            # attempted destination directory, and silently dropping it wrote
            # the export somewhere else. The output directory is `-o`.
            unless positional.empty?
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: "unexpected extra argument(s): '#{positional.join("', '")}'",
                hint: "hwaro tool export takes <#{supported_targets}>. To choose the output directory, pass -o/--output DIR.",
              )
            end

            options = Config::Options::ExportOptions.new(
              target_type: target_type,
              output_dir: output_dir,
              content_dir: content_dir,
              drafts: drafts,
              verbose: verbose,
              dry_run: dry_run,
            )
            {options, json_output}
          end
        end
      end
    end
  end
end
