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
end
