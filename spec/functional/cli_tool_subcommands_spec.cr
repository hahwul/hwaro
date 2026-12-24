require "../spec_helper"

# =============================================================================
# Functional CLI integration tests for `hwaro tool` subcommands that were
# previously uncovered by `cli_commands_spec.cr` (which already covers
# tool list, tool convert, and the top-level doctor).
#
# Each test spawns the built binary at bin/hwaro and asserts on exit status
# plus filesystem side effects. CI builds the binary via `shards build`
# before running specs.
#
# Note on streams: Hwaro::Logger.info / .success write to Logger.io (STDOUT
# by default). Hwaro::Logger.warn / .error write to Logger.err_io (STDERR
# by default). Tests assert on the captured stream that matches the
# originating log method.
# =============================================================================

private HWARO_BIN = hwaro_binary

# Pre-flight check: surface a clear error if the binary is missing rather
# than letting every test fail with an inscrutable Process.run error.
Spec.before_suite do
  unless File.exists?(HWARO_BIN) && File::Info.executable?(HWARO_BIN)
    raise "Binary #{HWARO_BIN} is missing or not executable. Run `shards build` first."
  end
end

private def with_initialized_project(&)
  temp_dir = File.tempname("hwaro_test")
  Dir.mkdir(temp_dir)
  project_dir = File.join(temp_dir, "test_site")
  Dir.mkdir(project_dir)
  begin
    init_status = Process.run(HWARO_BIN, ["init", project_dir],
      output: IO::Memory.new, error: IO::Memory.new)
    init_status.success?.should be_true
    yield project_dir
  ensure
    FileUtils.rm_rf(temp_dir) if Dir.exists?(temp_dir)
  end
end

# Every test in this file runs the binary inside a temp project directory,
# so chdir is required (not optional). Process.run is invoked uniformly.
private def run_hwaro(args : Array(String), chdir : String)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(HWARO_BIN, args, chdir: chdir, output: output, error: error)
  {status, output.to_s, error.to_s}
end

# Variant for router-level tests that don't require an initialized project.
private def run_hwaro_no_chdir(args : Array(String))
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(HWARO_BIN, args, output: output, error: error)
  {status, output.to_s, error.to_s}
end

describe "hwaro tool (router)" do
  it "exits with HWARO_E_USAGE and prints help on stderr when no subcommand is given" do
    status, output, error = run_hwaro_no_chdir(["tool"])
    status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
    output.should be_empty
    error.should contain("Usage")
    error.should contain("subcommand")
  end

  it "exits with HWARO_E_USAGE on an unknown subcommand" do
    status, output, error = run_hwaro_no_chdir(["tool", "nonexistent-subcommand"])
    status.success?.should be_false
    status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
    # Structured classified error on stderr; help banner must not be
    # dumped to stdout on a typo.
    error.should contain("HWARO_E_USAGE")
    error.should contain("unknown command 'tool nonexistent-subcommand'")
    error.should contain("hwaro tool --help")
    output.should_not contain("Available subcommands")
  end

  it "suggests the closest subcommand for near-miss typos" do
    status, _, error = run_hwaro_no_chdir(["tool", "stts"])
    status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
    error.should contain("Did you mean 'stats'?")
  end

  it "omits the suggestion when no candidate is close" do
    status, _, error = run_hwaro_no_chdir(["tool", "xyzabc"])
    status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
    error.should_not contain("Did you mean")
    error.should contain("hwaro tool --help")
  end

  it "emits a JSON error payload under --json for an unknown subcommand" do
    status, output, _ = run_hwaro_no_chdir(["tool", "nonexistent-subcommand", "--json"])
    status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
    parsed = JSON.parse(output.strip)
    parsed["status"].as_s.should eq("error")
    parsed["error"]["code"].as_s.should eq("HWARO_E_USAGE")
    parsed["error"]["message"].as_s.should contain("unknown command")
  end

  it "prints help and exits 0 when invoked with help" do
    status, output, _ = run_hwaro_no_chdir(["tool", "help"])
    status.success?.should be_true
    output.should contain("Available subcommands")
  end

  it "categorizes visible subcommands under Content / Site headings" do
    status, output, _ = run_hwaro_no_chdir(["tool", "--help"])
    status.success?.should be_true
    output.should contain("Content:")
    output.should contain("Site:")
  end
end

describe "hwaro tool stats" do
  it "prints statistics for an initialized project" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "stats"], chdir: project_dir)
      status.success?.should be_true
    end
  end

  it "emits JSON matching the documented schema under --json" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(["tool", "stats", "--json"], chdir: project_dir)
      status.success?.should be_true
      # Must be a single JSON object parseable by external tools.
      parsed = JSON.parse(output.strip)
      parsed["total"].as_i?.should_not be_nil
      parsed["published"].as_i?.should_not be_nil
      parsed["drafts"].as_i?.should_not be_nil
      parsed["word_count"]["total"].as_i?.should_not be_nil
      parsed["tags"].as_h?.should_not be_nil
    end
  end
end

describe "hwaro tool validate" do
  it "validates content of an initialized project" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "validate"], chdir: project_dir)
      # Default scaffold has no validation errors → exit 0
      status.success?.should be_true
    end
  end

  it "prints findings on stderr under --quiet" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "broken.md"), "+++\ntitle = \"Broken\ndraft = false\n+++\nbody\n")
      status, output, error = run_hwaro(["tool", "validate", "-q"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      output.should be_empty
      error.should contain("broken.md")
    end
  end

  it "emits {findings:[…]} under --json" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(["tool", "validate", "--json"], chdir: project_dir)
      status.success?.should be_true
      parsed = JSON.parse(output.strip)
      parsed["findings"].as_a?.should_not be_nil
    end
  end
end

describe "hwaro tool validate --html" do
  it "checks built HTML and preserves the normal warning policy" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "config.toml"), %(title = "Example"\nbase_url = "https://example.org"\n[build]\noutput_dir = "dist"\n))
      Dir.mkdir(File.join(project_dir, "dist"))
      File.write(File.join(project_dir, "dist", "index.html"), <<-HTML)
        <!doctype html><html><body>
        <main>
          <h1>Welcome</h1><h3>Details</h3>
          <img src="missing.png"><img src="decorative.png" alt="">
          <a href="/named"><img src="icon.png" alt="Named link"></a>
          <a href="/unnamed"><span aria-hidden="true">Icon</span></a>
          <button aria-labelledby="label"></button><span id="label" hidden>Close</span>
          <button><svg><title>Play</title></svg></button>
          <label for="publish">Publish</label><button id="publish"></button>
          <label>Search <button></button></label>
          <input type="submit"><input type="button" value="Open">
          <input type="reset" value="">
          <button><svg aria-hidden="true"><title>Muted</title></svg></button>
        </main><div role="main"></div><main hidden></main>
        </body></html>
        HTML

      status, output, _ = run_hwaro(%w[tool validate --html --json], chdir: project_dir)
      status.success?.should be_true
      findings = JSON.parse(output)["findings"].as_a
      findings.map(&.["rule"].as_s).sort!.should eq(%w[
        html-button-name-missing html-button-name-missing html-heading-level-skipped html-img-alt-missing
        html-lang-missing html-link-name-missing html-main-duplicate
      ])
      findings.all? { |item| item["file"] == "dist/index.html" }.should be_true
      status, output, error = run_hwaro(%w[tool validate --html --strict --quiet], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      output.should be_empty
      error.should contain("html-img-alt-missing")
    end
  end

  it "requires a build tree and skips production redirect stubs" do
    Dir.mktmpdir do |dir|
      status, output, _ = run_hwaro(%w[tool validate --html --json], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      JSON.parse(output)["error"]["code"].as_s.should eq("HWARO_E_CONTENT")

      Dir.mkdir(File.join(dir, "example"))
      File.write(File.join(dir, "example", "index.htm"), "<html lang='ko'><body><h1>문서</h1></body></html>")
      File.write(File.join(dir, "example", "alias.html"), Hwaro::Utils::RedirectHtml.simple_redirect("/index.htm"))
      status, output, _ = run_hwaro(%w[tool validate --html -o example --max-warnings 0 --json], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      findings = JSON.parse(output)["findings"].as_a
      findings.size.should eq(1)
      findings.first["file"].as_s.should eq("example/index.htm")
      findings.first["rule"].as_s.should eq("html-main-missing")

      Hwaro::Utils::DevMarker.write(File.join(dir, "example"))
      status, output, _ = run_hwaro(%w[tool validate --html -o example --json], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      JSON.parse(output)["error"]["message"].as_s.should contain("hwaro serve")
    end
  end
end

describe "hwaro tool unused-assets" do
  it "scans an initialized project without errors" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "unused-assets"], chdir: project_dir)
      status.success?.should be_true
    end
  end

  it "deletes unused files under --delete --force --json and keeps stdout valid JSON" do
    with_initialized_project do |project_dir|
      orphan = File.join(project_dir, "static", "orphan.png")
      File.write(orphan, "x")

      status, output, _ = run_hwaro(["tool", "unused-assets", "--delete", "--force", "--json"], chdir: project_dir)

      status.success?.should be_true
      File.exists?(orphan).should be_false
      # stdout must remain a single parseable JSON document — the
      # `Deleted: …` log lines must not leak onto stdout in JSON mode.
      parsed = JSON.parse(output.strip)
      parsed["unused_files"].as_a.map(&.as_s).should contain("static/orphan.png")
    end
  end

  it "does not delete under --delete --json without --force, and warns on stderr" do
    with_initialized_project do |project_dir|
      orphan = File.join(project_dir, "static", "orphan.png")
      File.write(orphan, "x")

      status, output, error = run_hwaro(["tool", "unused-assets", "--delete", "--json"], chdir: project_dir)

      status.success?.should be_true
      # Destructive action is skipped without --force, but not silently:
      # the file survives, stdout stays parseable, and stderr explains why.
      File.exists?(orphan).should be_true
      JSON.parse(output.strip)
      error.should contain("--force")
    end
  end
end

describe "hwaro tool check-links" do
  it "groups broken menu destinations and reports each affected HTML file in JSON" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), %(base_url = "https://example.org/docs"\n[build]\noutput_dir = "dist"\n))
      Dir.mkdir_p(File.join(dir, "dist/guide"))
      File.write(File.join(dir, "dist/index.html"), <<-HTML)
        <a href="/docs/missing/">Lost</a>
        <a href="guide?query=1#ok">Guide</a>
        <a href="guide/#gone">Removed section</a>
        <a href="https://EXAMPLE.org:443/docs/guide/#a&amp;b">Named anchor</a>
        <a href="//example.org/docs/guide/#%ED%95%9C%EA%B8%80">Translated</a>
        <a href="https://example.org:8443/docs/other">Other port</a>
        <a href="https://example.org/docs-other/">Other deployment</a>
        <a href="https://example.invalid/unreachable">External</a>
        <a href="mailto:author@example.org">Email</a>
        <template><a href="ignored">Template</a></template>
        <script>let s = '<a href="ignored">Script</a>'</script>
        HTML
      File.write(File.join(dir, "dist/guide/index.html"), <<-HTML)
        <a href="../missing/?utm=guide">Lost</a>
        <a href="../file%20name.pdf#page=12">Attachment</a>
        <a href="#ok">Same page</a>
        <a href="#top">Top</a>
        <h1 id="ok">Guide</h1><a name="a&amp;b"></a><h2 id="한글">Section</h2>
        <template><p id="gone">Inactive</p></template>
        HTML
      File.write(File.join(dir, "dist/file name.pdf"), "")
      args = %w[tool check-links --html --internal-only]
      status, output, _ = run_hwaro(args + ["--json"], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      report = JSON.parse(output)
      report["dead_external"].as_a.should be_empty
      report["dead_internal"].as_a.map { |r| {r["link"]["file"].as_s, r["link"]["url"].as_s} }.should eq([
        {"guide/index.html", "/docs/missing/"}, {"index.html", "/docs/missing/"},
      ])
      report["dead_anchors"].as_a.map(&.["link"]["url"].as_s).should eq(["/docs/guide/#gone"])
      _, output, _ = run_hwaro(args, chdir: dir)
      output.lines.count(&.includes?("/docs/missing/")).should eq(1)
      output.should contain("2 files")
      status, output, error = run_hwaro(args + ["--quiet"], chdir: dir)
      status.success?.should be_false
      output.should be_empty
      error.should contain("/docs/missing/")
      status, output, _ = run_hwaro(args + %w[--json --skip-anchors --ignore-url missing/], chdir: dir)
      status.success?.should be_true
      JSON.parse(output)["ignored_count"].as_i.should eq(2)
    end
  end

  it "resolves browser URL spellings and encoded fragment IDs in built HTML" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), %(base_url = "https://bücher.example/docs"\n))
      Dir.mkdir_p(File.join(dir, "public/guide"))
      Dir.mkdir_p(File.join(dir, "public/start"))
      File.write(File.join(dir, "public/start/index.html"), "<p>Start</p>")
      File.write(File.join(dir, "public/guide/index.html"), <<-'HTML')
        <h1 id="%ED%95%9C%EA%B8%80">한글</h1><p id="a%20b">Space</p>
        <p id="intro">Intro</p><p id="a\b">Literal backslash</p>
        <a href="#한글">Korean</a><a href="#a b">Space</a>
        <a href="#in&#10;tro">Line break</a><a href="#a\b">Backslash</a>
        <a href="../st&#9;art/">Tab</a><a href="..\start\">Windows path</a>
        <a href="%2e%2E/start/">Encoded relative path</a>
        <a href="https:child/">Missing relative page</a>
        <a href="https://xn--bcher-kva.example/docs/missing/">Missing page</a>
        <a href="#gone">Missing anchor</a>
        HTML
      File.write(File.join(dir, "public/index.html"), %(<base href="data:text/plain,ignored"><a href="absent/">Lost</a>))
      status, output, _ = run_hwaro(%w[tool check-links --html --json], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      report = JSON.parse(output)
      report["dead_internal"].as_a.map(&.["link"]["url"].as_s).should eq(%w[/docs/guide/child/ /docs/missing/ /docs/absent/])
      report["dead_anchors"].as_a.map(&.["link"]["url"].as_s).should eq(["/docs/guide/index.html#gone"])
    end
  end

  it "matches encoded deployment segments without decoding the file name twice" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), %(base_url = "https://example.org/문서/v1"\n))
      Dir.mkdir(File.join(dir, "public"))
      File.write(File.join(dir, "public/a%20b.pdf"), "")
      File.write(File.join(dir, "public/index.html"), <<-HTML)
        <a href="/%EB%AC%B8%EC%84%9C/v1/missing/">Lost</a>
        <a href="/%EB%AC%B8%EC%84%9C/v1/a%2520b.pdf">Exists</a>
        <a href="/%EB%AC%B8%EC%84%9C%2Fv1/outside">Outside</a>
        HTML
      status, output, _ = run_hwaro(%w[tool check-links --html --json], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      JSON.parse(output)["dead_internal"].as_a.map(&.["link"]["url"].as_s).should eq(["/%EB%AC%B8%EC%84%9C/v1/missing/"])
    end
  end

  it "uses the final files and document base even outside a project" do
    Dir.mktmpdir do |dir|
      Dir.mkdir_p(File.join(dir, "output/pages"))
      File.write(File.join(dir, "output/start.htm"), %(<base href="/pages/"><a href="target.html#here">Go</a>))
      File.write(File.join(dir, "output/pages/target.html"), %(<h1 id="here">Here</h1>))
      args = %w[tool check-links --html -o output --json]
      status, _, _ = run_hwaro(args, chdir: dir)
      status.success?.should be_true
      File.delete(File.join(dir, "output/pages/target.html"))
      status, output, _ = run_hwaro(args, chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      JSON.parse(output)["dead_internal"].as_a.first["link"]["url"].as_s.should eq("/pages/target.html")
    end
  end

  it "requires usable HTML output and rejects incompatible flags" do
    Dir.mktmpdir do |dir|
      args = %w[tool check-links --html --json]
      [%w[--content-dir content], %w[--external-only], ["--output", ""], ["-o", "  "]].each do |flags|
        status, _, _ = run_hwaro(args + flags, chdir: dir)
        status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      end
      status, _, _ = run_hwaro(%w[tool check-links --output dist --json], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      [nil, "image.png", "index.html"].each do |name|
        if name
          Dir.mkdir_p(File.join(dir, "public"))
          File.write(File.join(dir, "public", name), "Test")
          File.write(File.join(dir, "public/.hwaro-dev"), Hwaro::Utils::DevMarker::CONTENT) if name == "index.html"
        end
        status, output, _ = run_hwaro(args, chdir: dir)
        status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
        JSON.parse(output)["error"]["code"].as_s.should eq("HWARO_E_CONTENT")
      end
    end
  end

  it "compares common HTML files even without source links and fails only on request" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "content"))
      File.write(File.join(dir, "config.toml"), %([build]\noutput_dir = "dist"\n))
      %w[previous dist].each { |tree| Dir.mkdir_p(File.join(dir, tree, "ko/v1")) }
      File.write(File.join(dir, "previous/ko/v1/index.html"), <<-HTML)
        <h1 id="한글">Title</h1><h2 id="a&amp;b">A</h2><h3 id=old>B</h3>
        <H4 ID="removed">X</H4><h5 id="removed">Y</h5><h6 id="removed-1">Z</h6>
        <h2 id="%ED%95%9C%EA%B8%80">Encoded</h2><div id="other"></div>
        <!-- <h2 id="comment"> --><script>let s = '<h2 id="script">'</script>
        HTML
      File.write(File.join(dir, "previous/gone.html"), "<h1 id=gone>Gone</h1>")
      File.write(File.join(dir, "dist/ko/v1/index.html"), <<-HTML)
        <h2 id="한글">New title</h2><a name="a&amp;b"></a><span id=old></span>
        <div data-id="removed"></div><template><p id="removed-1"></p></template>
        HTML
      args = %w[tool check-links --internal-only --compare-headings previous]
      status, output, _ = run_hwaro(args + ["--json"], chdir: dir)
      status.success?.should be_true
      report = JSON.parse(output)
      report["compared_files"].as_i.should eq(1)
      report["removed_headings"].as_a.map { |h| {h["file"].as_s, h["id"].as_s} }.should eq([
        {"ko/v1/index.html", "removed"}, {"ko/v1/index.html", "removed-1"},
      ])
      strict = args + ["--fail-on-removed-headings"]
      status, output, _ = run_hwaro(strict + ["--json"], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      JSON.parse(output).should eq(report)
      status, _, error = run_hwaro(strict + ["-q"], chdir: dir)
      status.success?.should be_false
      error.should contain("ko/v1/index.html#removed")
    end
  end

  it "rejects absent build output and conflicting comparison flags" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "content"))
      [%w[--compare-headings missing], %w[--fail-on-removed-headings],
       %w[--compare-headings old --skip-anchors], %w[--compare-headings old --external-only]].each do |flags|
        status, output, _ = run_hwaro(%w[tool check-links --json] + flags, chdir: dir)
        status.success?.should be_false
        JSON.parse(output)["error"]?.should_not be_nil
      end
    end
  end

  it "agrees with validate about links outside code blocks and spans" do
    Dir.mktmpdir do |project_dir|
      Dir.mkdir(File.join(project_dir, "content"))
      File.write(File.join(project_dir, "content", "examples.md"), <<-MARKDOWN)
        +++
        title = "Examples"
        description = "Literal Markdown examples"
        +++

        ```text
        ```example
        [Literal link](@/fenced.md)
        ![](/fenced.png)
        ```

        > ~~~text
        > [Quoted example](@/quoted.md)

        Use `` `sample` [Inline example](@/inline.md) ![](/inline.png) `` and [Real link](@/missing.md)
        MARKDOWN

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      dead_links = JSON.parse(output)["dead_internal"].as_a
      dead_links.map(&.["link"].["url"].as_s).should eq(["@/missing.md"])

      status, output, _ = run_hwaro(["tool", "validate", "--json"], chdir: project_dir)
      status.success?.should be_true
      findings = JSON.parse(output)["findings"].as_a
      findings.map(&.["message"].as_s).should eq(["Possible broken internal link: @/missing.md"])
    end
  end

  it "ignores multiple HTML comments while inspecting links between them" do
    Dir.mktmpdir do |project_dir|
      Dir.mkdir(File.join(project_dir, "content"))
      File.write(File.join(project_dir, "content", "examples.md"), <<-MARKDOWN)
        +++
        title = "Examples"
        description = "HTML comments"
        +++

        Text <!-- first --> <!-- [Example](@/comment.md) ![](/comment.png) --> [Real](@/missing.md).

        Text <!-- ` --> [Outside](@/outside.md) `.

        Text <!--
        Multiline --> <!-- [Another example](@/multiline.md) -->.
        MARKDOWN

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      dead_links = JSON.parse(output)["dead_internal"].as_a
      dead_links.map(&.["link"].["url"].as_s).should eq(["@/missing.md", "@/outside.md"])

      status, output, _ = run_hwaro(["tool", "validate", "--json"], chdir: project_dir)
      status.success?.should be_true
      findings = JSON.parse(output)["findings"].as_a
      findings.map(&.["message"].as_s).should eq([
        "Possible broken internal link: @/missing.md",
        "Possible broken internal link: @/outside.md",
      ])
    end
  end

  it "exits 0 or 1 (no crash) on an initialized project" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "check-links"], chdir: project_dir)
      # check-links exits 0 when no broken links and 1 when some are found.
      # Anything else (e.g. signal-based exit from a crash) is a bug.
      [0, 1].includes?(status.exit_code).should be_true
    end
  end

  it "prints dead links on stderr under --quiet" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "linker.md"), "+++\ntitle = \"Linker\"\n+++\n\n[gone](/no-such-page/)\n")
      status, output, error = run_hwaro(["tool", "check-links", "--internal-only", "-q"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      output.should be_empty
      error.should contain("/no-such-page/")
    end
  end

  it "emits {dead_internal, dead_external} under --json" do
    with_initialized_project do |project_dir|
      _, output, _ = run_hwaro(["tool", "check-links", "--json", "--internal-only"], chdir: project_dir)
      parsed = JSON.parse(output.strip)
      parsed["dead_internal"].as_a?.should_not be_nil
      parsed["dead_external"].as_a?.should_not be_nil
    end
  end
end

describe "hwaro tool platform" do
  it "only emits host redirects for aliases the build publishes" do
    with_initialized_project do |dir|
      File.write(File.join(dir, "content", "moved.md"), <<-MD)
        +++
        title = "Moved"
        aliases = ["/about/", "/old-moved/"]
        +++

        New location
        MD

      status, output, _ = run_hwaro(["tool", "platform", "netlify", "--stdout"], chdir: dir)
      status.success?.should be_true
      redirects = TOML.parse(output)["redirects"].as_a
      redirects.map(&.["from"].as_s).should eq(["/old-moved/"])
      redirects.first["to"].as_s.should eq("/moved/")

      status, output, _ = run_hwaro(["tool", "platform", "vercel", "--stdout"], chdir: dir)
      status.success?.should be_true
      redirects = JSON.parse(output)["redirects"].as_a
      redirects.map(&.["source"].as_s).should eq(["/old-moved/"])
      redirects.first["destination"].as_s.should eq("/moved/")

      status, output, _ = run_hwaro(["tool", "platform", "cloudflare", "--stdout"], chdir: dir)
      status.success?.should be_true
      output.should contain("# /old-moved/ /moved/ 301")
      output.should_not contain("# /about/ /moved/ 301")
    end
  end

  it "generates vercel.json for the vercel platform" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "platform", "vercel", "--force"], chdir: project_dir)
      status.success?.should be_true
      File.exists?(File.join(project_dir, "vercel.json")).should be_true
    end
  end

  it "generates netlify.toml for the netlify platform" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "platform", "netlify", "--force"], chdir: project_dir)
      status.success?.should be_true
      File.exists?(File.join(project_dir, "netlify.toml")).should be_true
    end
  end

  it "exits with the shared usage code on an unknown platform" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "platform", "definitely-not-real"], chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("unsupported platform: definitely-not-real")
    end
  end

  it "exits with the shared usage code when no platform is given" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "platform"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("missing <platform> argument")
    end
  end

  it "prints to stdout and writes no file when --stdout is passed" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(
        ["tool", "platform", "vercel", "--stdout"], chdir: project_dir
      )
      status.success?.should be_true
      output.size.should be > 0
      File.exists?(File.join(project_dir, "vercel.json")).should be_false
    end
  end
end

describe "hwaro tool ci (removed)" do
  it "is an unknown subcommand" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "ci", "github-actions"], chdir: project_dir)
      status.success?.should be_false
      err.should contain("unknown command 'tool ci'")
      File.exists?(File.join(project_dir, ".github/workflows/deploy.yml")).should be_false
    end
  end
end

describe "hwaro tool agents-md" do
  it "prints local-mode AGENTS.md content to stdout by default" do
    with_initialized_project do |project_dir|
      # `init` writes AGENTS.md by default — remove it to verify the no-write
      # path of `tool agents-md` doesn't touch the file.
      agents_md = File.join(project_dir, "AGENTS.md")
      File.delete(agents_md) if File.exists?(agents_md)

      status, output, _ = run_hwaro(["tool", "agents-md"], chdir: project_dir)
      status.success?.should be_true
      output.should contain("AGENTS.md")
      File.exists?(File.join(project_dir, "AGENTS.md")).should be_false
    end
  end

  it "writes AGENTS.md when --write is passed" do
    with_initialized_project do |project_dir|
      agents_md = File.join(project_dir, "AGENTS.md")
      File.delete(agents_md) if File.exists?(agents_md)

      status, _, _ = run_hwaro(
        ["tool", "agents-md", "--write", "--force"], chdir: project_dir
      )
      status.success?.should be_true
      File.exists?(File.join(project_dir, "AGENTS.md")).should be_true
    end
  end

  it "supports --remote mode" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(["tool", "agents-md", "--remote"], chdir: project_dir)
      status.success?.should be_true
      output.size.should be > 0
    end
  end
end

describe "hwaro tool import" do
  it "exits with HWARO_E_USAGE when source-type is missing" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "import"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("<source-type>")
    end
  end

  it "exits with HWARO_E_USAGE when path is missing" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "import", "hugo"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("<path>")
    end
  end

  it "exits with HWARO_E_USAGE on unknown source-type" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "import", "definitely-not-real", "/tmp"], chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("unknown source type")
    end
  end

  it "exits with HWARO_E_USAGE when source directory yields no importable content" do
    with_initialized_project do |project_dir|
      Dir.mktmpdir do |empty|
        FileUtils.mkdir_p(File.join(empty, "content"))
        status, _, err = run_hwaro(
          ["tool", "import", "hugo", empty, "-o", File.join(project_dir, "out")],
          chdir: project_dir
        )
        status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
        err.should contain("HWARO_E_USAGE")
        err.should contain("no importable content")
      end
    end
  end
end

describe "hwaro tool export" do
  {"hugo", "jekyll"}.each do |target|
    it "keeps the #{target} manifest and copies later assets after a copy fails" do
      Dir.mktmpdir do |project_dir|
        source = File.join(project_dir, "content", "notes")
        FileUtils.mkdir_p(File.join(source, "blocked-folder"))
        File.write(File.join(source, "index.md"), "Notes.\n")
        File.write(File.join(source, "blocked.png"), "first asset")
        File.write(File.join(source, "blocked-folder", "nested.png"), "second asset")
        File.write(File.join(source, "later.png"), "third asset")

        target_root = target == "hugo" ? File.join("export", "content") : "export"
        bundle = File.join(target_root, "notes")
        FileUtils.mkdir_p(File.join(project_dir, bundle, "blocked.png"))
        File.write(File.join(project_dir, bundle, "blocked-folder"), "already a file")

        status, output, error = run_hwaro(["tool", "export", target, "--json"], chdir: project_dir)

        status.exit_code.should eq(Hwaro::Errors::EXIT_IO)
        payload = JSON.parse(output)
        payload["success"]?.try(&.as_bool?).should be_false
        payload["exported_count"].as_i.should eq(1)
        payload["error_count"].as_i.should eq(2)
        payload["files"].as_a.map(&.["path"].as_s).should eq([
          File.join(bundle, "index.md"), File.join(bundle, "later.png"),
        ])
        error.should contain("blocked.png")
        error.should contain("nested.png")
        File.read(File.join(project_dir, bundle, "later.png")).should eq("third asset")
      end
    end
  end

  it "exits with HWARO_E_USAGE when target-type is missing" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "export"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("<target-type>")
    end
  end

  it "exits with HWARO_E_USAGE on unknown target-type" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "export", "definitely-not-real"], chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("unknown target type")
    end
  end

  # Regression: `-o .` made every destination collapse back onto the source
  # file the exporter had just read, so the command rewrote the project's own
  # content/ in place (front matter re-serialized, comments dropped, `@/`
  # links flattened) and reported success. `hwaro build -o .` already
  # refused; export must too.
  it "exits with HWARO_E_CONFIG on -o . and leaves content byte-identical" do
    with_initialized_project do |project_dir|
      before = Dir.glob(File.join(project_dir, "content", "**", "*.md")).sort.map { |f| {f, File.read(f)} }
      before.should_not be_empty

      status, _, err = run_hwaro(["tool", "export", "hugo", "-o", "."], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("HWARO_E_CONFIG")

      before.each do |(path, content)|
        File.read(path).should eq(content)
      end
    end
  end
end

describe "hwaro tool convert" do
  it "exits with HWARO_E_USAGE when format is missing" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "convert"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("<format>")
    end
  end

  it "exits with HWARO_E_USAGE on unknown format" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "convert", "to-xml"], chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("unknown format")
    end
  end

  it "exits HWARO_E_IO and emits the standard error envelope for a missing content dir" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(
        ["tool", "convert", "to-yaml", "-c", "does-not-exist", "--json"],
        chdir: project_dir
      )
      # Same code as the human path below: an exit status that depends on the
      # output format hands machine consumers a different answer for the
      # identical failure.
      status.exit_code.should eq(Hwaro::Errors::EXIT_IO)
      parsed = JSON.parse(output.strip)
      parsed["status"].as_s.should eq("error")
      parsed["error"]["code"].as_s.should eq("HWARO_E_IO")
      parsed["error"]["message"].as_s.should contain("not found")
      parsed.as_h.has_key?("success").should be_false
    end
  end

  it "keeps the result payload for per-file --json failures, even when nothing converted" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "bad.md"), "+++\ntitle = \"a\n+++\nhi\n")
      status, output, _ = run_hwaro(["tool", "convert", "to-yaml", "--json"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      parsed = JSON.parse(output.strip)
      parsed["success"].as_bool.should be_false
      parsed["converted_count"].as_i.should be > 0
      parsed["error_count"].as_i.should eq(1)

      Dir.glob(File.join(project_dir, "content", "**", "*.md")).each { |f| File.delete(f) unless f.ends_with?("bad.md") }
      status, output, _ = run_hwaro(["tool", "convert", "to-yaml", "--json"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      parsed = JSON.parse(output.strip)
      parsed["success"].as_bool.should be_false
      parsed["converted_count"].as_i.should eq(0)
      parsed["error_count"].as_i.should eq(1)
    end
  end

  it "exits HWARO_E_IO for a missing content dir without --json" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "convert", "to-yaml", "-c", "does-not-exist"],
        chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_IO)
      err.should contain("HWARO_E_IO")
      err.should contain("not found")
    end
  end
end

describe "hwaro tool list" do
  it "exits with HWARO_E_USAGE when filter is missing" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "list"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
      err.should contain("<filter>")
    end
  end

  it "emits a JSON error payload under --json when filter is missing" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(
        ["tool", "list", "--json"], chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      parsed = JSON.parse(output.strip)
      parsed["error"]["code"].as_s.should eq("HWARO_E_USAGE")
    end
  end
end

describe "hwaro doctor (top-level alias)" do
  # Note: top-level command registration with CommandRegistry is exercised
  # via `cli_commands_spec.cr` (which instantiates Runner). This block
  # focuses on the alias's metadata equivalence with Tool::DoctorCommand.

  it "exposes the same description as Tool::DoctorCommand" do
    Hwaro::CLI::Commands::DoctorCommand::DESCRIPTION.should eq(
      Hwaro::CLI::Commands::Tool::DoctorCommand::DESCRIPTION
    )
  end

  it "exposes the same flags as Tool::DoctorCommand" do
    Hwaro::CLI::Commands::DoctorCommand.metadata.flags.should eq(
      Hwaro::CLI::Commands::Tool::DoctorCommand::FLAGS
    )
  end

  it "exposes the same positional args/choices" do
    Hwaro::CLI::Commands::DoctorCommand.metadata.positional_args.should eq(
      Hwaro::CLI::Commands::Tool::DoctorCommand::POSITIONAL_ARGS
    )
    Hwaro::CLI::Commands::DoctorCommand.metadata.positional_choices.should eq(
      Hwaro::CLI::Commands::Tool::DoctorCommand::POSITIONAL_CHOICES
    )
  end
end

# `check-links` had no idea which routes the BUILD generates, so it could only
# accept `/sitemap.xml` and `/rss.xml` once `public/` existed — reporting a
# site's own links dead in the lint-before-build order CI actually uses.
describe "hwaro tool check-links (generated routes)" do
  it "accepts config-generated routes and paginated section routes before a build" do
    with_initialized_project do |project_dir|
      content_dir = File.join(project_dir, "content")
      posts_dir = File.join(content_dir, "posts")
      # Replace the scaffold's content and config so the assertion depends
      # only on the routes under test.
      FileUtils.rm_rf(content_dir)
      Dir.mkdir_p(posts_dir)
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Site"
        base_url = "https://example.com"

        [sitemap]
        enabled = true

        [feeds]
        enabled = true
        TOML
      File.write(File.join(posts_dir, "_index.md"), "+++\ntitle = \"Posts\"\npaginate_by = 2\n+++\n")
      # Three pages at two per page, so `/posts/page/2/` really is reachable.
      File.write(File.join(posts_dir, "a.md"), "+++\ntitle = \"A\"\n+++\n")
      File.write(File.join(posts_dir, "b.md"), "+++\ntitle = \"B\"\n+++\n")
      File.write(File.join(posts_dir, "routes.md"), <<-MD)
        +++
        title = "Routes"
        +++

        [feed](/rss.xml)
        [map](/sitemap.xml)
        [robots](/robots.txt)
        [next](/posts/page/2/)
        [gone](/nope/)
        MD

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.success?.should be_false
      dead = JSON.parse(output)["dead_internal"].as_a.map(&.["link"].["url"].as_s)
      dead.should eq(["/nope/"])
    end
  end

  it "refuses a feed path whose prefix is not a section, and an out-of-range page" do
    with_initialized_project do |project_dir|
      content_dir = File.join(project_dir, "content")
      blog_dir = File.join(content_dir, "blog")
      FileUtils.rm_rf(content_dir)
      Dir.mkdir_p(blog_dir)
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Site"
        base_url = "https://example.com"

        [feeds]
        enabled = true
        TOML
      # `generate_feeds` is what makes `/blog/rss.xml` a route at all — the
      # case under test is the PREFIX check, so the section opts in.
      File.write(File.join(blog_dir, "_index.md"), "+++\ntitle = \"Blog\"\npaginate_by = 2\ngenerate_feeds = true\n+++\n")
      File.write(File.join(blog_dir, "p1.md"), "+++\ntitle = \"P1\"\n+++\n")
      File.write(File.join(blog_dir, "p2.md"), "+++\ntitle = \"P2\"\n+++\n")
      File.write(File.join(blog_dir, "links.md"), <<-MD)
        +++
        title = "Links"
        +++

        [section feed](/blog/rss.xml)
        [page one](/blog/)
        [nonexistent page-one alias](/blog/page/1/)
        [nowhere feed](/nowhere/rss.xml)
        [too far](/blog/page/99/)
        MD

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.success?.should be_false
      dead = JSON.parse(output)["dead_internal"].as_a.map(&.["link"].["url"].as_s)
      dead.sort!.should eq(["/blog/page/1/", "/blog/page/99/", "/nowhere/rss.xml"])
    end
  end

  # A per-section feed exists only when the section sets
  # `generate_feeds = true`. `feed_route?` accepted `/<section>/rss.xml` for
  # ANY section with an `_index.md`, so the checker waved through a link that
  # 404s on the deployed site — including on `hwaro init --scaffold blog`,
  # whose `[feeds] sections = ["posts"]` only filters the SITE feed's items.
  it "reports a section feed for a section that never opted into feeds" do
    with_initialized_project do |project_dir|
      content_dir = File.join(project_dir, "content")
      posts_dir = File.join(content_dir, "posts")
      FileUtils.rm_rf(content_dir)
      Dir.mkdir_p(posts_dir)
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Site"
        base_url = "https://example.com"

        [feeds]
        enabled = true
        sections = ["posts"]
        TOML
      File.write(File.join(posts_dir, "_index.md"), "+++\ntitle = \"Posts\"\n+++\n")
      File.write(File.join(posts_dir, "links.md"), <<-MD)
        +++
        title = "Links"
        +++

        [site feed](/rss.xml)
        [section feed](/posts/rss.xml)
        MD

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.success?.should be_false
      dead = JSON.parse(output)["dead_internal"].as_a.map(&.["link"].["url"].as_s)
      dead.should eq(["/posts/rss.xml"])
    end
  end

  it "accepts a section feed once the section declares generate_feeds" do
    with_initialized_project do |project_dir|
      content_dir = File.join(project_dir, "content")
      posts_dir = File.join(content_dir, "posts")
      FileUtils.rm_rf(content_dir)
      Dir.mkdir_p(posts_dir)
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Site"
        base_url = "https://example.com"

        [feeds]
        enabled = true
        TOML
      File.write(File.join(posts_dir, "_index.md"), "+++\ntitle = \"Posts\"\ngenerate_feeds = true\n+++\n")
      File.write(File.join(posts_dir, "links.md"), "+++\ntitle = \"Links\"\n+++\n\n[section feed](/posts/rss.xml)\n")

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.success?.should be_true
      JSON.parse(output)["dead_internal"].as_a.should be_empty
    end
  end

  it "still reports /page/N/ under a section that does not paginate" do
    with_initialized_project do |project_dir|
      content_dir = File.join(project_dir, "content")
      posts_dir = File.join(content_dir, "posts")
      FileUtils.rm_rf(content_dir)
      Dir.mkdir_p(posts_dir)
      File.write(File.join(posts_dir, "_index.md"), "+++\ntitle = \"Posts\"\n+++\n")
      File.write(File.join(posts_dir, "routes.md"), "+++\ntitle = \"Routes\"\n+++\n\n[next](/posts/page/2/)\n")

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: project_dir)
      status.success?.should be_false
      dead = JSON.parse(output)["dead_internal"].as_a.map(&.["link"].["url"].as_s)
      dead.should contain("/posts/page/2/")
    end
  end

  it "checks remapped feeds, translated listings and taxonomy pagers against the published routes" do
    with_initialized_project do |dir|
      content = File.join(dir, "content")
      FileUtils.rm_rf(content)
      blog = File.join(content, "blog")
      Dir.mkdir_p(blog)
      File.write(File.join(dir, "config.toml"), <<-TOML)
        title = "Site"
        base_url = "https://example.com/docs"
        default_language = "en"
        [languages.en]
        [languages.ko]
        generate_feed = false
        [feeds]
        enabled = true
        [[taxonomies]]
        name = "tags"
        paginate_by = 1
        TOML
      File.write(File.join(blog, "_index.md"), <<-MD)
        +++
        title = "Blog"
        path = "news"
        paginate = 1
        generate_feeds = true
        +++
        MD
      %w[a b].each do |slug|
        File.write(File.join(blog, "#{slug}.md"), "+++\ntitle = #{slug.inspect}\ntags = [\"present\"]\n+++\n")
      end
      File.write(File.join(blog, "c.ko.md"), "+++\ntitle = \"Korean post\"\n+++\n")
      live = %w[/docs/news/rss.xml /news/page/2/ /tags/present/page/2/]
      missing = %w[/blog/rss.xml /ko/rss.xml /ko/blog/rss.xml /news/page/3/ /tags/absent/ /tags/present/page/99/]
      links = (live + missing).map { |url| "[Route](#{url})" }.join("\n")
      File.write(File.join(content, "links.md"), "+++\ntitle = \"Links\"\n+++\n\n#{links}\n")

      status, output, _ = run_hwaro(["tool", "check-links", "--internal-only", "--json"], chdir: dir)
      status.success?.should be_false
      dead = JSON.parse(output)["dead_internal"].as_a.map(&.["link"].["url"].as_s)
      dead.sort.should eq(missing.sort)
      Dir.exists?(File.join(dir, "public")).should be_false
    end
  end
end

# =============================================================================
# Feature-flag coverage: the 2026-08 tool improvement batch.
# =============================================================================

describe "hwaro tool check-links (--ignore-url / --allow-status)" do
  it "silences a broken link matched by --ignore-url" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "broken.md"),
        "+++\ntitle = \"B\"\n+++\n\n[dead](/definitely-missing/)\n")

      status, _, _ = run_hwaro(["tool", "check-links", "--internal-only"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)

      ignored, _, _ = run_hwaro(
        ["tool", "check-links", "--internal-only", "--ignore-url", "definitely-missing"],
        chdir: project_dir
      )
      ignored.success?.should be_true
    end
  end

  it "supports * wildcards in --ignore-url patterns" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "broken.md"),
        "+++\ntitle = \"B\"\n+++\n\n[dead](/definitely-missing/)\n")

      status, _, _ = run_hwaro(
        ["tool", "check-links", "--internal-only", "--ignore-url", "/definitely*missing/"],
        chdir: project_dir
      )
      status.success?.should be_true
    end
  end

  it "emits skipped_external in the --json payload" do
    with_initialized_project do |project_dir|
      _, output, _ = run_hwaro(["tool", "check-links", "--json", "--internal-only"], chdir: project_dir)
      parsed = JSON.parse(output.strip)
      parsed["skipped_external"].as_a?.should_not be_nil
    end
  end

  it "rejects an invalid --allow-status value with the shared usage code" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "check-links", "--allow-status", "abc"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
    end
  end

  it "rejects an empty --ignore-url pattern with the shared usage code" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "check-links", "--ignore-url", " "], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
    end
  end
end

describe "hwaro tool validate (--strict / --max-warnings)" do
  it "gates warnings behind --strict and --max-warnings" do
    with_initialized_project do |project_dir|
      # Guarantees at least one warning-level finding (missing description).
      File.write(File.join(project_dir, "content", "warny.md"),
        "+++\ntitle = \"W\"\n+++\n\nBody\n")

      status, _, _ = run_hwaro(["tool", "validate"], chdir: project_dir)
      status.success?.should be_true

      strict, _, _ = run_hwaro(["tool", "validate", "--strict"], chdir: project_dir)
      strict.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)

      capped, _, _ = run_hwaro(["tool", "validate", "--max-warnings", "0"], chdir: project_dir)
      capped.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)

      loose, _, _ = run_hwaro(["tool", "validate", "--max-warnings", "999"], chdir: project_dir)
      loose.success?.should be_true
    end
  end

  it "applies --strict to the --json exit code too" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "warny.md"),
        "+++\ntitle = \"W\"\n+++\n\nBody\n")

      status, output, _ = run_hwaro(["tool", "validate", "--strict", "--json"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      JSON.parse(output.strip)["findings"].as_a?.should_not be_nil
    end
  end

  it "rejects a negative --max-warnings with the shared usage code" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "validate", "--max-warnings", "-1"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
    end
  end
end

describe "hwaro tool list (--sort / --reverse / --limit)" do
  it "sorts by path, reverses, and limits the --json output" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(["tool", "list", "all", "--json", "--sort", "path"], chdir: project_dir)
      status.success?.should be_true
      paths = JSON.parse(output.strip).as_a.map(&.["path"].as_s)
      paths.should eq(paths.sort)
      paths.size.should be > 1

      _, reversed_out, _ = run_hwaro(
        ["tool", "list", "all", "--json", "--sort", "path", "--reverse"], chdir: project_dir
      )
      JSON.parse(reversed_out.strip).as_a.map(&.["path"].as_s).should eq(paths.reverse)

      _, limited_out, _ = run_hwaro(
        ["tool", "list", "all", "--json", "--limit", "1"], chdir: project_dir
      )
      JSON.parse(limited_out.strip).as_a.size.should eq(1)
    end
  end

  it "rejects an unknown --sort key with the shared usage code" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "list", "all", "--sort", "size"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
    end
  end

  it "rejects a non-positive --limit with the shared usage code" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(["tool", "list", "all", "--limit", "0"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
    end
  end
end

describe "hwaro tool stats (--top)" do
  it "accepts --top and rejects a non-positive value" do
    with_initialized_project do |project_dir|
      status, _, _ = run_hwaro(["tool", "stats", "--top", "3"], chdir: project_dir)
      status.success?.should be_true

      bad, _, err = run_hwaro(["tool", "stats", "--top", "0"], chdir: project_dir)
      bad.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("HWARO_E_USAGE")
    end
  end
end

describe "hwaro tool unused-assets (--templates-dir)" do
  it "scans a custom templates directory for references" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "static", "special.png"), "x")
      custom = File.join(project_dir, "mytemplates")
      FileUtils.mkdir_p(custom)
      File.write(File.join(custom, "extra.html"), %(<img src="/special.png">))

      _, default_out, _ = run_hwaro(["tool", "unused-assets", "--json"], chdir: project_dir)
      JSON.parse(default_out.strip)["unused_files"].as_a.map(&.as_s)
        .should contain("static/special.png")

      _, custom_out, _ = run_hwaro(
        ["tool", "unused-assets", "--json", "--templates-dir", "mytemplates"], chdir: project_dir
      )
      JSON.parse(custom_out.strip)["unused_files"].as_a.map(&.as_s)
        .should_not contain("static/special.png")
    end
  end
end

describe "tool import and export option terminators" do
  it "accepts a dash-prefixed import path after --" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "-site/_posts"))
      File.write(File.join(dir, "-site/_posts/2024-01-01-hi.md"), "---\ntitle: Hi\n---\n\nBody\n")
      status, output, _ = run_hwaro(%w[tool import --dry-run --json jekyll -- -site], chdir: dir)
      status.success?.should be_true
      JSON.parse(output)["imported_count"].should eq(1)
      Dir.exists?(File.join(dir, "content")).should be_false
    end
  end

  it "accepts an export target after --" do
    with_initialized_project do |dir|
      status, output, _ = run_hwaro(%w[tool export --dry-run --json -- jekyll], chdir: dir)
      status.success?.should be_true
      JSON.parse(output)["exported_count"].as_i.should be > 0
    end
  end

  it "rejects extra arguments after -- before writing any output" do
    with_initialized_project do |dir|
      [%w[tool import --json -o result jekyll .], %w[tool export --json -o result jekyll]].each do |args|
        status, output, _ = run_hwaro(args + %w[-- extra], chdir: dir)
        status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
        JSON.parse(output)["error"]["message"].as_s.should contain("unexpected extra argument")
        Dir.exists?(File.join(dir, "result")).should be_false
      end
    end
  end
end

describe "hwaro tool import (--json / --dry-run)" do
  it "emits a per-file manifest under --json and writes nothing with --dry-run" do
    with_initialized_project do |project_dir|
      Dir.mktmpdir do |src|
        posts = File.join(src, "_posts")
        FileUtils.mkdir_p(posts)
        File.write(File.join(posts, "2024-01-01-hi.md"), "---\ntitle: Hi\n---\n\nBody\n")
        out_dir = File.join(project_dir, "imported")

        status, output, _ = run_hwaro(
          ["tool", "import", "jekyll", src, "-o", "imported", "--dry-run", "--json"],
          chdir: project_dir
        )
        status.success?.should be_true
        parsed = JSON.parse(output.strip)
        parsed["dry_run"].as_bool.should be_true
        parsed["imported_count"].as_i.should eq(1)
        parsed["files"].as_a.first["action"].as_s.should eq("imported")
        Dir.exists?(out_dir).should be_false
      end
    end
  end

  it "actually imports without --dry-run and reports the destination in the manifest" do
    with_initialized_project do |project_dir|
      Dir.mktmpdir do |src|
        posts = File.join(src, "_posts")
        FileUtils.mkdir_p(posts)
        File.write(File.join(posts, "2024-01-01-hi.md"), "---\ntitle: Hi\n---\n\nBody\n")

        status, output, _ = run_hwaro(
          ["tool", "import", "jekyll", src, "-o", "imported", "--json"],
          chdir: project_dir
        )
        status.success?.should be_true
        parsed = JSON.parse(output.strip)
        file = parsed["files"].as_a.first
        file["action"].as_s.should eq("imported")
        File.exists?(File.join(project_dir, file["path"].as_s)).should be_true
      end
    end
  end
end

describe "hwaro tool export (--json / --dry-run / classified errors)" do
  it "emits a per-file manifest under --json and writes nothing with --dry-run" do
    with_initialized_project do |project_dir|
      out_dir = File.join(project_dir, "exported")

      status, output, _ = run_hwaro(
        ["tool", "export", "jekyll", "-o", "exported", "--dry-run", "--json"],
        chdir: project_dir
      )
      status.success?.should be_true
      parsed = JSON.parse(output.strip)
      parsed["dry_run"].as_bool.should be_true
      parsed["exported_count"].as_i.should be > 0
      parsed["files"].as_a.should_not be_empty
      Dir.exists?(out_dir).should be_false
    end
  end

  it "emits the standard error envelope under --json when the export fails" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(
        ["tool", "export", "jekyll", "-c", "no-such-dir", "-o", "exported", "--json"],
        chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_IO)
      parsed = JSON.parse(output.strip)
      parsed["status"].as_s.should eq("error")
      parsed["error"]["code"].as_s.should eq("HWARO_E_IO")
      parsed.as_h.has_key?("success").should be_false
    end
  end

  it "exits with HWARO_E_IO instead of a bare 1 when the export fails" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "export", "jekyll", "-c", "no-such-dir", "-o", "exported"],
        chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_IO)
      err.should contain("HWARO_E_IO")
    end
  end
end

describe "hwaro tool convert (--dry-run)" do
  it "previews the conversion without touching any file" do
    with_initialized_project do |project_dir|
      before = Dir.glob(File.join(project_dir, "content", "**", "*.md")).sort.map { |f| {f, File.read(f)} }
      before.should_not be_empty

      status, output, _ = run_hwaro(["tool", "convert", "to-yaml", "--dry-run"], chdir: project_dir)
      status.success?.should be_true
      output.should contain("would convert")

      before.each do |(path, content)|
        File.read(path).should eq(content)
      end
    end
  end
end

describe "hwaro tool agents-md (site-specific preservation)" do
  it "preserves the Site-Specific Instructions section on regeneration" do
    with_initialized_project do |project_dir|
      agents_md = File.join(project_dir, "AGENTS.md")
      run_hwaro(["tool", "agents-md", "--write", "--force"], chdir: project_dir)

      File.write(agents_md, File.read(agents_md) + "\n- NEVER touch data/secret.yml\n")

      status, _, _ = run_hwaro(["tool", "agents-md", "--write", "--force"], chdir: project_dir)
      status.success?.should be_true
      File.read(agents_md).should contain("NEVER touch data/secret.yml")

      # Preservation survives a mode switch too.
      run_hwaro(["tool", "agents-md", "--remote", "--write", "--force"], chdir: project_dir)
      File.read(agents_md).should contain("NEVER touch data/secret.yml")
    end
  end
end

describe "hwaro tool review-fix regressions (2026-08 batch)" do
  it "refuses a missing explicit --templates-dir instead of scanning nothing" do
    with_initialized_project do |project_dir|
      status, _, err = run_hwaro(
        ["tool", "unused-assets", "--templates-dir", "no-such-templates"], chdir: project_dir
      )
      status.exit_code.should eq(Hwaro::Errors::EXIT_IO)
      err.should contain("HWARO_E_IO")
    end
  end

  it "matches --ignore-url patterns case-insensitively" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "broken.md"),
        "+++\ntitle = \"B\"\n+++\n\n[dead](/definitely-missing/)\n")

      status, _, _ = run_hwaro(
        ["tool", "check-links", "--internal-only", "--ignore-url", "DEFINITELY-MISSING"],
        chdir: project_dir
      )
      status.success?.should be_true
    end
  end

  it "reports ignored_count in the --json payload" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content", "broken.md"),
        "+++\ntitle = \"B\"\n+++\n\n[dead](/definitely-missing/)\n")

      _, output, _ = run_hwaro(
        ["tool", "check-links", "--internal-only", "--json", "--ignore-url", "definitely-missing"],
        chdir: project_dir
      )
      parsed = JSON.parse(output.strip)
      parsed["ignored_count"].as_i.should eq(1)
      parsed["dead_internal"].as_a.should be_empty
    end
  end

  it "warns and fully replaces an AGENTS.md without the Site-Specific heading" do
    with_initialized_project do |project_dir|
      agents_md = File.join(project_dir, "AGENTS.md")
      File.write(agents_md, "# Hand-written file\n\n- my custom rule\n")

      status, _, err = run_hwaro(["tool", "agents-md", "--write", "--force"], chdir: project_dir)
      status.success?.should be_true
      err.should contain("replacing the whole file")
      content = File.read(agents_md)
      content.should_not contain("my custom rule")
      content.should contain("## Site-Specific Instructions")
    end
  end
end

describe "hwaro tool urls" do
  it "prints the URLs a build would publish without creating the output directory" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(["tool", "urls"], chdir: project_dir)
      status.success?.should be_true
      lines = output.lines
      lines.should eq(lines.sort)
      lines.should contain("/")
      lines.should contain("/about/")
      lines.should contain("/tags/")
      Dir.exists?(File.join(project_dir, "public")).should be_false

      # The same list from outside the project, and under --quiet.
      _, from_outside, _ = run_hwaro(["tool", "urls", "-i", project_dir, "-q"], chdir: File.dirname(project_dir))
      from_outside.should eq(output)
    end
  end

  it "emits one JSON document with kind and source per URL" do
    with_initialized_project do |project_dir|
      status, output, _ = run_hwaro(["tool", "urls", "--json"], chdir: project_dir)
      status.success?.should be_true
      payload = JSON.parse(output)
      urls = payload["urls"].as_a
      payload["count"].as_i.should eq(urls.size)
      home = urls.find! { |entry| entry["url"] == "/" }
      home["kind"].as_s.should eq("page")
      home["source"].as_s.should eq("content/index.md")
      tags = urls.find! { |entry| entry["url"] == "/tags/" }
      tags["kind"].as_s.should eq("taxonomy")
      tags["source"].raw.should be_nil
    end
  end

  it "reports moved, removed, and alias-covered URLs against a previous snapshot" do
    with_initialized_project do |project_dir|
      content = File.join(project_dir, "content")
      File.write(File.join(content, "about.md"), %(+++\ntitle = "About"\n+++\n))
      File.write(File.join(content, "first.md"), %(+++\ntitle = "First"\n+++\n))
      status, output, _ = run_hwaro(%w[tool urls --json], chdir: project_dir)
      status.success?.should be_true
      outside = File.dirname(project_dir)
      File.write(File.join(outside, "before.json"), output)

      File.write(File.join(content, "about.md"), %(+++\ntitle = "About"\nslug = "company"\naliases = ["/about/"]\n+++\n))
      first = File.join(content, "first.md")
      File.write(first, %(+++\ntitle = "First"\nslug = "second"\n+++\n))
      args = ["tool", "urls", "-i", project_dir, "--diff", "before.json", "--json", "--fail-on-removal"]
      status, output, _ = run_hwaro(args, chdir: outside)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      changes = JSON.parse(output)
      changes["added"].as_a.map(&.["url"].as_s).should eq(%w[/company/ /second/])
      changes["removed"].as_a.map { |item| {item["url"].as_s, item["target"].as_s} }.should eq([{"/first/", "/second/"}])
      changes["redirected"].as_a.map { |item| {item["url"].as_s, item["target"].as_s} }.should eq([{"/about/", "/company/"}])

      File.write(first, %(+++\ntitle = "First"\nslug = "second"\naliases = ["/first/"]\n+++\n))
      status, output, _ = run_hwaro(args, chdir: outside)
      status.success?.should be_true
      JSON.parse(output)["removed"].as_a.should be_empty
      Dir.exists?(File.join(project_dir, "public")).should be_false

      File.write(File.join(outside, "before.json"), %({"count": 3, "urls": []}))
      status, output, _ = run_hwaro(args, chdir: outside)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(output)["error"]["message"].as_s.should contain("Invalid URL baseline")
    end
  end

  it "reports a missing config.toml as a classified error, as JSON under --json" do
    Dir.mktmpdir do |dir|
      status, output, error = run_hwaro(["tool", "urls"], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONFIG)
      output.should be_empty
      error.should contain("HWARO_E_CONFIG")

      status, output, _ = run_hwaro(["tool", "urls", "--json"], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONFIG)
      JSON.parse(output)["error"]["code"].as_s.should eq("HWARO_E_CONFIG")
    end
  end
end

describe "hwaro tool urls --check-redirects" do
  it "finds missing destinations and reports each local cycle once" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "config.toml"), %(title = "Redirect tests"\nbase_url = "https://example.org/repo"\n))
      content = File.join(project_dir, "content")
      redirects = {
        "a"        => "/b/",
        "b"        => "/a/",
        "into"     => "/a/",
        "broken"   => "../missing/",
        "source"   => "@/not-found.md",
        "external" => "https://example.org:8443/repo/unknown/",
        "asset"    => "/letter.pdf",
      }
      redirects.each do |page, target|
        File.write(File.join(content, "#{page}.md"), %(+++\ntitle = "#{page}"\nredirect_to = "#{target}"\n+++\n))
      end
      File.write(File.join(project_dir, "static", "letter.pdf"), "local document")
      args = %w[tool urls --check-redirects --json]
      status, output, _ = run_hwaro(args, chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      findings = JSON.parse(output)["findings"].as_a
      findings.map(&.["rule"].as_s).should eq(%w[redirect-cycle redirect-target-missing redirect-target-missing])
      findings.first["path"].as_a.map(&.as_s).should eq(%w[/a/ /b/ /a/])
      findings[1]["path"].as_a.map(&.as_s).should eq(%w[/broken/ /missing/])
      findings[2]["source"].as_s.should eq("content/source.md")
      Dir.exists?(File.join(project_dir, "public")).should be_false
    end
  end

  it "rejects encoded separators, a file with a trailing slash, and retired routes" do
    with_initialized_project do |project_dir|
      content = File.join(project_dir, "content")
      guide = File.join(content, "guide")
      Dir.mkdir(guide)
      File.write(File.join(guide, "setup.md"), %(+++\ntitle = "Setup"\naliases = ["/legacy.html"]\n+++\n))
      File.write(File.join(guide, "obsolete.md"), %(+++\ntitle = "Obsolete"\n+++\n))
      status, _, _ = run_hwaro(%w[build], chdir: project_dir)
      status.success?.should be_true
      File.delete(File.join(guide, "obsolete.md"))

      redirects = {
        "encoded" => "/guide%2Fsetup/",
        "file"    => "/legacy.html/",
        "retired" => "/guide/obsolete/",
        "valid"   => "/guide/setup/index.html",
      }
      redirects.each do |page, target|
        File.write(File.join(content, "#{page}.md"), %(+++\ntitle = "#{page}"\nredirect_to = "#{target}"\n+++\n))
      end

      status, output, _ = run_hwaro(%w[tool urls --check-redirects --strict --json], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      findings = JSON.parse(output)["findings"].as_a
      findings.map(&.["url"].as_s).should eq(%w[/encoded/ /file/ /retired/])
      findings.all? { |item| item["rule"] == "redirect-target-missing" }.should be_true
    end
  end

  it "checks redirects from the final owner of each output file" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Test"
        base_url = "https://example.org"
        [[taxonomies]]
        name = "tags"
        TOML
      content = File.join(project_dir, "content")
      File.write(File.join(content, "article.md"), %(+++\ntitle = "Article"\ntags = ["crystal"]\n+++\n))
      File.write(File.join(content, "overwritten.md"), %(+++\ntitle = "Moved"\npath = "tags/%63rystal"\nredirect_to = "/gone/"\n+++\n))
      File.write(File.join(content, "old.md"), %(+++\ntitle = "Old term URL"\nredirect_to = "/tags/%63rystal/"\n+++\n))
      File.write(File.join(project_dir, "templates/taxonomy_term.html"), "<main>Term layout</main>")

      status, _, _ = run_hwaro(%w[build], chdir: project_dir)
      status.success?.should be_true
      File.read(File.join(project_dir, "public/tags/crystal/index.html")).should contain("Term layout")

      status, output, _ = run_hwaro(%w[tool urls --check-redirects --strict --json], chdir: project_dir)
      status.success?.should be_true
      JSON.parse(output)["findings"].as_a.should be_empty
    end
  end

  it "checks generated destinations against what the writers will emit" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), <<-TOML)
        title = "Test"
        base_url = "https://example.org"
        [search]
        enabled = true
        [robots]
        enabled = true
        filename = "rules.txt"
        TOML
      Dir.mkdir(File.join(dir, "content"))
      Dir.mkdir(File.join(dir, "templates"))
      File.write(File.join(dir, "templates/404.html"), "Custom error")
      {
        "to-search" => "/search.json",
        "to-error"  => "/404.html",
        "to-rules"  => "/rules.txt",
      }.each do |page, target|
        alias_line = page == "to-error" ? %(aliases = ["/404.html"]\n) : ""
        File.write(File.join(dir, "content", "#{page}.md"), %(+++\ntitle = "#{page}"\nredirect_to = "#{target}"\n#{alias_line}+++\n))
      end

      args = %w[tool urls --check-redirects --json]
      status, output, _ = run_hwaro(args, chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      findings = JSON.parse(output)["findings"].as_a
      findings.map(&.["url"].as_s).should eq(["/to-search/"])
      findings.first["path"].as_a.map(&.as_s).should eq(%w[/to-search/ /search.json])

      status, _, _ = run_hwaro(%w[build], chdir: dir)
      status.success?.should be_true
      File.read(File.join(dir, "public/404.html")).should contain("Custom error")
      File.file?(File.join(dir, "public/rules.txt")).should be_true
      File.exists?(File.join(dir, "public/search.json")).should be_false
    end
  end

  it "reports aliases in chains and can fail CI for warnings" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "config.toml"), %(title = "Test"\nbase_url = "https://example.org/repo"\n))
      path = File.join(project_dir, "content", "moved.md")
      File.write(path, %(+++\ntitle = "Moved"\naliases = ["/legacy.html"]\nredirect_to = "@/about.md#details"\n+++\n))
      args = %w[tool urls --check-redirects --json]
      status, output, _ = run_hwaro(args, chdir: project_dir)
      status.success?.should be_true
      findings = JSON.parse(output)["findings"].as_a
      findings.size.should eq(1)
      findings.first["rule"].as_s.should eq("redirect-chain")
      findings.first["severity"].as_s.should eq("warning")
      findings.first["path"].as_a.map(&.as_s).should eq(%w[/legacy.html /moved/ /about/])

      status, output, _ = run_hwaro(args + ["--strict"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      JSON.parse(output)["findings"].as_a.size.should eq(1)
    end
  end
end

describe "hwaro tool stats --budgets" do
  it "checks built bytes, applies specific overrides, and reports all violations in JSON" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Budget test"
        base_url = "https://example.org"
        [build]
        output_dir = "dist"

        [[build.budgets]]
        pattern = "assets/vendor.js"
        max_bytes = 20

        [[build.budgets]]
        pattern = "**/*.js"
        max_bytes = 5

        [[build.budgets]]
        pattern = "search.json"
        max_bytes = 4
        TOML
      dist = File.join(project_dir, "dist")
      FileUtils.mkdir_p(File.join(dist, "assets"))
      File.write(File.join(dist, "assets/vendor.js"), "x" * 20)
      File.write(File.join(dist, "assets/app.js"), "x" * 13)
      File.write(File.join(dist, "other.js"), "x" * 5)
      File.write(File.join(dist, "search.json"), "x" * 7)
      File.write(File.join(dist, "index.html"), "unmatched")
      args = %w[tool stats --budgets --top 1]
      status, output, _ = run_hwaro(args + ["--json"], chdir: project_dir)
      status.success?.should be_true
      report = JSON.parse(output)
      report["output_dir"].as_s.should eq("dist")
      report["checked_files"].as_i.should eq(5)
      report["matched_files"].as_i.should eq(4)
      violations = report["violations"].as_a
      violations.map(&.["path"].as_s).should eq(%w[assets/app.js search.json])
      violations.map(&.["over_bytes"].as_i).should eq([8, 3])

      status, output, error = run_hwaro(args + %w[--strict --quiet], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      output.should be_empty
      error.should contain("assets/app.js")
      error.should contain("1 more budget violations")
      error.should_not contain("search.json")

      status, output, _ = run_hwaro(args + %w[--strict --json], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      JSON.parse(output)["violations"].as_a.size.should eq(2)
    end
  end

  it "rejects malformed budget rules and dev-server output" do
    with_initialized_project do |project_dir|
      config_path = File.join(project_dir, "config.toml")
      config = File.read(config_path)
      File.write(config_path, config + "\n[[build.budgets]]\npattern = \"[\"\nmax_bytes = 128\n")
      args = %w[tool stats --budgets --json]
      status, output, _ = run_hwaro(args, chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONFIG)
      JSON.parse(output)["error"]["message"].as_s.should contain("invalid pattern")

      File.write(config_path, config + "\n[[build.budgets]]\npattern = \"*.html\"\nmax_bytes = 128\n")
      Dir.mkdir(File.join(project_dir, "dev"))
      Hwaro::Utils::DevMarker.write(File.join(project_dir, "dev"))
      status, output, _ = run_hwaro(args + %w[--output dev], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      JSON.parse(output)["error"]["message"].as_s.should contain("hwaro serve")
    end
  end
end

describe "hwaro tool explain-template" do
  it "uses the render resolver for a cascade, explicit template, and section fallback" do
    with_initialized_project do |project_dir|
      content = File.join(project_dir, "content", "guide")
      Dir.mkdir(content)
      File.write(File.join(project_dir, "config.toml"), %(title = "Test"\nbase_url = "https://example.org/repo"\n))
      File.write(File.join(content, "_index.md"), <<-TOML)
        +++
        title = "Guide"
        page_template = "parent"
        [cascade]
        template = "inherited"
        +++
        TOML
      File.write(File.join(content, "inside.md"), %(+++\ntitle = "Inside"\n+++\nBody.))
      File.write(File.join(content, "explicit.md"), %(+++\ntitle = "Explicit"\ntemplate = "missing"\n+++\nBody.))
      File.write(File.join(content, "preview.md"), %(+++\ntitle = "Preview"\ndraft = true\n+++\nBody.))
      File.write(File.join(project_dir, "config.preview.toml"), "[build]\ndrafts = true\n")
      templates = File.join(project_dir, "templates")
      File.write(File.join(templates, "inherited.html"), "<main>Inherited layout {{ content }}</main>")
      File.write(File.join(templates, "parent.jinja"), "<main>Section default {{ content }}</main>")

      args = %w[tool explain-template --json]
      status, output, _ = run_hwaro(args + ["https://example.org/repo/guide/inside/"], chdir: project_dir)
      status.success?.should be_true
      report = JSON.parse(output)
      report["url"].as_s.should eq("/repo/guide/inside/")
      report["selected"]["file"].as_s.should eq("templates/inherited.html")
      report["selected"]["source"].as_s.should contain("content/guide/_index.md ([cascade])")
      Dir.exists?(File.join(project_dir, "public")).should be_false

      status, output, _ = run_hwaro(args + ["content/guide/explicit.md"], chdir: project_dir)
      status.success?.should be_true
      report = JSON.parse(output)
      report["candidates"].as_a.first["available"].as_bool.should be_false
      report["candidates"].as_a.first["source"].as_s.should contain("(front matter)")
      report["selected"]["reason"].as_s.should eq("page_template")
      report["selected"]["file"].as_s.should eq("templates/parent.jinja")

      status, output, _ = run_hwaro(args + ["--env", "preview", "/repo/guide/preview/"], chdir: project_dir)
      status.success?.should be_true
      JSON.parse(output)["selected"]["name"].as_s.should eq("inherited")

      %w[https://example.org/guide/inside/ https://example.org:9443/repo/guide/inside/].each do |url|
        status, output, _ = run_hwaro(args + [url], chdir: project_dir)
        status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
        JSON.parse(output)["error"]["code"].as_s.should eq("HWARO_E_CONTENT")
      end

      hidden = File.join(project_dir, "content", "hidden")
      Dir.mkdir(hidden)
      File.write(File.join(hidden, "_index.md"), %(+++\ntitle = "Hidden index"\ndraft = true\n[cascade]\ntemplate = "inherited"\n+++\n))
      File.write(File.join(hidden, "child.md"), %(+++\ntitle = "Published child"\n+++\n))
      status, output, _ = run_hwaro(args + ["/hidden/child/"], chdir: project_dir)
      status.success?.should be_true
      JSON.parse(output)["selected"]["source"].as_s.should eq("content/hidden/_index.md ([cascade])")

      build, _, _ = run_hwaro(%w[build], chdir: project_dir)
      build.success?.should be_true
      File.read(File.join(project_dir, "public/guide/inside/index.html")).should contain("Inherited layout")
      File.read(File.join(project_dir, "public/guide/explicit/index.html")).should contain("Section default")
    end
  end

  it "reports an authored page replaced by another writer as unpublished" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "config.toml"), <<-TOML)
        title = "Test"
        base_url = "https://example.org"
        [[taxonomies]]
        name = "tags"
        TOML
      content = File.join(project_dir, "content")
      Dir.mkdir(File.join(content, "tags"))
      File.write(File.join(content, "tags/_index.md"), %(+++\ntitle = "Tags"\ntemplate = "section"\n+++\n))
      File.write(File.join(content, "article.md"), %(+++\ntitle = "Article"\npath = "tags/%63rystal"\ntags = ["crystal"]\n+++\n))
      File.write(File.join(project_dir, "templates/taxonomy.html"), "<main>Taxonomy layout</main>")
      File.write(File.join(project_dir, "templates/taxonomy_term.html"), "<main>Term layout</main>")

      status, _, _ = run_hwaro(%w[build], chdir: project_dir)
      status.success?.should be_true
      File.read(File.join(project_dir, "public/tags/index.html")).should contain("Taxonomy layout")
      File.read(File.join(project_dir, "public/tags/crystal/index.html")).should contain("Term layout")

      {
        "content/tags/_index.md" => "/tags/",
        "content/article.md"     => "/tags/%63rystal/",
        "/tags/%63rystal/"       => "/tags/%63rystal/",
      }.each do |target, url|
        status, output, _ = run_hwaro(["tool", "explain-template", target, "--json"], chdir: project_dir)
        status.success?.should be_true
        report = JSON.parse(output)
        report["url"].as_s.should eq(url)
        report["status"].as_s.should eq("unpublished")
        report["candidates"].as_a.should be_empty
        report["selected"]?.try(&.raw).should be_nil
      end
    end
  end

  it "finds a page generated from local data by its public URL" do
    with_initialized_project do |project_dir|
      File.open(File.join(project_dir, "config.toml"), "a") do |io|
        io << <<-TOML

          [[content.generate]]
          source = "products"
          section = "products"
          slug = "sku"
          title = "name"
          TOML
      end
      FileUtils.mkdir_p(File.join(project_dir, "data"))
      File.write(File.join(project_dir, "data/products.json"), %([{"sku":"widget","name":"Widget"}]))
      %w[/products/widget/ content/products/widget.md].each do |target|
        status, output, _ = run_hwaro(["tool", "explain-template", target, "--json"], chdir: project_dir)
        status.success?.should be_true
        report = JSON.parse(output)
        report["source"].as_s.should eq("data.products")
        report["selected"]["file"].as_s.should eq("templates/page.html")
      end
    end
  end

  it "reports aliases without a layout and classifies unresolved routes" do
    with_initialized_project do |project_dir|
      File.write(File.join(project_dir, "content/about.md"), %(+++\ntitle = "About"\naliases = ["/old/"]\n+++\n))
      args = %w[tool explain-template --json]
      status, output, _ = run_hwaro(args + ["/old/"], chdir: project_dir)
      status.success?.should be_true
      JSON.parse(output)["status"].as_s.should eq("redirect")

      status, output, _ = run_hwaro(args + ["/missing/"], chdir: project_dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      JSON.parse(output)["error"]["code"].as_s.should eq("HWARO_E_CONTENT")
    end
  end
end

# Regression: `doctor -q` printed its `[warning] …` lines on stdout, while
# `--quiet` keeps warnings and errors on stderr for every other command
# (`tool validate -q` included), as the CLI docs promise.
describe "hwaro doctor --quiet" do
  it "prints findings on stderr, leaving stdout empty" do
    with_initialized_project do |project_dir|
      # The fresh scaffold still carries its placeholder title: a warning.
      _, output, error = run_hwaro(["doctor", "-q"], chdir: project_dir)
      output.should be_empty
      error.should contain("[warning] config.toml: title is still the placeholder value")
    end
  end
end

describe "tool migration output directories" do
  it "does not re-import a previous run's nested output" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "vault"))
      File.write(File.join(dir, "vault", "one.md"), "# One\n")
      args = %w[tool import obsidian vault -o vault/dest --json]
      run_hwaro(args, dir)[0].success?.should be_true
      status, output, _ = run_hwaro(args, dir)
      status.success?.should be_true
      result = JSON.parse(output)
      result["imported_count"].should eq(0)
      result["skipped_count"].should eq(1)
      Dir.exists?(File.join(dir, "vault", "dest", "dest")).should be_false
    end
  end

  it "imports Jekyll pages beside a nested destination and in same-named directories" do
    Dir.mktmpdir do |dir|
      %w[docs other/docs docs/out].each { |path| FileUtils.mkdir_p(File.join(dir, path)) }
      %w[docs/first.md other/docs/second.md docs/out/old.md].each do |path|
        File.write(File.join(dir, path), "---\ntitle: Page\n---\nBody")
      end
      status, output, _ = run_hwaro(%w[tool import jekyll . -o docs/out --dry-run --json], dir)
      status.success?.should be_true
      JSON.parse(output)["imported_count"].should eq(2)
    end
  end

  it "excludes previously exported pages and assets from a custom content tree" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "articles"))
      File.write(File.join(dir, "articles", "one.md"), "# One\n")
      File.write(File.join(dir, "articles", "data.json"), "{}")
      args = %w[tool export hugo -c articles -o articles/out --json]
      run_hwaro(args, dir)[0].success?.should be_true
      status, output, _ = run_hwaro(args, dir)
      status.success?.should be_true
      result = JSON.parse(output)
      result["exported_count"].should eq(1)
      result["files"].as_a.size.should eq(2)
      Dir.exists?(File.join(dir, "articles", "out", "content", "out")).should be_false
    end
  end
end

describe "hwaro tool graph" do
  it "reports stable, same-language body links between published owners without building" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "content"))
      Dir.mkdir(File.join(dir, "templates"))
      File.write(File.join(dir, "config.toml"), <<-TOML)
        base_url = "https://example.org/book"
        default_language = "en"
        [languages.ko]
        name = "Korean"
        [markdown]
        wikilinks = true
        TOML
      File.write(File.join(dir, "templates/page.html"), %(<a href="/book/alone/">Menu</a>))
      files = {
        "_index.md"   => "[Guide](@/guide.md)",
        "guide.md"    => "[A](@/note.md) [B](/book/note/#part) [[note]] [self](@/guide.md) [Korean](@/note.ko.md)",
        "note.md"     => "[[guide]]",
        "alone.md"    => "`[[alone]]`",
        "guide.ko.md" => "[[note]]",
        "note.ko.md"  => "번역",
        "draft.md"    => "+++\ndraft = true\n+++\n[[alone]]",
        "skip.md"     => "+++\nrender = false\n+++\n[[alone]]",
        "old.md"      => "+++\nredirect_to = \"/alone/\"\n+++\n[[alone]]",
      }
      files.each { |path, body| File.write(File.join(dir, "content", path), body) }
      args = %w[tool graph --json]
      status, output, _ = run_hwaro(args, chdir: dir)
      status.success?.should be_true
      graph = JSON.parse(output)
      graph["nodes"].as_a.map(&.["url"].as_s).should eq(%w[/book/ /book/alone/ /book/guide/ /book/ko/guide/ /book/ko/note/ /book/note/])
      graph["edges"].as_a.map { |e| {e["from"].as_s, e["to"].as_s} }.should eq([
        {"/book/", "/book/guide/"}, {"/book/guide/", "/book/note/"},
        {"/book/ko/guide/", "/book/ko/note/"}, {"/book/note/", "/book/guide/"},
      ])
      graph["without_incoming"].as_a.map(&.as_s).should eq(%w[/book/ /book/alone/ /book/ko/guide/])
      File.open(File.join(dir, "config.toml"), "a") { |io| io.puts "\n[content]\nbacklinks = true" }
      run_hwaro(args, chdir: dir)[1].should eq(output)
      korean = JSON.parse(run_hwaro(args + %w[--language ko], chdir: dir)[1])
      korean["nodes"].as_a.map(&.["language"].as_s).should eq(%w[ko ko])
      korean["edges"].as_a.size.should eq(1)
      korean["without_incoming"].as_a.map(&.as_s).should eq(["/book/ko/guide/"])
      run_hwaro(%w[tool graph], chdir: dir)[1].should contain("No incoming body links (3)")
      status, error, _ = run_hwaro(args + %w[--language unknown], chdir: dir)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(error)["error"]["message"].as_s.should contain("Unknown language")
      Dir.exists?(File.join(dir, "public")).should be_false
      File.exists?(File.join(dir, ".hwaro_cache.json")).should be_false
    end
  end
end
