require "../../../spec_helper"

describe Hwaro::Content::Seo::Llms do
  describe ".generate (config-only)" do
    it "does not generate llms.txt when disabled" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = false

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)
        File.exists?(File.join(output_dir, "llms.txt")).should be_false
      end
    end

    it "generates llms.txt when enabled" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.instructions = "This is a test site for AI crawlers."

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)

        file_path = File.join(output_dir, "llms.txt")
        File.exists?(file_path).should be_true

        content = File.read(file_path)
        content.should contain("This is a test site for AI crawlers.")
      end
    end

    it "uses default filename llms.txt" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.instructions = "Instructions"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)
        File.exists?(File.join(output_dir, "llms.txt")).should be_true
      end
    end

    it "uses custom filename when configured" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.filename = "custom-llms.txt"
      config.llms.instructions = "Custom instructions"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)
        File.exists?(File.join(output_dir, "custom-llms.txt")).should be_true
      end
    end

    it "always writes the title heading even when instructions are empty" do
      # Updated for #492 — llms.txt now follows the llmstxt.org spec
      # (title heading + optional description blockquote + preamble +
      # page index). The "instructions string only" output it produced
      # before could be empty, but the new format always emits at least
      # a `# Title` line.
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "Site"
      config.llms.instructions = ""

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        content.should start_with("# Site\n")
      end
    end

    it "ends with a trailing newline" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "Site"
      config.llms.instructions = "No trailing newline"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        content.should end_with("\n")
      end
    end

    it "handles multi-line instructions" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.instructions = "Line 1\nLine 2\nLine 3"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [] of Hwaro::Models::Page, output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        content.should contain("Line 1")
        content.should contain("Line 2")
        content.should contain("Line 3")
      end
    end
  end

  # Regression group for https://github.com/hahwul/hwaro/issues/492
  # `llms.txt` previously contained only the configured `instructions`
  # string. Now it follows the llmstxt.org format: a `# Title` heading,
  # an optional `> description` blockquote, the preamble, and a grouped
  # page index (`## Section\n- [Title](url): desc`).
  describe ".generate page index (#492)" do
    it "emits site title, description, instructions, and a per-section page index" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "Demo"
      config.description = "A short site."
      config.base_url = "https://example.com"
      config.llms.instructions = "Be kind to crawlers."

      home = Hwaro::Models::Page.new("index.md")
      home.title = "Home"
      home.url = "/"
      home.section = ""

      hello = Hwaro::Models::Page.new("posts/hello.md")
      hello.title = "Hello"
      hello.url = "/posts/hello/"
      hello.section = "posts"
      hello.description = "First post"

      second = Hwaro::Models::Page.new("posts/second.md")
      second.title = "Second"
      second.url = "/posts/second/"
      second.section = "posts"

      posts_idx = Hwaro::Models::Section.new("posts/_index.md")
      posts_idx.title = "Posts"
      posts_idx.url = "/posts/"
      posts_idx.section = "posts"
      posts_idx.is_index = true

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [home, hello, second, posts_idx], output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        content.should start_with("# Demo\n\n")
        content.should contain("> A short site.")
        content.should contain("Be kind to crawlers.")
        # Pages section uses the section's _index title when available.
        content.should contain("## Posts\n")
        content.should contain("- [Hello](https://example.com/posts/hello/): First post")
        content.should contain("- [Second](https://example.com/posts/second/)\n")
        # Standalone pages (no section) land under "Pages".
        content.should contain("## Pages\n")
        content.should contain("- [Home](https://example.com/)")
      end
    end

    it "escapes parentheses in the base only for Markdown destinations" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.base_url = "https://example.com/a(b)/"
      page = Hwaro::Models::Page.new("guide.md")
      page.title = "Guide"
      page.url = "/guide/"
      page.raw_content = "Hello"

      Dir.mktmpdir do |dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], dir)
        File.read(File.join(dir, "llms.txt")).should contain("[Guide](https://example.com/a%28b%29/guide/)")
        File.read(File.join(dir, "llms-full.txt")).should contain("URL: https://example.com/a(b)/guide/\n")
      end
    end

    it "percent-encodes parentheses so a `)` in a URL cannot end the link" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.base_url = "https://example.com"
      page = Hwaro::Models::Page.new("posts/p.md")
      page.title = "Paren"
      page.url = "/posts/foo)bar/"
      page.section = "posts"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)
        File.read(File.join(output_dir, "llms.txt")).should contain("- [Paren](https://example.com/posts/foo%29bar/)\n")
      end
    end

    # Regression: page-bundle leaves (`foo/bar/index.md`) are `Models::Page`
    # with `is_index == true`, indistinguishable from a section `_index.md`
    # by `is_index` alone. The listing filter keyed off `is_index`, so on a
    # site built entirely from page bundles (the dominant Hugo/Zola layout)
    # every content page was dropped and llms.txt listed only the home page.
    # Distinguish by type (`Models::Section`) instead.
    # Regression: the heading was the LAST eligible section index's title, so
    # `_index.zh.md` (sorting after `_index.md`) renamed the English section.
    it "titles a section heading in the default language when it has translations" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "Site"
      config.base_url = "https://example.com"
      config.default_language = "en"
      config.languages["zh"] = Hwaro::Models::LanguageConfig.new("zh")

      ref = Hwaro::Models::Section.new("reference/_index.md")
      ref.title = "Reference"
      ref.url = "/reference/"
      ref.section = "reference"
      ref_zh = Hwaro::Models::Section.new("reference/_index.zh.md")
      ref_zh.title = "参考"
      ref_zh.url = "/zh/reference/"
      ref_zh.section = "reference"
      ref_zh.language = "zh"
      cli = Hwaro::Models::Page.new("reference/cli.md")
      cli.title = "CLI"
      cli.url = "/reference/cli/"
      cli.section = "reference"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [cli, ref, ref_zh], output_dir)
        content = File.read(File.join(output_dir, "llms.txt"))
        content.should contain("## Reference\n")
        content.should_not contain("## 参考")
      end
    end

    it "escapes adjacent brackets and backslashes around Unicode text" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      page = Hwaro::Models::Page.new("p.md")
      page.title = "  [한글]\\[x]  "
      page.description = "Two  spaces\tand a tab"
      page.url = "/p/"
      Dir.mktmpdir do |dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], dir)
        File.read(File.join(dir, "llms.txt")).should contain("- [\\[한글\\]\\\\\\[x\\]](/p/): Two spaces and a tab\n")
      end
    end

    # Regression: a multi-line (`"""`) description was written verbatim, so a
    # blank line ended the list item and `## Notes` opened a new section.
    it "keeps each entry on one line" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "Site"
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("guide.md")
      page.title = "Guide\nPart 1"
      page.url = "/guide/"
      page.description = "Intro.\n\n## Notes\n- item"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)
        content = File.read(File.join(output_dir, "llms.txt"))
        content.should contain("- [Guide Part 1](https://example.com/guide/): Intro. ## Notes - item\n")
        content.lines.select(&.starts_with?("## ")).should eq(["## Pages"])
      end
    end

    it "lists page-bundle leaves and folds only section indexes into headings" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "Bundles"
      config.base_url = "https://example.com"

      home = Hwaro::Models::Section.new("_index.md")
      home.title = "Home"
      home.url = "/"
      home.section = ""
      home.is_index = true

      blog_idx = Hwaro::Models::Section.new("blog/_index.md")
      blog_idx.title = "Blog"
      blog_idx.url = "/blog/"
      blog_idx.section = "blog"
      blog_idx.is_index = true

      # page-bundle leaf: a real content page, NOT a section
      post = Hwaro::Models::Page.new("blog/hello-world/index.md")
      post.title = "Hello World"
      post.url = "/blog/hello-world/"
      post.section = "blog"
      post.is_index = true

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [home, blog_idx, post], output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        # Section heading comes from the section's _index.md, not the leaf.
        content.should contain("## Blog\n")
        content.should_not contain("## Hello World")
        # The page-bundle leaf is listed (this is the regression).
        content.should contain("- [Hello World](https://example.com/blog/hello-world/)")
        # The section index itself is folded into the heading, not listed.
        content.should_not contain("- [Blog](https://example.com/blog/)")
        # The root _index.md (a Section with empty section) stays as the home
        # page under "Pages".
        content.should contain("## Pages\n")
        content.should contain("- [Home](https://example.com/)")
      end
    end

    it "skips drafts, hidden, and generated pages from the index" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "T"

      visible = Hwaro::Models::Page.new("a.md")
      visible.title = "Visible"
      visible.url = "/a/"

      drafted = Hwaro::Models::Page.new("draft.md")
      drafted.title = "Drafted"
      drafted.url = "/drafted/"
      drafted.draft = true

      hidden = Hwaro::Models::Page.new("hidden.md")
      hidden.title = "Hidden"
      hidden.url = "/hidden/"
      hidden.in_search_index = false

      auto = Hwaro::Models::Page.new("tags/foo.md")
      auto.title = "Tag: foo"
      auto.url = "/tags/foo/"
      auto.generated = true

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [visible, drafted, hidden, auto], output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        content.should contain("- [Visible]")
        content.should_not contain("Drafted")
        content.should_not contain("Hidden")
        content.should_not contain("Tag: foo")
      end
    end

    # A title with `[`, `]`, or `\` would break the `- [label](url)` Markdown
    # link unless escaped. Backslash is escaped first, then the brackets.
    it "escapes brackets and backslashes in page titles for the link label" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.title = "T"
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("guide.md")
      page.title = "Guide [v2] \\ stuff"
      page.url = "/guide/"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)

        content = File.read(File.join(output_dir, "llms.txt"))
        content.should contain("- [Guide \\[v2\\] \\\\ stuff](https://example.com/guide/)")
      end
    end
  end

  describe ".generate (with pages)" do
    it "generates both llms.txt and llms-full.txt when full_enabled" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.llms.instructions = "Site instructions"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test Page"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Test content body"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)

        File.exists?(File.join(output_dir, "llms.txt")).should be_true
        File.exists?(File.join(output_dir, "llms-full.txt")).should be_true
      end
    end

    it "does not generate llms-full.txt when full_enabled is false" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = false
      config.llms.instructions = "Instructions"

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)

        File.exists?(File.join(output_dir, "llms.txt")).should be_true
        File.exists?(File.join(output_dir, "llms-full.txt")).should be_false
      end
    end

    it "does not generate any files when llms is disabled" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = false
      config.llms.full_enabled = true

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)

        File.exists?(File.join(output_dir, "llms.txt")).should be_false
        File.exists?(File.join(output_dir, "llms-full.txt")).should be_false
      end
    end

    it "uses custom full filename when configured" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.llms.full_filename = "ai-full.txt"
      config.llms.instructions = "Instructions"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)
        File.exists?(File.join(output_dir, "ai-full.txt")).should be_true
      end
    end

    it "defaults full filename to llms-full.txt when empty" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.llms.full_filename = ""
      config.llms.instructions = "Instructions"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir)
        File.exists?(File.join(output_dir, "llms-full.txt")).should be_true
      end
    end

    it "lists only the path-sort-first collision winner in llms.txt and llms-full.txt" do
      # Regression (A18): on a URL collision the render phase writes the
      # page whose source path sorts FIRST; llms.txt listed both pages and
      # llms-full.txt dumped the unwritten loser's content too.
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.base_url = "https://example.com"

      winner = Hwaro::Models::Page.new("posts/a.md")
      winner.title = "Winner Page"
      winner.url = "/posts/same/"
      winner.section = "posts"
      winner.render = true
      winner.raw_content = "winner body"

      loser = Hwaro::Models::Page.new("posts/z.md")
      loser.title = "Loser Page"
      loser.url = "/posts/same/"
      loser.section = "posts"
      loser.render = true
      loser.raw_content = "loser body"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate(config, [winner, loser], output_dir)

        index = File.read(File.join(output_dir, "llms.txt"))
        index.should contain("Winner Page")
        index.should_not contain("Loser Page")

        full = File.read(File.join(output_dir, "llms-full.txt"))
        full.should contain("winner body")
        full.should_not contain("loser body")
      end
    end

    it "regenerates when skip_if_unchanged finds llms.txt but llms-full.txt is missing" do
      # Regression (A18): the warm-build skip probe only checked llms.txt,
      # so a missing llms-full.txt was never re-emitted on warm builds.
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        File.write(File.join(output_dir, "llms.txt"), "stale")

        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir, skip_if_unchanged: true)

        File.exists?(File.join(output_dir, "llms-full.txt")).should be_true
      end
    end

    it "still skips on warm builds when both llms outputs exist" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        File.write(File.join(output_dir, "llms.txt"), "sentinel-index")
        File.write(File.join(output_dir, "llms-full.txt"), "sentinel-full")

        Hwaro::Content::Seo::Llms.generate(config, [page], output_dir, skip_if_unchanged: true)

        File.read(File.join(output_dir, "llms.txt")).should eq("sentinel-index")
        File.read(File.join(output_dir, "llms-full.txt")).should eq("sentinel-full")
      end
    end
  end

  describe ".generate_full" do
    it "includes site title as heading" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "My Awesome Site"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("about.md")
      page.title = "About"
      page.url = "/about/"
      page.render = true
      page.raw_content = "About page content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should start_with("# My Awesome Site\n")
      end
    end

    it "includes site description when present" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.description = "A great testing site"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("A great testing site")
      end
    end

    it "includes base URL when present" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.base_url = "https://example.com"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Base URL: https://example.com")
      end
    end

    it "includes instructions when present" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = "Please respect the site's content policies."

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Please respect the site's content policies.")
      end
    end

    it "includes page title and content for each page" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page1 = Hwaro::Models::Page.new("about.md")
      page1.title = "About Us"
      page1.url = "/about/"
      page1.render = true
      page1.raw_content = "We are a test company."

      page2 = Hwaro::Models::Page.new("blog/post.md")
      page2.title = "First Blog Post"
      page2.url = "/blog/post/"
      page2.render = true
      page2.raw_content = "This is our first blog post."

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page1, page2], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Title: About Us")
        content.should contain("We are a test company.")
        content.should contain("Title: First Blog Post")
        content.should contain("This is our first blog post.")
      end
    end

    it "includes source path for each page" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("blog/hello.md")
      page.title = "Hello"
      page.url = "/blog/hello/"
      page.render = true
      page.raw_content = "Hello content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Source: content/blog/hello.md")
      end
    end

    it "names the data origin as the source of a [[content.generate]] page" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("reports/2026-08.md")
      page.title = "August"
      page.url = "/reports/2026-08/"
      page.render = true
      page.raw_content = "Report body"
      page.synthesis = Hwaro::Models::Page::Synthesis.new("", Crinja::Value.new(nil), "data.reports")

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Source: data.reports\n")
        content.should_not contain("Source: content/")
      end
    end

    it "generates absolute URLs with base_url" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.base_url = "https://example.com"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("about.md")
      page.title = "About"
      page.url = "/about/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("URL: https://example.com/about/")
      end
    end

    it "handles base_url with trailing slash" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.base_url = "https://example.com/"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("about.md")
      page.title = "About"
      page.url = "/about/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("URL: https://example.com/about/")
      end
    end

    it "uses relative URL when base_url is empty" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.base_url = ""
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("about.md")
      page.title = "About"
      page.url = "/about/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("URL: /about/")
      end
    end

    it "excludes pages with render=false" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page1 = Hwaro::Models::Page.new("visible.md")
      page1.title = "Visible"
      page1.url = "/visible/"
      page1.render = true
      page1.raw_content = "Visible content"

      page2 = Hwaro::Models::Page.new("hidden.md")
      page2.title = "Hidden"
      page2.url = "/hidden/"
      page2.render = false
      page2.raw_content = "Hidden content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page1, page2], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Title: Visible")
        content.should_not contain("Title: Hidden")
      end
    end

    it "falls back to the site title for an untitled page, like llms.txt" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "My Site"
      home = Hwaro::Models::Page.new("index.md")
      home.title = ""
      home.url = "/"
      home.raw_content = "Welcome"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([home], config, output_dir)

        File.read(File.join(output_dir, "llms-full.txt")).should contain("Title: My Site\n")
      end
    end

    it "excludes pages with empty raw_content" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page1 = Hwaro::Models::Page.new("with_content.md")
      page1.title = "With Content"
      page1.url = "/with-content/"
      page1.render = true
      page1.raw_content = "Has content"

      page2 = Hwaro::Models::Page.new("empty.md")
      page2.title = "Empty"
      page2.url = "/empty/"
      page2.render = true
      page2.raw_content = ""

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page1, page2], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Title: With Content")
        content.should_not contain("Title: Empty")
      end
    end

    it "sorts pages by URL" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page_z = Hwaro::Models::Page.new("z.md")
      page_z.title = "Z Page"
      page_z.url = "/z/"
      page_z.render = true
      page_z.raw_content = "Z content"

      page_a = Hwaro::Models::Page.new("a.md")
      page_a.title = "A Page"
      page_a.url = "/a/"
      page_a.render = true
      page_a.raw_content = "A content"

      page_m = Hwaro::Models::Page.new("m.md")
      page_m.title = "M Page"
      page_m.url = "/m/"
      page_m.render = true
      page_m.raw_content = "M content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page_z, page_a, page_m], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        a_pos = content.index!("Title: A Page")
        m_pos = content.index!("Title: M Page")
        z_pos = content.index!("Title: Z Page")
        a_pos.should be < m_pos
        m_pos.should be < z_pos
      end
    end

    it "separates pages with --- delimiter" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page1 = Hwaro::Models::Page.new("first.md")
      page1.title = "First"
      page1.url = "/first/"
      page1.render = true
      page1.raw_content = "First content"

      page2 = Hwaro::Models::Page.new("second.md")
      page2.title = "Second"
      page2.url = "/second/"
      page2.render = true
      page2.raw_content = "Second content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page1, page2], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("---")
      end
    end

    it "ends with a trailing newline" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Test Site"
      config.llms.instructions = ""

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should end_with("\n")
      end
    end

    it "does not generate when disabled" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = false
      config.llms.full_enabled = true

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)
        File.exists?(File.join(output_dir, "llms-full.txt")).should be_false
      end
    end

    it "does not generate when full_enabled is false" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = false

      page = Hwaro::Models::Page.new("test.md")
      page.title = "Test"
      page.url = "/test/"
      page.render = true
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)
        File.exists?(File.join(output_dir, "llms-full.txt")).should be_false
      end
    end

    it "handles empty pages array" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Empty Site"
      config.llms.instructions = ""

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([] of Hwaro::Models::Page, config, output_dir)

        file_path = File.join(output_dir, "llms-full.txt")
        File.exists?(file_path).should be_true

        content = File.read(file_path)
        content.should contain("# Empty Site")
        content.should_not contain("Title:")
      end
    end

    it "includes language label for multilingual sites" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Multilingual Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      config.llms.instructions = ""

      page_en = Hwaro::Models::Page.new("about.md")
      page_en.title = "About"
      page_en.url = "/about/"
      page_en.language = "en"
      page_en.render = true
      page_en.raw_content = "English content"

      page_ko = Hwaro::Models::Page.new("about.ko.md")
      page_ko.title = "소개"
      page_ko.url = "/ko/about/"
      page_ko.language = "ko"
      page_ko.render = true
      page_ko.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page_en, page_ko], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should contain("Language: en")
        content.should contain("Language: ko")
      end
    end

    it "does not include language label for non-multilingual sites" do
      config = Hwaro::Models::Config.new
      config.llms.enabled = true
      config.llms.full_enabled = true
      config.title = "Single Language Site"
      config.default_language = "en"
      config.llms.instructions = ""
      # No additional languages configured

      page = Hwaro::Models::Page.new("about.md")
      page.title = "About"
      page.url = "/about/"
      page.render = true
      page.raw_content = "English content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Llms.generate_full([page], config, output_dir)

        content = File.read(File.join(output_dir, "llms-full.txt"))
        content.should_not contain("Language:")
      end
    end
  end
end

describe Hwaro::Models::LlmsConfig do
  it "has default values" do
    config = Hwaro::Models::LlmsConfig.new
    config.enabled.should be_true
    config.filename.should eq("llms.txt")
    config.instructions.should eq("")
    config.full_enabled.should be_false
    config.full_filename.should eq("llms-full.txt")
  end

  it "allows setting enabled" do
    config = Hwaro::Models::LlmsConfig.new
    config.enabled = true
    config.enabled.should be_true
  end

  it "allows setting custom filename" do
    config = Hwaro::Models::LlmsConfig.new
    config.filename = "custom.txt"
    config.filename.should eq("custom.txt")
  end

  it "allows setting instructions" do
    config = Hwaro::Models::LlmsConfig.new
    config.instructions = "Do not crawl private pages."
    config.instructions.should eq("Do not crawl private pages.")
  end

  it "allows setting full_enabled" do
    config = Hwaro::Models::LlmsConfig.new
    config.full_enabled = true
    config.full_enabled.should be_true
  end

  it "allows setting full_filename" do
    config = Hwaro::Models::LlmsConfig.new
    config.full_filename = "all-content.txt"
    config.full_filename.should eq("all-content.txt")
  end
end
