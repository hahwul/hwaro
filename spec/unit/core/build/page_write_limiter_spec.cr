require "../../../spec_helper"
require "../../../../src/core/build/page_write_limiter"

class Hwaro::Core::Build::PageWriteLimiter
  # Exercise the actual permit accounting without relying on scheduler timing.
  def test_write(elapsed : Time::Span)
    acquire
    release(elapsed)
  end

  def test_available : Int32
    @mutex.synchronize { @available }
  end

  def wait_for_writers(count : Int32)
    deadline = Time.instant + 5.seconds
    until @mutex.synchronize { @waiting == count }
      fail "writers did not queue" if Time.instant >= deadline
      Fiber.yield
    end
  end
end

describe Hwaro::Core::Build::PageWriteLimiter do
  it "opens a third slot only after a complete fast window and retires it on sustained delay" do
    limiter = Hwaro::Core::Build::PageWriteLimiter.new
    2.times do
      2.times { limiter.test_write(5.seconds) }
      29.times { limiter.test_write(499.microseconds) }
      limiter.test_available.should eq(2)
      limiter.test_write(499.microseconds)
      limiter.test_available.should eq(3)

      8.times { limiter.test_write(500.microseconds) }
      24.times { limiter.test_write(1.microsecond) }
      limiter.test_available.should eq(2)
    end
  end

  it "holds the current limit between the two thresholds" do
    limiter = Hwaro::Core::Build::PageWriteLimiter.new
    3.times { limiter.test_write(1.millisecond) }
    29.times { limiter.test_write(1.microsecond) }
    limiter.test_available.should eq(2)
    64.times { limiter.test_write(1.microsecond) }
    7.times { limiter.test_write(1.millisecond) }
    25.times { limiter.test_write(1.microsecond) }
    limiter.test_available.should eq(3)
  end

  it "returns permits after errors without counting failures as fast writes" do
    limiter = Hwaro::Core::Build::PageWriteLimiter.new
    31.times { limiter.test_write(1.microsecond) }
    expect_raises(IO::Error, "disk full") do
      limiter.synchronize { raise IO::Error.new("disk full") }
    end
    limiter.test_available.should eq(2)
    limiter.test_write(1.microsecond)
    limiter.test_available.should eq(3)
  end

  it "retires a permit without waiting for the other active writers" do
    limiter = Hwaro::Core::Build::PageWriteLimiter.new
    32.times { limiter.test_write(1.microsecond) }
    31.times { limiter.test_write(1.millisecond) }
    limiter.synchronize do
      limiter.synchronize do
        limiter.test_write(1.millisecond)
        limiter.test_available.should eq(0)
      end
    end
    limiter.test_available.should eq(2)
  end

  it "hands a failed writer's permit to the queued writer" do
    limiter = Hwaro::Core::Build::PageWriteLimiter.new
    done = Channel(Nil).new(1)
    limiter.synchronize do
      expect_raises(IO::Error, "disk full") do
        limiter.synchronize do
          spawn do
            limiter.test_write(1.microsecond)
            done.send(nil)
          end
          limiter.wait_for_writers(1)
          raise IO::Error.new("disk full")
        end
      end
      select
      when done.receive
      when timeout(5.seconds)
        fail "queued writer did not resume after failure"
      end
      limiter.test_available.should eq(1)
    end
    limiter.test_available.should eq(2)
  end

  it "hands both permits to waiting writers when the window expands" do
    limiter = Hwaro::Core::Build::PageWriteLimiter.new
    31.times { limiter.test_write(1.microsecond) }
    entered = Channel(Nil).new(2)
    finish = Channel(Nil).new(2)
    done = Channel(Nil).new(2)
    limiter.synchronize do
      limiter.synchronize do
        2.times do
          spawn do
            limiter.synchronize do
              entered.send(nil)
              finish.receive
            end
            done.send(nil)
          end
        end
        limiter.wait_for_writers(2)
      end

      # The original writer still holds its permit, so both waiters
      # entering proves the returned and extra permits were handed off.
      2.times do
        select
        when entered.receive
        when timeout(5.seconds)
          fail "queued writer did not resume"
        end
      end
      limiter.test_available.should eq(0)
    ensure
      2.times { finish.send(nil) }
    end
    2.times { done.receive }
    limiter.test_available.should eq(3)
  end
end
