require "../../../spec_helper"

# =============================================================================
# Front matter parsing tests
#
# These tests verify that the Markdown processor correctly parses front matter
# in both TOML (+++) and YAML (---) formats, including edge cases that could
# cause site breakage if mishandled (extra fields, missing fields, malformed
# input, special characters, etc.).
# =============================================================================

describe Hwaro::Content::Processors::Markdown do
  processor = Hwaro::Content::Processors::Markdown.new

  describe "buffered sources" do
    it "keeps the same fields and owns the body across buffer reuse" do
      headers = [
        "+++\ntitle = \"일기\"\ntags = [\"one\"]\n+++\n\n",
        "---\r\ntitle: Hello\r\n---\r\n",
        "---\n# empty\n---\n", "---\nordinary prose\n---\n",
        "+++\ntitle = \"Whitespace\"\n+++\n" + "\n" * 300,
        "\uFEFF+++\ntitle = \"BOM\"\n+++\n",
        "{\"title\":\"JSON\"}\n", "",
      ]
      headers.each do |header|
        source = header + "x" * Math.max(0, 255 - header.bytesize) + "한글 😸 body\n"
        bytes = source.to_slice.dup
        parsed = processor.parse(bytes, "post.md", nil, nil)
        bytes.fill(0_u8)
        parsed.should eq(processor.parse(source, "post.md"))
      end
    end

    it "leaves a partial closing fence and its following whitespace to the full parser" do
      (248..259).each do |offset|
        start = "+++\ntitle = \"Title\"\n#"
        source = start + "x" * (offset - start.bytesize - 1) + "\n+++  \r\n\n  Body\n"
        processor.parse(source.to_slice, "post.md", nil, nil).should eq(processor.parse(source, "post.md"))
      end
    end

    it "reports the original location for malformed fenced headers" do
      ["+++\n\nname = [\n+++\n", "---\ntitle: [\n---\n"].each do |header|
        source = header + "body " * 100
        error = expect_raises(Hwaro::HwaroError) { processor.parse(source, "post.md") }
        actual = expect_raises(Hwaro::HwaroError) { processor.parse(source.to_slice, "post.md", nil, nil) }
        actual.message.should eq(error.message)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # TOML front matter
  # ---------------------------------------------------------------------------
  describe "TOML front matter parsing" do
    it "parses basic TOML fields" do
      raw = <<-MD
        +++
        title = "My Post"
        draft = false
        +++
        Content here
        MD

      result = processor.parse(raw)
      result[:title].should eq("My Post")
      result[:draft].should be_false
      result[:content].should contain("Content here")
    end

    it "parses description and image" do
      raw = <<-MD
        +++
        title = "Post"
        description = "A brief summary"
        image = "/images/hero.jpg"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:description].should eq("A brief summary")
      result[:image].should eq("/images/hero.jpg")
    end

    it "parses tags array" do
      raw = <<-MD
        +++
        title = "Post"
        tags = ["crystal", "programming", "web"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["crystal", "programming", "web"])
    end

    it "strips whitespace from tags and taxonomy terms" do
      # `"  spaced-tag  "` slugified clean but leaked verbatim into the term
      # page <h1>/<title> and RSS <title>/<category>, and a padded duplicate
      # of an existing term split into a second `-2` term page.
      raw = <<-MD
        +++
        title = "Post"
        tags = ["  spaced-tag  ", "clean"]

        [taxonomies]
        series = ["  My Series "]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["spaced-tag", "clean"])
      result[:taxonomies]["series"].should eq(["My Series"])
    end

    it "drops blank tags and taxonomy terms" do
      # A term that strips to "" never gets a written `/tags/<slug>/` page —
      # the generator skips it — but it stayed on `page.tags`, so the stock
      # scaffold's tag list rendered `<a class="tag" href="/tags/term-/"></a>`:
      # an empty anchor pointing at a 404. (`term-` is `safe_slugify("")`.)
      raw = <<-MD
        +++
        title = "Post"
        tags = ["", "   ", "keep"]
        authors = ["  ", "ada"]
        aliases = ["", "/legacy/"]

        [taxonomies]
        series = ["\t", "My Series"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["keep"])
      result[:authors].should eq(["ada"])
      result[:taxonomies]["series"].should eq(["My Series"])
      # A blank alias normalizes to "/", which then lost a bogus collision
      # warning against the homepage instead of quietly doing nothing.
      result[:aliases].should eq(["/legacy/"])
    end

    it "lists a repeated taxonomy term once" do
      # The term generator de-duplicated, get_taxonomy did not: `["a", "a"]`
      # counted 2 and listed the page twice under the term.
      raw = <<-MD
        +++
        title = "Post"
        tags = ["a", "a ", "b"]
        categories = ["x", "x"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["a", "b"])
      result[:taxonomies]["categories"].should eq(["x"])
    end

    it "parses aliases array" do
      raw = <<-MD
        +++
        title = "Post"
        aliases = ["/old-url/", "/legacy/page/"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:aliases].should eq(["/old-url/", "/legacy/page/"])
    end

    it "parses date field" do
      raw = <<-MD
        +++
        title = "Post"
        date = "2024-06-15"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
    end

    # An unparseable date made the page silently undated — sorted last and
    # absent from date-based listings — while only `tool validate` noticed.
    it "warns about an unparseable date when a file path is given" do
      toml = "+++\ntitle = \"Post\"\ndate = \"Sept 1, 2026\"\nupdated = \"2026-13-45\"\n+++\nBody"
      yaml = "---\ntitle: Post\ndate: not-a-date\n---\nBody"

      log = with_captured_log do
        processor.parse(toml, "posts/a.md")[:date].should be_nil
        processor.parse(yaml, "posts/b.md")[:date].should be_nil
      end
      log.should contain("posts/a.md: `date` \"Sept 1, 2026\" is not a recognised date")
      log.should contain("posts/a.md: `updated` \"2026-13-45\" is not a recognised date")
      log.should contain("posts/b.md: `date` \"not-a-date\" is not a recognised date")

      # Library use (no path) keeps the quiet nil; an empty string is "unset".
      log = with_captured_log do
        processor.parse(toml)[:date].should be_nil
        processor.parse("+++\ntitle = \"P\"\ndate = \"\"\n+++\nx", "posts/c.md")
      end
      log.should_not contain("not a recognised date")
    end

    it "parses updated field" do
      raw = <<-MD
        +++
        title = "Post"
        date = "2024-01-01"
        updated = "2024-06-15"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:updated].should_not be_nil
    end

    it "parses toc field" do
      raw = <<-MD
        +++
        title = "Doc"
        toc = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:toc].should be_true
    end

    it "parses render = false" do
      raw = <<-MD
        +++
        title = "Hidden"
        render = false
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:render].should be_false
    end

    it "parses in_sitemap = false" do
      raw = <<-MD
        +++
        title = "NoSitemap"
        in_sitemap = false
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:in_sitemap].should be_false
    end

    it "parses slug field" do
      raw = <<-MD
        +++
        title = "Original Title"
        slug = "custom-slug"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:slug].should eq("custom-slug")
    end

    it "parses path field (custom path)" do
      raw = <<-MD
        +++
        title = "Post"
        path = "/archive/2024/my-post/"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:custom_path].should eq("/archive/2024/my-post/")
    end

    it "parses template field" do
      raw = <<-MD
        +++
        title = "Special"
        template = "landing"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:template].should eq("landing")
    end

    it "parses redirect_to field" do
      raw = <<-MD
        +++
        title = "Redirect"
        redirect_to = "/new-location/"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:redirect_to].should eq("/new-location/")
    end

    it "parses weight field" do
      raw = <<-MD
        +++
        title = "Weighted"
        weight = 42
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:weight].should eq(42)
    end

    it "parses authors array" do
      raw = <<-MD
        +++
        title = "Post"
        authors = ["alice", "bob"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:authors].should eq(["alice", "bob"])
    end

    it "parses in_search_index = false" do
      raw = <<-MD
        +++
        title = "NoSearch"
        in_search_index = false
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:in_search_index].should be_false
    end

    it "parses insert_anchor_links = true" do
      raw = <<-MD
        +++
        title = "Anchored"
        insert_anchor_links = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:insert_anchor_links].should be_true
    end

    it "parses transparent = true (section property)" do
      raw = <<-MD
        +++
        title = "2024"
        transparent = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:transparent].should be_true
    end

    it "parses generate_feeds = true" do
      raw = <<-MD
        +++
        title = "Blog"
        generate_feeds = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:generate_feeds].should be_true
    end

    it "parses paginate and pagination_enabled" do
      raw = <<-MD
        +++
        title = "Section"
        paginate = 10
        pagination_enabled = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:paginate].should eq(10)
      result[:pagination_enabled].should be_true
    end

    it "parses sort_by and reverse" do
      raw = <<-MD
        +++
        title = "Section"
        sort_by = "weight"
        reverse = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:sort_by].should eq("weight")
      result[:reverse].should be_true
    end

    it "parses page_template field" do
      raw = <<-MD
        +++
        title = "Section"
        page_template = "blog_post"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:page_template].should eq("blog_post")
    end

    it "parses paginate_path field" do
      raw = <<-MD
        +++
        title = "Section"
        paginate_path = "p"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:paginate_path].should eq("p")
    end

    it "extracts extra fields from [extra] table" do
      raw = <<-MD
        +++
        title = "Post"

        [extra]
        custom_field = "hello"
        custom_bool = true
        custom_int = 99
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:extra].has_key?("extra").should be_false
      result[:extra]["custom_field"].should eq("hello")
      result[:extra]["custom_bool"].should be_true
      result[:extra]["custom_int"].should eq(99_i64)
    end

    it "extracts top-level extra fields not in known keys" do
      raw = <<-MD
        +++
        title = "Post"
        my_custom_key = "custom_value"
        another_key = true
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:extra].has_key?("my_custom_key").should be_true
      result[:extra].has_key?("another_key").should be_true
    end

    it "extracts taxonomies from front matter" do
      raw = <<-MD
        +++
        title = "Post"
        tags = ["crystal", "web"]
        categories = ["tech", "programming"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:taxonomies].has_key?("tags").should be_true
      result[:taxonomies]["tags"].should eq(["crystal", "web"])
      result[:taxonomies].has_key?("categories").should be_true
      result[:taxonomies]["categories"].should eq(["tech", "programming"])
    end

    it "returns front_matter_keys" do
      raw = <<-MD
        +++
        title = "Post"
        draft = false
        tags = ["a"]
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:front_matter_keys].should contain("title")
      result[:front_matter_keys].should contain("draft")
      result[:front_matter_keys].should contain("tags")
    end
  end

  # ---------------------------------------------------------------------------
  # YAML front matter
  # ---------------------------------------------------------------------------
  describe "YAML front matter parsing" do
    it "parses basic YAML fields" do
      raw = <<-MD
        ---
        title: My Post
        draft: false
        ---
        Content here
        MD

      result = processor.parse(raw)
      result[:title].should eq("My Post")
      result[:draft].should be_false
      result[:content].should contain("Content here")
    end

    it "parses description and image" do
      raw = <<-MD
        ---
        title: Post
        description: A brief summary
        image: /images/hero.jpg
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:description].should eq("A brief summary")
      result[:image].should eq("/images/hero.jpg")
    end

    it "parses tags array" do
      raw = <<-MD
        ---
        title: Post
        tags:
          - crystal
          - programming
          - web
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["crystal", "programming", "web"])
    end

    it "parses inline tags array" do
      raw = <<-MD
        ---
        title: Post
        tags: [crystal, web]
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["crystal", "web"])
    end

    it "parses aliases array" do
      raw = <<-MD
        ---
        title: Post
        aliases:
          - /old-url/
          - /legacy/page/
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:aliases].should eq(["/old-url/", "/legacy/page/"])
    end

    it "parses date field" do
      raw = <<-MD
        ---
        title: Post
        date: "2024-06-15"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
    end

    it "parses UNQUOTED date/updated/expires (YAML native timestamps)" do
      # Unquoted YAML dates resolve to native Time nodes; the old `.as_s?` read
      # returned nil and silently dropped them, breaking sort/feeds/sitemap.
      raw = <<-MD
        ---
        title: Post
        date: 2024-03-15
        updated: 2024-04-01
        expires: 2025-01-01
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:updated].should_not be_nil
      result[:expires].should_not be_nil
      result[:date].not_nil!.year.should eq(2024)
      result[:date].not_nil!.month.should eq(3)
    end

    it "parses toc field" do
      raw = <<-MD
        ---
        title: Doc
        toc: true
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:toc].should be_true
    end

    it "parses render: false" do
      raw = <<-MD
        ---
        title: Hidden
        render: false
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:render].should be_false
    end

    it "parses slug field" do
      raw = <<-MD
        ---
        title: Original
        slug: custom-slug
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:slug].should eq("custom-slug")
    end

    it "parses redirect_to field" do
      raw = <<-MD
        ---
        title: Redirect
        redirect_to: /new-location/
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:redirect_to].should eq("/new-location/")
    end

    it "parses weight field" do
      raw = <<-MD
        ---
        title: Weighted
        weight: 42
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:weight].should eq(42)
    end

    it "parses authors array" do
      raw = <<-MD
        ---
        title: Post
        authors:
          - alice
          - bob
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:authors].should eq(["alice", "bob"])
    end

    it "parses transparent and generate_feeds" do
      raw = <<-MD
        ---
        title: Section
        transparent: true
        generate_feeds: true
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:transparent].should be_true
      result[:generate_feeds].should be_true
    end

    it "parses paginate and pagination_enabled" do
      raw = <<-MD
        ---
        title: Section
        paginate: 5
        pagination_enabled: true
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:paginate].should eq(5)
      result[:pagination_enabled].should be_true
    end

    it "parses sort_by and reverse" do
      raw = <<-MD
        ---
        title: Section
        sort_by: title
        reverse: true
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:sort_by].should eq("title")
      result[:reverse].should be_true
    end

    it "extracts YAML extra fields not in known keys" do
      raw = <<-MD
        ---
        title: Post
        my_custom_key: custom_value
        another_key: true
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:extra].has_key?("my_custom_key").should be_true
      result[:extra].has_key?("another_key").should be_true
    end

    it "extracts taxonomies from YAML front matter" do
      raw = <<-MD
        ---
        title: Post
        tags:
          - crystal
          - web
        categories:
          - tech
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:taxonomies].has_key?("tags").should be_true
      result[:taxonomies]["tags"].should eq(["crystal", "web"])
      result[:taxonomies].has_key?("categories").should be_true
      result[:taxonomies]["categories"].should eq(["tech"])
    end
  end

  # ---------------------------------------------------------------------------
  # JSON front matter ({...} balanced at file start)
  # ---------------------------------------------------------------------------
  describe "JSON front matter parsing" do
    it "parses basic JSON fields" do
      raw = <<-MD
        {
          "title": "My JSON Post",
          "draft": false
        }

        Content here
        MD

      result = processor.parse(raw)
      result[:title].should eq("My JSON Post")
      result[:draft].should be_false
      result[:content].should contain("Content here")
    end

    it "parses description and image" do
      raw = <<-MD
        {"title": "Post", "description": "A brief summary", "image": "/images/hero.jpg"}

        Body
        MD

      result = processor.parse(raw)
      result[:description].should eq("A brief summary")
      result[:image].should eq("/images/hero.jpg")
    end

    it "parses tags array" do
      raw = <<-MD
        {"title": "Tagged", "tags": ["crystal", "web"]}

        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq(["crystal", "web"])
      result[:taxonomies].has_key?("tags").should be_true
      result[:taxonomies]["tags"].should eq(["crystal", "web"])
    end

    it "parses integer and boolean fields" do
      raw = <<-MD
        {"title": "P", "weight": 5, "toc": true, "draft": true}

        Body
        MD

      result = processor.parse(raw)
      result[:weight].should eq(5)
      result[:toc].should be_true
      result[:draft].should be_true
    end

    it "parses date as ISO string" do
      raw = <<-MD
        {"title": "Dated", "date": "2024-01-15"}

        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:date].not_nil!.year.should eq(2024)
    end

    it "captures unknown keys into extra" do
      raw = <<-MD
        {"title": "P", "custom_field": "hello", "rating": 4}

        Body
        MD

      result = processor.parse(raw)
      result[:extra]["custom_field"].should eq("hello")
      result[:extra]["rating"].should eq(4_i64)
    end

    it "handles nested braces inside string values" do
      raw = <<-MD
        {"title": "Tricky {nested}", "description": "a } b { c"}

        Body
        MD

      result = processor.parse(raw)
      result[:title].should eq("Tricky {nested}")
      result[:description].should eq("a } b { c")
    end

    it "handles escaped quotes inside strings" do
      raw = %({"title": "She said \\"hi\\"", "description": "x"}\n\nBody\n)

      result = processor.parse(raw)
      result[:title].should eq(%(She said "hi"))
    end

    it "leaves content untouched when file does not start with {" do
      # Leading whitespace means the { is not at byte 0, so this is not a JSON
      # frontmatter block — parser should fall through to the no-frontmatter path.
      raw = " {\"not\": \"frontmatter\"}\n\nBody\n"

      result = processor.parse(raw)
      result[:title].should eq("Untitled")
      result[:content].should contain("Body")
    end

    it "extracts non-taxonomy-keyword arrays into taxonomies" do
      raw = <<-MD
        {"title": "P", "tags": ["a"], "categories": ["tech"]}

        Body
        MD

      result = processor.parse(raw)
      result[:taxonomies]["tags"].should eq(["a"])
      result[:taxonomies]["categories"].should eq(["tech"])
    end

    it "raises HwaroError for unbalanced JSON when a file_path is provided" do
      raw = %({"title": "Never closes\n\nbody\n)

      expect_raises(Hwaro::HwaroError, /unbalanced braces/) do
        processor.parse(raw, "content/broken.md")
      end
    end

    it "warns when TOML front matter is opened with +++ but never closed" do
      raw = "+++\ntitle = \"x\"\n\nbody\n"

      result = nil
      log = with_captured_log do
        result = processor.parse(raw, "content/open.md")
      end
      log.should contain("content/open.md")
      log.should contain("never closed")
      result.not_nil![:content].should eq(raw)
    end

    it "does not warn for closed TOML front matter" do
      log = with_captured_log do
        processor.parse("+++\ntitle = \"x\"\n+++\nbody\n", "content/ok.md")
      end
      log.should_not contain("never closed")
    end

    it "silently ignores unbalanced JSON when no file_path is provided (library use)" do
      # Without a file_path the parser has no caller context to raise against,
      # so we keep the historic graceful-nil behaviour and treat the file as
      # having no front matter.
      raw = %({"title": "Never closes\n\nbody\n)

      result = processor.parse(raw)
      result[:title].should eq("Untitled")
    end
  end

  # ---------------------------------------------------------------------------
  # Default values (no front matter or missing fields)
  # ---------------------------------------------------------------------------
  describe "default values" do
    it "uses 'Untitled' when title is missing" do
      raw = <<-MD
        ---
        draft: false
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:title].should eq("Untitled")
    end

    it "defaults draft to false" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:draft].should be_false
    end

    it "defaults render to true" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:render].should be_true
    end

    it "defaults in_sitemap to true" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:in_sitemap].should be_true
    end

    it "defaults toc to false" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:toc].should be_false
    end

    it "defaults weight to 0" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:weight].should eq(0)
    end

    it "defaults in_search_index to true" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:in_search_index].should be_true
    end

    it "defaults insert_anchor_links to nil (site config decides)" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:insert_anchor_links].should be_nil
    end

    it "parses an explicit insert_anchor_links override" do
      raw = <<-MD
        ---
        title: Post
        insert_anchor_links: false
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:insert_anchor_links].should be_false
    end

    it "defaults paginate_path to 'page'" do
      raw = <<-MD
        ---
        title: Section
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:paginate_path].should eq("page")
    end

    it "defaults tags to empty array" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq([] of String)
    end

    it "defaults aliases to empty array" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:aliases].should eq([] of String)
    end

    it "defaults authors to empty array" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:authors].should eq([] of String)
    end

    it "defaults extra to empty hash" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:extra].empty?.should be_true
    end

    it "defaults description to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:description].should be_nil
    end

    it "defaults image to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:image].should be_nil
    end

    it "defaults date to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should be_nil
    end

    it "defaults slug to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:slug].should be_nil
    end

    it "defaults custom_path to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:custom_path].should be_nil
    end

    it "defaults redirect_to to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:redirect_to].should be_nil
    end

    it "defaults transparent to false" do
      raw = <<-MD
        ---
        title: Section
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:transparent].should be_false
    end

    it "defaults generate_feeds to false" do
      raw = <<-MD
        ---
        title: Section
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:generate_feeds].should be_false
    end

    it "defaults paginate to nil" do
      raw = <<-MD
        ---
        title: Section
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:paginate].should be_nil
    end

    it "defaults pagination_enabled to nil" do
      raw = <<-MD
        ---
        title: Section
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:pagination_enabled].should be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # No front matter at all
  # ---------------------------------------------------------------------------
  describe "content without front matter" do
    it "returns default values and treats entire content as body" do
      raw = "# Hello World\n\nJust content, no front matter."

      result = processor.parse(raw)
      result[:title].should eq("Untitled")
      result[:draft].should be_false
      result[:content].should contain("# Hello World")
      result[:content].should contain("Just content, no front matter.")
    end

    it "handles empty string input" do
      result = processor.parse("")
      result[:title].should eq("Untitled")
      result[:content].should eq("")
    end

    it "handles whitespace-only input" do
      result = processor.parse("   \n\n  \n")
      result[:title].should eq("Untitled")
    end
  end

  # ---------------------------------------------------------------------------
  # Malformed front matter recovery
  # ---------------------------------------------------------------------------
  describe "malformed front matter" do
    it "raises HWARO_E_CONTENT for invalid TOML when a file path is given" do
      raw = <<-MD
        +++
        title = "Valid"
        invalid_syntax :::
        +++
        Body content
        MD

      err = expect_raises(Hwaro::HwaroError) do
        processor.parse(raw, "test.md")
      end
      err.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
      err.exit_code.should eq(5)
      (err.message || "").should contain("test.md")
    end

    # Regression: the position was counted from the block, one line above
    # where the bad line sits in the file.
    it "reports the error's line in the file, not in the front-matter block" do
      err = expect_raises(Hwaro::HwaroError) { processor.parse("+++\ntitle = \"ok\"\nbad = \"x\n+++\nbody\n", "test.md") }
      (err.message || "").should match(/ at 3:\d+\z/)
      err = expect_raises(Hwaro::HwaroError) { processor.parse("---\ntitle: ok\ntags: [a\n---\nbody\n", "test.md") }
      (err.message || "").should contain("flow sequence at line 3, column 7")
    end

    it "raises HWARO_E_CONTENT for invalid YAML when a file path is given" do
      raw = <<-MD
        ---
        title: Valid
        invalid: [unterminated
        ---
        Body content
        MD

      err = expect_raises(Hwaro::HwaroError) do
        processor.parse(raw, "test.md")
      end
      err.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
      err.exit_code.should eq(5)
      (err.message || "").should contain("test.md")
    end

    it "falls back to defaults when no file path is given (library use)" do
      raw_toml = <<-MD
        +++
        title = "Valid"
        invalid_syntax :::
        +++
        Body content
        MD
      result = processor.parse(raw_toml)
      # Library-style invocation preserves the previous graceful behaviour
      result[:content].should contain("Body content")

      raw_yaml = <<-MD
        ---
        title: Valid
        invalid: [unterminated
        ---
        Body content
        MD
      result = processor.parse(raw_yaml)
      result[:content].should contain("Body content")
    end

    it "handles TOML front matter with empty body" do
      raw = <<-MD
        +++
        title = "Empty Body"
        +++
        MD

      result = processor.parse(raw)
      result[:title].should eq("Empty Body")
    end

    it "handles YAML front matter with empty body" do
      raw = <<-MD
        ---
        title: Empty Body
        ---
        MD

      result = processor.parse(raw)
      result[:title].should eq("Empty Body")
    end
  end

  # ---------------------------------------------------------------------------
  # Special characters and Unicode
  # ---------------------------------------------------------------------------
  describe "special characters in front matter" do
    it "handles Unicode title in YAML" do
      raw = <<-MD
        ---
        title: 안녕하세요
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:title].should eq("안녕하세요")
    end

    it "handles Unicode title in TOML" do
      raw = <<-MD
        +++
        title = "日本語のタイトル"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:title].should eq("日本語のタイトル")
    end

    it "handles title with quotes in YAML" do
      raw = <<-MD
        ---
        title: "Title with 'single' and inner quotes"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:title].should contain("single")
    end

    it "handles title with special markdown characters" do
      raw = <<-MD
        ---
        title: "Title with # and * and [brackets]"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:title].should contain("#")
      result[:title].should contain("*")
    end

    it "handles description with HTML entities" do
      raw = <<-MD
        ---
        title: Post
        description: "Desc with <b>bold</b> & ampersands"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:description].not_nil!.should contain("<b>bold</b>")
      result[:description].not_nil!.should contain("&")
    end

    it "handles empty tags array in YAML" do
      raw = <<-MD
        ---
        title: Post
        tags: []
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq([] of String)
    end

    it "handles empty tags array in TOML" do
      raw = <<-MD
        +++
        title = "Post"
        tags = []
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:tags].should eq([] of String)
    end

    it "handles empty authors array in YAML" do
      raw = <<-MD
        ---
        title: Post
        authors: []
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:authors].should eq([] of String)
    end

    it "handles empty aliases array in TOML" do
      raw = <<-MD
        +++
        title = "Post"
        aliases = []
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:aliases].should eq([] of String)
    end
  end

  # ---------------------------------------------------------------------------
  # Content body extraction
  # ---------------------------------------------------------------------------
  describe "content body extraction" do
    it "separates TOML front matter from content body" do
      raw = "+++\ntitle = \"Test\"\n+++\nLine 1\nLine 2\nLine 3"

      result = processor.parse(raw)
      result[:title].should eq("Test")
      result[:content].should contain("Line 1")
      result[:content].should contain("Line 2")
      result[:content].should contain("Line 3")
      result[:content].should_not contain("+++")
      result[:content].should_not contain("title")
    end

    it "separates YAML front matter from content body" do
      raw = "---\ntitle: Test\n---\nLine 1\nLine 2\nLine 3"

      result = processor.parse(raw)
      result[:title].should eq("Test")
      result[:content].should contain("Line 1")
      result[:content].should contain("Line 2")
      result[:content].should contain("Line 3")
      result[:content].should_not contain("---")
    end

    it "preserves markdown formatting in content body" do
      raw = <<-MD
        ---
        title: Test
        ---
        # Heading

        **Bold** and *italic* text.

        - List item 1
        - List item 2

        ```
        code block
        ```
        MD

      result = processor.parse(raw)
      result[:content].should contain("# Heading")
      result[:content].should contain("**Bold**")
      result[:content].should contain("- List item 1")
    end
  end

  # ---------------------------------------------------------------------------
  # Combined fields (comprehensive TOML)
  # ---------------------------------------------------------------------------
  describe "comprehensive TOML front matter" do
    it "parses all supported fields together" do
      raw = <<-MD
        +++
        title = "Complete Post"
        description = "Full description"
        image = "/img/cover.jpg"
        draft = false
        date = "2024-06-15"
        updated = "2024-07-01"
        toc = true
        render = true
        in_sitemap = true
        slug = "complete"
        weight = 10
        tags = ["crystal", "test"]
        aliases = ["/old/"]
        authors = ["alice"]
        in_search_index = true
        insert_anchor_links = true
        redirect_to = ""
        +++
        Full body content here.
        MD

      result = processor.parse(raw)
      result[:title].should eq("Complete Post")
      result[:description].should eq("Full description")
      result[:image].should eq("/img/cover.jpg")
      result[:draft].should be_false
      result[:date].should_not be_nil
      result[:updated].should_not be_nil
      result[:toc].should be_true
      result[:render].should be_true
      result[:in_sitemap].should be_true
      result[:slug].should eq("complete")
      result[:weight].should eq(10)
      result[:tags].should eq(["crystal", "test"])
      result[:aliases].should eq(["/old/"])
      result[:authors].should eq(["alice"])
      result[:in_search_index].should be_true
      result[:insert_anchor_links].should be_true
      result[:content].should contain("Full body content here.")
    end
  end

  # ---------------------------------------------------------------------------
  # Combined fields (comprehensive YAML)
  # ---------------------------------------------------------------------------
  describe "comprehensive YAML front matter" do
    it "parses all supported fields together" do
      raw = <<-MD
        ---
        title: Complete Post
        description: Full description
        image: /img/cover.jpg
        draft: false
        date: "2024-06-15"
        updated: "2024-07-01"
        toc: true
        render: true
        in_sitemap: true
        slug: complete
        weight: 10
        tags:
          - crystal
          - test
        aliases:
          - /old/
        authors:
          - alice
        in_search_index: true
        insert_anchor_links: true
        ---
        Full body content here.
        MD

      result = processor.parse(raw)
      result[:title].should eq("Complete Post")
      result[:description].should eq("Full description")
      result[:image].should eq("/img/cover.jpg")
      result[:draft].should be_false
      result[:date].should_not be_nil
      result[:updated].should_not be_nil
      result[:toc].should be_true
      result[:render].should be_true
      result[:in_sitemap].should be_true
      result[:slug].should eq("complete")
      result[:weight].should eq(10)
      result[:tags].should eq(["crystal", "test"])
      result[:aliases].should eq(["/old/"])
      result[:authors].should eq(["alice"])
      result[:in_search_index].should be_true
      result[:insert_anchor_links].should be_true
      result[:content].should contain("Full body content here.")
    end
  end

  # ---------------------------------------------------------------------------
  # Series and expires fields
  # ---------------------------------------------------------------------------
  describe "series and expires fields" do
    it "parses series from TOML" do
      raw = <<-MD
        +++
        title = "Part 1"
        series = "My Tutorial"
        series_weight = 1
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:series].should eq("My Tutorial")
      result[:series_weight].should eq(1)
    end

    it "parses series from YAML" do
      raw = <<-MD
        ---
        title: Part 2
        series: My Tutorial
        series_weight: 2
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:series].should eq("My Tutorial")
      result[:series_weight].should eq(2)
    end

    it "defaults series to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:series].should be_nil
      result[:series_weight].should eq(0)
    end

    it "parses expires from TOML" do
      raw = <<-MD
        +++
        title = "Expiring"
        expires = "2025-12-31"
        +++
        Body
        MD

      result = processor.parse(raw)
      result[:expires].should_not be_nil
      result[:expires].not_nil!.year.should eq(2025)
    end

    it "parses expires from YAML" do
      raw = <<-MD
        ---
        title: Expiring
        expires: "2025-06-30"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:expires].should_not be_nil
      result[:expires].not_nil!.month.should eq(6)
    end

    it "defaults expires to nil" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:expires].should be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # Date parsing edge cases
  # ---------------------------------------------------------------------------
  describe "date parsing" do
    it "parses ISO 8601 date" do
      raw = <<-MD
        ---
        title: Post
        date: "2024-01-15"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:date].not_nil!.year.should eq(2024)
      result[:date].not_nil!.month.should eq(1)
      result[:date].not_nil!.day.should eq(15)
    end

    it "parses date with time component" do
      raw = <<-MD
        ---
        title: Post
        date: "2024-06-15T10:30:00"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:date].not_nil!.year.should eq(2024)
    end

    it "handles nil date gracefully" do
      raw = <<-MD
        ---
        title: Post
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should be_nil
    end

    it "parses RFC 3339 date with timezone" do
      raw = <<-MD
        ---
        title: Post
        date: "2024-06-15T10:30:00+09:00"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:date].not_nil!.year.should eq(2024)
      result[:date].not_nil!.month.should eq(6)
    end

    it "parses RFC 3339 date with Z timezone" do
      raw = <<-MD
        ---
        title: Post
        date: "2024-01-01T00:00:00Z"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:date].not_nil!.year.should eq(2024)
    end

    it "parses date with space-separated time" do
      raw = <<-MD
        ---
        title: Post
        date: "2024-06-15 14:30:00"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should_not be_nil
      result[:date].not_nil!.hour.should eq(14)
    end

    it "handles empty date string gracefully" do
      raw = <<-MD
        ---
        title: Post
        date: ""
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should be_nil
    end

    it "handles invalid date string gracefully" do
      raw = <<-MD
        ---
        title: Post
        date: "not-a-date"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should be_nil
    end

    it "treats an out-of-range YAML date as nil without dropping the rest of the front matter" do
      # "2024-13-45" is format-valid but value-invalid, so Time.parse raises
      # ArgumentError (not Time::Format::Error). parse_time must swallow it and
      # return nil for the date while title/tags survive — one bad date must
      # not blank out the whole page (which previously fell through to the
      # broad rescue and produced an "Untitled" page).
      raw = <<-MD
        ---
        title: Post
        date: "2024-13-45"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should be_nil
      result[:title].should eq("Post")
    end

    it "treats an impossible calendar date (Feb 30) as nil and keeps the title" do
      raw = <<-MD
        ---
        title: Feb
        date: "2024-02-30"
        ---
        Body
        MD

      result = processor.parse(raw)
      result[:date].should be_nil
      result[:title].should eq("Feb")
    end

    it "treats an out-of-range TOML quoted date as nil and keeps the title" do
      raw = <<-MD
        +++
        title = "T"
        date = "2024-13-45"
        +++
        Body
        MD

      result = processor.parse(raw, "content/post.md")
      result[:date].should be_nil
      result[:title].should eq("T")
    end
  end

  describe "malformed cascade" do
    it "warns and ignores a scalar cascade value instead of raising" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = \"S\"\ncascade = \"oops\"\n+++\nbody", "content/_index.md")
        result[:cascade].empty?.should be_true
      end
      log.should contain("`cascade` must be a table")
    end
  end

  # ---------------------------------------------------------------------------
  # Integers above Int32::MAX
  #
  # Regression: `as_i?` on TOML/YAML/JSON `Any` is a TYPE guard with no RANGE
  # guard, so a value that is perfectly in range for the Int64 these parsers
  # produce raised OverflowError out of a *nil-safe* accessor. The blanket
  # rescue then reported the document as having NO front matter at all: the
  # `draft` flag was lost so the page shipped, and the raw fence was rendered
  # into the body.
  # ---------------------------------------------------------------------------
  describe "front matter integers above Int32::MAX" do
    it "keeps TOML front matter when weight exceeds Int32::MAX" do
      raw = <<-MD
        +++
        title = "Unreleased"
        draft = true
        weight = 3000000000
        +++

        Internal notes.
        MD

      result = processor.parse(raw, "content/w.md")
      result[:title].should eq("Unreleased")
      result[:draft].should be_true
      result[:weight].should eq(Int32::MAX)
      result[:content].should_not contain("+++")
    end

    it "keeps YAML front matter when weight exceeds Int32::MAX" do
      raw = <<-MD
        ---
        title: W
        draft: true
        weight: 3000000000
        ---

        body
        MD

      result = processor.parse(raw, "content/w.md")
      result[:title].should eq("W")
      result[:draft].should be_true
      result[:weight].should eq(Int32::MAX)
    end

    it "keeps JSON front matter when weight exceeds Int32::MAX" do
      raw = "{\"title\": \"J\", \"draft\": true, \"weight\": 3000000000}\n\nbody\n"

      result = processor.parse(raw, "content/j.md")
      result[:title].should eq("J")
      result[:draft].should be_true
      result[:weight].should eq(Int32::MAX)
    end

    it "round-trips a large [extra] integer as Int64" do
      raw = <<-MD
        +++
        title = "Unreleased"
        draft = true

        [extra]
        build_id = 1755043200000
        +++

        Internal notes.
        MD

      result = processor.parse(raw, "content/secret.md")
      result[:draft].should be_true
      result[:extra]["build_id"].should eq(1755043200000_i64)
    end

    it "clamps an oversized menu weight instead of losing the front matter" do
      raw = <<-MD
        +++
        title = "M"

        [menus.main]
        weight = 4200000000
        +++

        body
        MD

      result = processor.parse(raw, "content/m.md")
      result[:title].should eq("M")
      result[:menus]["main"].weight.should eq(Int32::MAX)
    end
  end

  # ---------------------------------------------------------------------------
  # Non-string scalars where a string/list is expected
  #
  # These used to be dropped in total silence, so the page shipped as
  # "Untitled" with no tags and no hint of why. The value is still ignored —
  # coercing it would change output for sites that build today — but the
  # mistake is now named.
  # ---------------------------------------------------------------------------
  describe "mistyped front matter scalars" do
    it "warns when title is not a string" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = 2024\n+++\nbody", "content/n.md")
        result[:title].should eq("Untitled")
      end
      log.should contain("content/n.md: `title` must be a string")
    end

    it "warns when slug and description are not strings" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = \"T\"\ndescription = 42\nslug = 7\n+++\nbody", "content/s.md")
        result[:description].should be_nil
        result[:slug].should be_nil
      end
      log.should contain("`description` must be a string")
      log.should contain("`slug` must be a string")
    end

    it "warns when tags is a bare string instead of a list" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = \"T\"\ntags = \"solo\"\n+++\nbody", "content/t.md")
        result[:tags].empty?.should be_true
      end
      log.should contain("`tags` must be a list of strings")
    end

    it "stays silent for an explicitly empty YAML key" do
      log = with_captured_log do
        result = processor.parse("---\ntitle: T\ndescription:\n---\nbody", "content/e.md")
        result[:title].should eq("T")
        result[:description].should be_nil
      end
      log.should_not contain("must be a string")
    end

    it "stays silent when no file_path is given (library use)" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = 2024\n+++\nbody")
        result[:title].should eq("Untitled")
      end
      log.should_not contain("must be a string")
    end

    it "warns when a boolean key holds another type, without coercing it" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = \"T\"\ndraft = \"true\"\nrender = 1\n+++\nbody", "content/d.md")
        result[:draft].should be_false
        result[:render].should be_true
      end
      log.should contain("content/d.md: `draft` must be a boolean")
      log.should contain("content/d.md: `render` must be a boolean")

      log = with_captured_log do
        processor.parse("---\ntitle: T\ndraft: \"true\"\nreverse: 1\n---\nbody", "content/y.md")
      end
      log.should contain("content/y.md: `draft` must be a boolean")
      log.should contain("content/y.md: `reverse` must be a boolean")

      log = with_captured_log do
        processor.parse(%({"title": "T", "toc": "yes"}\nbody), "content/j.md")
      end
      log.should contain("content/j.md: `toc` must be a boolean")
    end

    it "warns when an integer key holds another type" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = \"T\"\nweight = \"5\"\npaginate = \"10\"\n+++\nbody", "content/w.md")
        result[:weight].should eq(0)
        result[:paginate].should be_nil
      end
      log.should contain("content/w.md: `weight` must be an integer")
      log.should contain("content/w.md: `paginate` must be an integer")
    end

    it "warns when a date key holds a non-date, non-string value" do
      log = with_captured_log do
        result = processor.parse("---\ntitle: T\ndate: 20240315\n---\nbody", "content/dt.md")
        result[:date].should be_nil
      end
      log.should contain("content/dt.md: `date` must be a date")

      log = with_captured_log do
        processor.parse("+++\ntitle = \"T\"\nupdated = true\n+++\nbody", "content/dt2.md")
      end
      log.should contain("content/dt2.md: `updated` must be a date")
    end

    it "stays silent for well-typed values, empty YAML keys and library use" do
      log = with_captured_log do
        processor.parse("---\ntitle: T\ndraft: yes\nweight: 3\ndate: 2024-03-15\nrender:\n---\nbody", "content/ok.md")
        processor.parse("+++\ntitle = \"T\"\ndraft = \"true\"\nweight = \"5\"\n+++\nbody")
      end
      log.should_not contain("must be a")
    end

    it "keeps integer tags and categories as strings" do
      result = processor.parse("---\ntitle: Y\ntags: [2024, python]\ncategories: [1, 2]\n---\nbody", "content/y.md")
      result[:tags].should eq(["2024", "python"])
      result[:taxonomies]["categories"].should eq(["1", "2"])

      result = processor.parse("+++\ntitle = \"T\"\ntags = [2024, 2025]\n[taxonomies]\ntech = [7]\n+++\nbody", "content/t.md")
      result[:tags].should eq(["2024", "2025"])
      result[:taxonomies]["tech"].should eq(["7"])
    end

    it "warns about list elements it cannot keep as terms" do
      log = with_captured_log do
        result = processor.parse("---\ntitle: Y\ntags: [3.10, python, true]\n---\nbody", "content/f.md")
        result[:tags].should eq(["python"])
      end
      log.should contain("content/f.md: `tags` has a non-string value (3.1)")
      log.should contain("content/f.md: `tags` has a non-string value (true)")
    end

    it "warns when categories or a [taxonomies] entry is a bare value" do
      log = with_captured_log do
        result = processor.parse("+++\ntitle = \"T\"\ncategories = \"News\"\n[taxonomies]\ntech = \"x\"\n+++\nbody", "content/c.md")
        result[:taxonomies].has_key?("categories").should be_false
        result[:taxonomies].has_key?("tech").should be_false
      end
      log.should contain("content/c.md: `categories` must be a list of strings")
      log.should contain("content/c.md: `taxonomies.tech` must be a list of strings")
    end

    it "NFC-normalises taxonomy terms" do
      nfd = "café"
      nfc = "café"
      result = processor.parse("+++\ntitle = \"T\"\ntags = [\"#{nfd}\"]\ncategories = [\"#{nfd}\"]\nauthors = [\"#{nfd}\"]\n+++\nbody", "content/n.md")
      result[:tags].should eq([nfc])
      result[:taxonomies]["categories"].should eq([nfc])
      result[:authors].should eq([nfc])
    end
  end

  # ---------------------------------------------------------------------------
  # Anchor links and TOC
  # ---------------------------------------------------------------------------
  describe "render_with_anchors" do
    it "inserts anchor links before heading content" do
      content = "# Hello World"
      html, _toc = processor.render_with_anchors(content, anchor_style: "before")
      html.should contain("anchor")
      html.should contain("href=\"#hello-world\"")
    end

    it "inserts anchor links after heading content" do
      content = "# Hello World"
      html, _toc = processor.render_with_anchors(content, anchor_style: "after")
      html.should contain("anchor")
      html.should contain("href=\"#hello-world\"")
    end

    it "does not insert anchors with default heading style" do
      content = "# Hello World"
      html, _toc = processor.render_with_anchors(content, anchor_style: "heading")
      html.should_not contain("class=\"anchor\"")
    end

    it "returns TOC headers" do
      content = "# H1\n## H2\n### H3"
      _html, toc = processor.render_with_anchors(content)
      toc.size.should be >= 1
    end
  end

  # ---------------------------------------------------------------------------
  # TOC with duplicate heading IDs
  # ---------------------------------------------------------------------------
  describe "TOC duplicate heading IDs" do
    it "generates unique IDs for duplicate headings" do
      content = "## Section\n\nContent\n\n## Section\n\nMore content\n\n## Section"
      html, _toc = Hwaro::Processor::Markdown.render(content)
      # All three headings should have unique IDs
      html.should contain("id=\"section\"")
      html.should contain("id=\"section-1\"")
      html.should contain("id=\"section-2\"")
    end

    it "builds nested TOC tree" do
      content = "## Parent\n\n### Child\n\n## Sibling"
      _html, toc = Hwaro::Processor::Markdown.render(content)
      toc.size.should eq(2)             # Parent and Sibling at top level
      toc[0].children.size.should eq(1) # Child under Parent
    end
  end

  # ---------------------------------------------------------------------------
  # Markdown render edge cases
  # ---------------------------------------------------------------------------
  describe "render edge cases" do
    it "handles content with no headings or images" do
      content = "Just a simple paragraph."
      html, toc = Hwaro::Processor::Markdown.render(content)
      html.should contain("simple paragraph")
      toc.should be_empty
    end

    it "handles empty content" do
      _html, toc = Hwaro::Processor::Markdown.render("")
      toc.should be_empty
    end

    it "handles content with only inline HTML" do
      content = "Hello <strong>world</strong>"
      html, _toc = Hwaro::Processor::Markdown.render(content)
      html.should contain("<strong>world</strong>")
    end
  end

  # ---------------------------------------------------------------------------
  # Content that merely RESEMBLES front matter
  #
  # Regression (P2/P3): a document may legitimately open with a `---`
  # thematic break or a `{`-leading construct (shortcode, Jinja tag,
  # attribute list). Those must parse as body content — the old code
  # truncated the first block (YAML shape) or aborted the whole build
  # (JSON shape).
  # ---------------------------------------------------------------------------
  describe "content that merely resembles front matter" do
    it "keeps the full body when the file opens with a --- thematic break (scalar YAML)" do
      raw = "---\n\nFirst paragraph block.\n\n---\n\nSecond block.\n"

      result = processor.parse(raw, "content/breaks.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("First paragraph block.")
      result[:content].should contain("Second block.")
    end

    it "treats a YAML sequence between --- fences as content, not front matter" do
      raw = "---\n- alpha\n- beta\n---\nrest of the document\n"

      result = processor.parse(raw, "content/list.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("- alpha")
      result[:content].should contain("rest of the document")
    end

    it "does not abort on an invalid-YAML first block that does not look like front matter" do
      # `*emphasis*` reads as a YAML alias and fails to parse, but nothing in
      # the block is a `key:` line — this is a document opening with a
      # thematic break, not broken front matter.
      raw = "---\n*emphasis* opening line\n---\nbody text\n"

      result = processor.parse(raw, "content/em.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("*emphasis* opening line")
      result[:content].should contain("body text")
    end

    it "still strips empty front matter fences (--- immediately closed)" do
      raw = "---\n---\nbody only\n"

      result = processor.parse(raw, "content/empty.md")
      result[:title].should eq("Untitled")
      result[:content].should_not contain("---")
      result[:content].should contain("body only")
    end

    it "keeps a lone ~ block as body content (YAML null scalar is not empty front matter)" do
      # `~` parses to YAML null, but the block TEXT is not empty — treating
      # a null-parse as empty front matter silently dropped the `~` line.
      raw = "---\n~\n---\nbody text\n"

      result = processor.parse(raw, "content/tilde.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("~")
      result[:content].should contain("body text")
    end

    it "raises HWARO_E_CONTENT for invalid YAML front matter with a Unicode key" do
      # The `key:` heuristic must recognize non-ASCII keys, otherwise broken
      # front matter with a Korean key silently renders as body text.
      raw = "---\n제목: [broken\n---\nbody\n"

      err = expect_raises(Hwaro::HwaroError) do
        processor.parse(raw, "content/ko.md")
      end
      err.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
    end

    it "treats a body starting with {{ shortcode }} as content, not JSON front matter" do
      raw = "{{ youtube(id=\"abc\") }}\n\nMore body\n"

      result = processor.parse(raw, "content/sc.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("{{ youtube(id=\"abc\") }}")
      result[:content].should contain("More body")
    end

    it "treats a body starting with a {% ... %} tag as content" do
      raw = "{% alert(type=\"info\") %}hey{% end %}\n"

      result = processor.parse(raw, "content/tag.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("{% alert")
    end

    it "treats a body starting with a {:...} attribute list as content" do
      raw = "{:.lead}\nA styled opening paragraph.\n"

      result = processor.parse(raw, "content/attr.md")
      result[:title].should eq("Untitled")
      result[:content].should contain("{:.lead}")
    end
  end

  # ---------------------------------------------------------------------------
  # UTF-8 BOM
  #
  # Regression: the fences below are `\A`-anchored and the JSON test is a bare
  # leading `{`, so a BOM'd file matched none of them. Front matter then fell
  # through as body text: the page rendered "Untitled" with its literal `+++`
  # block printed into the output, and no warning was emitted.
  # ---------------------------------------------------------------------------
  describe "BOM-prefixed front matter" do
    it "parses TOML front matter behind a BOM" do
      result = processor.parse("\uFEFF+++\ntitle = \"BOM Post\"\n+++\n\nBody text\n")
      result[:title].should eq("BOM Post")
      result[:content].should contain("Body text")
      result[:content].should_not contain("+++")
    end

    it "parses YAML front matter behind a BOM" do
      result = processor.parse("\uFEFF---\ntitle: BOM YAML\n---\n\nBody text\n")
      result[:title].should eq("BOM YAML")
      result[:content].should_not contain("---")
    end

    it "parses JSON front matter behind a BOM" do
      result = processor.parse("\uFEFF{\"title\": \"BOM JSON\"}\n\nBody text\n")
      result[:title].should eq("BOM JSON")
      result[:content].should contain("Body text")
    end

    it "keeps a BOM'd body without front matter intact" do
      result = processor.parse("\uFEFFJust body text\n")
      result[:content].should eq("Just body text\n")
    end

    it "reports invalid UTF-8 in JSON front matter as a content error" do
      ex = expect_raises(Hwaro::HwaroError, "not valid UTF-8 text") do
        processor.parse(String.new("{\"title\": \"T\xFF\"}\n\nBody\n".to_slice), "post.md")
      end
      ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
    end

    # A self-referencing YAML anchor used to yield a CYCLIC YAML::Any;
    # walking it into `extra` blew the stack (exit 11, unrescuable) rather
    # than surface as a front-matter error.
    it "reports a self-referencing YAML anchor as a content error" do
      ex = expect_raises(Hwaro::HwaroError) do
        processor.parse("---\ntitle: T\nextra:\n  x: &a\n    b: *a\n---\nBody\n", "post.md")
      end
      ex.code.should eq(Hwaro::Errors::HWARO_E_CONTENT)
      ex.message.to_s.should contain("refers to the node that contains it")
    end
  end

  # `hwaro new` and the default archetype scaffold unlisted fields as
  # `key = ""`. A blank value for these keys must read as absent: `image = ""`
  # emitted the bare base URL as og:image, `path = ""` claimed `/`,
  # `series = ""` grouped unrelated pages into one series.
  describe "blank string values" do
    it "treats blank optional string keys as absent" do
      keys = %w[description image template slug path sort_by page_template redirect_to series]
      raw = "+++\ntitle = \"T\"\n" + keys.map { |k| "#{k} = \"  \"\n" }.join + "+++\nBody\n"
      result = processor.parse(raw, "post.md")
      result[:description].should be_nil
      result[:image].should be_nil
      result[:template].should be_nil
      result[:slug].should be_nil
      result[:custom_path].should be_nil
      result[:sort_by].should be_nil
      result[:page_template].should be_nil
      result[:redirect_to].should be_nil
      result[:series].should be_nil
      result[:front_matter_keys].should contain("image")
    end

    it "keeps an explicitly empty title" do
      processor.parse("+++\ntitle = \"\"\n+++\nBody\n")[:title].should eq("")
    end
  end

  describe "translation_key" do
    it "reads it from TOML, YAML and JSON front matter" do
      processor.parse("+++\ntitle = \"A\"\ntranslation_key = \"about\"\n+++\nx")[:translation_key].should eq("about")
      processor.parse("---\ntitle: A\ntranslation_key: about\n---\nx")[:translation_key].should eq("about")
      processor.parse(%({"title": "A", "translation_key": "about"}\nx))[:translation_key].should eq("about")
    end

    it "strips it, treats a blank one as unset and keeps it out of extra" do
      result = processor.parse("+++\ntranslation_key = \" about \"\n+++\nx")
      result[:translation_key].should eq("about")
      result[:extra].has_key?("translation_key").should be_false
      processor.parse("+++\ntranslation_key = \"  \"\n+++\nx")[:translation_key].should be_nil
      processor.parse("+++\ntitle = \"A\"\n+++\nx")[:translation_key].should be_nil
      processor.parse("no front matter")[:translation_key].should be_nil
    end

    it "warns about and ignores a value that is not a string" do
      log = with_captured_log do
        processor.parse("+++\ntranslation_key = 42\n+++\nx", "a.md")[:translation_key].should be_nil
        processor.parse("---\ntranslation_key: [a]\n---\nx", "b.md")[:translation_key].should be_nil
        processor.parse(%({"translation_key": true}\nx), "c.md")[:translation_key].should be_nil
      end
      log.should contain("a.md: `translation_key` must be a string — ignored.")
      log.should contain("b.md: `translation_key` must be a string — ignored.")
      log.should contain("c.md: `translation_key` must be a string — ignored.")
    end
  end
end
