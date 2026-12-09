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
        class ExplainTemplateCommand
          NAME               = "explain-template"
          DESCRIPTION        = "Explain which template a content page or section uses"
          POSITIONAL_ARGS    = ["PATH_OR_URL"]
          POSITIONAL_CHOICES = [] of String
          FLAGS              = [INPUT_DIR_FLAG, ENV_FLAG, JSON_FLAG, QUIET_FLAG, HELP_FLAG]

          def self.metadata : CommandInfo
            CommandInfo.new(name: NAME, description: DESCRIPTION, flags: FLAGS,
              positional_args: POSITIONAL_ARGS, positional_choices: POSITIONAL_CHOICES)
          end

          def run(args : Array(String)) : Nil
            options = Config::Options::BuildOptions.new(env: ENV["HWARO_ENV"]?.presence)
            input_dir : String? = nil
            json_output = false
            targets = [] of String

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool explain-template [options] PATH_OR_URL"
              CLI.register_flag(parser, INPUT_DIR_FLAG) { |value| input_dir = value }
              CLI.register_flag(parser, ENV_FLAG) { |value| options.env = value }
              CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
              parser.unknown_args do |before_dash, after_dash|
                CLI.reject_unknown_flag!(before_dash)
                targets.concat(before_dash)
                targets.concat(after_dash)
              end
            end

            Runner.enable_json_mode! if json_output
            Logger.quiet = true
            begin
              unless targets.size == 1
                raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "hwaro tool explain-template requires one content path or URL.")
              end
              if dir = input_dir
                unless Dir.exists?(dir)
                  raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO,
                    message: "Input directory does not exist: #{dir.inspect}")
                end
                Dir.cd(dir)
              end
              report = Core::Build::Builder.new.explain_template(targets.first, options)
            rescue ex : Hwaro::HwaroError
              Runner.exit_with_error_payload(ex) if json_output
              raise ex
            end

            if json_output
              puts report.to_json
            else
              print_report(report)
            end
          end

          private def print_report(report : Core::Build::Builder::TemplateExplanation) : Nil
            Logger.result Utils::TextUtils.strip_control("#{report.source} → #{report.url}")
            result = case report.status
                     when "redirect"    then "Built-in redirect page"
                     when "unpublished" then "No public HTML for this source"
                     when "raw-content" then "Rendered content without a layout"
                     else                    report.selected.try { |choice| choice.file || choice.reason }
                     end
            Logger.result Utils::TextUtils.strip_control("Layout: #{result}")
            report.candidates.each do |candidate|
              file = candidate.file || "templates/#{candidate.name}.html"
              detail = candidate.source ? "#{candidate.reason}, #{candidate.source}" : candidate.reason
              outcome = candidate.available ? "selected" : "missing"
              Logger.result Utils::TextUtils.strip_control("  #{file} · #{detail} · #{outcome}")
            end
          end
        end
      end
    end
  end
end
