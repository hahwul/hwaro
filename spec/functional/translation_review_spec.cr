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

describe "hwaro doctor --i18n-keys" do
  it "checks flattened UI keys only when requested and keeps the page review independent" do
    review_site do |dir, content|
      File.open(File.join(dir, "config.toml"), "a") { |io| io << "\n[languages.en]\n" }
      File.write(File.join(content, "a.md"), "Source")
      File.write(File.join(content, "a.ko.md"), "번역")
      Dir.mkdir(File.join(dir, "i18n"))
      File.write(File.join(dir, "i18n/en.toml"), %([nav]\nhome = "Home"\nitems = ["Start", "Guide"]\n))
      File.write(File.join(dir, "i18n/ko.toml"), %([nav]\nhome = ""\nitems = ["시작"]\nother = "기타"\n))
      normal = translation_report(dir)
      normal["issues"].as_a.any? { |issue| issue["category"] == "i18n_keys" }.should be_false

      report = translation_report(dir, %w[--translation-review --i18n-keys --strict])
      report["schema_version"].as_i.should eq(4)
      report["translation_review"].should eq(normal["translation_review"])
      report["exit_code"].as_i.should eq(Hwaro::Errors::EXIT_GENERIC)
      keys = report["issues"].as_a.select { |issue| issue["category"] == "i18n_keys" }
      keys.map(&.["id"].as_s).should eq(%w[i18n-key-missing i18n-key-extra])
      keys.first["file"].as_s.should eq(File.join("i18n", "ko.toml"))
      keys.first["level"].as_s.should eq("warning")
      keys.first["language"].as_s.should eq("ko")
      keys.first["key"].as_s.should eq("nav.items.1")
      keys.first["fallback_language"].as_s.should eq("en")
      keys.last["level"].as_s.should eq("info")
      keys.last["key"].as_s.should eq("nav.other")
      keys.last["fallback_language"]?.should be_nil

      output = IO::Memory.new
      Process.run(hwaro_binary, %w[doctor --i18n-keys], chdir: dir, output: output, error: IO::Memory.new)
      output.to_s.should contain("UI translation keys")
      output.to_s.scan("nav.items.1").size.should eq(1)
      output.to_s.should contain("falls back to 'en'")
      output.to_s.should contain("nav.other")

      File.open(File.join(dir, "config.toml"), "a") { |io| io << %([doctor]\nignore = ["i18n-key-missing"]\n) }
      ignored = translation_report(dir, %w[--i18n-keys --strict --fix --dry-run])
      ignored["exit_code"].as_i.should eq(0)
      ignored["issues"].as_a.any? { |issue| issue["id"] == "i18n-key-missing" }.should be_false
      ignored["issues"].as_a.any? { |issue| issue["id"] == "i18n-key-extra" }.should be_true
    end
  end

  it "reports an invalid dictionary once and fails strict mode even with no required keys" do
    review_site do |dir, _|
      File.open(File.join(dir, "config.toml"), "a") { |io| io << "\n[languages.en]\n" }
      Dir.mkdir(File.join(dir, "i18n"))
      File.write(File.join(dir, "i18n/ko.toml"), "broken = [,,")
      ["", %(home = "Home"\nstart = "Start"\n)].each do |source|
        File.write(File.join(dir, "i18n/en.toml"), source)
        report = translation_report(dir, %w[--i18n-keys --strict])
        report["exit_code"].as_i.should eq(Hwaro::Errors::EXIT_GENERIC)
        findings = report["issues"].as_a.select { |issue| issue["category"] == "i18n_keys" }
        findings.map(&.["id"].as_s).should eq(["i18n-file-unavailable"])
        findings.first["language"].as_s.should eq("ko")
        findings.first["message"].as_s.should contain("Failed to parse")
      end
    end
  end

  it "uses the selected default language and reports an unavailable baseline once" do
    review_site do |dir, _|
      File.write(File.join(dir, "config.preview.toml"), %(default_language = "ko"\n[languages.en]\n))
      Dir.mkdir(File.join(dir, "i18n"))
      File.write(File.join(dir, "i18n/ko.toml"), %(z = "끝"\na = "처음"\n))

      report = translation_report(dir, %w[--i18n-keys --env preview])
      keys = report["issues"].as_a.select { |issue| issue["category"] == "i18n_keys" }
      keys.map(&.["key"].as_s).should eq(%w[a z])
      keys.all? { |issue| issue["language"] == "en" && issue["fallback_language"] == "ko" }.should be_true

      normal = translation_report(dir, %w[--i18n-keys])
      normal["issues"].as_a.select { |issue| issue["category"] == "i18n_keys" }
        .map(&.["id"].as_s).should eq(["i18n-default-unavailable"])
    end
  end
end
