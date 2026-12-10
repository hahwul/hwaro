require "../support/build_helper"

describe "section reading views" do
  it "combines ordered pages, keeps language boundaries, and rebases fragments and assets" do
    config = <<-TOML
      title = "Guide"
      base_url = "https://example.org/repo"
      default_language = "en"
      [languages.en]
      [languages.ko]
      [outputs]
      print_sections = ["guide"]
      TOML
    pages = {
      "guide/_index.md"        => %(+++\ntitle = "Guide"\nsort_by = "weight"\n+++\nWelcome.),
      "guide/_index.ko.md"     => %(+++\ntitle = "안내서"\n+++\n한국어 안내.),
      "guide/first/index.md"   => %(+++\ntitle = "First"\nweight = 1\n+++\n## Setup\n[Next](@/guide/second.md#setup) [Here](#setup) ![Image](cover.png)),
      "guide/second.md"        => %(+++\ntitle = "Second"\nweight = 2\n+++\n## Setup\n[Back](../first/#setup) [absolute](https://example.org/repo/guide/first/#setup) [outside](/other/#headline) [layout](#only-layout)\n\n<!-- <div id="only-layout"></div> -->\n<svg><rect fill="url(#paint)"></rect><linearGradient id="paint"></linearGradient></svg>),
      "guide/korean.ko.md"     => %(+++\ntitle = "한국어 글"\n+++\n한국어 본문.),
      "guide/bounce/_index.md" => %(+++\ntitle = "Bounce"\nredirect_to = "@/guide/bounce/child.md"\nweight = 4\n+++\n),
      "guide/bounce/child.md"  => %(+++\ntitle = "Redirect child"\n+++\nPublished below a redirect.),
      "guide/sub/_index.md"    => %(+++\ntitle = "Subsection"\nweight = 3\n+++\nSubsection introduction.),
      "guide/sub/fourth.md"    => %(+++\ntitle = "Fourth"\n+++\nNested chapter.),
      "guide/draft.md"         => %(+++\ntitle = "Draft should stay out"\ndraft = true\n+++\n),
      "guide/redirect.md"      => %(+++\ntitle = "Redirect should stay out"\nredirect_to = "/other/"\n+++\n),
      "guide/headless.md"      => %(+++\ntitle = "Headless should stay out"\nrender = false\n+++\n),
      "other.md"               => %(+++\ntitle = "Unrelated should stay out"\n+++\n## Headline),
    }

    build_site(config, pages, cache: true, stream: true) do |_, builder|
      path = "public/guide/print.html"
      cold = File.read(path)
      cold.should contain("<h1>Guide</h1>")
      cold.should contain(%(id="chapter-2-setup"))
      cold.should contain(%(id="chapter-3-setup"))
      cold.should contain(%(href="#chapter-2-setup">Here))
      cold.should contain(%(href="#chapter-3-setup">Next))
      cold.should contain(%(href="#chapter-2-setup">Back))
      cold.should contain(%(href="#chapter-2-setup">absolute))
      cold.should contain(%(href="/repo/guide/second/#only-layout">layout))
      cold.should contain(%q(fill="url(#chapter-3-paint)"))
      cold.should contain(%(src="/repo/guide/first/cover.png"))
      cold.should contain(%(href="/repo/other/#headline"))
      cold.index!("<h2>First</h2>").should be < cold.index!("<h2>Second</h2>")
      cold.should contain("Nested chapter.")
      cold.should contain("Published below a redirect.")
      cold.should_not contain("should stay out")
      cold.should_not contain("한국어")
      korean = File.read("public/ko/guide/print.html")
      korean.should contain("한국어 본문")
      korean.should_not contain("Nested chapter")
      File.read("public/guide/first/index.html").should contain(%(id="setup"))
      File.exists?("public/print.html").should be_false

      options = Hwaro::Config::Options::BuildOptions.new(cache: true, stream: true)
      File.delete(path)
      builder.run(options).should be_true
      File.read(path).should eq(cold)

      File.write("content/guide/second.md", pages["guide/second.md"] + "\n\nAn updated chapter.")
      builder.run(options).should be_true
      File.read(path).should contain("An updated chapter.")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.select(&.kind.==("reading")).map(&.url).should eq(%w[/guide/print.html /ko/guide/print.html])

      File.write("config.toml", config.sub(%(print_sections = ["guide"]), "print_sections = []"))
      Hwaro::Core::Build::Builder.new.run(options).should be_true
      File.exists?(path).should be_false
      File.exists?("public/ko/guide/print.html").should be_false
    end
  end

  it "keeps form and datalist references within their own chapter" do
    config = BASIC_CONFIG + "\n[outputs]\nprint_sections = [\"guide\"]\n"
    body = <<-HTML
      <form id="settings"></form>
      <datalist id="sizes"><option value="Small"></datalist>
      <input form="settings" list="sizes">
      <input form="layout-form" list="layout-sizes">
      HTML
    pages = {
      "guide/_index.md" => %(+++\ntitle = "Guide"\n+++\nIntro.),
      "guide/first.md"  => %(+++\ntitle = "First"\n+++\n#{body}),
      "guide/second.md" => %(+++\ntitle = "Second"\n+++\n#{body}),
    }
    build_site(config, pages) do |_, _|
      reading = File.read("public/guide/print.html")
      (2..3).each do |chapter|
        reading.should contain(%(id="chapter-#{chapter}-settings"))
        reading.should contain(%(id="chapter-#{chapter}-sizes"))
        reading.should contain(%(<input form="chapter-#{chapter}-settings" list="chapter-#{chapter}-sizes">))
      end
      reading.should contain(%(<input form="layout-form" list="layout-sizes">))
      File.read("public/guide/first/index.html").should contain(%(<input form="settings" list="sizes">))
    end
  end

  it "omits a reading route claimed by a configured asset bundle" do
    config = BASIC_CONFIG + <<-TOML

      [outputs]
      print_sections = ["guide"]

      [assets]
      enabled = true
      output_dir = "guide"
      fingerprint = false
      [[assets.bundles]]
      name = "print.html"
      files = ["manual.txt"]
      TOML
    pages = {"guide/_index.md" => %(+++\ntitle = "Guide"\n+++\nIntroduction.)}
    build_site(config, pages, static_files: {"manual.txt" => "Bundle bytes"}) do |_, _|
      File.read("public/guide/print.html").should eq("Bundle bytes")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.none?(&.kind.==("reading")).should be_true
    end
  end

  it "keeps a reading route when an index with the same filename has no entries" do
    config = BASIC_CONFIG + <<-TOML

      [outputs]
      print_sections = [""]

      [search]
      enabled = true
      filename = "print.html"
      TOML
    pages = {"_index.md" => %(+++\ntitle = "Guide"\nin_search_index = false\n+++\nIntroduction.)}
    build_site(config, pages) do |_, _|
      File.read("public/print.html").should contain("Introduction.")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.any? { |route| route.url == "/print.html" && route.kind == "reading" }.should be_true
    end
  end

  it "keeps the latest and archived version at their own public reading URLs" do
    config = BASIC_CONFIG + <<-TOML

      [outputs]
      print_sections = ["docs/v1", "docs/v2"]

      [versions]
      latest_at_root = true

      [[versions.list]]
      name = "v2"
      path = "docs/v2"
      latest = true

      [[versions.list]]
      name = "v1"
      path = "docs/v1"
      TOML
    pages = {
      "docs/v1/_index.md" => %(+++\ntitle = "Version One"\n+++\n),
      "docs/v1/setup.md"  => %(+++\ntitle = "Setup"\n+++\nArchived instructions.),
      "docs/v2/_index.md" => %(+++\ntitle = "Version Two"\n+++\n),
      "docs/v2/setup.md"  => %(+++\ntitle = "Setup"\n+++\nCurrent instructions. [Archive](@/docs/v1/setup.md)),
    }
    build_site(config, pages) do
      latest = File.read("public/docs/print.html")
      archived = File.read("public/docs/v1/print.html")
      latest.should contain("Current instructions.")
      latest.should_not contain("Archived instructions.")
      latest.should contain(%(href="/docs/v1/setup/"))
      archived.should contain("Archived instructions.")
      archived.should_not contain("Current instructions.")
    end
  end

  it "reserves directories only for static files that the build publishes" do
    config = BASIC_CONFIG + "\n[outputs]\nprint_sections = [\"guide\"]\n"
    pages = {"guide/_index.md" => %(+++\ntitle = "Guide"\n+++\nSection introduction.)}
    asset = "guide/print.html/assets/manual.txt"
    exclusions = "\n[static]\nexclude = [\"guide/print.html/**\"]\n"

    build_site(config + exclusions, pages, static_files: {asset => "Manual"}) do |_, builder|
      File.read("public/guide/print.html").should contain("Section introduction.")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.any? { |route| route.url == "/guide/print.html" && route.kind == "reading" }.should be_true

      File.write("config.toml", config)
      builder.run(Hwaro::Config::Options::BuildOptions.new).should be_true
      File.read(File.join("public", asset)).should eq("Manual")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.none?(&.kind.==("reading")).should be_true
    end
  end

  it "allows a dedicated template and preserves a route claimed by a page alias" do
    config = BASIC_CONFIG + "\n[outputs]\nprint_sections = [\"guide\"]\n"
    pages = {
      "guide/_index.md" => %(+++\ntitle = "Guide"\n+++\n),
      "guide/first.md"  => %(+++\ntitle = "First"\n+++\nRead this chapter.),
    }
    templates = {
      "section.print.html" => "<html><body><div id='custom-layout'>{{ content }}</div></body></html>",
    }
    build_site(config, pages, templates, cache: true) do |_, builder|
      path = "public/guide/print.html"
      File.read(path).should contain("custom-layout")

      File.write("content/guide/first.md", %(+++\ntitle = "First"\naliases = ["/guide/print.html"]\n+++\n))
      builder.run(Hwaro::Config::Options::BuildOptions.new(cache: true)).should be_true
      File.read(path).should contain("http-equiv=\"refresh\"")
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new)
      routes.find!(&.url.==("/guide/print.html")).kind.should eq("alias")

      options = Hwaro::Config::Options::BuildOptions.new(cache: true)
      builder.run(options).should be_true
      File.read(path).should contain("http-equiv=\"refresh\"")

      File.write("content/guide/first.md", pages["guide/first.md"])
      builder.run(options).should be_true
      File.read(path).should contain("Read this chapter.")
      File.read(path).should_not contain("http-equiv=\"refresh\"")
    end
  end
  it "reclaims a former alias directory when writing a reading view" do
    config = BASIC_CONFIG + "\n[outputs]\nprint_sections = [\"guide\"]\n"
    pages = {
      "guide/_index.md" => %(+++\ntitle = "Guide"\n+++\nSection introduction.),
      "guide/first.md"  => %(+++\ntitle = "First"\naliases = ["/guide/print.html/old/"]\n+++\n),
    }
    build_site(config, pages, cache: true) do |_, builder|
      path = "public/guide/print.html"
      File.read(File.join(path, "old/index.html")).should contain("http-equiv=\"refresh\"")

      File.delete("content/guide/first.md")
      builder.run(Hwaro::Config::Options::BuildOptions.new(cache: true)).should be_true
      File.read(path).should contain("Section introduction.")
    end
  end
end
