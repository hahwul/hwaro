# One limiter per parallel render batch. The page buffer stays with its
# worker until the synchronous write has finished.
class Hwaro::Core::Build::PageWriteLimiter
  BASE_WRITERS = 2

  # Use a tail count rather than the mean so a single GC pause or a large
  # page cannot stall the rest of a build. Allow one extra writer when
  # sub-millisecond writes are reliable, and back off under sustained load.
  private WINDOW     = 32
  private SLOW_WRITE = 500.microseconds

  @slots = Channel(Nil).new(BASE_WRITERS + 1)
  @mutex = Mutex.new
  @expanded = false
  @samples = 0
  @slow = 0

  def initialize
    BASE_WRITERS.times { @slots.send(nil) }
  end

  def synchronize(&) : Nil
    @slots.receive
    # Waiting for admission is not part of the filesystem latency.
    start = Time.instant
    begin
      yield
      elapsed = Time.instant - start
    ensure
      release(elapsed)
    end
  end

  private def release(elapsed : Time::Span?) : Nil
    # Failed writes must return their permits without training the limiter.
    unless elapsed
      @slots.send(nil)
      return
    end

    @mutex.synchronize do
      @samples += 1
      @slow += 1 if elapsed >= SLOW_WRITE
      if @samples == WINDOW
        slow = @slow
        @samples = @slow = 0
        # Separate thresholds prevent flapping near the boundary. Retire
        # the finishing writer's permit, never wait for an active writer.
        if @expanded && slow >= WINDOW // 4
          @expanded = false
          return
        elsif !@expanded && slow <= WINDOW // 16
          @expanded = true
          @slots.send(nil)
        end
      end
    end
    @slots.send(nil)
  end
end
