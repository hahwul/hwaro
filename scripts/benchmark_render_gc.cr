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

require "../src/main"
