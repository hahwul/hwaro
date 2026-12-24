# Validate command for checking content file quality
#
# This command validates content files for frontmatter completeness,
# accessibility, and structural correctness.
# Usage:
#   hwaro tool validate [options]

require "json"
require "option_parser"
require "toml"
require "../../metadata"
require "../../../services/content_validator"
require "../../../services/html_validator"
require "../../../content/front_matter_schema"
require "../../../utils/errors"
require "../../../utils/source_root"
require "../../../utils/logger"
require "../../../utils/text_utils"

module Hwaro
  module CLI
    module Commands
      module Tool
        class ValidateCommand
          NAME               = "validate"
          DESCRIPTION        = "Validate content frontmatter and markup"
          POSITIONAL_ARGS    = [] of String
          POSITIONAL_CHOICES = [] of String

          HTML_FLAG         = FlagInfo.new(short: nil, long: "--html", description: "Check accessibility in built HTML")
          OUTPUT_FLAG       = FlagInfo.new(short: "-o", long: "--output", description: "Build output directory (with --html)", takes_value: true, value_hint: "DIR")
          STRICT_FLAG       = FlagInfo.new(short: nil, long: "--strict", description: "Treat warnings as errors when computing the exit code")
          MAX_WARNINGS_FLAG = FlagInfo.new(short: nil, long: "--max-warnings", description: "Exit non-zero when warning count exceeds N (default: unlimited)", takes_value: true, value_hint: "N")

          FLAGS = [
            CONTENT_DIR_FLAG,
            HTML_FLAG,
            OUTPUT_FLAG,
            STRICT_FLAG,
            MAX_WARNINGS_FLAG,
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
            content_dir : String? = nil
            html = false
            output_dir : String? = nil
            json_output = false
            strict_mode = false
            max_warnings = -1 # < 0 means "unlimited"

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool validate [options]"
              CLI.register_flag(parser, CONTENT_DIR_FLAG) { |v| content_dir = v }
              CLI.register_flag(parser, HTML_FLAG) { |_| html = true }
              CLI.register_flag(parser, OUTPUT_FLAG) { |v| output_dir = v }
              CLI.register_flag(parser, STRICT_FLAG) { |_| strict_mode = true }
              CLI.register_flag(parser, MAX_WARNINGS_FLAG) do |v|
                parsed = v.to_i?
                unless parsed && parsed >= 0
                  raise Hwaro::HwaroError.new(
                    code: Hwaro::Errors::HWARO_E_USAGE,
                    message: "Invalid --max-warnings value: #{v}",
                    hint: "Pass a non-negative integer, e.g. --max-warnings 0.",
                  )
                end
                max_warnings = parsed
              end
              CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
              parser.unknown_args do |before_dash, after_dash|
                CLI.reject_unknown_flag!(before_dash)
                unknown = before_dash + after_dash
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "unexpected extra argument(s): '#{unknown.join("', '")}'",
                  hint: "hwaro tool validate accepts options only.",
                ) unless unknown.empty?
              end
            end

            Runner.enable_json_mode! if json_output

            requested_content_dir = content_dir
            requested_output = output_dir
            directory = requested_content_dir || "content"
            schema_results = [] of {String, Content::FrontMatterSchema::Result}
            begin
              if (html && content_dir) || (!html && output_dir)
                raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "Use --output with --html and --content-dir for source validation.")
              end

              if html
                directory = requested_output || configured_output_dir
                issues = Services::HtmlValidator.new(directory).run
              else
                Utils::SourceRoot.guard!(directory)
                issues = Services::ContentValidator.new(directory).run
                # Use the build's own schema check so both commands agree.
                if config = load_schema_config(directory)
                  schema_results = Services::Doctor.content_schema_results(directory, config)
                  schema_results.each do |_, result|
                    issues.concat(result.violations.map { |v| Services::Doctor.schema_issue(v) })
                  end
                end
              end
            rescue ex
              if json_output
                # Keep a classified failure's own code and hint instead of
                # re-labelling every one of them HWARO_E_CONTENT.
                err = ex.as?(Hwaro::HwaroError) || Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_CONTENT,
                  message: ex.message || "validate failed",
                )
                Runner.exit_with_error_payload(err)
              else
                raise ex
              end
            end

            if json_output
              findings = issues.map do |issue|
                {
                  "file"     => issue.file,
                  "line"     => issue.line,
                  "rule"     => issue.id,
                  "severity" => issue.level.to_s,
                  "message"  => issue.message,
                }
              end
              if schema_results.empty?
                puts({"findings" => findings}.to_json)
              else
                # The defaults each schema'd page takes for its missing fields.
                defaults = {} of String => Hash(String, Models::SchemaValue)
                schema_results.each { |file, result| defaults[file] = result.defaults unless result.defaults.empty? }
                puts({"findings" => findings, "defaults" => defaults}.to_json)
              end
              # Exit non-zero on hard errors so CI can gate on broken content
              # (mirrors `hwaro doctor`'s exit-code behavior).
              exit(exit_code_for(issues, strict: strict_mode, max_warnings: max_warnings))
            end

            Logger.heading("validate", directory)

            if Logger.quiet?
              # `Logger.item` is silenced by --quiet, which left a failing run
              # with exit 5 and no output at all. Errors and warnings still
              # reach stderr under --quiet: one line per finding.
              issues.each do |issue|
                line = "#{Utils::TextUtils.strip_control(issue.file || "(unknown)")}: " \
                       "#{issue_message(issue)}"
                case issue.level
                when :error   then Logger.error line
                when :warning then Logger.warn line
                end
              end
              code = exit_code_for(issues, strict: strict_mode, max_warnings: max_warnings)
              exit(code) if code != Hwaro::Errors::EXIT_SUCCESS
              return
            end

            if issues.empty?
              Logger.outcome("checked", html ? "no HTML findings" : "no issues found — content looks great")
              return
            end

            # TTY already gets its blank line from `heading`; keep the plain
            # form's historical blank so piped output stays byte-identical.
            Logger.info "" unless Logger.color_enabled?

            # Group by file: a dim file label, then one glyph item per issue.
            # Same severity glyphs as `hwaro doctor` so findings read the same
            # everywhere.
            by_file = issues.group_by(&.file)

            by_file.each do |file, file_issues|
              Logger.section(Utils::TextUtils.strip_control(file || "(unknown)"))
              file_issues.each { |issue| print_issue(issue) }
              Logger.info ""
            end

            # Summary — one severity-aware outcome line (mirrors `hwaro doctor`).
            errors = issues.count { |i| i.level == :error }
            warnings = issues.count { |i| i.level == :warning }
            infos = issues.count { |i| i.level == :info }

            worst = errors > 0 ? :err : (warnings > 0 ? :warn : :result)
            summary = "#{errors} #{errors == 1 ? "error" : "errors"} · " \
                      "#{warnings} #{warnings == 1 ? "warning" : "warnings"} · " \
                      "#{infos} info"
            Logger.outcome("checked", summary, worst)

            # Gate CI on hard errors (matches `hwaro doctor`).
            code = exit_code_for(issues, strict: strict_mode, max_warnings: max_warnings)
            exit(code) if code != Hwaro::Errors::EXIT_SUCCESS
          end

          private def configured_output_dir : String
            if File.file?("config.toml")
              Models::Config.load(env: ENV["HWARO_ENV"]?.presence).build.output_dir || "public"
            else
              "public"
            end
          end

          # The config of the project `content_dir` belongs to (the
          # `config.toml` beside it), loaded only when it declares
          # `[[content.schema]]`: validate is a content linter, so a config
          # problem unrelated to schemas stays `hwaro build`'s to report. A
          # declared but malformed schema still raises (HWARO_E_CONFIG). Load
          # warnings belong to `hwaro build` / `doctor`.
          private def load_schema_config(content_dir : String) : Models::Config?
            path = File.join(File.dirname(File.expand_path(content_dir)), "config.toml")
            env = ENV["HWARO_ENV"]?.presence
            return unless declares_schema?(path) || (env && declares_schema?(File.join(File.dirname(path), "config.#{env}.toml")))
            previous = Logger.level
            Logger.level = Logger::Level::Error
            begin
              Models::Config.load(path, env: env)
            ensure
              Logger.level = previous
            end
          end

          private def declares_schema?(path : String) : Bool
            return false unless File.file?(path)
            begin
              # Substituted like Config.load: an unquoted `${VAR}` is not TOML.
              text = Utils::TextUtils.strip_bom(File.read(path))
              TOML.parse(Utils::EnvSubstitutor.substitute_toml(text)[0])["content"]?.try(&.as_h?).try(&.has_key?("schema")) || false
            rescue
              false
            end
          end

          # Mirrors `hwaro doctor`'s exit policy: hard errors keep their
          # category exit code (`EXIT_CONTENT` — everything validate reports
          # is content), while warning-driven failures (`--strict`,
          # `--max-warnings`) exit `EXIT_GENERIC` so a consumer can still
          # tell a broken file from a tightened gate.
          private def exit_code_for(issues : Array(Services::Issue), strict : Bool, max_warnings : Int32) : Int32
            errors = issues.count { |i| i.level == :error }
            warnings = issues.count { |i| i.level == :warning }
            return Hwaro::Errors::EXIT_CONTENT if errors > 0
            return Hwaro::Errors::EXIT_GENERIC if strict && warnings > 0
            return Hwaro::Errors::EXIT_GENERIC if max_warnings >= 0 && warnings > max_warnings
            Hwaro::Errors::EXIT_SUCCESS
          end

          # Issue messages quote author-controlled text (tags, link targets,
          # image markup), so escapes are stripped HERE — at the render layer —
          # and never in the model. `--json` above must emit the author's
          # bytes verbatim, or a consumer cannot locate the tag it is being
          # told about.
          private def print_issue(issue : Services::Issue)
            glyph = case issue.level
                    when :error   then :err
                    when :warning then :warn
                    else               :info
                    end
            Logger.item(issue_message(issue), glyph: glyph, indent: 4)
          end

          private def issue_message(issue : Services::Issue) : String
            message = Utils::TextUtils.strip_control(issue.message)
            return message unless issue.category == "html"
            line = issue.line
            line ? "line #{line} [#{issue.id}] #{message}" : "[#{issue.id}] #{message}"
          end
        end
      end
    end
  end
end
