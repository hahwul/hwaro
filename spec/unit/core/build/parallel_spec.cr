require "../../../spec_helper"
require "../../../../src/core/build/parallel"

describe Hwaro::Core::Build::ParallelConfig do
  describe "#initialize" do
    it "has sensible defaults" do
      config = Hwaro::Core::Build::ParallelConfig.new
      config.enabled.should be_true
      config.max_workers.should eq(0)
    end

    it "accepts custom values" do
      config = Hwaro::Core::Build::ParallelConfig.new(
        enabled: false,
        max_workers: 4,
      )
      config.enabled.should be_false
      config.max_workers.should eq(4)
    end
  end

  describe "#calculate_workers" do
    it "returns 1 when disabled" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: false)
      config.calculate_workers(100).should eq(1)
    end

    it "returns 1 when item_count is 0" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true)
      config.calculate_workers(0).should eq(1)
    end

    it "returns 1 when item_count is 1" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true)
      config.calculate_workers(1).should eq(1)
    end

    it "does not exceed item_count" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 100)
      config.calculate_workers(3).should be <= 3
    end

    it "does not exceed MAX_PARALLEL_WORKERS" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 0)
      config.calculate_workers(10000).should be <= Hwaro::Core::Build::MAX_PARALLEL_WORKERS
    end

    it "respects explicit max_workers" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 2)
      config.calculate_workers(100).should eq(2)
    end

    it "uses auto-detect when max_workers is 0" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 0)
      workers = config.calculate_workers(1000)
      workers.should be >= 1
      workers.should be <= Hwaro::Core::Build::MAX_PARALLEL_WORKERS
    end

    it "clamps workers to at least 1" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 1)
      config.calculate_workers(5).should be >= 1
    end
  end
end

describe Hwaro::Core::Build::WorkResult do
  describe ".success" do
    it "creates a successful result" do
      result = Hwaro::Core::Build::WorkResult(String).success("hello", 0)
      result.success.should be_true
      result.value.should eq("hello")
      result.error.should be_nil
      result.index.should eq(0)
    end

    it "stores the index" do
      result = Hwaro::Core::Build::WorkResult(Int32).success(42, 7)
      result.index.should eq(7)
      result.value.should eq(42)
    end
  end

  describe ".failure" do
    it "creates a failed result" do
      result = Hwaro::Core::Build::WorkResult(String).failure("something broke", 3)
      result.success.should be_false
      result.value.should be_nil
      result.error.should eq("something broke")
      result.index.should eq(3)
    end
  end
end

describe Hwaro::Core::Build::Parallel do
  describe "#process" do
    it "returns empty array for empty input" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true)
      processor = Hwaro::Core::Build::Parallel(String, String).new(config)
      results = processor.process([] of String) { |item, _| item.upcase }
      results.should be_empty
    end

    it "processes items sequentially when disabled" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: false)
      processor = Hwaro::Core::Build::Parallel(Int32, Int32).new(config)

      items = [1, 2, 3, 4, 5]
      results = processor.process(items) { |item, _| item * 2 }

      results.size.should eq(5)
      results.all?(&.success).should be_true
      results.map(&.value.not_nil!).should eq([2, 4, 6, 8, 10])
    end

    it "processes items sequentially for single item" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true)
      processor = Hwaro::Core::Build::Parallel(String, String).new(config)

      results = processor.process(["hello"]) { |item, _| item.upcase }
      results.size.should eq(1)
      results.first.success.should be_true
      results.first.value.should eq("HELLO")
      results.first.index.should eq(0)
    end

    it "processes items in parallel when enabled with multiple items" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 2)
      processor = Hwaro::Core::Build::Parallel(Int32, Int32).new(config)

      items = [1, 2, 3, 4, 5, 6, 7, 8]
      results = processor.process(items) { |item, _| item * 10 }

      results.size.should eq(8)
      results.all?(&.success).should be_true

      # Results should be sorted by index
      results.map(&.index).should eq([0, 1, 2, 3, 4, 5, 6, 7])

      # Values should be correct regardless of processing order
      values = results.sort_by(&.index).map(&.value.not_nil!)
      values.should eq([10, 20, 30, 40, 50, 60, 70, 80])
    end

    it "captures exceptions as failures in sequential mode" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: false)
      processor = Hwaro::Core::Build::Parallel(Int32, Int32).new(config)

      items = [1, 0, 3]
      results = processor.process(items) do |item, _|
        raise "division error" if item == 0
        10 // item
      end

      results.size.should eq(3)
      results[0].success.should be_true
      results[0].value.should eq(10)
      results[1].success.should be_false
      results[1].error.should eq("division error")
      results[2].success.should be_true
      results[2].value.should eq(3)
    end

    it "captures exceptions as failures in parallel mode" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 2)
      processor = Hwaro::Core::Build::Parallel(Int32, String).new(config)

      items = [1, 2, 3, 4, 5]
      results = processor.process(items) do |item, _|
        raise "bad item" if item == 3
        "ok-#{item}"
      end

      results.size.should eq(5)

      sorted = results.sort_by(&.index)
      sorted[0].success.should be_true
      sorted[0].value.should eq("ok-1")
      sorted[1].success.should be_true
      sorted[1].value.should eq("ok-2")
      sorted[2].success.should be_false
      sorted[2].error.should eq("bad item")
      sorted[3].success.should be_true
      sorted[3].value.should eq("ok-4")
      sorted[4].success.should be_true
      sorted[4].value.should eq("ok-5")
    end

    it "preserves index ordering in results" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true, max_workers: 4)
      processor = Hwaro::Core::Build::Parallel(Int32, Int32).new(config)

      items = (0...20).to_a
      results = processor.process(items) { |item, _| item }

      results.map(&.index).should eq((0...20).to_a)
    end
  end

  describe "#map" do
    it "returns only successful values" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: false)
      processor = Hwaro::Core::Build::Parallel(Int32, String).new(config)

      items = [1, 2, 3]
      results = processor.map(items) { |item| "item-#{item}" }
      results.should eq(["item-1", "item-2", "item-3"])
    end

    it "skips failed items" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: false)
      processor = Hwaro::Core::Build::Parallel(Int32, String).new(config)

      items = [1, 2, 3]
      results = processor.map(items) do |item|
        raise "skip" if item == 2
        "item-#{item}"
      end
      results.should eq(["item-1", "item-3"])
    end

    it "returns empty array for empty input" do
      config = Hwaro::Core::Build::ParallelConfig.new(enabled: true)
      processor = Hwaro::Core::Build::Parallel(String, String).new(config)
      results = processor.map([] of String) { |item| item }
      results.should be_empty
    end
  end
end

describe Hwaro::Core::Build::ParallelHelper do
  describe ".each_indexed" do
    it "drains a single worker after errors and raises the first failure" do
      seen = [] of Int32
      expect_raises(Exception, "error 0") do
        Hwaro::Core::Build::ParallelHelper.each_indexed([4, 4, 4], 1) do |_, worker, index|
          seen << worker + index
          raise "error #{index}" unless index == 2
        end
      end
      seen.should eq([0, 1, 2])
    end

    it "keeps separate slots for equal items and caps excess workers" do
      slots = Array.new(5, -1)
      Hwaro::Core::Build::ParallelHelper.each_indexed(Array.new(5, "same"), 12) do |item, worker, idx|
        Fiber.yield
        slots[idx] = worker if item == "same"
      end
      slots.all? { |worker| (0...5).includes?(worker) }.should be_true
    end
  end

  describe ".each_concurrently" do
    it "drains the pass and surfaces the earliest uncaught exception" do
      visited = Array.new(10, false)
      expect_raises(Exception, "item 1") do
        Hwaro::Core::Build::ParallelHelper.each_concurrently((0...10).to_a, 2) do |item, _|
          visited[item] = true
          Fiber.yield
          raise "item #{item}" if item.odd?
        end
      end
      visited.all?.should be_true
    end

    it "handles every item once, on worker ids below the worker count" do
      seen = [] of Int32
      ids = Set(Int32).new
      mutex = Mutex.new
      Hwaro::Core::Build::ParallelHelper.each_concurrently((1..50).to_a, 4) do |item, worker_id|
        mutex.synchronize { seen << item; ids << worker_id }
      end
      seen.sort.should eq((1..50).to_a)
      ids.all? { |id| (0...4).includes?(id) }.should be_true
    end

    it "prints what the items log in item order, not completion order" do
      sink = IO::Memory.new
      previous_io = Hwaro::Logger.io
      previous_color = Hwaro::Logger.color_override?
      Hwaro::Logger.io = Hwaro::Logger::GuardedIO.new(sink)
      Hwaro::Logger.color_enabled = false
      begin
        # Item 0 cannot log until item 1 has logged and finished, so the
        # completion order is the reverse of the item order.
        gate = Channel(Nil).new(1)
        Hwaro::Core::Build::ParallelHelper.each_concurrently([0, 1], 2) do |item, _worker_id|
          gate.receive if item == 0
          Hwaro::Logger.warn "item #{item}"
          gate.send(nil) if item == 1
        end
      ensure
        Hwaro::Logger.io = previous_io
        Hwaro::Logger.color_enabled = previous_color
      end
      sink.to_s.should eq("[WARN] item 0\n[WARN] item 1\n")
    end

    it "prints live under --verbose (debug level) instead of holding lines back" do
      sink = IO::Memory.new
      previous_io = Hwaro::Logger.io
      previous_color = Hwaro::Logger.color_override?
      previous_level = Hwaro::Logger.level
      Hwaro::Logger.io = Hwaro::Logger::GuardedIO.new(sink)
      Hwaro::Logger.color_enabled = false
      Hwaro::Logger.level = Hwaro::Logger::Level::Debug
      seen_live = false
      begin
        Hwaro::Core::Build::ParallelHelper.each_concurrently([0], 1) do |_item, _worker_id|
          Hwaro::Logger.warn "live"
          seen_live = sink.to_s.includes?("live")
        end
      ensure
        Hwaro::Logger.io = previous_io
        Hwaro::Logger.color_enabled = previous_color
        Hwaro::Logger.level = previous_level
      end
      seen_live.should be_true
    end
  end

  describe ".map" do
    it "maps items with transformation" do
      items = [1, 2, 3]
      result = Hwaro::Core::Build::ParallelHelper.map(items, parallel: false) do |item|
        item.to_s
      end
      result.should eq(["1", "2", "3"])
    end

    it "skips items that raise exceptions" do
      items = [1, 2, 3, 4]
      result = Hwaro::Core::Build::ParallelHelper.map(items, parallel: false) do |item|
        raise "skip" if item == 3
        item * 10
      end
      result.should eq([10, 20, 40])
    end

    it "handles empty array" do
      items = [] of Int32
      result = Hwaro::Core::Build::ParallelHelper.map(items, parallel: false) do |item|
        item * 2
      end
      result.should be_empty
    end
  end

  describe ".execute" do
    it "raises the failure of the first task in the list, not the first to fail" do
      gate = Channel(Nil).new(1)
      tasks = [
        -> : Nil { gate.receive; raise "first task failed" },
        -> : Nil { gate.send(nil); raise "second task failed" },
      ]
      ex = expect_raises(Hwaro::HwaroError) do
        Hwaro::Core::Build::ParallelHelper.execute(tasks, parallel: true)
      end
      ex.message.to_s.should contain("first task failed")
    end

    it "executes all tasks" do
      counter = Atomic(Int32).new(0)
      tasks = [
        -> { counter.add(1); nil },
        -> { counter.add(1); nil },
        -> { counter.add(1); nil },
      ]

      Hwaro::Core::Build::ParallelHelper.execute(tasks, parallel: false)
      counter.get.should eq(3)
    end

    it "handles empty task list" do
      tasks = [] of Proc(Nil)
      Hwaro::Core::Build::ParallelHelper.execute(tasks, parallel: false)
      # Should not raise
    end

    it "executes tasks in parallel" do
      counter = Atomic(Int32).new(0)
      tasks = [
        -> { counter.add(1); nil },
        -> { counter.add(1); nil },
        -> { counter.add(1); nil },
        -> { counter.add(1); nil },
      ]

      Hwaro::Core::Build::ParallelHelper.execute(tasks, parallel: true)
      counter.get.should eq(4)
    end

    it "classifies a task's filesystem failure as HWARO_E_IO, not internal" do
      tasks = [
        -> { nil },
        Proc(Nil).new { raise File::AccessDeniedError.new("Permission denied", file: "public/sitemap.xml") },
      ] of Proc(Nil)

      err = expect_raises(Hwaro::HwaroError) do
        Hwaro::Core::Build::ParallelHelper.execute(tasks, parallel: true)
      end
      err.code.should eq(Hwaro::Errors::HWARO_E_IO)
    end

    it "keeps HWARO_E_INTERNAL for a non-I/O task failure" do
      tasks = [Proc(Nil).new { raise "boom" }, -> { nil }] of Proc(Nil)

      err = expect_raises(Hwaro::HwaroError) do
        Hwaro::Core::Build::ParallelHelper.execute(tasks, parallel: true)
      end
      err.code.should eq(Hwaro::Errors::HWARO_E_INTERNAL)
    end
  end
end

describe "MAX_PARALLEL_WORKERS" do
  it "is a positive integer" do
    Hwaro::Core::Build::MAX_PARALLEL_WORKERS.should be > 0
  end

  it "is 64" do
    Hwaro::Core::Build::MAX_PARALLEL_WORKERS.should eq(64)
  end
end

# src/ext/execution_context_wake.cr compiles to a no-op when the stdlib method
# it calls is gone, so a Crystal upgrade would silently lose the OG/image
# fan-out speed-up; this fails instead.
describe "Fiber::ExecutionContext::Parallel#wake_idle_schedulers" do
  it "reaches the stdlib's wake_scheduler" do
    {{ Fiber::ExecutionContext::Parallel.has_method?(:wake_scheduler) }}.should be_true
  end
end
