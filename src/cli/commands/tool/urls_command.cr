# URLs command: preview the URLs a build would publish
#
# Usage:
#   hwaro tool urls          - One URL per line, sorted
#   hwaro tool urls --json   - URLs with their kind and source file

require "json"
require "option_parser"
require "../../metadata"
require "../../../core/build/builder"
require "../../../services/url_diff"
require "../../../utils/text_utils"
require "../../../utils/errors"
require "../../../utils/logger"

module Hwaro
  module CLI
    module Commands
      module Tool
        class UrlsCommand
          # Single source of truth for command metadata
          NAME               = "urls"
          DESCRIPTION        = "Preview the URLs a build would publish (no rendering, no output)"
          POSITIONAL_ARGS    = [] of String
          POSITIONAL_CHOICES = [] of String

          DIFF_FLAG            = FlagInfo.new(short: nil, long: "--diff", description: "Compare planned URLs with a previous --json snapshot", takes_value: true, value_hint: "FILE")
          FAIL_ON_REMOVAL_FLAG = FlagInfo.new(short: nil, long: "--fail-on-removal", description: "Exit non-zero if --diff finds removed URLs")

          # Flags defined here are used both for OptionParser and completion generation
          FLAGS = [
            INPUT_DIR_FLAG,
            ENV_FLAG,
            DRAFTS_FLAG,
            INCLUDE_EXPIRED_FLAG,
            INCLUDE_FUTURE_FLAG,
            DIFF_FLAG,
            FAIL_ON_REMOVAL_FLAG,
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
            # HWARO_ENV selects the config overlay exactly as it does for
            # `hwaro build`; `--env` overrides it.
            options = Config::Options::BuildOptions.new(env: ENV["HWARO_ENV"]?.presence)
            input_dir : String? = nil
            json_output = false
            diff_path : String? = nil
            fail_on_removal = false

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool urls [options]"
              CLI.register_flag(parser, INPUT_DIR_FLAG) { |v| input_dir = v }
              CLI.register_flag(parser, ENV_FLAG) { |v| options.env = v }
              CLI.register_flag(parser, DRAFTS_FLAG) { |_| options.drafts = true }
              CLI.register_flag(parser, INCLUDE_EXPIRED_FLAG) { |_| options.include_expired = true }
              CLI.register_flag(parser, INCLUDE_FUTURE_FLAG) { |_| options.include_future = true }
              CLI.register_flag(parser, DIFF_FLAG) { |v| diff_path = v }
              CLI.register_flag(parser, FAIL_ON_REMOVAL_FLAG) { |_| fail_on_removal = true }
              CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
              parser.unknown_args do |before_dash, after_dash|
                CLI.reject_unknown_flag!(before_dash)
                unknown = before_dash + after_dash
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "unexpected extra argument(s): '#{unknown.join("', '")}'",
                  hint: "hwaro tool urls accepts options only.",
                ) unless unknown.empty?
              end
            end

            Runner.enable_json_mode! if json_output
            # The URL list is the only thing on stdout: the build phases'
            # info lines stay off it (warnings still reach stderr).
            Logger.quiet = true

            begin
              if fail_on_removal && diff_path.nil?
                raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "--fail-on-removal requires --diff FILE.")
              end
              baseline = diff_path.try { |path| Services::UrlDiff.read_baseline(path) }
              if dir = input_dir
                unless Dir.exists?(dir)
                  raise Hwaro::HwaroError.new(
                    code: Hwaro::Errors::HWARO_E_IO,
                    message: "Input directory does not exist: #{dir}",
                  )
                end
                Dir.cd(dir)
              end
              urls = Core::Build::Builder.new.plan_urls(options).sort_by!(&.url)
            rescue ex : Hwaro::HwaroError
              Runner.exit_with_error_payload(ex) if json_output
              raise ex
            end

            if baseline
              report = Services::UrlDiff.compare(baseline, urls)
              if json_output
                puts report.to_json
              else
                print_diff(report)
              end
              exit(Hwaro::Errors::EXIT_GENERIC) if fail_on_removal && !report.removed.empty?
            elsif json_output
              puts({
                "count" => urls.size,
                "urls"  => urls.map { |entry| {"url" => entry.url, "kind" => entry.kind, "source" => entry.source} },
              }.to_json)
            else
              # One URL per line, whatever a file name or alias holds.
              urls.each { |entry| Logger.result entry.url.gsub('\n', "%0A").gsub('\r', "%0D") }
            end
          end

          private def print_diff(report : Services::UrlDiff::Report) : Nil
            report.added.each { |entry| Logger.result "+ #{display_url(entry.url)}" }
            report.removed.each do |entry|
              target = entry.target
              hint = target ? " (consider an alias on #{display_url(target)})" : ""
              Logger.result "- #{display_url(entry.url)}#{hint}"
            end
            report.redirected.each do |entry|
              target = entry.target
              destination = target ? " → #{display_url(target)}" : ""
              Logger.result "~ #{display_url(entry.url)}#{destination} (alias)"
            end
            Logger.result "#{report.added.size} added · #{report.removed.size} removed · #{report.redirected.size} redirected"
          end

          private def display_url(url : String) : String
            Utils::TextUtils.strip_control(url.gsub('\n', "%0A").gsub('\r', "%0D"))
          end
        end
      end
    end
  end
end
