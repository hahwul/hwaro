require "../spec_helper"
require "json"

describe "Markdown cache migration" do
  binary = hwaro_binary

  it "invalidates rendered pages once when upgrading the Markdown engine" do
    pending! "bin/hwaro not built" unless File.exists?(binary)
    Dir.mktmpdir do |root|
      Dir.mkdir(File.join(root, "content"))
      Dir.mkdir(File.join(root, "templates"))
      File.write(File.join(root, "config.toml"), %(title = "Test"\n))
      File.write(File.join(root, "templates/page.html"), "{{ content | safe }}")
      File.write(File.join(root, "content/a.md"), "+++\ntitle = \"A\"\n+++\n# Hello\n\n> \u3000Read\n<br>\n[ẞ]\n\n[SS]: < /url >\n")
      page = File.join(root, "public/a/index.html")
      expected = %(<h1 id="hello">Hello</h1>\n<blockquote>\n<p>\u3000Read\n<br>\n<a href="%20/url%20">ẞ</a></p>\n</blockquote>\n)
      cache_path = File.join(root, ".hwaro_cache.json")
      [0, 1, 0, 1].each_with_index do |hits, index|
        if index == 2
          cache = File.read(cache_path)
          previous = cache.gsub("-markdown:13-", "-markdown:12-")
          previous.should_not eq(cache)
          File.write(cache_path, previous)
          File.write(page, "x" * expected.bytesize)
        end
        output = IO::Memory.new
        status = Process.run(binary, ["build", "--cache", "--json"], chdir: root, output: output)
        status.success?.should be_true
        JSON.parse(output.to_s)["cache_hits"].as_i.should eq(hits)
        File.read(page).should eq(expected)
      end
    end
  end
end
