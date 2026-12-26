# Measure unchanged watcher polls against a settled site, without the HTTP
# server, builds, or sleep interval. Uses the fixed watch roots only.
# Run this same script in each checkout with the same input directory:
#
#   crystal run scripts/benchmark_run.cr -- --generate-only --count 3000 --dir ../site
#   crystal run scripts/benchmark_watch.cr --release --no-debug -- ../site
#
# Reports median time and cumulative bytes allocated per scan, not peak RSS.
require "../src/hwaro"

class Hwaro::Services::Server
  def benchmark_polls
    previous = scan_mtimes
    abort "No watched files" if previous.empty?
    times = [] of Float64
    allocations = [] of UInt64
    6.times do |i|
      GC.collect
      before = GC.stats.total_bytes
      elapsed = Time.measure do
        20.times do
          current = scan_mtimes(previous)
          abort "Inputs changed" unless current.same?(previous) || current == previous
        end
      end
      allocated = GC.stats.total_bytes - before
      next if i == 0
      times << elapsed.total_milliseconds / 20
      allocations << allocated.to_u64 // 20
    end
    puts "#{previous.size} files  #{times.sort![2].round(2)} ms  #{allocations.sort![2]} bytes allocated per poll"
  end
end

abort "Pass the site directory" unless ARGV.size == 1
Dir.cd(ARGV.first) { Hwaro::Services::Server.new.benchmark_polls }
