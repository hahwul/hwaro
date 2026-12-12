require "../../spec_helper"

describe Hwaro::Services::ContentLister do
  describe "#list_content" do
    it "returns empty array when content directory does not exist" do
      lister = Hwaro::Services::ContentLister.new("/nonexistent/path/content")
      result = lister.list_content(Hwaro::Services::ContentFilter::All)
      result.should eq([] of Hwaro::Services::ContentInfo)
    end

    it "returns all content files with All filter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "published.md"), "---\ntitle: Published Post\ndraft: false\n---\n\n# Published")
        File.write(File.join(content_dir, "draft.md"), "---\ntitle: Draft Post\ndraft: true\n---\n\n# Draft")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::All)

        result.size.should eq(2)
        titles = result.map(&.title)
        titles.should contain("Published Post")
        titles.should contain("Draft Post")
      end
    end

    it "includes pages with uppercase Markdown extensions accepted by the build" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)
        File.write(File.join(content_dir, "upper.MD"), "---\ntitle: Uppercase page\n---\nBody")
        File.write(File.join(content_dir, "longer.MARKDOWN"), "---\ntitle: Uppercase Markdown page\n---\nBody")

        result = Hwaro::Services::ContentLister.new(content_dir).list_all

        result.map(&.title).sort!.should eq(["Uppercase Markdown page", "Uppercase page"])
      end
    end

    it "returns only draft files with Drafts filter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "published.md"), "---\ntitle: Published Post\ndraft: false\n---\n\n# Published")
        File.write(File.join(content_dir, "draft.md"), "---\ntitle: Draft Post\ndraft: true\n---\n\n# Draft")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::Drafts)

        result.size.should eq(1)
        result.first.title.should eq("Draft Post")
        result.first.draft.should be_true
      end
    end

    it "returns only published files with Published filter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "published.md"), "---\ntitle: Published Post\ndraft: false\n---\n\n# Published")
        File.write(File.join(content_dir, "draft.md"), "---\ntitle: Draft Post\ndraft: true\n---\n\n# Draft")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::Published)

        result.size.should eq(1)
        result.first.title.should eq("Published Post")
        result.first.draft.should be_false
      end
    end

    it "returns empty array when no files match filter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "published.md"), "---\ntitle: Published\ndraft: false\n---\n\nContent")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::Drafts)

        result.should be_empty
      end
    end

    it "returns empty array when content directory is empty" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::All)

        result.should be_empty
      end
    end
  end

  describe "#list_all" do
    it "delegates to list_content with All filter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post1.md"), "---\ntitle: Post 1\ndraft: false\n---\n\n# Content")
        File.write(File.join(content_dir, "post2.md"), "---\ntitle: Post 2\ndraft: true\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(2)
      end
    end
  end

  describe "ContentFilter::Drafts" do
    it "lists only drafts files" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "published.md"), "---\ntitle: Published\ndraft: false\n---\n\n# Content")
        File.write(File.join(content_dir, "draft.md"), "---\ntitle: Draft\ndraft: true\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::Drafts)

        result.size.should eq(1)
        result.first.title.should eq("Draft")
      end
    end
  end

  describe "ContentFilter::Published" do
    it "lists only published files" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "published.md"), "---\ntitle: Published\ndraft: false\n---\n\n# Content")
        File.write(File.join(content_dir, "draft.md"), "---\ntitle: Draft\ndraft: true\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::Published)

        result.size.should eq(1)
        result.first.title.should eq("Published")
      end
    end
  end

  describe "YAML frontmatter parsing" do
    it "parses title from YAML frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: My Great Post\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(1)
        result.first.title.should eq("My Great Post")
      end
    end

    it "parses draft status from YAML frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: Draft Post\ndraft: true\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.draft.should be_true
      end
    end

    it "defaults draft to false when not specified in YAML" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: No Draft Key\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.draft.should be_false
      end
    end

    it "parses date from YAML frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: Dated Post\ndate: 2024-06-15\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.date.should_not be_nil
      end
    end

    it "handles date with time component in YAML" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: Timed Post\ndate: 2024-06-15 10:30:00\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.date.should_not be_nil
      end
    end

    it "defaults title to Untitled when not specified" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ndraft: false\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.title.should eq("Untitled")
      end
    end
  end

  describe "TOML frontmatter parsing" do
    it "parses title from TOML frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "+++\ntitle = \"TOML Post\"\n+++\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(1)
        result.first.title.should eq("TOML Post")
      end
    end

    it "parses draft status from TOML frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "+++\ntitle = \"Draft\"\ndraft = true\n+++\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.draft.should be_true
      end
    end

    it "defaults draft to false when not specified in TOML" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "+++\ntitle = \"No Draft\"\n+++\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.draft.should be_false
      end
    end

    it "parses date from TOML frontmatter as string" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "+++\ntitle = \"Dated\"\ndate = \"2024-06-15 10:30:00\"\n+++\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.first.date.should_not be_nil
      end
    end
  end

  describe "JSON frontmatter parsing" do
    it "parses title, draft, and date from JSON frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "{\"title\": \"JSON Post\", \"draft\": true, \"date\": \"2024-06-15\"}\n\n# body")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_content(Hwaro::Services::ContentFilter::All)

        result.size.should eq(1)
        result.first.title.should eq("JSON Post")
        result.first.draft.should be_true
        result.first.date.should_not be_nil
      end
    end
  end

  describe "no frontmatter" do
    it "handles files without any frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "# Just a heading\n\nNo frontmatter at all.")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(1)
        result.first.title.should eq("Untitled")
        result.first.draft.should be_false
        result.first.date.should be_nil
      end
    end
  end

  describe "nested directories" do
    it "finds files in subdirectories" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(File.join(content_dir, "blog"))
        FileUtils.mkdir_p(File.join(content_dir, "docs", "guides"))

        File.write(File.join(content_dir, "index.md"), "---\ntitle: Home\n---\n\nHome")
        File.write(File.join(content_dir, "blog", "post.md"), "---\ntitle: Blog Post\n---\n\nBlog")
        File.write(File.join(content_dir, "docs", "guides", "intro.md"), "---\ntitle: Guide\n---\n\nGuide")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(3)
        titles = result.map(&.title)
        titles.should contain("Home")
        titles.should contain("Blog Post")
        titles.should contain("Guide")
      end
    end
  end

  describe "sorting" do
    it "sorts results by date (newest first)" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "old.md"), "---\ntitle: Old Post\ndate: 2023-01-01\n---\n\nOld")
        File.write(File.join(content_dir, "new.md"), "---\ntitle: New Post\ndate: 2024-06-15\n---\n\nNew")
        File.write(File.join(content_dir, "mid.md"), "---\ntitle: Mid Post\ndate: 2024-03-01\n---\n\nMid")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(3)
        result[0].title.should eq("New Post")
        result[1].title.should eq("Mid Post")
        result[2].title.should eq("Old Post")
      end
    end
  end

  describe "mixed frontmatter formats" do
    it "handles a mix of YAML and TOML files" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "yaml_post.md"), "---\ntitle: YAML Post\ndraft: false\n---\n\n# YAML")
        File.write(File.join(content_dir, "toml_post.md"), "+++\ntitle = \"TOML Post\"\ndraft = true\n+++\n\n# TOML")
        File.write(File.join(content_dir, "no_fm.md"), "# No frontmatter\n\nPlain text.")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(3)

        yaml_item = result.find { |i| i.title == "YAML Post" }
        yaml_item.should_not be_nil
        yaml_item.not_nil!.draft.should be_false

        toml_item = result.find { |i| i.title == "TOML Post" }
        toml_item.should_not be_nil
        toml_item.not_nil!.draft.should be_true

        plain_item = result.find { |i| i.title == "Untitled" }
        plain_item.should_not be_nil
        plain_item.not_nil!.draft.should be_false
      end
    end
  end

  describe "#display" do
    it "does not raise for empty content directory" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        lister = Hwaro::Services::ContentLister.new(content_dir)
        # Should not raise
        lister.display(Hwaro::Services::ContentFilter::All)
      end
    end

    it "does not raise for non-existent directory" do
      lister = Hwaro::Services::ContentLister.new("/nonexistent/path/content")
      # Should not raise
      lister.display(Hwaro::Services::ContentFilter::All)
    end

    it "does not raise for populated directory" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: Test Post\ndraft: false\ndate: 2024-01-15\n---\n\n# Content")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        # Should not raise for any filter type
        lister.display(Hwaro::Services::ContentFilter::All)
        lister.display(Hwaro::Services::ContentFilter::Drafts)
        lister.display(Hwaro::Services::ContentFilter::Published)
      end
    end

    it "renders the ember heading, an aligned table, and a listed outcome" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)
        File.write(File.join(content_dir, "post.md"), "---\ntitle: Test Post\ndraft: false\ndate: 2024-01-15\n---\n\n# Content")
        File.write(File.join(content_dir, "wip.md"), "---\ntitle: WIP\ndraft: true\ndate: 2024-02-01\n---\n\n# Draft")

        output = with_captured_log do
          Hwaro::Services::ContentLister.new(content_dir).display(Hwaro::Services::ContentFilter::All)
        end

        output.should contain("hwaro: list all")
        output.should contain("Status")
        output.should contain("[pub]")
        output.should contain("[draft]")
        output.should contain("Test Post")
        output.should contain("2024-01-15")
        output.should contain("listed: 2 files")
        output.should_not contain("\e[")
      end
    end

    it "reports an empty directory with an info outcome" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        output = with_captured_log do
          Hwaro::Services::ContentLister.new(content_dir).display(Hwaro::Services::ContentFilter::Drafts)
        end

        output.should contain("hwaro: list drafts")
        output.should contain("listed: no content found")
      end
    end
  end
end

describe Hwaro::Services::ContentFilter do
  it "has All variant" do
    Hwaro::Services::ContentFilter::All.should_not be_nil
  end

  it "has Drafts variant" do
    Hwaro::Services::ContentFilter::Drafts.should_not be_nil
  end

  it "has Published variant" do
    Hwaro::Services::ContentFilter::Published.should_not be_nil
  end
end

describe Hwaro::Services::ContentInfo do
  it "accepts custom values" do
    date = Time.utc(2024, 6, 15)
    info = Hwaro::Services::ContentInfo.new(
      path: "blog/post.md",
      title: "My Post",
      draft: true,
      date: date,
      state: Hwaro::Services::PublishState::Draft,
    )
    info.path.should eq("blog/post.md")
    info.title.should eq("My Post")
    info.draft.should be_true
    info.date.should eq(date)
    info.status.should eq("draft")
  end

  describe "JSON serialization" do
    it "emits an RFC 3339 date" do
      date = Time.utc(2024, 3, 14, 9, 26, 53)
      info = Hwaro::Services::ContentInfo.new(
        path: "post.md",
        title: "Pi Day",
        draft: false,
        date: date,
        state: Hwaro::Services::PublishState::Published,
      )

      json = JSON.parse(info.to_json)
      json["date"].should eq("2024-03-14T09:26:53+00:00")
      Time.parse_rfc3339(json["date"].as_s).should eq(date)
      json["path"].should eq("post.md")
      json["title"].should eq("Pi Day")
      json["draft"].as_bool.should be_false
      json["status"].should eq("published")
    end

    it "emits null date when unset" do
      info = Hwaro::Services::ContentInfo.new(path: "no-date.md", title: "t", draft: false, date: nil, state: Hwaro::Services::PublishState::Published)
      info.to_json.should contain(%("date":null))
    end
  end

  describe "date parsing and sorting regression tests" do
    it "preserves timezone offset in parse_time (regression)" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "---\ntitle: Offset Post\ndate: 2024-06-15T10:30:00+09:00\n---\n\nBody")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(1)
        result.first.date.should_not be_nil
        result.first.date.not_nil!.to_utc.hour.should eq(1)
        result.first.date.not_nil!.to_utc.minute.should eq(30)
      end
    end

    # The build's front-matter parser defines what a date is. The lenient
    # importer parser matched a prefix of `"2099-01-01 10:00"` and listed the
    # page as future, while the build ignores the unrecognised date and
    # publishes it; zone-less values are local time to the build, not UTC.
    it "parses dates exactly like the build does" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)
        File.write(File.join(content_dir, "nosec.md"), "+++\ntitle = \"NoSec\"\ndate = \"2099-01-01 10:00\"\n+++\n")
        File.write(File.join(content_dir, "local.md"), "+++\ntitle = \"Local\"\ndate = \"2024-01-01T10:00:00\"\n+++\n")

        by_title = Hwaro::Services::ContentLister.new(content_dir).list_all.to_h { |i| {i.title, i} }
        builder = Hwaro::Content::Processors::Markdown.new
        {"NoSec" => "nosec.md", "Local" => "local.md"}.each do |title, file|
          expected = builder.parse(File.read(File.join(content_dir, file)))[:date]
          by_title[title].date.should eq(expected)
        end
        by_title["NoSec"].status.should eq("published")
      end
    end

    it "sorts dates within the same second and preserves their precision in JSON" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.md"), %(+++\ntitle = "First"\ndate = "2024-01-01T01:00:00.1+01:00"\n+++\n))
        File.write(File.join(dir, "z.md"), %(+++\ntitle = "Last"\ndate = "2024-01-01T00:00:00.123456789Z"\n+++\n))
        lister = Hwaro::Services::ContentLister.new(dir)
        items = lister.list_all
        items.map(&.title).should eq(["Last", "First"])
        JSON.parse(items.first.to_json)["date"].should eq("2024-01-01T00:00:00.123456789+00:00")
        lister.list_content(Hwaro::Services::ContentFilter::All, reverse: true, limit: 1).first.title.should eq("First")
      end
    end

    it "sorts tie-breaker paths ascending (A-Z) (regression)" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "c.md"), "---\ntitle: C\ndate: 2024-01-01\n---\n\nC")
        File.write(File.join(content_dir, "a.md"), "---\ntitle: A\ndate: 2024-01-01\n---\n\nA")
        File.write(File.join(content_dir, "b.md"), "---\ntitle: B\ndate: 2024-01-01\n---\n\nB")

        lister = Hwaro::Services::ContentLister.new(content_dir)
        result = lister.list_all

        result.size.should eq(3)
        File.basename(result[0].path).should eq("a.md")
        File.basename(result[1].path).should eq("b.md")
        File.basename(result[2].path).should eq("c.md")
      end
    end
  end
end

describe "ContentLister date sort with undated entries" do
  # Regression: undated files keyed as epoch 0 — "older than everything
  # post-1970" — so `--sort date --reverse` ranked them ABOVE every dated
  # post and polluted `--reverse --limit N` results. Undated means "date
  # unknown": those entries sort AFTER dated ones in both directions, with
  # the path tie-breaker keeping the order deterministic.
  it "sorts undated entries after dated ones in both directions" do
    Dir.mktmpdir do |dir|
      content_dir = File.join(dir, "content")
      FileUtils.mkdir_p(content_dir)

      File.write(File.join(content_dir, "new.md"), "---\ntitle: New\ndate: 2024-06-15\n---\nN")
      File.write(File.join(content_dir, "old.md"), "---\ntitle: Old\ndate: 2023-01-01\n---\nO")
      File.write(File.join(content_dir, "z-undated.md"), "---\ntitle: Undated Z\n---\nU")
      File.write(File.join(content_dir, "a-undated.md"), "---\ntitle: Undated A\n---\nU")

      lister = Hwaro::Services::ContentLister.new(content_dir)
      all = Hwaro::Services::ContentFilter::All
      date = Hwaro::Services::ContentSort::Date

      forward = lister.list_content(all, date)
      forward.map(&.title).should eq(["New", "Old", "Undated A", "Undated Z"])

      reversed = lister.list_content(all, date, reverse: true)
      reversed.map(&.title).should eq(["Old", "New", "Undated A", "Undated Z"])

      # --reverse --limit returns the oldest DATED entries, not the undated
      # ones.
      limited = lister.list_content(all, date, reverse: true, limit: 2)
      limited.map(&.title).should eq(["Old", "New"])
    end
  end
end
