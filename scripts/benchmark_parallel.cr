# Measure the cost of scheduling small tasks separately from Markdown and IO.
# Run the same file in both checkouts with
#   crystal run scripts/benchmark_parallel.cr --release --no-debug
# Each row reports the median of eleven passes after one warm-up. Allocations
# come from the GC's cumulative byte counter, not peak process memory.
require "../src/core/build/parallel"

alias Build = Hwaro::Core::Build

private def measure(name : String, &)
  times = [] of Float64
  allocations = [] of UInt64
  12.times do |i|
    GC.collect
    before = GC.stats.total_bytes
    start = Time.instant
    yield
    elapsed = (Time.instant - start).total_milliseconds
    allocated = GC.stats.total_bytes - before
    next if i == 0
    times << elapsed
    allocations << allocated.to_u64
  end
  puts "#{name}  #{times.sort![5].round(3)} ms  #{allocations.sort![5]} bytes allocated"
end

Fiber::ExecutionContext.default.resize(4)
items = (0...50_000).to_a
[1, 4].each do |workers|
  visits = Array.new(items.size, 0)
  measure("each-#{workers}") do
    Build::ParallelHelper.each_concurrently(items, workers) { |item, _| visits[item] += 1 }
  end
  abort "Unexpected visit count" unless visits.all? { |n| n == 12 }

  pool = Build::Parallel(Int32, Int32).new(Build::ParallelConfig.new(max_workers: workers))
  measure("map-#{workers}") do
    result = pool.map(items) { |item| item }
    abort "Unexpected result order" unless result == items
  end
end
