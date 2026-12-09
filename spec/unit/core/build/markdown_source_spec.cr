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
