require "../../spec_helper"
require "../../support/build_helper"

# Reopen Builder so the taxonomy feed-template test can install a loaded
# template set (feed_template_renderer is nil until templates are loaded).
module Hwaro::Core::Build
  class Builder
    def test_set_taxonomy_templates(templates : Hash(String, String))
      @templates = templates
    end
  end
end

# get_taxonomy("tags").items names, in order.
private def tag_item_names(vars : Hash(String, Crinja::Value)) : Array(String)
  tags = vars["__taxonomies__"].raw.as(Hash(Crinja::Value, Crinja::Value))["tags"]
  items = tags.raw.as(Hash(Crinja::Value, Crinja::Value))["items"].raw.as(Array(Crinja::Value))
  items.map { |item| item.raw.as(Hash(Crinja::Value, Crinja::Value))["name"].to_s }
end

describe Hwaro::Content::Taxonomies do
  describe ".generate" do
    it "does nothing when taxonomies are empty" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [] of Hwaro::Models::TaxonomyConfig
      site = Hwaro::Models::Site.new(config)

      Dir.mktmpdir do |output_dir|
        templates = {} of String => String
        # Should not raise and should not create any files
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        Dir.children(output_dir).should eq([] of String)
      end
    end

    # Regression (#7): per-taxonomy feeds (feed = true) must still be emitted
    # when base_url is empty — like the main/section feeds, which emit with
    # relative URLs — instead of being silently dropped.
    it "emits per-taxonomy feeds even when base_url is empty" do
      config = Hwaro::Models::Config.new
      config.base_url = ""
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.feed = true
      config.taxonomies = [tax]

      site = Hwaro::Models::Site.new(config)
      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/blog/post/"
      page.tags = ["crystal"]
      page.draft = false
      page.generated = false
      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        File.exists?(File.join(output_dir, "tags", "crystal", "rss.xml")).should be_true
      end
    end

    it "renders per-term feeds through a user feed template when present" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      config.title = "Test Site"
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.feed = true
      config.taxonomies = [tax]

      site = Hwaro::Models::Site.new(config)
      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/blog/post/"
      page.tags = ["crystal"]
      page.draft = false
      page.generated = false
      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
          "rss.xml"       => "TERM-FEED kind={{ feed.kind }} taxonomy={{ feed.taxonomy }} term={{ feed.term }} items={{ pages | length }}",
        }
        builder = Hwaro::Core::Build::Builder.new
        builder.test_set_taxonomy_templates(templates)

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates, builder: builder)

        content = File.read(File.join(output_dir, "tags", "crystal", "rss.xml"))
        content.should eq("TERM-FEED kind=taxonomy taxonomy=tags term=crystal items=1")
      end
    end

    it "builds taxonomy index from pages" do
      config = Hwaro::Models::Config.new
      taxonomy_config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.taxonomies = [taxonomy_config]

      site = Hwaro::Models::Site.new(config)

      page1 = Hwaro::Models::Page.new("post1.md")
      page1.title = "Post 1"
      page1.url = "/blog/post1/"
      page1.tags = ["crystal", "programming"]
      page1.draft = false
      page1.generated = false

      page2 = Hwaro::Models::Page.new("post2.md")
      page2.title = "Post 2"
      page2.url = "/blog/post2/"
      page2.tags = ["crystal", "web"]
      page2.draft = false
      page2.generated = false

      site.pages = [page1, page2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Check that taxonomy index was created
        File.exists?(File.join(output_dir, "tags", "index.html")).should be_true

        # Check that term pages were created
        File.exists?(File.join(output_dir, "tags", "crystal", "index.html")).should be_true
        File.exists?(File.join(output_dir, "tags", "programming", "index.html")).should be_true
        File.exists?(File.join(output_dir, "tags", "web", "index.html")).should be_true
      end
    end

    # A taxonomy with paginate_by set must split a term that exceeds the limit
    # across /page/N/ directories. 5 pages with paginate_by=2 => ceil(5/2)=3
    # pages: /tags/crystal/index.html (page 1) + page/2/ + page/3/, and NO
    # page/4/. Exercises paginate_taxonomy + write_paginated_output + page_url.
    it "splits a term across /page/N/ directories when paginate_by is set" do
      config = Hwaro::Models::Config.new
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.paginate_by = 2
      config.taxonomies = [tax]

      site = Hwaro::Models::Site.new(config)

      pages = (1..5).map do |i|
        page = Hwaro::Models::Page.new("post#{i}.md")
        page.title = "Post #{i}"
        page.url = "/blog/post#{i}/"
        page.tags = ["crystal"]
        page.draft = false
        page.generated = false
        page
      end
      site.pages = pages

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        File.exists?(File.join(output_dir, "tags", "crystal", "index.html")).should be_true
        File.exists?(File.join(output_dir, "tags", "crystal", "page", "2", "index.html")).should be_true
        File.exists?(File.join(output_dir, "tags", "crystal", "page", "3", "index.html")).should be_true
        File.exists?(File.join(output_dir, "tags", "crystal", "page", "4", "index.html")).should be_false
      end
    end

    # A term that fits on one pager still reports the configured page size,
    # as a section with `paginate` does: it reported the term's page count.
    it "reports paginate_by as the page size of a term that fits on one pager" do
      config = Hwaro::Models::Config.new
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.paginate_by = 5
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)
      site.pages = (1..3).map do |i|
        page = Hwaro::Models::Page.new("post#{i}.md")
        page.title = "Post #{i}"
        page.url = "/blog/post#{i}/"
        page.tags = ["crystal"]
        page
      end

      Dir.mktmpdir do |output_dir|
        templates = {"taxonomy_term" => "by={{ paginator.paginate_by }} per={{ pagination_obj.per_page }} n={{ paginator.pages | length }}"}
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        File.read(File.join(output_dir, "tags", "crystal", "index.html")).should eq("by=5 per=5 n=3")
      end
    end

    it "keeps redirect_to stubs out of a term feed, like every other feed" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.feed = true
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)
      shown = Hwaro::Models::Page.new("shown.md")
      shown.url = "/blog/shown/"
      shown.tags = ["x"]
      moved = Hwaro::Models::Page.new("moved.md")
      moved.url = "/blog/moved/"
      moved.tags = ["x"]
      moved.redirect_to = "https://elsewhere.example/"
      site.pages = [shown, moved]

      Dir.mktmpdir do |output_dir|
        Hwaro::Content::Taxonomies.generate(site, output_dir, {"taxonomy_term" => "{{ content }}"})

        feed = File.read(File.join(output_dir, "tags", "x", "rss.xml"))
        feed.should contain("/blog/shown/")
        feed.should_not contain("/blog/moved/")
      end
    end

    it "hands the pagination nav to term templates as pagination and pagination_obj.html" do
      config = Hwaro::Models::Config.new
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.paginate_by = 2
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)
      site.pages = (1..3).map do |i|
        page = Hwaro::Models::Page.new("post#{i}.md")
        page.title = "Post #{i}"
        page.url = "/blog/post#{i}/"
        page.tags = ["crystal"]
        page
      end

      Dir.mktmpdir do |output_dir|
        templates = {"taxonomy_term" => "{{ pagination }}|{{ pagination_obj.html == pagination }}"}
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        html = File.read(File.join(output_dir, "tags", "crystal", "index.html"))
        html.should contain(%(class="pagination"))
        html.should end_with("|true")
      end
    end

    # A term whose name slugifies to empty (all-symbol / emoji) must fall back to
    # the safe_slugify "term-<hex>" token so it never produces a // path segment
    # nor overwrites the /tags/ listing page itself.
    it "uses the safe_slugify fallback for a term that slugifies to empty" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/blog/post/"
      page.tags = ["🎉"]
      page.draft = false
      page.generated = false
      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Exactly one term dir, named with the non-empty term-<hex> fallback.
        term_dirs = Dir.children(File.join(output_dir, "tags")).reject { |c| c == "index.html" }
        term_dirs.size.should eq(1)
        slug = term_dirs.first
        slug.starts_with?("term-").should be_true

        # The term page exists at a non-empty path segment (no /tags//).
        File.exists?(File.join(output_dir, "tags", slug, "index.html")).should be_true

        # The listing page was not overwritten by the term page; it still lists
        # the raw term.
        index = File.read(File.join(output_dir, "tags", "index.html"))
        index.should contain("🎉")
      end
    end

    it "disambiguates distinct terms that slugify identically (no silent overwrite)" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      # "C++" and "C#" both slugify to "c"; without disambiguation one term
      # page overwrites the other and the index links both to the same URL.
      page1 = Hwaro::Models::Page.new("post1.md")
      page1.title = "Post 1"
      page1.url = "/blog/post1/"
      page1.tags = ["C++"]
      page1.draft = false
      page1.generated = false

      page2 = Hwaro::Models::Page.new("post2.md")
      page2.title = "Post 2"
      page2.url = "/blog/post2/"
      page2.tags = ["C#"]
      page2.draft = false
      page2.generated = false

      site.pages = [page1, page2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Both distinct term pages must be written, not collapsed onto one.
        term_dirs = Dir.children(File.join(output_dir, "tags")).reject { |c| c == "index.html" }
        term_dirs.size.should eq(2)

        # The index lists both raw terms.
        index = File.read(File.join(output_dir, "tags", "index.html"))
        index.should contain("C++")
        index.should contain("C#")
      end
    end

    it "exposes get_taxonomy slugs (__taxonomy_slugs__) that match the written term-page paths" do
      # The slug map build_global_vars exposes to get_taxonomy / get_taxonomy_url
      # must point at the pages the generator actually wrote, even on a collision.
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      page1 = Hwaro::Models::Page.new("post1.md")
      page1.title = "Post 1"
      page1.url = "/blog/post1/"
      page1.tags = ["C++"]
      page2 = Hwaro::Models::Page.new("post2.md")
      page2.title = "Post 2"
      page2.url = "/blog/post2/"
      page2.tags = ["C#"]
      site.pages = [page1, page2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        # Writes the term pages and populates site.taxonomies.
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        vars = Hwaro::Core::Build::Builder.new.global_template_vars(site)
        slugs_raw = vars["__taxonomy_slugs__"].raw
        slugs_raw.should be_a(Hash(Crinja::Value, Crinja::Value))
        tags_raw = slugs_raw.as(Hash(Crinja::Value, Crinja::Value))["tags"].raw.as(Hash(Crinja::Value, Crinja::Value))
        cpp_slug = tags_raw["C++"].to_s
        cs_slug = tags_raw["C#"].to_s

        cpp_slug.should_not eq(cs_slug)
        # Each exposed slug resolves to a real written term page (no dead link).
        File.exists?(File.join(output_dir, "tags", cpp_slug, "index.html")).should be_true
        File.exists?(File.join(output_dir, "tags", cs_slug, "index.html")).should be_true
      end
    end

    # A headless page (`render = false`) is never written, so listing it on a
    # term page or in a term feed advertised a 404 — the main/section feeds,
    # sitemap, search, related posts, series and menus already skip it.
    it "keeps render = false pages off term pages and term feeds" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.feed = true
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)

      shown = Hwaro::Models::Page.new("shown.md")
      shown.title = "Shown"
      shown.url = "/blog/shown/"
      shown.tags = ["x"]

      headless = Hwaro::Models::Page.new("headless.md")
      headless.title = "Headless"
      headless.url = "/blog/headless/"
      headless.tags = ["x", "only-headless"]
      headless.render = false

      site.pages = [shown, headless]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        term_html = File.read(File.join(output_dir, "tags", "x", "index.html"))
        term_html.should contain("/blog/shown/")
        term_html.should_not contain("/blog/headless/")
        File.read(File.join(output_dir, "tags", "x", "rss.xml")).should_not contain("/blog/headless/")
        File.exists?(File.join(output_dir, "tags", "only-headless", "index.html")).should be_false
        site.taxonomies["tags"].has_key?("only-headless").should be_false
      end
    end

    it "keeps a published term's slug stable when a draft-only term collides (--drafts)" do
      # Under --drafts the render-phase taxonomy map includes draft pages, but
      # the generator skips drafts. The exposed slug for the PUBLISHED term must
      # match the page the generator actually writes — a draft-only colliding
      # term must not steal the base slug and shift the published term to a
      # never-written "-N" path.
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      published = Hwaro::Models::Page.new("pub.md")
      published.title = "Published"
      published.url = "/blog/pub/"
      published.tags = ["C++"]
      published.draft = false
      draft = Hwaro::Models::Page.new("draft.md")
      draft.title = "Draft"
      draft.url = "/blog/draft/"
      draft.tags = ["C#"]
      draft.draft = true
      site.pages = [published, draft]

      # Simulate the render-phase map under --drafts: the draft term IS present
      # (rebuild_taxonomies does not filter drafts) and sorts before "C++".
      site.taxonomies["tags"] = {
        "C#"  => [draft] of Hwaro::Models::Page,
        "C++" => [published] of Hwaro::Models::Page,
      }

      vars = Hwaro::Core::Build::Builder.new.global_template_vars(site)
      tags_raw = vars["__taxonomy_slugs__"].raw.as(Hash(Crinja::Value, Crinja::Value))["tags"].raw.as(Hash(Crinja::Value, Crinja::Value))
      cpp_slug = tags_raw["C++"].to_s
      # Published term keeps the base slug (draft excluded from disambiguation).
      cpp_slug.should eq("c")

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        # generate rebuilds site.taxonomies draft-free and writes /tags/c/.
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        File.exists?(File.join(output_dir, "tags", cpp_slug, "index.html")).should be_true
      end
    end

    it "does not expose a root slug for a term present only in a non-default language" do
      # On a multilingual site the root term page is written only for terms with
      # a default-language page. A non-default-only colliding term gets no root
      # page, so its disambiguated "-N" slug must NOT be exposed — get_taxonomy_url
      # falls back to safe_slugify (the existing base-slug page) instead of a 404.
      config = Hwaro::Models::Config.new
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      en = Hwaro::Models::Page.new("en.md")
      en.title = "En"
      en.url = "/blog/en/"
      en.tags = ["C"]
      en.language = "en"
      ko = Hwaro::Models::Page.new("ko.md")
      ko.title = "Ko"
      ko.url = "/ko/blog/ko/"
      ko.tags = ["C#"] # collides with "C" -> base slug "c"
      ko.language = "ko"
      site.pages = [en, ko]
      site.taxonomies["tags"] = {
        "C"  => [en] of Hwaro::Models::Page,
        "C#" => [ko] of Hwaro::Models::Page,
      }

      vars = Hwaro::Core::Build::Builder.new.global_template_vars(site)
      tags_raw = vars["__taxonomy_slugs__"].raw.as(Hash(Crinja::Value, Crinja::Value))["tags"].raw.as(Hash(Crinja::Value, Crinja::Value))

      # Default-language term is exposed with the base slug it was written at.
      tags_raw["C"].to_s.should eq("c")
      # Non-default-only term is omitted (falls back to safe_slugify downstream).
      tags_raw.has_key?(Crinja::Value.new("C#")).should be_false
    end

    it "lists a page once per term even when its front matter repeats the term" do
      config = Hwaro::Models::Config.new
      config.base_url = "https://example.com"
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.feed = true
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("dup.md")
      page.title = "Dup"
      page.url = "/blog/dup/"
      page.tags = ["rust", "rust", "go"]
      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {"taxonomy" => "<html>{{ content }}</html>", "taxonomy_term" => "<html>{{ content }}</html>"}
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        site.taxonomies["tags"]["rust"].size.should eq(1)
        File.read(File.join(output_dir, "tags", "rust", "rss.xml")).scan("<item>").size.should eq(1)
      end
    end

    it "keeps older versions out of a term feed under [versions] feeds = latest" do
      config = <<-TOML
        title = "T"
        base_url = "https://example.com"
        [[taxonomies]]
        name = "tags"
        feed = true
        [versions]
        taxonomies = "all"
        [[versions.list]]
        name = "v2"
        path = "docs/v2"
        latest = true
        [[versions.list]]
        name = "v1"
        path = "docs/v1"
        TOML
      page = "+++\ntitle = \"A\"\ntags = [\"t\"]\n+++\nbody\n"
      build_site(config, content_files: {"docs/v1/a.md" => page, "docs/v2/a.md" => page}) do |dir|
        # The term page lists both versions (`taxonomies = "all"`) …
        File.read(File.join(dir, "public", "tags", "t", "index.html")).should contain("/docs/v1/a/")
        # … but the feed follows `feeds`, which defaults to "latest".
        feed = File.read(File.join(dir, "public", "tags", "t", "rss.xml"))
        feed.should contain("/docs/a/")
        feed.should_not contain("/docs/v1/a/")
      end
    end

    it "writes a language's empty taxonomy index on a site with no terms yet" do
      # The root wrote /tags/ with zero terms, /ko/tags/ was skipped: a
      # language-prefixed taxonomy link 404ed until some page had a term.
      config = <<-TOML
        title = "T"
        base_url = "https://example.com"
        default_language = "en"
        [[taxonomies]]
        name = "tags"
        [languages.en]
        language_name = "English"
        [languages.ko]
        language_name = "Korean"
        TOML
      page = "+++\ntitle = \"A\"\n+++\nbody\n"
      build_site(config, content_files: {"a.md" => page, "a.ko.md" => page}, template_files: {"taxonomy.html" => "TAX"}) do |dir|
        File.exists?(File.join(dir, "public", "tags", "index.html")).should be_true
        File.exists?(File.join(dir, "public", "ko", "tags", "index.html")).should be_true
      end
    end

    it "retains term discovery order while filtering translated and suppressed entries" do
      config = Hwaro::Models::Config.new
      config.default_language = "en"
      ko = Hwaro::Models::LanguageConfig.new("ko")
      ko.taxonomies = ["tags"]
      config.languages["ko"] = ko
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)
      english = Hwaro::Models::Page.new("a.md")
      english.tags = ["zeta", "only-en"]
      suppressed = Hwaro::Models::Page.new("b.ko.md")
      suppressed.language = "ko"
      suppressed.tags = ["hidden"]
      suppressed.output_suppressed = true
      translated = Hwaro::Models::Page.new("c.ko.md")
      translated.language = "ko"
      translated.tags = ["alpha", "zeta", "alpha"]
      site.pages = [english, suppressed, translated]

      Dir.mktmpdir do |dir|
        planned = Hwaro::Content::Taxonomies.planned_urls(site, dir)
        planned.map(&.url).select(&.starts_with?("/ko/")).should eq(["/ko/tags/", "/ko/tags/zeta/", "/ko/tags/alpha/"])
        translated.tags.should eq(["alpha", "zeta", "alpha"])
      end
    end

    it "disambiguates slugs within one language, not across languages" do
      # `Zeta` (ko only) used to take the base slug site-wide and push the
      # English `zeta` to `/tags/zeta-2/`, although no root `Zeta` page exists.
      config = Hwaro::Models::Config.new
      config.default_language = "en"
      ko_config = Hwaro::Models::LanguageConfig.new("ko")
      ko_config.taxonomies = ["tags"]
      config.languages["ko"] = ko_config
      config.base_url = "https://example.com"
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.feed = true
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)

      en = Hwaro::Models::Page.new("en.md")
      en.title = "En"
      en.url = "/blog/en/"
      en.tags = ["zeta"]
      en.language = "en"
      ko = Hwaro::Models::Page.new("ko.md")
      ko.title = "Ko"
      ko.url = "/ko/blog/ko/"
      ko.tags = ["Zeta", "Zeta"]
      ko.language = "ko"
      site.pages = [en, ko]
      site.taxonomies["tags"] = {
        "zeta" => [en] of Hwaro::Models::Page,
        "Zeta" => [ko] of Hwaro::Models::Page,
      }

      vars = Hwaro::Core::Build::Builder.new.global_template_vars(site)
      root = vars["__taxonomy_slugs__"].raw.as(Hash(Crinja::Value, Crinja::Value))["tags"].raw.as(Hash(Crinja::Value, Crinja::Value))
      root["zeta"].to_s.should eq("zeta")
      ko_slugs = vars["__taxonomy_lang_slugs__"].raw.as(Hash(Crinja::Value, Crinja::Value))["ko"].raw.as(Hash(Crinja::Value, Crinja::Value))["tags"].raw.as(Hash(Crinja::Value, Crinja::Value))
      ko_slugs["Zeta"].to_s.should eq("zeta")

      Dir.mktmpdir do |output_dir|
        templates = {"taxonomy" => "<html>{{ content }}</html>", "taxonomy_term" => "<html>{{ content }}</html>"}
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        File.exists?(File.join(output_dir, "tags", "zeta", "index.html")).should be_true
        File.exists?(File.join(output_dir, "ko", "tags", "zeta", "index.html")).should be_true
        Dir.exists?(File.join(output_dir, "tags", "zeta-2")).should be_false
        Dir.exists?(File.join(output_dir, "ko", "tags", "zeta-2")).should be_false
        File.read(File.join(output_dir, "ko", "tags", "zeta", "rss.xml")).scan("<item>").size.should eq(1)
      end
    end

    it "still renders a configured taxonomy's index when it has zero terms (no 404)" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      # The taxonomy is configured but no page carries a tag, so it collects no
      # terms. The index must still be generated so site-internal links like the
      # scaffold homepage's `/tags/` don't 404 after a user removes the samples.
      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/blog/post/"
      page.draft = false
      page.generated = false
      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        File.exists?(File.join(output_dir, "tags", "index.html")).should be_true
        # No term pages, just the (empty) index.
        Dir.glob(File.join(output_dir, "tags", "*", "index.html")).should be_empty
      end
    end

    it "excludes draft pages from taxonomy" do
      config = Hwaro::Models::Config.new
      taxonomy_config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.taxonomies = [taxonomy_config]

      site = Hwaro::Models::Site.new(config)

      page1 = Hwaro::Models::Page.new("published.md")
      page1.title = "Published"
      page1.url = "/published/"
      page1.tags = ["test"]
      page1.draft = false
      page1.generated = false

      page2 = Hwaro::Models::Page.new("draft.md")
      page2.title = "Draft"
      page2.url = "/draft/"
      page2.tags = ["draft-only-tag"]
      page2.draft = true
      page2.generated = false

      site.pages = [page1, page2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Published tag should exist
        File.exists?(File.join(output_dir, "tags", "test", "index.html")).should be_true
        # Draft-only tag should not exist
        File.exists?(File.join(output_dir, "tags", "draft-only-tag", "index.html")).should be_false
      end
    end

    it "excludes generated pages from taxonomy" do
      config = Hwaro::Models::Config.new
      taxonomy_config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.taxonomies = [taxonomy_config]

      site = Hwaro::Models::Site.new(config)

      page1 = Hwaro::Models::Page.new("normal.md")
      page1.title = "Normal"
      page1.url = "/normal/"
      page1.tags = ["normal-tag"]
      page1.draft = false
      page1.generated = false

      page2 = Hwaro::Models::Page.new("generated.md")
      page2.title = "Generated"
      page2.url = "/generated/"
      page2.tags = ["generated-tag"]
      page2.draft = false
      page2.generated = true

      site.pages = [page1, page2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Normal tag should exist
        File.exists?(File.join(output_dir, "tags", "normal-tag", "index.html")).should be_true
        # Generated-only tag should not exist
        File.exists?(File.join(output_dir, "tags", "generated-tag", "index.html")).should be_false
      end
    end

    it "handles multiple taxonomies" do
      config = Hwaro::Models::Config.new
      tags_config = Hwaro::Models::TaxonomyConfig.new("tags")
      categories_config = Hwaro::Models::TaxonomyConfig.new("categories")
      config.taxonomies = [tags_config, categories_config]

      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["tag1"]
      page.taxonomies = {"categories" => ["cat1"]}
      page.draft = false
      page.generated = false

      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Both taxonomy indexes should exist
        File.exists?(File.join(output_dir, "tags", "index.html")).should be_true
        File.exists?(File.join(output_dir, "categories", "index.html")).should be_true

        # Both term pages should exist
        File.exists?(File.join(output_dir, "tags", "tag1", "index.html")).should be_true
        File.exists?(File.join(output_dir, "categories", "cat1", "index.html")).should be_true
      end
    end

    it "skips taxonomies with empty names" do
      config = Hwaro::Models::Config.new
      empty_taxonomy = Hwaro::Models::TaxonomyConfig.new("")
      valid_taxonomy = Hwaro::Models::TaxonomyConfig.new("tags")
      config.taxonomies = [empty_taxonomy, valid_taxonomy]

      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["tag1"]
      page.draft = false
      page.generated = false

      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        # Should not raise
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Valid taxonomy should exist
        File.exists?(File.join(output_dir, "tags", "index.html")).should be_true
      end
    end

    it "slugifies term names for URLs" do
      config = Hwaro::Models::Config.new
      taxonomy_config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.taxonomies = [taxonomy_config]

      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["Crystal Programming"]
      page.draft = false
      page.generated = false

      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Should be slugified (lowercase, hyphenated)
        File.exists?(File.join(output_dir, "tags", "crystal-programming", "index.html")).should be_true
      end
    end

    # A term the filesystem cannot store surfaces as ENAMETOOLONG from the
    # taxonomy writer's mkdir. The raw File::Error escaped the
    # `taxonomy:generate` hook and the CLI blamed an internal hwaro fault
    # (HWARO_E_INTERNAL / exit 70) for a content problem the author can fix in
    # front matter.
    #
    # The per-NAME limit (255) is no longer reachable from a term — safe_slugify
    # caps every slug at MAX_SLUG_BYTES — but the total-path limit still is, and
    # that is the case this rescue has to classify. So the output directory is
    # nested to just under PATH_MAX here: `<deep>/tags/index.html` still fits
    # (the index page writes fine) and `<deep>/tags/<245-byte slug>/index.html`
    # does not.
    it "reports a term the filesystem cannot store as a classified content error" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]

      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["a" * 1000]
      page.draft = false
      page.generated = false

      site.pages = [page]

      Dir.mktmpdir do |root|
        # Descend in short steps until the filesystem refuses, then back off one
        # step. PATH_MAX differs by platform (1024 on macOS, 4096 on Linux), so
        # it is probed rather than assumed; the back-off leaves 41..81 bytes of
        # headroom — room for "tags/index.html", not for a 245-byte term slug.
        component = "d" * 40
        output_dir = root
        parent = root
        loop do
          candidate = File.join(output_dir, component)
          begin
            Dir.mkdir(candidate)
          rescue File::Error
            break
          end
          parent = output_dir
          output_dir = candidate
        end
        output_dir = parent

        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        err = expect_raises(Hwaro::HwaroError) do
          Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        end
        err.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
        err.exit_code.should eq(5)
        (err.hint || "").should contain("too long")
      end
    end

    # Control for the cap that makes the case above unreachable from the term
    # alone: an absurd term must not abort a build into an ordinary output
    # directory — it publishes under a shortened, digest-suffixed slug.
    it "publishes an over-long term under a bounded slug instead of failing" do
      posix_only!("Windows paths stop at MAX_PATH, long before a 245-byte slug")
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]

      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("post.md")
      page.title = "Post"
      page.url = "/post/"
      page.tags = ["a" * 1000]
      page.draft = false
      page.generated = false

      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        written = Dir.children(File.join(output_dir, "tags")).reject { |e| e == "index.html" }
        written.size.should eq(1)
        written.first.bytesize.should be <= Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
        File.exists?(File.join(output_dir, "tags", written.first, "index.html")).should be_true
      end
    end

    # Regression for https://github.com/hahwul/hwaro/issues/485
    # `authors` is stored on a dedicated `page.authors` property (so the
    # `site.authors` aggregation can use it) rather than in `page.taxonomies`.
    # The taxonomy generator used to special-case only `tags`, so configuring
    # `[[taxonomies]] name = "authors"` silently produced no listing pages.
    it "generates index and term pages for the `authors` taxonomy" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("authors")]

      site = Hwaro::Models::Site.new(config)

      page1 = Hwaro::Models::Page.new("post1.md")
      page1.title = "Post 1"
      page1.url = "/post1/"
      page1.authors = ["alice", "bob"]
      page1.draft = false
      page1.generated = false
      page1.front_matter_keys = ["title", "authors"]

      page2 = Hwaro::Models::Page.new("post2.md")
      page2.title = "Post 2"
      page2.url = "/post2/"
      page2.authors = ["alice"]
      page2.draft = false
      page2.generated = false
      page2.front_matter_keys = ["title", "authors"]

      site.pages = [page1, page2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }

        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        File.exists?(File.join(output_dir, "authors", "index.html")).should be_true
        File.exists?(File.join(output_dir, "authors", "alice", "index.html")).should be_true
        File.exists?(File.join(output_dir, "authors", "bob", "index.html")).should be_true
      end
    end
  end

  describe "configurable sorting" do
    # Three pages whose title order (Alpha, Bravo, Charlie) deliberately
    # disagrees with their date order (Charlie newest) and weight order
    # (Bravo lightest), so each sort mode produces a distinct listing.
    tagged_pages = -> do
      a = Hwaro::Models::Page.new("a.md")
      a.title = "Alpha"
      a.url = "/blog/alpha/"
      a.tags = ["crystal"]
      a.date = Time.utc(2024, 1, 2)
      a.weight = 2

      b = Hwaro::Models::Page.new("b.md")
      b.title = "Bravo"
      b.url = "/blog/bravo/"
      b.tags = ["crystal"]
      b.date = Time.utc(2024, 1, 1)
      b.weight = 1

      c = Hwaro::Models::Page.new("c.md")
      c.title = "Charlie"
      c.url = "/blog/charlie/"
      c.tags = ["crystal"]
      c.date = Time.utc(2024, 1, 3)
      c.weight = 3

      [a, b, c] of Hwaro::Models::Page
    end

    generate_term_html = ->(tax : Hwaro::Models::TaxonomyConfig, pages : Array(Hwaro::Models::Page)) do
      config = Hwaro::Models::Config.new
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)
      site.pages = pages
      html = ""
      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        html = File.read(File.join(output_dir, "tags", "crystal", "index.html"))
      end
      html
    end

    it "orders a term's pages newest-first by default" do
      html = generate_term_html.call(Hwaro::Models::TaxonomyConfig.new("tags"), tagged_pages.call)
      html.index!("Charlie").should be < html.index!("Alpha")
      html.index!("Alpha").should be < html.index!("Bravo")
    end

    it "orders a term's pages by title ascending with sort_by = \"title\"" do
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.sort_by = "title"
      html = generate_term_html.call(tax, tagged_pages.call)
      html.index!("Alpha").should be < html.index!("Bravo")
      html.index!("Bravo").should be < html.index!("Charlie")
    end

    it "reverses the title order with reverse = true" do
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.sort_by = "title"
      tax.reverse = true
      html = generate_term_html.call(tax, tagged_pages.call)
      html.index!("Charlie").should be < html.index!("Bravo")
      html.index!("Bravo").should be < html.index!("Alpha")
    end

    it "orders a term's pages by weight ascending with sort_by = \"weight\"" do
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.sort_by = "weight"
      html = generate_term_html.call(tax, tagged_pages.call)
      html.index!("Bravo").should be < html.index!("Alpha")
      html.index!("Alpha").should be < html.index!("Charlie")
    end

    it "flips date order to oldest-first with reverse = true" do
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.reverse = true
      html = generate_term_html.call(tax, tagged_pages.call)
      html.index!("Bravo").should be < html.index!("Alpha")
      html.index!("Alpha").should be < html.index!("Charlie")
    end

    it "orders index terms by count desc (name-asc tiebreak) with terms_sort_by = \"count\"" do
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.terms_sort_by = "count"
      config = Hwaro::Models::Config.new
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)

      pages = [
        {"p1.md", ["alpha"]},
        {"p2.md", ["beta", "gamma"]},
        {"p3.md", ["beta", "gamma"]},
      ].map do |(path, tags)|
        p = Hwaro::Models::Page.new(path)
        p.title = path
        p.url = "/blog/#{path}/"
        p.tags = tags
        p
      end
      site.pages = pages

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        index = File.read(File.join(output_dir, "tags", "index.html"))
        # count 2 terms first (beta before gamma by name), then alpha (count 1).
        index.index!(">beta<").should be < index.index!(">gamma<")
        index.index!(">gamma<").should be < index.index!(">alpha<")
      end
    end

    it "keeps the term feed date-desc when sort_by = \"title\"" do
      tax = Hwaro::Models::TaxonomyConfig.new("tags")
      tax.sort_by = "title"
      tax.feed = true
      config = Hwaro::Models::Config.new
      config.base_url = "http://localhost"
      config.taxonomies = [tax]
      site = Hwaro::Models::Site.new(config)

      older = Hwaro::Models::Page.new("older.md")
      older.title = "Aardvark (older)"
      older.url = "/blog/older/"
      older.tags = ["crystal"]
      older.date = Time.utc(2024, 1, 1)

      newer = Hwaro::Models::Page.new("newer.md")
      newer.title = "Zebra (newer)"
      newer.url = "/blog/newer/"
      newer.tags = ["crystal"]
      newer.date = Time.utc(2024, 6, 1)

      site.pages = [older, newer]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # The written term page honors sort_by = "title" (Aardvark first)…
        term_html = File.read(File.join(output_dir, "tags", "crystal", "index.html"))
        term_html.index!("Aardvark").should be < term_html.index!("Zebra")

        # …but the term FEED stays reverse-chronological (Zebra first).
        feed = File.read(File.join(output_dir, "tags", "crystal", "rss.xml"))
        feed.index!("Zebra").should be < feed.index!("Aardvark")
      end
    end

    it "exposes get_taxonomy items name-sorted by default and count-sorted when configured" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      p1 = Hwaro::Models::Page.new("p1.md")
      p1.title = "P1"
      p1.url = "/blog/p1/"
      p1.tags = ["zeta", "alpha"]
      p2 = Hwaro::Models::Page.new("p2.md")
      p2.title = "P2"
      p2.url = "/blog/p2/"
      p2.tags = ["zeta"]
      site.pages = [p1, p2]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)

        # Default: alphabetical, regardless of page-scan insertion order.
        vars = Hwaro::Core::Build::Builder.new.global_template_vars(site)
        tag_item_names(vars).should eq(["alpha", "zeta"])

        # count: zeta (2 pages) first.
        config.taxonomies[0].terms_sort_by = "count"
        vars = Hwaro::Core::Build::Builder.new.global_template_vars(site)
        tag_item_names(vars).should eq(["zeta", "alpha"])
      end
    end

    it "orders term names alphabetically ignoring case, on the index and in get_taxonomy" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)

      page = Hwaro::Models::Page.new("p.md")
      page.title = "P"
      page.url = "/blog/p/"
      page.tags = ["acp", "SRI", "Zola", "beta"]
      site.pages = [page]

      Dir.mktmpdir do |output_dir|
        templates = {
          "taxonomy"      => "<html>{{ content }}</html>",
          "taxonomy_term" => "<html>{{ content }}</html>",
        }
        Hwaro::Content::Taxonomies.generate(site, output_dir, templates)
        index = File.read(File.join(output_dir, "tags", "index.html"))
        positions = ["acp", "beta", "SRI", "Zola"].map { |t| index.index!(">#{t}<") }
        positions.should eq(positions.sort)

        expected = ["acp", "beta", "SRI", "Zola"]
        tag_item_names(Hwaro::Core::Build::Builder.new.global_template_vars(site)).should eq(expected)
        # Equal counts fall back to the same name order.
        config.taxonomies[0].terms_sort_by = "count"
        tag_item_names(Hwaro::Core::Build::Builder.new.global_template_vars(site)).should eq(expected)
      end
    end
  end
end

describe Hwaro::Models::TaxonomyConfig do
  describe "#initialize" do
    it "creates taxonomy config with name" do
      config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.name.should eq("tags")
    end
  end

  describe "properties" do
    it "has sitemap property" do
      config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.sitemap.should be_true # Default value
    end

    it "has feed property" do
      config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.feed.should be_false # Default value
    end

    it "has paginate_by property" do
      config = Hwaro::Models::TaxonomyConfig.new("tags")
      config.paginate_by.should be_nil # Default value
    end

    it "can set properties" do
      config = Hwaro::Models::TaxonomyConfig.new("categories")
      config.sitemap = false
      config.feed = true
      config.paginate_by = 10

      config.sitemap.should be_false
      config.feed.should be_true
      config.paginate_by.should eq(10)
    end
  end
end
