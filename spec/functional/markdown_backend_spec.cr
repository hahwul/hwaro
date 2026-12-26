require "../spec_helper"
require "json"

describe "Markdown backend selection" do
  binary = hwaro_binary

  it "reuses only matching builds and rejects bad selectors before touching output" do
    pending! "bin/hwaro not built" unless File.exists?(binary)
    Dir.mktmpdir do |root|
      Dir.mkdir(File.join(root, "content"))
      Dir.mkdir(File.join(root, "templates"))
      File.write(File.join(root, "config.toml"), %(title = "Trial"\n))
      File.write(File.join(root, "templates/page.html"), "{{ content | safe }}")
      File.write(File.join(root, "content/a.md"), "+++\ntitle = \"A\"\n+++\n# Hello\n\n[A](url)\n")
      page = File.join(root, "public/a/index.html")
      expected = %(<h1 id="hello">Hello</h1>\n<p><a href="url">A</a></p>\n)
      { {nil, 0}, {"markd", 1}, {"native", 0}, {"native", 1}, {"markd", 0} }.each do |engine, hits|
        output = IO::Memory.new
        status = Process.run(binary, ["build", "--cache", "--json"], chdir: root,
          env: {"HWARO_MARKDOWN_ENGINE" => engine}, output: output)
        status.success?.should be_true
        JSON.parse(output.to_s)["cache_hits"].as_i.should eq(hits)
        File.read(page).should eq(expected)
      end
      output = IO::Memory.new
      status = Process.run(binary, ["build", "--json"], chdir: root,
        env: {"HWARO_MARKDOWN_ENGINE" => "unknown"}, output: output)
      status.exit_code.should eq(2)
      JSON.parse(output.to_s)["error"]["code"].as_s.should eq("HWARO_E_USAGE")
      File.read(page).should eq(expected)
    end
  end
end
