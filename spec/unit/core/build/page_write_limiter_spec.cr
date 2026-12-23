require "../../../spec_helper"
require "../../../../src/core/build/page_write_limiter"

class Hwaro::Core::Build::PageWriteLimiter
  # Exercise the actual permit accounting without relying on scheduler timing.
  def test_write(elapsed : Time::Span)
    @slots.receive
    release(elapsed)
  end

  def test_available : Int32
    count = 0
    loop do
      select
      when @slots.receive
        count += 1
      else
        break
      end
    end
    count.times { @slots.send(nil) }
    count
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
end
