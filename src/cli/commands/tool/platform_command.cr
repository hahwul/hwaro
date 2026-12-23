require "file_utils"
require "option_parser"
require "../../metadata"
require "./file_generator"
require "../../../utils/command_suggester"
require "../../../utils/errors"
require "../../../utils/source_root"
require "../../../utils/logger"
require "../../../utils/file_safe"
require "../../../services/platform_config"
require "../../../models/config"

module Hwaro
  module CLI
    module Commands
      module Tool
        class PlatformCommand
          # Single source of truth for command metadata
          NAME               = "platform"
          DESCRIPTION        = "Generate platform config and CI/CD workflow files"
          POSITIONAL_ARGS    = ["platform"]
          POSITIONAL_CHOICES = Services::PlatformConfig::SUPPORTED_PLATFORMS

          FLAGS = FileGenerator::FLAGS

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
            platform : String? = nil
            output_path : String? = nil
            stdout_mode = false
            force = false

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool platform <#{Services::PlatformConfig::SUPPORTED_PLATFORMS.join("|")}> [options]"
              parser.on("-o PATH", "--output PATH", "Output file path (default: auto-detected)") { |p| output_path = p }
              parser.on("--stdout", "Print to stdout instead of writing file") { stdout_mode = true }
              parser.on("-f", "--force", "Overwrite existing file without warning") { force = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) do |_|
                Logger.result parser.to_s
                Logger.result ""
                Logger.result "Supported platforms:"
                Services::PlatformConfig::SUPPORTED_PLATFORMS.each do |p|
                  Logger.result "  #{p}"
                end
                exit
              end
              parser.unknown_args do |before_dash, after_dash|
                # An unknown flag lands here too; report it as the parser
                # would rather than blaming the (valid) positional.
                if flag = before_dash.find { |arg| arg.starts_with?('-') && arg != "-" }
                  raise OptionParser::InvalidOption.new(flag)
                end
                unknown = before_dash + after_dash
                # A second positional is usually an attempted output path or
                # a second platform; silently dropping it wrote one default
                # file and exited 0.
                unless unknown.size <= 1
                  raise Hwaro::HwaroError.new(
                    code: Hwaro::Errors::HWARO_E_USAGE,
                    message: "unexpected extra argument(s): '#{unknown[1..].join("', '")}'",
                    hint: "hwaro tool platform takes a single <platform>. To choose the output file, pass -o/--output PATH.",
                  )
                end
                platform = unknown.first? if unknown.present?
              end
            end

            supported = Services::PlatformConfig::SUPPORTED_PLATFORMS.join(", ")

            # Classified usage errors (exit 2), like every sibling `tool`
            # subcommand. These two used to print an unclassified message and
            # exit 1 — the same status the "file already exists" refusal and a
            # genuine write failure use, so a caller could not tell a typo from
            # a real error.
            unless platform_name = platform
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: "missing <platform> argument",
                hint: "Usage: hwaro tool platform <platform> — supported: #{supported}.",
              )
            end

            unless Services::PlatformConfig::SUPPORTED_PLATFORMS.includes?(platform_name)
              if suggestion = Utils::CommandSuggester.suggest(platform_name, Services::PlatformConfig::SUPPORTED_PLATFORMS)
                STDERR.puts "Did you mean '#{suggestion}'?"
              end
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: "unsupported platform: #{platform_name}",
                hint: "Supported: #{supported}.",
              )
            end

            has_project_config = File.exists?("config.toml")
            config = if has_project_config
                       Models::Config.load
                     else
                       Logger.warn "config.toml not found. Running outside a Hwaro project directory?"
                       Models::Config.new
                     end
            Utils::SourceRoot.guard_project!
            generator = Services::PlatformConfig.new(config, plan_aliases: has_project_config)
            content = generator.generate(platform_name)
            filename = if op = output_path
                         op
                       else
                         generator.output_filename(platform_name)
                       end

            FileGenerator.emit(filename, content, stdout_mode, force)
          end
        end
      end
    end
  end
end
