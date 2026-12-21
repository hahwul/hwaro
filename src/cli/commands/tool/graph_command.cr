require "json"
require "option_parser"
require "../../metadata"
require "../../../core/build/builder"
require "../../../utils/errors"
require "../../../utils/text_utils"

module Hwaro
  module CLI
    module Commands
      module Tool
        class GraphCommand
          NAME                = "graph"
          DESCRIPTION         = "List content links and pages with no incoming body links"
          POSITIONAL_ARGS     = [] of String
          POSITIONAL_CHOICES  = [] of String
          LANGUAGE_FLAG       = FlagInfo.new(short: nil, long: "--language", description: "Limit the graph to one language", takes_value: true, value_hint: "CODE")
          ORPHANS_FLAG        = FlagInfo.new(short: nil, long: "--orphans-only", description: "List only URLs with no incoming body links")
          FOLLOW_ALIASES_FLAG = FlagInfo.new(short: nil, long: "--follow-aliases", description: "Count links to published aliases toward the destination page or section")
          FLAGS               = [INPUT_DIR_FLAG, ENV_FLAG, LANGUAGE_FLAG, ORPHANS_FLAG, FOLLOW_ALIASES_FLAG, JSON_FLAG, QUIET_FLAG, HELP_FLAG]

          def self.metadata : CommandInfo
            CommandInfo.new(name: NAME, description: DESCRIPTION, flags: FLAGS,
              positional_args: POSITIONAL_ARGS, positional_choices: POSITIONAL_CHOICES)
          end

          def run(args : Array(String)) : Nil
            options = Config::Options::BuildOptions.new(env: ENV["HWARO_ENV"]?.presence)
            input_dir : String? = nil
            json_output = false
            orphans_only = false
            follow_aliases = false
            language : String? = nil

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool graph [options]"
              CLI.register_flag(parser, INPUT_DIR_FLAG) { |value| input_dir = value }
              CLI.register_flag(parser, ENV_FLAG) { |value| options.env = value }
              CLI.register_flag(parser, LANGUAGE_FLAG) { |value| language = CLI.utf8_flag!("--language", value) }
              CLI.register_flag(parser, ORPHANS_FLAG) { orphans_only = true }
              CLI.register_flag(parser, FOLLOW_ALIASES_FLAG) { follow_aliases = true }
              CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
              parser.unknown_args do |before_dash, after_dash|
                CLI.reject_unknown_flag!(before_dash)
                unless before_dash.empty? && after_dash.empty?
                  raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
                    message: "hwaro tool graph accepts options only.")
                end
              end
            end

            Runner.enable_json_mode! if json_output
            Logger.quiet = true
            begin
              if dir = input_dir
                unless Dir.exists?(dir)
                  raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO,
                    message: "Input directory does not exist: #{dir.inspect}")
                end
                Dir.cd(dir)
              end
              report = Core::Build::Builder.new.content_graph(options, language, orphans_only: orphans_only, follow_aliases: follow_aliases)
            rescue ex : Hwaro::HwaroError
              Runner.exit_with_error_payload(ex) if json_output
              raise ex
            end

            if json_output
              puts orphans_only ? {without_incoming: report[:without_incoming]}.to_json : report.to_json
            elsif orphans_only
              report[:without_incoming].each { |url| Logger.result Utils::TextUtils.strip_control(url) }
            else
              Logger.result "#{report[:nodes].size} pages · #{report[:edges].size} body links"
              report[:edges].each do |edge|
                Logger.result Utils::TextUtils.strip_control("  #{edge[:from]} → #{edge[:to]}")
              end
              Logger.result "No incoming body links (#{report[:without_incoming].size})"
              report[:without_incoming].each { |url| Logger.result Utils::TextUtils.strip_control("  #{url}") }
            end
          end
        end
      end
    end
  end
end
