require "../../../spec_helper"

private alias DiskCache = Hwaro::Core::Build::Cache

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
