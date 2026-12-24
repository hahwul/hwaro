require "../../../../support/build_helper"
require "../../../../../src/core/build/builder"
require "../../../../../src/content/hooks"

private alias ServeCache = Hwaro::Core::Build::Cache

private class FailingTemplateBuilder < Hwaro::Core::Build::Builder
  property fail_reload = false

  private def load_templates : Hash(String, String)
    raise IO::Error.new("template reload failed") if fail_reload
    super
  end
end

private def with_recovery_site(*, fast = false, builder = Hwaro::Core::Build::Builder.new, &)
  Dir.mktmpdir do |dir|
    Dir.cd(dir) do
      File.write("config.toml", %(title = "Recovery"\nbase_url = "https://example.org"\n[build]\nwrite_stats = true\n))
      FileUtils.mkdir_p("content")
      FileUtils.mkdir_p("templates")
      File.write("templates/page.html", "<article>{{ page.title }}</article>")
      File.write("content/a.md", "+++\ntitle = \"First\"\ndate = 2022-01-01\n+++\n")
      File.write("content/b.md", "+++\ntitle = \"Second\"\ndate = 2021-01-01\n+++\n")
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, fast_start: fast, fast_start_count: 1)
      options.serve_mode = true
      builder.run(options).should be_true
      options.preserve_output = true
      options.fast_start = false
      yield builder, options
    end
  end
end

describe "Serve recovery" do
  it "retires a previous serve snapshot when restarting without caching" do
    with_recovery_site do |builder, options|
      File.file?(ServeCache::SERVE_CACHE_FILE).should be_true
      options.cache = false
      options.preserve_output = false
      builder.run(options).should be_true
      File.exists?(ServeCache::SERVE_CACHE_FILE).should be_false
    end
  end

  it "withholds the fast-start snapshot until deferred work finishes" do
    with_recovery_site(fast: true) do |builder, options|
      builder.has_deferred_pages?.should be_true
      File.exists?(ServeCache::SERVE_CACHE_FILE).should be_false
      builder.render_deferred(options).should be > 0
      builder.has_deferred_pages?.should be_false
      File.read("public/b/index.html").should contain("Second")
      File.file?(ServeCache::SERVE_CACHE_FILE).should be_true
    end
  end

  {:incremental, :templates, :deferred}.each do |strategy|
    it "keeps the cache withdrawn after a late #{strategy} write failure" do
      with_recovery_site(fast: strategy == :deferred) do |builder, options|
        stats = Hwaro::Utils::HtmlStats::FILE
        File.delete(stats)
        Dir.mkdir(stats)
        expect_raises(Hwaro::HwaroError) do
          case strategy
          when :incremental
            File.write("content/a.md", "+++\ntitle = \"After\"\n+++\n")
            builder.run_incremental(["content/a.md"], options)
          when :templates
            File.write("templates/page.html", "<main>{{ page.title }}</main>")
            builder.run_rerender(options)
          when :deferred
            builder.render_deferred(options)
          end
        end
        File.exists?(ServeCache::SERVE_CACHE_FILE).should be_false
        Dir.delete(stats)
        builder.run(options).should be_true
        File.file?(ServeCache::SERVE_CACHE_FILE).should be_true
        File.file?(stats).should be_true
      end
    end
  end

  it "does not certify a failed 404 rewrite" do
    with_recovery_site do |builder, options|
      File.write("templates/404.html", "Missing")
      builder.run(options).should be_true
      File.delete("public/404.html")
      Dir.mkdir("public/404.html")
      File.write("public/404.html/blocker", "keep")
      File.write("content/a.md", "Changed")
      expect_raises(Hwaro::HwaroError) { builder.run_incremental(["content/a.md"], options) }
      File.exists?(ServeCache::SERVE_CACHE_FILE).should be_false
    end
  end

  it "recovers if a watched source vanishes between the scan and reparse" do
    with_recovery_site do |builder, options|
      File.delete("content/a.md")
      builder.run_incremental(["content/a.md"], options).should be_true
      File.exists?("public/a/index.html").should be_false
      builder.site.not_nil!.pages.map(&.path).should eq(["b.md"])
    end
  end

  it "drops queued work when the priority pass fails to write its stats" do
    with_recovery_site(fast: true) do |builder, options|
      stats = Hwaro::Utils::HtmlStats::FILE
      File.delete(stats)
      Dir.mkdir(stats)
      options.fast_start = true
      options.preserve_output = false
      expect_raises(Hwaro::HwaroError) { builder.run(options) }
      builder.has_deferred_pages?.should be_false
      Dir.delete(stats)
      builder.render_deferred(options).should eq(0)
      File.exists?(ServeCache::SERVE_CACHE_FILE).should be_false
    end
  end

  it "withdraws the snapshot before a mixed edit removes an output" do
    failing = FailingTemplateBuilder.new
    with_recovery_site(builder: failing) do |builder, options|
      File.write("content/a.md", "+++\ndraft = true\n+++\n")
      failing.fail_reload = true
      expect_raises(IO::Error, "template reload failed") do
        builder.run_incremental_then_rerender(["content/a.md"], options)
      end
      File.exists?("public/a/index.html").should be_false
      File.exists?(ServeCache::SERVE_CACHE_FILE).should be_false
    end
  end
end
