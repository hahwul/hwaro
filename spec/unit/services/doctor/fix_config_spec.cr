require "../../../spec_helper"
require "../../../../src/services/doctor"

private def fix_plugins(config : String, dry_run : Bool = false) : {Hwaro::Services::Doctor::FixSummary, String, String}
  Dir.mktmpdir do |dir|
    path = File.join(dir, "config.toml")
    File.write(path, config)
    doctor = Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: path)
    summary = nil
    log = with_captured_log { summary = doctor.fix_config(dry_run: dry_run) }
    {summary.not_nil!, File.read(path), log}
  end
end

# `[plugins]` was removed in 1.0; every config.toml an older `hwaro init`
# wrote still has it.
describe "Doctor#fix_config and the removed [plugins] section" do
  scaffold = "title = \"S\"\nbase_url = \"https://example.com\"\n\n" \
             "# Plugins\n# Configure content processors and extensions\n\n" \
             "[plugins]\nprocessors = [\"markdown\"]\n\n# next\n[sitemap]\nenabled = true\n"

  it "removes the scaffold default, keeping every other line, and a second run is a no-op" do
    summary, text, _ = fix_plugins(scaffold)
    summary.value_fixes.map(&.field).should eq(["plugins"])
    text.should eq(scaffold.sub("[plugins]\nprocessors = [\"markdown\"]\n", ""))

    again, text2, _ = fix_plugins(text)
    again.empty?.should be_true
    text2.should eq(text)
  end

  it "keeps CRLF line endings and removes an empty section" do
    crlf = scaffold.gsub("\n", "\r\n")
    _, text, _ = fix_plugins(crlf)
    text.should eq(crlf.sub("[plugins]\r\nprocessors = [\"markdown\"]\r\n", ""))

    _, text, _ = fix_plugins("title = \"S\"\n[plugins] # old\n\n[sitemap]\nenabled = true")
    text.should eq("title = \"S\"\n\n[sitemap]\nenabled = true\n")
  end

  it "previews the removal under --dry-run without writing" do
    summary, text, _ = fix_plugins(scaffold, dry_run: true)
    summary.value_fixes.map(&.field).should eq(["plugins"])
    text.should eq(scaffold)
  end

  it "leaves a section holding anything else, and says so" do
    {"processors = [\"markdown\", \"x\"]", "processors = [\"markdown\"]\nother = 1", "[plugins.sub]\nk = 1"}.each do |body|
      config = "title = \"S\"\n[plugins]\n#{body}\n[sitemap]\nenabled = true\n"
      summary, text, log = fix_plugins(config)
      summary.value_fixes.map(&.field).should_not contain("plugins")
      text.should eq(config)
      log.should contain("--fix leaves it")
    end
  end
end

describe "Doctor#fix_config quoted TOML keys" do
  it "preserves quotes, comments and spacing for top-level and dotted keys" do
    config = %("base_url"  = 'https://example.com/' # site\n'sitemap' . "priority" = 4.5 # cap\n)
    summary, text, _ = fix_plugins(config)
    summary.value_fixes.map(&.field).should eq(["base_url", "sitemap.priority"])
    text.should eq(config.sub("com/", "com").sub("4.5", "1.0"))
    fix_plugins(text).first.empty?.should be_true
  end

  it "clamps a quoted priority only inside the sitemap table" do
    _, text, _ = fix_plugins("[extra]\n'priority' = 8.0\n[sitemap]\n'priority' = -1.5\n")
    text.should eq("[extra]\n'priority' = 8.0\n[sitemap]\n'priority' = 0.0\n")
  end
end

describe "Doctor#fix_config sitemap priority with digit separators" do
  it "clamps the whole value and leaves parseable TOML" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "config.toml")
      File.write(path, "title = \"S\"\nbase_url = \"https://example.com\"\n[sitemap]\npriority = 15_0.0 # x\n")
      Hwaro::Services::Doctor.new(content_dir: File.join(dir, "content"), config_path: path).fix_config
      text = File.read(path)
      text.should contain("priority = 1.0 # x\n")
      TOML.parse(text)["sitemap"].as_h["priority"].as_f.should eq(1.0)
    end
  end
end

describe "Doctor#fix_config quoted table boundaries" do
  it "preserves another table's priority after leaving sitemap" do
    ["\"custom]table\"", "'custom[table'", "\"custom]#table\".settings"].each do |key|
      config = "title = \"S\"\n[sitemap]\nenabled = true\n[#{key}] # custom table\npriority = 5.0\n"
      summary, text, _ = fix_plugins(config)

      summary.value_fixes.should be_empty
      text.should eq(config)
    end
  end

  it "leaves the next table's processors in place when removing the old plugins" do
    plugins = "[plugins]\nprocessors = [\"markdown\"]\n"
    custom = "[\"custom]table\"]\nprocessors = [\"markdown\"]\n"
    summary, text, _ = fix_plugins(plugins + custom)

    summary.value_fixes.map(&.field).should eq(["plugins"])
    text.should eq(custom)
  end

  it "still clamps priority in a quoted sitemap table" do
    summary, text, _ = fix_plugins("[\"sitemap\"]\npriority = 5.0 # sitemap\n")

    summary.value_fixes.map(&.field).should eq(["sitemap.priority"])
    text.should eq("[\"sitemap\"]\npriority = 1.0 # sitemap\n")
  end

  it "distinguishes table headers from bracketed array entries" do
    config = <<-TOML
      [sitemap]
      nested = [
        ["custom]table"]
      ]
      priority = 5.0

      [custom]
      nested = [
        ["sitemap"]
      ]
      priority = 8.0
      TOML
    summary, text, _ = fix_plugins(config)

    summary.value_fixes.map(&.field).should eq(["sitemap.priority"])
    parsed = TOML.parse(text)
    parsed["sitemap"].as_h["priority"].as_f.should eq(1.0)
    parsed["custom"].as_h["priority"].as_f.should eq(8.0)
  end
end
