require "io/multi_writer"
require "spec"
require "../src/hwaro"
require "./support/config_helper"
require "./support/sass_helper"
require "./support/registry_helper"
require "./support/template_helper"
require "./support/image_hooks_helper"
require "./support/platform_helper"
require "./support/timing_helper"

# Discard uncaptured output instead of retaining a suite's worth of logs.
# with_captured_log and specs with their own IO still capture normally.
private SPEC_LOG_SINK = IO::MultiWriter.new([] of IO)
Hwaro::Logger.io = SPEC_LOG_SINK

# [highlight] settings propagate into SyntaxHighlighter module state during
# builds (Initialize phase: server_mode / default_line_numbers /
# default_copy). Reset after every example so one spec's config — e.g. a
# scaffold build's `mode = "server"` + `copy = true` — never leaks into a
# later example that renders outside a build.
Spec.after_each do
  Hwaro::Content::Processors::SyntaxHighlighter.server_mode = false
  Hwaro::Content::Processors::SyntaxHighlighter.default_line_numbers = false
  Hwaro::Content::Processors::SyntaxHighlighter.default_copy = false

  # `Runner.enable_json_mode!` silences the Logger process-wide and never
  # restores it, so an example that drives a command with `--json` used to
  # blackhole every later example's log assertions. Reset both here rather
  # than in each such example.
  Hwaro::CLI::Runner.json_mode = false
  Hwaro::Logger.io = SPEC_LOG_SINK
  Hwaro::Logger.quiet = false
  Hwaro::Logger.color_enabled = nil
  Hwaro::CLI::Prompt.interactive = nil
end

# Helper for creating temp directories in tests
class Dir
  def self.mktmpdir(&)
    path = File.tempname("hwaro_test")
    FileUtils.mkdir_p(path)
    begin
      yield path
    ensure
      FileUtils.rm_rf(path)
    end
  end
end

# Run a block with human-readable Logger output captured, returning everything
# written to the logger as a String. All global Logger state (io, level, quiet)
# is saved and restored so examples cannot leak state into one another.
def with_captured_log(&) : String
  previous_io = Hwaro::Logger.io
  previous_level = Hwaro::Logger.level
  previous_quiet = Hwaro::Logger.quiet?
  previous_color = Hwaro::Logger.color_override?
  sink = IO::Memory.new
  Hwaro::Logger.io = sink
  Hwaro::Logger.level = Hwaro::Logger::Level::Info
  Hwaro::Logger.quiet = false
  Hwaro::Logger.color_enabled = false
  begin
    yield
    sink.to_s
  ensure
    Hwaro::Logger.io = previous_io
    Hwaro::Logger.level = previous_level
    Hwaro::Logger.quiet = previous_quiet
    Hwaro::Logger.color_enabled = previous_color
  end
end
