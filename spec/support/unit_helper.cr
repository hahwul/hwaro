# Shared test primitives for units that do not need the CLI, registries
# or site builder. Pure utility specs require just spec and their subject.
require "spec"
require "file_utils"
require "io/multi_writer"
require "../../src/ext/windows_paths"
require "../../src/ext/string_scan_fix"
require "../../src/utils/logger"
require "./timing_helper"

# Discard uncaptured output instead of retaining a suite's worth of logs.
# with_captured_log and specs with their own IO still capture normally.
private SPEC_LOG_SINK = IO::MultiWriter.new([] of IO)
Hwaro::Logger.io = SPEC_LOG_SINK

Spec.after_each do
  Hwaro::Logger.io = SPEC_LOG_SINK
  Hwaro::Logger.quiet = false
  Hwaro::Logger.color_enabled = nil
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
