require "../../../../spec_helper"
require "../../../../../src/core/build/builder"

# Reopen Builder to expose private ParseContent helpers for testing.
module Hwaro::Core::Build
  class Builder
    def test_parse_single_page(page : Models::Page, *, cold_cache : Bool = false)
      parse_single_page(page, cold_cache: cold_cache)
    end

    def test_parse_content_sequential(pages : Array(Models::Page))
      parse_content_sequential(pages)
    end

    def test_parse_content_parallel(pages : Array(Models::Page))
      parse_content_parallel(pages)
    end

    def test_parse_content_default(ctx : Lifecycle::BuildContext)
      parse_content_default(ctx)
    end

    def test_set_parse_config(config : Models::Config)
      @config = config
    end

    def test_run_parse_content(ctx : Lifecycle::BuildContext, profiler : Profiler)
      execute_parse_content_phase(ctx, profiler)
    end

    def test_apply_content_schemas(pages : Array(Models::Page), parallel : Bool)
      apply_content_schemas(pages, parallel)
    end
  end
end

private def with_content_dir(files : Hash(String, String), &)
  Dir.mktmpdir do |dir|
    Dir.cd(dir) do
      FileUtils.mkdir_p("content")
      files.each do |path, body|
        full = File.join("content", path)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, body)
      end
      yield dir
    end
  end
end

describe Hwaro::Core::Build::Phases::ParseContent do
  it "keeps independent bodies and source digests when workers reuse read buffers" do
    files = {} of String => String
    40.times do |i|
      size = i == 7 ? 70_000 : (1 + i) * 119
      files["post#{i}.md"] = "+++\ntitle = \"Post #{i}\"\n+++\n본문 #{i} " + "x" * size
    end
    with_content_dir(files) do
      files.each_key { |path| File.touch("content/#{path}", Time.utc + 1.minute) }
      builder = Hwaro::Core::Build::Builder.new
      builder.test_set_parse_config(Hwaro::Models::Config.new)
      {true, false}.each do |parallel|
        pages = files.keys.map { |path| Hwaro::Models::Page.new(path) }
        if parallel
          builder.test_parse_content_parallel(pages)
        else
          builder.test_parse_content_sequential(pages)
        end
        pages.each do |page|
          text = files[page.path]
          page.raw_content.should eq(text.split("+++\n").last)
          page.source_read.not_nil![2].should eq(Digest::MD5.hexdigest(text))
        end
      end
    end
  end

  it "hashes the parsed bytes once per settled source on a cold preview cache" do
    files = {} of String => String
    48.times do |i|
      files["p#{i}.md"] = "+++\ntitle = \"Trial #{i}\"\n+++\n한글 #{i}\n"
    end
    {true, false}.each do |parallel|
      with_content_dir(files) do
        File.write("config.toml", %(title = "Test"\nbase_url = "https://example.org"\n))
        Dir.mkdir("templates")
        File.write("templates/page.html", "{{ content | safe }}")
        files.each_key { |path| File.touch("content/#{path}", Time.utc - 1.hour) }
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true, parallel: parallel)
        builder = Hwaro::Core::Build::Builder.new
        builder.run(options).should be_true
        pages = builder.site.not_nil!.pages
        pages.size.should eq(files.size)
        pages.each do |page|
          page.source_read.not_nil![2].should be_nil
          page.cold_source_digest.should eq(Digest::MD5.hexdigest(files[page.path]))
        end
        warm = Hwaro::Core::Build::Builder.new
        warm.run(options).should be_true
        warm.site.not_nil!.pages.each(&.cold_source_digest.should(be_nil))
      end
    end
  end

  describe "#parse_single_page" do
    # #859: Cache#update records the bytes the render read, through this stamp.
    it "stamps the source as read, with a digest only while the mtime is racy" do
      body = "---\ntitle: Hello\n---\nBody"
      with_content_dir({"post.md" => body, "old.md" => body}) do
        File.touch("content/old.md", Time.utc - 1.hour)
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)
        fresh = Hwaro::Models::Page.new("post.md")
        settled = Hwaro::Models::Page.new("old.md")
        builder.test_parse_single_page(fresh)
        builder.test_parse_single_page(settled)

        fresh.source_read.should eq({File.info("content/post.md").modification_time.to_unix_ms, body.bytesize.to_i64, Digest::MD5.hexdigest(body)})
        settled.source_read.should eq({File.info("content/old.md").modification_time.to_unix_ms, body.bytesize.to_i64, nil})
      end
    end

    it "hashes the full stable source only for a cold cache and clears it on reparse" do
      body = "---\ntitle: Hello\n---\nBody"
      with_content_dir({"post.md" => body}) do
        path = "content/post.md"
        File.touch(path, Time.utc - 1.hour)
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)
        page = Hwaro::Models::Page.new("post.md")
        builder.test_parse_single_page(page, cold_cache: true)
        page.cold_source_digest.should eq(Digest::MD5.hexdigest(body))
        page.source_read.not_nil![2].should be_nil

        builder.test_parse_single_page(page)
        page.cold_source_digest.should be_nil

        File.touch(path, Time.utc + 1.minute)
        builder.test_parse_single_page(page, cold_cache: true)
        page.source_read.not_nil![2].should eq(Digest::MD5.hexdigest(body))
        page.cold_source_digest.should be_nil
      end
    end

    it "populates frontmatter fields on the page" do
      with_content_dir({
        "post.md" => "---\ntitle: Hello\ndescription: A post\ndraft: false\ntags: [a, b]\n---\nBody content",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        page = Hwaro::Models::Page.new("post.md")
        builder.test_parse_single_page(page)

        page.title.should eq("Hello")
        page.description.should eq("A post")
        page.draft.should be_false
        page.tags.sort.should eq(["a", "b"])
        page.raw_content.should contain("Body content")
      end
    end

    it "strips known template extensions from template/page_template (Zola spelling)" do
      with_content_dir({
        "blog/_index.md" => "---\ntitle: Blog\ntemplate: section.html\npage_template: post.j2\n---\nx",
        "post.md"        => "---\ntitle: P\ntemplate: fancy\n---\nx",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        section = Hwaro::Models::Section.new("blog/_index.md")
        builder.test_parse_single_page(section)
        section.template.should eq("section")
        section.page_template.should eq("post")

        page = Hwaro::Models::Page.new("post.md")
        builder.test_parse_single_page(page)
        page.template.should eq("fancy")
      end
    end

    it "computes word count and reading time" do
      with_content_dir({
        "p.md" => "---\ntitle: P\n---\n#{"word " * 50}",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)
        page = Hwaro::Models::Page.new("p.md")
        builder.test_parse_single_page(page)

        page.word_count.should be > 0
        page.reading_time.should be >= 1
      end
    end

    it "calculates the URL using calculate_page_url" do
      with_content_dir({
        "blog/intro.md" => "---\ntitle: Intro\n---\nx",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)
        page = Hwaro::Models::Page.new("blog/intro.md")
        builder.test_parse_single_page(page)
        page.url.should eq("/blog/intro/")
      end
    end

    it "handles section-specific frontmatter on Section instances" do
      with_content_dir({
        "blog/_index.md" => "---\ntitle: Blog\nsort_by: weight\nreverse: true\ntransparent: true\n---\nBlog index",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)
        section = Hwaro::Models::Section.new("blog/_index.md")
        builder.test_parse_single_page(section)

        section.sort_by.should eq("weight")
        section.reverse.should be_true
        section.transparent.should be_true
      end
    end

    it "marks the page parse-failed when the source file is missing" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          builder = Hwaro::Core::Build::Builder.new
          builder.test_set_parse_config(Hwaro::Models::Config.new)
          page = Hwaro::Models::Page.new("missing.md")
          # Should not raise — but must NOT pass silently either: a ghost
          # page with url "" resolves to <output>/index.html and clobbers
          # the homepage nondeterministically under parallel render.
          builder.test_parse_single_page(page)
          page.parse_failed.should be_true
          page.title.should eq("Untitled")
        end
      end
    end
  end

  describe "#parse_content_sequential" do
    it "marks pages with parse failures rather than raising" do
      with_content_dir({
        "good.md" => "---\ntitle: Good\n---\nfine",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        good = Hwaro::Models::Page.new("good.md")
        # Missing file simulates a transient I/O failure
        missing = Hwaro::Models::Page.new("missing.md")

        builder.test_parse_content_sequential([good, missing])
        good.title.should eq("Good")
        good.parse_failed.should be_false
        # A missing file (dangling symlink, deleted mid-rebuild) is a parse
        # failure — the page must be filtered out, not become a ghost page.
        missing.parse_failed.should be_true
      end
    end

    it "re-raises classified frontmatter errors (HWARO_E_CONTENT) to abort the build" do
      # Unterminated TOML string between `+++` fences reliably raises from
      # TOML.parse and is classified as HWARO_E_CONTENT (markdown.cr). Unlike a
      # generic parse failure, this must propagate so CI/scripts see exit 5.
      with_content_dir({
        "bad.md" => "+++\ntitle = \"x\nbroken toml\n+++\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        bad = Hwaro::Models::Page.new("bad.md")
        ex = expect_raises(Hwaro::HwaroError) do
          builder.test_parse_content_sequential([bad])
        end
        ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
      end
    end
  end

  describe "#parse_content_parallel" do
    it "parses multiple pages concurrently with the same results as sequential" do
      with_content_dir({
        "a.md" => "---\ntitle: A\n---\na",
        "b.md" => "---\ntitle: B\n---\nb",
        "c.md" => "---\ntitle: C\n---\nc",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        pages = ["a.md", "b.md", "c.md"].map { |p| Hwaro::Models::Page.new(p) }
        builder.test_parse_content_parallel(pages)

        pages.map(&.title).sort!.should eq(["A", "B", "C"])
      end
    end

    it "re-raises a classified frontmatter error after draining all workers" do
      # The parallel path records the first HWARO_E_CONTENT under a mutex, keeps
      # draining the queue, and re-raises after every worker joins. A bad page
      # mixed with good pages must still abort (not hang, not swallow) while the
      # good pages are still parsed. Crystal's spec timeout guards against a hang.
      with_content_dir({
        "good1.md" => "---\ntitle: Good1\n---\nx",
        "good2.md" => "---\ntitle: Good2\n---\nx",
        "good3.md" => "---\ntitle: Good3\n---\nx",
        "good4.md" => "---\ntitle: Good4\n---\nx",
        "bad.md"   => "+++\ntitle = \"x\nbroken toml\n+++\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        good = ["good1.md", "good2.md", "good3.md", "good4.md"].map { |p| Hwaro::Models::Page.new(p) }
        bad = Hwaro::Models::Page.new("bad.md")
        pages = [good[0], good[1], bad, good[2], good[3]]

        ex = expect_raises(Hwaro::HwaroError) do
          builder.test_parse_content_parallel(pages)
        end
        ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)

        # Good pages were still parsed before the build aborted.
        good.map(&.title).sort!.should eq(["Good1", "Good2", "Good3", "Good4"])
      end
    end
  end

  describe "#parse_content_default" do
    it "filters out drafts unless include_drafts is true" do
      with_content_dir({
        "draft.md"     => "---\ntitle: Draft\ndraft: true\n---\nbody",
        "published.md" => "---\ntitle: Published\n---\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.config = Hwaro::Models::Config.new
        ctx.pages = [
          Hwaro::Models::Page.new("draft.md"),
          Hwaro::Models::Page.new("published.md"),
        ]

        builder.test_parse_content_default(ctx)
        ctx.pages.map(&.title).sort!.should eq(["Published"])
      end
    end

    it "keeps drafts when include_drafts is true" do
      with_content_dir({
        "draft.md" => "---\ntitle: Draft\ndraft: true\n---\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, drafts: true)
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.config = Hwaro::Models::Config.new
        ctx.pages = [Hwaro::Models::Page.new("draft.md")]

        builder.test_parse_content_default(ctx)
        ctx.pages.size.should eq(1)
      end
    end

    it "filters out future-dated pages by default" do
      future_date = (Time.utc + 30.days).to_s("%Y-%m-%dT%H:%M:%SZ")
      with_content_dir({
        "future.md" => %(---\ntitle: Future\ndate: "#{future_date}"\n---\nbody),
        "now.md"    => "---\ntitle: Now\n---\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.config = Hwaro::Models::Config.new
        ctx.pages = [Hwaro::Models::Page.new("future.md"), Hwaro::Models::Page.new("now.md")]

        builder.test_parse_content_default(ctx)
        ctx.pages.map(&.title).sort!.should eq(["Now"])
      end
    end

    it "warns about sections expiring soon, not only pages" do
      soon = (Time.utc + 3.days).to_s("%Y-%m-%dT%H:%M:%SZ")
      with_content_dir({
        "notice/_index.md" => %(---\ntitle: Notice\nexpires: "#{soon}"\n---\nbody),
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.config = Hwaro::Models::Config.new
        ctx.sections = [Hwaro::Models::Section.new("notice/_index.md")]

        log = with_captured_log do
          builder.test_parse_content_default(ctx)
        end
        log.should contain("expires on")
        log.should contain("notice/_index.md")
      end
    end

    it "filters out expired pages by default" do
      past_date = (Time.utc - 30.days).to_s("%Y-%m-%dT%H:%M:%SZ")
      with_content_dir({
        "old.md"  => %(---\ntitle: Old\nexpires: "#{past_date}"\n---\nbody),
        "live.md" => "---\ntitle: Live\n---\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.config = Hwaro::Models::Config.new
        ctx.pages = [Hwaro::Models::Page.new("old.md"), Hwaro::Models::Page.new("live.md")]

        builder.test_parse_content_default(ctx)
        ctx.pages.map(&.title).sort!.should eq(["Live"])
      end
    end
  end

  describe "#execute_parse_content_phase" do
    it "returns Continue and parses queued pages" do
      with_content_dir({
        "p.md" => "---\ntitle: P\n---\nbody",
      }) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(Hwaro::Models::Config.new)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.config = Hwaro::Models::Config.new
        ctx.pages = [Hwaro::Models::Page.new("p.md")]

        profiler = Hwaro::Profiler.new(enabled: false)
        result = builder.test_run_parse_content(ctx, profiler)
        result.should eq(Hwaro::Core::Lifecycle::HookResult::Continue)
        ctx.pages.first.title.should eq("P")
      end
    end
  end
end

describe "ParseContent [[content.schema]] check" do
  it "re-raises a page's check failure instead of dropping the page" do
    config = load_config("[[content.schema]]\nsections = [\"posts\"]\n[content.schema.fields.author]\ntype = \"string\"\nrequired = true\n")
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_parse_config(config)
        # Parsed, then gone: the check's source re-read raises.
        page = Hwaro::Models::Page.new("posts/gone.md")
        page.section = "posts"
        [false, true].each do |parallel|
          expect_raises(File::NotFoundError) { builder.test_apply_content_schemas([page], parallel) }
        end
      end
    end
  end
end

describe "ParseContent re-parse of a page with an auto OG image" do
  it "moves the preserved og:image URL with a slug edit" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "T"\nbase_url = "http://localhost"\n[og.auto_image]\nenabled = true\nformat = "svg"\n))
        FileUtils.mkdir_p("content/posts")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ page.image }}")
        File.write("content/posts/a.md", "+++\ntitle = \"A\"\n+++\n")
        File.write("content/posts/b.md", "+++\ntitle = \"B\"\n+++\n")

        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        options.preserve_output = true
        builder.run_incremental(["content/posts/a.md"], options)
        File.read("public/posts/a/index.html").should eq("/og-images/posts-a.svg")

        File.write("content/posts/a.md", "+++\ntitle = \"A\"\nslug = \"new-a\"\n+++\n")
        builder.run_incremental(["content/posts/a.md"], options)
        File.read("public/posts/new-a/index.html").should eq("/og-images/posts-new-a.svg")
        File.exists?("public/og-images/posts-new-a.svg").should be_true
      end
    end
  end

  # The root page has no URL segment to name its image after, so the image
  # is named after its title: a title edit renames it, and the preserved URL
  # pointed at the pruned file.
  it "renames the root page's preserved og:image URL with a title edit" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "T"\nbase_url = "http://localhost"\n[og.auto_image]\nenabled = true\nformat = "svg"\n))
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ page.image }}")
        File.write("content/index.md", "+++\ntitle = \"Old Home\"\n+++\n")
        File.write("content/a.md", "+++\ntitle = \"A\"\n+++\n")

        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        options.preserve_output = true
        builder.run_incremental(["content/index.md"], options)
        File.read("public/index.html").should eq("/og-images/old-home.svg")

        File.write("content/index.md", "+++\ntitle = \"New Home\"\n+++\n")
        builder.run_incremental(["content/index.md"], options)
        File.read("public/index.html").should eq("/og-images/new-home.svg")
        File.exists?("public/og-images/new-home.svg").should be_true
      end
    end
  end
end
