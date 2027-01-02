require "../../../../spec_helper"
require "../../../../../src/core/build/builder"
require "../../../../support/build_helper"

# Reopen Builder to expose private Transform helpers for testing.
module Hwaro::Core::Build
  class Builder
    def test_build_subsections(ctx : Lifecycle::BuildContext)
      build_subsections(ctx)
    end

    def test_link_page_navigation(ctx : Lifecycle::BuildContext)
      link_page_navigation(ctx)
    end

    def test_collect_assets(ctx : Lifecycle::BuildContext)
      collect_assets(ctx)
    end

    def test_populate_taxonomies(ctx : Lifecycle::BuildContext)
      populate_taxonomies(ctx)
    end

    def test_rebuild_taxonomies(site : Models::Site, pages : Array(Models::Page))
      rebuild_taxonomies(site, pages)
    end

    def test_update_taxonomies_incremental(site, changed_pages, snapshot)
      update_taxonomies_incremental(site, changed_pages, snapshot)
    end

    def test_compute_series(site : Models::Site)
      compute_series(site)
    end

    def test_aggregate_site_authors(site : Models::Site)
      aggregate_site_authors(site)
    end

    def test_recompute_series_for_pages(site, changed, old_names = {} of String => String?)
      recompute_series_for_pages(site, changed, old_names)
    end

    def test_relink_navigation_for_sections(site, affected = Set(String).new)
      relink_navigation_for_sections(site, affected)
    end

    def test_recompute_related_posts_for_pages(site, changed, removed = Set(String).new)
      recompute_related_posts_for_pages(site, changed, removed)
    end

    def test_run_transform(ctx : Lifecycle::BuildContext, profiler : Profiler)
      execute_transform_phase(ctx, profiler)
    end

    def test_set_transform_site(site : Models::Site)
      @site = site
    end
  end
end

# Each fixture gets a URL of its own (the parse phase's job): pages sharing
# one collide, and a collision loser is no one's neighbour.
private def make_section(path : String, name : String) : Hwaro::Models::Section
  s = Hwaro::Models::Section.new(path)
  s.section = name
  s.url = "/#{path}/"
  s
end

private def make_page(path : String, section : String = "") : Hwaro::Models::Page
  p = Hwaro::Models::Page.new(path)
  p.section = section
  p.url = "/#{path}/"
  p
end

describe Hwaro::Core::Build::Phases::Transform do
  describe "#build_subsections" do
    it "keeps sibling breadcrumbs independent and scoped to the page language" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      docs = make_section("docs/_index.md", "docs")
      translated = make_section("docs/_index.ko.md", "docs")
      translated.language = "ko"
      ctx.sections = [docs, translated]
      first = make_page("docs/a.md", "docs")
      second = make_page("docs/b.md", "docs")
      korean = make_page("docs/a.ko.md", "docs")
      korean.language = "ko"
      ctx.pages = [first, korean, second]

      Hwaro::Core::Build::Builder.new.test_build_subsections(ctx)
      first.ancestors.should eq([docs])
      korean.ancestors.should eq([translated])
      first.ancestors.clear
      second.ancestors.should eq([docs])
    end

    it "links subsections to their parent" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      parent = make_section("docs/_index.md", "docs")
      child = make_section("docs/guide/_index.md", "docs/guide")
      ctx.sections = [parent, child]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_build_subsections(ctx)

      parent.subsections.size.should eq(1)
      parent.subsections.first.section.should eq("docs/guide")
      child.ancestors.size.should eq(1)
      child.ancestors.first.section.should eq("docs")
    end

    # Regression: top-level sections were never linked to the root
    # `_index.md` (section ""), so the homepage's `section.subsections` was
    # always empty. The root still must not become a breadcrumb ancestor.
    it "links top-level sections to the root section without making it an ancestor" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      root = make_section("_index.md", "")
      docs = make_section("docs/_index.md", "docs")
      guide = make_section("docs/guide/_index.md", "docs/guide")
      ctx.sections = [root, docs, guide]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_build_subsections(ctx)

      root.subsections.map(&.section).should eq(["docs"])
      docs.subsections.map(&.section).should eq(["docs/guide"])
      docs.ancestors.should be_empty
      guide.ancestors.map(&.section).should eq(["docs"])
    end

    it "does not attach a translated top-level section to the default-language root" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      config = Hwaro::Models::Config.new
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      ctx.site = Hwaro::Models::Site.new(config)

      root = make_section("_index.md", "")
      ko_posts = make_section("posts/_index.ko.md", "posts")
      ko_posts.language = "ko"
      ctx.sections = [root, ko_posts]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_build_subsections(ctx)

      root.subsections.should be_empty
    end

    # `docs/_index.md` (en only) + `docs/guide/_index.md` and its `.ko`
    # translation: the ko guide fell back to the en parent and was listed in
    # the English `section.subsections` / `get_section().subsections`.
    it "does not list a translated subsection under a default-language parent" do
      config = <<-TOML
        title = "T"
        base_url = "https://example.com/sub"
        default_language = "en"
        [languages.en]
        weight = 1
        [languages.ko]
        weight = 2
        TOML
      content = {
        "docs/_index.md"          => "+++\ntitle = \"Docs\"\n+++\n",
        "docs/guide/_index.md"    => "+++\ntitle = \"Guide\"\n+++\n",
        "docs/guide/_index.ko.md" => "+++\ntitle = \"가이드\"\n+++\n",
      }
      templates = {
        "section.html" => "S:{% for s in section.subsections %}[{{ s.title }}]{% endfor %}" \
                          "|G:{% for s in get_section(path=\"docs\").subsections %}[{{ s.title }}]{% endfor %}",
        "page.html" => "{{ content }}",
      }
      build_site(config, content_files: content, template_files: templates) do
        File.read("public/docs/index.html").should eq("S:[Guide]|G:[Guide]")
        # The ko guide still renders, its breadcrumb still reaching the en parent.
        File.exists?("public/ko/docs/guide/index.html").should be_true
      end
    end

    it "links page ancestors based on section path" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      docs = make_section("docs/_index.md", "docs")
      guide = make_section("docs/guide/_index.md", "docs/guide")
      page = make_page("docs/guide/topic.md", "docs/guide")
      ctx.sections = [docs, guide]
      ctx.pages = [page]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_build_subsections(ctx)

      page.ancestors.map(&.section).should eq(["docs", "docs/guide"])
    end

    it "resolves per-language ancestors for multilingual section indexes" do
      # posts/_index.md (default) and posts/_index.ko.md both have section
      # "posts"; a language-blind lookup made the last one win, so every page's
      # breadcrumb pointed at one language's section. Each page must get its OWN
      # language's section.
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      config = Hwaro::Models::Config.new
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      site = Hwaro::Models::Site.new(config)
      ctx.site = site

      en_index = make_section("posts/_index.md", "posts")
      en_index.url = "/posts/"
      ko_index = make_section("posts/_index.ko.md", "posts")
      ko_index.language = "ko"
      ko_index.url = "/ko/posts/"
      ctx.sections = [en_index, ko_index]

      en_page = make_page("posts/a.md", "posts")
      ko_page = make_page("posts/a.ko.md", "posts")
      ko_page.language = "ko"
      ctx.pages = [en_page, ko_page]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_build_subsections(ctx)

      en_page.ancestors.map(&.url).should eq(["/posts/"])
      ko_page.ancestors.map(&.url).should eq(["/ko/posts/"])
    end
  end

  describe "#link_page_navigation" do
    # ko pages in a section with no `_index.ko.md`: `section.pages` sorted
    # them by the en section's `sort_by = "weight"`, prev/next by date.
    it "orders untranslated-section pages like section.pages" do
      config = <<-TOML
        title = "T"
        base_url = "https://example.com/sub"
        default_language = "en"
        [languages.en]
        weight = 1
        [languages.ko]
        weight = 2
        TOML
      content = {
        "blog/_index.md" => "+++\ntitle = \"Blog\"\nsort_by = \"weight\"\n+++\n",
        "blog/a.ko.md"   => "+++\ntitle = \"KA\"\nweight = 2\ndate = \"2024-01-02\"\n+++\n",
        "blog/b.ko.md"   => "+++\ntitle = \"KB\"\nweight = 1\ndate = \"2024-01-01\"\n+++\n",
        "blog/c.ko.md"   => "+++\ntitle = \"KC\"\nweight = 3\ndate = \"2023-01-01\"\n+++\n",
      }
      templates = {
        "page.html" => "{% for p in section.pages %}[{{ p.title }}]{% endfor %}" \
                       "|L={% if page.lower %}{{ page.lower.title }}{% endif %}" \
                       "|H={% if page.higher %}{{ page.higher.title }}{% endif %}",
        "section.html" => "",
      }
      build_site(config, content_files: content, template_files: templates) do
        # section.pages leaves the current page out.
        File.read("public/ko/blog/c/index.html").should eq("[KB][KA]|L=KA|H=")
        File.read("public/ko/blog/b/index.html").should eq("[KA][KC]|L=|H=KA")
      end
    end

    it "links pages with lower/higher in flat reading order" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      section = make_section("blog/_index.md", "blog")
      section.is_index = true
      section.weight = 1
      # Sorted by weight ascending within the section
      page_a = make_page("blog/a.md", "blog")
      page_a.title = "A"
      page_a.weight = 1
      page_b = make_page("blog/b.md", "blog")
      page_b.title = "B"
      page_b.weight = 2

      ctx.sections = [section]
      ctx.pages = [page_a, page_b]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_link_page_navigation(ctx)

      # Flat order: section index → page_a (weight 1) → page_b (weight 2)
      section.lower.should be_nil
      section.higher.should eq(page_a)

      page_a.lower.should eq(section)
      page_a.higher.should eq(page_b)

      page_b.lower.should eq(page_a)
      page_b.higher.should be_nil
    end

    # Regression: a headless (`render = false`) page is never written, but it
    # sat in the reading order, so its neighbours linked to a 404.
    it "leaves headless (render = false) pages out of the reading order" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      ctx.site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)

      section = make_section("blog/_index.md", "blog")
      section.sort_by = "weight"
      a = make_page("blog/a.md", "blog")
      a.weight = 1
      hidden = make_page("blog/hidden.md", "blog")
      hidden.weight = 2
      hidden.render = false
      c = make_page("blog/c.md", "blog")
      c.weight = 3
      ctx.sections = [section]
      ctx.pages = [a, hidden, c]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_link_page_navigation(ctx)

      a.higher.should eq(c)
      c.lower.should eq(a)
      hidden.lower.should be_nil
      hidden.higher.should be_nil

      # The serve relink must agree with the cold build.
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      site.sections = [section]
      site.pages = [c, hidden, a]
      builder.test_relink_navigation_for_sections(site).should be_empty
    end

    # Regression: a section whose parent directory has no `_index.md`
    # (`guide/basics/_index.md`, no `guide/_index.md`) was neither a
    # top-level section nor anyone's subsection, and append_orphan_pages skips
    # a known section's pages — the whole subtree had no prev/next at all.
    it "walks a section whose parent directory has no _index.md" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      ctx.site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)

      root = make_section("_index.md", "")
      top = make_section("top/_index.md", "top")
      top.weight = 1
      t1 = make_page("top/t1.md", "top")
      basics = make_section("guide/basics/_index.md", "guide/basics")
      basics.weight = 2
      basics.sort_by = "weight"
      b1 = make_page("guide/basics/b1.md", "guide/basics")
      b1.weight = 1
      b2 = make_page("guide/basics/b2.md", "guide/basics")
      b2.weight = 2
      ctx.sections = [root, top, basics]
      ctx.pages = [t1, b1, b2]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_build_subsections(ctx)
      builder.test_link_page_navigation(ctx)

      chain = [] of String
      page = root.as(Hwaro::Models::Page?)
      while page
        chain << page.path
        page = page.higher
      end
      chain.should eq(["_index.md", "top/_index.md", "top/t1.md",
                       "guide/basics/_index.md", "guide/basics/b1.md", "guide/basics/b2.md"])
      b1.lower.should eq(basics)
      b2.lower.should eq(b1)

      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      site.sections = [basics, root, top]
      site.pages = [b2, t1, b1]
      builder.test_relink_navigation_for_sections(site).should be_empty
    end

    it "links page bundles alongside single-file pages (issue #539)" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      section = make_section("posts/_index.md", "posts")
      section.is_index = true
      section.weight = 1
      section.sort_by = "weight"

      # Single-file page
      foo = make_page("posts/foo.md", "posts")
      foo.title = "Foo"
      foo.weight = 1
      # Page bundle (index.md) — also has is_index = true for URL generation,
      # but should still receive lower/higher links.
      bar = make_page("posts/bar/index.md", "posts")
      bar.title = "Bar"
      bar.weight = 2
      bar.is_index = true

      ctx.sections = [section]
      ctx.pages = [foo, bar]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_link_page_navigation(ctx)

      # Flat order: section index → foo (weight 1) → bar (weight 2)
      foo.lower.should eq(section)
      foo.higher.should eq(bar)

      bar.lower.should eq(foo)
      bar.higher.should be_nil
    end

    it "leads the reading order with the site root index, not trailing it (book prev/next)" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)

      # Site root index (content/index.md): is_index with an empty section.
      # Previously it was appended as a generic orphan and landed LAST, making
      # the book scaffold's prev/next chain wrap (home got a prev, chapter-1
      # lost its prev). It must lead the reading order instead.
      home = make_page("index.md", "")
      home.title = "Introduction"
      home.is_index = true
      home.weight = 0

      chapter = make_section("chapter-1/_index.md", "chapter-1")
      chapter.is_index = true
      chapter.weight = 1
      lesson = make_page("chapter-1/intro.md", "chapter-1")
      lesson.title = "Intro"
      lesson.weight = 1

      ctx.sections = [chapter]
      ctx.pages = [home, lesson]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_link_page_navigation(ctx)

      # Flat order: home → chapter-1 index → lesson
      home.lower.should be_nil
      home.higher.should eq(chapter)
      chapter.lower.should eq(home)
      lesson.higher.should be_nil
    end

    it "links each language as its own prev/next chain (multilingual)" do
      # docs/_index.md and docs/_index.ko.md share section "docs"; a
      # language-blind flat list interleaved both languages, so an English
      # page's "next" was its own Korean translation.
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      config = Hwaro::Models::Config.new
      config.default_language = "en"
      config.languages["ko"] = Hwaro::Models::LanguageConfig.new("ko")
      site = Hwaro::Models::Site.new(config)
      ctx.site = site

      en_index = make_section("docs/_index.md", "docs")
      en_index.is_index = true
      en_index.sort_by = "weight"
      ko_index = make_section("docs/_index.ko.md", "docs")
      ko_index.is_index = true
      ko_index.sort_by = "weight"
      ko_index.language = "ko"

      en_a = make_page("docs/a.md", "docs")
      en_a.weight = 1
      en_b = make_page("docs/b.md", "docs")
      en_b.weight = 2
      ko_a = make_page("docs/a.ko.md", "docs")
      ko_a.weight = 1
      ko_a.language = "ko"
      ko_b = make_page("docs/b.ko.md", "docs")
      ko_b.weight = 2
      ko_b.language = "ko"

      ctx.sections = [en_index, ko_index]
      ctx.pages = [en_a, ko_a, en_b, ko_b]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_set_transform_site(site)
      builder.test_link_page_navigation(ctx)

      # English chain: index → a → b, never touching a Korean page
      en_index.higher.should eq(en_a)
      en_a.lower.should eq(en_index)
      en_a.higher.should eq(en_b)
      en_b.higher.should be_nil

      # Korean chain, independent of the English one
      ko_index.lower.should be_nil
      ko_index.higher.should eq(ko_a)
      ko_a.lower.should eq(ko_index)
      ko_a.higher.should eq(ko_b)
      ko_b.higher.should be_nil
    end
  end

  describe "#populate_taxonomies / #rebuild_taxonomies" do
    it "groups pages by taxonomy term" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      page1 = make_page("p1.md")
      page1.taxonomies = {"tags" => ["crystal", "ssg"]}
      page2 = make_page("p2.md")
      page2.taxonomies = {"tags" => ["crystal"]}

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [page1, page2])

      site.taxonomies["tags"]["crystal"].size.should eq(2)
      site.taxonomies["tags"]["ssg"].size.should eq(1)
    end

    it "keeps section index pages out of get_taxonomy" do
      # The generator reads site.pages only, so a section's `tags` never get
      # a term page: counting it inflated get_taxonomy and let
      # get_taxonomy_url link /tags/sectag/, which is never written.
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      section = Hwaro::Models::Section.new("blog/_index.md")
      section.taxonomies = {"tags" => ["sectag", "shared"]}
      page = make_page("blog/p.md", "blog")
      page.taxonomies = {"tags" => ["shared"]}

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [page, section] of Hwaro::Models::Page)
      site.taxonomies["tags"].keys.should eq(["shared"])
      site.taxonomies["tags"]["shared"].should eq([page])

      # Serve-mode incremental add follows the same rule.
      builder.test_update_taxonomies_incremental(site, [section] of Hwaro::Models::Page, {} of String => Hash(String, Array(String)))
      site.taxonomies["tags"].keys.should eq(["shared"])
    end

    it "clears existing taxonomies before rebuilding" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      site.taxonomies["stale"] = {"old" => [] of Hwaro::Models::Page}

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [] of Hwaro::Models::Page)

      site.taxonomies.has_key?("stale").should be_false
    end

    it "excludes unpublished and draft pages from get_taxonomy membership" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      published = make_page("p1.md")
      published.taxonomies = {"tags" => ["crystal"]}
      future = make_page("p2.md")
      future.taxonomies = {"tags" => ["crystal"]}
      future.unpublished = true
      draft = make_page("p3.md")
      draft.taxonomies = {"tags" => ["crystal"]}
      draft.draft = true

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [published, future, draft])

      site.taxonomies["tags"]["crystal"].size.should eq(1)
      site.taxonomies["tags"]["crystal"][0].path.should eq("p1.md")
    end

    it "includes a configured 'authors' taxonomy sourced from page.authors" do
      # "authors" lives on @authors, not page.taxonomies, so the render-phase
      # map omitted it — making get_taxonomy("authors") empty even though the
      # generator writes /authors/ pages. It must be present here.
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("authors")]
      site = Hwaro::Models::Site.new(config)
      page1 = make_page("p1.md")
      page1.authors = ["Jane Doe"]
      page2 = make_page("p2.md")
      page2.authors = ["Jane Doe"]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [page1, page2])

      site.taxonomies.has_key?("authors").should be_true
      site.taxonomies["authors"]["Jane Doe"].size.should eq(2)
    end

    it "does not double-count a configured 'tags' taxonomy already in page.taxonomies" do
      config = Hwaro::Models::Config.new
      config.taxonomies = [Hwaro::Models::TaxonomyConfig.new("tags")]
      site = Hwaro::Models::Site.new(config)
      page = make_page("p.md")
      page.taxonomies = {"tags" => ["crystal"]} # merged at parse like the real flow
      page.tags = ["crystal"]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [page])

      # The authors-union pass must skip "tags" (already in page.taxonomies).
      site.taxonomies["tags"]["crystal"].size.should eq(1)
    end

    it "skips empty and whitespace-only terms like the taxonomy generator" do
      # Content::Taxonomies.build_taxonomy_index guards `term.strip.empty?`;
      # the render-phase map must match, or get_taxonomy exposes a "" term
      # whose get_taxonomy_url link 404s (no term page is ever written).
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      page = make_page("p.md")
      page.taxonomies = {"tags" => ["", "  ", "real"]}

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [page])

      site.taxonomies["tags"].keys.should eq(["real"])
    end

    it "skips empty terms in the incremental update path too" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      page = make_page("p.md")
      page.taxonomies = {"tags" => ["real"]}

      builder = Hwaro::Core::Build::Builder.new
      builder.test_rebuild_taxonomies(site, [page])

      snapshot = {"p.md" => {"tags" => ["real"]}}
      page.taxonomies = {"tags" => ["", "real"]}
      builder.test_update_taxonomies_incremental(site, [page], snapshot)

      site.taxonomies["tags"].keys.should eq(["real"])
    end

    it "populates taxonomies via the context-aware variant" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      ctx.site = site

      page = make_page("p.md")
      page.taxonomies = {"categories" => ["news"]}
      ctx.pages = [page]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_populate_taxonomies(ctx)

      site.taxonomies["categories"]["news"].size.should eq(1)
    end
  end

  # Regression: pages whose section has no `_index.md` joined the prev/next
  # chain in the ORDER OF THE INPUT LIST — filesystem discovery order for the
  # cold build (`ctx.pages`), the site model's order for the serve relink
  # (`site.pages`). The chain therefore differed between hosts (ext4 hash
  # order vs APFS) and between a build and the relink right after it, so a
  # serve edit re-rendered pages whose neighbours only "moved" because the
  # two lists were ordered differently.
  describe "orphan page reading order" do
    it "is independent of the input order and identical for build and relink" do
      orders = [] of Array(String)
      [false, true].each do |reverse|
        index = make_page("index.md", "")
        index.is_index = true
        archive = make_page("misc/archive.md", "misc")
        pages = [index, archive] + (0..3).map { |i| make_page("posts/pad#{i}.md", "posts") } + [make_page("posts/one.md", "posts")]
        input = reverse ? pages.reverse : pages.rotate(3)

        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
        ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
        ctx.site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
        ctx.pages = input
        builder = Hwaro::Core::Build::Builder.new
        builder.test_link_page_navigation(ctx)

        chain = [] of String
        page = pages.first
        while page
          chain << page.path
          page = page.higher
        end
        orders << chain

        # The serve relink sees the site model in yet another order; it must
        # agree with the build and report no neighbour change.
        site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
        site.pages = input.shuffle(Random.new(42))
        builder.test_relink_navigation_for_sections(site).should be_empty
      end

      orders[0].should eq(orders[1])
      orders[0].size.should eq(7)
      orders[0].first.should eq("index.md")
    end

    # A root `_index.md` was weight-sorted among the top-level sections, so
    # `01-intro/` (path sorts before `_index.md`) came before the homepage.
    it "leads with a root _index.md, then its pages, then the sections" do
      root = make_section("_index.md", "")
      intro = make_section("01-intro/_index.md", "01-intro")
      about = make_page("about.md", "")
      b1 = make_page("01-intro/b1.md", "01-intro")

      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      ctx.site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      ctx.sections = [intro, root]
      ctx.pages = [b1, about]
      Hwaro::Core::Build::Builder.new.test_link_page_navigation(ctx)

      root.lower.should be_nil
      chain = [] of String
      page = root.as(Hwaro::Models::Page)
      while page
        chain << page.path
        page = page.higher
      end
      chain.should eq(["_index.md", "about.md", "01-intro/_index.md", "01-intro/b1.md"])
    end
  end

  describe "#relink_navigation_for_sections" do
    it "reports the set of pages whose prev/next changed (block reorder)" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      section = make_section("blog/_index.md", "blog")
      section.sort_by = "weight"
      p1 = make_page("blog/p1.md", "blog")
      p1.weight = 1
      p2 = make_page("blog/p2.md", "blog")
      p2.weight = 2
      p3 = make_page("blog/p3.md", "blog")
      p3.weight = 3
      site.sections = [section]
      site.pages = [p1, p2, p3]

      builder = Hwaro::Core::Build::Builder.new
      # First relink establishes pointers; a second no-op relink reports nothing.
      builder.test_relink_navigation_for_sections(site)
      builder.test_relink_navigation_for_sections(site).empty?.should be_true

      # Reorder the block: p3 moves to the front. Pages whose neighbors flipped
      # must be reported — including p1, which is neither p3 nor a changed page.
      p3.weight = 0
      changed = builder.test_relink_navigation_for_sections(site)
      changed.empty?.should be_false
      changed.map(&.path).should contain("blog/p1.md")
    end
  end

  describe "#recompute_related_posts_for_pages" do
    it "drops a removed page from referrers' related_posts via removed_paths" do
      config = Hwaro::Models::Config.new
      config.related.enabled = true
      config.related.taxonomies = ["tags"]
      config.related.limit = 5
      site = Hwaro::Models::Site.new(config)

      a = make_page("a.md")
      a.tags = ["crystal"]
      b = make_page("b.md")
      b.tags = ["crystal"]
      site.pages = [a, b]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_recompute_related_posts_for_pages(site, [a, b])
      b.related_posts.map(&.path).should contain("a.md") # a and b are related

      # `a` turns draft/future -> removed from site.pages. Without seeding the
      # removed path, b would keep a stale related link to a (a now-deleted page).
      site.pages = [b]
      updated = builder.test_recompute_related_posts_for_pages(site, [] of Hwaro::Models::Page, Set{"a.md"})
      updated.should contain("b.md")
      b.related_posts.map(&.path).should_not contain("a.md")
    end
  end

  describe "#aggregate_site_authors" do
    it "excludes draft pages so site.authors matches the /authors/ generator" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      published = make_page("pub.md")
      published.authors = ["Alice"]
      published.draft = false
      drafted = make_page("draft.md")
      drafted.authors = ["Alice"]
      drafted.draft = true
      site.pages = [published, drafted]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_aggregate_site_authors(site)

      site.authors.has_key?("alice").should be_true
      pages_raw = site.authors["alice"].raw.as(Hash(Crinja::Value, Crinja::Value))["pages"].raw.as(Array(Crinja::Value))
      pages_raw.size.should eq(1) # only the published page, not the draft
    end

    it "enriches an author whose data key is written with capitals" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      page = make_page("a.md")
      page.authors = ["JohnDoe"]
      site.pages = [page]
      site.data["authors"] = Crinja::Value.new({
        "JohnDoe" => Crinja::Value.new({"name" => Crinja::Value.new("John Doe"), "bio" => Crinja::Value.new("Creator")}),
      })

      builder = Hwaro::Core::Build::Builder.new
      builder.test_aggregate_site_authors(site)

      author = site.authors["johndoe"].raw.as(Hash(Crinja::Value, Crinja::Value))
      author[Crinja::Value.new("name")].to_s.should eq("John Doe")
      author[Crinja::Value.new("bio")].to_s.should eq("Creator")
    end

    # "The author name (from data, else the ID as first written)": a blank
    # `name:` beside other fields printed an empty byline.
    it "keeps the id as the name when the data entry's name is blank" do
      [Crinja::Value.new(""), Crinja::Value.new(nil)].each do |blank|
        site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
        page = make_page("a.md")
        page.authors = ["Ann"]
        site.pages = [page]
        site.data["authors"] = Crinja::Value.new({
          "ann" => Crinja::Value.new({"name" => blank, "bio" => Crinja::Value.new("writer")}),
        })

        builder = Hwaro::Core::Build::Builder.new
        builder.test_aggregate_site_authors(site)

        author = site.authors["ann"].raw.as(Hash(Crinja::Value, Crinja::Value))
        author[Crinja::Value.new("name")].to_s.should eq("Ann")
        author[Crinja::Value.new("bio")].to_s.should eq("writer")
      end
    end

    it "excludes headless pages, which are never written" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      shown = make_page("shown.md")
      shown.authors = ["alice"]
      headless = make_page("headless.md")
      headless.authors = ["alice"]
      headless.render = false
      site.pages = [shown, headless]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_aggregate_site_authors(site)

      pages_raw = site.authors["alice"].raw.as(Hash(Crinja::Value, Crinja::Value))["pages"].raw.as(Array(Crinja::Value))
      pages_raw.size.should eq(1)
    end

    # Regression: `sort_pages(…, "date", true)` reversed an already
    # newest-first comparator, so `author.pages` listed the oldest post first.
    it "lists an author's pages newest first" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      pages = {"p2021.md" => 2021, "p2023.md" => 2023, "p2022.md" => 2022}.map do |path, year|
        p = make_page(path)
        p.title = path
        p.date = Time.utc(year, 1, 1)
        p.authors = ["alice"]
        p
      end
      site.pages = pages

      builder = Hwaro::Core::Build::Builder.new
      builder.test_aggregate_site_authors(site)

      pages_raw = site.authors["alice"].raw.as(Hash(Crinja::Value, Crinja::Value))["pages"].raw.as(Array(Crinja::Value))
      pages_raw.map { |v| v.raw.as(Hash(Crinja::Value, Crinja::Value))["title"].to_s }
        .should eq(["p2023.md", "p2022.md", "p2021.md"])
    end
  end

  describe "#update_taxonomies_incremental" do
    it "removes old assignments and adds new ones for changed pages" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      page = make_page("p.md")
      page.taxonomies = {"tags" => ["new"]}
      site.taxonomies["tags"] = {"old" => [page], "shared" => [page]}

      snapshot = {"p.md" => {"tags" => ["old", "shared"]}}

      builder = Hwaro::Core::Build::Builder.new
      affected = builder.test_update_taxonomies_incremental(site, [page], snapshot)

      affected.includes?({"tags", "old"}).should be_true
      affected.includes?({"tags", "new"}).should be_true
      site.taxonomies["tags"].has_key?("old").should be_false
      site.taxonomies["tags"]["new"].size.should eq(1)
    end
  end

  describe "#compute_series" do
    it "assigns series_index and series_pages within a series" do
      config = Hwaro::Models::Config.new
      config.series.enabled = true
      site = Hwaro::Models::Site.new(config)

      p1 = make_page("a.md")
      p1.title = "A"
      p1.series = "tutorial"
      p1.series_weight = 2
      p2 = make_page("b.md")
      p2.title = "B"
      p2.series = "tutorial"
      p2.series_weight = 1

      site.pages = [p1, p2]
      builder = Hwaro::Core::Build::Builder.new
      builder.test_compute_series(site)

      # Lower series_weight comes first
      p2.series_index.should eq(1)
      p1.series_index.should eq(2)
      p1.series_pages.size.should eq(2)
    end

    it "skips drafts and non-renderable pages" do
      config = Hwaro::Models::Config.new
      config.series.enabled = true
      site = Hwaro::Models::Site.new(config)

      published = make_page("p.md")
      published.title = "P"
      published.series = "guide"
      draft = make_page("d.md")
      draft.title = "D"
      draft.series = "guide"
      draft.draft = true

      site.pages = [published, draft]
      builder = Hwaro::Core::Build::Builder.new
      builder.test_compute_series(site)

      published.series_index.should eq(1)
      # Draft is excluded, leaving a single-member series, which renders no
      # prev/next nav, so series_pages is left empty.
      published.series_pages.size.should eq(0)
    end

    it "leaves series_pages empty for a single-post series" do
      config = Hwaro::Models::Config.new
      config.series.enabled = true
      site = Hwaro::Models::Site.new(config)

      lonely = make_page("lonely.md")
      lonely.title = "Lonely"
      lonely.series = "Lonely"

      site.pages = [lonely]
      builder = Hwaro::Core::Build::Builder.new
      builder.test_compute_series(site)

      lonely.series_index.should eq(1)
      lonely.series_pages.size.should eq(0)
    end
  end

  describe "#recompute_series_for_pages" do
    it "drops and restores a series member as its URL collides and recovers" do
      site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
      a, b, c = {"a", "b", "c"}.map { |name| make_page("#{name}.md") }
      site.pages = [a, b, c]
      site.pages.each(&.series=("book"))
      builder = Hwaro::Core::Build::Builder.new
      builder.test_compute_series(site)

      c.url = b.url
      builder.test_recompute_series_for_pages(site, [c])
      c.series_index.should eq(0)
      c.series_pages.should be_empty
      a.series_pages.should eq([a, b])

      c.url = "/new/"
      builder.test_recompute_series_for_pages(site, [c])
      c.series_index.should eq(3)
      b.series_pages.should eq([a, b, c])
    end

    it "recomputes only the affected series" do
      config = Hwaro::Models::Config.new
      config.series.enabled = true
      site = Hwaro::Models::Site.new(config)

      p1 = make_page("p1.md"); p1.title = "P1"; p1.series = "tutorial"
      p2 = make_page("p2.md"); p2.title = "P2"; p2.series = "tutorial"
      other = make_page("o.md"); other.title = "O"; other.series = "other"
      site.pages = [p1, p2, other]

      builder = Hwaro::Core::Build::Builder.new
      affected = builder.test_recompute_series_for_pages(site, [p1])
      affected.includes?("tutorial").should be_true
      affected.includes?("other").should be_false
    end

    it "clears the index of a page that left the series or was drafted out of it" do
      config = Hwaro::Models::Config.new
      config.series.enabled = true
      site = Hwaro::Models::Site.new(config)

      p1 = make_page("p1.md"); p1.title = "P1"; p1.series = "S"
      p2 = make_page("p2.md"); p2.title = "P2"; p2.series = "S"
      p3 = make_page("p3.md"); p3.title = "P3"; p3.series = "S"
      site.pages = [p1, p2, p3]
      builder = Hwaro::Core::Build::Builder.new
      builder.test_compute_series(site)

      p1.series = nil
      p2.draft = true
      builder.test_recompute_series_for_pages(site, [p1, p2], {"p1.md" => "S", "p2.md" => "S"})

      p1.series_index.should eq(0)
      p2.series_index.should eq(0)
      p2.series_pages.should be_empty
      p3.series_index.should eq(1)
    end

    it "leaves series_pages empty for a single-post series" do
      config = Hwaro::Models::Config.new
      config.series.enabled = true
      site = Hwaro::Models::Site.new(config)

      lonely = make_page("lonely.md"); lonely.title = "Lonely"; lonely.series = "Lonely"
      site.pages = [lonely]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_recompute_series_for_pages(site, [lonely])

      lonely.series_index.should eq(1)
      lonely.series_pages.size.should eq(0)
    end
  end

  describe "#collect_assets" do
    it "collects co-located assets for pages and sections" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("content/blog/post")
          File.write("content/blog/post/index.md", "---\ntitle: P\n---\nbody")
          File.write("content/blog/post/cover.png", "binary")

          options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
          ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
          page = make_page("blog/post/index.md", "blog")
          page.is_index = true
          ctx.pages = [page]

          builder = Hwaro::Core::Build::Builder.new
          builder.test_collect_assets(ctx)

          page.assets.any?(&.ends_with?("cover.png")).should be_true
        end
      end
    end

    it "refreshes shared bundle contents and keeps each translation's lists independent" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("content/gallery/img")
          File.write("content/gallery/img/pic.jpg", "photo")
          File.write("content/gallery/img/draft.txt", "draft")
          config = Hwaro::Models::Config.new
          config.content_files.disallow_extensions = [".txt"]
          ctx = Hwaro::Core::Lifecycle::BuildContext.new(Hwaro::Config::Options::BuildOptions.new(output_dir: "public"))
          ctx.config = config
          page = make_page("gallery/index.md")
          translated = make_page("gallery/index.ko.md")
          translated.language = "ko"
          ctx.pages = [page, translated]
          ctx.pages.each { |p| p.is_index = true }
          builder = Hwaro::Core::Build::Builder.new
          builder.test_collect_assets(ctx)

          page.assets.clear
          page.unpublished_assets.not_nil!.clear
          translated.assets.map { |path| Path[path].to_posix.to_s }.should eq(["gallery/img/pic.jpg"])
          translated.unpublished_assets.should eq(["img/draft.txt"])

          # A new index transfers the entire folder to the nested bundle.
          File.write("content/gallery/img/index.md", "# New")
          builder.test_collect_assets(ctx)
          ctx.pages.each do |p|
            p.assets.should be_empty
            p.unpublished_assets.should be_nil
          end
        end
      end
    end

    it "does not re-collect a translated-only bundle's assets into the ancestor section" do
      # `photos/` holds only `index.ko.md` — a bundle by ReadContent's
      # language-stripped rule. A literal index.md/_index.md probe misses
      # it, so the ancestor section re-published `pic.jpg` under its own
      # URL alongside the bundle's copy.
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("content/gallery/photos")
          File.write("content/gallery/_index.md", "---\ntitle: G\n---\n")
          File.write("content/gallery/photos/index.ko.md", "---\ntitle: P\n---\nbody")
          File.write("content/gallery/photos/pic.jpg", "jpg")

          config = Hwaro::Models::Config.new
          config.default_language = "en"
          config.languages["ko"] = Hwaro::Models::LanguageConfig.new(code: "ko")

          options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
          ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
          ctx.config = config

          section = make_section("gallery/_index.md", "gallery")
          section.is_index = true
          bundle = make_page("gallery/photos/index.ko.md", "gallery")
          bundle.is_index = true
          bundle.language = "ko"
          ctx.sections = [section]
          ctx.pages = [bundle]

          builder = Hwaro::Core::Build::Builder.new
          builder.test_collect_assets(ctx)

          bundle.assets.should contain("gallery/photos/pic.jpg")
          section.assets.should_not contain("gallery/photos/pic.jpg")
        end
      end
    end
  end

  describe "#execute_transform_phase" do
    it "populates the site model with pages and sections" do
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
      ctx = Hwaro::Core::Lifecycle::BuildContext.new(options)
      ctx.config = Hwaro::Models::Config.new

      site = Hwaro::Models::Site.new(ctx.config.not_nil!)

      page = make_page("p.md")
      page.title = "P"
      ctx.pages = [page]

      builder = Hwaro::Core::Build::Builder.new
      builder.test_set_transform_site(site)

      profiler = Hwaro::Profiler.new(enabled: false)
      result = builder.test_run_transform(ctx, profiler)

      result.should eq(Hwaro::Core::Lifecycle::HookResult::Continue)
      site.pages.size.should eq(1)
    end
  end
end

describe "Transform: output-URL collision losers" do
  # `b.md` takes slug "red" and wins /posts/red/ (it sorts first); `red.md`
  # loses the URL and writes nothing, so no page may link it as a
  # neighbour, series member, related post or backlink.
  it "keeps a page that loses its URL out of prev/next, series, related and backlinks" do
    config = <<-TOML
      title = "T"
      base_url = "http://localhost"

      [[taxonomies]]
      name = "tags"

      [related]
      enabled = true
      taxonomies = ["tags"]

      [series]
      enabled = true

      [content]
      backlinks = true
      TOML
    front = ->(title : String, weight : Int32, extra : String) {
      "+++\ntitle = \"#{title}\"\nweight = #{weight}\ntags = [\"x\"]\nseries = \"s\"\n#{extra}+++\n"
    }
    content = {
      "posts/_index.md" => "+++\ntitle = \"Posts\"\nsort_by = \"weight\"\n+++\n",
      "posts/a.md"      => front.call("A", 1, ""),
      "posts/b.md"      => front.call("B", 2, "slug = \"red\"\n"),
      "posts/c.md"      => front.call("C", 4, ""),
      "posts/red.md"    => front.call("Red", 3, "") + "[a](/posts/a/)\n",
    }
    templates = {
      "page.html" => "{{ page.title }}|L={{ page.lower.title }}|H={{ page.higher.title }}" \
                     "|S={% for s in page.series_pages %}{{ s.title }},{% endfor %}" \
                     "|R={% for r in page.related_posts %}{{ r.title }},{% endfor %}" \
                     "|B={% for b in page.backlinks %}{{ b.title }},{% endfor %}",
      "section.html" => "{{ section.title }}",
    }
    log = with_captured_log do
      build_site(config, content_files: content, template_files: templates) do
        File.read("public/posts/red/index.html").should start_with("B|L=A|H=C|")
        File.read("public/posts/c/index.html").should start_with("C|L=B|")
        {"a", "red", "c"}.each do |slug|
          html = File.read("public/posts/#{slug}/index.html")
          html.should contain("|S=A,B,C,|")
          html.should_not contain("Red")
        end
      end
    end
    log.should contain("Duplicate output path '/posts/red/' — 'posts/red.md' collides with 'posts/b.md' and is not written")
  end

  # `<!-- more -->` summaries render before Transform; a summary shortcode
  # reading `page.backlinks` printed none in a cold build, and the right
  # count once serve re-rendered it.
  it "fills backlinks before the summaries render" do
    config = %(title = "T"\nbase_url = "http://localhost"\n[content]\nbacklinks = true\n)
    content = {
      "_index.md" => "+++\ntitle = \"Home\"\n+++\n",
      "a.md"      => "+++\ntitle = \"A\"\n+++\n{{ bl() }}\n<!-- more -->\nrest",
      "b.md"      => "+++\ntitle = \"B\"\n+++\n[a](@/a.md)",
    }
    templates = {
      "index.html"         => "{% for p in site.pages %}[{{ p.title }}:{{ p.summary }}]{% endfor %}",
      "page.html"          => "{{ content }}",
      "shortcodes/bl.html" => "BL={{ page.backlinks | length }}",
    }
    build_site(config, content_files: content, template_files: templates) do
      File.read("public/a/index.html").should contain("BL=1")
      File.read("public/index.html").should contain("[A:BL=1")
    end
  end
end
