require "../../../spec_helper"

class Hwaro::Core::Build::Cache
  def test_cached_entry(path : String) : CacheEntry
    @entries[path]
  end
end

private alias DiskCache = Hwaro::Core::Build::Cache

describe Hwaro::Core::Build::CacheEntry do
  it "keeps single output sizes and optional hashes byte-identical to ordinary JSON" do
    root = File.expand_path("project")
    [-1_i64, 0_i64, Int64::MAX].each do |size|
      entry = Hwaro::Core::Build::CacheEntry.new(
        "content/item.md", 12_i64, "hash", "public/item/index.html",
        cascade_hash: "quote-\"-한글", output_sizes: [size])
      buffer = IO::Memory.new
      entry.write_cache_json(buffer, JSON::Builder.new(buffer), root, "", "".to_json)
      buffer.to_s.should eq(entry.to_json)
    end
  end

  it "streams the same JSON as a portable entry, including escaped paths and different config hashes" do
    root = File.expand_path("root")
    escaped = "한글/quote-\"-\n.html"
    outside = "#{root}-other/asset.xml"
    entry = Hwaro::Core::Build::CacheEntry.new(
      "content/demo.md", -1_i64, "hash", "#{root}/#{escaped}",
      config_hash: "cfg-\"-\t", output_sizes: [1_i64, 2_i64, 3_i64, 4_i64],
      output_paths: ["#{root}/p.xml", outside], derived_paths: ["#{root}/tag/index.html"])
    portable = entry
    portable.output_path = escaped
    portable.output_paths = ["p.xml", outside]
    portable.derived_paths = ["tag/index.html"]
    {entry.config_hash, "another"}.each do |config|
      buffer = IO::Memory.new
      entry.write_cache_json(buffer, JSON::Builder.new(buffer), root, config, config.to_json)
      buffer.to_s.should eq(portable.to_json)
    end
  end
end

describe Hwaro::Core::Build::ExcerptCache do
  it "reuses plain excerpts once per body, bounds their size and drops obsolete entries" do
    first = Hwaro::Core::Build::ExcerptCache.new(nil)
    first.fetch("one") { {"first", false} }
    first.fetch("two") { {"second", true} }
    first.fetch("one") { raise "duplicate render" }.should eq({"first", false})
    second = Hwaro::Core::Build::ExcerptCache.new(first.entries)
    second.fetch("two") { raise "missed existing excerpt" }.should eq({"second", true})
    large = "가" * 400
    second.fetch("large") { {large, false} }.should eq({large, false})
    second.entries.values.should eq([{"second", true}])
  end
end

# A single large value makes a full-sized intermediate string measurable
# without depending on when the collector runs or how much heap it retains.
private CACHE_PAYLOAD_SIZE = 4 * 1024 * 1024

private def large_build_cache(path : String)
  cache = DiskCache.new(cache_path: path)
  cache.set_global_checksums("a", "b", output_dir: "public")
  placeholder = Hwaro::Core::Build::ImagePlaceholder.new("x" * CACHE_PAYLOAD_SIZE, "#123456", "digest")
  cache.record_image_placeholders({"/photo.jpg" => placeholder})
  cache
end

describe "build cache IO" do
  it "writes the cache without allocating the whole JSON document" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      cache = large_build_cache(path)
      before = GC.stats.total_bytes
      cache.save
      (GC.stats.total_bytes - before).should be < CACHE_PAYLOAD_SIZE
      DiskCache.new(cache_path: path).image_placeholders.not_nil!["/photo.jpg"].uri.bytesize.should eq(CACHE_PAYLOAD_SIZE)
    end
  end

  it "loads entries without buffering the entire cache document" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      metadata = {template_hash: "a", config_hash: "b", output_dir: "public", generator_version: Hwaro::VERSION}
      entries = [{path: "글.md", output_paths: ["public/글.json"]}]
      # A future field can dwarf the data this version needs to retain.
      File.write(path, {entries: entries, extra: {payload: "x" * CACHE_PAYLOAD_SIZE}, metadata: metadata}.to_json)
      before = GC.stats.total_bytes
      cache = DiskCache.new(cache_path: path)
      (GC.stats.total_bytes - before).should be < CACHE_PAYLOAD_SIZE
      cache.tracks_output_dir?("public").should be_true
      cache.output_paths_for("글.md").should eq([File.expand_path("public/글.json")])
    end
  end

  it "shares repeated fingerprints without mixing different templates or configurations" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      metadata = {template_hash: "base", config_hash: "initial", generator_version: Hwaro::VERSION}
      entries = [
        {path: "a", config_hash: "one", template_hash: "page"},
        {path: "b", config_hash: "one", template_hash: "page"},
        {path: "c", config_hash: "one", template_hash: "section"},
        {path: "d", config_hash: "two", template_hash: "section"},
      ]
      File.write(path, {entries: entries, metadata: metadata}.to_json)
      cache = DiskCache.new(cache_path: path)
      a, b, c, d = entries.map { |entry| cache.test_cached_entry(entry[:path]) }
      b.config_hash.should be(a.config_hash)
      b.template_hash.should be(a.template_hash)
      c.config_hash.should be(b.config_hash)
      c.template_hash.should eq("section")
      d.config_hash.should eq("two")
      d.template_hash.should be(c.template_hash)
    end
  end

  it "decodes UTF-8 across the file buffer boundary on load and ownership checks" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      metadata = {template_hash: "a", config_hash: "b", output_dir: "public", generator_version: Hwaro::VERSION}
      prefix = %({"metadata":#{metadata.to_json},"entries":[{"path":")
      {1, 2, 3}.each do |split|
        padding = " " * (IO::DEFAULT_BUFFER_SIZE - prefix.bytesize - split)
        File.write(path, padding + prefix + %(🌍글.md","output_paths":["public/글.json"]}]}))
        cache = DiskCache.new(cache_path: path)
        cache.output_paths_for("🌍글.md").should eq([File.expand_path("public/글.json")])
        DiskCache.discard_if_tracking("public", path)
        File.exists?(path).should be_false
      end
    end
  end

  it "preserves escaped paths and output sizes on both sides of the buffer limit" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      metadata = {template_hash: "a", config_hash: "b", generator_version: Hwaro::VERSION}
      source = "article-\"🌍\".md"
      entries = [{path: source, output_sizes: [42, 0, 13], output_paths: ["글.json"], derived_paths: ["older.html"]}]
      {0, CACHE_PAYLOAD_SIZE}.each do |padding|
        File.write(path, {metadata: metadata, entries: entries, padding: " " * padding}.to_json)
        entry = DiskCache.new(cache_path: path).test_cached_entry(source)
        entry.output_sizes.should eq([42_i64, 0_i64, 13_i64])
        entry.output_paths.should eq([File.expand_path("글.json")])
        entry.derived_paths.should eq([File.expand_path("older.html")])
      end
    end
  end

  it "discards partial entries when the last record is truncated" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      File.write(path, %({"metadata":{"template_hash":"a","config_hash":"b","output_dir":"public"},"entries":[{"path":"first.md","output_path":"public/first.html"},{))
      cache = DiskCache.new(cache_path: path)
      cache.invalidation_reason.should eq("corrupt_cache")
      cache.tracks_output_dir?("public").should be_false
      cache.stats[:total].should eq(0)
      cache.take_orphaned_outputs.should be_empty
      File.exists?(path).should be_false
      cache.save
      File.exists?(path).should be_true
    end
  end

  it "treats invalid UTF-8 as corrupt even in skipped entries" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      File.write(path, %({"metadata":{"template_hash":"a","config_hash":"b","output_dir":"public"},"entries":[{"path":"\xff"}]}))
      DiskCache.discard_if_tracking("public", path)
      File.exists?(path).should be_true
      cache = DiskCache.new(cache_path: path)
      cache.invalidation_reason.should eq("corrupt_cache")
      File.exists?(path).should be_false
    end
  end

  it "checks output ownership without materializing unrelated cache data" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      large_build_cache(path).save
      before = GC.stats.total_bytes
      DiskCache.discard_if_tracking("other", path)
      (GC.stats.total_bytes - before).should be < CACHE_PAYLOAD_SIZE
      File.exists?(path).should be_true
      DiskCache.discard_if_tracking("public", path)
      File.exists?(path).should be_false
    end
  end

  it "recognizes a resolved target even when entries precede metadata" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      metadata = {template_hash: "a", config_hash: "b", output_dir: "link", output_target: "public"}
      File.write(path, {entries: [] of String, metadata: metadata}.to_json)
      DiskCache.discard_if_tracking("public", path)
      File.exists?(path).should be_false
    end
  end

  it "leaves legacy, incomplete and truncated caches alone" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache.json")
      metadata = {template_hash: "a", config_hash: "b", output_dir: "public"}
      ["[]", {metadata: metadata}.to_json, %({"metadata":#{metadata.to_json},"entries":[)].each do |contents|
        File.write(path, contents)
        DiskCache.discard_if_tracking("public", path)
        File.read(path).should eq(contents)
      end
    end
  end
end
