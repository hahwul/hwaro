# One limiter per parallel render batch. The page buffer stays with its
# worker until the synchronous write has finished.
class Hwaro::Core::Build::PageWriteLimiter
  BASE_WRITERS = 2

  # Use a tail count rather than the mean so a single GC pause or a large
  # page cannot stall the rest of a build. Allow one extra writer when
  # sub-millisecond writes are reliable, and back off under sustained load.
  private WINDOW     = 32
  private SLOW_WRITE = 500.microseconds

  @mutex = Mutex.new
  @available = BASE_WRITERS
  @waiting = 0
  @ready = Channel(Nil).new(BASE_WRITERS + 1)
  @expanded = false
  @samples = 0
  @slow = 0

  def synchronize(&) : Nil
    acquire
    # Waiting for admission is not part of the filesystem latency.
    start = Time.instant
    begin
      yield
      elapsed = Time.instant - start
    ensure
      release(elapsed)
    end
  end

  # Only park a fiber if all permits are in use. A release reserves its
  # permit for a waiter before waking it, so arrivals cannot take it.
  private def acquire : Nil
    @mutex.synchronize do
      if @available > 0
        @available -= 1
        return
      end
      @waiting += 1
    end
    @ready.receive
  end

  private def release(elapsed : Time::Span?) : Nil
    wake = @mutex.synchronize do
      permits = elapsed ? record_write(elapsed) : 1
      count = Math.min(permits, @waiting)
      @waiting -= count
      @available += permits - count
      count
    end
    wake.times { @ready.send(nil) }
  end

  # Called under @mutex. Return zero to retire the finishing writer's
  # permit, one to keep it, or two to admit an extra writer.
  private def record_write(elapsed : Time::Span) : Int32
    @samples += 1
    @slow += 1 if elapsed >= SLOW_WRITE
    return 1 if @samples < WINDOW

    slow = @slow
    @samples = @slow = 0
    if @expanded && slow >= WINDOW // 4
      @expanded = false
      0
    elsif !@expanded && slow <= WINDOW // 16
      @expanded = true
      2
    else
      1
    end
  end
end
