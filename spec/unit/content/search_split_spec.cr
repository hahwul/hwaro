require "../../spec_helper"
require "../../support/build_helper"

# =============================================================================
# `[search] split_by_heading` and `[search] facets`.
#
# Contract: the page record stays byte-identical; split adds one record per
# h2/h3 (`url#id` with the real rendered id, `heading`, the section's text),
# sharing the page's scoping and shard. Facets add a field to every record.
# =============================================================================

private SPLIT_CONFIG = <<-TOML
  title = "T"
  base_url = "http://localhost"

  [search]
  enabled = true
  fields = ["title", "content"]
  split_by_heading = true
  TOML

private SPLIT_PAGE = <<-MD
  +++
  title = "Guide"
  tags = ["a"]
  +++
  Intro.

  ## Install Steps

  Run <b>it</b> &amp; wait.

  ### Custom {#my-id}

  Nested.

  #### Deep

  Still nested.

  ## 한국어 제목

  내용.
  MD

private def records(dir : String, file = "public/search.json") : Array(JSON::Any)
  JSON.parse(File.read(File.join(dir, file))).as_a
end

describe "search split_by_heading" do
  it "keeps heading fields local when streaming consecutive pages" do
    config = Hwaro::Models::Config.new
    config.search.enabled = true
    config.search.split_by_heading = true
    config.search.fields = ["url"]
    pages = ["one", "two"].map do |name|
      page = Hwaro::Models::Page.new("#{name}.md")
      page.url = "/#{name}/"
      page.title = name
      page.content = %(<h2 id="a">A</h2>First<h2 id="b">B</h2>Second)
      page
    end
    Dir.mktmpdir do |dir|
      Hwaro::Content::Search.generate(pages, config, dir)
      result = records(dir, "search.json")
      result[3].as_h.keys.should eq(%w[url lang])
      result[4]["title"].should eq("two")
      result[5]["url"].should eq("/two/#b")
      result[5]["content"].should eq("Second")
    end
  end

  it "keeps repeated heading labels local to a single index and tokenization mode" do
    config = Hwaro::Models::Config.new
    config.search.enabled = true
    config.search.split_by_heading = true
    page = Hwaro::Models::Page.new("guide.md")
    page.url = "/guide/"
    page.content = %(<h2 id="a">검색<em>엔진</em></h2>First<h3 id="b">검색<em>엔진</em></h3>Second)
    Dir.mktmpdir do |dir|
      {true, false}.each do |tokenize|
        config.search.tokenize_cjk = tokenize
        Hwaro::Content::Search.generate([page], config, dir)
        rows = records(dir, "search.json")[1..]
        rows.map(&.["heading"].as_s).should eq([tokenize ? "검색 색엔 엔진" : "검색엔진"] * 2)
        rows.map(&.["content"].as_s).should eq(["First", "Second"])
      end
    end
  end

  it "keeps complete headings after a run of unclosed headings at another level" do
    html = %(<h2 id="first">First</h2>) + %(<h2 id="missing">) * 5000 + %(<H3 id="kept">한글</H3>next)
    sections = Hwaro::Content::Search.heading_sections(html)
    sections.map(&.[:id]).should eq(["first", "kept"])
    sections.last[:body].should eq("next")
  end

  it "adds one record per h2/h3 with the real heading id" do
    build_site(SPLIT_CONFIG, content_files: {"guide.md" => SPLIT_PAGE}) do |dir|
      recs = records(dir).select(&.["url"].as_s.starts_with?("/guide/"))
      recs.map(&.["url"].as_s).should eq(["/guide/", "/guide/#install-steps", "/guide/#my-id", "/guide/#한국어-제목"])
      html = File.read(File.join(dir, "public/guide/index.html"))
      recs[1..].each { |r| html.should contain(%(id="#{r["url"].as_s.split('#', 2)[1]}")) }

      page_rec = recs[0]
      page_rec["heading"]?.should be_nil
      page_rec["content"].as_s.should contain("Intro.")

      install = recs[1]
      install["title"].as_s.should eq("Guide")
      install["heading"].as_s.should eq("Install Steps")
      install["content"].as_s.should eq("Run it & wait.")
      install["lang"].as_s.should eq("en")
      # An h4 stays inside its h3 section.
      recs[2]["content"].as_s.should eq("Nested. Deep Still nested.")
      recs[3]["heading"].as_s.should eq("한국어 제목")
    end
  end

  it "keeps the page record byte-identical to an unsplit build" do
    plain = ""
    build_site(SPLIT_CONFIG.sub("split_by_heading = true", ""), content_files: {"guide.md" => SPLIT_PAGE}) do |dir|
      plain = File.read(File.join(dir, "public/search.json"))
    end
    build_site(SPLIT_CONFIG, content_files: {"guide.md" => SPLIT_PAGE}) do |dir|
      split = records(dir).reject { |r| r["heading"]? }
      split.to_json.should eq(plain)
    end
  end

  it "applies content_max_length to section text and respects in_search_index and drafts" do
    config = SPLIT_CONFIG + "\ncontent_max_length = 8\n"
    build_site(config, content_files: {
      "guide.md"  => SPLIT_PAGE,
      "hidden.md" => "+++\ntitle = \"Hidden\"\nin_search_index = false\n+++\n## Secret\n\nx\n",
      "draft.md"  => "+++\ntitle = \"Draft\"\ndraft = true\n+++\n## Wip\n\nx\n",
    }) do |dir|
      urls = records(dir).map(&.["url"].as_s)
      urls.none? { |u| u.includes?("hidden") || u.includes?("draft") }.should be_true
      records(dir).find! { |r| r["url"] == "/guide/#install-steps" }["content"].as_s.should eq("Run it &")
    end
  end

  it "puts section records in their page's shard and scopes them by language" do
    config = SPLIT_CONFIG.sub("split_by_heading = true", "split_by_heading = true\nshards = \"language\"") + <<-TOML

      [languages.ko]
      language_name = "Korean"
      build_search_index = true

      [languages.ja]
      language_name = "Japanese"
      build_search_index = false
      TOML
    build_site(config, content_files: {
      "guide.md"    => SPLIT_PAGE,
      "guide.ko.md" => "+++\ntitle = \"가이드\"\n+++\n## 설치\n\n본문\n",
      "guide.ja.md" => "+++\ntitle = \"ガイド\"\n+++\n## 導入\n\n本文\n",
    }) do |dir|
      en = records(dir, "public/search/en.json").map(&.["url"].as_s)
      en.should contain("/guide/#install-steps")
      ko = records(dir, "public/search/ko.json")
      ko.map(&.["url"].as_s).should eq(["/ko/guide/", "/ko/guide/#설치"])
      ko.all? { |r| r["lang"] == "ko" }.should be_true
      File.exists?(File.join(dir, "public/search/ja.json")).should be_false
      manifest = JSON.parse(File.read(File.join(dir, "public/search/index.json")))
      manifest["fields"].as_a.map(&.as_s).should eq(["title", "content", "url", "lang", "heading"])
      manifest["shards"].as_a.find! { |s| s["id"] == "ko" }["count"].should eq(2)
    end
  end

  it "keeps older versions' sections out under versions search = latest" do
    config = SPLIT_CONFIG + <<-TOML

      [versions]
      search = "latest"

      [[versions.list]]
      name = "v2"
      path = "docs/v2"
      latest = true

      [[versions.list]]
      name = "v1"
      path = "docs/v1"
      TOML
    build_site(config, content_files: {
      "docs/_index.md"    => "+++\ntitle = \"Docs\"\n+++\n",
      "docs/v2/_index.md" => "+++\ntitle = \"V2\"\n+++\n",
      "docs/v1/_index.md" => "+++\ntitle = \"V1\"\n+++\n",
      "docs/v2/a.md"      => "+++\ntitle = \"A2\"\n+++\n## New Api\n\nx\n",
      "docs/v1/a.md"      => "+++\ntitle = \"A1\"\n+++\n## Old Api\n\nx\n",
    }) do |dir|
      headings = records(dir).compact_map(&.["heading"]?.try(&.as_s))
      headings.should contain("New Api")
      headings.should_not contain("Old Api")
      records(dir).find! { |r| r["heading"]? == "New Api" }["version"].should eq("v2")
    end
  end

  it "skips headings without an id and stops sections at the next h2/h3" do
    html = %(<p>a</p><h2>No id</h2><p>b</p><h3 class="x" id='q&amp;r'>Q <a class="anchor" href="#q" aria-hidden="true">🔗</a></h3><p>c</p><H2 ID="up">Up</H2>d)
    sections = Hwaro::Content::Search.heading_sections(html)
    sections.map { |s| s[:id] }.should eq(["q&r", "up"])
    sections[0][:body].should eq("<p>c</p>")
    sections[1][:body].should eq("d")
    Hwaro::Content::Search.heading_sections("<p>none</p>").should be_empty
  end

  it "reads the id after a quoted attribute value containing '>'" do
    html = %(<h2 title="a > b" id="sec">Sec</h2><p>x</p>)
    sections = Hwaro::Content::Search.heading_sections(html)
    sections.map { |s| {s[:id], s[:heading], s[:body]} }.should eq([{"sec", "Sec", "<p>x</p>"}])
  end

  it "keeps a stray apostrophe in an unquoted value from merging sections" do
    html = %(<h2 id="a" title=Bob's>A</h2><p>it's</p><h2 id="b">B</h2><p>y</p>)
    sections = Hwaro::Content::Search.heading_sections(html)
    sections.map { |s| {s[:id], s[:heading], s[:body]} }.should eq([{"a", "A", "<p>it's</p>"}, {"b", "B", "<p>y</p>"}])
  end

  it "ignores headings inside HTML comments" do
    html = %(<!-- <h2 id="ghost">Ghost</h2> --><h2 id="real">Real</h2><p>x</p><!--\n<h3 id="g2">G</h3>\n-->)
    Hwaro::Content::Search.heading_sections(html).map { |s| s[:id] }.should eq(["real"])
  end
end

describe "search facets" do
  it "adds section, lang and taxonomy fields to page and section records" do
    config = SPLIT_CONFIG.sub("split_by_heading = true", "split_by_heading = true\nfacets = [\"section\", \"tags\", \"lang\", \"category\"]") + <<-TOML

      [[taxonomies]]
      name = "tags"

      [[taxonomies]]
      name = "category"
      TOML
    build_site(config, content_files: {
      "docs/_index.md" => "+++\ntitle = \"Docs\"\n+++\n",
      "docs/guide.md"  => "+++\ntitle = \"Guide\"\ntags = [\"a\", \"b\"]\n[taxonomies]\ncategory = [\"howto\"]\n+++\n## H\n\nx\n",
    }) do |dir|
      recs = records(dir).select { |r| r["url"].as_s.starts_with?("/docs/guide/") }
      recs.size.should eq(2)
      recs.each do |r|
        r["section"].should eq("docs")
        r["tags"].as_a.map(&.as_s).should eq(["a", "b"])
        r["category"].as_a.map(&.as_s).should eq(["howto"])
        r["lang"].should eq("en")
      end
      docs = records(dir).find! { |r| r["url"] == "/docs/" }
      docs["category"].as_a.should be_empty
    end
  end

  it "fills an authors facet from the `authors` front-matter key" do
    config = SPLIT_CONFIG.sub("split_by_heading = true", "split_by_heading = false\nfacets = [\"authors\"]") + <<-TOML

      [[taxonomies]]
      name = "authors"
      TOML
    build_site(config, content_files: {
      "docs/a.md" => "+++\ntitle = \"A\"\nauthors = [\"Ann\", \"Bob\"]\n+++\nx\n",
      "docs/b.md" => "+++\ntitle = \"B\"\n+++\ny\n",
    }) do |dir|
      records(dir).find! { |r| r["url"] == "/docs/a/" }["authors"].as_a.map(&.as_s).should eq(["Ann", "Bob"])
      records(dir).find! { |r| r["url"] == "/docs/b/" }["authors"].as_a.should be_empty
    end
  end

  it "leaves the index byte-identical with every new flag off" do
    off = ""
    build_site(SPLIT_CONFIG.sub("split_by_heading = true", ""), content_files: {"guide.md" => SPLIT_PAGE}) do |dir|
      off = File.read(File.join(dir, "public/search.json"))
    end
    explicit = SPLIT_CONFIG.sub("split_by_heading = true", "split_by_heading = false\nfacets = []\nui = false")
    build_site(explicit, content_files: {"guide.md" => SPLIT_PAGE}) do |dir|
      File.read(File.join(dir, "public/search.json")).should eq(off)
      Dir.exists?(File.join(dir, "public/assets/hwaro-search")).should be_false
    end
  end
end
