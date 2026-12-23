require "json"
require "./metadata"
require "./commands/init_command"
require "./commands/build_command"
require "./commands/serve_command"
require "./commands/new_command"
require "./commands/deploy_command"
require "./commands/tool_command"
require "./commands/doctor_command"
require "./commands/completion_command"
require "../utils/errors"
require "../utils/logger"
require "../utils/command_suggester"

module Hwaro
  module CLI
    # Command registry: the built-in commands, filled by
    # Runner#register_default_commands at startup.
    class CommandRegistry
      @@entries = {} of String => {CommandInfo, Proc(Array(String), Nil)}

      # Register a command with its handler and metadata
      def self.register(metadata : CommandInfo, &handler : Array(String) -> Nil)
        @@entries[metadata.name] = {metadata, handler}
      end

      # Get a command handler by name
      def self.get(name : String) : Proc(Array(String), Nil)?
        @@entries[name]?.try(&.[1])
      end

      # Get all registered command names
      def self.names : Array(String)
        @@entries.keys.sort!
      end

      # Get command description
      def self.description(name : String) : String
        @@entries[name]?.try(&.[0].description) || ""
      end

      # List all commands with descriptions
      def self.all : Array({name: String, description: String})
        names.map { |n| {name: n, description: description(n)} }
      end

      # Get all command metadata
      def self.all_metadata : Array(CommandInfo)
        @@entries.values.map(&.[0])
      end
    end

    class Runner
      def initialize
        # Register built-in commands
        register_default_commands
      end

      def run
        @@json_mode = nil
        while ARGV.first?.in?("-q", "--quiet")
          ARGV.shift
          Logger.quiet = true
        end

        # These commands declare all of their options in metadata, so their
        # output flags can be recognized even if validation later fails.
        # Leave their arguments intact for the command's parser.
        flags = case ARGV.first?
                when Commands::InitCommand::NAME  then Commands::InitCommand::FLAGS
                when Commands::BuildCommand::NAME then Commands::BuildCommand::FLAGS
                when Commands::ServeCommand::NAME then Commands::ServeCommand::FLAGS
                end
        if ARGV.first? == Commands::ToolCommand::NAME
          # Only quiet flags before the subcommand are global. After it,
          # even "-q" can be a path consumed by -c or -o.
          while ARGV[1]?.in?("-q", "--quiet")
            ARGV.delete_at(1)
            Logger.quiet = true
          end
          if tool = Commands::ToolCommand.subcommands.find { |info| info.name == ARGV[1]? }
            # Even a tool without JSON output reports an unsupported --json
            # option using the standard error envelope.
            tool_flags = tool.flags.includes?(JSON_FLAG) ? tool.flags : tool.flags + [JSON_FLAG]
            apply_command_output_flags(ARGV[2..], tool_flags)
          end
        elsif flags
          apply_command_output_flags(ARGV[1..], flags)
        else
          Runner.apply_global_quiet!(ARGV)
        end

        if ARGV.empty?
          Runner.print_help
          exit
        end

        command = ARGV.shift
        args = ARGV.dup
        # `hwaro tool list` for a bad flag in `tool list --bogus`, so the hint
        # names the --help that actually documents the option.
        help_target = command == "tool" && (sub = args.first?) && !sub.starts_with?("-") ? "tool #{sub}" : command

        case command
        when "-v", "-V", "--version"
          # The version is the command's output, not a status line, so
          # `--quiet` must not swallow it (Logger.info would).
          Logger.io.puts Hwaro::VERSION
        when "-h", "--help"
          # Asked-for help is the result; only the bare `hwaro` courtesy
          # listing stays quiet-sensitive.
          Logger.result { Runner.print_help }
        else
          # Try to get command from registry
          if handler = CommandRegistry.get(command)
            handler.call(args)
          else
            Runner.unknown_command!(command, args)
          end
        end
      rescue ex : Hwaro::HwaroError
        Runner.emit_hwaro_error(ex)
        exit(ex.exit_code)
      rescue ex : OptionParser::Exception
        # Treat bad/missing flags as classified usage errors so exit codes stay
        # consistent with the documented taxonomy. Catching the shared
        # OptionParser::Exception superclass covers both InvalidOption and
        # MissingOption (e.g. a value-taking flag passed with no value).
        err = Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_USAGE,
          message: ex.message || "invalid option",
          hint: "Run 'hwaro #{help_target} --help' to see the available options.",
        )
        Runner.emit_hwaro_error(err)
        exit(err.exit_code)
      rescue ex : IO::Error
        # A command's own output failed (stdout closed with `>&-`, a vanished
        # pipe) or a file read/write it did not classify itself. Classify it
        # instead of dying with a backtrace or the unclassified exit 1; the
        # report is best-effort because the stream that failed may be ours.
        err = Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO, message: ex.message || "I/O error")
        Runner.emit_hwaro_error(err)
        exit(err.exit_code)
      rescue ex : Exception
        Logger.error "Error: #{ex.message}"
        exit(1)
      end

      # nil lets commands without an output-flag prepass use the raw-argv
      # fallback. false means the prepass found no JSON flag.
      @@json_mode : Bool? = nil

      def self.json_mode? : Bool
        @@json_mode == true
      end

      def self.json_mode=(value : Bool)
        @@json_mode = value
      end

      # Enable JSON output mode: silence human log lines and flag json_mode so
      # error/output payloads emit machine JSON. Call when a command parses
      # `--json`.
      def self.enable_json_mode!
        Logger.quiet = true
        @@json_mode = true
      end

      private def apply_command_output_flags(args : Array(String), flags : Array(FlagInfo))
        @@json_mode = false
        OptionParser.parse(args) do |parser|
          flags.each do |flag|
            CLI.register_flag(parser, flag) do |_|
              case flag
              when JSON_FLAG  then Runner.enable_json_mode!
              when QUIET_FLAG then Logger.quiet = true
              end
            end
          end
          parser.invalid_option { |_| }
          parser.missing_option { |_| }
        end
      end

      # `--json` failure exit: print the classified error payload on stdout
      # and exit with the error's own code. Every command that handles
      # `--json` itself funnels its HwaroError rescues through here so the
      # envelope cannot drift between commands.
      def self.exit_with_error_payload(err : Hwaro::HwaroError) : NoReturn
        puts_stdout_quietly err.to_error_payload.to_json
        exit(err.exit_code)
      end

      # One line on STDOUT that tolerates a closed or vanished stdout: the
      # exit code, not the line, is what survives then.
      def self.puts_stdout_quietly(line : String) : Nil
        STDOUT.puts line
      rescue IO::Error
      end

      # Emit a classified error in either the quiet/JSON machine shape or the
      # human-friendly `Error [CODE]: message` form. JSON mode is detected
      # from the command parser or from raw ARGV when it has not been parsed.
      def self.emit_hwaro_error(err : Hwaro::HwaroError, io : IO = STDERR)
        json = @@json_mode.nil? ? json_flag?(ARGV) : @@json_mode
        if json
          puts_stdout_quietly err.to_error_payload.to_json
        else
          msg = "Error [#{err.code}]: #{err.message}"
          Logger.error msg
          if hint = err.hint
            # Hints quote file names; see `Logger.neutralize`.
            io.puts Logger.mark_continuations(String.new(Logger.neutralize(hint.to_slice))) unless hint.empty?
          end
        end
      end

      # `--json` or its documented short form `-j`, before any `--`. The
      # raw-argv check for errors raised before a command's parser ran.
      def self.json_flag?(argv : Array(String)) : Bool
        flag_args(argv).any? { |a| a == "--json" || a == "-j" }
      end

      # The arguments that can be flags: everything before a `--` separator.
      # Raw-argv scans for global flags must stop there, or `hwaro init -- -q`
      # (a directory named `-q`) loses its only positional and falls back to
      # `.` — with `--clean`, emptying the current directory.
      def self.flag_args(argv : Array(String)) : Array(String)
        (dash = argv.index("--")) ? argv[0, dash] : argv
      end

      # Strip `--quiet` / `-q` from argv and enable Logger.quiet when present.
      # Mutates the given array in place so subsequent parsers don't see it.
      # Arguments after `--` are positionals and are left alone.
      def self.apply_global_quiet!(argv : Array(String))
        dash = argv.index("--") || argv.size
        kept = [] of String
        found = false
        argv.each_with_index do |arg, i|
          if i < dash && (arg == "--quiet" || arg == "-q")
            found = true
          else
            kept << arg
          end
        end
        argv.replace(kept)
        Logger.quiet = true if found
      end

      private def register_default_commands
        # Register init command using metadata from command class
        CommandRegistry.register(Commands::InitCommand.metadata) do |args|
          Commands::InitCommand.new.run(args)
        end

        # Register build command
        CommandRegistry.register(Commands::BuildCommand.metadata) do |args|
          Commands::BuildCommand.new.run(args)
        end

        # Register serve command
        CommandRegistry.register(Commands::ServeCommand.metadata) do |args|
          Commands::ServeCommand.new.run(args)
        end

        # Register new command
        CommandRegistry.register(Commands::NewCommand.metadata) do |args|
          Commands::NewCommand.new.run(args)
        end

        # Register deploy command
        CommandRegistry.register(Commands::DeployCommand.metadata) do |args|
          Commands::DeployCommand.new.run(args)
        end

        # Register tool command
        CommandRegistry.register(Commands::ToolCommand.metadata) do |args|
          Commands::ToolCommand.new.run(args)
        end

        # Register doctor command
        CommandRegistry.register(Commands::DoctorCommand.metadata) do |args|
          Commands::DoctorCommand.new.run(args)
        end

        # Register completion command
        CommandRegistry.register(Commands::CompletionCommand.metadata) do |args|
          Commands::CompletionCommand.new.run(args)
        end

        # Register version command
        CommandRegistry.register(CommandInfo.new(name: "version", description: "Show version")) do |_|
          Logger.io.puts Hwaro::VERSION
        end

        # Register help command. `hwaro help <command>` delegates to the
        # command's own `--help` so it matches `hwaro <command> --help`.
        # Without this, `help <command>` silently falls back to the generic
        # top-level help, which is confusing for users probing the CLI.
        CommandRegistry.register(CommandInfo.new(name: "help", description: "Show help")) do |args|
          # `help tool <sub>` reaches the subcommand (`tool <sub> --help`),
          # so an unknown one fails like `hwaro tool <sub>` instead of
          # printing the tool overview with exit 0.
          positional = args.reject(&.starts_with?("-"))
          target = positional.shift?
          if target && (handler = CommandRegistry.get(target))
            handler.call(target == "tool" ? positional.first(1) + ["--help"] : ["--help"])
          elsif target
            Runner.unknown_command!(target, args)
          else
            Logger.result { Runner.print_help }
          end
        end
      end

      # Classified usage error for an unknown top-level command, shared by
      # `hwaro <command>` and `hwaro help <command>`. The "Did you mean …"
      # suggestion prints to stderr (text mode only) so the final error line
      # emitted by `run`'s rescue is the `Error [CODE]: …` form.
      def self.unknown_command!(command : String, args : Array(String)) : NoReturn
        if json_flag?(args)
          @@json_mode = true
        elsif suggestion = Utils::CommandSuggester.suggest(command, CommandRegistry.names)
          STDERR.puts "Did you mean '#{suggestion}'?"
        end
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_USAGE,
          message: "unknown command '#{command}'",
          hint: "Run 'hwaro --help' to see all commands.",
        )
      end

      def self.print_help
        # In quiet mode the banner and command listing are suppressed
        # entirely — scripts/CI just get a silent help invocation.
        return if Logger.quiet?

        art = [
          "          █         ",
          " ███████ ██ ███████ ",
          " ██     ███      ██ ",
          " ██      ███     ██ ",
          " ██   █  ████    ██ ",
          " ██ █ ██████ ██  ██ ",
          " ██ ████████████ ██ ",
          " ██████████████████ ",
          "                    ",
        ]

        # Wordmark and H-art both wear the warm ember accent (the brand color),
        # not the previous off-brand :cyan / :light_red. `paint` returns raw
        # text when color is disabled, so the banner stays clean when piped.
        brand = Logger.paint("Hwaro", Logger::Role::Accent, bold: true)
        info = [
          "",
          "",
          "",
          "",
          "  #{brand} #{Logger.paint("v#{Hwaro::VERSION}", Logger::Role::Dim)}",
          "",
          "  #{Logger.paint("A fast and lightweight static site", Logger::Role::Dim)}",
          "  #{Logger.paint("generator written in Crystal.", Logger::Role::Dim)}",
          "",
        ]

        Logger.info ""
        art.each_with_index do |line, i|
          right = info[i]? || ""
          art_line = Logger.paint(line, Logger::Role::Accent)
          Logger.info "#{art_line}#{right}"
        end

        Logger.info ""
        Logger.info "Usage: hwaro <command> [options]"
        Logger.info ""
        Logger.info "Commands:"

        # Define display order
        priority = ["init", "build", "serve", "new", "deploy", "doctor", "tool", "completion", "version", "help"]

        # Print registered commands in priority order: bold names, dim
        # descriptions (pad before paint so escapes never skew the column).
        CommandRegistry.all.sort_by { |cmd|
          priority.index(cmd[:name]) || priority.size
        }.each do |cmd|
          name = Logger.paint(cmd[:name].ljust(12), Logger::Role::Plain, bold: true)
          Logger.info "  #{name} #{Logger.paint(cmd[:description], Logger::Role::Dim)}"
        end

        Logger.info ""
        Logger.info Logger.paint("Run 'hwaro <command> --help' for more information on a command.", Logger::Role::Dim)
      end
    end
  end
end
