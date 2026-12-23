# Collect per-phase allocation and collection deltas without changing the CLI.
# Build this same script in both checkouts, then run each binary at the site:
#
#   crystal build scripts/benchmark_render_gc.cr --release --no-debug -o /tmp/hwaro-gc
#   /tmp/hwaro-gc build -q
#
# BENCH rows on stderr report the phase, cumulative bytes allocated during
# that phase and the number of collections. Counters cover all workers.
# Run wall-time comparisons separately with the regular release binary.
require "../src/hwaro"

class Hwaro::Profiler
  @bench_alloc = 0_u64
  @bench_gc = 0_u64

  def start_phase(phase : String)
    @bench_alloc = GC.stats.total_bytes.to_u64
    @bench_gc = GC.prof_stats.gc_no
    previous_def(phase)
  end

  def end_phase
    bytes = GC.stats.total_bytes.to_u64 - @bench_alloc
    count = GC.prof_stats.gc_no - @bench_gc
    STDERR.puts "BENCH #{@current_phase} #{bytes} #{count}"
    previous_def
  end
end

# TIME rows are cumulative elapsed nanoseconds and call counts. Use
# --no-parallel for attribution: intervals can overlap across workers.
# These are subsets of build time, not extra phases to add to the total.
class BuildTimer
  @nanos = Atomic(Int64).new(0_i64)
  @calls = Atomic(Int64).new(0_i64)

  def measure(&)
    start = Time.instant
    result = yield
    @nanos.add((Time.instant - start).total_nanoseconds.to_i64)
    @calls.add(1_i64)
    result
  end

  def report(name : String)
    STDERR.puts "TIME #{name} #{@nanos.get} #{@calls.get}"
  end
end

module Hwaro::Core::Build::Phases::Render
  PATH_TIMER = BuildTimer.new

  private def get_output_path(page : Models::Page, output_dir : String, filename : String = "index.html") : String?
    PATH_TIMER.measure { previous_def(page, output_dir, filename) }
  end
end

module Hwaro::Core::Build::Phases::Write
  PUBLISH_TIMER = BuildTimer.new

  def publish_output(path : String, content : String | Bytes) : Nil
    PUBLISH_TIMER.measure { previous_def(path, content) }
  end
end

class Hwaro::Core::Build::Cache
  SAVE_TIMER = BuildTimer.new

  def save
    SAVE_TIMER.measure { previous_def }
  end
end

at_exit do
  Hwaro::Core::Build::Phases::Render::PATH_TIMER.report("OutputPath")
  Hwaro::Core::Build::Phases::Write::PUBLISH_TIMER.report("PublishOutput")
  Hwaro::Core::Build::Cache::SAVE_TIMER.report("CacheSave")
end

require "../src/main"
