require "../../../spec_helper"
require "../../../support/build_helper"

describe Hwaro::Content::Seo::Feeds do
  it "streams the same RSS bytes as the string API and custom writer" do
    feeds = Hwaro::Content::Seo::Feeds
    config = Hwaro::Models::Config.new
    config.base_url = "https://example.org"
    page = Hwaro::Models::Page.new("article.md")
    page.title = "One & two"
    page.url = "/article/"
    page.content = "<p>한글 &amp; text ]]></p>" * 1500
    Dir.mktmpdir do |dir|
      expected = feeds.generate_rss([page], config, "news.xml", false, "News", "")
      path = feeds.process_feed([page], config, dir, "news.xml", "News")
      File.read(path).should eq(expected)
      written = [] of {String, String}
      writer = ->(file : String, content : String) { written << {file, content}; nil }
      feeds.process_feed([page], config, dir, "news.xml", "News", writer: writer)
      written.should eq([{path, expected}])
    end
  end

  it "keeps the full sort order and caller array for bounded feeds" do
    config = Hwaro::Models::Config.new
    config.feeds.type = "json"
    config.feeds.full_content = false
    pages = Array.new(300) do |i|
      page = Hwaro::Models::Page.new("p#{i}.md")
      page.url = "/#{i}/"
      page.title = "Entry #{i}"
      page.description = "Description"
      page.date = Time.utc(2025, 1, i % 7 + 1) if i % 9 == 0
      page.updated = Time.utc(2025, 1, 8) if i % 32 == 0
      page
    end
    original = pages.dup
    sorted = pages.sort { |a, b| Hwaro::Utils::SortUtils.compare_by_date(a, b) }
    Dir.mktmpdir do |dir|
      [1, 10, 64, 65, 400, 0].each do |limit|
        config.feeds.limit = limit
        file = Hwaro::Content::Seo::Feeds.process_feed(pages, config, dir, "test.json", "Test")
        titles = JSON.parse(File.read(file))["items"].as_a.map(&.["title"].as_s)
        titles.should eq((limit > 0 ? sorted.first(limit) : sorted).map(&.title))
        pages.should eq(original)
      end
    end
  end

  describe "full_content = false" do
    it "uses the <!-- more --> summary in Atom and JSON content, as RSS does" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = false

      page = Hwaro::Models::Page.new("post.md")
      page.title = "P"
      page.url = "/post/"
      page.content = "<p>Teaser.</p>\n<p>SECRET rest</p>"
      page.summary_html = "<p>Teaser.</p>"

      atom = Hwaro::Content::Seo::Feeds.generate_atom([page], config, "atom.xml", true, "T", "")
      atom.should contain(%(<content type="text">Teaser.</content>))
      atom.should_not contain("SECRET")
      json = Hwaro::Content::Seo::Feeds.generate_json([page], config, "feed.json", true, "T", "")
      json.should contain(%("content_text": "Teaser."))
      json.should_not contain("SECRET")
    end
  end

  describe "content:encoded" do
    it "drops the U+FFFE/U+FFFF noncharacters inside CDATA" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = true

      page = Hwaro::Models::Page.new("post.md")
      page.title = "P"
      page.url = "/post/"
      page.content = "<p>a\uFFFEb\uFFFFc</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss([page], config, "rss.xml", false, "T", "")
      rss.should contain("<![CDATA[<p>abc</p>]]>")
    end
  end

  describe "multilingual feeds" do
    it "filters main feed to default language pages when default_language_only is true (default)" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.description = "A test site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello World"
      en_page.url = "/posts/hello/"
      en_page.language = nil # default language
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English content"

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page], config, output_dir)

        # Main feed should only contain default language pages
        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("Hello World")
        main_feed.should_not contain("안녕하세요")
      end
    end

    it "generates per-language feed for non-default languages" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.description = "A test site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello World"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English content"

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page], config, output_dir)

        # Korean feed should exist at /ko/rss.xml
        ko_feed_path = File.join(output_dir, "ko", "rss.xml")
        File.exists?(ko_feed_path).should be_true

        ko_feed = File.read(ko_feed_path)
        ko_feed.should contain("안녕하세요")
        ko_feed.should_not contain("Hello World")
      end
    end

    it "regenerates on a warm build when only a language feed is missing" do
      # The warm-build skip probed the main feed alone, so a deleted
      # ko/rss.xml was never written again by `build --cache`.
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.base_url = "https://example.com"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello World"
      en_page.url = "/posts/hello/"
      en_page.render = true
      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.render = true

      Dir.mktmpdir do |output_dir|
        File.write(File.join(output_dir, "rss.xml"), "sentinel-main")

        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page], config, output_dir, skip_if_unchanged: true)

        File.read(File.join(output_dir, "ko", "rss.xml")).should contain("안녕하세요")

        # With every feed present the skip still holds.
        File.write(File.join(output_dir, "rss.xml"), "sentinel-main")
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page], config, output_dir, skip_if_unchanged: true)
        File.read(File.join(output_dir, "rss.xml")).should eq("sentinel-main")
      end
    end

    it "generates atom feed per language when feed type is atom" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)

        ko_feed_path = File.join(output_dir, "ko", "atom.xml")
        File.exists?(ko_feed_path).should be_true

        ko_feed = File.read(ko_feed_path)
        ko_feed.should contain("<feed xmlns=\"http://www.w3.org/2005/Atom\" xml:lang=\"ko\">")
        ko_feed.should contain("안녕하세요")
      end
    end

    it "does not generate language feed when generate_feed is false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"

      ko_config = Hwaro::Models::LanguageConfig.new("ko")
      ko_config.generate_feed = false
      config.languages["ko"] = ko_config

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)

        File.exists?(File.join(output_dir, "ko", "rss.xml")).should be_false
      end
    end

    it "does not generate language feed when the language has no content pages" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"

      # fr has generate_feed=true (default) but no fr content pages — its
      # feed's channel <link> would point at a non-existent /fr/ home (404).
      config.languages["fr"] = Hwaro::Models::LanguageConfig.new("fr")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello World"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page], config, output_dir)

        File.exists?(File.join(output_dir, "fr", "rss.xml")).should be_false
      end
    end

    it "generates feeds for multiple non-default languages" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      config.languages["ja"] = Hwaro::Models::LanguageConfig.new("ja")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English"

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어"

      ja_page = Hwaro::Models::Page.new("posts/hello.ja.md")
      ja_page.title = "こんにちは"
      ja_page.url = "/ja/posts/hello/"
      ja_page.language = "ja"
      ja_page.draft = false
      ja_page.render = true
      ja_page.is_index = false
      ja_page.raw_content = "日本語"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page, ja_page], config, output_dir)

        # Main feed = English only
        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("Hello")
        main_feed.should_not contain("안녕하세요")
        main_feed.should_not contain("こんにちは")

        # Korean feed
        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("안녕하세요")
        ko_feed.should_not contain("Hello")
        ko_feed.should_not contain("こんにちは")

        # Japanese feed
        ja_feed = File.read(File.join(output_dir, "ja", "rss.xml"))
        ja_feed.should contain("こんにちは")
        ja_feed.should_not contain("Hello")
        ja_feed.should_not contain("안녕하세요")
      end
    end

    it "includes language tag in RSS for language-specific feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.description = "A test site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("<language>ko</language>")
      end
    end

    it "does not include language tag in main RSS feed" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page], config, output_dir)

        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should_not contain("<language>")
      end
    end

    it "uses language name in feed title" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "My Site"
      config.default_language = "en"

      ko_config = Hwaro::Models::LanguageConfig.new("ko")
      ko_config.language_name = "한국어"
      config.languages["ko"] = ko_config

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("<title>My Site (한국어)</title>")
      end
    end

    it "generates correct self-referencing link for language feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("atom:link href=\"https://example.com/ko/rss.xml\"")
      end
    end

    it "links a language feed to the site root when the language has no homepage" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.base_url = "https://example.com/sub"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕"
      ko_page.url = "/sub/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.raw_content = "x"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)
        File.read(File.join(output_dir, "ko", "rss.xml")).should contain("<link>https://example.com/sub/</link>")
      end

      ko_home = Hwaro::Models::Section.new("_index.ko.md")
      ko_home.is_index = true
      ko_home.language = "ko"
      ko_home.url = "/sub/ko/"
      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_home, ko_page], config, output_dir)
        File.read(File.join(output_dir, "ko", "rss.xml")).should contain("<link>https://example.com/sub/ko/</link>")
      end
    end

    it "excludes draft pages from language feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      published = Hwaro::Models::Page.new("posts/hello.ko.md")
      published.title = "Published Korean"
      published.url = "/ko/posts/hello/"
      published.language = "ko"
      published.draft = false
      published.render = true
      published.is_index = false
      published.raw_content = "Published"

      draft = Hwaro::Models::Page.new("posts/draft.ko.md")
      draft.title = "Draft Korean"
      draft.url = "/ko/posts/draft/"
      draft.language = "ko"
      draft.draft = true
      draft.render = true
      draft.is_index = false
      draft.raw_content = "Draft"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([published, draft], config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("Published Korean")
        ko_feed.should_not contain("Draft Korean")
      end
    end

    it "excludes section pages from language feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      section = Hwaro::Models::Section.new("posts/_index.ko.md")
      section.title = "게시물"
      section.url = "/ko/posts/"
      section.section = "posts"
      section.language = "ko"
      section.draft = false
      section.render = true
      section.is_index = true
      section.raw_content = ""

      post = Hwaro::Models::Page.new("posts/hello.ko.md")
      post.title = "안녕하세요"
      post.url = "/ko/posts/hello/"
      post.language = "ko"
      post.draft = false
      post.render = true
      post.is_index = false
      post.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([section.as(Hwaro::Models::Page), post], config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("안녕하세요")
        ko_feed.should_not contain("게시물")
      end
    end

    it "applies section filter to language feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.sections = ["posts"]
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      blog_post = Hwaro::Models::Page.new("posts/hello.ko.md")
      blog_post.title = "Blog Korean"
      blog_post.url = "/ko/posts/hello/"
      blog_post.section = "posts"
      blog_post.language = "ko"
      blog_post.draft = false
      blog_post.render = true
      blog_post.is_index = false
      blog_post.raw_content = "Blog content"

      docs_page = Hwaro::Models::Page.new("docs/guide.ko.md")
      docs_page.title = "Docs Korean"
      docs_page.url = "/ko/docs/guide/"
      docs_page.section = "docs"
      docs_page.language = "ko"
      docs_page.draft = false
      docs_page.render = true
      docs_page.is_index = false
      docs_page.raw_content = "Docs content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([blog_post, docs_page], config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("Blog Korean")
        ko_feed.should_not contain("Docs Korean")
      end
    end

    it "does not generate language feeds when site is not multilingual" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      # No additional languages configured

      page = Hwaro::Models::Page.new("posts/hello.md")
      page.title = "Hello"
      page.url = "/posts/hello/"
      page.draft = false
      page.render = true
      page.is_index = false
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        # Main feed should exist
        File.exists?(File.join(output_dir, "rss.xml")).should be_true

        # No language subdirectories should be created
        Dir.exists?(File.join(output_dir, "en")).should be_false
      end
    end

    it "does not generate language feeds when main feed is disabled" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = false
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_page], config, output_dir)

        # Global [feeds] enabled=false means no feeds at all: per-language
        # generate_feed only opts OUT within a globally-enabled config.
        File.exists?(File.join(output_dir, "ko", "rss.xml")).should be_false
      end
    end

    it "includes xml:lang attribute in atom feed for language-specific feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ja"] = Hwaro::Models::LanguageConfig.new("ja")

      ja_page = Hwaro::Models::Page.new("posts/hello.ja.md")
      ja_page.title = "こんにちは"
      ja_page.url = "/ja/posts/hello/"
      ja_page.language = "ja"
      ja_page.draft = false
      ja_page.render = true
      ja_page.is_index = false
      ja_page.raw_content = "日本語コンテンツ"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ja_page], config, output_dir)

        ja_feed = File.read(File.join(output_dir, "ja", "atom.xml"))
        ja_feed.should contain("xml:lang=\"ja\"")
        ja_feed.should contain("こんにちは")
      end
    end

    it "does not include xml:lang in main atom feed" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page], config, output_dir)

        main_feed = File.read(File.join(output_dir, "atom.xml"))
        main_feed.should_not contain("xml:lang=")
      end
    end

    it "respects feed limit for language feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.limit = 2
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      pages = (1..5).map do |i|
        page = Hwaro::Models::Page.new("posts/post#{i}.ko.md")
        page.title = "Korean Post #{i}"
        page.url = "/ko/posts/post#{i}/"
        page.language = "ko"
        page.date = Time.utc(2024, i, 1)
        page.draft = false
        page.render = true
        page.is_index = false
        page.raw_content = "Content #{i}"
        page
      end

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate(pages, config, output_dir)

        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.scan(/<item>/).size.should eq(2)
        # Should include the 2 newest (Post 5 and Post 4)
        ko_feed.should contain("Korean Post 5")
        ko_feed.should contain("Korean Post 4")
      end
    end

    it "treats pages with nil language as default language in multilingual mode" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      # Page with nil language (should be treated as default "en")
      page_nil = Hwaro::Models::Page.new("posts/hello.md")
      page_nil.title = "Nil Language Page"
      page_nil.url = "/posts/hello/"
      page_nil.language = nil
      page_nil.draft = false
      page_nil.render = true
      page_nil.is_index = false
      page_nil.raw_content = "Content"

      # Page with explicit default language
      page_en = Hwaro::Models::Page.new("posts/world.md")
      page_en.title = "Explicit EN Page"
      page_en.url = "/posts/world/"
      page_en.language = "en"
      page_en.draft = false
      page_en.render = true
      page_en.is_index = false
      page_en.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page_nil, page_en], config, output_dir)

        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("Nil Language Page")
        main_feed.should contain("Explicit EN Page")
      end
    end
  end

  describe "default_language_only option" do
    it "defaults to true" do
      config = Hwaro::Models::Config.new
      config.feeds.default_language_only.should be_true
    end

    it "includes all languages in main feed when default_language_only is false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.default_language_only = false
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.description = "A test site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello World"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English content"

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page], config, output_dir)

        # Main feed should contain ALL languages
        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("Hello World")
        main_feed.should contain("안녕하세요")
      end
    end

    it "still generates per-language feeds when default_language_only is false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.default_language_only = false
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello World"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English content"

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어 콘텐츠"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page], config, output_dir)

        # Per-language feed should still exist
        ko_feed_path = File.join(output_dir, "ko", "rss.xml")
        File.exists?(ko_feed_path).should be_true

        ko_feed = File.read(ko_feed_path)
        ko_feed.should contain("안녕하세요")
        ko_feed.should_not contain("Hello World")
      end
    end

    it "includes all languages in main feed with multiple languages when false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.default_language_only = false
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      config.languages["ja"] = Hwaro::Models::LanguageConfig.new("ja")

      en_page = Hwaro::Models::Page.new("posts/hello.md")
      en_page.title = "Hello"
      en_page.url = "/posts/hello/"
      en_page.language = nil
      en_page.draft = false
      en_page.render = true
      en_page.is_index = false
      en_page.raw_content = "English"

      ko_page = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_page.title = "안녕하세요"
      ko_page.url = "/ko/posts/hello/"
      ko_page.language = "ko"
      ko_page.draft = false
      ko_page.render = true
      ko_page.is_index = false
      ko_page.raw_content = "한국어"

      ja_page = Hwaro::Models::Page.new("posts/hello.ja.md")
      ja_page.title = "こんにちは"
      ja_page.url = "/ja/posts/hello/"
      ja_page.language = "ja"
      ja_page.draft = false
      ja_page.render = true
      ja_page.is_index = false
      ja_page.raw_content = "日本語"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_page, ko_page, ja_page], config, output_dir)

        # Main feed should contain all three languages
        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("Hello")
        main_feed.should contain("안녕하세요")
        main_feed.should contain("こんにちは")
        main_feed.scan(/<item>/).size.should eq(3)

        # Per-language feeds still separate
        ko_feed = File.read(File.join(output_dir, "ko", "rss.xml"))
        ko_feed.should contain("안녕하세요")
        ko_feed.should_not contain("Hello")

        ja_feed = File.read(File.join(output_dir, "ja", "rss.xml"))
        ja_feed.should contain("こんにちは")
        ja_feed.should_not contain("Hello")
      end
    end

    it "has no effect on non-multilingual sites" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.default_language_only = true
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      # No additional languages — not multilingual

      page = Hwaro::Models::Page.new("posts/hello.md")
      page.title = "Hello"
      page.url = "/posts/hello/"
      page.draft = false
      page.render = true
      page.is_index = false
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("Hello")
      end
    end

    it "applies section filter together with default_language_only false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.default_language_only = false
      config.feeds.sections = ["posts"]
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      en_post = Hwaro::Models::Page.new("posts/hello.md")
      en_post.title = "EN Post"
      en_post.url = "/posts/hello/"
      en_post.section = "posts"
      en_post.language = nil
      en_post.draft = false
      en_post.render = true
      en_post.is_index = false
      en_post.raw_content = "English"

      ko_post = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_post.title = "KO Post"
      ko_post.url = "/ko/posts/hello/"
      ko_post.section = "posts"
      ko_post.language = "ko"
      ko_post.draft = false
      ko_post.render = true
      ko_post.is_index = false
      ko_post.raw_content = "한국어"

      ko_docs = Hwaro::Models::Page.new("docs/guide.ko.md")
      ko_docs.title = "KO Docs"
      ko_docs.url = "/ko/docs/guide/"
      ko_docs.section = "docs"
      ko_docs.language = "ko"
      ko_docs.draft = false
      ko_docs.render = true
      ko_docs.is_index = false
      ko_docs.raw_content = "문서"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([en_post, ko_post, ko_docs], config, output_dir)

        # Main feed includes both languages but only "posts" section
        main_feed = File.read(File.join(output_dir, "rss.xml"))
        main_feed.should contain("EN Post")
        main_feed.should contain("KO Post")
        main_feed.should_not contain("KO Docs")
      end
    end
  end

  describe ".generate" do
    it "does not generate feeds when disabled" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = false

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([] of Hwaro::Models::Page, config, output_dir)
        File.exists?(File.join(output_dir, "rss.xml")).should be_false
        File.exists?(File.join(output_dir, "atom.xml")).should be_false
      end
    end

    it "generates RSS feed when enabled with default settings" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.description = "A test site"

      page = Hwaro::Models::Page.new("blog/post.md")
      page.title = "Test Post"
      page.url = "/blog/post/"
      page.draft = false
      page.render = true
      page.is_index = false
      page.raw_content = "Hello World"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        feed_path = File.join(output_dir, "rss.xml")
        File.exists?(feed_path).should be_true

        content = File.read(feed_path)
        content.should contain("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        content.should contain("<rss version=\"2.0\"")
        content.should contain("<title>Test Site</title>")
        content.should contain("<description>A test site</description>")
      end
    end

    it "keeps the path-sort-first page when two pages collide on one URL (matches the written output)" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      winner = Hwaro::Models::Page.new("posts/2025/foo.md")
      winner.title = "Winner (written to disk)"
      winner.url = "/foo/"
      winner.render = true
      winner.raw_content = "a"

      loser = Hwaro::Models::Page.new("posts/2026/foo.md")
      loser.title = "Loser (suppressed on disk)"
      loser.url = "/foo/"
      loser.render = true
      loser.raw_content = "b"

      Dir.mktmpdir do |output_dir|
        # Later-path page listed FIRST: the dedupe must pick by path sort
        # (compute_output_url_winners' rule), not by input order.
        Hwaro::Content::Seo::Feeds.generate([loser, winner], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Winner (written to disk)")
        content.should_not contain("Loser (suppressed on disk)")
      end
    end

    it "generates Atom feed when type is atom" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "Atom Site"
      config.description = "An atom test"

      page = Hwaro::Models::Page.new("blog/post.md")
      page.title = "Atom Post"
      page.url = "/blog/post/"
      page.draft = false
      page.render = true
      page.is_index = false
      page.raw_content = "Content here"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        actual_path = File.join(output_dir, "atom.xml")
        File.exists?(actual_path).should be_true

        content = File.read(actual_path)
        content.should contain("<feed xmlns=\"http://www.w3.org/2005/Atom\">")
        content.should contain("<title>Atom Site</title>")
      end
    end

    it "excludes draft pages" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      published = Hwaro::Models::Page.new("blog/published.md")
      published.title = "Published Post"
      published.url = "/blog/published/"
      published.draft = false
      published.render = true
      published.is_index = false
      published.raw_content = "Published content"

      draft = Hwaro::Models::Page.new("blog/draft.md")
      draft.title = "Draft Post"
      draft.url = "/blog/draft/"
      draft.draft = true
      draft.render = true
      draft.is_index = false
      draft.raw_content = "Draft content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([published, draft], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Published Post")
        content.should_not contain("Draft Post")
      end
    end

    it "excludes pages with render = false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      rendered = Hwaro::Models::Page.new("blog/rendered.md")
      rendered.title = "Rendered"
      rendered.url = "/blog/rendered/"
      rendered.draft = false
      rendered.render = true
      rendered.is_index = false
      rendered.raw_content = "Rendered content"

      hidden = Hwaro::Models::Page.new("blog/hidden.md")
      hidden.title = "Hidden"
      hidden.url = "/blog/hidden/"
      hidden.draft = false
      hidden.render = false
      hidden.is_index = false
      hidden.raw_content = "Hidden content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([rendered, hidden], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Rendered")
        content.should_not contain("Hidden")
      end
    end

    it "excludes section index pages (_index.md)" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      regular = Hwaro::Models::Page.new("blog/post.md")
      regular.title = "Regular Post"
      regular.url = "/blog/post/"
      regular.draft = false
      regular.render = true
      regular.is_index = false
      regular.raw_content = "Post content"

      # Section index (_index.md) should be excluded from feeds
      section_index = Hwaro::Models::Section.new("blog/_index.md")
      section_index.title = "Blog Index"
      section_index.url = "/blog/"
      section_index.section = "blog"
      section_index.draft = false
      section_index.render = true
      section_index.is_index = true
      section_index.raw_content = "Index content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([regular, section_index.as(Hwaro::Models::Page)], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Regular Post")
        content.should_not contain("Blog Index")
      end
    end

    it "includes page bundle (index.md) pages in feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      # Page bundle (index.md) — this is a content page, NOT a section index
      page_bundle = Hwaro::Models::Page.new("blog/my-post/index.md")
      page_bundle.title = "My Post"
      page_bundle.url = "/blog/my-post/"
      page_bundle.section = "blog"
      page_bundle.draft = false
      page_bundle.render = true
      page_bundle.is_index = true # index.md sets is_index = true
      page_bundle.raw_content = "Page bundle content"

      # Section index (_index.md) — should be excluded
      section_index = Hwaro::Models::Section.new("blog/_index.md")
      section_index.title = "Blog Index"
      section_index.url = "/blog/"
      section_index.section = "blog"
      section_index.draft = false
      section_index.render = true
      section_index.is_index = true
      section_index.raw_content = "Index content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page_bundle, section_index.as(Hwaro::Models::Page)], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("My Post")
        content.should_not contain("Blog Index")
      end
    end

    it "includes nested subsection pages when parent section is in sections filter" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.sections = ["posts"]
      config.base_url = "https://example.com"
      config.title = "Test Site"

      # Page in a nested subsection (e.g., content/posts/2026/10years/index.md)
      nested_post = Hwaro::Models::Page.new("posts/2026/10years/index.md")
      nested_post.title = "Nested Post"
      nested_post.url = "/posts/2026/10years/"
      nested_post.section = "posts/2026"
      nested_post.draft = false
      nested_post.render = true
      nested_post.is_index = true
      nested_post.raw_content = "Nested content"

      # Page in a different section
      docs_page = Hwaro::Models::Page.new("docs/guide.md")
      docs_page.title = "Docs Guide"
      docs_page.url = "/docs/guide/"
      docs_page.section = "docs"
      docs_page.draft = false
      docs_page.render = true
      docs_page.is_index = false
      docs_page.raw_content = "Docs content"

      # Page directly in the posts section
      direct_post = Hwaro::Models::Page.new("posts/hello.md")
      direct_post.title = "Direct Post"
      direct_post.url = "/posts/hello/"
      direct_post.section = "posts"
      direct_post.draft = false
      direct_post.render = true
      direct_post.is_index = false
      direct_post.raw_content = "Direct content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([nested_post, docs_page, direct_post], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Nested Post")
        content.should contain("Direct Post")
        content.should_not contain("Docs Guide")
      end
    end

    it "does not include pages from unrelated sections with similar prefixes" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.sections = ["post"]
      config.base_url = "https://example.com"
      config.title = "Test Site"

      # "posts" should NOT match section filter "post" (no false prefix match)
      posts_page = Hwaro::Models::Page.new("posts/hello.md")
      posts_page.title = "Posts Hello"
      posts_page.url = "/posts/hello/"
      posts_page.section = "posts"
      posts_page.draft = false
      posts_page.render = true
      posts_page.is_index = false
      posts_page.raw_content = "Content"

      # "post" should match section filter "post"
      post_page = Hwaro::Models::Page.new("post/hello.md")
      post_page.title = "Post Hello"
      post_page.url = "/post/hello/"
      post_page.section = "post"
      post_page.draft = false
      post_page.render = true
      post_page.is_index = false
      post_page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([posts_page, post_page], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Post Hello")
        content.should_not contain("Posts Hello")
      end
    end

    it "uses custom filename" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "feed.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.draft = false
      page.render = true
      page.is_index = false
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        File.exists?(File.join(output_dir, "feed.xml")).should be_true
        File.exists?(File.join(output_dir, "rss.xml")).should be_false
      end
    end

    it "filters by section when sections are configured" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.sections = ["blog"]
      config.base_url = "https://example.com"
      config.title = "Test Site"

      blog_post = Hwaro::Models::Page.new("blog/post.md")
      blog_post.title = "Blog Post"
      blog_post.url = "/blog/post/"
      blog_post.section = "blog"
      blog_post.draft = false
      blog_post.render = true
      blog_post.is_index = false
      blog_post.raw_content = "Blog content"

      docs_page = Hwaro::Models::Page.new("docs/guide.md")
      docs_page.title = "Docs Guide"
      docs_page.url = "/docs/guide/"
      docs_page.section = "docs"
      docs_page.draft = false
      docs_page.render = true
      docs_page.is_index = false
      docs_page.raw_content = "Docs content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([blog_post, docs_page], config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("Blog Post")
        content.should_not contain("Docs Guide")
      end
    end

    it "respects feed limit" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.limit = 2
      config.base_url = "https://example.com"
      config.title = "Test Site"

      pages = (1..5).map do |i|
        page = Hwaro::Models::Page.new("post#{i}.md")
        page.title = "Post #{i}"
        page.url = "/post#{i}/"
        page.date = Time.utc(2024, i, 1)
        page.draft = false
        page.render = true
        page.is_index = false
        page.raw_content = "Content #{i}"
        page
      end

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate(pages, config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        # Only 2 items should be present (the two newest by date)
        content.scan(/<item>/).size.should eq(2)
      end
    end

    it "does not limit when limit is 0" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.limit = 0
      config.base_url = "https://example.com"
      config.title = "Test Site"

      pages = (1..3).map do |i|
        page = Hwaro::Models::Page.new("post#{i}.md")
        page.title = "Post #{i}"
        page.url = "/post#{i}/"
        page.date = Time.utc(2024, i, 1)
        page.draft = false
        page.render = true
        page.is_index = false
        page.raw_content = "Content #{i}"
        page
      end

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate(pages, config, output_dir)

        content = File.read(File.join(output_dir, "rss.xml"))
        content.scan(/<item>/).size.should eq(3)
      end
    end

    it "generates section feeds when section has generate_feeds enabled" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = false # Main feed disabled
      config.base_url = "https://example.com"
      config.title = "Test Site"

      section = Hwaro::Models::Section.new("posts/_index.md")
      section.title = "Posts"
      section.url = "/posts/"
      section.section = "posts"
      section.draft = false
      section.render = true
      section.is_index = true
      section.generate_feeds = true
      section.raw_content = ""

      post = Hwaro::Models::Page.new("posts/hello.md")
      post.title = "Hello World"
      post.url = "/posts/hello/"
      post.section = "posts"
      post.draft = false
      post.render = true
      post.is_index = false
      post.raw_content = "Hello content"

      Dir.mktmpdir do |output_dir|
        pages = [section.as(Hwaro::Models::Page), post]
        Hwaro::Content::Seo::Feeds.generate(pages, config, output_dir)

        # Section feed should exist
        section_feed = File.join(output_dir, "posts", "rss.xml")
        File.exists?(section_feed).should be_true

        content = File.read(section_feed)
        content.should contain("Hello World")
      end
    end

    # Regression: a root `_index.md` with generate_feeds resolved to the same
    # file as the site-wide feed and, written second, replaced it with a
    # top-level-pages-only feed whose channel link was `https://x//`.
    describe "a root section with generate_feeds" do
      root_pages = -> {
        root = Hwaro::Models::Section.new("_index.md")
        root.title = "Home"
        root.url = "/"
        root.section = ""
        root.render = true
        root.is_index = true
        root.generate_feeds = true
        root.raw_content = ""

        about = Hwaro::Models::Page.new("about.md")
        about.title = "About"
        about.url = "/about/"
        about.section = ""
        about.render = true
        about.raw_content = "about"

        post = Hwaro::Models::Page.new("posts/p1.md")
        post.title = "P1 Post"
        post.url = "/posts/p1/"
        post.section = "posts"
        post.render = true
        post.raw_content = "p1"

        [root.as(Hwaro::Models::Page), about, post]
      }

      it "does not replace the site-wide feed, and says why" do
        config = Hwaro::Models::Config.new
        config.feeds.enabled = true
        config.base_url = "https://example.com"
        config.title = "Test Site"

        Dir.mktmpdir do |output_dir|
          log = with_captured_log do
            Hwaro::Content::Seo::Feeds.generate(root_pages.call, config, output_dir)
          end
          feed = File.read(File.join(output_dir, "rss.xml"))
          feed.should contain("P1 Post")
          feed.should contain("<title>Test Site</title>")
          feed.should_not contain("https://example.com//")
          log.should contain("rss.xml")

          Hwaro::Content::Seo::Feeds.published_outputs(root_pages.call, config, output_dir)
            .should eq([File.join(output_dir, "rss.xml")])
        end
      end

      it "still writes the root feed when the site feed is disabled, with a clean channel link" do
        config = Hwaro::Models::Config.new
        config.feeds.enabled = false
        config.base_url = "https://example.com"
        config.title = "Test Site"

        Dir.mktmpdir do |output_dir|
          Hwaro::Content::Seo::Feeds.generate(root_pages.call, config, output_dir)
          feed = File.read(File.join(output_dir, "rss.xml"))
          feed.should contain("About")
          feed.should contain("<link>https://example.com/</link>")
          feed.should_not contain("https://example.com//")
        end
      end
    end
  end

  describe ".generate_rss" do
    it "produces valid RSS 2.0 XML structure" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "RSS Test"
      config.description = "Testing RSS"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "First Post"
      page.url = "/post/"
      page.raw_content = "Post content here"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "RSS Test", ""
      )

      rss.should contain("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
      rss.should contain("<rss version=\"2.0\"")
      rss.should contain("xmlns:atom=\"http://www.w3.org/2005/Atom\"")
      rss.should contain("<channel>")
      rss.should contain("</channel>")
      rss.should contain("</rss>")
    end

    it "includes channel metadata" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "My Blog"
      config.description = "A developer blog"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [] of Hwaro::Models::Page, config, "rss.xml", false, "My Blog", ""
      )

      rss.should contain("<title>My Blog</title>")
      # Channel <link> ends with "/" to match the homepage canonical.
      rss.should contain("<link>https://example.com/</link>")
      rss.should contain("<description>A developer blog</description>")
    end

    # Regression (#10/#11): with an empty base_url the channel <link> must not
    # be an empty (invalid) element — it falls back to "/" (site root).
    it "emits a non-empty channel link when base_url is empty" do
      config = Hwaro::Models::Config.new
      config.base_url = ""
      config.title = "My Blog"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [] of Hwaro::Models::Page, config, "rss.xml", false, "My Blog", ""
      )

      rss.should contain("<link>/</link>")
      rss.should_not contain("<link></link>")
    end

    # Regression (#6): full_content feed bodies must absolutize relative links
    # so readers (which resolve content out of page context) don't break them.
    it "absolutizes relative links in <content:encoded> against the page URL" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = true

      page = Hwaro::Models::Page.new("guide/config.md")
      page.title = "Config"
      page.url = "/guide/config/"
      page.content = %(<p><a href="../quick-start/">start</a> <img src="/img/a.png"/></p>)

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Blog", ""
      )

      rss.should contain("https://example.com/guide/quick-start/")
      rss.should contain("https://example.com/img/a.png")
    end

    it "includes self-referencing atom:link" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "Test"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [] of Hwaro::Models::Page, config, "rss.xml", false, "Test", ""
      )

      rss.should contain("atom:link href=\"https://example.com/rss.xml\"")
      rss.should contain("rel=\"self\"")
      rss.should contain("type=\"application/rss+xml\"")
    end

    it "includes item elements for each page" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page1 = Hwaro::Models::Page.new("post1.md")
      page1.title = "Post One"
      page1.url = "/blog/post-one/"
      page1.raw_content = "Content one"

      page2 = Hwaro::Models::Page.new("post2.md")
      page2.title = "Post Two"
      page2.url = "/blog/post-two/"
      page2.raw_content = "Content two"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page1, page2], config, "rss.xml", false, "Blog", ""
      )

      rss.scan(/<item>/).size.should eq(2)
      rss.should contain("<title>Post One</title>")
      rss.should contain("<title>Post Two</title>")
      rss.should contain("<link>https://example.com/blog/post-one/</link>")
      rss.should contain("<link>https://example.com/blog/post-two/</link>")
    end

    it "includes guid element for each item" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Test"
      page.url = "/test/"
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<guid>https://example.com/test/</guid>")
    end

    it "includes pubDate when page has a date" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Dated Post"
      page.url = "/post/"
      page.date = Time.utc(2024, 6, 15, 10, 30, 0)
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<pubDate>")
    end

    it "prefers updated date over date for pubDate" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Updated Post"
      page.url = "/post/"
      page.date = Time.utc(2024, 1, 1)
      page.updated = Time.utc(2024, 6, 15)
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<pubDate>")
    end

    it "does not include pubDate when page has no date" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Undated Post"
      page.url = "/post/"
      page.date = nil
      page.updated = nil
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should_not contain("<pubDate>")
    end

    # Regression for https://github.com/hahwul/hwaro/issues/487
    # Per RFC 822/2822, day-of-month must be two digits; some readers reject
    # single-digit days.
    it "uses two-digit day-of-month in pubDate (RFC 822)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Single-digit Day"
      page.url = "/post/"
      page.date = Time.utc(2026, 3, 4, 12, 0, 0)
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<pubDate>Wed, 04 Mar 2026 12:00:00 +0000</pubDate>")
    end

    # Regression for https://github.com/hahwul/hwaro/issues/487
    # Date-only TOML/YAML values are anchored to the build host's local TZ by
    # the parser; converting them to UTC at output time used to push the
    # calendar date back by one day on `+09:00` hosts.
    it "preserves the calendar date for TZ-less midnight values" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Date Only"
      page.url = "/post/"
      # What a TOML local-date (`date = 2026-03-05`) becomes after parsing:
      # midnight in the host's local zone.
      page.date = Time.local(2026, 3, 5, 0, 0, 0, location: Time::Location.local)
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<pubDate>Thu, 05 Mar 2026 00:00:00 +0000</pubDate>")
    end

    it "includes description with content" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "# Hello\n\nThis is my post content."

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<description>")
    end

    # Regressions for gh#526.
    it "uses frontmatter description for the item summary (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = "Hand-written summary"
      page.raw_content = "# Hello\n\nThis is the body that should NOT replace the description."
      page.content = "<h1>Hello</h1>\n<p>This is the body that should NOT replace the description.</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<description>Hand-written summary</description>")
      rss.should_not contain("<description>&lt;h1&gt;Hello")
    end

    it "HTML-escapes a plain-text description before the XML pass" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = %(a <b> & "c" it's &amp; 한글)

      rss = Hwaro::Content::Seo::Feeds.generate_rss([page], config, "rss.xml", false, "Test", "")

      # Decoded once, a reader sees `a &lt;b&gt; &amp; ...` HTML that renders as the author's text.
      rss.should contain("<description>a &amp;lt;b&amp;gt; &amp;amp; &quot;c&quot; it&apos;s &amp;amp;amp; 한글</description>")
    end

    it "keeps Atom text and JSON Feed summary as plain text (escaped once)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = false

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = "a <b> & c"

      atom = Hwaro::Content::Seo::Feeds.generate_atom([page], config, "atom.xml", true, "T", "")
      atom.should contain(%(<content type="text">a &lt;b&gt; &amp; c</content>))
      json = Hwaro::Content::Seo::Feeds.generate_json([page], config, "feed.json", true, "T", "")
      json.should contain(%("summary": "a <b> & c"))
    end

    it "strips markup from a <!-- more --> summary instead of dumping raw markdown (gh#491)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      # No frontmatter description: the feed should use the summary, but as
      # plain text — not the raw markdown chunk with `##` and code fences.
      page.summary = "## Intro\n\nHello world"
      page.summary_html = "<h2>Intro</h2>\n<p>Hello world</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<description>Intro Hello world</description>")
      rss.should_not contain("##")
    end

    it "emits <content:encoded> with the full body when full_content is on (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = true

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = "Summary"
      page.content = "<p>Full <strong>body</strong>.</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("xmlns:content=\"http://purl.org/rss/1.0/modules/content/\"")
      rss.should contain("<content:encoded><![CDATA[<p>Full <strong>body</strong>.</p>]]></content:encoded>")
    end

    it "skips <content:encoded> when full_content is off (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = false

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = "Summary"
      page.content = "<p>Full body.</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should_not contain("<content:encoded>")
    end

    it "emits <category> per tag and per taxonomy term (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["crystal", "rss"]
      page.taxonomies = {
        "categories" => ["programming"],
        "authors"    => ["alice"],
      }
      page.raw_content = "Body"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<category>crystal</category>")
      rss.should contain("<category>rss</category>")
      rss.should contain("<category>programming</category>")
      rss.should contain("<category>alice</category>")
    end

    it "deduplicates categories that overlap tags and taxonomies (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["crystal"]
      page.taxonomies = {
        "tags" => ["crystal"], # overlap with page.tags
      }
      page.raw_content = "Body"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.scan(/<category>crystal<\/category>/).size.should eq(1)
    end

    it "escapes ]]> sequences inside CDATA bodies (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = true

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = "Summary"
      page.content = "<p>before ]]> after</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      # The inner ]]> must be split so the outer CDATA terminates
      # only at the synthetic closing `]]>`.
      rss.should contain("]]]]><![CDATA[>")
      rss.scan(/]]>/).size.should eq(2)
    end

    # Regression: XML 1.0 forbids U+0000-0008, 000B, 000C and 000E-001F even
    # inside CDATA, so one form feed in a body made the whole feed unparseable.
    it "drops XML-illegal control characters from CDATA bodies" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.full_content = true

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.description = "Summary"
      page.content = "<p>hello \f world \b bs \u0000 nul\tkeep\nline</p>"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<![CDATA[<p>hello  world  bs  nul\tkeep\nline</p>]]>")
      rss.each_char.none? { |c| c.ord < 0x20 && !{'\t', '\n', '\r'}.includes?(c) }.should be_true
    end

    it "escapes XML special characters in title" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Tom & Jerry's <Adventure>"
      page.url = "/post/"
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("Tom &amp; Jerry&apos;s &lt;Adventure&gt;")
      rss.should_not contain("Tom & Jerry")
    end

    it "escapes XML in channel metadata" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "Tom & Jerry"
      config.description = "A <great> site"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [] of Hwaro::Models::Page, config, "rss.xml", false, "Tom & Jerry", ""
      )

      rss.should contain("<title>Tom &amp; Jerry</title>")
      rss.should contain("<description>A &lt;great&gt; site</description>")
    end

    it "handles page URL without leading slash" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "blog/post/"
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<link>https://example.com/blog/post/</link>")
    end

    it "handles empty base_url" do
      config = Hwaro::Models::Config.new
      config.base_url = ""

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Content"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [page], config, "rss.xml", false, "Test", ""
      )

      rss.should contain("<link>/post/</link>")
    end

    it "generates self-referencing link with base_path" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [] of Hwaro::Models::Page, config, "rss.xml", false, "Section Feed", "/blog/"
      )

      rss.should contain("https://example.com/blog/rss.xml")
    end

    it "returns empty items section when no pages" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      rss = Hwaro::Content::Seo::Feeds.generate_rss(
        [] of Hwaro::Models::Page, config, "rss.xml", false, "Empty", ""
      )

      rss.scan(/<item>/).size.should eq(0)
      rss.should contain("<channel>")
      rss.should contain("</channel>")
    end
  end

  describe ".generate_atom" do
    it "produces valid Atom XML structure" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "Atom Test"
      config.description = "Testing Atom"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "First Post"
      page.url = "/post/"
      page.raw_content = "Post content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Atom Test", ""
      )

      atom.should contain("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
      atom.should contain("<feed xmlns=\"http://www.w3.org/2005/Atom\">")
      atom.should contain("</feed>")
    end

    it "includes feed-level metadata" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "My Feed"
      config.description = "Feed description"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [] of Hwaro::Models::Page, config, "atom.xml", false, "My Feed", ""
      )

      atom.should contain("<title>My Feed</title>")
      # Atom alternate <link>/<id> end with "/" to match the homepage canonical.
      atom.should contain("<link href=\"https://example.com/\"")
      atom.should contain("<id>https://example.com/</id>")
      atom.should contain("<subtitle>Feed description</subtitle>")
      atom.should contain("<updated>")
    end

    it "includes self-referencing link" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [] of Hwaro::Models::Page, config, "atom.xml", false, "Test", ""
      )

      atom.should contain("href=\"https://example.com/atom.xml\" rel=\"self\"")
    end

    it "does not include subtitle when description is empty" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.description = ""

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [] of Hwaro::Models::Page, config, "atom.xml", false, "Test", ""
      )

      atom.should_not contain("<subtitle>")
    end

    it "includes entry elements for each page" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page1 = Hwaro::Models::Page.new("post1.md")
      page1.title = "Entry One"
      page1.url = "/entry-one/"
      page1.raw_content = "Content one"

      page2 = Hwaro::Models::Page.new("post2.md")
      page2.title = "Entry Two"
      page2.url = "/entry-two/"
      page2.raw_content = "Content two"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page1, page2], config, "atom.xml", false, "Blog", ""
      )

      atom.scan(/<entry>/).size.should eq(2)
      atom.should contain("<title>Entry One</title>")
      atom.should contain("<title>Entry Two</title>")
      atom.should contain("href=\"https://example.com/entry-one/\"")
      atom.should contain("href=\"https://example.com/entry-two/\"")
    end

    it "includes id element for each entry" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      atom.should contain("<id>https://example.com/post/</id>")
    end

    it "includes updated element for entries with dates" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.date = Time.utc(2024, 6, 15, 10, 30, 0)
      page.raw_content = "Content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      # Entry should have <updated> with the date in RFC3339 format
      atom.scan(/<updated>/).size.should be >= 2 # Feed-level + entry-level
    end

    it "includes content element with html type" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "# Hello World"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      atom.should contain("<content type=\"html\">")
    end

    it "uses text content type when is_text is true" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Simple content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", true, "Test", ""
      )

      atom.should contain("<content type=\"text\">")
    end

    it "escapes XML special characters in title" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "C++ & Java: <Comparison>"
      page.url = "/post/"
      page.raw_content = "Content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      atom.should contain("C++ &amp; Java: &lt;Comparison&gt;")
    end

    it "emits <category term> per tag and per taxonomy term (gh#526)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["crystal", "atom"]
      page.taxonomies = {
        "categories" => ["programming"],
      }
      page.raw_content = "Body"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      atom.should contain("<category term=\"crystal\" />")
      atom.should contain("<category term=\"atom\" />")
      atom.should contain("<category term=\"programming\" />")
    end

    it "handles page URL without leading slash" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "blog/post/"
      page.raw_content = "Content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      atom.should contain("href=\"https://example.com/blog/post/\"")
    end

    it "generates self-referencing link with base_path" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [] of Hwaro::Models::Page, config, "atom.xml", false, "Section", "/posts/"
      )

      atom.should contain("https://example.com/posts/atom.xml")
    end

    it "returns empty entries section when no pages" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [] of Hwaro::Models::Page, config, "atom.xml", false, "Empty", ""
      )

      atom.scan(/<entry>/).size.should eq(0)
      atom.should contain("<feed")
      atom.should contain("</feed>")
    end

    it "prefers updated date over date for entry updated element" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.date = Time.utc(2024, 1, 1)
      page.updated = Time.utc(2024, 6, 15)
      page.raw_content = "Content"

      atom = Hwaro::Content::Seo::Feeds.generate_atom(
        [page], config, "atom.xml", false, "Test", ""
      )

      atom.should contain("2024-06-15")
    end
  end

  describe ".process_feed" do
    it "sorts pages by date (newest first)" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"

      old_page = Hwaro::Models::Page.new("old.md")
      old_page.title = "Old Post"
      old_page.url = "/old/"
      old_page.date = Time.utc(2024, 1, 1)
      old_page.raw_content = "Old content"

      new_page = Hwaro::Models::Page.new("new.md")
      new_page.title = "New Post"
      new_page.url = "/new/"
      new_page.date = Time.utc(2024, 12, 1)
      new_page.raw_content = "New content"

      mid_page = Hwaro::Models::Page.new("mid.md")
      mid_page.title = "Mid Post"
      mid_page.url = "/mid/"
      mid_page.date = Time.utc(2024, 6, 1)
      mid_page.raw_content = "Mid content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [old_page, new_page, mid_page], config, output_dir, "rss.xml", "Test", "", false
        )

        content = File.read(File.join(output_dir, "rss.xml"))
        # New should appear before Mid, and Mid before Old
        new_pos = content.index!("New Post")
        mid_pos = content.index!("Mid Post")
        old_pos = content.index!("Old Post")
        new_pos.should be < mid_pos
        mid_pos.should be < old_pos
      end
    end

    it "applies limit to pages" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"
      config.feeds.limit = 2

      pages = (1..5).map do |i|
        page = Hwaro::Models::Page.new("post#{i}.md")
        page.title = "Post #{i}"
        page.url = "/post#{i}/"
        page.date = Time.utc(2024, i, 1)
        page.raw_content = "Content #{i}"
        page
      end

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          pages, config, output_dir, "rss.xml", "Test", "", false
        )

        content = File.read(File.join(output_dir, "rss.xml"))
        content.scan(/<item>/).size.should eq(2)
        # Should include the 2 newest (Post 5 and Post 4)
        content.should contain("Post 5")
        content.should contain("Post 4")
      end
    end

    it "defaults to RSS for unknown feed types" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "unknown_format"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "feed.xml", "Test", "", false
        )

        content = File.read(File.join(output_dir, "feed.xml"))
        content.should contain("<rss version=\"2.0\"")
      end
    end

    it "uses custom filename from parameter" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "my-feed.xml", "My Feed", "", false
        )

        File.exists?(File.join(output_dir, "my-feed.xml")).should be_true
      end
    end

    it "uses default atom filename when custom filename is empty" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "atom"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "", "Test", "", false
        )

        File.exists?(File.join(output_dir, "atom.xml")).should be_true
      end
    end

    it "uses default rss filename when custom filename is empty" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "", "Test", "", false
        )

        File.exists?(File.join(output_dir, "rss.xml")).should be_true
      end
    end

    it "generates atom feed when type is atom" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "atom"

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Atom Post"
      page.url = "/post/"
      page.raw_content = "Content"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "atom.xml", "Atom Feed", "", false
        )

        content = File.read(File.join(output_dir, "atom.xml"))
        content.should contain("<feed xmlns=\"http://www.w3.org/2005/Atom\">")
        content.should contain("Atom Post")
      end
    end

    it "handles truncated content" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"
      config.feeds.truncate = 10

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "This is a very long content that should be truncated to a shorter length."

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "rss.xml", "Test", "", false
        )

        content = File.read(File.join(output_dir, "rss.xml"))
        # Content should be truncated and have "..." appended
        content.should contain("...")
      end
    end

    it "does not truncate content when truncate is 0" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"
      config.feeds.truncate = 0

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.raw_content = "# Hello\n\nFull content here."

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [page], config, output_dir, "rss.xml", "Test", "", false
        )

        content = File.read(File.join(output_dir, "rss.xml"))
        # Should contain HTML-rendered content (not truncated text)
        content.should contain("Full content here")
      end
    end

    it "handles empty pages array" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.feeds.type = "rss"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.process_feed(
          [] of Hwaro::Models::Page, config, output_dir, "rss.xml", "Empty Feed", "", false
        )

        content = File.read(File.join(output_dir, "rss.xml"))
        content.should contain("<channel>")
        content.should contain("<title>Empty Feed</title>")
        content.scan(/<item>/).size.should eq(0)
      end
    end
  end

  describe "item title fallback" do
    it "falls back to the site title for a title-less RSS item (homepage)" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.base_url = "https://example.com"
      config.title = "My Site"
      config.description = "desc"

      home = Hwaro::Models::Page.new("index.md")
      home.title = "" # title-less root index
      home.url = "/"
      home.draft = false
      home.render = true
      home.is_index = true
      home.raw_content = "Welcome"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([home], config, output_dir)
        feed = File.read(File.join(output_dir, "rss.xml"))
        feed.scan(/<item>/).size.should eq(1)
        feed.should_not contain("<title></title>")
        feed.should contain("<title>My Site</title>")
      end
    end

    it "falls back to the site title for a title-less Atom entry" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "My Site"
      config.description = "desc"

      home = Hwaro::Models::Page.new("index.md")
      home.title = ""
      home.url = "/"
      home.draft = false
      home.render = true
      home.is_index = true
      home.raw_content = "Welcome"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([home], config, output_dir)
        feed = File.read(File.join(output_dir, "atom.xml"))
        feed.scan(/<entry>/).size.should eq(1)
        feed.should_not contain("<title></title>")
      end
    end
  end

  describe "feed filename and collision parity" do
    it "basename-normalizes feeds.filename so self URL matches the written file" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "feeds/rss.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("posts/hello.md")
      page.title = "Hello"
      page.url = "/posts/hello/"
      page.render = true
      page.raw_content = "body"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)
        File.exists?(File.join(output_dir, "rss.xml")).should be_true
        File.exists?(File.join(output_dir, "feeds", "rss.xml")).should be_false
        feed = File.read(File.join(output_dir, "rss.xml"))
        feed.should contain("https://example.com/rss.xml")
        feed.should_not contain("https://example.com/feeds/rss.xml")
      end
    end

    it "dedupes section feeds by the path-sort-first URL winner" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = false
      config.feeds.type = "rss"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      section = Hwaro::Models::Section.new("posts/_index.md")
      section.section = "posts"
      section.url = "/posts/"
      section.title = "Posts"
      section.generate_feeds = true
      section.render = true

      a = Hwaro::Models::Page.new("posts/a.md")
      a.title = "Winner"
      a.url = "/posts/same/"
      a.section = "posts"
      a.render = true
      a.date = Time.utc(2026, 1, 2)
      a.raw_content = "a"

      b = Hwaro::Models::Page.new("posts/z.md")
      b.title = "Loser"
      b.url = "/posts/same/"
      b.section = "posts"
      b.render = true
      b.date = Time.utc(2026, 1, 3)
      b.raw_content = "b"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([section, a, b], config, output_dir)
        feed = File.read(File.join(output_dir, "posts", "rss.xml"))
        feed.should contain("Winner")
        feed.should_not contain("Loser")
      end
    end

    # Regression: a section feed only read the section's direct pages, while
    # the section listing (`section.pages`) also includes pages bubbled up
    # from `transparent` subsections — the feed silently dropped them.
    it "includes pages from transparent subsections in section feeds" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = false
      config.feeds.type = "rss"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      blog = Hwaro::Models::Section.new("blog/_index.md")
      blog.section = "blog"
      blog.url = "/blog/"
      blog.title = "Blog"
      blog.generate_feeds = true

      year = Hwaro::Models::Section.new("blog/2024/_index.md")
      year.section = "blog/2024"
      year.url = "/blog/2024/"
      year.transparent = true

      month = Hwaro::Models::Section.new("blog/2024/01/_index.md")
      month.section = "blog/2024/01"
      month.url = "/blog/2024/01/"
      month.transparent = true

      opaque = Hwaro::Models::Section.new("blog/archive/_index.md")
      opaque.section = "blog/archive"
      opaque.url = "/blog/archive/"

      make = ->(path : String, section : String, title : String) do
        pg = Hwaro::Models::Page.new(path)
        pg.title = title
        pg.section = section
        pg.url = "/#{path.rchop(".md")}/"
        pg.date = Time.utc(2024, 1, 1)
        pg.raw_content = title
        pg
      end

      pages = [
        blog, year, month, opaque,
        make.call("blog/direct.md", "blog", "Direct"),
        make.call("blog/2024/nested.md", "blog/2024", "Nested"),
        make.call("blog/2024/01/deep.md", "blog/2024/01", "Deep"),
        make.call("blog/archive/old.md", "blog/archive", "Archived"),
      ] of Hwaro::Models::Page

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate(pages, config, output_dir)
        feed = File.read(File.join(output_dir, "blog", "rss.xml"))
        feed.should contain("Direct")
        feed.should contain("Nested")
        feed.should contain("Deep")
        feed.should_not contain("Archived")
      end
    end
  end

  describe "atom entry dates" do
    it "emits the same calendar date for date-only frontmatter on a non-UTC host" do
      # Regression: date-only frontmatter parses as local midnight; the Atom
      # <updated> used a raw .to_utc which rolls the calendar date back a day
      # on a UTC+ host (e.g. 2026-03-05 → 2026-03-04T15:00:00Z). It must
      # re-anchor to UTC of the same wall-clock date like the RSS path does.
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("posts/hello.md")
      page.title = "Hello"
      page.url = "/posts/hello/"
      page.render = true
      page.is_index = false
      page.raw_content = "body"
      # A parsed date-only value: midnight in the host's local zone.
      page.date = Time.local(2026, 3, 5, 0, 0, 0, location: Time::Location.local)

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)
        feed = File.read(File.join(output_dir, "atom.xml"))
        feed.should contain("<updated>2026-03-05T00:00:00Z</updated>")
      end
    end

    it "picks the feed-level <updated> from normalized entry times, not raw instants" do
      # Regression (A19): the feed-level <updated> took max over raw
      # instants BEFORE timezone re-anchoring. A date-only entry parsed as
      # local midnight in +09:00 (raw instant 2026-03-04T15:00Z, normalized
      # 2026-03-05T00:00Z) lost the raw max to a 2026-03-04T20:00Z entry,
      # leaving the feed <updated> older than its newest entry <updated>.
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "atom"
      config.feeds.filename = "atom.xml"
      config.base_url = "https://example.com"
      config.title = "Test Site"

      newest = Hwaro::Models::Page.new("posts/newest.md")
      newest.title = "Newest"
      newest.url = "/posts/newest/"
      newest.render = true
      newest.is_index = false
      newest.raw_content = "body"
      # A local-zone midnight: normalizes to 2026-03-05T00:00:00Z (raw
      # instant 2026-03-04T15:00Z on a +09:00 host).
      newest.date = Time.local(2026, 3, 5, 0, 0, 0, location: Time::Location.local)

      older = Hwaro::Models::Page.new("posts/older.md")
      older.title = "Older"
      older.url = "/posts/older/"
      older.render = true
      older.is_index = false
      older.raw_content = "body"
      # Raw instant is newer than newest's raw instant, but normalized older.
      older.date = Time.utc(2026, 3, 4, 20, 0, 0)

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([newest, older], config, output_dir)
        feed = File.read(File.join(output_dir, "atom.xml"))
        feed_head = feed.split("<entry>").first
        feed_head.should contain("<updated>2026-03-05T00:00:00Z</updated>")
        feed_head.should_not contain("<updated>2026-03-04T20:00:00Z</updated>")
      end
    end
  end

  describe "section feed language filtering" do
    it "filters the default-language section feed by default_language_only" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      config.feeds.default_language_only = true

      section = Hwaro::Models::Section.new("posts/_index.md")
      section.title = "Posts"
      section.url = "/posts/"
      section.section = "posts"
      section.render = true
      section.generate_feeds = true

      en_post = Hwaro::Models::Page.new("posts/hello.md")
      en_post.title = "EN Post"
      en_post.url = "/posts/hello/"
      en_post.section = "posts"
      en_post.render = true
      en_post.raw_content = "English"

      ko_post = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_post.title = "KO Post"
      ko_post.url = "/ko/posts/hello/"
      ko_post.section = "posts"
      ko_post.language = "ko"
      ko_post.render = true
      ko_post.raw_content = "한국어"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([section.as(Hwaro::Models::Page), en_post, ko_post], config, output_dir)

        feed = File.read(File.join(output_dir, "posts", "rss.xml"))
        feed.should contain("EN Post")
        feed.should_not contain("KO Post")
      end
    end

    it "keeps all languages in the default-language section feed when default_language_only is false" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      config.feeds.default_language_only = false

      section = Hwaro::Models::Section.new("posts/_index.md")
      section.title = "Posts"
      section.url = "/posts/"
      section.section = "posts"
      section.render = true
      section.generate_feeds = true

      en_post = Hwaro::Models::Page.new("posts/hello.md")
      en_post.title = "EN Post"
      en_post.url = "/posts/hello/"
      en_post.section = "posts"
      en_post.render = true
      en_post.raw_content = "English"

      ko_post = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_post.title = "KO Post"
      ko_post.url = "/ko/posts/hello/"
      ko_post.section = "posts"
      ko_post.language = "ko"
      ko_post.render = true
      ko_post.raw_content = "한국어"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([section.as(Hwaro::Models::Page), en_post, ko_post], config, output_dir)

        feed = File.read(File.join(output_dir, "posts", "rss.xml"))
        feed.should contain("EN Post")
        feed.should contain("KO Post")
      end
    end

    it "filters a non-default-language section feed to that language only" do
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.base_url = "https://example.com"
      config.title = "Test Site"
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")

      ko_section = Hwaro::Models::Section.new("posts/_index.ko.md")
      ko_section.title = "포스트"
      ko_section.url = "/ko/posts/"
      ko_section.section = "posts"
      ko_section.language = "ko"
      ko_section.render = true
      ko_section.generate_feeds = true

      en_post = Hwaro::Models::Page.new("posts/hello.md")
      en_post.title = "EN Post"
      en_post.url = "/posts/hello/"
      en_post.section = "posts"
      en_post.render = true
      en_post.raw_content = "English"

      ko_post = Hwaro::Models::Page.new("posts/hello.ko.md")
      ko_post.title = "KO Post"
      ko_post.url = "/ko/posts/hello/"
      ko_post.section = "posts"
      ko_post.language = "ko"
      ko_post.render = true
      ko_post.raw_content = "한국어"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([ko_section.as(Hwaro::Models::Page), en_post, ko_post], config, output_dir)

        feed = File.read(File.join(output_dir, "ko", "posts", "rss.xml"))
        feed.should contain("KO Post")
        feed.should_not contain("EN Post")
      end
    end
  end

  describe "RSS content:encoded truncation" do
    it "honors feeds.truncate in content:encoded when full_content is true" do
      # Regression (A7): feeds.truncate is documented as "truncate content
      # to N characters (0 = full content)" and the Atom generator honors it
      # even under full_content=true; the RSS <content:encoded> emitted the
      # full body regardless.
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.full_content = true
      config.feeds.truncate = 10
      config.base_url = "https://example.com"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("posts/long.md")
      page.title = "Long Post"
      page.url = "/posts/long/"
      page.render = true
      page.is_index = false
      page.raw_content = "This is a very long body that must be truncated in the feed output."

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        feed = File.read(File.join(output_dir, "rss.xml"))
        feed.should contain("<content:encoded><![CDATA[This is a ...]]></content:encoded>")
        feed.should_not contain("truncated in the feed output")
      end
    end

    it "HTML-escapes the truncated plain text so a literal < survives feed readers" do
      # With truncate > 0 the CDATA carries entity-DECODED plain text, but
      # consumers parse <content:encoded> as HTML — a literal `<`/`&` breaks
      # rendering. The truncated text must be re-escaped before embedding.
      config = Hwaro::Models::Config.new
      config.feeds.enabled = true
      config.feeds.type = "rss"
      config.feeds.filename = "rss.xml"
      config.feeds.full_content = true
      config.feeds.truncate = 10
      config.base_url = "https://example.com"
      config.title = "Test Site"

      page = Hwaro::Models::Page.new("posts/code.md")
      page.title = "Code Post"
      page.url = "/posts/code/"
      page.render = true
      page.is_index = false
      page.raw_content = "for n < 10 the loop keeps running and running"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)

        feed = File.read(File.join(output_dir, "rss.xml"))
        feed.should contain("<content:encoded><![CDATA[for n &lt; 10...]]></content:encoded>")
      end
    end
  end
end

describe "feed dates: authored offset midnight" do
  # normalize_feed_time re-anchored ANY non-UTC midnight as a bare date, so
  # an authored `2024-03-05T00:00:00+09:00` (2024-03-04 15:00 UTC) was
  # published as 2024-03-05 00:00 UTC — nine hours late. Only a local-zone
  # midnight (a parsed bare date) is a date without a time of day.
  it "keeps the instant of an authored fixed-offset midnight" do
    config = Hwaro::Models::Config.new
    config.feeds.enabled = true
    config.feeds.type = "rss"
    config.base_url = "https://example.com"
    page = Hwaro::Models::Page.new("posts/a.md")
    page.title = "A"
    page.url = "/posts/a/"
    page.date = Time.local(2024, 3, 5, location: Time::Location.fixed(9 * 3600))
    page.raw_content = "a"

    bare = Hwaro::Models::Page.new("posts/b.md")
    bare.title = "B"
    bare.url = "/posts/b/"
    bare.date = Time.local(2024, 3, 6, location: Time::Location.local)
    bare.raw_content = "b"

    Dir.mktmpdir do |output_dir|
      Hwaro::Content::Seo::Feeds.generate([page, bare], config, output_dir)
      rss = File.read(File.join(output_dir, "rss.xml"))
      rss.should contain("<pubDate>Mon, 04 Mar 2024 15:00:00 +0000</pubDate>")
      rss.should contain("<pubDate>Wed, 06 Mar 2024 00:00:00 +0000</pubDate>")
    end
  end
end

private def json_feed_config : Hwaro::Models::Config
  config = Hwaro::Models::Config.new
  config.feeds.enabled = true
  config.feeds.type = "json"
  config.base_url = "https://example.com/sub"
  config.title = "Test Site"
  config.description = "A test site"
  config
end

private def json_feed_page(path = "posts/hello.md", url = "/posts/hello/", title = "Hello \"World\"") : Hwaro::Models::Page
  page = Hwaro::Models::Page.new(path)
  page.title = title
  page.url = url
  page.section = "posts"
  page.date = Time.utc(2026, 3, 5)
  page.draft = false
  page.render = true
  page.is_index = false
  page.raw_content = "Body"
  # Rendered body as the render phase leaves it: root-relative links
  # already carry the `/sub` base_path.
  page.content = "<p>Body &amp; <a href=\"/sub/posts/other/\">link</a></p>"
  page
end

describe Hwaro::Content::Seo::Feeds do
  describe "JSON Feed 1.1" do
    it "writes a valid feed.json with the top-level fields" do
      Dir.mktmpdir do |output_dir|
        written = Hwaro::Content::Seo::Feeds.generate([json_feed_page], json_feed_config, output_dir)
        path = File.join(output_dir, "feed.json")
        written.should eq([path])
        feed = JSON.parse(File.read(path))
        feed["version"].should eq("https://jsonfeed.org/version/1.1")
        feed["title"].should eq("Test Site")
        feed["home_page_url"].should eq("https://example.com/sub/")
        feed["feed_url"].should eq("https://example.com/sub/feed.json")
        feed["description"].should eq("A test site")
        feed["language"]?.should be_nil
        feed["items"].as_a.size.should eq(1)
      end
    end

    it "maps page fields onto items" do
      page = json_feed_page
      page.updated = Time.utc(2026, 3, 6, 10, 0, 0)
      page.tags = ["crystal"]
      page.authors = ["kim", " "]
      page.image = "/img/a b.png"

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], json_feed_config, output_dir)
        item = JSON.parse(File.read(File.join(output_dir, "feed.json")))["items"][0]
        item["id"].should eq("https://example.com/sub/posts/hello/")
        item["url"].should eq("https://example.com/sub/posts/hello/")
        item["title"].should eq("Hello \"World\"")
        item["content_html"].as_s.should contain("href=\"https://example.com/sub/posts/other/\"")
        item["content_text"]?.should be_nil
        item["summary"].should eq("Body & link")
        item["date_published"].should eq("2026-03-05T00:00:00Z")
        item["date_modified"].should eq("2026-03-06T10:00:00Z")
        item["tags"].should eq(JSON.parse(%(["crystal"])))
        item["authors"].should eq(JSON.parse(%([{"name": "kim"}])))
        item["image"].should eq("https://example.com/sub/img/a%20b.png")
      end
    end

    it "keeps the calendar date of a date-only page on a +09:00 host" do
      # A parsed date-only value is local midnight; a bare `.to_utc` would
      # publish 2026-03-04T15:00:00Z. Pin the host zone so the example
      # bites regardless of where the suite runs.
      previous = Time::Location.local
      Time::Location.local = Time::Location.fixed(9 * 3600)
      begin
        page = json_feed_page
        page.date = Time.local(2026, 3, 5, location: Time::Location.local)
        page.updated = Time.local(2026, 3, 6, location: Time::Location.local)
        Dir.mktmpdir do |output_dir|
          Hwaro::Content::Seo::Feeds.generate([page], json_feed_config, output_dir)
          item = JSON.parse(File.read(File.join(output_dir, "feed.json")))["items"][0]
          item["date_published"].should eq("2026-03-05T00:00:00Z")
          item["date_modified"].should eq("2026-03-06T00:00:00Z")
        end
      ensure
        Time::Location.local = previous
      end
    end

    it "omits optional item fields the page does not carry" do
      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([json_feed_page], json_feed_config, output_dir)
        item = JSON.parse(File.read(File.join(output_dir, "feed.json")))["items"][0]
        %w[date_modified tags authors image].each { |key| item[key]?.should be_nil }
      end
    end

    it "uses content_text when truncate or full_content = false makes the body plain text" do
      config = json_feed_config
      config.feeds.truncate = 4
      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([json_feed_page], config, output_dir)
        item = JSON.parse(File.read(File.join(output_dir, "feed.json")))["items"][0]
        item["content_text"].should eq("Body...")
        item["content_html"]?.should be_nil
      end

      config = json_feed_config
      config.feeds.full_content = false
      page = json_feed_page
      page.description = "Desc"
      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([page], config, output_dir)
        item = JSON.parse(File.read(File.join(output_dir, "feed.json")))["items"][0]
        item["content_text"].should eq("Desc")
        item["summary"].should eq("Desc")
      end
    end

    it "honours limit and drops drafts" do
      config = json_feed_config
      config.feeds.limit = 1
      older = json_feed_page("posts/old.md", "/posts/old/", "Old")
      older.date = Time.utc(2020, 1, 1)
      draft = json_feed_page("posts/draft.md", "/posts/draft/", "Draft")
      draft.draft = true
      draft.date = Time.utc(2030, 1, 1)
      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Seo::Feeds.generate([older, json_feed_page, draft], config, output_dir)
        items = JSON.parse(File.read(File.join(output_dir, "feed.json")))["items"].as_a
        items.map(&.["title"].as_s).should eq(["Hello \"World\""])
      end
    end

    it "writes section and per-language feeds as feed.json" do
      config = json_feed_config
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      section = Hwaro::Models::Section.new("posts/_index.md")
      section.title = "Posts"
      section.url = "/posts/"
      section.section = "posts"
      section.generate_feeds = true
      section.render = true
      ko = json_feed_page("posts/hello.ko.md", "/ko/posts/hello/", "안녕")
      ko.language = "ko"

      Dir.mktmpdir do |output_dir|
        written = Hwaro::Content::Seo::Feeds.generate([section, json_feed_page, ko], config, output_dir)
        written.should contain(File.join(output_dir, "posts", "feed.json"))
        lang = JSON.parse(File.read(File.join(output_dir, "ko", "feed.json")))
        lang["language"].should eq("ko")
        lang["feed_url"].should eq("https://example.com/sub/ko/feed.json")
        lang["items"].as_a.map(&.["title"].as_s).should eq(["안녕"])
      end
    end

    it "lets an explicit filename win and plans the same path it writes" do
      config = json_feed_config
      config.feeds.filename = "custom.json"
      Dir.mktmpdir do |output_dir|
        written = Hwaro::Content::Seo::Feeds.generate([json_feed_page], config, output_dir)
        written.should eq([File.join(output_dir, "custom.json")])
        Hwaro::Content::Seo::Feeds.published_outputs([json_feed_page], config, output_dir).should eq(written)
      end
    end
  end

  describe ".safe_feed_filename" do
    it "defaults json feeds to feed.json" do
      Hwaro::Content::Seo::Feeds.safe_feed_filename("", "json").should eq("feed.json")
      Hwaro::Content::Seo::Feeds.safe_feed_filename("", "atom").should eq("atom.xml")
      Hwaro::Content::Seo::Feeds.safe_feed_filename("", "rss").should eq("rss.xml")
    end
  end
end

describe "Non-default-language section and term feeds" do
  it "declare their language like the language's main feed does" do
    config = <<-TOML
      title = "T"
      base_url = "https://example.com"
      default_language = "en"
      [languages.en]
      language_name = "English"
      [languages.ko]
      language_name = "Korean"
      [feeds]
      enabled = true
      [[taxonomies]]
      name = "tags"
      feed = true
      TOML
    build_site(config, content_files: {
      "blog/_index.md"    => "+++\ntitle = \"Blog\"\ngenerate_feeds = true\n+++\n",
      "blog/_index.ko.md" => "+++\ntitle = \"블로그\"\ngenerate_feeds = true\n+++\n",
      "blog/a.md"         => "+++\ntitle = \"A\"\ndate = 2024-01-01\ntags = [\"x\"]\n+++\nen\n",
      "blog/a.ko.md"      => "+++\ntitle = \"가\"\ndate = 2024-01-01\ntags = [\"x\"]\n+++\nko\n",
    }) do |dir|
      File.read(File.join(dir, "public/ko/rss.xml")).should contain("<language>ko</language>")
      File.read(File.join(dir, "public/ko/blog/rss.xml")).should contain("<language>ko</language>")
      File.read(File.join(dir, "public/ko/tags/x/rss.xml")).should contain("<language>ko</language>")
      # Default-language feeds keep declaring none, as the main feed does.
      File.read(File.join(dir, "public/blog/rss.xml")).should_not contain("<language>")
      File.read(File.join(dir, "public/tags/x/rss.xml")).should_not contain("<language>")
    end
  end
end
