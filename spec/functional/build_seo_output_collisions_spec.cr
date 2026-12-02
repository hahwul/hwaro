require "../spec_helper"
require "json"

describe "hwaro build: SEO output paths" do
  binary = hwaro_binary

  {"--no-parallel", "--cache"}.each do |mode|
    it "fails before writing conflicting sitemap and robots files with #{mode}" do
      pending!("bin/hwaro not built") unless File.file?(binary)

      Dir.mktmpdir do |site|
        FileUtils.mkdir_p(File.join(site, "content"))
        FileUtils.mkdir_p(File.join(site, "templates"))
        File.write(File.join(site, "config.toml"), <<-TOML)
          title = "SEO paths"
          base_url = "https://example.org"
          [sitemap]
          enabled = true
          filename = "reports/shared.txt"
          [robots]
          filename = "shared.txt"
          TOML

        stdout = IO::Memory.new
        status = Process.run(binary, ["build", "--json", mode], chdir: site, output: stdout, error: Process::Redirect::Close)
        status.success?.should be_false
        error = JSON.parse(stdout.to_s)["error"]
        error["code"].as_s.should eq("HWARO_E_CONFIG")
        error["message"].as_s.should contain("shared.txt")
        error["message"].as_s.should contain("[sitemap] filename")
        error["message"].as_s.should contain("[robots] filename")
        File.exists?(File.join(site, "public/shared.txt")).should be_false
      end
    end
  end

  it "reports the main feed and full LLMs document claiming the same file" do
    pending!("bin/hwaro not built") unless File.file?(binary)

    Dir.mktmpdir do |site|
      FileUtils.mkdir_p(File.join(site, "content"))
      FileUtils.mkdir_p(File.join(site, "templates"))
      File.write(File.join(site, "config.toml"), <<-TOML)
        title = "SEO paths"
        base_url = "https://example.org"
        [feeds]
        enabled = true
        [llms]
        enabled = true
        full_enabled = true
        full_filename = "rss.xml"
        TOML

      stdout = IO::Memory.new
      status = Process.run(binary, ["build", "--json"], chdir: site, output: stdout, error: Process::Redirect::Close)
      status.success?.should be_false
      message = JSON.parse(stdout.to_s)["error"]["message"].as_s
      message.should contain("rss.xml")
      message.should contain("[feeds]")
      message.should contain("[llms] full_filename")
      File.exists?(File.join(site, "public/rss.xml")).should be_false
    end
  end
end
