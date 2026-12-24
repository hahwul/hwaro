require "../../../spec_helper"

private alias RecoveryCache = Hwaro::Core::Build::Cache

private def recovery_metadata
  {template_hash: "tpl", config_hash: "cfg", output_dir: "public", generator_version: Hwaro::VERSION}
end

private def reject_snapshot(text : String)
  Dir.mktmpdir do |dir|
    path = File.join(dir, "cache.json")
    File.write(path, text)
    cache = RecoveryCache.new(cache_path: path)
    cache.tracks_output_dir?("public").should be_false
    cache.stats[:total].should eq(0)
    cache.take_orphaned_outputs.should be_empty
    cache.invalidation_reason.should_not be_nil
  end
end

describe "Build cache recovery" do
  it "rejects conflicting metadata blocks even on the ownership-only path" do
    text = %({"metadata":#{recovery_metadata.merge(output_dir: "elsewhere").to_json},"entries":[],"metadata":#{recovery_metadata.to_json}})
    Dir.mktmpdir do |dir|
      file = File.join(dir, "cache.json")
      File.write(file, text)
      RecoveryCache.discard_if_tracking("public", file)
      File.exists?(file).should be_true
    end
    reject_snapshot(text)
  end

  it "rejects a second entries array that drops previous claims" do
    reject_snapshot(%({"metadata":#{recovery_metadata.to_json},"entries":[{"path":"post.md"}],"entries":[]}))
  end

  it "rejects duplicate source records instead of losing an output" do
    entries = [{path: "a", output_path: "public/old"}, {path: "a", output_path: "public/new"}]
    reject_snapshot({metadata: recovery_metadata, entries: entries}.to_json)
  end

  it "rejects records missing their source" do
    reject_snapshot({metadata: recovery_metadata, entries: [{output_path: "public/lost.html"}]}.to_json)
  end

  it "rejects invalid filesystem strings in sources and outputs" do
    ["path", "output_path", "output_paths", "derived_paths"].each do |key|
      bad = "public/x\0y"
      value = key.ends_with?("s") ? [bad].to_json : bad.to_json
      prefix = key == "path" ? "" : %("path":"post",)
      reject_snapshot(%({"metadata":#{recovery_metadata.to_json},"entries":[{#{prefix}"#{key}":#{value}}]}))
    end
  end

  it "rejects invalid output directories and generated file names" do
    bad = "public/x\0y"
    {recovery_metadata.merge(output_dir: bad), recovery_metadata.merge(output_target: bad),
     recovery_metadata.merge(generated_outputs: [bad]), recovery_metadata.merge(static_content_overlaps: [bad])}.each do |meta|
      reject_snapshot({metadata: meta, entries: [] of String}.to_json)
    end
  end

  it "rejects invalid source and output byte counts" do
    { {path: "a", size: -2}, {path: "a", output_sizes: [-2]} }.each do |entry|
      reject_snapshot({metadata: recovery_metadata, entries: [entry]}.to_json)
    end
  end

  it "rejects incomplete size tables but allows legacy entries without sizes" do
    entry = {path: "a", output_path: "public/a", output_paths: ["public/a.json"]}
    reject_snapshot({metadata: recovery_metadata, entries: [entry.merge(output_sizes: [10])]}.to_json)
    Dir.mktmpdir do |dir|
      file = File.join(dir, "cache.json")
      File.write(file, {metadata: recovery_metadata, entries: [entry]}.to_json)
      RecoveryCache.new(cache_path: file).stats[:total].should eq(1)
    end
  end

  it "rejects secondary outputs from another tree" do
    { {path: "a", output_paths: ["other/post.json"]}, {path: "a", derived_paths: ["other/alias.html"]} }.each do |entry|
      reject_snapshot({metadata: recovery_metadata, entries: [entry]}.to_json)
    end
  end

  it "checks normalized paths for output ownership" do
    entry = {path: "a", output_path: "public/../other/post.html"}
    reject_snapshot({metadata: recovery_metadata, entries: [entry]}.to_json)
  end

  it "does not accept concatenated cache documents" do
    reject_snapshot({metadata: recovery_metadata, entries: [] of String}.to_json + "{}")
  end

  it "reports an interrupted zero-byte snapshot as corrupt" do
    reject_snapshot("")
  end

  it "rechecks a relocated primary and a changed set of sibling formats even at matching sizes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        {"post.md", "a.html", "b.html", "a.json", "a.txt"}.each { |path| File.write(path, "data") }
        cache = RecoveryCache.new
        cache.set_global_checksums("tpl", "cfg")
        cache.update("post.md", "a.html", output_paths: ["a.json"])
        cache.save
        reused = RecoveryCache.new
        reused.changed?("post.md", "a.html", extra_outputs: ["a.json"]).should be_false
        reused.changed?("post.md", "b.html", extra_outputs: ["a.json"]).should be_true
        reused.changed?("post.md", "a.html", extra_outputs: ["a.txt"]).should be_true
        reused.changed?("post.md", "a.html").should be_true
      end
    end
  end

  it "keeps the output target when dropping old renderer fingerprints" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        path = "cache.json"
        metadata = recovery_metadata.merge(generator_version: "old", output_target: "old-target", generated_outputs: ["feed.xml"])
        File.write(path, {metadata: metadata, entries: [] of String}.to_json)
        cache = RecoveryCache.new(cache_path: path)
        cache.tracks_output_dir?("public").should be_false
        cache.set_global_checksums("tpl", "cfg", output_dir: "public")
        cache.previous_generated_outputs.should be_empty
      end
    end
  end
end
