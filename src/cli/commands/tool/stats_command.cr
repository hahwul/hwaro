# Stats command for displaying content statistics
#
# This command shows content statistics including post counts,
# word count metrics, tag distribution, and publishing frequency.
# Usage:
#   hwaro tool stats [options]

require "json"
require "option_parser"
require "../../metadata"
require "../../../services/content_stats"
require "../../../services/output_budget"
require "../../../utils/errors"
require "../../../utils/source_root"
require "../../../utils/logger"
require "../../../utils/text_utils"

module Hwaro
  module CLI
    module Commands
      module Tool
        class StatsCommand
          NAME               = "stats"
          DESCRIPTION        = "Show content statistics"
          POSITIONAL_ARGS    = [] of String
          POSITIONAL_CHOICES = [] of String

          # Historical default for the tag chart; `--top` overrides it.
          DEFAULT_TOP_TAGS = 15

          BUDGETS_FLAG = FlagInfo.new(short: nil, long: "--budgets", description: "Check build output against [[build.budgets]]")
          STRICT_FLAG  = FlagInfo.new(short: nil, long: "--strict", description: "Fail if an output size budget is exceeded")
          OUTPUT_FLAG  = FlagInfo.new(short: "-o", long: "--output", description: "Output directory for --budgets", takes_value: true, value_hint: "DIR")

          TOP_FLAG = FlagInfo.new(short: nil, long: "--top", description: "Limit text output to N tags or budget violations (default: #{DEFAULT_TOP_TAGS})", takes_value: true, value_hint: "N")

          FLAGS = [
            CONTENT_DIR_FLAG,
            TOP_FLAG,
            BUDGETS_FLAG,
            STRICT_FLAG,
            OUTPUT_FLAG,
            ENV_FLAG,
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
            content_dir = "content"
            explicit_content_dir = false
            budgets = false
            strict = false
            output_dir : String? = nil
            env : String? = nil
            json_output = false
            top = DEFAULT_TOP_TAGS

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro tool stats [options]"
              CLI.register_flag(parser, CONTENT_DIR_FLAG) { |v| content_dir = v; explicit_content_dir = true }
              CLI.register_flag(parser, BUDGETS_FLAG) { |_| budgets = true }
              CLI.register_flag(parser, STRICT_FLAG) { |_| strict = true }
              CLI.register_flag(parser, OUTPUT_FLAG) { |v| output_dir = v }
              CLI.register_flag(parser, ENV_FLAG) { |v| env = v }
              CLI.register_flag(parser, TOP_FLAG) do |v|
                parsed = v.to_i?
                unless parsed && parsed > 0
                  raise Hwaro::HwaroError.new(
                    code: Hwaro::Errors::HWARO_E_USAGE,
                    message: "Invalid --top value: #{v}",
                    hint: "Pass a positive integer, e.g. --top 25.",
                  )
                end
                top = parsed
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
                  hint: "hwaro tool stats accepts options only.",
                ) unless unknown.empty?
              end
            end

            Runner.enable_json_mode! if json_output

            if budgets
              if explicit_content_dir
                raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "--content-dir applies to source statistics. Use --output DIR with --budgets.")
              end
              return print_budgets(output_dir, env, json_output, strict, top)
            end
            if strict || output_dir || env
              raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
                message: "Use --strict, --output, and --env with --budgets.")
            end

            Utils::SourceRoot.guard!(content_dir)
            stats = Services::ContentStats.new(content_dir: content_dir)
            begin
              result = stats.run
            rescue ex
              if json_output
                # Keep a classified failure's own code and hint instead of
                # re-labelling every one of them HWARO_E_CONTENT.
                err = ex.as?(Hwaro::HwaroError) || Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_CONTENT,
                  message: ex.message || "stats failed",
                )
                Runner.exit_with_error_payload(err)
              else
                raise ex
              end
            end

            if json_output
              payload = {
                "total"      => result.total,
                "published"  => result.published,
                "drafts"     => result.drafts,
                "future"     => result.future,
                "expired"    => result.expired,
                "word_count" => {
                  "total"   => result.words_total,
                  "average" => result.words_avg,
                  "min"     => result.words_min,
                  "max"     => result.words_max,
                },
                "tags"    => result.tags,
                "monthly" => result.monthly,
              }
              puts payload.to_json
              return
            end

            Logger.result do
              if result.total == 0
                Logger.heading("stats", content_dir)
                Logger.outcome("counted", "no content found", :info)
                return
              end

              # Context receipt: totals, word counts (published only — matches
              # what `build` ships), then bar-chart sections and one outcome.
              receipt = Logger::Receipt.new("stats", content_dir)
              receipt.row("total", "#{result.total.format} #{result.total == 1 ? "file" : "files"}",
                emphasis: unpublished_emphasis(result))
              receipt.row("words", "#{result.words_total.format} total · #{result.words_avg.format} avg")
              receipt.row("range", "#{result.words_min.format} min · #{result.words_max.format} max")
              receipt.emit

              # Top tags — bars scale against the most-used tag.
              unless result.tags.empty?
                Logger.info ""
                Logger.section("tags", result.tags.size > top ? "top #{top}" : nil)
                # Tag names come from semi-trusted front matter — strip control
                # bytes so a crafted tag can't inject ANSI into the report.
                top_tags = result.tags.first(top).map { |tag, count| {Utils::TextUtils.strip_control(tag), count} }
                max_count = top_tags.max_of { |_, count| count }
                # Measure and pad in terminal COLUMNS, not codepoints: a CJK or
                # emoji tag renders wider than its codepoint count, so
                # `size`/`ljust` misaligned every row after it.
                label_width = top_tags.max_of { |tag, _| Utils::TextUtils.display_width(tag) }.clamp(0, 20)
                top_tags.each do |tag, count|
                  label = Utils::TextUtils.pad_display(truncate_label(tag, label_width), label_width)
                  Logger.info "    #{label}  #{count.to_s.rjust(4)}  #{Logger.bar(count, max_count)}"
                end
                if result.tags.size > top
                  Logger.info "    … and #{result.tags.size - top} more"
                end
              end

              # Monthly publishing frequency.
              unless result.monthly.empty?
                Logger.info ""
                Logger.section("monthly")
                max_count = result.monthly.max_of { |_, count| count }
                result.monthly.each do |month, count|
                  Logger.info "    #{month}  #{count.to_s.rjust(4)}  #{Logger.bar(count, max_count)}"
                end
              end

              Logger.info ""
              summary = "#{result.total.format} #{result.total == 1 ? "file" : "files"} · " \
                        "#{result.published.format} published · " \
                        "#{result.drafts.format} #{result.drafts == 1 ? "draft" : "drafts"}"
              # Future/expired files are dropped by a default build exactly like
              # drafts, so name them instead of folding them into "published".
              summary += " · #{result.future.format} future" if result.future > 0
              summary += " · #{result.expired.format} expired" if result.expired > 0
              Logger.outcome("counted", summary)
            end
          end

          private def print_budgets(output_dir : String?, env : String?, json_output : Bool, strict : Bool, top : Int32) : Nil
            config = Models::Config.load(env: env || ENV["HWARO_ENV"]?.presence)
            directory = output_dir || config.build.output_dir || "public"
            report = Services::OutputBudget.new(config, directory).run
            if json_output
              puts report.to_json
            else
              Logger.heading("stats budgets", Utils::TextUtils.strip_control(directory))
              report.violations.first(top).each do |item|
                path = Utils::TextUtils.strip_control(item.path)
                Logger.warn "#{path}: #{item.bytes} B exceeds #{item.max_bytes} B by #{item.over_bytes} B"
              end
              if report.violations.size > top
                Logger.warn "… and #{report.violations.size - top} more budget violations"
              end
              outcome = report.violations.empty? ? :result : :warn
              Logger.outcome("checked", "#{report.matched_files} of #{report.checked_files} files matched · #{report.violations.size} over budget", outcome)
            end
            exit(Hwaro::Errors::EXIT_GENERIC) if strict && !report.violations.empty?
          rescue ex : Hwaro::HwaroError
            Runner.exit_with_error_payload(ex) if json_output
            raise ex
          end

          # Receipt emphasis naming everything a default build will NOT ship.
          private def unpublished_emphasis(result : Services::StatsResult) : String?
            parts = [] of String
            parts << "#{result.drafts.format} #{result.drafts == 1 ? "draft" : "drafts"}" if result.drafts > 0
            parts << "#{result.future.format} future" if result.future > 0
            parts << "#{result.expired.format} expired" if result.expired > 0
            parts.empty? ? nil : parts.join(" · ")
          end

          # Cap a bar-chart label to `width` terminal COLUMNS, marking the cut
          # with an ellipsis so rows stay aligned even for very long tag
          # names. Walks characters by display width, the same way
          # ContentLister#truncate does — codepoint slicing let a long CJK
          # tag claim double the column and skipped truncating it at all.
          private def truncate_label(label : String, width : Int32) : String
            return label if Utils::TextUtils.display_width(label) <= width

            budget = width - 1
            kept = String.build do |io|
              used = 0
              label.each_char do |c|
                w = Utils::TextUtils.display_width(c.to_s)
                break if used + w > budget
                io << c
                used += w
              end
            end
            "#{kept}…"
          end
        end
      end
    end
  end
end
