require "option_parser"
require "json"
require "../metadata"
require "../../config/options/deploy_options"
require "../../models/config"
require "../../services/deployer"
require "../../utils/errors"
require "../../utils/logger"

module Hwaro
  module CLI
    module Commands
      class DeployCommand
        # Single source of truth for command metadata
        NAME               = "deploy"
        DESCRIPTION        = "Build and deploy a site using config.toml"
        POSITIONAL_ARGS    = ["target ..."]
        POSITIONAL_CHOICES = [] of String

        # Flags defined here are used both for OptionParser and completion generation
        FLAGS = [
          FlagInfo.new(short: "-s", long: "--source", description: "Source directory to deploy (default: deployment.source_dir or public)", takes_value: true, value_hint: "DIR"),
          FlagInfo.new(short: "-t", long: "--target", description: "Deploy target name (repeatable; equivalent to a positional target)", takes_value: true, value_hint: "NAME"),
          FlagInfo.new(short: nil, long: "--dry-run", description: "Show planned changes without writing"),
          FlagInfo.new(short: nil, long: "--check", description: "Check deploy settings and Git branch access without building or publishing"),
          FlagInfo.new(short: nil, long: "--confirm", description: "Ask for confirmation before deploying"),
          FlagInfo.new(short: nil, long: "--force", description: "Force upload/copy (ignore file comparisons)"),
          FlagInfo.new(short: nil, long: "--max-deletes", description: "Maximum number of deletes (default: deployment.max_deletes or 256, -1 disables)", takes_value: true, value_hint: "N"),
          FlagInfo.new(short: nil, long: "--list-targets", description: "List configured deployment targets and exit"),
          JSON_FLAG,
          ENV_FLAG,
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
          options, list_targets, json_output = parse_options(args)

          # Quiet logger so --json emits only the final JSON document. Human
          # --list-targets and --dry-run output is routed around Logger below.
          Runner.enable_json_mode! if json_output

          if list_targets
            print_targets(options.env, json: json_output)
            return
          end

          if options.check
            check_targets(options, json: json_output)
            return
          end

          if json_output
            # Config-load errors surface as a top-level error payload for
            # both JSON shapes (unchanged from #356).
            config = begin
              Models::Config.load(env: options.env)
            rescue ex : Hwaro::HwaroError
              Runner.exit_with_error_payload(ex)
            end

            # Effective dry-run (the --dry-run flag OR deployment.dryRun in
            # config) returns the planned ops as a JSON array and exits
            # without deploying. Schema per issue #356:
            #   [{target, action, path, source, destination, headers?}]
            # Previously only the CLI flag was honored here, so a config-level
            # dryRun fell through to the deploy path and reported
            # {"status":"ok"} with zero counts as if a real deploy happened.
            effective_dry_run = options.dry_run.nil? ? config.deployment.dry_run : options.dry_run
            if effective_dry_run
              begin
                ops = Services::Deployer.new.plan(options, config)
                STDOUT.puts ops.to_json
              rescue ex : Hwaro::HwaroError
                Runner.exit_with_error_payload(ex)
              rescue ex
                Runner.exit_with_error_payload(unexpected_error(ex, "deploy plan failed"))
              end
              return
            end

            # Real deploy with --json returns a per-target summary. Schema
            # per issue #374:
            #   {"status": "ok"|"error",
            #    "targets": [{"name","status","created","updated",
            #                 "deleted","duration_ms","error"?}]}
            results = begin
              Services::Deployer.new.deploy_structured(options, config)
            rescue ex : Hwaro::HwaroError
              Runner.exit_with_error_payload(ex)
            rescue ex
              Runner.exit_with_error_payload(unexpected_error(ex, "deploy failed"))
            end

            overall = results.all? { |r| r.status == "ok" } ? "ok" : "error"
            payload = {"status" => overall, "targets" => results}
            STDOUT.puts payload.to_json
            exit(overall == "ok" ? 0 : worst_exit_for(results))
          end

          # Deployer#run raises Hwaro::HwaroError on failure; the Runner
          # catches it and emits the classified `Error [HWARO_E_XXX]: …`
          # line with the right exit code. A successful return is a
          # no-op — the Runner exits 0 at the end of `run` automatically.
          Services::Deployer.new.run(options)
        end

        # An exception that escaped classification still goes out as the
        # standard error payload (`code`/`category`/`message`/`hint`), not a
        # bare `{"message"}` object agents could not branch on.
        private def unexpected_error(ex : Exception, fallback : String) : Hwaro::HwaroError
          Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_INTERNAL,
            message: ex.message || fallback,
          )
        end

        # Pick the most severe exit code across failing targets so CI can
        # branch on whether a partial failure was config- vs upload-related.
        # Numerically higher exit codes win (HWARO_E_NETWORK=7 beats
        # HWARO_E_CONFIG=3). Falls back to EXIT_GENERIC (1) when there is
        # no classified error (shouldn't happen in practice).
        private def worst_exit_for(results : Array(Services::Deployer::DeployResult)) : Int32
          worst = Hwaro::Errors::EXIT_GENERIC
          results.each do |r|
            next if r.status == "ok"
            if err = r.error
              code = err["code"]?
              exit_code = code ? Hwaro::Errors.exit_for(code) : Hwaro::Errors::EXIT_GENERIC
              worst = exit_code if exit_code > worst
            end
          end
          worst
        end

        def parse_options(args : Array(String)) : {Config::Options::DeployOptions, Bool, Bool}
          source_dir = nil.as(String?)
          flag_targets = [] of String
          dry_run = nil.as(Bool?)
          confirm = nil.as(Bool?)
          force = nil.as(Bool?)
          max_deletes = nil.as(Int32?)
          check = false
          list_targets = false
          json_output = false
          env_name = ENV["HWARO_ENV"]?.presence

          OptionParser.parse(args) do |parser|
            parser.banner = "Usage: hwaro deploy [options] [target ...]"
            parser.on("-s DIR", "--source DIR", "Source directory to deploy (default: deployment.source_dir or public)") { |dir| source_dir = dir }
            # Positional targets are the primary form, but `--target` is what
            # Hugo users (and hwaro's own docs) reach for, and hitting
            # "Invalid option: --target" for a documented flag is a dead end.
            parser.on("-t NAME", "--target NAME", "Deploy target name (repeatable; equivalent to a positional target)") { |name| flag_targets << name }
            parser.on("--dry-run", "Show planned changes without writing") { dry_run = true }
            parser.on("--check", "Check deploy settings and Git branch access without building or publishing") { check = true }
            parser.on("--confirm", "Ask for confirmation before deploying") { confirm = true }
            parser.on("--force", "Force upload/copy (ignore file comparisons)") { force = true }
            parser.on("--max-deletes N", "Maximum number of deletes (default: deployment.max_deletes or 256, -1 disables)") do |n|
              parsed = n.to_i?
              if parsed.nil?
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "Invalid --max-deletes value: #{n}",
                  hint: "Pass an integer (use -1 to disable the delete cap).",
                )
              end
              max_deletes = parsed
            end
            parser.on("--list-targets", "List configured deployment targets and exit") { list_targets = true }
            CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
            CLI.register_flag(parser, ENV_FLAG) { |v| env_name = v }
            CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
            CLI.register_flag(parser, HELP_FLAG) do |_|
              Logger.result parser.to_s
              Logger.result ""
              Logger.result "Target shapes (in [[deployment.targets]]):"
              Logger.result "  path    = \"/abs/local/dir\"   # copy to a local directory"
              Logger.result "  url     = \"file:///abs/dir\"  # same, file:// scheme"
              Logger.result "  url     = \"s3://bucket\"      # auto-runs `aws s3 sync …`"
              Logger.result "  url     = \"gs://bucket\"      # auto-runs `gsutil rsync …`"
              Logger.result "  url     = \"az://container\"   # auto-runs `az storage blob sync …`"
              Logger.result "  type    = \"github-pages\" or \"codeberg-pages\" (Git branch)"
              Logger.result "  build   = true               # build before deploying"
              Logger.result "  command = \"…\"                # arbitrary shell command"
              hint = configured_targets_hint(env_name)
              unless hint.empty?
                Logger.result ""
                hint.each_line { |line| Logger.result line }
              end
              exit
            end
          end

          # Flag-supplied targets come first so `--target` and positional
          # names compose; `Deployer#resolve_target_names` collapses repeats.
          targets = flag_targets + args

          {
            Config::Options::DeployOptions.new(
              source_dir: source_dir,
              targets: targets,
              dry_run: dry_run,
              confirm: confirm,
              force: force,
              max_deletes: max_deletes,
              env: env_name,
              check: check,
            ),
            list_targets,
            json_output,
          }
        end

        private def check_targets(options : Config::Options::DeployOptions, *, json : Bool) : Nil
          if options.dry_run
            raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE, message: "Use either --check or --dry-run.")
          end
          names = Services::Deployer.new.check(options)
          if json
            STDOUT.puts({status: "ok", targets: names}.to_json)
          else
            Logger.result "Deployment checks passed for #{names.join(", ")}."
          end
        rescue ex : Hwaro::HwaroError
          Runner.exit_with_error_payload(ex) if json
          raise ex
        rescue ex
          Runner.exit_with_error_payload(unexpected_error(ex, "deploy check failed")) if json
          raise ex
        end

        private def print_targets(env : String? = nil, json : Bool = false)
          config = begin
            Models::Config.load(env: env)
          rescue ex : Hwaro::HwaroError
            Runner.exit_with_error_payload(ex) if json
            raise ex
          end

          deployment = config.deployment

          if json
            mapped = deployment.targets.map do |t|
              item = {
                "name"    => t.name,
                "url"     => Utils::TextUtils.hide_userinfo(t.url),
                "command" => t.command.try { |command| Utils::TextUtils.hide_userinfo(command) },
                "build"   => t.build.nil? ? deployment.build : t.build,
              } of String => String | Bool?
              if pages = t.git_branch
                item["type"] = pages.type
                item["remote"] = Utils::TextUtils.hide_userinfo(pages.remote)
                item["branch"] = pages.branch
              end
              item
            end
            STDOUT.puts mapped.to_json
            return
          end

          if deployment.targets.empty?
            Logger.result "No deployment targets configured."
            return
          end

          Logger.result do
            Logger.section("targets")
            deployment.targets.each do |t|
              Logger.item("#{t.name.ljust(16)} #{format_target_destination(t)}")
            end
          end
        end

        # Builds the "Configured targets" hint appended to `--help` output.
        # Returns an empty string when no `config.toml` is present so help stays
        # unchanged outside of project directories. Parsing failures surface a
        # friendly note instead of aborting `--help`.
        def configured_targets_hint(env : String?, config_path : String = "config.toml") : String
          return "" unless File.exists?(config_path)

          begin
            config = Models::Config.load(config_path, env: env)
          rescue ex
            return "\nConfigured targets: (could not read #{config_path}: #{ex.message})"
          end

          targets = config.deployment.targets
          if targets.empty?
            return "\nConfigured targets: (none defined in #{config_path})"
          end

          String.build do |str|
            str << "\nConfigured targets (from " << config_path << "):\n"
            targets.each do |t|
              str << "  " << t.name.ljust(16) << ' ' << format_target_destination(t) << '\n'
            end
          end
        end

        # Render the most informative destination string for a deployment target.
        private def format_target_destination(target : Models::DeploymentTarget) : String
          if pages = target.git_branch
            return "#{pages.destination} (#{pages.type})"
          end
          url = target.url.empty? ? "(no url)" : Utils::TextUtils.hide_userinfo(target.url)
          extra = target.command ? " (command)" : ""
          "#{url}#{extra}"
        end
      end
    end
  end
end
