require "../support/build_helper"

# =============================================================================
# Strict broken internal links functional tests
#
# `[links] broken_internal = "error"` must fail the build with ONE
# aggregated classified error listing every unresolved @/ link, while the
# default "warn" mode keeps today's log-and-continue behavior.
# =============================================================================

private STRICT_LINKS_CONFIG = <<-TOML
  title = "Test Site"
  base_url = "http://localhost"

  [links]
  broken_internal = "error"
  TOML

describe "Strict internal links: error mode" do
  it "fails the build with one aggregated error listing every offender" do
    ex = expect_raises(Hwaro::HwaroError) do
      build_site(
        STRICT_LINKS_CONFIG,
        content_files: {
          "page.md"  => "---\ntitle: Page\n---\nSee [missing](@/nonexistent.md)",
          "other.md" => "---\ntitle: Other\n---\nAn [empty](@/) link",
        },
        template_files: {"page.html" => "{{ content }}"},
        parallel: true,
      ) { }
    end

    ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
    message = ex.message.not_nil!
    message.should contain("2 broken internal links")
    message.should contain("page.md → @/nonexistent.md (page not found)")
    message.should contain("other.md → @/ (empty link)")
    ex.hint.not_nil!.should contain(%([links] broken_internal = "warn"))
  end

  it "lists a repeated broken link once" do
    ex = expect_raises(Hwaro::HwaroError) do
      build_site(
        STRICT_LINKS_CONFIG,
        content_files: {
          "page.md" => "---\ntitle: Page\n---\n[one](@/nonexistent.md) and [two](@/nonexistent.md)",
        },
        template_files: {"page.html" => "{{ content }}"},
      ) { }
    end

    message = ex.message.not_nil!
    message.should contain("1 broken internal link")
    message.scan("page.md → @/nonexistent.md (page not found)").size.should eq(1)
  end

  it "catches a broken link that only ships via a render:false page's summary" do
    # The headless page never enters the render fan-out, but its
    # <!-- more --> summary is embedded by listings — the strict pass must
    # see the summary render too.
    ex = expect_raises(Hwaro::HwaroError) do
      build_site(
        STRICT_LINKS_CONFIG,
        content_files: {
          "posts/data.md" => "---\ntitle: Data\nrender: false\n---\nIntro [x](@/gone.md)\n<!-- more -->\nrest",
        },
        template_files: {"page.html" => "{{ content }}"},
      ) { }
    end
    ex.message.not_nil!.should contain("posts/data.md → @/gone.md (page not found)")
  end

  it "reports a broken summary link once for pages that also render" do
    ex = expect_raises(Hwaro::HwaroError) do
      build_site(
        STRICT_LINKS_CONFIG,
        content_files: {
          "page.md" => "---\ntitle: Page\n---\nIntro [x](@/gone.md)\n<!-- more -->\nbody",
        },
        template_files: {"page.html" => "{{ content }}"},
      ) { }
    end

    message = ex.message.not_nil!
    message.should contain("1 broken internal link")
    message.scan("page.md → @/gone.md (page not found)").size.should eq(1)
  end

  # The fast-start deferred fan-out is the one render pass that runs outside
  # the Render phase — it must surface strict-mode offenders too, or a
  # broken link in a non-priority page silently ships during `serve
  # --fast-start`. The server's deferred fiber rescues the raise and routes
  # it into the error overlay.
  it "raises from render_deferred when a deferred page has a broken link" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", STRICT_LINKS_CONFIG)
        FileUtils.mkdir_p("content")
        File.write("content/_index.md", "---\ntitle: Home\n---\nhome")
        File.write("content/recent.md", "---\ntitle: Recent\ndate: 2026-06-01\n---\nclean body")
        File.write("content/old-broken.md", "---\ntitle: Old\ndate: 2020-01-01\n---\nSee [missing](@/nope.md)")
        File.write("content/old-clean.md", "---\ntitle: Old Two\ndate: 2020-01-02\n---\nfine")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("templates/index.html", "{{ content }}")

        builder = Hwaro::Core::Build::Builder.new
        options = Hwaro::Config::Options::BuildOptions.new(
          output_dir: "public",
          parallel: false,
          fast_start: true,
          fast_start_count: 1,
        )

        # The priority pass (home + most recent post) is clean, so the
        # initial build succeeds and the broken page lands in the
        # deferred bucket.
        builder.run(options).should be_true
        builder.has_deferred_pages?.should be_true

        ex = expect_raises(Hwaro::HwaroError) do
          builder.render_deferred(options)
        end
        ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
        ex.message.not_nil!.should contain("old-broken.md → @/nope.md (page not found)")
      end
    end
  end

  it "does not flag resolvable links" do
    build_site(
      STRICT_LINKS_CONFIG,
      content_files: {
        "about.md" => "---\ntitle: About\n---\nAbout page",
        "page.md"  => "---\ntitle: Page\n---\nSee [About](@/about.md)",
      },
      template_files: {"page.html" => "{{ content }}"},
    ) do
      html = File.read("public/page/index.html")
      html.should contain("href=\"/about/\"")
    end
  end
end

describe "Strict internal links: warn mode (default)" do
  it "builds successfully and leaves the unresolved markup unchanged" do
    build_site(
      BASIC_CONFIG,
      content_files: {
        "page.md" => "---\ntitle: Page\n---\nSee [missing](@/nonexistent.md)",
      },
      template_files: {"page.html" => "{{ content }}"},
    ) do
      html = File.read("public/page/index.html")
      html.should contain("@/nonexistent.md")
    end
  end
end

private ANCHOR_LINKS_CONFIG = <<-TOML
  title = "Test Site"
  base_url = "http://localhost"

  [links]
  broken_anchors = "error"
  TOML

describe "Broken anchors" do
  it "fails the build listing every missing fragment, against the rendered ids" do
    ex = expect_raises(Hwaro::HwaroError) do
      build_site(
        ANCHOR_LINKS_CONFIG,
        content_files: {
          "a.md" => "---\ntitle: A\n---\n# Hello\n\n[ok](#hello) [bad](#nope) [x](@/b.md#there) [y](@/b.md#missing) [t](#top) [fn][^1]\n\n[^1]: note\n",
          "b.md" => "---\ntitle: B\n---\n## There\n",
        },
        template_files: {"page.html" => "{{ content }}"},
        parallel: true,
      ) { }
    end

    ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
    message = ex.message.not_nil!
    message.should contain("2 broken anchors")
    message.should contain(%(a.md → #nope → missing id "nope"))
    message.should contain(%(a.md → @/b.md#missing → missing id "missing"))
  end

  it "accepts ids that only the template emits" do
    build_site(
      ANCHOR_LINKS_CONFIG,
      content_files: {
        "a.md" => "---\ntitle: A\n---\n[c](#comments) [b](@/b.md#footer)",
        "b.md" => "---\ntitle: B\n---\nBody",
      },
      template_files: {"page.html" => %(<div id="comments"></div>{{ content }}<footer id=footer></footer>)},
    ) { }
  end

  it "only warns in warn mode" do
    log = with_captured_log do
      build_site(
        ANCHOR_LINKS_CONFIG.sub(%("error"), %("warn")),
        content_files: {"a.md" => "---\ntitle: A\n---\n[bad](#nope)"},
        template_files: {"page.html" => "{{ content }}"},
      ) { File.exists?("public/a/index.html").should be_true }
    end
    log.should contain(%(Broken anchor: a.md → #nope → missing id "nope"))
  end

  it "is not checked by default" do
    log = with_captured_log do
      build_site(
        BASIC_CONFIG,
        content_files: {"a.md" => "---\ntitle: A\n---\n[bad](#nope)"},
        template_files: {"page.html" => "{{ content }}"},
      ) { }
    end
    log.should_not contain("Broken anchor")
  end

  it "reads a target the warm --cache build skipped from disk" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", ANCHOR_LINKS_CONFIG)
        Dir.mkdir_p("content")
        Dir.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/a.md", "---\ntitle: A\n---\n[x](@/b.md#there)")
        File.write("content/b.md", "---\ntitle: B\n---\n## There\n")
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true)
        Hwaro::Core::Build::Builder.new.run(options)

        # Only a.md re-renders; b.md's ids come from its output file.
        File.write("content/a.md", "---\ntitle: A\n---\n[x](@/b.md#there) again")
        Hwaro::Core::Build::Builder.new.run(options)
      end
    end
  end

  # Anchor links are collected by a page's content pass; a warm `--stream`
  # build skipped that pass for cached pages unless search or feeds read the
  # content back, so a link on one went unchecked.
  it "checks a cached page's links on a warm --stream --cache build" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", ANCHOR_LINKS_CONFIG)
        Dir.mkdir_p("content")
        Dir.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/a.md", "---\ntitle: A\n---\n[x](@/b.md#real)")
        File.write("content/b.md", "---\ntitle: B\n---\n## Real\n")
        backdate_cache_input("content/b.md")
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, stream: true)
        Hwaro::Core::Build::Builder.new.run(options)

        File.write("content/b.md", "---\ntitle: B\n---\n## Renamed\n")
        ex = expect_raises(Hwaro::HwaroError) { Hwaro::Core::Build::Builder.new.run(options) }
        ex.message.not_nil!.should contain(%(a.md → @/b.md#real → missing id "real"))
      end
    end
  end

  {false, true}.each do |stream|
    it "still reports broken anchors when every page is a cache hit (stream=#{stream})" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", ANCHOR_LINKS_CONFIG.sub(%("error"), %("warn")))
          Dir.mkdir_p("content")
          Dir.mkdir_p("templates")
          File.write("templates/page.html", "{{ content }}")
          File.write("content/a.md", "[bad](#nope)")
          options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, stream: stream)
          Hwaro::Core::Build::Builder.new.run(options).should be_true

          warm = Hwaro::Core::Build::Builder.new
          log = with_captured_log { warm.run(options).should be_true }
          warm.context.not_nil!.stats.cache_hits.should eq(1)
          log.should contain(%(Broken anchor: a.md → #nope → missing id "nope"))
        end
      end
    end
  end

  it "ignores data-href attributes" do
    build_site(
      ANCHOR_LINKS_CONFIG,
      content_files: {"a.md" => %(---\ntitle: A\n---\n<a data-href="#data-attr">x</a>)},
      template_files: {"page.html" => "{{ content }}"},
    ) { }
  end

  # A fast-start priority page linking into a deferred page: the target has
  # no output yet at the priority check, so the link must be re-checked by
  # render_deferred instead of being dropped.
  it "checks priority-page links to deferred targets in render_deferred" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", ANCHOR_LINKS_CONFIG)
        FileUtils.mkdir_p("content")
        File.write("content/_index.md", "---\ntitle: Home\n---\nhome")
        File.write("content/recent.md", "---\ntitle: Recent\ndate: 2026-06-01\n---\n[old](@/old.md#missing) [ok](@/old.md#there)")
        File.write("content/old.md", "---\ntitle: Old\ndate: 2020-01-01\n---\n## There\n")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("templates/index.html", "{{ content }}")

        builder = Hwaro::Core::Build::Builder.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, fast_start: true, fast_start_count: 1)
        builder.run(options).should be_true
        builder.has_deferred_pages?.should be_true

        ex = expect_raises(Hwaro::HwaroError) { builder.render_deferred(options) }
        ex.message.not_nil!.should contain(%(recent.md → @/old.md#missing → missing id "missing"))
        ex.message.not_nil!.should_not contain("#there")
      end
    end
  end
end
