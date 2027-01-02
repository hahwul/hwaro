require "../support/unit_helper"
require "../support/platform_helper"
require "json"

describe "Cached raw content copies" do
  it "keeps an identical output, repairs same-size edits and prunes the deleted source" do
    binary = hwaro_binary
    pending! "bin/hwaro not built" unless File.exists?(binary)
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        FileUtils.mkdir_p(["templates", "content/data"])
        File.write("config.toml", %(title = "Files"\n))
        File.write("templates/page.html", "{{ content }}")
        File.write("content/a.md", "# A")
        source = "content/data/item.json"
        target = "public/data/item.json"
        File.write(source, %({"value":1}))
        build = ->(count : Int32) do
          output = IO::Memory.new
          Process.run(binary, ["build", "--cache", "--json"], output: output, error: STDERR).success?.should be_true
          JSON.parse(output.to_s)["raw_files_processed"].as_i.should eq(count)
        end

        build.call(1)
        stamp = Time.utc(2020, 1, 2)
        File.utime(stamp, stamp, target)
        build.call(1)
        File.info(target).modification_time.should eq(stamp)

        File.write(target, %({"value":9}))
        build.call(1)
        File.read(target).should eq(File.read(source))
        File.write(source, %({"value":2}))
        File.utime(stamp, stamp, source)
        File.utime(stamp, stamp, target)
        build.call(1)
        File.read(target).should eq(%({"value":2}))
        {% unless flag?(:windows) %}
          # Identical bytes alone must never keep a stale mode or a link.
          File.chmod(source, 0o640)
          File.chmod(target, 0o600)
          build.call(1)
          File.info(target).permissions.should eq(File.info(source).permissions)
          File.delete(target)
          File.symlink(File.expand_path(source), target)
          build.call(1)
          File.symlink?(target).should be_false
          File.read(target).should eq(File.read(source))
        {% end %}

        # Exercise both sides of the read-ahead cutoff and a difference
        # after a full file buffer. A matching prefix must never suffice.
        [1024, 1025, 32769].each do |size|
          prefix = " " * (size - 1)
          File.write(source, prefix + "1")
          File.write(target, prefix + "1")
          File.utime(stamp, stamp, target)
          build.call(1)
          File.info(target).modification_time.should eq(stamp)
          File.write(source, prefix + "2")
          build.call(1)
          File.read(target).should eq(prefix + "2")
        end

        File.delete(source)
        build.call(0)
        File.exists?(target).should be_false
      end
    end
  end
end
