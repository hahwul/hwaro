require "../support/build_helper"

# End-to-end `[[content.schema]]`: the build applies defaults before render,
# fails once with every violation, and doctor / `tool validate` report the
# same violations as the build.

private SCHEMA_CONFIG = <<-TOML
  title = "Schema"
  base_url = "http://localhost"

  [[content.schema]]
  sections = ["posts"]

  [content.schema.fields.author]
  type = "string"
  required = true

  [content.schema.fields.status]
  type = "string"
  enum = ["draft", "review", "final"]
  default = "draft"

  [content.schema.fields.description]
  type = "string"
  default = "No description."

  [content.schema.fields."extra.rating"]
  type = "int"
  min = 1
  max = 5

  [[content.schema]]
  sections = ["**"]
  strict = true
  TOML

private SCHEMA_TEMPLATES = {
  "page.html"    => "status={{ page.extra.status }} author={{ page.extra.author }} desc={{ page.description }}",
  "section.html" => "{{ section.title }}",
  "index.html"   => "home",
}

private def violation_lines(err : Hwaro::HwaroError) : Array(String)
  err.message.to_s.lines.skip(1).map(&.strip)
end

private def tool_violation_lines(content_dir = "content") : Array(String)
  config = Hwaro::Models::Config.load
  Hwaro::Services::Doctor.content_schema_results(content_dir, config).flat_map(&.[1].violations.map(&.to_s))
end

describe "[[content.schema]] build" do
  it "applies defaults that templates see, with cascaded values counting as present" do
    build_site(SCHEMA_CONFIG,
      content_files: {
        "posts/_index.md" => "+++\ntitle = \"Posts\"\n[cascade.extra]\nauthor = \"cascaded\"\n+++\n",
        "posts/a.md"      => "+++\ntitle = \"A\"\n+++\nbody\n",
        "posts/b.md"      => "+++\ntitle = \"B\"\nauthor = \"me\"\nstatus = \"final\"\ndescription = \"Mine\"\n+++\nbody\n",
      },
      template_files: SCHEMA_TEMPLATES) do
      File.read("public/posts/a/index.html").should eq("status=draft author=cascaded desc=No description.")
      File.read("public/posts/b/index.html").should eq("status=final author=me desc=Mine")
    end
  end

  it "publishes a bare custom taxonomy default while keeping extra defaults as metadata" do
    config = BASIC_CONFIG + <<-TOML

      [[taxonomies]]
      name = "genres"
      [[taxonomies]]
      name = "labels"

      [[content.schema]]
      sections = ["**"]
      [content.schema.fields.genres]
      type = "array"
      default = [2024, " Reference ", "Reference"]
      [content.schema.fields."extra.labels"]
      type = "array"
      default = ["metadata"]
      TOML
    pages = {
      "guide.md" => %(+++\ntitle = "Guide"\n+++\n),
      "own.md"   => %(+++\ntitle = "Own"\n[taxonomies]\ngenres = ["Special"]\n+++\n),
    }
    build_site(config, content_files: pages, template_files: {"page.html" => "{{ page.extra.genres | join(',') }}|{{ page.taxonomies.genres | join(',') }}"}, cache: true) do |_, builder|
      File.file?("public/genres/reference/index.html").should be_true
      File.file?("public/genres/special/index.html").should be_true
      File.exists?("public/labels/metadata/index.html").should be_false
      File.file?("public/genres/2024/index.html").should be_true
      File.read("public/guide/index.html").should eq("2024, Reference ,Reference|2024,Reference")
      builder.run(Hwaro::Config::Options::BuildOptions.new(cache: true, highlight: false)).should be_true
      builder.context.not_nil!.stats.cache_hits.should be > 0
      File.file?("public/genres/reference/index.html").should be_true
    end
  end

  it "fails once with every violation across pages (HWARO_E_CONTENT), sorted by file" do
    err = expect_raises(Hwaro::HwaroError) do
      build_site(SCHEMA_CONFIG,
        content_files: {
          "posts/b.md" => "+++\ntitle = \"B\"\nauthor = 7\nstatus = \"done\"\n[extra]\nrating = 9\n+++\n",
          "posts/a.md" => "+++\ntitle = \"A\"\n+++\n",
          "about.md"   => "+++\ntitle = \"About\"\nautor = \"x\"\n+++\n",
        },
        template_files: SCHEMA_TEMPLATES) { }
    end
    err.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
    violation_lines(err).should eq([
      %(content/about.md:3: field "autor": unknown front-matter key — did you mean "authors"?),
      %(content/posts/a.md: field "author": required but missing),
      %(content/posts/b.md:3: field "author": expected string, got int),
      %(content/posts/b.md:4: field "status": "done" is not one of "draft", "review", "final"),
      %(content/posts/b.md:6: field "extra.rating": 9 is greater than the maximum 5),
    ])
  end

  it "uses the first matching schema only" do
    # posts/ matches both entries; the first (non-strict) wins, so the
    # unknown key is not an error there while the root page's is.
    build_site(SCHEMA_CONFIG,
      content_files: {"posts/a.md" => "+++\ntitle = \"A\"\nauthor = \"me\"\nfreeform = 1\n+++\n"},
      template_files: SCHEMA_TEMPLATES) do
      File.exists?("public/posts/a/index.html").should be_true
    end
  end

  it "lets strict pages assign terms of configured taxonomies" do
    config = SCHEMA_CONFIG + "\n[[taxonomies]]\nname = \"genres\"\n"
    build_site(config,
      content_files: {"about.md" => "+++\ntitle = \"About\"\ngenres = [\"rock\"]\n+++\n"},
      template_files: SCHEMA_TEMPLATES) do
      File.exists?("public/about/index.html").should be_true
    end
  end

  it "never drops a page's result: a huge float still reports both of its violations" do
    config = SCHEMA_CONFIG.sub(%([content.schema.fields.description]), %([content.schema.fields."extra.n"]\ntype = "float"\nmax = 1e19\n\n[content.schema.fields.description]))
    err = expect_raises(Hwaro::HwaroError) do
      build_site(config,
        content_files: {
          "posts/p.md" => "+++\ntitle = \"P\"\n[extra]\nn = 2e19\n+++\n",
          "posts/q.md" => "+++\ntitle = \"Q\"\n+++\n",
        },
        template_files: SCHEMA_TEMPLATES, parallel: true) { }
    end
    violation_lines(err).should eq([
      %(content/posts/p.md: field "author": required but missing),
      %(content/posts/p.md:4: field "extra.n": 2.0e+19 is greater than the maximum 1.0e+19),
      %(content/posts/q.md: field "author": required but missing),
    ])
  end

  it "does not validate section index files or unpublished drafts" do
    build_site(SCHEMA_CONFIG,
      content_files: {
        "posts/_index.md" => "+++\ntitle = \"Posts\"\n+++\n",
        "posts/wip.md"    => "+++\ntitle = \"WIP\"\ndraft = true\n+++\n",
      },
      template_files: SCHEMA_TEMPLATES) do
      File.exists?("public/posts/index.html").should be_true
    end
  end

  it "keeps applied defaults on a warm --cache build" do
    build_site(SCHEMA_CONFIG,
      content_files: {
        "posts/a.md" => "+++\ntitle = \"A\"\nauthor = \"me\"\n+++\n",
        "posts/b.md" => "+++\ntitle = \"B\"\nauthor = \"me\"\n+++\n",
      },
      template_files: SCHEMA_TEMPLATES, cache: true) do
      File.read("public/posts/a/index.html").should contain("status=draft")
      # Warm build: b.md changes, a.md is a cache hit, and the listing-level
      # page data still carries a.md's default.
      File.write("content/posts/b.md", "+++\ntitle = \"B2\"\nauthor = \"me\"\n+++\n")
      builder = Hwaro::Core::Build::Builder.new
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true))
      builder.site.not_nil!.pages.find! { |p| p.path == "posts/a.md" }.extra["status"].should eq("draft")
      File.read("public/posts/a/index.html").should contain("status=draft")
      File.read("public/posts/b/index.html").should contain("status=draft")
    end
  end

  it "doctor and tool validate report the same violations as the build" do
    files = {
      "posts/_index.md" => "+++\ntitle = \"Posts\"\n[cascade.extra]\nauthor = \"cascaded\"\n+++\n",
      "posts/a.md"      => "+++\ntitle = \"A\"\nstatus = \"nope\"\n+++\n",
      "posts/wip.md"    => "+++\ntitle = \"W\"\ndraft = true\nstatus = \"nope\"\n+++\n",
      "about.md"        => "---\ntitle: About\nautor: x\n---\n",
    }
    build_lines = [] of String
    begin
      build_site(SCHEMA_CONFIG, content_files: files, template_files: SCHEMA_TEMPLATES) { }
    rescue ex : Hwaro::HwaroError
      build_lines = violation_lines(ex)
    end
    build_lines.size.should eq(2)

    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", SCHEMA_CONFIG)
        files.each do |path, body|
          FileUtils.mkdir_p(File.dirname(File.join("content", path)))
          File.write(File.join("content", path), body)
        end
        tool_violation_lines.sort.should eq(build_lines)

        issues = Hwaro::Services::Doctor.new.run.select { |i| i.id == "content-schema-violation" }
        issues.map { |i| {i.file.to_s, i.line, i.level} }.sort_by!(&.[0]).should eq([
          {"content/about.md", 3, :error},
          {"content/posts/a.md", 3, :error},
        ])
      end
    end
  end
end

private def run_schema_cli(args : Array(String), dir : String) : {Int32, String}
  output = IO::Memory.new
  status = Process.run(hwaro_binary, args, chdir: dir, output: output, error: output)
  {status.exit_code, output.to_s}
end

describe "[[content.schema]] CLI" do
  it "exits 3 on a malformed schema and 5 on violations; validate --json carries both violations and defaults" do
    pending!("bin/hwaro missing (run shards build)") unless File.exists?(hwaro_binary)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), SCHEMA_CONFIG.sub(%(type = "int"), %(type = "integer")))
      FileUtils.mkdir_p(File.join(dir, "content/posts"))
      File.write(File.join(dir, "content/posts/a.md"), "+++\ntitle = \"A\"\n+++\n")
      File.write(File.join(dir, "content/posts/b.md"), "+++\ntitle = \"B\"\nauthor = 1\n+++\n")
      SCHEMA_TEMPLATES.each { |name, body| FileUtils.mkdir_p(File.join(dir, "templates")); File.write(File.join(dir, "templates", name), body) }

      code, text = run_schema_cli(["build"], dir)
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      text.should contain("unknown type 'integer'")

      File.write(File.join(dir, "config.toml"), SCHEMA_CONFIG)
      code, text = run_schema_cli(["build"], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      text.should contain(%(content/posts/a.md: field "author": required but missing))
      text.should contain(%(content/posts/b.md:3: field "author": expected string, got int))

      code, text = run_schema_cli(["tool", "validate", "--json"], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      json = JSON.parse(text)
      schema = json["findings"].as_a.select { |f| f["rule"] == "content-schema-violation" }
      schema.map { |f| {f["file"].as_s, f["line"].as_i?} }.should eq([{"content/posts/a.md", nil}, {"content/posts/b.md", 3}])
      json["defaults"]["content/posts/a.md"]["status"].should eq("draft")
      json["defaults"]["content/posts/a.md"]["description"].should eq("No description.")
    end
  end

  it "validates the authored custom taxonomy entry that the build publishes" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), <<-TOML)
        title = "Test"
        base_url = "https://example.org"

        [[taxonomies]]
        name = "genres"

        [[content.schema]]
        sections = ["**"]
        [content.schema.fields.genres]
        type = "array"
        min = 2
        [content.schema.fields."extra.genres"]
        type = "array"
        min = 1
        TOML
      Dir.mkdir(File.join(dir, "content"))
      path = File.join(dir, "content", "article.md")
      File.write(path, %(+++\ntitle = "Article"\ngenres = ["fiction", "memoir"]\n[taxonomies]\ngenres = ["history"]\n+++\n))
      run_schema_cli(%w[build], dir)[0].should eq(Hwaro::Errors::EXIT_CONTENT)
      code, report = run_schema_cli(%w[tool validate --json], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      findings = JSON.parse(report)["findings"].as_a.select { |f| f["rule"] == "content-schema-violation" }
      findings.map(&.["line"].as_i?).should eq([5])

      File.write(path, %(+++\ntitle = "Article"\ngenres = ["fiction"]\n[taxonomies]\ngenres = ["history", "culture"]\n+++\n))
      run_schema_cli(%w[tool validate --json], dir)[0].should eq(0)
      run_schema_cli(%w[build], dir)[0].should eq(0)
      File.file?(File.join(dir, "public/genres/history/index.html")).should be_true
      File.file?(File.join(dir, "public/genres/culture/index.html")).should be_true
      File.exists?(File.join(dir, "public/genres/fiction/index.html")).should be_false
    end
  end

  it "validates a schema declared in a config with a UTF-8 BOM" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "config.toml"), "\uFEFF" + SCHEMA_CONFIG)
      FileUtils.mkdir_p(File.join(dir, "content/posts"))
      File.write(File.join(dir, "content/posts/a.md"), "+++\ntitle = \"A\"\n+++\n")
      code, text = run_schema_cli(%w[tool validate --json], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      text.should contain("content-schema-violation")
    end
  end

  it "checks uppercase index filenames as ordinary pages like the build" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", SCHEMA_CONFIG)
        FileUtils.mkdir_p("content/posts")
        File.write("content/posts/_index.MD", "+++\ntitle = \"A\"\n+++\n")
        File.write("content/posts/index.MARKDOWN", "+++\ntitle = \"B\"\n+++\n")
        violations = tool_violation_lines
        violations.size.should eq(2)
        violations.all?(&.includes?("author")).should be_true
      end
    end
  end

  it "validate reads config only when it declares a schema, from the content dir's project" do
    pending!("bin/hwaro missing (run shards build)") unless File.exists?(hwaro_binary)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "content"))
      File.write(File.join(dir, "content/a.md"), "+++\ntitle = \"A\"\ndescription = \"d\"\n+++\n")
      # No schema: a config the build would reject is not validate's business.
      File.write(File.join(dir, "config.toml"), "[[content.generate]]\nsection = \"x\"\n")
      run_schema_cli(["tool", "validate"], dir)[0].should eq(0)

      # The schema lives in site/config.toml, next to `-c site/content`.
      FileUtils.mkdir_p(File.join(dir, "site/content/posts"))
      File.write(File.join(dir, "site/config.toml"), SCHEMA_CONFIG)
      File.write(File.join(dir, "site/content/posts/p.md"), "+++\ntitle = \"P\"\ndescription = \"d\"\n+++\n")
      code, text = run_schema_cli(["tool", "validate", "-c", "site/content"], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      text.should contain(%(field "author": required but missing))

      # An unquoted env substitution still lets validate see the schema.
      File.write(File.join(dir, "site/config.toml"), SCHEMA_CONFIG + "\n[feeds]\nlimit = ${HWARO_SCHEMA_SPEC_LIM:-10}\n")
      code, text = run_schema_cli(["tool", "validate", "-c", "site/content"], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      text.should contain(%(field "author": required but missing))
    end
  end
end

private AUTHOR_SCHEMA = <<-TOML
  title = "Authors"
  base_url = "https://example.org"

  [[content.schema]]
  sections = ["posts"]
  [content.schema.fields.authors]
  type = "array"
  references = "data.authors"
  TOML

describe "local author references" do
  it "checks author references declared in the selected environment" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "content/posts"))
      FileUtils.mkdir_p(File.join(dir, "data"))
      File.write(File.join(dir, "config.toml"), BASIC_CONFIG)
      File.write(File.join(dir, "config.production.toml"), AUTHOR_SCHEMA)
      File.write(File.join(dir, "content/posts/a.md"), %(+++\ntitle = "A"\nauthors = ["alcie"]\n+++))
      File.write(File.join(dir, "data/authors.yml"), "alice: {}")
      output = IO::Memory.new
      status = Process.run(hwaro_binary, %w[tool validate --json], chdir: dir,
        env: {"HWARO_ENV" => "production"}, output: output)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      output.to_s.should contain("alcie")

      created = IO::Memory.new
      status = Process.run(hwaro_binary, ["new", "posts/b", "--field", %(authors=["alice"]), "--json"],
        chdir: dir, env: {"HWARO_ENV" => "production"}, output: created)
      status.success?.should be_true, created.to_s
      File.read(File.join(dir, "content/posts/b.md")).should contain("alice")

      invalid = IO::Memory.new
      status = Process.run(hwaro_binary, ["new", "posts/c", "--field", %(authors=["alcie"]), "--json"],
        chdir: dir, env: {"HWARO_ENV" => "production"}, output: invalid)
      status.exit_code.should eq(Hwaro::Errors::EXIT_CONTENT)
      invalid.to_s.should contain("alcie")
      File.exists?(File.join(dir, "content/posts/c.md")).should be_false
    end
  end

  it "checks the published author IDs, including inherited values, defaults and warm builds" do
    config = AUTHOR_SCHEMA + "\ndefault = [\"alice\"]\n"
    files = {
      "posts/_index.md" => %(+++\ntitle = "Posts"\n[cascade]\nauthors = ["Bob"]\n+++\n),
      "posts/a.md"      => %(+++\ntitle = "A"\n+++\n),
      "posts/b.md"      => %(+++\ntitle = "B"\n[taxonomies]\nauthors = ["  ALICE  "]\n+++\n),
      "posts/c.md"      => %(+++\ntitle = "C"\ndraft = true\nauthors = ["missing"]\n+++\n),
      "other.md"        => %(+++\ntitle = "Other"\nauthors = ["unknown"]\n+++\n),
    }
    build_site(config, content_files: files, data_files: {"authors.yml" => %(" Alice ": {}\nbob: {}\n)},
      template_files: SCHEMA_TEMPLATES, cache: true, parallel: true) do |_, builder|
      tool_violation_lines.should be_empty
      File.write("data/authors.yml", "alice: {}\n")
      err = expect_raises(Hwaro::HwaroError) do
        builder.run(Hwaro::Config::Options::BuildOptions.new(cache: true, highlight: false))
      end
      violation_lines(err).should eq([%(content/posts/a.md: field "authors": author IDs missing from data.authors: "Bob")])
      tool_violation_lines.should eq(violation_lines(err))
    end

    err = expect_raises(Hwaro::HwaroError) do
      build_site(config, content_files: {"posts/p.md" => "body"}, data_files: {"authors.json" => "{}"}) { }
    end
    err.message.to_s.should contain(%(field "authors": default: author IDs missing from data.authors: "alice"))
  end

  it "checks inherited authors in cascade order when a nested list is empty or absent" do
    files = {
      "posts/_index.md" => %(+++\ntitle = "Posts"\n[cascade]\nauthors = ["alice"]\n+++\n),
      "posts/a.md"      => %(+++\ntitle = "A"\n[taxonomies]\nauthors = []\n+++\n),
      "posts/b.md"      => %(+++\ntitle = "B"\nauthors = []\n+++\n),
      "posts/c.md"      => %(+++\ntitle = "C"\n+++\n),
      "posts/d.md"      => "---\ntitle: D\nauthors: null\n---\n",
    }
    build_site(AUTHOR_SCHEMA, content_files: files, data_files: {"authors.json" => %({"alice":{}})},
      template_files: {"page.html" => "authors={{ page.authors | join(',') }}", "section.html" => "posts"}) do |_, builder|
      File.read("public/posts/a/index.html").should eq("authors=alice")
      File.read("public/posts/b/index.html").should eq("authors=")
      options = Hwaro::Config::Options::BuildOptions.new(highlight: false)
      File.write("content/posts/_index.md", %(+++\ntitle = "Posts"\n[cascade]\nauthors = ["Missing"]\n+++\n))
      err = expect_raises(Hwaro::HwaroError) { builder.run(options) }
      violation_lines(err).should eq(%w[a c].map { |name| %(content/posts/#{name}.md: field "authors": author IDs missing from data.authors: "Missing") })
      tool_violation_lines.should eq(violation_lines(err))

      File.write("content/posts/_index.md", %(+++\ntitle = "Posts"\n[cascade.taxonomies]\nauthors = ["Missing"]\n[cascade]\nauthors = ["alice"]\n+++\n))
      err = expect_raises(Hwaro::HwaroError) { builder.run(options) }
      violation_lines(err).should eq([%(content/posts/c.md: field "authors": author IDs missing from data.authors: "Missing")])
      tool_violation_lines.should eq(violation_lines(err))
    end
  end

  it "applies bounds to the author IDs remaining after normalization" do
    config = AUTHOR_SCHEMA + "\nrequired = true\nmin = 1\nmax = 1\n"
    files = {"posts/a.md" => %(+++\ntitle = "A"\nauthors = ["alice", " ", " alice "]\n+++\n)}
    build_site(config, content_files: files, data_files: {"authors.json" => %({"alice":{}})}) do |_, builder|
      tool_violation_lines.should be_empty
      File.write("content/posts/a.md", %(+++\ntitle = "A"\nauthors = [" "]\n+++\n))
      err = expect_raises(Hwaro::HwaroError) { builder.run(Hwaro::Config::Options::BuildOptions.new(highlight: false)) }
      violation_lines(err).should eq([%(content/posts/a.md:3: field "authors": length 0 is less than the minimum 1)])
      tool_violation_lines.should eq(violation_lines(err))
    end
  end

  it "checks native author terms before date values stringify in schema storage" do
    files = {
      "posts/a.md" => %(+++\ntitle = "A"\nauthors = [2000-01-02, "alice"]\n+++\n),
      "posts/b.md" => "---\ntitle: B\ntaxonomies:\n  authors: [2000-01-02, alice]\n---\n",
    }
    build_site(AUTHOR_SCHEMA + "\nmin = 1\nmax = 1\n", content_files: files, data_files: {"authors.json" => %({"alice":{}})},
      template_files: {"page.html" => "{{ page.authors | join(',') }}"}) do
      tool_violation_lines.should be_empty
      %w[a b].each { |name| File.read("public/posts/#{name}/index.html").should eq("alice") }
    end
  end

  it "normalizes default IDs the same way when building and creating a page" do
    pending!("bin/hwaro missing (run shards build)") unless File.exists?(hwaro_binary)
    config = AUTHOR_SCHEMA + <<-TOML

      min = 2
      max = 2
      default = ["alice", " alice ", 42]
      TOML
    build_site(config, content_files: {"posts/a.md" => "Body"}, data_files: {"authors.json" => %({"alice":{},"42":{}})},
      template_files: {"page.html" => "{{ page.authors | join(',') }}"}) do
      File.read("public/posts/a/index.html").should eq("alice,42")
      run_schema_cli(%w[new posts/b --json], Dir.current)[0].should eq(0)
      run_schema_cli(%w[build], Dir.current)[0].should eq(0)
      File.read("public/posts/b/index.html").should eq("alice,42")
      tool_violation_lines.should be_empty
    end
  end

  it "requires a local mapping only when checking nonempty references" do
    files = {"posts/p.md" => %(+++\ntitle = "P"\nauthors = ["alice"]\n+++\n)}
    build_site(AUTHOR_SCHEMA.sub(%(references = "data.authors"), ""), content_files: files) { }
    build_site(AUTHOR_SCHEMA, content_files: {"posts/p.md" => "body"}) { }
    [({} of String => String), {"authors.yml" => "- alice"}].each do |data|
      err = expect_raises(Hwaro::HwaroError) do
        build_site(AUTHOR_SCHEMA, content_files: files, data_files: data) { }
      end
      err.message.to_s.should contain("expected a local data.authors mapping")
    end
  end

  it "reports typos through build, doctor, validate and new using the right project's data" do
    pending!("bin/hwaro missing (run shards build)") unless File.exists?(hwaro_binary)
    Dir.mktmpdir do |dir|
      site = File.join(dir, "site")
      FileUtils.mkdir_p(File.join(site, "content/posts"))
      FileUtils.mkdir_p(File.join(site, "data/authors"))
      Dir.mkdir(File.join(site, "templates"))
      File.write(File.join(site, "templates/page.html"), "{{ content }}")
      File.write(File.join(site, "data/authors/alice.json"), "{}")
      File.write(File.join(site, "config.toml"), AUTHOR_SCHEMA)
      article = File.join(site, "content/posts/a.md")
      File.write(article, %(+++\ntitle = "A"\n[taxonomies]\nauthors = ["alice", "alcie"]\n+++\n))
      [%w[build], %w[doctor], %w[tool validate]].each do |args|
        code, text = run_schema_cli(args, site)
        code.should eq(Hwaro::Errors::EXIT_CONTENT)
        text.should contain("alcie")
      end
      code, report = run_schema_cli(%w[tool validate -c site/content --json], dir)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      findings = JSON.parse(report)["findings"].as_a.select { |f| f["rule"] == "content-schema-violation" }
      findings.size.should eq(1)
      findings.first["line"].should eq(4)
      findings.first["message"].as_s.should contain(%(author IDs missing from data.authors: "alcie"))
      code, text = run_schema_cli(["new", "posts/b", "--field", %(authors=["alcie"]), "--json"], site)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      text.should contain("alcie")
      File.exists?(File.join(site, "content/posts/b.md")).should be_false
      code, text = run_schema_cli(["new", "posts/b", "--field", %(authors=["alice",null]), "--json"], site)
      code.should eq(Hwaro::Errors::EXIT_CONTENT)
      text.should contain("expected a string or integer author ID at index 1")
      File.exists?(File.join(site, "content/posts/b.md")).should be_false
      File.write(article, %(+++\ntitle = "A"\nauthors = ["alice"]\n+++\n))
      run_schema_cli(%w[tool validate -c site/content --json], dir)[0].should eq(0)
      run_schema_cli(%w[build], site)[0].should eq(0)
    end
  end
end
