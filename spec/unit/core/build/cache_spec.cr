require "../../../spec_helper"

private class SourceReadCountingCache < Hwaro::Core::Build::Cache
  getter hash_reads = 0

  def compute_file_hash(file_path : String) : String
    @hash_reads += 1
    super
  end
end

describe Hwaro::Core::Build::Cache do
  # ===========================================================================
  # Initialization
  # ===========================================================================
  describe "#initialize" do
    it "creates a disabled cache by default when disabled" do
      cache = Hwaro::Core::Build::Cache.new(enabled: false)
      cache.enabled?.should be_false
    end

    it "creates an enabled cache when specified" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.enabled?.should be_true
      end
    end

    it "starts with zero entries when no cache file exists" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end

    it "does not wait on a pipe at the cache path" do
      posix_only!("mkfifo")
      Dir.mktmpdir do |dir|
        path = File.join(dir, ".hwaro_cache.json")
        pending!("needs mkfifo") unless Process.run("mkfifo", [path]).success?
        done = Channel(Int32).new(1)
        spawn { done.send Hwaro::Core::Build::Cache.new(enabled: true, cache_path: path).stats[:total] }
        select
        when total = done.receive then total.should eq(0)
        when timeout(5.seconds) then fail "still waiting"
        end
      end
    end

    it "loads existing cache on init" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        c1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c1.update(test_file)
        c1.save

        c2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c2.stats[:total].should eq(1)
      end
    end

    it "does not load cache when disabled" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        # Write a valid cache file
        File.write(cache_path, %({"metadata":{"template_hash":"","config_hash":""},"entries":[{"path":"x","mtime":0,"hash":"","output_path":""}]}))

        cache = Hwaro::Core::Build::Cache.new(enabled: false, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end
  end

  describe "#reserve_render_entries" do
    it "keeps pending size checks and warm entries when the next batch reserves space" do
      Dir.mktmpdir do |dir|
        file = File.join(dir, "cache.json")
        source = File.join(dir, "post.md")
        output = File.join(dir, "index.html")
        File.write(source, "body")
        File.write(output, "initial")
        cache = Hwaro::Core::Build::Cache.new(cache_path: file)
        cache.reserve_render_entries(32)
        cache.update(source, output)
        cache.reserve_render_entries(64)
        # A final rewrite must be included in the persisted size.
        File.write(output, "published")
        cache.save

        warm = Hwaro::Core::Build::Cache.new(cache_path: file)
        warm.reserve_render_entries(128)
        warm.change_reason(source, output).should be_nil
        File.write(output, "")
        warm.change_reason(source, output).should eq("output_size_changed")
      end
    end
  end

  describe "#empty_rebuild_reason" do
    it "matches a normal miss only while the cache is empty" do
      Dir.mktmpdir do |dir|
        source = File.join(dir, "post.md")
        File.write(source, "post")
        cache = Hwaro::Core::Build::Cache.new(cache_path: File.join(dir, "cache.json"))
        cache.empty_rebuild_reason.should eq("no_entry")
        cache.update(source)
        cache.empty_rebuild_reason.should be_nil
        cache.clear
        cache.empty_rebuild_reason.should eq("full_rebuild")
        cache.empty_rebuild_reason.should eq(cache.change_reason(source))
      end
    end
  end

  # ===========================================================================
  # changed? — core change detection
  # ===========================================================================
  describe "#changed?" do
    it "returns true when cache is disabled" do
      cache = Hwaro::Core::Build::Cache.new(enabled: false)
      cache.changed?("any/path.md").should be_true
    end

    it "returns true for non-existent file" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.changed?("non_existent_file.md").should be_true
      end
    end

    it "returns true for file not in cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.changed?(test_file).should be_true
      end
    end

    it "returns false for unchanged file in cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "returns true when file content changes" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "original content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        sleep 10.milliseconds
        File.write(test_file, "modified content")

        cache.changed?(test_file).should be_true
      end
    end

    it "returns false when file is touched but content is identical" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "same content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        sleep 10.milliseconds
        File.write(test_file, "same content")

        cache.changed?(test_file).should be_false
      end
    end

    it "returns true when output file does not exist" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_file)

        cache.changed?(test_file, output_file).should be_true
      end
    end

    it "returns false when both source and output exist and source unchanged" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        File.write(test_file, "content")
        File.write(output_file, "<p>content</p>")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_file)

        cache.changed?(test_file, output_file).should be_false
      end
    end

    it "returns true when output is deleted after caching" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        File.write(test_file, "content")
        File.write(output_file, "<p>content</p>")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_file)

        File.delete(output_file)
        cache.changed?(test_file, output_file).should be_true
      end
    end

    it "returns true when source is deleted after caching" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        File.delete(test_file)
        cache.changed?(test_file).should be_true
      end
    end

    it "returns false when checking without output_path but originally cached with one" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, "/some/output.html")

        # Check without output_path — output check is skipped (empty string)
        cache.changed?(test_file).should be_false
      end
    end

    it "handles empty file correctly" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "empty.md")
        File.write(test_file, "")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "detects change from empty to non-empty" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        sleep 10.milliseconds
        File.write(test_file, "now has content")
        cache.changed?(test_file).should be_true
      end
    end

    # Racy-git (#857): an entry stamped while the file's mtime was still
    # inside its timestamp tick cannot vouch for the bytes — a same-size
    # rewrite in that tick keeps the mtime. Pinning the rewrite's mtime to
    # the original is that rewrite; a future mtime is never safely old, so
    # neither depends on the clock.
    it "re-hashes a file whose stamp was recorded inside its mtime tick" do
      Dir.mktmpdir do |dir|
        test_file = File.join(dir, "test.md")
        tick = Time.utc + 1.hour
        File.write(test_file, "one")
        File.touch(test_file, tick)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: File.join(dir, ".hwaro_cache.json"))
        cache.update(test_file)

        File.write(test_file, "two")
        File.touch(test_file, tick)
        cache.changed?(test_file).should be_true
      end
    end

    # The refresh after a touch (same bytes, new mtime) is a stamp too.
    it "does not refresh a stored mtime to one inside its tick" do
      Dir.mktmpdir do |dir|
        test_file = File.join(dir, "test.md")
        File.write(test_file, "one")
        File.touch(test_file, Time.utc - 1.hour)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: File.join(dir, ".hwaro_cache.json"))
        cache.update(test_file)

        tick = Time.utc + 1.hour
        File.touch(test_file, tick)
        cache.changed?(test_file).should be_false

        File.write(test_file, "two")
        File.touch(test_file, tick)
        cache.changed?(test_file).should be_true
      end
    end

    # #859: a tool that restores mtimes (rsync -t, tar) can bring back the
    # recorded mtime with different bytes; the size still gives it away.
    it "re-hashes a file whose size moved under a restored mtime" do
      Dir.mktmpdir do |dir|
        test_file = File.join(dir, "test.md")
        File.write(test_file, "one")
        old = Time.utc - 1.hour
        File.touch(test_file, old)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: File.join(dir, ".hwaro_cache.json"))
        cache.update(test_file)

        File.write(test_file, "three")
        File.touch(test_file, old)
        cache.changed?(test_file).should be_true
      end
    end

    it "reuses a cold digest without reopening the source or losing stable warm hits" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "post.md")
        body = "---\ntitle: 글\n---\nBody"
        File.write(path, body)
        File.touch(path, Time.utc - 1.hour)
        info = File.info(path)
        stamp = {info.modification_time.to_unix_ms, info.size.to_i64, nil.as(String?)}
        file = File.join(dir, "cache.json")
        cache = SourceReadCountingCache.new(cache_path: file)
        cache.update(path, source_read: stamp, cold_source_digest: Digest::MD5.hexdigest(body))
        cache.save
        cache.hash_reads.should eq(0)

        warm = SourceReadCountingCache.new(cache_path: file)
        warm.changed?(path).should be_false
        warm.hash_reads.should eq(0)
        # An identical touch checks the stored digest before trusting the new stamp.
        File.touch(path, info.modification_time + 10.seconds)
        warm.changed?(path).should be_false
        warm.hash_reads.should eq(1)
      end
    end

    it "does not trust a cold digest when the source moved after parsing" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "post.md")
        File.write(path, "one")
        File.touch(path, Time.utc - 1.hour)
        old = File.info(path).modification_time
        stamp = {old.to_unix_ms, 3_i64, nil.as(String?)}
        File.write(path, "two")
        File.touch(path, old + 10.seconds)
        cache = Hwaro::Core::Build::Cache.new(cache_path: File.join(dir, "cache.json"))
        cache.update(path, source_read: stamp, cold_source_digest: Digest::MD5.hexdigest("one"))
        cache.changed?(path).should be_true
      end
    end

    # #859: a save between the render's read and the entry being recorded
    # must not be recorded as the bytes that render used.
    it "does not vouch for a file edited after the render read it" do
      Dir.mktmpdir do |dir|
        test_file = File.join(dir, "test.md")
        File.write(test_file, "one")
        old = Time.utc - 1.hour
        File.touch(test_file, old)
        read = {old.to_unix_ms, 3_i64, nil.as(String?)}

        File.write(test_file, "two")
        File.touch(test_file, old + 1.second)
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: File.join(dir, ".hwaro_cache.json"))
        cache.update(test_file, source_read: read)
        cache.changed?(test_file).should be_true
      end
    end

    it "records the bytes of a racy read, not the file's later same-tick rewrite" do
      Dir.mktmpdir do |dir|
        test_file = File.join(dir, "test.md")
        File.write(test_file, "one")
        written = File.info(test_file).modification_time
        read = {written.to_unix_ms, 3_i64, Digest::MD5.hexdigest("one").as(String?)}

        File.write(test_file, "two")
        File.utime(written, written, test_file)
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: File.join(dir, ".hwaro_cache.json"))
        cache.update(test_file, source_read: read)
        cache.changed?(test_file).should be_true
        # The same read recorded against unchanged bytes is up to date.
        File.write(test_file, "one")
        File.utime(written, written, test_file)
        cache.update(test_file, source_read: read)
        cache.changed?(test_file).should be_false
      end
    end

    it "trusts the stamp of a file that was safely old when recorded" do
      Dir.mktmpdir do |dir|
        test_file = File.join(dir, "test.md")
        File.write(test_file, "one")
        File.touch(test_file, Time.utc - 1.hour)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: File.join(dir, ".hwaro_cache.json"))
        cache.update(test_file)
        # Unreadable: re-hashing would fail and report a change.
        posix_only!("chmod can't make a file unreadable on Windows")
        File.chmod(test_file, 0o000)
        begin
          pending!("a 0o000 file is still readable (root)") if File::Info.readable?(test_file)
          cache.changed?(test_file).should be_false
        ensure
          File.chmod(test_file, 0o644)
        end
      end
    end

    it "detects change from non-empty to empty" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "has content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        sleep 10.milliseconds
        File.write(test_file, "")
        cache.changed?(test_file).should be_true
      end
    end

    it "returns false when cascade_hash and template_hash both match" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, "", cascade_hash: "c1", template_hash: "t1")
        cache.changed?(test_file, "", cascade_hash: "c1", template_hash: "t1").should be_false
      end
    end

    it "returns true when cascade_hash changes (parent _index cascade edit)" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, "", cascade_hash: "c1", template_hash: "t1")
        cache.changed?(test_file, "", cascade_hash: "c2", template_hash: "t1").should be_true
      end
    end

    it "returns true when template_hash changes (closure template edit)" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, "", cascade_hash: "c1", template_hash: "t1")
        cache.changed?(test_file, "", cascade_hash: "c1", template_hash: "t2").should be_true
      end
    end

    it "skips the template comparison when template_hash is nil" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        # Stored with a non-empty template_hash...
        cache.update(test_file, "", template_hash: "t1")
        # ...but a nil reader skips the template branch entirely, so the only
        # remaining checks (mtime/content/output) match → not changed.
        cache.changed?(test_file, "", template_hash: nil).should be_false
        # Distinct from a mismatching non-nil hash, which does invalidate.
        cache.changed?(test_file, "", template_hash: "t2").should be_true
      end
    end

    it "returns true when a recorded secondary output format file is missing" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        fmt_file = File.join(dir, "output.json")
        File.write(test_file, "content")
        File.write(output_file, "<p>content</p>")
        File.write(fmt_file, "{}")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_file, output_paths: [fmt_file])
        cache.changed?(test_file, output_file, extra_outputs: [fmt_file]).should be_false

        File.delete(fmt_file)
        cache.changed?(test_file, output_file, extra_outputs: [fmt_file]).should be_true
      end
    end

    it "returns true when a recorded derived path (alias stub, /page/N/) is missing" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        stub_file = File.join(dir, "old", "index.html")
        File.write(test_file, "content")
        File.write(output_file, "<p>content</p>")
        Dir.mkdir_p(File.dirname(stub_file))
        File.write(stub_file, "redirect")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_file, derived_paths: [stub_file])
        cache.changed?(test_file, output_file).should be_false

        File.delete(stub_file)
        cache.changed?(test_file, output_file).should be_true
      end
    end

    it "ignores extra_outputs that were not recorded (default empty)" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "returns true when stored cascade_hash defaults empty but a value is checked" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        # update with default cascade_hash ("")
        cache.update(test_file)
        cache.changed?(test_file, "", cascade_hash: "c1").should be_true
      end
    end

    it "handles large files" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "large.md")
        File.write(test_file, "x" * 1_000_000)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "detects single-byte change in large file" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "large.md")
        content = "a" * 100_000
        File.write(test_file, content)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        sleep 10.milliseconds
        modified = content.sub(/a\z/, "b")
        File.write(test_file, modified)
        cache.changed?(test_file).should be_true
      end
    end

    it "handles files with special characters in path" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "file with spaces.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "handles unicode filenames" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "한글파일.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "handles binary content" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "binary.bin")
        File.write(test_file, "\x00\x01\x02\xFF\xFE")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "handles file with only newlines" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "newlines.md")
        File.write(test_file, "\n\n\n")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end

    it "handles deeply nested file paths" do
      Dir.mktmpdir do |dir|
        nested_dir = File.join(dir, "a", "b", "c", "d", "e")
        FileUtils.mkdir_p(nested_dir)
        test_file = File.join(nested_dir, "deep.md")
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end
  end

  # ===========================================================================
  # update
  # ===========================================================================
  describe "#update" do
    it "does nothing when cache is disabled" do
      cache = Hwaro::Core::Build::Cache.new(enabled: false)
      cache.update("any/path.md")
      cache.stats[:total].should eq(0)
    end

    it "stores file entry in cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        cache.changed?(test_file).should be_false
      end
    end

    it "stores output path with entry" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        File.write(test_file, "content")
        File.write(output_file, "<p>content</p>")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_file)

        cache.changed?(test_file, output_file).should be_false
      end
    end

    # `rsync -a`, `tar`, `cp -p`, a restored backup: the bytes are new and the
    # mtime is OLDER. The page re-rendered, but the entry kept describing the
    # previous render, so putting the previous file back was a cache hit on
    # output that came from the other one.
    it "replaces the entry when the source's mtime went backwards" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        newer = Time.utc - 1.hour
        older = Time.utc - 2.hours

        File.write(test_file, "version A")
        File.touch(test_file, newer)
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        File.write(test_file, "version B, restored")
        File.touch(test_file, older)
        cache.changed?(test_file).should be_true
        cache.update(test_file)
        cache.changed?(test_file).should be_false

        File.write(test_file, "version A")
        File.touch(test_file, newer)
        cache.changed?(test_file).should be_true
      end
    end

    # The render wrote the page, then the source could not be described (an
    # editor's delete-and-rename save, a directory moved away and back). The
    # entry of the PREVIOUS render must not survive that: it would match
    # again as soon as the inputs it describes came back.
    it "stops vouching for the last render when the source is gone at update time" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        old_output = File.join(dir, "old.html")
        new_output = File.join(dir, "new.html")
        stamp = Time.utc - 1.hour

        File.write(test_file, "content")
        File.touch(test_file, stamp)
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, old_output, template_hash: "t1")

        File.delete(test_file)
        cache.update(test_file, new_output, template_hash: "t2")

        File.write(test_file, "content")
        File.touch(test_file, stamp)
        cache.changed?(test_file, template_hash: "t1").should be_true
        cache.changed?(test_file, template_hash: "t2").should be_true
        # What that render wrote is still on record, so a page that never
        # comes back takes its output with it; the file it stopped writing
        # is handed to the prune.
        cache.take_orphaned_outputs.should eq([old_output])
        cache.prune_entries_not_in(Set(String).new).should eq([new_output])
      end
    end

    it "stops vouching for the last render when the source cannot be read" do
      posix_only!("chmod-based permissions")
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        stamp = Time.utc - 1.hour

        File.write(test_file, "content")
        File.touch(test_file, stamp)
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, template_hash: "t1")

        File.chmod(test_file, 0o000)
        pending!("running as root: the file stays readable") if File::Info.readable?(test_file)
        cache.update(test_file, template_hash: "t2")
        File.chmod(test_file, 0o644)

        cache.changed?(test_file, template_hash: "t1").should be_true
        cache.changed?(test_file, template_hash: "t2").should be_true
      end
    end

    it "updates existing entry when content changes" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")

        File.write(test_file, "version 1")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)

        sleep 10.milliseconds
        File.write(test_file, "version 2")
        cache.update(test_file)

        cache.changed?(test_file).should be_false
        cache.stats[:total].should eq(1) # Still just one entry
      end
    end

    it "skips update when mtime and output_path unchanged (optimization)" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, "out.html")
        cache.update(test_file, "out.html")
        cache.stats[:total].should eq(1)
      end
    end

    it "re-updates when output_path changes" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        out1 = File.join(dir, "out1.html")
        out2 = File.join(dir, "out2.html")
        File.write(test_file, "content")
        File.write(out1, "html1")
        File.write(out2, "html2")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, out1)
        cache.changed?(test_file, out1).should be_false

        # Same source, different output path
        cache.update(test_file, out2)
        cache.changed?(test_file, out2).should be_false
      end
    end

    it "keeps files that move between primary, sibling and derived outputs" do
      Dir.mktmpdir do |dir|
        cache = Hwaro::Core::Build::Cache.new(cache_path: File.join(dir, "cache.json"))
        source = File.join(dir, "post.md")
        File.write(source, "body")
        primary, sibling, stub, stale = %w[index.html index.json alias.html gone.html].map { |name| File.join(dir, name) }
        cache.update(source, primary, output_paths: [sibling], derived_paths: [stub, stale])
        cache.update(source, stub, output_paths: [primary], derived_paths: [sibling])
        cache.take_orphaned_outputs.should eq([stale])
      end
    end

    it "stores output_paths with the entry and returns them via output_paths_for" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_paths: [File.join(dir, "out.json"), File.join(dir, "out.xml")])

        cache.output_paths_for(test_file).should eq([File.join(dir, "out.json"), File.join(dir, "out.xml")])
      end
    end

    it "re-updates when only output_paths changes" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file, output_paths: [File.join(dir, "out.json")])
        cache.update(test_file, output_paths: [File.join(dir, "out.json"), File.join(dir, "out.xml")])

        cache.output_paths_for(test_file).should eq([File.join(dir, "out.json"), File.join(dir, "out.xml")])
      end
    end

    it "handles many files" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        files = (1..50).map do |i|
          path = File.join(dir, "file#{i}.md")
          File.write(path, "content #{i}")
          path
        end

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        files.each { |f| cache.update(f) }

        cache.stats[:total].should eq(50)
        files.each { |f| cache.changed?(f).should be_false }
      end
    end

    it "update then invalidate then update again" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false

        cache.invalidate(test_file)
        cache.changed?(test_file).should be_true

        cache.update(test_file)
        cache.changed?(test_file).should be_false
      end
    end
  end

  # ===========================================================================
  # invalidate
  # ===========================================================================
  describe "#copy_stamp_trusted?" do
    it "inherits pending checks without a disk cache when preserving a copied link" do
      before = Hwaro::Core::Build::Cache.new(enabled: false)
      after = Hwaro::Core::Build::Cache.new(enabled: false)
      now = Time.utc.to_unix_ms
      settled = now - 10_000
      dest = "public/linked.txt"

      before.copy_stamp_trusted?(dest, settled, now, source_linked: true).should be_false
      after.inherit_copy_checks(before)
      after.copy_stamp_trusted?(dest, settled, now).should be_false
      after.copy_stamp_trusted?(dest, settled, now).should be_true
    end

    # #859: one Cache serves every rebuild of a serve session, so a racy copy
    # must stay listed until a settled check takes it off, saved or not.
    it "distrusts a racy copy until one check against a settled source" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        now = Time.utc.to_unix_ms
        cache.copy_stamp_trusted?("public/a.css", now, now).should be_false
        cache.save

        settled = now - 3_600_000
        reloaded = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.copy_stamp_trusted?("public/a.css", settled, now).should be_false
        cache.copy_stamp_trusted?("public/a.css", settled, now).should be_true
        reloaded.copy_stamp_trusted?("public/a.css", settled, now).should be_false
        reloaded.copy_stamp_trusted?("public/b.css", settled, now).should be_true
      end
    end
  end

  describe "#invalidate" do
    it "removes file from cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false

        cache.invalidate(test_file)
        cache.changed?(test_file).should be_true
      end
    end

    it "is a no-op for files not in cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.invalidate("not_in_cache.md")
        cache.stats[:total].should eq(0)
      end
    end

    it "only removes the specified file" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        file1 = File.join(dir, "a.md")
        file2 = File.join(dir, "b.md")
        file3 = File.join(dir, "c.md")
        File.write(file1, "a")
        File.write(file2, "b")
        File.write(file3, "c")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(file1)
        cache.update(file2)
        cache.update(file3)

        cache.invalidate(file2)
        cache.changed?(file1).should be_false
        cache.changed?(file2).should be_true
        cache.changed?(file3).should be_false
        cache.stats[:total].should eq(2)
      end
    end

    it "can invalidate all files one by one" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        files = (1..5).map do |i|
          path = File.join(dir, "f#{i}.md")
          File.write(path, "c#{i}")
          path
        end

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        files.each { |f| cache.update(f) }
        cache.stats[:total].should eq(5)

        files.each { |f| cache.invalidate(f) }
        cache.stats[:total].should eq(0)
      end
    end
  end

  # ===========================================================================
  # clear
  # ===========================================================================
  describe "#clear" do
    it "removes all entries from cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file1 = File.join(dir, "test1.md")
        test_file2 = File.join(dir, "test2.md")
        File.write(test_file1, "content1")
        File.write(test_file2, "content2")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file1)
        cache.update(test_file2)
        cache.save

        cache.clear

        cache.stats[:total].should eq(0)
        File.exists?(cache_path).should be_false
      end
    end

    it "handles clear when cache file doesn't exist" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.clear
        cache.stats[:total].should eq(0)
      end
    end

    it "makes all previously cached files report as changed" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.changed?(test_file).should be_false

        cache.clear
        cache.changed?(test_file).should be_true
      end
    end

    it "allows re-populating after clear" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.clear
        cache.update(test_file)
        cache.changed?(test_file).should be_false
        cache.stats[:total].should eq(1)
      end
    end
  end

  # ===========================================================================
  # save and load — persistence
  # ===========================================================================
  describe "#save and #load" do
    it "persists cache to disk" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache1.update(test_file)
        cache1.save

        File.exists?(cache_path).should be_true

        cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache2.changed?(test_file).should be_false
      end
    end

    it "parses legacy cache format (plain array without metadata) but drops its entries" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")
        mtime = File.info(test_file).modification_time.to_unix_ms

        legacy_json = %([{"path":"#{test_file}","mtime":#{mtime},"hash":"","output_path":""}])
        File.write(cache_path, legacy_json)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        # Parsed, not rejected as corrupt — the file survives the load.
        File.exists?(cache_path).should be_true
        # But a legacy array carries no generator_version, so the hwaro that
        # wrote those entries is unknown and they cannot be trusted to match
        # this renderer's output.
        cache.stats[:total].should eq(0)
      end
    end

    it "loads new format entries that are missing optional fields" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")
        mtime = File.info(test_file).modification_time.to_unix_ms

        new_json = <<-JSON
          {
            "metadata":{"template_hash":"abc","config_hash":"def","generator_version":"#{Hwaro::VERSION}"},
            "entries":[{"path":"#{test_file}","mtime":#{mtime},"hash":"","output_path":""}]
          }
          JSON
        File.write(cache_path, new_json)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(1)
        cache.changed?(test_file).should be_false
      end
    end

    it "handles corrupted cache file gracefully" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(cache_path, "invalid json content{{{")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end

    it "handles empty cache file" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(cache_path, "")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end

    it "handles cache file with empty entries array" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(cache_path, %({"metadata":{"template_hash":"","config_hash":""},"entries":[]}))

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end

    it "handles cache file with unknown extra fields in entries" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")
        mtime = File.info(test_file).modification_time.to_unix_ms

        json_with_extra = <<-JSON
          {
            "metadata":{"template_hash":"","config_hash":"","generator_version":"#{Hwaro::VERSION}"},
            "entries":[{"path":"#{test_file}","mtime":#{mtime},"hash":"","output_path":"","unknown_field":"value"}]
          }
          JSON
        File.write(cache_path, json_with_extra)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(1)
      end
    end

    it "handles cache file that is valid JSON but wrong structure" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(cache_path, %({"random": "data"}))

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end

    it "handles cache file that is JSON null" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(cache_path, "null")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.stats[:total].should eq(0)
      end
    end

    it "does not save when disabled" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")

        cache = Hwaro::Core::Build::Cache.new(enabled: false, cache_path: cache_path)
        cache.save

        File.exists?(cache_path).should be_false
      end
    end

    it "preserves multiple entries across save/load cycles" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        files = (1..5).map do |i|
          path = File.join(dir, "file#{i}.md")
          File.write(path, "content #{i}")
          path
        end

        cache1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        files.each { |f| cache1.update(f) }
        cache1.save

        cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache2.stats[:total].should eq(5)
        files.each { |f| cache2.changed?(f).should be_false }
      end
    end

    it "round-trips output_path through save/load" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        output_file = File.join(dir, "output.html")
        File.write(test_file, "content")
        File.write(output_file, "<p>content</p>")

        cache1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache1.update(test_file, output_file)
        cache1.save

        cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache2.changed?(test_file, output_file).should be_false
      end
    end

    it "round-trips output_paths through save/load" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache1.update(test_file, output_paths: [File.join(dir, "out.json"), File.join(dir, "out.xml")])
        cache1.save

        cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache2.output_paths_for(test_file).should eq([File.join(dir, "out.json"), File.join(dir, "out.xml")])
      end
    end

    it "loads cache JSON without an output_paths key as an empty array" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")
        mtime = File.info(test_file).modification_time.to_unix_ms

        legacy_json = <<-JSON
          {
            "metadata":{"template_hash":"","config_hash":"","generator_version":"#{Hwaro::VERSION}"},
            "entries":[{"path":"#{test_file}","mtime":#{mtime},"hash":"","output_path":""}]
          }
          JSON
        File.write(cache_path, legacy_json)

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.output_paths_for(test_file).should eq([] of String)
        cache.changed?(test_file).should be_false
      end
    end

    it "multiple save/load cycles preserve correct state" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        f1 = File.join(dir, "f1.md")
        f2 = File.join(dir, "f2.md")
        File.write(f1, "v1")
        File.write(f2, "v1")

        # Cycle 1: cache both
        c1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c1.update(f1)
        c1.update(f2)
        c1.save

        # Cycle 2: modify f1, rebuild
        sleep 10.milliseconds
        File.write(f1, "v2")

        c2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c2.changed?(f1).should be_true
        c2.changed?(f2).should be_false
        c2.update(f1)
        c2.save

        # Cycle 3: both should be cached
        c3 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c3.changed?(f1).should be_false
        c3.changed?(f2).should be_false
      end
    end

    it "handles overwriting old cache file" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        f1 = File.join(dir, "old.md")
        f2 = File.join(dir, "new.md")
        File.write(f1, "old")
        File.write(f2, "new")

        c1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c1.update(f1)
        c1.save

        # New cache overwrites
        c2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c2.update(f2)
        c2.save

        # Load: should have both (f1 from loaded, f2 from update)
        c3 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c3.stats[:total].should eq(2)
      end
    end

    it "retries a failed atomic publish without another update" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        path = File.join(dir, "post.md")
        File.write(path, "content")
        cache = Hwaro::Core::Build::Cache.new(cache_path: cache_path)
        cache.update(path)

        Dir.mkdir(cache_path)
        with_captured_log { cache.save }
        Dir.delete(cache_path)
        cache.save

        Hwaro::Core::Build::Cache.new(cache_path: cache_path).changed?(path).should be_false
      end
    end

    it "does not rewrite the cache file on a no-op second save" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.save # first write, clears @dirty

        first_bytes = File.read(cache_path)
        first_mtime = File.info(cache_path).modification_time

        sleep 10.milliseconds
        cache.save # no mutation since last save → guard skips rewrite

        # Bytes are unchanged and (since @dirty stayed false) the file was not
        # touched at all, so mtime is identical too.
        File.read(cache_path).should eq(first_bytes)
        File.info(cache_path).modification_time.should eq(first_mtime)
      end
    end

    it "rewrites the cache file when an entry is added after save" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        f1 = File.join(dir, "f1.md")
        f2 = File.join(dir, "f2.md")
        File.write(f1, "one")
        File.write(f2, "two")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(f1)
        cache.save
        File.read(cache_path).includes?(f2).should be_false

        cache.update(f2) # real mutation → marks dirty
        cache.save
        File.read(cache_path).includes?(f2).should be_true
      end
    end

    it "upgrades a legacy-format cache file to the metadata format on next save" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")
        mtime = File.info(test_file).modification_time.to_unix_ms

        legacy_json = %([{"path":"#{test_file}","mtime":#{mtime},"hash":"","output_path":""}])
        File.write(cache_path, legacy_json)

        # Legacy load marks @dirty=true so the first save upgrades the format
        # even on an otherwise no-op build. Its entries are dropped (unknown
        # writer version), so re-register the file to have something to write.
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.save

        data = Hwaro::Core::Build::CacheData.from_json(File.read(cache_path))
        data.entries.size.should eq(1)
        data.metadata.should be_a(Hwaro::Core::Build::CacheMetadata)
        data.metadata.generator_version.should eq(Hwaro::VERSION)
      end
    end

    it "stamps the running hwaro version on every saved cache file" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.save

        bytes = File.read(cache_path)
        data = Hwaro::Core::Build::CacheData.from_json(bytes)
        data.metadata.generator_version.should eq(Hwaro::VERSION)
        # The streaming writer preserves the complete CacheData wire format.
        bytes.should eq(data.to_json)
      end
    end

    it "matches JSON::Serializable across chunks, escaped keys and multiple outputs" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        100.times do |i|
          source = File.join(dir, "post-#{i}.md")
          File.write(source, "Body")
          cache.update(source, File.join(dir, "한글#{i}.html"),
            template_hash: "a\"b\\c\n\t\u0000\u007f", output_paths: [File.join(dir, "#{i}.json")],
            derived_paths: [File.join(dir, "#{i}-alias.html")])
        end
        cache.save
        bytes = File.read(cache_path)
        data = Hwaro::Core::Build::CacheData.from_json(bytes)
        data.entries.size.should eq(100)
        data.entries.first.template_hash.should eq("a\"b\\c\n\t\u0000\u007f")
        bytes.should eq(data.to_json)
      end
    end

    it "reuses entries written by the same hwaro version" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        c1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c1.update(test_file)
        c1.save

        c2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c2.stats[:total].should eq(1)
        c2.changed?(test_file).should be_false
      end
    end

    it "invalidates entries written by a different hwaro version" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        c1 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c1.update(test_file)
        c1.save

        # Same sources, same templates, same config — only the renderer moved.
        # Nothing else in the entry can detect that, so without the version
        # stamp a rendering fix would never reach an incrementally-built site.
        data = Hwaro::Core::Build::CacheData.from_json(File.read(cache_path))
        data.metadata.generator_version = "0.0.0-not-this-build"
        File.write(cache_path, data.to_json)

        c2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        c2.stats[:total].should eq(0)
        c2.changed?(test_file).should be_true
      end
    end
  end

  # ===========================================================================
  # output_paths_for
  # ===========================================================================
  describe "#output_paths_for" do
    it "returns an empty array for a file not in cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.output_paths_for("ghost.md").should eq([] of String)
      end
    end

    it "returns an empty array for an entry recorded without output_paths" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        test_file = File.join(dir, "test.md")
        File.write(test_file, "content")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(test_file)
        cache.output_paths_for(test_file).should eq([] of String)
      end
    end

    it "returns an empty array when the cache is disabled" do
      cache = Hwaro::Core::Build::Cache.new(enabled: false)
      cache.output_paths_for("any.md").should eq([] of String)
    end
  end

  # ===========================================================================
  # stats
  # ===========================================================================
  describe "#stats" do
    it "returns correct statistics" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        file1 = File.join(dir, "exists.md")
        file2 = File.join(dir, "deleted.md")

        File.write(file1, "content1")
        File.write(file2, "content2")

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(file1)
        cache.update(file2)

        File.delete(file2)

        stats = cache.stats
        stats[:total].should eq(2)
        stats[:valid].should eq(1)
      end
    end

    it "returns zero for empty cache" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        stats = cache.stats
        stats[:total].should eq(0)
        stats[:valid].should eq(0)
      end
    end

    it "counts all valid when none deleted" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        files = (1..3).map do |i|
          path = File.join(dir, "f#{i}.md")
          File.write(path, "c#{i}")
          path
        end

        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        files.each { |f| cache.update(f) }

        stats = cache.stats
        stats[:total].should eq(3)
        stats[:valid].should eq(3)
      end
    end
  end

  # ===========================================================================
  # enabled?
  # ===========================================================================
  describe "#enabled?" do
    it "returns true when enabled" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.enabled?.should be_true
      end
    end

    it "returns false when disabled" do
      cache = Hwaro::Core::Build::Cache.new(enabled: false)
      cache.enabled?.should be_false
    end
  end
end

# ===========================================================================
# CacheEntry serialization
# ===========================================================================
describe Hwaro::Core::Build::CacheEntry do
  it "serializes and deserializes to JSON" do
    entry = Hwaro::Core::Build::CacheEntry.new(
      path: "test.md",
      mtime: 1234567890_i64,
      hash: "abc123",
      output_path: "test.html",
      template_hash: "tmpl_hash",
      config_hash: "cfg_hash",
    )

    json = entry.to_json
    restored = Hwaro::Core::Build::CacheEntry.from_json(json)

    restored.path.should eq("test.md")
    restored.mtime.should eq(1234567890_i64)
    restored.hash.should eq("abc123")
    restored.output_path.should eq("test.html")
    restored.template_hash.should eq("tmpl_hash")
    restored.config_hash.should eq("cfg_hash")
  end

  it "handles missing optional fields on deserialize" do
    json = %({"path":"test.md","mtime":123,"hash":"abc","output_path":"out.html"})
    entry = Hwaro::Core::Build::CacheEntry.from_json(json)
    entry.template_hash.should eq("")
    entry.config_hash.should eq("")
  end

  it "handles entry with empty strings" do
    entry = Hwaro::Core::Build::CacheEntry.new(
      path: "",
      mtime: 0_i64,
      hash: "",
      output_path: "",
    )
    json = entry.to_json
    restored = Hwaro::Core::Build::CacheEntry.from_json(json)
    restored.path.should eq("")
    restored.mtime.should eq(0_i64)
  end

  it "handles entry with large mtime" do
    entry = Hwaro::Core::Build::CacheEntry.new(
      path: "test.md",
      mtime: 9999999999999_i64,
      hash: "abc",
      output_path: "out.html",
    )
    json = entry.to_json
    restored = Hwaro::Core::Build::CacheEntry.from_json(json)
    restored.mtime.should eq(9999999999999_i64)
  end

  it "handles entry with unicode path" do
    entry = Hwaro::Core::Build::CacheEntry.new(
      path: "content/한글/포스트.md",
      mtime: 100_i64,
      hash: "abc",
      output_path: "public/한글/포스트/index.html",
    )
    json = entry.to_json
    restored = Hwaro::Core::Build::CacheEntry.from_json(json)
    restored.path.should eq("content/한글/포스트.md")
    restored.output_path.should eq("public/한글/포스트/index.html")
  end

  it "ignores unknown fields during deserialization" do
    json = %({"path":"test.md","mtime":100,"hash":"abc","output_path":"out.html","future_field":42,"another":"new"})
    entry = Hwaro::Core::Build::CacheEntry.from_json(json)
    entry.path.should eq("test.md")
    entry.hash.should eq("abc")
  end

  it "round-trips output_paths through to_json/from_json" do
    entry = Hwaro::Core::Build::CacheEntry.new(
      path: "test.md",
      mtime: 100_i64,
      hash: "abc",
      output_path: "out.html",
      output_paths: ["out.json", "out.xml"],
    )
    json = entry.to_json
    restored = Hwaro::Core::Build::CacheEntry.from_json(json)
    restored.output_paths.should eq(["out.json", "out.xml"])
  end

  it "defaults output_paths to an empty array when legacy JSON omits the key" do
    json = %({"path":"test.md","mtime":100,"hash":"abc","output_path":"out.html"})
    entry = Hwaro::Core::Build::CacheEntry.from_json(json)
    entry.output_paths.should eq([] of String)
  end
end

# ===========================================================================
# Global checksums — template and config invalidation
# ===========================================================================
describe Hwaro::Core::Build::Cache, "global checksums" do
  it "invalidates all entries when template hash changes" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)
      cache.save

      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("tmpl_v2", "cfg_v1")

      cache2.changed?(test_file).should be_true
    end
  end

  it "invalidates all entries when config hash changes" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)
      cache.save

      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("tmpl_v1", "cfg_v2")

      cache2.changed?(test_file).should be_true
    end
  end

  it "invalidates when both template and config change" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)
      cache.save

      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("tmpl_v2", "cfg_v2")

      cache2.changed?(test_file).should be_true
    end
  end

  it "preserves entries when checksums are unchanged" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)
      cache.save

      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("tmpl_v1", "cfg_v1")

      cache2.changed?(test_file).should be_false
    end
  end

  it "does not invalidate on first build (empty metadata)" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)

      cache.changed?(test_file).should be_false
    end
  end

  it "handles calling set_global_checksums multiple times" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("v1", "v1")
      cache.update(test_file)

      # Call again with same values — should not invalidate
      cache.set_global_checksums("v1", "v1")
      cache.changed?(test_file).should be_false
    end
  end

  it "invalidates all entries, not just some" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      files = (1..5).map do |i|
        path = File.join(dir, "f#{i}.md")
        File.write(path, "c#{i}")
        path
      end

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("v1", "v1")
      files.each { |f| cache.update(f) }
      cache.save

      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("v2", "v1")

      files.each { |f| cache2.changed?(f).should be_true }
    end
  end

  it "allows rebuilding cache after invalidation" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("v1", "v1")
      cache.update(test_file)
      cache.save

      # Load with new template → invalidates
      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("v2", "v1")
      cache2.changed?(test_file).should be_true

      # Re-cache and save
      cache2.update(test_file)
      cache2.save

      # Load again with same v2 → should be cached
      cache3 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache3.set_global_checksums("v2", "v1")
      cache3.changed?(test_file).should be_false
    end
  end

  it "does not invalidate on template change when invalidate_on_template_change is false" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)
      cache.save

      # Template-dependency-tracking mode: a template edit must NOT wipe the
      # whole cache — per-page closure hashes decide invalidation instead.
      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("tmpl_v2", "cfg_v1", invalidate_on_template_change: false)

      cache2.changed?(test_file).should be_false
    end
  end

  it "still invalidates on config change even when invalidate_on_template_change is false" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      test_file = File.join(dir, "test.md")
      File.write(test_file, "content")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.set_global_checksums("tmpl_v1", "cfg_v1")
      cache.update(test_file)
      cache.save

      # Config-change invalidation is ungated and fires regardless of the flag.
      cache2 = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache2.set_global_checksums("tmpl_v1", "cfg_v2", invalidate_on_template_change: false)

      cache2.changed?(test_file).should be_true
    end
  end
end

# ===========================================================================
# page/section-set fingerprints (listing-page invalidation)
# ===========================================================================
describe Hwaro::Core::Build::Cache, "set fingerprints" do
  it "reports a change against fresh (empty) fingerprints" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.page_set_changed?("fp1").should be_true
      cache.section_set_changed?("sfp1").should be_true
    end
  end

  it "records fingerprints and compares them on subsequent calls" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.record_set_fingerprints("fp1", "sfp1")

      cache.page_set_changed?("fp1").should be_false
      cache.page_set_changed?("fp2").should be_true
      cache.section_set_changed?("sfp1").should be_false
      cache.section_set_changed?("sfp2").should be_true
    end
  end

  it "persists fingerprints across save/load" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.record_set_fingerprints("fp1", "sfp1")
      cache.save

      reloaded = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      reloaded.page_set_changed?("fp1").should be_false
      reloaded.section_set_changed?("sfp1").should be_false
      reloaded.page_set_changed?("fp2").should be_true
    end
  end

  it "does not flip dirty (no rewrite) when recording identical fingerprints" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.record_set_fingerprints("fp1", "sfp1")
      cache.save # clears @dirty

      first_bytes = File.read(cache_path)
      first_mtime = File.info(cache_path).modification_time

      sleep 10.milliseconds
      # Identical values → @dirty stays false → save is a no-op.
      cache.record_set_fingerprints("fp1", "sfp1")
      cache.save

      File.read(cache_path).should eq(first_bytes)
      File.info(cache_path).modification_time.should eq(first_mtime)
    end
  end

  it "is a no-op when caching is disabled" do
    cache = Hwaro::Core::Build::Cache.new(enabled: false)
    cache.record_set_fingerprints("fp1", "sfp1")
    # Early return on @enabled means the metadata never updates.
    cache.page_set_changed?("fp1").should be_true
  end
end

# ===========================================================================
# Compute helpers
# ===========================================================================
describe Hwaro::Core::Build::Cache, "compute helpers" do
  it "computes consistent template hash" do
    templates = {"page" => "<p>{{ content }}</p>", "default" => "<html>{{ content }}</html>"}
    hash1 = Hwaro::Core::Build::Cache.compute_templates_hash(templates)
    hash2 = Hwaro::Core::Build::Cache.compute_templates_hash(templates)
    hash1.should eq(hash2)
  end

  it "produces different hash for different templates" do
    t1 = {"page" => "<p>v1</p>"}
    t2 = {"page" => "<p>v2</p>"}
    Hwaro::Core::Build::Cache.compute_templates_hash(t1).should_not eq(
      Hwaro::Core::Build::Cache.compute_templates_hash(t2)
    )
  end

  it "produces different hash for different template names" do
    t1 = {"page" => "<p>same</p>"}
    t2 = {"other" => "<p>same</p>"}
    Hwaro::Core::Build::Cache.compute_templates_hash(t1).should_not eq(
      Hwaro::Core::Build::Cache.compute_templates_hash(t2)
    )
  end

  it "produces consistent hash regardless of insertion order" do
    t1 = {"a" => "1", "b" => "2", "c" => "3"}
    t2 = {"c" => "3", "a" => "1", "b" => "2"}
    Hwaro::Core::Build::Cache.compute_templates_hash(t1).should eq(
      Hwaro::Core::Build::Cache.compute_templates_hash(t2)
    )
  end

  it "handles empty template set" do
    hash = Hwaro::Core::Build::Cache.compute_templates_hash({} of String => String)
    hash.should_not be_empty
  end

  it "handles single template" do
    hash = Hwaro::Core::Build::Cache.compute_templates_hash({"only" => "content"})
    hash.should_not be_empty
  end

  it "detects even tiny template changes" do
    t1 = {"page" => "a"}
    t2 = {"page" => "b"}
    Hwaro::Core::Build::Cache.compute_templates_hash(t1).should_not eq(
      Hwaro::Core::Build::Cache.compute_templates_hash(t2)
    )
  end

  # --- compute_config_hash(config, env) ---------------------------------------
  it "folds the active env into the effective config hash" do
    config = Hwaro::Models::Config.new
    prod = Hwaro::Core::Build::Cache.compute_config_hash(config, env: "prod")
    dev = Hwaro::Core::Build::Cache.compute_config_hash(config, env: "dev")
    prod.should_not eq(dev)
  end

  it "folds base_url into the effective config hash without touching raw" do
    config = Hwaro::Models::Config.new
    config.base_url = "https://example.com"
    before = Hwaro::Core::Build::Cache.compute_config_hash(config, env: "prod")

    config.base_url = "https://other.example.com"
    after = Hwaro::Core::Build::Cache.compute_config_hash(config, env: "prod")

    before.should_not eq(after)
  end

  it "is stable across repeated calls with the same config" do
    config = Hwaro::Models::Config.new
    config.base_url = "https://example.com"
    config.raw = TOML.parse("title = \"site\"\ndescription = \"d\"")

    h1 = Hwaro::Core::Build::Cache.compute_config_hash(config, env: "prod")
    h2 = Hwaro::Core::Build::Cache.compute_config_hash(config, env: "prod")
    h1.should eq(h2)
  end

  it "is independent of raw key insertion order" do
    c1 = Hwaro::Models::Config.new
    c1.base_url = "https://example.com"
    c1.raw = TOML.parse("title = \"site\"\ndescription = \"d\"\nauthor = \"a\"")

    c2 = Hwaro::Models::Config.new
    c2.base_url = "https://example.com"
    c2.raw = TOML.parse("author = \"a\"\ndescription = \"d\"\ntitle = \"site\"")

    Hwaro::Core::Build::Cache.compute_config_hash(c1, env: "prod").should eq(
      Hwaro::Core::Build::Cache.compute_config_hash(c2, env: "prod")
    )
  end
end

# ===========================================================================
# compute_file_hash
# ===========================================================================
describe Hwaro::Core::Build::Cache, "#compute_file_hash" do
  it "produces consistent hash for same content" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      f = File.join(dir, "test.md")
      File.write(f, "hello world")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      h1 = cache.compute_file_hash(f)
      h2 = cache.compute_file_hash(f)
      h1.should eq(h2)
    end
  end

  it "produces different hash for different content" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      f1 = File.join(dir, "a.md")
      f2 = File.join(dir, "b.md")
      File.write(f1, "content A")
      File.write(f2, "content B")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      cache.compute_file_hash(f1).should_not eq(cache.compute_file_hash(f2))
    end
  end

  it "handles empty file" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      f = File.join(dir, "empty.md")
      File.write(f, "")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      hash = cache.compute_file_hash(f)
      hash.should_not be_empty
    end
  end

  it "handles binary content" do
    Dir.mktmpdir do |dir|
      cache_path = File.join(dir, ".hwaro_cache.json")
      f = File.join(dir, "bin")
      File.write(f, "\x00\xFF\xFE\x01")

      cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
      hash = cache.compute_file_hash(f)
      hash.should_not be_empty
    end
  end

  describe "a cache written before page URLs were spelled in NFC" do
    # An older hwaro published an NFD-stored page under its NFD spelling.
    # Rebuilt into, that tree never converges on APFS (the NFC page lands in
    # the old directory, and pruning the old spelling deletes the new file),
    # so such a cache is dropped and the build starts from an empty tree.
    it "is dropped when it records a page output that is not NFC" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        meta = %("template_hash":"","config_hash":"","generator_version":#{Hwaro::VERSION.to_json})
        entry = ->(output : String) { %({"path":"content/x.md","mtime":0,"hash":"","output_path":#{output.to_json}}) }
        nfd = "public/한글/index.html".unicode_normalize(:nfd)

        File.write(cache_path, %({"metadata":{#{meta}},"entries":[#{entry.call(nfd)}]}))
        Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path).stats[:total].should eq(0)

        # Written by a hwaro that spells URLs NFC: kept as it is.
        File.write(cache_path, %({"metadata":{#{meta},"nfc_output_names":true},"entries":[#{entry.call(nfd)}]}))
        Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path).stats[:total].should eq(1)

        # An older cache of a site already named NFC needs no rebuild.
        File.write(cache_path, %({"metadata":{#{meta}},"entries":[#{entry.call("public/한글/index.html")}]}))
        Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path).stats[:total].should eq(1)
      end
    end

    it "is stamped on save" do
      Dir.mktmpdir do |dir|
        cache_path = File.join(dir, ".hwaro_cache.json")
        File.write(File.join(dir, "x.md"), "x")
        cache = Hwaro::Core::Build::Cache.new(enabled: true, cache_path: cache_path)
        cache.update(File.join(dir, "x.md"))
        cache.save
        File.read(cache_path).should contain(%("nfc_output_names":true))
      end
    end
  end
end
