# Parallel processing utilities for concurrent page rendering
#
# Uses Crystal Fibers and Channels for efficient parallel processing.
# Supports worker pool patterns.

require "../../utils/errors"
require "../../utils/logger"
require "../../ext/execution_context_wake"

module Hwaro
  module Core
    module Build
      # Maximum number of concurrent workers to prevent resource exhaustion
      MAX_PARALLEL_WORKERS = 64

      # Configuration for parallel processing
      struct ParallelConfig
        property enabled : Bool
        property max_workers : Int32
        # Wake idle threads for the workers (see ParallelHelper.wake_workers).
        # Only for CPU-bound work that prints nothing from its workers: its
        # warnings and results are handled in item order afterwards.
        property wake_idle : Bool

        def initialize(
          @enabled : Bool = true,
          @max_workers : Int32 = 0, # 0 = auto-detect based on CPU count
          @wake_idle : Bool = false,
        )
        end

        # Calculate actual worker count based on CPU and workload
        def calculate_workers(item_count : Int32) : Int32
          return 1 unless @enabled
          return 1 if item_count <= 1

          cpu_count = System.cpu_count.to_i
          default_workers = cpu_count * 2

          workers = @max_workers > 0 ? @max_workers : default_workers
          Math.min(workers, item_count).clamp(1, MAX_PARALLEL_WORKERS)
        end
      end

      # Result wrapper for parallel operations
      struct WorkResult(T)
        property value : T?
        property success : Bool
        property error : String?
        property index : Int32

        def initialize(@value : T?, @success : Bool, @error : String?, @index : Int32)
        end

        def self.success(value : T, index : Int32) : WorkResult(T)
          new(value: value, success: true, error: nil, index: index)
        end

        def self.failure(error : String, index : Int32) : WorkResult(T)
          new(value: nil, success: false, error: error, index: index)
        end
      end

      # Parallel processor for running work items concurrently
      class Parallel(T, R)
        @config : ParallelConfig

        def initialize(@config : ParallelConfig = ParallelConfig.new)
        end

        # Process items in parallel using a worker pool
        def process(items : Array(T), &block : T, Int32 -> R) : Array(WorkResult(R))
          return [] of WorkResult(R) if items.empty?

          worker_count = @config.calculate_workers(items.size)

          if worker_count == 1 || !@config.enabled
            return process_sequential(items, &block)
          end

          process_parallel(items, worker_count, &block)
        end

        # Map items in parallel, returning only successful results
        def map(items : Array(T), &block : T -> R) : Array(R)
          results = process(items) { |item, _idx| block.call(item) }
          results.select(&.success).compact_map(&.value)
        end

        private def process_sequential(items : Array(T), &block : T, Int32 -> R) : Array(WorkResult(R))
          results = [] of WorkResult(R)
          items.each_with_index do |item, idx|
            value = block.call(item, idx)
            results << WorkResult(R).success(value, idx)
          rescue ex
            results << WorkResult(R).failure(ex.message || "Unknown error", idx)
          end
          results
        end

        private def process_parallel(items : Array(T), worker_count : Int32, &block : T, Int32 -> R) : Array(WorkResult(R))
          results = Channel(WorkResult(R)).new(items.size)
          work_queue = Channel({T, Int32}).new(items.size)
          logs = Array.new(items.size) { Logger::Captured.new }

          # Enqueue all work items
          items.each_with_index { |item, idx| work_queue.send({item, idx}) }
          work_queue.close

          # Spawn workers
          worker_count.times do
            spawn do
              while work_item = work_queue.receive?
                item, idx = work_item
                # Exactly one result per dequeued item: the rescue handler is
                # pure construction (nothing in it can raise), so the send
                # always runs. A skipped send would leave the items.size-times
                # collector below short and hang the build.
                result = begin
                  Logger.capturing(logs[idx]) { WorkResult(R).success(block.call(item, idx), idx) }
                rescue ex
                  WorkResult(R).failure(ex.message || "Unknown error", idx)
                end
                results.send(result)
              end
            end
          end
          ParallelHelper.wake_workers(worker_count) if @config.wake_idle

          # Collect results
          collected = [] of WorkResult(R)
          items.size.times do
            collected << results.receive
          end
          logs.each { |captured| Logger.replay(captured) }
          collected.sort_by(&.index)
        end
      end

      # Convenience methods for common parallel operations
      module ParallelHelper
        extend self

        # Parallel map with default configuration
        def map(items : Array(T), parallel : Bool = true, &block : T -> R) : Array(R) forall T, R
          config = ParallelConfig.new(enabled: parallel)
          processor = Parallel(T, R).new(config)
          processor.map(items, &block)
        end

        # Each worker owns its state for the entire pass. Keep the input array
        # stable until all workers have finished reading it.
        def each_concurrently(items : Array(T), workers : Int32, &block : T, Int32 ->) : Nil forall T
          each_indexed(items, workers) { |item, worker, _| block.call(item, worker) }
        end

        # Only the index needs synchronization. No copy of the work queue is
        # needed, and a slow page cannot hold up a whole batch of other pages.
        def each_indexed(items : Array(T), workers : Int32, &block : T, Int32, Int32 ->) : Nil forall T
          return if items.empty?
          workers = workers.clamp(1, items.size)
          cursor = Atomic(Int32).new(0)
          # A send from each worker publishes all its completed writes.
          done = Channel(Tuple(Int32, Exception)?).new(workers)
          logs = Array(Logger::Captured?).new(items.size, nil)
          workers.times do |worker_id|
            spawn do
              capture = Logger::Captured.new
              failure = nil
              while (idx = cursor.add(1, :relaxed)) < items.size
                begin
                  Logger.capturing(capture) { block.call(items[idx], worker_id, idx) }
                rescue ex
                  # Drain the pass even if a caller lets an exception escape.
                  failure ||= {idx, ex}
                ensure
                  # Only items that logged anything need their own buffer.
                  unless capture.empty?
                    logs[idx] = capture
                    capture = Logger::Captured.new
                  end
                end
              end
              done.send(failure)
            end
          end
          first = nil
          workers.times do
            if failed = done.receive
              first = failed if !first || failed[0] < first[0]
            end
          end
          logs.each { |captured| Logger.replay(captured) if captured }
          raise first[1] if first
        end

        @@wake_idle_threads = false

        # `hwaro build` turns this on. `serve` keeps the stock scheduling: a
        # wake also pulls the thread waiting on the event loop into the
        # workers, and serve must keep answering HTTP during a rebuild.
        def wake_idle_threads=(value : Bool) : Nil
          @@wake_idle_threads = value
        end

        # Wake idle threads to run fibers this fiber just spawned; see
        # src/ext/execution_context_wake.cr. Called after spawning the
        # workers, and only for the `wake_idle` fan-outs (OG images, image
        # resizing): woken threads make completion order vary on every
        # build, which the others' first-error pick and warning order
        # would show.
        def wake_workers(count : Int32) : Nil
          return unless @@wake_idle_threads
          Fiber::ExecutionContext.current?.as?(Fiber::ExecutionContext::Parallel).try(&.wake_idle_schedulers(count))
        end

        # Execute multiple independent tasks in parallel.
        #
        # `raise_on_error: true` (default) surfaces the first task failure
        # once every task has drained — sequential mode lets a task exception
        # abort the build, and parallel mode used to swallow it behind a
        # warning, so e.g. a failed sitemap/feed generator still exited 0 and
        # CI shipped a site missing those files. Generic exceptions are
        # promoted to a classified HwaroError (mirroring #490 in
        # process_files_parallel): the lifecycle turns unclassified phase
        # exceptions into a silent HookResult::Abort where `--json` still
        # reports status "ok".
        #
        # Serve-time callers that must stay resilient across a transient
        # generator failure (the watch/fast-start passes, where a raise
        # would skip cache persistence and the live-reload signal) pass
        # `raise_on_error: false` to keep the warn-and-continue behavior.
        def execute(tasks : Array(Proc(Nil)), parallel : Bool = true, raise_on_error : Bool = true)
          return if tasks.empty?
          if !parallel
            # Sequential keeps its historical semantics: exceptions propagate
            # unless the caller opted into warn-and-continue.
            if raise_on_error
              return tasks.each(&.call)
            end
            tasks.each do |task|
              task.call
            rescue ex
              Logger.warn "ParallelHelper: task failed: #{ex.message}"
            end
            return
          end

          done = Channel(Nil).new(tasks.size)
          first_error : Exception? = nil
          first_error_idx = Int32::MAX
          error_mutex = Mutex.new
          logs = Array.new(tasks.size) { Logger::Captured.new }
          tasks.each_with_index do |task, idx|
            spawn do
              Logger.capturing(logs[idx]) do
                task.call
              rescue ex
                # The lowest task index, not the first to fail: which task
                # fails first is a race, and the one reported is the exit code.
                error_mutex.synchronize do
                  if idx < first_error_idx
                    first_error_idx = idx
                    first_error = ex
                  end
                end
                Logger.warn "ParallelHelper: task failed: #{ex.message}"
              end
            ensure
              done.send(nil)
            end
          end
          tasks.size.times { done.receive }
          logs.each { |captured| Logger.replay(captured) }

          return unless raise_on_error
          if err = first_error
            raise err if err.is_a?(Hwaro::HwaroError)
            # A generator that could not write its file (permission denied,
            # disk full, a directory in the way) is an I/O failure, exit 6 —
            # not the "unrecoverable bug" HWARO_E_INTERNAL stands for.
            raise Hwaro::HwaroError.new(
              code: err.is_a?(IO::Error) ? Hwaro::Errors::HWARO_E_IO : Hwaro::Errors::HWARO_E_INTERNAL,
              message: "Parallel task failed: #{err.message}",
              cause: err,
            )
          end
        end
      end
    end
  end
end
