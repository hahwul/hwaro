require "../support/build_helper"

private SASS_CONFIG = <<-TOML
  title = "Sass Test"
  base_url = "https://example.com"

  [sass]
  enabled = true
  minify = false
  TOML

private INDEX_MD      = "# Hello\n"
private PAGE_TEMPLATE = "<html><body>{{ content }}</body></html>"

describe "Sass build integration" do
  it "compiles static scss entries to sibling css and drops raw sources" do
    build_site(
      SASS_CONFIG,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {
        "css/_vars.scss" => "$primary: #123456;",
        "css/style.scss" => "@use \"vars\";\n.app { color: vars.$primary; .nested { margin: 0; } }",
        "css/plain.css"  => ".plain { color: red; }",
      },
    ) do
      css = File.read("public/css/style.css")
      css.should contain(".app {\n  color: #123456;")
      css.should contain(".app .nested {")

      File.exists?("public/css/style.scss").should be_false
      File.exists?("public/css/_vars.scss").should be_false
      File.exists?("public/css/plain.css").should be_true
    end
  end

  it "minifies compiled output when [sass] minify is on" do
    config = SASS_CONFIG.sub("minify = false", "minify = true")
    build_site(
      config,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {"css/style.scss" => "$c: red;\n.a { color: $c; }"},
    ) do
      css = File.read("public/css/style.css")
      css.should contain(".a{color:red}")
    end
  end

  it "auto-includes a hidden Sass entry that the compiler publishes" do
    config = SASS_CONFIG + "\n\n" + <<-TOML
      [auto_includes]
      enabled = true
      dirs = ["css"]
      TOML
    build_site(
      config,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => "{{ auto_includes_css }}", "page.html" => "{{ auto_includes_css }}"},
      static_files: {
        "css/.theme/style.scss" => "@use 'vars'; .a { color: vars.$color; }",
        "css/.theme/_vars.scss" => "$color: red;",
        "css/.theme/style.css"  => ".a { color: blue; }",
      },
    ) do
      File.read("public/css/.theme/style.css").should contain("color: red;")
      html = File.read("public/index.html")
      html.scan(%r{/css/\.theme/style\.css}).size.should eq(1)
      html.should_not contain("_vars.css")
    end
  end

  it "reclaims cached files and directories that block compiled stylesheets" do
    build_site(
      SASS_CONFIG,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {
        "flat.css/old.txt" => "retired directory asset",
        "nested.css"       => "retired static file",
      },
      cache: true,
    ) do
      File.delete("static/flat.css/old.txt")
      Dir.delete("static/flat.css")
      File.write("static/flat.scss", "body { color: red; }")
      File.delete("static/nested.css")
      Dir.mkdir("static/nested.css")
      File.write("static/nested.css/style.scss", "p { color: blue; }")

      fresh_builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hook| fresh_builder.register(hook) }
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, parallel: false)
      fresh_builder.run(options).should be_true
      File.read("public/flat.css").should contain("color: red;")
      File.read("public/nested.css/style.css").should contain("color: blue;")
    end
  end

  it "keeps the compiled stylesheet during a failed rebuild with a static CSS sibling" do
    build_site(
      SASS_CONFIG,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {
        "css/style.scss" => "body { color: red; }",
        "css/style.css"  => "body { color: blue; }",
      },
    ) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", preserve_output: true)
      original = File.read("public/css/style.css")
      original.should contain("color: red;")

      File.write("static/css/style.scss", "@error 'broken stylesheet';")
      expect_raises(Hwaro::HwaroError, /broken stylesheet/) { builder.run(options) }
      File.read("public/css/style.css").should eq(original)

      File.delete("static/css/style.scss")
      builder.run(options).should be_true
      File.read("public/css/style.css").should eq("body { color: blue; }")
    end
  end

  {
    "directory" => {"style.scss", "public/style.css/local.txt", "public/style.css"},
    "file"      => {"css/style.scss", "public/css", "public/css/style.css"},
  }.each do |kind, (source, blocker, output)|
    it "keeps the cache and unrelated #{kind} contents across Sass build retries" do
      build_site(
        SASS_CONFIG,
        content_files: {"index.md" => INDEX_MD},
        template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
        static_files: {"keep.txt" => "published"},
        cache: true,
      ) do
        source = File.join("static", source)
        Dir.mkdir_p(File.dirname(source))
        File.write(source, "body { color: red; }")
        Dir.mkdir_p(File.dirname(blocker))
        File.write(blocker, "unrelated file")

        cache_path = Hwaro::Core::Build::Cache.path_for(serve_mode: false)
        previous_cache = File.read(cache_path)
        {false, true}.each do |full|
          builder = Hwaro::Core::Build::Builder.new
          Hwaro::Content::Hooks.all.each { |hook| builder.register(hook) }
          options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, full: full, parallel: false)
          error = expect_raises(Hwaro::HwaroError) { builder.run(options) }
          error.code.should eq(Hwaro::Errors::HWARO_E_IO)
          File.read(blocker).should eq("unrelated file")
          File.read(cache_path).should eq(previous_cache)
          error.message.not_nil!.should contain("Cannot publish Sass output")
        end

        File.delete(blocker)
        Dir.delete(File.dirname(blocker)) if kind == "directory"
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hook| builder.register(hook) }
        builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true)).should be_true
        File.read(output).should contain("color: red;")
      end
    end
  end

  it "keeps interpolated brace tokens in minified Sass custom property values" do
    config = SASS_CONFIG.sub("minify = false", "minify = true")
    source = <<-'SCSS'
      $width: 4px;
      .a { --payload: stage { width: #{$width}; } final; color: red; }
      SCSS
    build_site(
      config,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {"css/style.scss" => source},
    ) do
      File.read("public/css/style.css").should eq(".a{--payload: stage { width: 4px; } final;color:red}")
    end
  end

  it "copies raw scss verbatim when [sass] is disabled (back-compat)" do
    config = <<-TOML
      title = "No Sass"
      base_url = "https://example.com"
      TOML
    build_site(
      config,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {"css/style.scss" => "$c: red;\n.a { color: $c; }"},
    ) do
      File.exists?("public/css/style.css").should be_false
      File.read("public/css/style.scss").should contain("$c: red;")
    end
  end

  it "compiles scss entries referenced by asset bundles" do
    config = <<-TOML
      title = "Bundle"
      base_url = "https://example.com"

      [sass]
      enabled = true

      [assets]
      enabled = true
      minify = false
      fingerprint = false

      [[assets.bundles]]
      name = "main.css"
      files = ["css/style.scss", "css/extra.css"]
      TOML
    build_site(
      config,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {
        "css/style.scss" => "$c: blue;\n.a { color: $c; }",
        "css/extra.css"  => ".b { color: green; }",
      },
    ) do
      bundle = File.read("public/assets/main.css")
      bundle.should contain("color: blue;")
      bundle.should contain(".b { color: green; }")
      bundle.should_not contain("$c")
    end
  end

  it "concatenates bundle .scss entries verbatim when [sass] is disabled" do
    config = <<-TOML
      title = "Bundle Verbatim"
      base_url = "https://example.com"

      [assets]
      enabled = true
      minify = false
      fingerprint = false

      [[assets.bundles]]
      name = "main.css"
      files = ["css/style.scss"]
      TOML
    build_site(
      config,
      content_files: {"index.md" => INDEX_MD},
      template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
      static_files: {"css/style.scss" => "$c: blue;\n.a { color: $c; }"},
    ) do
      bundle = File.read("public/assets/main.css")
      bundle.should contain("$c: blue;") # raw passthrough, no compilation
    end
  end

  it "recompiles all entries when a partial changes (serve recompile path)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", SASS_CONFIG)
        FileUtils.mkdir_p("content")
        File.write("content/index.md", INDEX_MD)
        FileUtils.mkdir_p("templates")
        File.write("templates/index.html", PAGE_TEMPLATE)
        File.write("templates/page.html", PAGE_TEMPLATE)
        FileUtils.mkdir_p("static/css")
        File.write("static/css/_vars.scss", "$primary: #111111;")
        File.write("static/css/style.scss", "@use \"vars\";\n.app { color: vars.$primary; }")

        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |h| builder.register(h) }
        builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", verbose: false)).should be_true
        File.read("public/css/style.css").should contain("#111111")

        File.write("static/css/_vars.scss", "$primary: #222222;")
        builder.recompile_sass("public")
        File.read("public/css/style.css").should contain("#222222")

        # A removed entry's stale artifact is the compiled sibling, not the
        # never-published raw source.
        stale = builder.stale_outputs_for_removed(["static/css/style.scss"], "public")
        stale.should contain(File.join("public", "css", "style.css"))
      end
    end
  end

  it "fails the build with a located content error on invalid scss" do
    ex = expect_raises(Hwaro::HwaroError) do
      build_site(
        SASS_CONFIG,
        content_files: {"index.md" => INDEX_MD},
        template_files: {"index.html" => PAGE_TEMPLATE, "page.html" => PAGE_TEMPLATE},
        static_files: {"css/bad.scss" => ".a {\n  color: $missing;\n}"},
      ) { }
    end
    ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
    ex.message.not_nil!.should contain("bad.scss:2:")
    ex.message.not_nil!.should contain("undefined variable")
  end
end
