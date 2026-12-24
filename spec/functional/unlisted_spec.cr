require "../support/build_helper"

describe "unlisted pages" do
  it "publishes the page for direct links and lookup while omitting it from discovery" do
    config = <<-TOML
      title = "Workshop"
      base_url = "https://example.org"
      [content]
      backlinks = true
      [feeds]
      enabled = true
      [search]
      enabled = true
      [sitemap]
      enabled = true
      [llms]
      enabled = true
      full_enabled = true
      [outputs]
      print_sections = ["posts"]
      [series]
      enabled = true
      [related]
      enabled = true
      [[taxonomies]]
      name = "tags"
      TOML
    pages = {
      "posts/_index.md" => %(+++\ntitle = "Posts"\ngenerate_feeds = true\npaginate_by = 1\n+++),
      "posts/one.md"    => %(+++\ntitle = "Visible"\ntags = ["shared"]\nseries = "Intro"\ndate = 2020-01-01\n+++\nPublic article),
      "posts/two.md"    => %(+++\ntitle = "Handout"\nunlisted = true\ntags = ["shared", "bonus"]\nseries = "Intro"\nauthors = ["guest"]\ndate = 2020-01-02\n+++\n[Public](@/posts/one.md)),
      "lookup.md"       => %(+++\ntitle = "Lookup"\ntemplate = "lookup"\n+++\n[View](@/posts/two.md)),
    }
    templates = {
      "page.html" => <<-HTML,
        {{ page.title }}{% if page.unlisted %} (unlisted){% endif %} {{ content }}
        {{ page.lower.title }} {{ page.higher.title }}
        {% for p in page.related_posts %}{{ p.title }}{% endfor %}
        {% for p in page.series_pages %}{{ p.title }}{% endfor %}
        {% for p in page.backlinks %}{{ p.title }}{% endfor %}
        HTML
      "lookup.html"  => %({% set p = get_page(path="posts/two.md") %}{{ p.title }}:{{ p.unlisted }} {{ content }}),
      "section.html" => <<-HTML,
        {% for p in site.pages %}site={{ p.title }}{% endfor %}
        {% for p in section.pages %}section={{ p.title }}{% endfor %}
        {{ section_list }} {{ site.authors | tojson }}
        HTML
    }
    build_site(config, pages, templates, cache: true) do
      File.read("public/posts/two/index.html").should contain("Handout (unlisted)")
      lookup = File.read("public/lookup/index.html")
      lookup.should contain("Handout:true")
      lookup.should contain(%(href="/posts/two/"))
      listing = File.read("public/posts/index.html")
      listing.should contain("site=Visible")
      listing.should contain("section=Visible")
      listing.should_not contain("guest")
      File.exists?("public/posts/page/2/index.html").should be_false
      File.exists?("public/tags/bonus/index.html").should be_false
      %w[posts/index.html posts/one/index.html posts/print.html rss.xml posts/rss.xml search.json sitemap.xml llms.txt llms-full.txt].each do |path|
        text = File.read("public/#{path}")
        text.should_not contain("Handout")
        # Explicit links in another page's feed body are preserved.
        text.should_not contain("<link>https://example.org/posts/two/</link>")
        text.should_not contain("<loc>https://example.org/posts/two/</loc>")
      end
      routes = Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new).map(&.url)
      routes.should contain("/posts/two/")
      routes.should_not contain("/tags/bonus/")
    end
  end

  it "respects explicit false, cascade and schema defaults across languages" do
    config = <<-TOML
      title = "Guide"
      base_url = "https://example.org"
      default_language = "en"
      [languages.en]
      [languages.ko]
      [[content.schema]]
      sections = ["notes"]
      [content.schema.fields.unlisted]
      type = "bool"
      default = true
      TOML
    pages = {
      "_index.md"         => "+++\ntitle = \"Home\"\n+++",
      "notes/note.md"     => "---\ntitle: Hidden\n---",
      "blog/_index.ko.md" => "+++\ntitle = \"Blog\"\n[cascade]\nunlisted = true\n+++",
      "blog/one.ko.md"    => "---\ntitle: Korean\n---",
      "blog/one.md"       => "---\ntitle: English\n---",
      "blog/two.ko.md"    => %({"title":"Listed","unlisted":false}\nBody),
    }
    templates = {"section.html" => "{% for p in site.pages %}{{ p.title }} {% endfor %}", "page.html" => "{{ hreflang_tags }}{{ page.title }}"}
    build_site(config, pages, templates) do
      listing = File.read("public/index.html")
      listing.should contain("English")
      listing.should contain("Listed")
      listing.should_not contain("Hidden")
      listing.should_not contain("Korean")
      File.read("public/blog/one/index.html").should_not contain("/ko/blog/one/")
      File.read("public/ko/blog/one/index.html").should contain("Korean")
      review = Hwaro::Services::TranslationReview.new
      issues = Hwaro::Services::Doctor.new.run(translation_review: review)
      review.by_language.values.flatten.should be_empty
      missing = issues.select(&.id.==("translation-missing")).map(&.file)
      missing.should contain(File.join("content", "blog", "one.md"))
      missing.should_not contain(File.join("content", "notes", "note.md"))
    end
  end

  it "uses cascades from unpublished sections for translation and term checks" do
    config = <<-TOML
      title = "Workshop"
      base_url = "https://example.org"
      default_language = "en"
      [languages.en]
      [languages.ko]
      [[taxonomies]]
      name = "tags"
      TOML
    pages = {
      "notes/_index.md"      => %(+++\ntitle = "Notes"\ndraft = true\n[cascade]\nunlisted = true\n+++),
      "notes/a.md"           => %(+++\ntitle = "Handout"\ntags = ["bonus"]\n+++),
      "notes/b.md"           => %(+++\ntitle = "Listed"\nunlisted = false\n+++),
      "tags/bonus/_index.md" => %(+++\ntitle = "Bonus"\n+++),
    }
    templates = {"page.html" => "{{ page.unlisted }}", "section.html" => "{{ section.title }}"}
    build_site(config, pages, templates) do
      File.read("public/notes/a/index.html").should eq("true")
      File.read("public/tags/bonus/index.html").should eq("Bonus")
      issues = Hwaro::Services::Doctor.new.run
      missing = issues.select(&.id.==("translation-missing")).map(&.file)
      missing.should_not contain(File.join("content", "notes", "a.md"))
      missing.should_not contain(File.join("content", "notes", "_index.md"))
      missing.should contain(File.join("content", "notes", "b.md"))
      missing.should contain(File.join("content", "tags", "bonus", "_index.md"))
      issues.map(&.id).should contain("taxonomy-term-file-unmatched")
    end
  end

  it "refreshes cached and live listings when a page changes visibility" do
    config = BASIC_CONFIG + "\n[search]\nenabled = true\n[feeds]\nenabled = true\n"
    visible = %(+++\ntitle = "Handout"\ndate = 2020-01-01\n+++\nDetails)
    hidden = visible.sub("date =", "unlisted = true\ndate =")
    pages = {"_index.md" => "+++\ntitle = \"Home\"\n+++", "first.md" => "---\ntitle: First\n---", "two.md" => visible}
    templates = {"section.html" => "{% for p in section.pages %}{{ p.title }}{% endfor %}", "page.html" => "{{ page.title }} {{ page.lower.title }} {{ page.higher.title }}"}
    build_site(config, pages, templates, cache: true) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(cache: true, parallel: false)
      [false, true].each do |live|
        options.serve_mode = live
        options.preserve_output = live
        builder.run(options) if live
        [hidden, visible].each do |body|
          File.write("content/two.md", body)
          if live
            builder.run_incremental(["content/two.md"], options).should be_true
          else
            builder.run(options).should be_true
          end
          File.read("public/two/index.html").should contain("Handout")
          %w[index.html first/index.html search.json rss.xml].each do |path|
            File.read("public/#{path}").includes?("Handout").should eq(body == visible), path
          end
        end
      end
    end
  end
end
