require "../spec_helper"

private def cache_report(dir : String, *flags : String) : JSON::Any
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(hwaro_binary, %w[build --json] + flags.to_a, chdir: dir, output: stdout, error: stderr)
  raise "#{stdout} #{stderr}" unless status.success?
  JSON.parse(stdout.to_s)
end

describe "hwaro build --explain-cache" do
  it "reports the first rebuild decision and preserves cache hits across flag changes" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "content"))
      Dir.mkdir(File.join(dir, "templates"))
      config = File.join(dir, "config.toml")
      File.write(config, %(title = "Site"\nbase_url = "https://example.org"\n[build]\ncache = true\n))
      template = File.join(dir, "templates/page.html")
      File.write(template, "{{ content }}")
      %w[b a].each { |name| File.write(File.join(dir, "content/#{name}.md"), "# Example") }

      cold = cache_report(dir, "--explain-cache")["cache_explanation"]
      cold["pages"].as_a.map(&.["path"].as_s).should eq(%w[a.md b.md])
      cold["counts"]["no_entry"].as_i.should eq(2)
      cold["global_reason"].raw.should be_nil
      normal = cache_report(dir, "--cache")
      normal["cache_explanation"]?.should be_nil
      normal["cache_hits"].as_i.should eq(2)
      warm = cache_report(dir, "--explain-cache")
      warm["cache_hits"].as_i.should eq(2)
      warm["cache_explanation"]["pages"].as_a.should be_empty

      file = File.join(dir, "content/a.md")
      File.write(file, "# Example\nNew text")
      changed = cache_report(dir, "--explain-cache")
      changed["cache_hits"].as_i.should eq(1)
      changed["cache_explanation"]["counts"]["source_changed"].as_i.should eq(1)
      output = File.join(dir, "public/a/index.html")
      File.write(output, "")
      cache_report(dir, "--explain-cache")["cache_explanation"]["counts"]["output_size_changed"].as_i.should eq(1)
      File.delete(output)
      cache_report(dir, "--explain-cache")["cache_explanation"]["counts"]["output_missing"].as_i.should eq(1)

      File.write(file, "# Example\nAnother edit")
      File.write(template, "<article>{{ content }}</article>")
      report = cache_report(dir, "--explain-cache")["cache_explanation"]
      report["counts"]["template_changed"].as_i.should eq(2)
      report["counts"].as_h.size.should eq(1)

      File.write(config, File.read(config).sub("Site", "Updated"))
      global = cache_report(dir, "--explain-cache")["cache_explanation"]
      global["global_reason"].as_s.should eq("config_changed")
      global["counts"]["config_changed"].as_i.should eq(2)
      cache_report(dir, "--explain-cache", "--full")["cache_explanation"]["global_reason"].as_s.should eq("full_rebuild")
    end
  end

  it "distinguishes the referring page, listing and new destination after a slug edit" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "content"))
      Dir.mkdir(File.join(dir, "templates"))
      File.write(File.join(dir, "config.toml"), %(base_url = "https://example.org"))
      File.write(File.join(dir, "templates/page.html"), "{{ content }}")
      File.write(File.join(dir, "templates/section.html"), "{{ section.list }}")
      File.write(File.join(dir, "content/_index.md"), "# Home")
      File.write(File.join(dir, "content/a.md"), "[B](@/b.md)")
      target = File.join(dir, "content/b.md")
      File.write(target, "+++\ntitle = \"B\"\n+++\nSample")
      cache_report(dir, "--cache")
      File.write(target, "+++\ntitle = \"B\"\nslug = \"new\"\n+++\nSample")
      report = cache_report(dir, "--cache", "--explain-cache")["cache_explanation"]
      report["pages"].as_a.to_h { |page| {page["path"].as_s, page["reason"].as_s} }.should eq({
        "_index.md" => "page_set_changed",
        "a.md"      => "relations_changed",
        "b.md"      => "output_missing",
      })
    end
  end

  it "rejects a non-cached build before writing output" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), %(base_url = "https://example.org"))
      stdout = IO::Memory.new
      status = Process.run(hwaro_binary, %w[build --json --explain-cache], chdir: dir, output: stdout, error: IO::Memory.new)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(stdout.to_s)["error"]["message"].as_s.should contain("--cache")
      Dir.exists?(File.join(dir, "public")).should be_false
    end
  end
end
