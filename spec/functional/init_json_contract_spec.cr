require "../spec_helper"

# `hwaro init --json` used to print the human receipt (banner, create/exist
# tree, "created: N files") on stdout and emit no JSON at all, while its
# error path already emitted a machine payload. A scripted caller therefore
# got an unparseable stream on success. `run` writes straight to STDOUT and
# `--json` has to take effect before option parsing, so these drive the real
# binary rather than the command object.
private HWARO_BIN = hwaro_binary

Spec.before_suite do
  unless File.exists?(HWARO_BIN) && File::Info.executable?(HWARO_BIN)
    raise "Binary #{HWARO_BIN} is missing or not executable. Run `shards build` first."
  end
end

private def init_run(dir : String, args : Array(String))
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(HWARO_BIN, args, chdir: dir, output: stdout, error: stderr)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

describe "hwaro init --json" do
  it "emits a single parseable result document and no human output" do
    Dir.mktmpdir do |dir|
      code, doc, _ = init_run(dir, ["init", ".", "--json"])

      code.should eq(Hwaro::Errors::EXIT_SUCCESS)
      doc.should_not contain("hwaro: init")
      doc.should_not contain("created:")

      payload = JSON.parse(doc)
      payload["status"].as_s.should eq("ok")
      payload["path"].as_s.should eq(".")
      payload["scaffold"].as_s.should eq("simple")
      payload["files_created"].as_i.should be > 0
    end
  end

  it "reports the requested scaffold" do
    Dir.mktmpdir do |dir|
      _, doc, _ = init_run(dir, ["init", ".", "-j", "--scaffold", "blog"])
      JSON.parse(doc)["scaffold"].as_s.should eq("blog")
    end
  end

  it "emits only JSON when -j is bundled with -f" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "keep.txt"), "keep")
      code, doc, _ = init_run(dir, ["init", ".", "-fj"])

      code.should eq(Hwaro::Errors::EXIT_SUCCESS)
      JSON.parse(doc)["status"].as_s.should eq("ok")
      File.read(File.join(dir, "keep.txt")).should eq("keep")
    end
  end

  it "emits a JSON usage error when a malformed option precedes bundled -j" do
    Dir.mktmpdir do |dir|
      code, doc, _ = init_run(dir, ["init", "site", "--scaffold", "zzz", "-jf"])

      code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(doc)["error"]["code"].as_s.should eq(Hwaro::Errors::HWARO_E_USAGE)
      Dir.children(dir).should be_empty
    end
  end

  it "treats a bundle after -- as a path" do
    Dir.mktmpdir do |dir|
      code, output, _ = init_run(dir, ["init", "--", "-fj"])

      code.should eq(Hwaro::Errors::EXIT_SUCCESS)
      output.should contain("scaffold")
      File.file?(File.join(dir, "-fj", "config.toml")).should be_true
    end
  end

  it "reports the resolved project path if cleaning removes the requested path" do
    Dir.mktmpdir do |dir|
      site = File.join(dir, "site")
      child = File.join(site, "child")
      Dir.mkdir_p(child)
      code, doc, _ = init_run(dir, ["init", File.join(child, ".."), "--clean", "-j"])

      code.should eq(Hwaro::Errors::EXIT_SUCCESS)
      JSON.parse(doc)["path"].as_s.should eq(File.realpath(site))
      File.file?(File.join(site, "config.toml")).should be_true
    end
  end

  it "rejects a language list with no codes before writing files" do
    Dir.mktmpdir do |dir|
      ["", " , , "].each do |langs|
        code, doc, _ = init_run(dir, ["init", "site", "--include-multilingual=#{langs}", "--json"])

        code.should eq(Hwaro::Errors::EXIT_USAGE)
        JSON.parse(doc)["error"]["message"].as_s.should contain("at least one language code")
        Dir.children(dir).should be_empty
      end
    end
  end

  {% unless flag?(:windows) %}
    it "emits UTF-8 JSON for invalid byte sequences in text options" do
      Dir.mktmpdir do |dir|
        %w[--scaffold --agents --include-multilingual].each do |flag|
          code, doc, _ = init_run(dir, ["init", "site", flag, "\xE9", "--json"])

          code.should eq(Hwaro::Errors::EXIT_USAGE)
          doc.valid_encoding?.should be_true
          JSON.parse(doc)["error"]["message"].as_s.should contain("#{flag} value is not valid UTF-8")
          Dir.children(dir).should be_empty
        end
      end
    end

    it "encodes non-UTF-8 paths on filesystems that accept or reject them" do
      Dir.mktmpdir do |dir|
        probe = File.join(dir, "probe-\xE9")
        supports_path = begin
          Dir.mkdir(probe)
          Dir.delete(probe)
          true
        rescue ex : File::Error
          raise ex unless ex.os_error.in?(Errno::EILSEQ, Errno::EINVAL)
          false
        end

        path = "site-\xE9"
        code, doc, _ = init_run(dir, ["init", path, "-j"])

        unless supports_path
          code.should eq(Hwaro::Errors::EXIT_IO)
          doc.valid_encoding?.should be_true
          payload = JSON.parse(doc)
          payload["error"]["code"].as_s.should eq("HWARO_E_IO")
          payload["error"]["message"].as_s.should contain("site-\uFFFD")
          Dir.children(dir).should be_empty
          next
        end

        code.should eq(Hwaro::Errors::EXIT_SUCCESS)
        doc.valid_encoding?.should be_true
        JSON.parse(doc)["path"].as_s.should eq("site-\uFFFD")
        File.file?(File.join(dir, path, "config.toml")).should be_true

        code, doc, _ = init_run(dir, ["init", path, "-j"])

        code.should eq(Hwaro::Errors::EXIT_USAGE)
        doc.valid_encoding?.should be_true
        JSON.parse(doc)["error"]["message"].as_s.should contain("site-\uFFFD")
      end
    end
  {% end %}

  it "keeps the scaffold-list hint off stdout when --scaffold is unknown" do
    Dir.mktmpdir do |dir|
      # The invalid-scaffold path logs "Available scaffolds:" before raising;
      # with JSON mode enabled only after parsing, that human list shared
      # stdout with the JSON error payload.
      code, doc, _ = init_run(dir, ["init", ".", "--scaffold", "zzz", "--json"])

      code.should eq(Hwaro::Errors::EXIT_USAGE)
      doc.should_not contain("Available scaffolds:")
      JSON.parse(doc)["status"].as_s.should eq("error")
    end
  end

  it "reports malformed remote scaffold URLs as JSON usage errors" do
    Dir.mktmpdir do |dir|
      ["not-a-port", "999999999999"].each do |port|
        url = "https://github.com:#{port}/owner/repo"
        code, doc, _ = init_run(dir, ["init", "site", "--scaffold", url, "--json"])

        code.should eq(Hwaro::Errors::EXIT_USAGE)
        payload = JSON.parse(doc)
        payload["status"].as_s.should eq("error")
        payload["error"]["code"].as_s.should eq(Hwaro::Errors::HWARO_E_USAGE)
        Dir.children(dir).should be_empty
      end
    end
  end

  it "still lists scaffolds as JSON with --list-scaffolds" do
    Dir.mktmpdir do |dir|
      _, doc, _ = init_run(dir, ["init", "--list-scaffolds", "--json"])
      names = JSON.parse(doc).as_a.map(&.["name"].as_s)
      names.should contain("simple")
      names.should contain("book")
    end
  end
end
