require "../spec_helper"

private def with_report_site(&)
  Dir.mktmpdir do |dir|
    Dir.cd(dir) do
      %w[content templates static].each { |path| Dir.mkdir(path) }
      File.write("config.toml", %(title = "Reports"\nbase_url = "https://example.org/docs"\n))
      File.write("templates/page.html", "{{ content }}")
      File.write("templates/section.html", "{{ content }}")
      yield
    end
  end
end

private def run_report(args : Array(String), exit_code = 0) : String
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(hwaro_binary, args, output: stdout, error: stderr)
  status.exit_code.should eq(exit_code), stderr.to_s
  stdout.to_s
end

describe "diagnostic reports" do
  it "ignores example markup inside text controls on both sides of a heading comparison" do
    with_report_site do
      %w[old public].each { |path| Dir.mkdir(path) }
      File.write("old/index.html", %(<textarea><h2 id="fake">Text</h2></textarea><h2 id="real">Text</h2>))
      File.write("public/index.html", %(<textarea><span id="real"></span></textarea>))
      args = %w[tool check-links --internal-only --compare-headings old --fail-on-removed-headings]
      report = JSON.parse(run_report(args + ["--json"], 1))
      report["removed_headings"].as_a.map(&.["id"].as_s).should eq(["real"])
      run_report(args, 1).should_not contain("all healthy")
    end
  end

  it "keeps non-rendering pages and suppressed URL owners out of rebuild reasons" do
    with_report_site do
      File.write("content/a.md", "+++\npath = \"/same/\"\n+++\nA")
      File.write("content/b.md", "+++\npath = \"/same/\"\n+++\nB")
      File.write("content/hidden.md", "+++\nrender = false\n+++\nHidden")
      args = %w[build --cache --explain-cache --json]
      cold = JSON.parse(run_report(args))
      cold["pages_generated"].as_i.should eq(1)
      cold["cache_explanation"]["pages"].as_a.map(&.["path"].as_s).should eq(["a.md"])
      warm = JSON.parse(run_report(args))
      warm["pages_generated"].as_i.should eq(0)
      warm["cache_explanation"]["pages"].as_a.should be_empty
      warm["cache_explanation"]["counts"].as_h.should be_empty
    end
  end

  it "recognizes published URL spellings and excludes links outside the configured site" do
    with_report_site do
      %w[한글 guide local outside].each { |name| File.write("content/#{name}.md", name) }
      File.write("content/_index.md", <<-MD)
        [Korean](/docs/%ED%95%9C%EA%B8%80/#start)
        [Index](guide/index.html?x=1)
        [Absolute](https://example.org/docs/local/)
        [Same](//example.org/docs/local/#a)
        [Other host](https://example.org.evil.test/docs/outside/)
        [Other port](https://example.org:8443/docs/outside/)
        [Other site](https://example.org/outside/)
        MD
      graph = JSON.parse(run_report(%w[tool graph --json]))
      graph["edges"].as_a.map(&.["to"].as_s).should eq(%w[/docs/guide/ /docs/local/ /docs/한글/])
      graph["without_incoming"].as_a.map(&.as_s).should eq(%w[/docs/ /docs/outside/])
    end
  end

  it "honors the deployment boundary and the build's prefix disambiguation" do
    with_report_site do
      Dir.mkdir("content/docs")
      File.write("content/docs/nested.md", "Nested")
      File.write("content/outside.md", "Outside")
      File.write("content/start.md", "[External](../../outside/) [Nested](/docs/nested/)")
      graph = JSON.parse(run_report(%w[tool graph --json]))
      graph["edges"].as_a.map(&.["to"].as_s).should eq(["/docs/docs/nested/"])
    end
  end

  it "counts unchanged HTML and checks same-size edits even with matching timestamps" do
    with_report_site do
      %w[old public].each do |dir|
        Dir.mkdir(dir)
        File.write("#{dir}/same.html", %(<h2 id="same">Unchanged</h2>))
        File.write("#{dir}/empty.html", "")
        id = dir == "old" ? "before" : "after1"
        File.write("#{dir}/edit.html", %(<h2 id="#{id}">Title</h2>))
        File.touch("#{dir}/edit.html", Time.unix(1_700_000_000))
      end
      report = JSON.parse(run_report(%w[tool check-links --internal-only --compare-headings old --json]))
      report["compared_files"].as_i.should eq(3)
      report["removed_headings"].as_a.map(&.["id"].as_s).should eq(["before"])
    end
  end

  it "lists only unreferenced URLs in the selected language" do
    with_report_site do
      File.open("config.toml", "a") { |io| io.puts "[languages.ko]\nname = \"Korean\"" }
      File.write("content/a.md", "[B](@/b.md) [Self](@/a.md)")
      File.write("content/b.md", "B")
      File.write("content/c.md", "C")
      File.write("content/c.ko.md", "번역")
      args = %w[tool graph --orphans-only]
      full = JSON.parse(run_report(%w[tool graph --json]))
      compact = JSON.parse(run_report(args + ["--json"]))
      compact.as_h.keys.should eq(["without_incoming"])
      compact["without_incoming"].should eq(full["without_incoming"])
      run_report(args).lines.should eq(%w[/docs/a/ /docs/c/ /docs/ko/c/])
      run_report(args + %w[--language ko]).lines.should eq(["/docs/ko/c/"])
      File.write("content/b.md", "[A](@/a.md) [C](@/c.md)")
      run_report(args + %w[--language en]).should be_empty
    end
  end

  it "attributes template edits to their rendered dependents after a normal cached build" do
    with_report_site do
      File.write("content/a.md", "A")
      File.write("content/b.md", "+++\ntemplate = \"other\"\n+++\nB")
      File.write("templates/page.html", %({% include "layout.html" %}))
      File.write("templates/layout.html", %({% include "title.html" %}))
      File.write("templates/title.html", "Title")
      File.write("templates/other.html", "Other")
      run_report(%w[build --cache --json])
      File.write("templates/title.html", "New")
      File.write("templates/other.html", "Changed")
      args = %w[build --cache --explain-cache]
      report = JSON.parse(run_report(args + ["--json"]))["cache_explanation"]
      report["pages"].as_a.map { |page| {page["path"].as_s, page["changed_templates"].as_a.map(&.as_s)} }.should eq([
        {"a.md", ["templates/title.html"]}, {"b.md", ["templates/other.html"]},
      ])
      File.write("templates/title.html", "Another title")
      run_report(args).should contain("templates/title.html")
      JSON.parse(run_report(args + ["--json"]))["cache_explanation"]["pages"].as_a.should be_empty
    end
  end

  it "reports global changes once and tolerates caches without a template snapshot" do
    with_report_site do
      File.open("config.toml", "a") { |io| io.puts "[build]\ntemplate_deps = false" }
      File.write("content/a.md", "A")
      File.write("templates/unused.html", "old")
      args = %w[build --cache --explain-cache --json]
      run_report(args)
      File.delete("templates/unused.html")
      File.write("templates/page.html", "Changed")
      report = JSON.parse(run_report(args))["cache_explanation"]
      report["global_reason"].as_s.should eq("templates_changed")
      report["changed_templates"].as_a.map(&.as_s).should eq(%w[templates/page.html templates/unused.html])
      report["pages"][0]["changed_templates"]?.should be_nil

      cache = JSON.parse(File.read(".hwaro_cache.json"))
      cache["metadata"].as_h.delete("template_sources")
      File.write(".hwaro_cache.json", cache.to_json)
      JSON.parse(run_report(args))["cache_hits"].as_i.should eq(1)
      File.write("templates/page.html", "Updated")
      updated = JSON.parse(run_report(args))["cache_explanation"]
      updated["changed_templates"].as_a.map(&.as_s).should eq(["templates/page.html"])
    end
  end

  it "discards previous pairs and review markers when a doctor collector is reused" do
    with_report_site do
      File.open("config.toml", "a") { |io| io.puts "[languages.ko]\nname = \"Korean\"" }
      File.write("content/a.md", "Original")
      File.write("content/a.ko.md", "+++\n[extra]\nreviewed_source = \"v1:#{"0" * 64}\"\n+++\n번역")
      review = Hwaro::Services::TranslationReview.new
      doctor = Hwaro::Services::Doctor.new
      doctor.run(translation_review: review)
      review.by_language["ko"].map(&.status).should eq(["changed"])
      File.write("content/a.ko.md", "번역")
      doctor.run(translation_review: review)
      review.by_language["ko"].map(&.status).should eq(["unknown"])
      File.delete("content/a.md")
      doctor.run(translation_review: review)
      review.by_language.should be_empty
    end
  end
end
