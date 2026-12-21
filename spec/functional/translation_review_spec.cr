require "../spec_helper"

private def translation_report(dir : String, args = %w[--translation-review]) : JSON::Any
  output = IO::Memory.new
  status = Process.run(hwaro_binary, %w[doctor --json] + args, chdir: dir, output: output, error: IO::Memory.new)
  report = JSON.parse(output.to_s)
  status.exit_code.should eq(report["exit_code"].as_i)
  report
end

private def review_site(&)
  Dir.mktmpdir do |dir|
    %w[content templates static].each { |name| Dir.mkdir(File.join(dir, name)) }
    File.write(File.join(dir, "templates/page.html"), "{{ content }}")
    File.write(File.join(dir, "templates/section.html"), "{{ section.title }}")
    File.write(File.join(dir, "config.toml"), <<-TOML)
      title = "Documentation"
      base_url = "https://example.org"
      default_language = "en"
      [languages.ko]
      name = "Korean"
      TOML
    yield dir, File.join(dir, "content")
  end
end

describe "hwaro doctor --translation-review" do
  it "tracks the reviewed source text for a keyed translation without Git" do
    review_site do |dir, content|
      original = File.join(content, "guide.md")
      translated = File.join(content, "start.ko.md")
      source = "+++\ntitle = \"Title\"\ndescription = \"Summary\"\ntranslation_key = \"guide\"\n+++\nBody\n"
      header = "+++\ntitle = \"제목\"\ntranslation_key = \"guide\"\n"
      File.write(original, source)
      File.write(translated, "#{header}+++\n본문")
      normal = translation_report(dir, [] of String)
      normal["schema_version"].as_i.should eq(1)
      normal["translation_review"]?.should be_nil
      first = translation_report(dir)
      first["schema_version"].as_i.should eq(3)
      first["issues"].should eq(normal["issues"])
      pair = first["translation_review"]["ko"][0]
      pair["source"].as_s.should eq(File.join("content", "guide.md"))
      pair["translation"].as_s.should eq(File.join("content", "start.ko.md"))
      pair["status"].as_s.should eq("unknown")
      pair["reason"].as_s.should eq("unreviewed")
      fp = pair["fingerprint"].as_s
      fp.should match(/\Av1:[0-9a-f]{64}\z/)
      File.write(translated, "#{header}[extra]\nreviewed_source = \"#{fp}\"\n+++\n새 본문")
      File.write(original, source.sub("title =", "weight = 3\ntitle =").gsub("\n", "\r\n"))
      translation_report(dir)["translation_review"]["ko"][0]["status"].as_s.should eq("current")

      %w[Title Summary Body].each do |field|
        File.write(original, source.sub(field, "Updated"))
        report = translation_report(dir)
        report["exit_code"].should eq(normal["exit_code"])
        row = report["translation_review"]["ko"][0]
        row["status"].as_s.should eq("changed")
        row["fingerprint"].as_s.should_not eq(fp)
      end
      stdout = IO::Memory.new
      Process.run(hwaro_binary, %w[doctor --translation-review], chdir: dir, output: stdout, error: IO::Memory.new)
      stdout.to_s.should contain("[changed]")
      stdout.to_s.should contain("guide.md")
      stdout.to_s.should contain("start.ko.md")
      reviewed = translation_report(dir)["translation_review"]["ko"][0]["fingerprint"].as_s
      File.write(translated, File.read(translated).sub(fp, reviewed))
      translation_report(dir, %w[--translation-review --fix --dry-run])["translation_review"]["ko"][0]["status"].as_s.should eq("current")
    end
  end

  it "distinguishes missing, malformed and unsupported markers without changing the status contract" do
    review_site do |dir, content|
      markers = {
        "missing" => {nil, "unreviewed"},
        "broken"  => {"\"v1:short\"", "invalid_marker"},
        "empty"   => {"\"\"", "invalid_marker"},
        "boolean" => {"false", "invalid_marker"},
        "future"  => {"\"v2:opaque\"", "unsupported_version"},
        "changed" => {"\"v1:#{"0" * 64}\"", nil},
      }
      markers.each do |name, (marker, _)|
        File.write(File.join(content, "#{name}.md"), "Source")
        header = marker ? "+++\n[extra]\nreviewed_source = #{marker}\n+++\n" : ""
        File.write(File.join(content, "#{name}.ko.md"), "#{header}번역")
      end
      report = translation_report(dir)
      report["schema_version"].as_i.should eq(3)
      rows = report["translation_review"]["ko"].as_a
      rows.size.should eq(markers.size)
      rows.each do |row|
        name = File.basename(row["translation"].as_s, ".ko.md")
        reason = markers[name][1]
        row["status"].as_s.should eq(reason ? "unknown" : "changed")
        row["reason"]?.try(&.as_s).should eq(reason)
      end
      stdout = IO::Memory.new
      Process.run(hwaro_binary, %w[doctor --translation-review], chdir: dir, output: stdout, error: IO::Memory.new)
      %w[unreviewed invalid_marker unsupported_version].each { |reason| stdout.to_s.should contain(reason) }
      stdout.to_s.should_not contain("v2:opaque")
    end
  end

  it "keeps missing and unpublished pages out of the report and treats invalid markers as unknown" do
    review_site do |dir, content|
      File.write(File.join(content, "a.markdown"), "Source")
      File.write(File.join(content, "a.ko.md"), "---\nextra:\n  reviewed_source: old\n---\n번역")
      File.write(File.join(content, "orphan.ko.md"), "No original")
      File.write(File.join(content, "missing.md"), "No translation")
      File.write(File.join(content, "missing.ko.md"), "+++\ndraft = true\n+++\nDraft")
      report = translation_report(dir)
      rows = report["translation_review"]["ko"].as_a
      rows.size.should eq(1)
      rows.first["status"].as_s.should eq("unknown")
      rows.first["reason"].as_s.should eq("invalid_marker")
      rows.first["source"].as_s.should end_with("a.markdown")
      ids = report["issues"].as_a.map(&.["id"].as_s)
      ids.should contain("translation-missing")
      ids.should contain("translation-orphan")
    end
  end
end
