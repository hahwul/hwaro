require "../../spec_helper"

# Initialize the runner so CommandRegistry is populated. cli_spec.cr does
# the same — calling Runner.new is idempotent because @@commands and
# @@metadata are Hashes keyed by command name.
Hwaro::CLI::Runner.new

# =============================================================================
# Unit specs for Hwaro::CLI::Runner. Existing cli_spec.cr (291 lines) covers
# CommandRegistry storage methods, FlagInfo, CommandInfo, and per-command
# metadata. This file targets the Runner class itself:
#   - Runner.new wires every default command into the registry
#   - Runner.print_help renders the expected sections to Logger.io
# =============================================================================

private EXPECTED_DEFAULT_COMMANDS = [
  "init", "build", "serve", "new", "deploy", "tool",
  "doctor", "completion", "version", "help",
]

describe Hwaro::CLI::Runner do
  describe ".new" do
    it "registers every expected default command" do
      EXPECTED_DEFAULT_COMMANDS.each do |name|
        Hwaro::CLI::CommandRegistry.names.includes?(name).should(
          be_true, "expected default command '#{name}' to be registered"
        )
      end
    end

    it "registers handlers that are callable" do
      EXPECTED_DEFAULT_COMMANDS.each do |name|
        Hwaro::CLI::CommandRegistry.get(name).should_not be_nil
      end
    end

    it "is idempotent — calling .new again does not duplicate entries" do
      before = Hwaro::CLI::CommandRegistry.names.size
      Hwaro::CLI::Runner.new
      after = Hwaro::CLI::CommandRegistry.names.size
      after.should eq(before)
    end

    it "registers metadata for every command" do
      EXPECTED_DEFAULT_COMMANDS.each do |name|
        Hwaro::CLI::CommandRegistry.all_metadata.find(&.name.==(name)).should_not(
          be_nil, "expected metadata for command '#{name}'"
        )
      end
    end
  end

  describe ".apply_global_quiet!" do
    it "strips --quiet and sets Logger.quiet = true" do
      argv = ["--quiet", "build", "--verbose"]
      Hwaro::Logger.quiet = false
      Hwaro::CLI::Runner.apply_global_quiet!(argv)
      argv.should eq(["build", "--verbose"])
      Hwaro::Logger.quiet?.should be_true
      Hwaro::Logger.quiet = false
    end

    it "strips -q short form" do
      argv = ["build", "-q", "--verbose"]
      Hwaro::Logger.quiet = false
      Hwaro::CLI::Runner.apply_global_quiet!(argv)
      argv.should eq(["build", "--verbose"])
      Hwaro::Logger.quiet?.should be_true
      Hwaro::Logger.quiet = false
    end

    it "leaves -q after -- alone (a positional, e.g. a directory named -q)" do
      argv = ["init", "--clean", "--", "-q"]
      Hwaro::Logger.quiet = false
      Hwaro::CLI::Runner.apply_global_quiet!(argv)
      argv.should eq(["init", "--clean", "--", "-q"])
      Hwaro::Logger.quiet?.should be_false
    end

    it "still strips -q before --" do
      argv = ["init", "-q", "--", "-q"]
      Hwaro::Logger.quiet = false
      Hwaro::CLI::Runner.apply_global_quiet!(argv)
      argv.should eq(["init", "--", "-q"])
      Hwaro::Logger.quiet?.should be_true
      Hwaro::Logger.quiet = false
    end

    it "is a no-op when neither flag is present" do
      argv = ["build", "--verbose"]
      Hwaro::Logger.quiet = false
      Hwaro::CLI::Runner.apply_global_quiet!(argv)
      argv.should eq(["build", "--verbose"])
      Hwaro::Logger.quiet?.should be_false
    end
  end

  describe ".emit_hwaro_error" do
    it "emits classified text to stderr when json_mode? is false" do
      previous_json = Hwaro::CLI::Runner.json_mode?
      previous_err_io = Hwaro::Logger.err_io
      previous_color = Hwaro::Logger.color_enabled?
      Hwaro::Logger.color_enabled = false
      err_sink = IO::Memory.new
      Hwaro::Logger.err_io = err_sink
      Hwaro::CLI::Runner.json_mode = false

      begin
        err = Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_USAGE,
          message: "missing <path> argument",
          hint: "run hwaro new --help",
        )
        Hwaro::CLI::Runner.emit_hwaro_error(err, io: err_sink)
        output = err_sink.to_s
        output.should contain("Error [HWARO_E_USAGE]: missing <path> argument")
        output.should contain("run hwaro new --help")
      ensure
        Hwaro::Logger.err_io = previous_err_io
        Hwaro::Logger.color_enabled = previous_color
        Hwaro::CLI::Runner.json_mode = previous_json
      end
    end

    # The JSON branch of emit_hwaro_error writes to the hardcoded STDOUT
    # constant (not the io: parameter), so it cannot be captured via an
    # IO::Memory sink in-process. Drive the built binary instead: an unknown
    # command plus --json triggers the ARGV.includes?("--json") branch (no
    # parser has run yet), so this also covers the ARGV-detection path.
    it "emits the structured JSON payload to stdout under --json (ARGV detection)" do
      bin = hwaro_binary
      next unless File.exists?(bin) && File::Info.executable?(bin)

      stdout_sink = IO::Memory.new
      stderr_sink = IO::Memory.new
      status = Process.run(bin, ["boguscmd", "--json"], output: stdout_sink, error: stderr_sink)

      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      stdout = stdout_sink.to_s
      # No human-form "Error [CODE]" line leaks to stdout under --json.
      stdout.should_not contain("Error [")
      parsed = JSON.parse(stdout)
      parsed["status"].as_s.should eq("error")
      parsed["error"]["code"].as_s.should eq(Hwaro::Errors::HWARO_E_USAGE)
      parsed["error"]["message"].as_s.should contain("unknown command")
    end

    # `-j` is the documented short form of `--json`; parse-time usage errors
    # (raised before any command called enable_json_mode!) must honour it.
    it "emits the JSON payload for -j on parse-time usage errors" do
      bin = hwaro_binary
      next unless File.exists?(bin) && File::Info.executable?(bin)

      [["boguscmd", "-j"], ["build", "-j", "--bogus"], ["tool", "nope", "-j"], ["doctor", "-j", "--bogus"]].each do |argv|
        stdout_sink = IO::Memory.new
        status = Process.run(bin, argv, output: stdout_sink, error: IO::Memory.new)
        status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
        parsed = JSON.parse(stdout_sink.to_s)
        parsed["status"].as_s.should eq("error")
        parsed["error"]["code"].as_s.should eq(Hwaro::Errors::HWARO_E_USAGE)
      end
    end

    it "keeps text output when neither --json nor -j is given" do
      bin = hwaro_binary
      next unless File.exists?(bin) && File::Info.executable?(bin)

      stdout_sink = IO::Memory.new
      stderr_sink = IO::Memory.new
      Process.run(bin, ["build", "--bogus"], output: stdout_sink, error: stderr_sink)
      stdout_sink.to_s.should be_empty
      stderr_sink.to_s.should contain("Error [HWARO_E_USAGE]")
    end

    it "reports option validation errors as JSON when -j is bundled" do
      bin = hwaro_binary
      [
        ["init", "--scaffold", "unknown", "-qj"],
        ["build", "--jobs", "invalid", "-qj"],
        ["serve", "--port", "invalid", "-qj"],
      ].each do |argv|
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(bin, argv, output: stdout, error: stderr)

        status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
        JSON.parse(stdout.to_s)["error"]["code"].as_s.should eq(Hwaro::Errors::HWARO_E_USAGE)
      end
    end

    it "preserves option values that look like global output flags" do
      bin = hwaro_binary
      Dir.mktmpdir do |dir|
        init = Process.run(bin, ["init", "-q", "--", "-q"], chdir: dir,
          output: IO::Memory.new, error: IO::Memory.new)
        init.success?.should be_true

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(bin, ["-q", "build", "-i", "-q", "-j"], chdir: dir,
          output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        JSON.parse(stdout.to_s)["status"].as_s.should eq("ok")
        File.file?(File.join(dir, "-q", "public", "index.html")).should be_true

        [
          ["init", "--scaffold", "--json"],
          ["build", "--input", "--json"],
          ["serve", "--input", "--json"],
        ].each do |argv|
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(bin, argv, chdir: dir, output: stdout, error: stderr)
          status.success?.should be_false
          stdout.to_s.should be_empty
          stderr.to_s.should contain("Error [HWARO_E_")
          stderr.to_s.should contain("--json")
        end
      end
    end
  end

  describe ".print_help" do
    it "writes a Commands header followed by command names to Logger.io" do
      previous_io = Hwaro::Logger.io
      previous_level = Hwaro::Logger.level
      sink = IO::Memory.new
      Hwaro::Logger.io = sink
      Hwaro::Logger.level = Hwaro::Logger::Level::Info

      begin
        Hwaro::CLI::Runner.print_help
        output = sink.to_s
        output.should contain("Commands:")
        # Every default command should appear in the help output
        EXPECTED_DEFAULT_COMMANDS.each do |name|
          output.should(
            contain(name),
            "expected '#{name}' in help output"
          )
        end
        output.should contain("hwaro <command> --help")
      ensure
        Hwaro::Logger.io = previous_io
        Hwaro::Logger.level = previous_level
      end
    end

    it "includes the version banner" do
      previous_io = Hwaro::Logger.io
      previous_level = Hwaro::Logger.level
      sink = IO::Memory.new
      Hwaro::Logger.io = sink
      Hwaro::Logger.level = Hwaro::Logger::Level::Info

      begin
        Hwaro::CLI::Runner.print_help
        sink.to_s.should contain("v#{Hwaro::VERSION}")
      ensure
        Hwaro::Logger.io = previous_io
        Hwaro::Logger.level = previous_level
      end
    end

    it "is silent when Logger.quiet? is true" do
      previous_io = Hwaro::Logger.io
      previous_level = Hwaro::Logger.level
      sink = IO::Memory.new
      Hwaro::Logger.io = sink
      Hwaro::Logger.level = Hwaro::Logger::Level::Info
      Hwaro::Logger.quiet = true

      begin
        Hwaro::CLI::Runner.print_help
        sink.to_s.should eq("")
      ensure
        Hwaro::Logger.quiet = false
        Hwaro::Logger.io = previous_io
        Hwaro::Logger.level = previous_level
      end
    end

    it "lists priority commands before unranked ones" do
      previous_io = Hwaro::Logger.io
      previous_level = Hwaro::Logger.level
      sink = IO::Memory.new
      Hwaro::Logger.io = sink
      Hwaro::Logger.level = Hwaro::Logger::Level::Info

      begin
        Hwaro::CLI::Runner.print_help
        output = sink.to_s
        # Anchor to the start-of-line "  <name>" pattern (runner uses
        # ljust(12)) so a stray "init"/"help" substring elsewhere in the
        # banner can't shift the indices.
        init_idx = output.index(/^  init\s/m)
        help_idx = output.index(/^  help\s/m)
        init_idx.should_not be_nil
        help_idx.should_not be_nil
        init_idx.not_nil!.should be < help_idx.not_nil!
      ensure
        Hwaro::Logger.io = previous_io
        Hwaro::Logger.level = previous_level
      end
    end
  end

  describe "#run" do
    it "prints version with -v, -V, and --version flags" do
      ["-v", "-V", "--version"].each do |flag|
        previous_io = Hwaro::Logger.io
        previous_level = Hwaro::Logger.level
        sink = IO::Memory.new
        Hwaro::Logger.io = sink
        Hwaro::Logger.level = Hwaro::Logger::Level::Info

        old_argv = ARGV.dup
        ARGV.clear
        ARGV.push(flag)

        begin
          Hwaro::CLI::Runner.new.run
          sink.to_s.should contain(Hwaro::VERSION)
        ensure
          ARGV.clear
          ARGV.concat(old_argv)
          Hwaro::Logger.io = previous_io
          Hwaro::Logger.level = previous_level
        end
      end
    end

    it "still prints the version under --quiet" do
      [["-q", "--version"], ["version", "-q"], ["--quiet", "-v"]].each do |argv|
        previous_io = Hwaro::Logger.io
        previous_level = Hwaro::Logger.level
        previous_quiet = Hwaro::Logger.quiet?
        sink = IO::Memory.new
        Hwaro::Logger.io = sink
        Hwaro::Logger.level = Hwaro::Logger::Level::Info

        old_argv = ARGV.dup
        ARGV.clear
        ARGV.concat(argv)

        begin
          Hwaro::CLI::Runner.new.run
          sink.to_s.should eq("#{Hwaro::VERSION}\n")
        ensure
          ARGV.clear
          ARGV.concat(old_argv)
          Hwaro::Logger.io = previous_io
          Hwaro::Logger.level = previous_level
          Hwaro::Logger.quiet = previous_quiet
        end
      end
    end
  end
end

describe "Hwaro::CLI::Runner.json_flag?" do
  it "accepts --json and -j before the -- separator only" do
    Hwaro::CLI::Runner.json_flag?(["build", "--json"]).should be_true
    Hwaro::CLI::Runner.json_flag?(["build", "-j"]).should be_true
    Hwaro::CLI::Runner.json_flag?(["init", "--", "-j"]).should be_false
    Hwaro::CLI::Runner.json_flag?(["build"]).should be_false
  end
end

describe "Hwaro::CLI::Runner.flag_args" do
  it "stops at the -- separator" do
    Hwaro::CLI::Runner.flag_args(["init", "-j", "--", "--json"]).should eq(["init", "-j"])
    Hwaro::CLI::Runner.flag_args(["init", "--json"]).should eq(["init", "--json"])
  end
end
