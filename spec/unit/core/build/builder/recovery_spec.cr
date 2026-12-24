require "../../../../support/build_helper"
require "../../../../../src/core/build/builder"
require "../../../../../src/content/hooks"

private alias ServeCache = Hwaro::Core::Build::Cache

private def with_recovery_site(*, fast = false, &)
  Dir.mktmpdir do |dir|
    Dir.cd(dir) do
      File.write("config.toml", %(title = "Recovery"\nbase_url = "https://example.org"\n[build]\nwrite_stats = true\n))
      FileUtils.mkdir_p("content")
      FileUtils.mkdir_p("templates")
      File.write("templates/page.html", "<article>{{ page.title }}</article>")
      File.write("content/a.md", "+++\ntitle = \"First\"\ndate = 2022-01-01\n+++\n")
      File.write("content/b.md", "+++\ntitle = \"Second\"\ndate = 2021-01-01\n+++\n")
      builder = Hwaro::Core::Build::Builder.new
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
end
