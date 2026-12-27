require "../../../../../support/build_helper"

describe "Render global vars: bundle asset URLs" do
  # Regression: `get_url(path=asset)` with a `page.assets` entry pointed at
  # the content path, which a slug moves the page (and the copied asset)
  # away from — and which is never published without [content.files].
  it "resolves get_url(path=asset) to the copy next to a slugged page" do
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n",
      content_files: {
        "posts/my-post/index.md" => "+++\ntitle = \"P\"\nslug = \"renamed\"\n+++\nBody",
        "posts/my-post/i.png"    => "png",
      },
      template_files: {
        "page.html" => "{% for a in page.assets %}[{{ get_url(path=a) }}]{% endfor %}[{{ get_url(path='/about/') }}]",
      },
    ) do
      File.exists?("public/posts/renamed/i.png").should be_true
      html = File.read("public/posts/renamed/index.html")
      html.should contain("[http://localhost/posts/renamed/i.png]")
      html.should contain("[http://localhost/about/]")
    end
  end

  it "resolves resize_image(path=asset) to the copy next to a slugged page" do
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n",
      content_files: {
        "posts/my-post/index.md" => "+++\ntitle = \"P\"\nslug = \"renamed\"\n+++\nBody",
        "posts/my-post/i.png"    => "png",
      },
      template_files: {
        "page.html" => "{% for a in page.assets %}[{{ resize_image(path=a, width=64).url }}]{% endfor %}",
      },
    ) do
      File.read("public/posts/renamed/index.html").should eq("[http://localhost/posts/renamed/i.png]")
    end
  end
end

# `@/` links already reached a decomposed (NFD) file name from a precomposed
# path; get_page/get_section missed it, so the same site resolved one and not
# the other.
describe "Render global vars: Unicode-normalized lookups" do
  it "finds a decomposed page and section from a precomposed path, and back" do
    nfd = "café".unicode_normalize(:nfd)
    nfc = "café".unicode_normalize(:nfc)
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n",
      content_files: {
        "index.md"         => "+++\ntitle = \"Home\"\ntemplate = \"probe\"\n+++\n",
        "#{nfd}/_index.md" => "+++\ntitle = \"Sec\"\n+++\n",
        "#{nfd}/#{nfd}.md" => "+++\ntitle = \"Dec\"\n+++\n",
        "posts/#{nfc}.md"  => "+++\ntitle = \"Pre\"\n+++\n",
      },
      template_files: {
        "probe.html" => "[{{ get_page(path='#{nfc}/#{nfc}.md').title }}][{{ get_section(path='#{nfc}').title }}][{{ get_page(path='posts/#{nfd}.md').title }}]",
      },
    ) do
      File.read("public/index.html").should eq("[Dec][Sec][Pre]")
    end
  end
end

describe "Render global vars: section translation_key" do
  it "exposes a section's translation_key in get_section() and site.sections" do
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n",
      content_files: {
        "index.md"        => "+++\ntitle = \"Home\"\ntemplate = \"probe\"\n+++\n",
        "posts/_index.md" => "+++\ntitle = \"Posts\"\ntranslation_key = \"blog\"\n+++\n",
        "docs/_index.md"  => "+++\ntitle = \"Docs\"\n+++\n",
      },
      template_files: {
        "probe.html" => "[{{ get_section(path='posts').translation_key }}]{% for s in site.sections | sort(attribute='path') %}[{{ s.name }}={{ s.translation_key is defined }}]{% endfor %}",
      },
    ) do
      File.read("public/index.html").should eq("[blog][docs=false][posts=true]")
    end
  end
end

class Hwaro::Core::Build::Builder
  def test_cached_page_count : Int32
    @page_crinja_value_cache.size
  end

  def test_render_index_size : Int32
    @render_global_vars.not_nil!["__pages_by_path__"].size
  end
end

describe "Render global vars: page collections" do
  it "keeps tagged pages out of a lookup-only cache until a template reads the taxonomy" do
    build_site(
      %(title = "Blog"),
      content_files: (1..12).to_h { |i| {"p#{i}.md", "+++\ntitle = \"Post #{i}\"\ntags = [\"news\"]\n+++\nBody"} },
      template_files: {
        "page.html" => %({{ get_page(path="p1.md").title }}|{{ page.tags | join }}|{% include "nav.html" %}),
        "nav.html"  => %({{ page.permalink }}),
      },
      cache: true, parallel: true,
    ) do |_, builder|
      File.read("public/p4/index.html").should contain("Post 1|news|")
      builder.test_cached_page_count.should eq(1)

      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
      File.write("content/p4.md", "+++\ntitle = \"Edited\"\ntags = [\"news\"]\n+++\nChanged")
      builder.run_incremental(["content/p4.md"], options).should be_true
      builder.test_cached_page_count.should eq(1)

      File.write("templates/nav.html", %({% for p in site.taxonomies.tags.items[0].pages %}[{{ p.title }}]{% endfor %}))
      builder.run_rerender(options).should be_true
      File.read("public/p3/index.html").should contain("[Edited]")
      File.write("templates/nav.html", %({{ get_taxonomy(kind="tags").items[0].pages | length }}))
      builder.run_rerender(options).should be_true
      File.read("public/p3/index.html").should eq("Post 1|news|12")
    end
  end

  it "renders neighbors and permalinks without retaining a site-wide list" do
    build_site(
      %(base_url = "https://example.org/docs/"),
      content_files: {
        "a.md" => "+++\ntitle = \"First\"\ndate = 2024-01-01\n+++\n",
        "b.md" => "+++\ntitle = \"Second\"\ndate = 2024-01-02\n+++\n",
        "c.md" => "+++\ntitle = \"Third\"\ndate = 2024-01-03\n+++\n",
      },
      template_files: {
        "page.html" => %({{ page.permalink }}|{% include "nav.html" %}),
        "nav.html"  => <<-HTML
          {% if page.lower %}{{ page.lower.title }}:{{ page.lower.url }}{% endif %}|{{ page.title }}|{% if page.higher %}{{ page.higher.title }}{% endif %}
          HTML
      },
      cache: true, parallel: true,
    ) do |_, builder|
      File.read("public/c/index.html").should eq("https://example.org/docs/c/||Third|Second")
      File.read("public/b/index.html").should eq("https://example.org/docs/b/|Third:/c/|Second|First")
      File.read("public/a/index.html").should eq("https://example.org/docs/a/|Second:/b/|First|")
      builder.test_cached_page_count.should eq(0)

      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
      File.write("content/b.md", "+++\ntitle = \"Edited\"\ndate = 2024-01-04\n+++\n")
      builder.run_incremental(["content/b.md"], options).should be_true
      File.read("public/c/index.html").should eq("https://example.org/docs/c/|Edited:/b/|Third|First")
      File.read("public/a/index.html").should eq("https://example.org/docs/a/|Third:/c/|First|")
      builder.test_cached_page_count.should eq(0)

      # A template-only edit can turn a pair of links into a whole-page
      # reader. The neighbor is still a listing value, without its own links.
      File.write("templates/nav.html", %({% if page.lower %}{{ page.lower | tojson }}{% endif %}))
      builder.run_rerender(options).should be_true
      neighbor = JSON.parse(File.read("public/c/index.html").split('|', 2).last)
      neighbor["path"].as_s.should eq("b.md")
      neighbor["title"].as_s.should eq("Edited")
      neighbor["date"].as_s.should eq("2024-01-04")
      neighbor.as_h.has_key?("lower").should be_false
      neighbor.as_h.has_key?("permalink").should be_false
      builder.test_cached_page_count.should eq(0)
    end
  end

  it "keeps flat bindings and an unprojected self lookup alongside local navigation" do
    build_site(
      %(base_url = "https://example.org"),
      content_files: {
        "a.md" => "+++\ntitle = \"A\"\ndate = 2024-07-20\ntags = [\"one\"]\n[extra]\nicon = \"star\"\n+++\n",
        "b.md" => "+++\ntitle = \"B\"\ndate = 2024-07-21\n+++\n",
      },
      template_files: {"page.html" => <<-HTML
        {{ page.permalink }}|{{ page_date }}|{{ page_tags | join(",") }}|{{ page.lower.title }}|{{ get_page(path=page.path) | tojson }}
        HTML
      },
      cache: true, parallel: true,
    ) do |_, builder|
      fields = File.read("public/a/index.html").split('|', 5)
      fields[0, 4].should eq(["https://example.org/a/", "2024-07-20", "one", "B"])
      listing = JSON.parse(fields.last)
      listing["extra"]["icon"].as_s.should eq("star")
      listing["tags"][0].as_s.should eq("one")
      listing.as_h.has_key?("permalink").should be_false
      listing.as_h.has_key?("lower").should be_false
      builder.test_cached_page_count.should eq(0)
    end
  end

  it "keeps navigation local to the current render even when get_page shares its target" do
    build_site(
      %(base_url = "https://example.org"),
      content_files: {
        "a.md" => "+++\ntitle = \"First\"\ndate = 2024-01-01\n+++\n",
        "b.md" => "+++\ntitle = \"Second\"\ndate = 2024-01-02\n[extra]\nicon = \"star\"\n+++\n",
        "c.md" => "+++\ntitle = \"Third\"\ndate = 2024-01-03\n+++\n",
      },
      template_files: {"page.html" => <<-HTML
        {% set target = get_page(path="b.md") %}{{ site.pages | length }}|{{ target.permalink is defined }}|{{ target.higher is defined }}|{{ page.permalink }}|{% if page.lower %}{{ page.lower.extra.icon }}{{ page.lower.permalink is defined }}{% endif %}|{% if page.higher %}{{ page.higher['title'] }}{% endif %}
        HTML
      },
      cache: true, parallel: true,
    ) do |_, builder|
      File.read("public/b/index.html").should eq("3|false|false|https://example.org/b/|false|First")
      File.read("public/a/index.html").should eq("3|false|false|https://example.org/a/|starfalse|")
      builder.test_cached_page_count.should eq(1)
    end
  end

  it "does not retain per-page dictionaries for local layouts, including after an edit" do
    build_site(
      %(title = "Blog"),
      content_files: (1..20).to_h { |i| {"p#{i}.md", "+++\ntitle = \"Post #{i}\"\n+++\nBody"} },
      template_files: {"page.html" => "{{ site.title }} {{ page.title }} {{ content | safe }}"},
      parallel: true, cache: true,
    ) do |_, builder|
      File.read("public/p3/index.html").should contain("Blog Post 3")
      builder.test_cached_page_count.should eq(0)

      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
      File.write("content/p3.md", "+++\ntitle = \"Edited\"\n+++\nChanged")
      builder.run_incremental(["content/p3.md"], options).should be_true
      File.read("public/p3/index.html").should contain("Blog Edited")
      builder.test_cached_page_count.should eq(0)

      # The public accessor has no restrictions on its consumer.
      globals = builder.render_global_vars_or_build(builder.site.not_nil!)
      globals["__all_pages__"].raw.as(Array).size.should eq(20)
      globals["__pages_by_path__"].raw.as(Hash)["p3.md"]["title"].to_s.should eq("Edited")
    end
  end

  it "restores full page variables when an included template gains a reader" do
    build_site(
      %(title = "Blog"),
      content_files: {
        "a.md" => "+++\ntitle = \"First\"\ndate = 2024-01-01\n+++\n",
        "b.md" => "+++\ntitle = \"Second\"\ndate = 2024-01-02\n+++\n",
      },
      template_files: {
        "page.html" => %({% include "info.html" %}),
        "info.html" => "{{ page.title }}",
      },
    ) do |_, builder|
      File.read("public/a/index.html").should eq("First")
      File.write("templates/info.html", <<-HTML)
        {% set s = site %}{{ s.pages | length }}|{{ get_page(path="a.md").title }}|{% if page.lower %}{{ page.lower.title }}{% endif %}{% if page.higher %}{{ page.higher.title }}{% endif %}
        HTML
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", serve_mode: true)
      builder.run_rerender(options).should be_true
      File.read("public/a/index.html").should eq("2|First|Second")
      File.read("public/b/index.html").should eq("2|First|First")
      builder.test_render_index_size.should be > 0
    end
  end

  it "keeps section and site lists without rebuilding the unused path index" do
    build_site(
      %(title = "Blog"),
      content_files: {
        "news/_index.md" => "+++\ntitle = \"News\"\n+++\n",
        "news/a.md"      => "+++\ntitle = \"First\"\n+++\n",
        "news/b.md"      => "+++\ntitle = \"Second\"\n+++\n",
      },
      template_files: {
        "page.html"    => "{{ section.title }} {{ page.title }}",
        "section.html" => "{{ site.pages | length }} {{ site.sections[0].pages | length }} {{ section.pages_count }}",
      },
    ) do |_, builder|
      File.read("public/news/index.html").should eq("2 2 2")
      builder.test_render_index_size.should eq(0)

      File.write("templates/section.html", "{{ section.title }}")
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", serve_mode: true)
      builder.run_rerender(options).should be_true
      File.read("public/news/index.html").should eq("News")
      File.read("public/news/b/index.html").should eq("News Second")
      builder.test_cached_page_count.should eq(0)

      # A paginator is also a page-list reader on its own.
      File.write("templates/section.html", "{{ paginator.pages | length }}")
      builder.run_rerender(options).should be_true
      File.read("public/news/index.html").should eq("2")
    end
  end
end

class Hwaro::Core::Build::Builder
  def test_shares_listing_value(path : String) : Bool
    site = @site.not_nil!
    page = site.pages.find! { |p| p.path == path }
    vars = build_template_variables(page, site, "", "", "", global_vars: @render_global_vars,
      features: @template_var_features["page"]?)
    vars["page"].raw.as(Hash).same?(@page_crinja_value_cache[path].raw.as(Hash))
  end
end

describe "Render global vars: shared page lookups" do
  it "reuses the list value for simple fields but keeps the full page object for aliases" do
    build_site(
      %(title = "T"),
      content_files: {"a.md" => "+++\ntitle = \"One\"\n+++\n"},
      template_files: {"page.html" => %({{ page.title }}|{{ get_page(path="a.md").title }})},
    ) do |_, builder|
      File.read("public/a/index.html").should eq("One|One")
      builder.test_shares_listing_value("a.md").should be_true

      File.write("templates/page.html", %({% set p = page %}{{ p.permalink }}|{{ get_page(path="a.md").title }}))
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", serve_mode: true)
      builder.run_rerender(options).should be_true
      builder.test_shares_listing_value("a.md").should be_false
      File.read("public/a/index.html").should contain("/a/|One")
    end
  end

  it "keeps explicit map reads and identity tests intact" do
    build_site(
      %(title = "T"),
      content_files: {"a.md" => "A", "b.md" => "B"},
      template_files: {"page.html" => <<-HTML
        {% set a = get_page(path="a.md") %}{% set b = get_page(path="b.md") %}
        {{ __pages_by_path__ is mapping }}|{{ __pages_by_path__["/b"].path }}|{{ a.tags is sameas(b.tags) }}|{{ a.taxonomies is sameas(b.taxonomies) }}
        HTML
      },
    ) do
      File.read("public/a/index.html").strip.should eq("true|b.md|false|false")
    end
  end
end

class Hwaro::Core::Build::Builder
  def test_page_routes
    @page_index.not_nil!
  end
end

describe "Render global vars: literal page targets" do
  it "retains just the named pages across edits and restores lists for wider readers" do
    build_site(
      %(title = "T"),
      content_files: (1..18).to_h { |i| {"p#{i}.md", "+++\ntitle = \"Post #{i}\"\n+++\n"} },
      template_files: {
        "page.html" => %({% include "nav.html" %}{{ page.title }}),
        "nav.html"  => <<-HTML
          {% set home = get_page(path="p1.md") %}{{ site.pages | length }}|{{ home.title }}|{{ get_page('/p2').title }}|{{ get_page("missing.md").title }}|
          HTML
      },
      cache: true, parallel: true,
    ) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
      File.read("public/p3/index.html").should eq("18|Post 1|Post 2||Post 3")
      builder.test_cached_page_count.should eq(2)

      File.write("content/p1.md", "+++\ntitle = \"Changed\"\nunlisted = true\n+++\n")
      builder.run_incremental(["content/p1.md"], options).should be_true
      File.read("public/p3/index.html").should eq("17|Changed|Post 2||Post 3")
      builder.test_cached_page_count.should eq(2)

      File.write("templates/nav.html", %({% for p in site.pages %}[{{ p.title }}]{% endfor %}{{ get_page("p1.md").title }}|))
      builder.run_rerender(options).should be_true
      html = File.read("public/p3/index.html")
      html.should contain("[Post 15]")
      html.should_not contain("[Changed]")
      html.should end_with("Changed|Post 3")

      File.write("templates/nav.html", %({{ get_page(path=page.path).title }}|))
      builder.run_rerender(options).should be_true
      File.read("public/p16/index.html").should eq("Post 16|Post 16")
      builder.test_cached_page_count.should eq(0)
    end
  end

  it "resolves computed paths for other pages, including edits, unlisted targets and misses" do
    build_site(
      %(title = "T"),
      content_files: {
        "reader.md" => "+++\ntitle = \"Reader\"\n[extra]\ntarget = \"/other\"\n+++\n",
        "other.md"  => "+++\ntitle = \"Before\"\nunlisted = true\n+++\n",
      },
      template_files: {
        "page.html" => <<-HTML
          {{ site.pages | length }}|{{ get_page(page.path).title }}|{% if page.extra.target %}{{ get_page(path=page.extra.target).title }}{% endif %}
          HTML
      },
      cache: true, parallel: true,
    ) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
      File.read("public/reader/index.html").should eq("1|Reader|Before")
      File.read("public/other/index.html").should eq("1|Before|")
      builder.test_cached_page_count.should eq(0)
      File.write("content/other.md", "+++\ntitle = \"After\"\n+++\n")
      builder.run_incremental(["content/other.md"], options).should be_true
      File.read("public/reader/index.html").should eq("2|Reader|After")
      builder.test_cached_page_count.should eq(0)
      File.write("content/other.md", "+++\ntitle = \"Moved\"\nslug = \"third\"\n+++\n")
      builder.run_incremental(["content/other.md"], options).should be_true
      File.read("public/reader/index.html").should eq("2|Reader|")
      File.read("public/third/index.html").should eq("2|Moved|")
      builder.test_cached_page_count.should eq(0)
    end
  end
end

describe "get_page during incremental renders" do
  it "keeps the routes for a title edit and replaces them when a slug or membership changes" do
    build_site(
      %(title = "Blog"),
      content_files: {
        "target.md" => "+++\ntitle = \"Old\"\nslug = \"old\"\nunlisted = true\n+++\n",
        "reader.md" => "+++\ntitle = \"Reader\"\n+++\n",
      },
      template_files: {"page.html" => <<-HTML
        {{ site.pages | length }}|{{ get_page(path="target.md").title }}|{% if get_page(path="/old") %}old{% endif %}|{% if get_page(path="/new/") %}new{% endif %}
        HTML
      },
      cache: true, parallel: true,
    ) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
      first = builder.test_page_routes
      before = builder.render_global_vars_or_build(builder.site.not_nil!)
      File.read("public/reader/index.html").should eq("1|Old|old|")
      File.write("content/target.md", "+++\ntitle = \"New\"\nslug = \"old\"\nunlisted = true\n+++\n")
      builder.run_incremental(["content/target.md"], options).should be_true
      builder.test_page_routes.should be(first)
      File.read("public/reader/index.html").should eq("1|New|old|")
      before["__pages_by_path__"].raw.as(Hash)["/old"]["title"].to_s.should eq("Old")

      File.write("content/target.md", "+++\ntitle = \"Moved\"\nslug = \"new\"\n+++\n")
      builder.run_incremental(["content/target.md"], options).should be_true
      moved = builder.test_page_routes
      moved.should_not be(first)
      File.read("public/reader/index.html").should eq("2|Moved||new")
      first.resolve("/new").should be_nil
      moved.resolve("/old").should be_nil

      File.write("content/target.md", "+++\ntitle = \"Hidden\"\ndraft = true\n+++\n")
      builder.run_incremental(["content/target.md"], options).should be_true
      builder.test_page_routes.resolve("target.md").should be_nil
      builder.test_page_routes.resolve("/new/").should be_nil
      File.read("public/reader/index.html").should eq("1|||")
    end
  end
end
