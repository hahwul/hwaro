require "json"
require "colorize"
require "option_parser"
require "../../metadata"
require "../../../utils/errors"
require "../../../utils/logger"
require "../../../utils/text_utils"
require "../../../services/doctor"

module Hwaro
  module CLI
    module Commands
      module Tool
        class DoctorCommand
          # Single source of truth for command metadata
          NAME               = "doctor"
          DESCRIPTION        = "Diagnose config, template, and structure issues"
          POSITIONAL_ARGS    = [] of String
          POSITIONAL_CHOICES = [] of String

          # Schema version for `--json` output. Bump when adding fields
          # that machine consumers may rely on.
          JSON_SCHEMA_VERSION     = 1
          REVIEW_SCHEMA_VERSION   = 3
          I18N_SCHEMA_VERSION     = 4
          I18N_KEYS_FLAG          = FlagInfo.new(short: nil, long: "--i18n-keys", description: "Compare UI translation keys with the default language")
          TRANSLATION_REVIEW_FLAG = FlagInfo.new(short: nil, long: "--translation-review", description: "Compare translations with their last reviewed source")

          # Translation issues listed per language in the human report.
          TRANSLATION_ISSUES_SHOWN = 10

          MAX_WARNINGS_FLAG = FlagInfo.new(short: nil, long: "--max-warnings", description: "Exit non-zero when warning count exceeds N (default: unlimited)", takes_value: true, value_hint: "N")

          # Flags defined here are used both for OptionParser and completion generation
          FLAGS = [
            CONTENT_DIR_FLAG,
            ENV_FLAG,
            FlagInfo.new(short: nil, long: "--fix", description: "Perform real fixes (normalize values like base_url trailing slash, sitemap priority, etc.)"),
            FlagInfo.new(short: nil, long: "--approve", description: "Approve and add recommended optional config sections (use with --fix or alone)"),
            FlagInfo.new(short: nil, long: "--full", description: "Equivalent to --fix --approve (real fixes + all recommended sections)"),
            FlagInfo.new(short: nil, long: "--dry-run", description: "Preview changes without writing config.toml"),
            FlagInfo.new(short: nil, long: "--strict", description: "Treat warnings as errors when computing the exit code"),
            MAX_WARNINGS_FLAG,
            TRANSLATION_REVIEW_FLAG,
            I18N_KEYS_FLAG,
            JSON_FLAG,
            QUIET_FLAG,
            HELP_FLAG,
          ]

          # Inline check groups now live on the Doctor service so this
          # command renders whatever the service declares — adding a new
          # diagnostic only touches one file. See
          # `Services::CHECK_GROUPS`.

          def self.metadata : CommandInfo
            CommandInfo.new(
              name: NAME,
              description: DESCRIPTION,
              flags: FLAGS,
              positional_args: POSITIONAL_ARGS,
              positional_choices: POSITIONAL_CHOICES
            )
          end

          # The implementation behind the top-level `hwaro doctor` command.
          def run(args : Array(String))
            content_dir = "content"
            config_path = "config.toml"
            env_name = ENV["HWARO_ENV"]?.presence
            json_output = false
            fix_mode = false
            approve_mode = false
            full_mode = false
            dry_run_mode = false
            strict_mode = false
            review_requested = false
            i18n_keys = false
            max_warnings = -1 # < 0 means "unlimited"

            OptionParser.parse(args) do |parser|
              parser.banner = "Usage: hwaro doctor [options]"
              CLI.register_flag(parser, CONTENT_DIR_FLAG) { |v| content_dir = v }
              CLI.register_flag(parser, ENV_FLAG) { |v| env_name = v }
              parser.on("--fix", "Perform real fixes (normalize values like base_url trailing slash, sitemap priority, etc.)") { fix_mode = true }
              parser.on("--approve", "Approve and add recommended optional config sections") { approve_mode = true }
              parser.on("--full", "Perform real fixes and approve all recommended sections (equivalent to --fix --approve)") { full_mode = true }
              parser.on("--dry-run", "Preview changes without writing config.toml") { dry_run_mode = true }
              parser.on("--strict", "Treat warnings as errors when computing the exit code") { strict_mode = true }
              CLI.register_flag(parser, MAX_WARNINGS_FLAG) do |v|
                parsed = v.to_i?
                unless parsed && parsed >= 0
                  # Raise the classified usage error exactly as `tool
                  # validate` does: the runner maps it to EXIT_USAGE (2)
                  # and renders the standard JSON error payload under
                  # --json, where Logger.error + exit(1) emitted neither.
                  raise Hwaro::HwaroError.new(
                    code: Hwaro::Errors::HWARO_E_USAGE,
                    message: "Invalid --max-warnings value: #{v}",
                    hint: "Pass a non-negative integer, e.g. --max-warnings 0.",
                  )
                end
                max_warnings = parsed
              end
              CLI.register_flag(parser, TRANSLATION_REVIEW_FLAG) { |_| review_requested = true }
              CLI.register_flag(parser, I18N_KEYS_FLAG) { |_| i18n_keys = true }
              CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
              CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
              CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
              # `hwaro doctor content/blog` used to run a full check of the
              # default `content/` and exit 0, as if the path had been
              # honoured. Directories are passed with --content-dir.
              parser.unknown_args do |before_dash, after_dash|
                CLI.reject_unknown_flag!(before_dash)
                unknown = before_dash + after_dash
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "unexpected extra argument(s): '#{unknown.join("', '")}'",
                  hint: "hwaro doctor accepts options only; pass a content directory with --content-dir DIR.",
                ) unless unknown.empty?
              end
            end

            # Route through the shared JSON mode like every sibling command:
            # it silences human log lines AND flips `Runner.json_mode?`, so a
            # classified error raised mid-run renders as the standard JSON
            # error payload instead of human text on a machine-read stream.
            Runner.enable_json_mode! if json_output

            review = Services::TranslationReview.new if review_requested
            schema_version = review_requested ? REVIEW_SCHEMA_VERSION : JSON_SCHEMA_VERSION
            schema_version = I18N_SCHEMA_VERSION if i18n_keys
            doctor = Services::Doctor.new(content_dir: content_dir, config_path: config_path, env: env_name)

            if dry_run_mode && !fix_mode && !approve_mode && !full_mode
              Logger.warn "--dry-run has no effect without --fix, --approve, or --full"
            end

            if full_mode
              fix_mode = true
              approve_mode = true
            end

            if fix_mode || approve_mode
              # `--fix` gates value normalization, `--approve` gates section
              # appends — a bare `--approve` must not silently edit values.
              summary = doctor.fix_config(approve_sections: approve_mode, dry_run: dry_run_mode, apply_value_fixes: fix_mode)
              remaining = doctor.run(translation_review: review, i18n_keys: i18n_keys)
              code = exit_code_for(remaining, strict: strict_mode, max_warnings: max_warnings)

              if json_output
                # The payload has to explain the exit code on its own: a
                # fix-mode run that exits 4 used to print only
                # `{"sections_added":[],"value_fixes":[],"dry_run":false}` with
                # an empty stderr, leaving a consumer no way to see WHY. Carry
                # the same `issues`/`exit_code` fields the non-fix path emits.
                payload = {
                  "schema_version" => schema_version,
                  "sections_added" => summary.sections_added,
                  "value_fixes"    => summary.value_fixes,
                  "dry_run"        => summary.dry_run,
                  "issues"         => remaining,
                  "summary"        => {
                    "errors"   => remaining.count { |i| i.level == :error },
                    "warnings" => remaining.count { |i| i.level == :warning },
                    "infos"    => remaining.count { |i| i.level == :info },
                    "total"    => remaining.size,
                  },
                  "exit_code" => code,
                }
                print_json(payload, review)
              else
                render_translation_review(review) if review && !Logger.quiet?
                render_i18n_keys(remaining) if i18n_keys
                outstanding = remaining.count { |i| i.level != :info }
                render_fix_summary(summary, approve_sections: approve_mode, dry_run: dry_run_mode, outstanding: outstanding)
                # Not only on a failing exit: a warning `--fix` cannot repair
                # (an inline-table priority, a placeholder title) used to end
                # the run on "Config is up to date" with nothing else said.
                if outstanding > 0
                  command = i18n_keys ? "hwaro doctor --i18n-keys" : "hwaro doctor"
                  Logger.warn "#{outstanding} issue(s) remain — run '#{command}' for details."
                end
              end
              exit(code)
            end

            issues = doctor.run(translation_review: review, i18n_keys: i18n_keys)
            code = exit_code_for(issues, strict: strict_mode, max_warnings: max_warnings)

            if json_output
              result = {
                "schema_version" => schema_version,
                "issues"         => issues,
                "summary"        => {
                  "errors"   => issues.count { |i| i.level == :error },
                  "warnings" => issues.count { |i| i.level == :warning },
                  "infos"    => issues.count { |i| i.level == :info },
                  "total"    => issues.size,
                },
                "exit_code" => code,
              }
              print_json(result, review)
              exit(code)
            end

            if Logger.quiet?
              render_quiet(issues)
            else
              render_human(issues, config_path, doctor.observed_blocking_ids, i18n_keys)
              render_translation_review(review) if review
            end
            exit(code)
          end

          private def print_json(payload, review : Services::TranslationReview?) : Nil
            if review
              puts payload.merge({"translation_review" => review.by_language}).to_json
            else
              puts payload.to_json
            end
          end

          private def render_i18n_keys(issues : Array(Services::Issue)) : Nil
            findings = issues.select { |issue| issue.category == "i18n_keys" }
            return if findings.empty?
            if Logger.quiet?
              render_quiet(findings)
              return
            end
            Logger.info "UI translation keys:"
            findings.each { |issue| print_issue(issue) }
            Logger.info ""
          end

          private def render_translation_review(review : Services::TranslationReview) : Nil
            Logger.section("translation review")
            Logger.info "  No translation pairs found" if review.by_language.empty?
            review.by_language.each do |language, pairs|
              counts = pairs.tally_by(&.status)
              Logger.info Utils::TextUtils.strip_control("  #{language} · #{counts["changed"]? || 0} changed · #{counts["unknown"]? || 0} unknown · #{counts["current"]? || 0} current")
              pairs.each do |pair|
                next if pair.status == "current"
                detail = pair.reason.try { |reason| " (#{reason})" }
                Logger.info Utils::TextUtils.strip_control("    [#{pair.status}]#{detail} #{pair.source} → #{pair.translation}")
                Logger.info %(      reviewed_source = "#{pair.fingerprint}")
              end
            end
          end

          # Map any `:error`-level issues to an appropriate exit code so
          # CI pipelines can gate on `hwaro doctor` directly. Warnings
          # don't change the exit code by default — only real errors do.
          # `strict` promotes any warning to an error for exit-code
          # purposes; `max_warnings` triggers a generic failure when the
          # warning count exceeds the threshold (negative = unlimited).
          # Picks the highest-numeric exit across reported errors so
          # mixed categories surface the most severe failure class
          # (mirrors `deploy_command.cr#worst_exit_for`).
          private def exit_code_for(issues : Array(Services::Issue), strict : Bool = false, max_warnings : Int32 = -1) : Int32
            worst = Hwaro::Errors::EXIT_SUCCESS
            warnings = 0
            issues.each do |issue|
              warnings += 1 if issue.level == :warning
              next unless issue.level == :error
              code = exit_code_for_category(issue.category)
              worst = code if code > worst
            end
            return worst unless worst == Hwaro::Errors::EXIT_SUCCESS
            return Hwaro::Errors::EXIT_GENERIC if strict && warnings > 0
            return Hwaro::Errors::EXIT_GENERIC if max_warnings >= 0 && warnings > max_warnings
            Hwaro::Errors::EXIT_SUCCESS
          end

          private def exit_code_for_category(category : String) : Int32
            case category
            when "config", "config_missing"
              Hwaro::Errors::EXIT_CONFIG
            when "template"
              Hwaro::Errors::EXIT_TEMPLATE
            when "content"
              Hwaro::Errors::EXIT_CONTENT
            else
              Hwaro::Errors::EXIT_GENERIC
            end
          end

          # Terse rendering for `--quiet`. The previous behaviour (rely
          # on `Logger.quiet = true` to silence `.info`) blackholed the
          # full error summary too, so a CI run that failed produced no
          # output and the user had to re-run without `--quiet` to see
          # what was wrong. Now `--quiet` skips the inline check headers
          # and prints one line per non-info issue, exit-code only on
          # success.
          private def render_quiet(issues : Array(Services::Issue))
            # Logger.quiet silences `Logger.info`, but a CI run that fails
            # still needs *something*. Write past the Logger gate — the
            # actionable issues only, no inline check headers, no banner —
            # to stderr, where `--quiet` keeps warnings and errors for every
            # other command (`tool validate -q` included).
            issues.each do |issue|
              next if issue.level == :info
              file_part = issue.file ? "#{issue.file}: " : ""
              Logger.err_io.puts Logger.mark_continuations("[#{issue.level}] #{file_part}#{issue.message}")
            end
          end

          # Render human-readable diagnostics with inline status glyphs per check.
          # `blocking_ids` comes from the service and is NOT filtered by
          # `[doctor] ignore` — see `Doctor#observed_blocking_ids`.
          private def render_human(issues : Array(Services::Issue), config_path : String, blocking_ids : Set(String), i18n_keys : Bool = false)
            plain = plain_output?

            Logger.heading("doctor")
            # TTY already gets its blank line from `heading`; keep the plain
            # form's historical blank so piped output stays byte-identical.
            Logger.info "" unless Logger.color_enabled?
            Services::CHECK_GROUPS.each do |group|
              next if group.key == :i18n_keys && !i18n_keys
              heading = group.key == :config ? config_path : group.default_heading
              Logger.info "  #{heading}"
              group.checks.each do |spec|
                # A missing/unparseable config, a missing `templates/` or a
                # missing `content/` aborts a scan before the checks that
                # depend on it can run. Those render as skipped — a green ✓
                # for a check that never executed is reassuring noise on top
                # of a broken site. The blocking ids live on the group and
                # the check in `Services::CHECK_GROUPS`, so the service and
                # this renderer can't drift apart.
                blockers = group.blocked_by | spec.blocked_by
                # The check that reports the blocking issue still renders it.
                skipped = blockers.any? { |id| blocking_ids.includes?(id) } &&
                          (spec.issue_ids & blockers).empty?
                Logger.info "    #{render_check_line(spec, issues, plain, skipped)}"
              end
              Logger.info ""
            end

            if issues.empty?
              Logger.outcome("checked", "no issues found — your site looks great")
              return
            end

            # Group by category for detail lines.
            config_issues = issues.select { |i| i.category == "config" }
            config_missing = issues.select { |i| i.category == "config_missing" }
            template_issues = issues.select { |i| i.category == "template" }
            content_issues = issues.select { |i| i.category == "content" }
            structure_issues = issues.select { |i| i.category == "structure" }

            unless config_issues.empty?
              Logger.info "Config:"
              config_issues.each { |issue| print_issue(issue, plain) }
              Logger.info ""
            end

            unless config_missing.empty?
              Logger.info "Missing Config Sections (run 'hwaro doctor --full' to add):"
              config_missing.each { |issue| print_issue(issue, plain) }
              Logger.info ""
            end

            unless template_issues.empty?
              Logger.info "Templates:"
              template_issues.each { |issue| print_issue(issue, plain) }
              Logger.info ""
            end

            unless content_issues.empty?
              Logger.info "Content:"
              content_issues.each { |issue| print_issue(issue, plain) }
              Logger.info ""
            end

            unless structure_issues.empty?
              Logger.info "Structure:"
              structure_issues.each { |issue| print_issue(issue, plain) }
              Logger.info ""
            end

            translation_issues = issues.select { |i| i.category == "i18n" }
            unless translation_issues.empty?
              Logger.info "Translations:"
              translation_issues.group_by(&.language).each do |code, group|
                missing = group.count { |i| i.id == "translation-missing" }
                orphans = group.count { |i| i.id == "translation-orphan" }
                collisions = group.count { |i| i.id == "translation-key-collision" }
                counts = [] of String
                counts << "#{missing} missing" if missing > 0
                counts << "#{orphans} without original" if orphans > 0
                counts << "#{collisions} key #{collisions == 1 ? "collision" : "collisions"}" if collisions > 0
                Logger.info "  #{code}: #{counts.join(" · ")}"
                # A partly translated site can list thousands of pages; the
                # counts carry the size, --json carries every issue.
                group.first(TRANSLATION_ISSUES_SHOWN).each { |issue| print_issue(issue, plain) }
                Logger.info "  … and #{group.size - TRANSLATION_ISSUES_SHOWN} more (use --json for all)" if group.size > TRANSLATION_ISSUES_SHOWN
              end
              Logger.info ""
            end

            render_i18n_keys(issues) if i18n_keys

            # Summary — one severity-aware outcome line: the lead glyph reflects
            # the worst level found (✗ error / ⚠ warning / spark when clean).
            errors = issues.count { |i| i.level == :error }
            warnings = issues.count { |i| i.level == :warning }
            infos = issues.count { |i| i.level == :info }

            worst = errors > 0 ? :err : (warnings > 0 ? :warn : :result)
            summary = "#{errors} #{errors == 1 ? "error" : "errors"} · " \
                      "#{warnings} #{warnings == 1 ? "warning" : "warnings"} · " \
                      "#{infos} info"
            Logger.outcome("checked", summary, worst)
            Logger.info ""
            Logger.info "Tip: Use 'hwaro tool validate' for content checks"
          end

          # Format a single named check line with an inline status glyph.
          # `skipped` marks a check that never executed (e.g. the config
          # failed to parse before it could run) — rendered as a dim dash,
          # never as a passing ✓.
          private def render_check_line(spec : Services::CheckSpec, issues : Array(Services::Issue), plain : Bool, skipped : Bool = false) : String
            if skipped
              glyph = plain ? "[--]  " : Logger.paint("–", Logger::Role::Dim)
              label = plain ? "#{spec.label} (skipped)" : "#{spec.label} #{Logger.paint("(skipped)", Logger::Role::Dim)}"
              return "#{glyph} #{label}"
            end

            matched = issues.select { |i| spec.issue_ids.includes?(i.id) }
            level = worst_level(matched)
            "#{status_glyph(level, plain)} #{spec.label}"
          end

          # Collapse matched issues to the most severe level.
          # Returns nil when nothing matched → check passed.
          private def worst_level(matched : Array(Services::Issue)) : Symbol?
            return if matched.empty?
            return :error if matched.any? { |i| i.level == :error }
            return :warning if matched.any? { |i| i.level == :warning }
            return :info if matched.any? { |i| i.level == :info }
            nil
          end

          # Returns true when we should suppress color + Unicode glyphs
          # Delegates to `Logger.color_enabled?` so NO_COLOR / non-TTY / explicit
          # overrides are all honored consistently across the CLI.
          private def plain_output? : Bool
            !Logger.color_enabled?
          end

          private def status_glyph(level : Symbol?, plain : Bool) : String
            if plain
              case level
              when :error   then "[err] "
              when :warning then "[warn]"
              when :info    then "[info]"
              else               "[ok]  "
              end
            else
              # Route through the shared ember palette. Same colors as before
              # except :info, which moves off the off-brand :cyan to a recessive
              # dim role. truecolor terminals get the warm 24-bit tier for free.
              case level
              when :error   then Logger.paint("✗", Logger::Role::Error)
              when :warning then Logger.paint("⚠", Logger::Role::Warn)
              when :info    then Logger.paint("ℹ", Logger::Role::Dim)
              else               Logger.paint("✓", Logger::Role::Success)
              end
            end
          end

          private def ok_glyph(plain : Bool) : String
            plain ? "[ok]" : Logger.paint("✓", Logger::Role::Success)
          end

          # Human rendering of a completed fix run. JSON mode composes its own
          # payload in `run` so the fix result and the post-fix diagnosis ship
          # as one document.
          private def render_fix_summary(summary : Services::Doctor::FixSummary, approve_sections : Bool, dry_run : Bool, outstanding : Int32 = 0)
            plain = plain_output?

            if summary.empty?
              if outstanding > 0
                Logger.info "No automatic fixes apply to config.toml."
              else
                Logger.info "#{ok_glyph(plain)} Config is up to date — no fixable issues."
              end
              return
            end

            verb_added = dry_run ? "Would add" : "Added"
            verb_updated = dry_run ? "Would update" : "Updated"

            unless summary.value_fixes.empty?
              Logger.success "#{verb_updated} #{summary.value_fixes.size} value(s) in config.toml:"
              summary.value_fixes.each do |fix|
                arrow = plain ? "->" : Logger.paint("→", Logger::Role::Success)
                Logger.info "  #{fix.field}: #{fix.before} #{arrow} #{fix.after}"
              end
              Logger.info ""
            end

            unless summary.sections_added.empty?
              if approve_sections
                Logger.success "#{verb_added} #{summary.sections_added.size} recommended config section(s):"
              else
                Logger.success "#{verb_added} #{summary.sections_added.size} config section(s):"
              end
              plus = plain ? "+" : Logger.paint("＋", Logger::Role::Success)
              summary.sections_added.each do |key|
                Logger.info "  #{plus} [#{key}]"
              end
              Logger.info ""
              Logger.info "These sections are added as comments by default."
              Logger.info "Uncomment the ones you want to enable."
            end

            if dry_run
              Logger.info ""
              Logger.info "Dry run — no changes were written. Re-run without --dry-run to apply."
            end
          end

          private def print_issue(issue : Services::Issue, plain : Bool = plain_output?)
            icon = status_glyph(issue.level, plain)
            file_part = issue.file ? " #{issue.file}:" : ""
            Logger.info "  #{icon}#{file_part} #{issue.message}"
          end
        end
      end
    end
  end
end
