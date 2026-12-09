require "../../../spec_helper"
require "../../../support/build_helper"

module Hwaro
  module Core
    module Build
      class Builder
        def test_forget_derived_outputs
          @page_derived_mutex.synchronize { @rendered_derived_outputs.clear }
        end
      end
    end
  end
end

private COPY_CONFIG = <<-TOML
  title = "T"
  base_url = "http://localhost"

  [markdown_source]
  enabled = true
  mode = "copy"

  [[content.generate]]
  source = "products.items"
  section = "blog"
  slug = "id"
  title = "name"
  TOML

private PAGE_TEMPLATE = "[{{ page.path }}|{{ page.source_url }}]"

private SECTION_TEMPLATE = <<-HTML
  [{{ page.path }}|{{ page.source_url }}]
  {% for p in section.pages %}({{ p.path }}|{{ p.source_url }}){% endfor %}
  HTML

private HELLO = "+++\ntitle = \"Hello\"\n+++\nHello body\n"

private def source_files
  {
    "index.md"       => "+++\ntitle = \"Home\"\n+++\nHome\n",
    "blog/_index.md" => "+++\ntitle = \"Blog\"\n+++\nBlog\n",
    "blog/hello.md"  => HELLO,
    "blog/wip.md"    => "+++\ntitle = \"Wip\"\ndraft = true\n+++\nDraft body\n",
  }
end

private def source_templates
  {"page.html" => PAGE_TEMPLATE, "section.html" => SECTION_TEMPLATE}
end

private def source_data
  {"products.json" => %({"items":[{"id":"pen","name":"Pen"}]})}
end

describe "[markdown_source] build" do
  it "copies published Markdown beside the HTML and leaves drafts and generated pages out" do
    build_site(COPY_CONFIG, content_files: source_files, template_files: source_templates,
      data_files: source_data, drafts: true) do
      File.read("public/blog/hello/index.md").should eq(File.read("content/blog/hello.md"))
      File.read("public/blog/index.md").should eq(File.read("content/blog/_index.md"))
      File.read("public/index.md").should eq(File.read("content/index.md"))

      File.read("public/blog/hello/index.html").should contain("[blog/hello.md|/blog/hello/index.md]")
      File.read("public/index.html").should contain("[index.md|/index.md]")
      File.read("public/blog/index.html").should contain("[blog/_index.md|/blog/index.md]")
      File.read("public/blog/index.html").should contain("(blog/hello.md|/blog/hello/index.md)")

      File.read("public/blog/wip/index.html").should contain("[blog/wip.md|]")
      File.exists?("public/blog/wip/index.md").should be_false

      File.read("public/blog/pen/index.html").should contain("[blog/pen.md|]")
      File.exists?("public/blog/pen/index.md").should be_false
    end
  end

  it "explains the page layout only for the page route or authored source path" do
    pages = {"blog/hello.md" => HELLO}
    build_site(COPY_CONFIG, content_files: pages, template_files: source_templates, data_files: source_data) do
      options = Hwaro::Config::Options::BuildOptions.new
      expect_raises(Hwaro::HwaroError, "copied Markdown source") do
        Hwaro::Core::Build::Builder.new.explain_template("/blog/hello/index.md", options)
      end
      ["/blog/hello/", "content/blog/hello.md"].each do |location|
        report = Hwaro::Core::Build::Builder.new.explain_template(location, options)
        report.selected.not_nil!.name.should eq("page")
      end
    end
  end

  it "gives page and alias directories priority over a copied source" do
    pages = {
      "blog/hello.md" => HELLO,
      "z-child.md"    => %(+++\ntitle = "Child"\npath = "/blog/hello/index.md/"\n+++\nChild body.),
      "blog/other.md" => HELLO,
      "z-alias.md"    => %(+++\ntitle = "Alias owner"\naliases = ["/blog/other/index.md/old/"]\n+++\n),
    }
    build_site(COPY_CONFIG, content_files: pages, template_files: source_templates, data_files: source_data) do
      File.read("public/blog/hello/index.md/index.html").should contain("z-child.md")
      File.read("public/blog/other/index.md/old/index.html").should contain("http-equiv=\"refresh\"")
      File.read("public/blog/hello/index.html").should contain("[blog/hello.md|]")
      File.read("public/blog/other/index.html").should contain("[blog/other.md|]")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.none? { |route| route.kind == "source" && route.url == "/blog/hello/index.md" }.should be_true
    end
  end

  it "reserves directories used by raw files and nested pagination paths" do
    pages = {
      "blog/_index.md"                => %(+++\ntitle = "Blog"\npaginate = 1\npaginate_path = "index.md/archive"\n+++\n),
      "blog/hello.md"                 => HELLO,
      "blog/hello/index.md/meta.json" => %({"format":"raw"}),
      "blog/other.md"                 => HELLO,
    }
    build_site(COPY_CONFIG, content_files: pages, template_files: source_templates, data_files: source_data) do
      File.file?("public/blog/index.md/archive/2/index.html").should be_true
      File.file?("public/blog/hello/index.md/meta.json").should be_true
      File.read("public/blog/index.html").should contain("[blog/_index.md|]")
      File.read("public/blog/hello/index.html").should contain("[blog/hello.md|]")
      urls = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      copied = urls.select(&.kind.==("source")).map(&.url)
      copied.should_not contain("/blog/index.md")
      copied.should_not contain("/blog/hello/index.md")
    end
  end

  it "keeps bundle outputs and Markdown source links consistent across cached builds" do
    config = COPY_CONFIG + <<-TOML

      [assets]
      enabled = true
      output_dir = "blog"
      fingerprint = false
      [[assets.bundles]]
      name = "index.md"
      files = ["manual.txt"]
      TOML
    pages = {"blog/_index.md" => HELLO}
    build_site(config, content_files: pages, template_files: source_templates,
      data_files: source_data, static_files: {"manual.txt" => "Bundle bytes"}, cache: true) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(cache: true)
      2.times do
        File.read("public/blog/index.md").should eq("Bundle bytes")
        File.read("public/blog/index.html").should contain("[blog/_index.md|]")
        routes = Hwaro::Core::Build::Builder.new.plan_urls(options)
        routes.none? { |route| route.url == "/blog/index.md" }.should be_true
        builder.run(options).should be_true
      end

      File.delete("static/manual.txt")
      builder.run(options).should be_true
      File.read("public/blog/index.md").should eq(HELLO)
      File.read("public/blog/index.html").should contain("[blog/_index.md|/blog/index.md]")
    end
  end

  it "lets a serve rebuild replace a copied source with a bundle directory" do
    config = BASIC_CONFIG + <<-TOML

      [markdown_source]
      enabled = true

      [assets]
      enabled = true
      output_dir = "blog"
      fingerprint = false
      [[assets.bundles]]
      name = "index.md/manual.txt"
      files = ["manual.txt"]
      TOML
    build_site(config, content_files: {"blog/_index.md" => HELLO}, template_files: source_templates,
      static_files: {"manual.txt" => ""}, cache: true) do |_, builder|
      path = "public/blog/index.md"
      File.read(path).should eq(HELLO)

      options = Hwaro::Config::Options::BuildOptions.new(cache: true, serve_mode: true, preserve_output: true)
      names = ["index.md"]
      names << "INDEX.MD" if Hwaro::Utils::PathUtils.case_folding_fs?(Dir.current)
      names.each do |name|
        File.write("config.toml", config.sub("index.md/manual.txt", "#{name}/manual.txt"))
        File.write("static/manual.txt", "Bundle bytes")
        builder.run(options).should be_true
        File.read(File.join(path, "manual.txt")).should eq("Bundle bytes")
        File.read("public/blog/index.html").should contain("[blog/_index.md|]")

        File.write("static/manual.txt", "")
        builder.run(options).should be_true
        File.read(path).should eq(HELLO)
      end
    end
  end

  it "gives a generated index priority and publishes the source when the index becomes empty" do
    config = BASIC_CONFIG + "\n[markdown_source]\nenabled = true\n[search]\nenabled = true\nfilename = \"index.md\"\n"
    pages = {"index.md" => HELLO}
    build_site(config, content_files: pages, template_files: source_templates, cache: true) do |_, builder|
      File.read("public/index.html").should contain("[index.md|]")
      JSON.parse(File.read("public/index.md")).as_a.should_not be_empty
      options = Hwaro::Config::Options::BuildOptions.new(cache: true)
      Hwaro::Core::Build::Builder.new.plan_urls(options).none? { |route| route.url == "/index.md" }.should be_true

      File.write("content/index.md", HELLO.sub(%(title = "Hello"), %(title = "Hello"\nin_search_index = false)))
      builder.run(options).should be_true
      File.read("public/index.html").should contain("[index.md|/index.md]")
      File.read("public/index.md").should eq(File.read("content/index.md"))
      Hwaro::Core::Build::Builder.new.plan_urls(options).any? { |route| route.url == "/index.md" && route.kind == "source" }.should be_true
    end
  end

  it "reserves directories used by published Sass outputs in the build and URL plan" do
    config = BASIC_CONFIG + <<-TOML

      [markdown_source]
      enabled = true

      [outputs]
      print_sections = ["blog"]

      [sass]
      enabled = true
      TOML
    static = {
      "blog/index.md/style.scss"   => "p { color: red; }",
      "blog/print.html/style.scss" => "p { color: blue; }",
    }
    build_site(config, content_files: {"blog/_index.md" => HELLO}, template_files: source_templates, static_files: static) do
      File.read("public/blog/index.md/style.css").should contain("color:red")
      File.read("public/blog/print.html/style.css").should contain("color:blue")
      File.read("public/blog/index.html").should contain("[blog/_index.md|]")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.none? { |route| route.url.in?("/blog/index.md", "/blog/print.html") }.should be_true
    end
  end

  it "handles a custom taxonomy taking and releasing the copy's path" do
    config = COPY_CONFIG + %Q(\n[[taxonomies]]\nname = "guide/index.md"\n)
    page = %(+++\ntitle = "Guide"\n"guide/index.md" = ["Spring"]\n+++\n)
    build_site(COPY_CONFIG, content_files: {"guide.md" => page}, template_files: source_templates, data_files: source_data) do |_, builder|
      source = "public/guide/index.md"
      File.read(source).should eq(page)
      File.write("config.toml", config)
      options = Hwaro::Config::Options::BuildOptions.new(preserve_output: true)
      builder.run(options).should be_true
      File.file?(File.join(source, "spring/index.html")).should be_true
      File.read("public/guide/index.html").should contain("[guide.md|]")
      urls = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      urls.none? { |route| route.kind == "source" && route.url == "/guide/index.md" }.should be_true

      File.write("config.toml", COPY_CONFIG)
      builder.run(options).should be_true
      File.read(source).should eq(page)
      File.read("public/guide/index.html").should contain("[guide.md|/guide/index.md]")
    end
  end

  it "reserves a decoded taxonomy directory on cold and cached builds" do
    name = "guide/%69ndex.md"
    config = COPY_CONFIG + "\n[[taxonomies]]\nname = \"#{name}\"\n"
    page = %(+++\ntitle = "Guide"\n"#{name}" = ["Spring"]\n+++\n)
    path = "public/guide/index.md"
    build_site(config, content_files: {"guide.md" => page}, template_files: source_templates,
      data_files: source_data, cache: true) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(cache: true)
      File.file?(File.join(path, "index.html")).should be_true
      File.read("public/guide/index.html").should contain("[guide.md|]")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(options)
      routes.none? { |route| route.kind == "source" && route.url == "/guide/index.md" }.should be_true

      File.write("config.toml", COPY_CONFIG)
      builder.run(options).should be_true
      File.read(path).should eq(page)

      File.write("config.toml", config)
      builder.run(options).should be_true
      File.file?(File.join(path, "index.html")).should be_true
      File.read("public/guide/index.html").should contain("[guide.md|]")
    end
  end

  it "reserves the language directory of a published taxonomy" do
    config = BASIC_CONFIG + <<-TOML

      default_language = "en"
      [languages.en]
      [languages."index.md"]
      [[taxonomies]]
      name = "tags"
      [markdown_source]
      enabled = true
      TOML
    build_site(config, content_files: {"index.md" => HELLO}, template_files: source_templates) do
      File.file?("public/index.md/tags/index.html").should be_true
      File.read("public/index.html").should contain("[index.md|]")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.none? { |route| route.kind == "source" && route.url == "/index.md" }.should be_true
    end
  end

  it "exposes the same source URL to summary shortcodes as to the page layout" do
    pages = {
      "blog/hello.md" => HELLO + %(\n{{ source_link() }}\n\n<!-- more -->\n\nRemainder.),
      "z-child.md"    => %(+++\ntitle = "Child"\npath = "/blog/hello/index.md/"\n+++\n),
    }
    templates = {
      "page.html"                   => "<article>{{ page.summary | safe }}</article>",
      "shortcodes/source_link.html" => "<strong>Source: [{{ page.source_url }}]</strong>",
    }
    build_site(COPY_CONFIG, content_files: pages, template_files: templates, data_files: source_data) do
      html = File.read("public/blog/hello/index.html")
      html.should contain("<strong>Source: []</strong>")
      html.should_not contain("/blog/hello/index.md")
    end
  end

  it "updates cached source links as another page takes and releases the directory" do
    source_path = "public/blog/hello/index.md"
    html_path = "public/blog/hello/index.html"
    content_path = "content/z-child.md"
    build_site(COPY_CONFIG, content_files: {"blog/hello.md" => HELLO}, template_files: source_templates, data_files: source_data, cache: true) do
      File.read(source_path).should eq(HELLO)
      File.write(content_path, %(+++\ntitle = "Child"\npath = "/blog/hello/index.md/"\n+++\n))
      options = Hwaro::Config::Options::BuildOptions.new(cache: true)

      Hwaro::Core::Build::Builder.new.run(options).should be_true
      File.file?(File.join(source_path, "index.html")).should be_true
      File.read(html_path).should contain("[blog/hello.md|]")

      File.delete(content_path)
      routes = Hwaro::Core::Build::Builder.new.plan_urls(options)
      routes.any? { |route| route.kind == "source" && route.url == "/blog/hello/index.md" }.should be_true
      Hwaro::Core::Build::Builder.new.run(options).should be_true
      File.read(source_path).should eq(HELLO)
      File.read(html_path).should contain("[blog/hello.md|/blog/hello/index.md]")
    end
  end

  it "links the repository URL and writes no index.md" do
    config = <<-TOML
      title = "T"
      base_url = "http://localhost"

      [markdown_source]
      enabled = true
      mode = "repository"
      repository = "https://github.com/user/repo/blob/main/content"
      TOML
    build_site(config, content_files: {"blog/hello.md" => HELLO}, template_files: source_templates) do
      File.read("public/blog/hello/index.html").should contain(
        "[blog/hello.md|https://github.com/user/repo/blob/main/content/blog/hello.md]"
      )
      File.exists?("public/blog/hello/index.md").should be_false
    end
  end

  it "does not publish a symlink whose target leaves the project" do
    Dir.mktmpdir do |root|
      project = File.join(root, "site")
      Dir.mkdir_p(File.join(project, "content", "blog"))
      Dir.mkdir_p(File.join(project, "templates"))
      File.write(File.join(project, "config.toml"), <<-TOML)
        title = "T"
        base_url = "http://localhost"

        [markdown_source]
        enabled = true
        mode = "copy"
        TOML
      real = File.join(project, "content", "blog", "real.md")
      File.write(real, HELLO)
      File.symlink("real.md", File.join(project, "content", "blog", "alias.md"))
      secret = File.join(root, "secret.md")
      File.write(secret, "+++\ntitle = \"Secret\"\n+++\nSECRET\n")
      File.symlink(secret, File.join(project, "content", "leak.md"))
      File.write(File.join(project, "templates", "page.html"), PAGE_TEMPLATE)
      File.write(File.join(project, "templates", "section.html"), SECTION_TEMPLATE)

      Dir.cd(project) do
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hook| builder.register(hook) }
        builder.run(Hwaro::Config::Options::BuildOptions.new(
          output_dir: "public", highlight: false, parallel: false,
        )).should be_true

        File.read("public/blog/alias/index.md").should eq(File.read("content/blog/real.md"))
        File.read("public/blog/alias/index.html").should contain("[blog/alias.md|/blog/alias/index.md]")
        File.exists?("public/leak/index.md").should be_false
        File.exists?("public/leak/index.html").should be_false
        Dir.glob("public/**/*").none? { |path| File.file?(path) && File.read(path).includes?("SECRET") }.should be_true
      end
    end
  end

  it "removes a previously copied index.md when a cached rebuild turns the feature off" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          title = "T"
          base_url = "http://localhost"

          [markdown_source]
          enabled = true
          TOML
        FileUtils.mkdir_p("content/blog")
        FileUtils.mkdir_p("templates")
        File.write("content/blog/hello.md", HELLO)
        File.write("templates/page.html", PAGE_TEMPLATE)

        source_build
        File.read("public/blog/hello/index.md").should eq(HELLO)

        File.write("content/blog/hello.md", "+++\ntitle = \"Hello\"\n+++\nHello edited\n")
        source_build
        File.read("public/blog/hello/index.md").should eq("+++\ntitle = \"Hello\"\n+++\nHello edited\n")

        File.write("config.toml", <<-TOML)
          title = "T"
          base_url = "http://localhost"

          [markdown_source]
          enabled = false
          TOML
        source_build
        File.exists?("public/blog/hello/index.md").should be_false
        File.exists?("public/blog/hello/index.html").should be_true
      end
    end
  end

  it "removes a copied index.md when a cache-hit page leaves a serve session" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          title = "T"
          base_url = "http://localhost"

          [markdown_source]
          enabled = true
          TOML
        FileUtils.mkdir_p("content/blog")
        FileUtils.mkdir_p("templates")
        File.write("content/blog/hello.md", HELLO)
        File.write("content/about.md", "+++\ntitle = \"About\"\n+++\nAbout\n")
        File.write("templates/page.html", PAGE_TEMPLATE)

        builder, options = source_serve
        File.exists?("public/blog/hello/index.md").should be_true
        File.exists?("public/about/index.md").should be_true
        # A warm `serve --cache` start does not render unchanged pages, so
        # this session never recorded the copies. The next edit still has
        # to delete them.
        builder.test_forget_derived_outputs

        File.write("content/blog/hello.md", "+++\ntitle = \"Hello\"\ndraft = true\n+++\nHello body\n")
        File.write("content/about.md", "+++\ntitle = \"About\"\nrender = false\n+++\nAbout\n")
        builder.run_incremental(["content/blog/hello.md", "content/about.md"], options).should be_true

        File.exists?("public/blog/hello/index.md").should be_false
        File.exists?("public/blog/hello/index.html").should be_false
        File.exists?("public/about/index.md").should be_false
        File.exists?("public/about/index.html").should be_false
      end
    end
  end
end

private def source_build
  builder = Hwaro::Core::Build::Builder.new
  Hwaro::Content::Hooks.all.each { |hook| builder.register(hook) }
  builder.run(Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public", cache: true, highlight: false, parallel: false,
  )).should be_true
end

private def source_serve
  options = Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public", cache: true, highlight: false, parallel: false,
  )
  options.serve_mode = true
  options.preserve_output = true
  builder = Hwaro::Core::Build::Builder.new
  Hwaro::Content::Hooks.all.each { |hook| builder.register(hook) }
  builder.run(options).should be_true
  {builder, options}
end
