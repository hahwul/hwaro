require "../../spec_helper"
require "../../../src/services/watch_signal"

{% if flag?(:linux) %}
  class Hwaro::Services::WatchSignal
    def test_blocking?
      IO::FileDescriptor.get_blocking(@io.fd)
    end
  end
{% end %}

describe Hwaro::Services::WatchSignal do
  it "leaves root files and missing directories to the regular poll" do
    Dir.mktmpdir do |dir|
      paths = ["config.toml", "./config.toml", File.join(dir, "missing", "a.md")]
      Hwaro::Services::WatchSignal.open?(paths.each, 100.milliseconds).should be_nil
    end
  end

  it "times out on idle trees and wakes on writes and atomic saves on Linux" do
    Dir.mktmpdir do |dir|
      content = File.join(dir, "content")
      Dir.mkdir(content)
      path = File.join(content, "page.md")
      File.write(path, "original")
      signal = Hwaro::Services::WatchSignal.open?([path].each, 100.milliseconds)
      {% if flag?(:linux) %}
        unless signal
          pending! "inotify unavailable"
        end
        begin
          signal.test_blocking?.should be_false
          signal.wait.should be_false
          File.write(path, "changed")
          signal.wait.should be_true
          signal.saved_path.should eq(path)
          signal.wait.should be_false
          signal.saved_path.should be_nil
          tmp = File.join(dir, "tmp.md")
          File.write(tmp, "replaced")
          File.rename(tmp, path)
          signal.wait.should be_true
          signal.wait.should be_false
        ensure
          signal.close
        end
      {% else %}
        signal.should be_nil
      {% end %}
    end
  end
end
