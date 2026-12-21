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
end
