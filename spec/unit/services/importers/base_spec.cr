require "../../../spec_helper"

# Concrete test implementation of the abstract Base class
class TestImporter < Hwaro::Services::Importers::Base
  def run(options : Hwaro::Config::Options::ImportOptions) : Hwaro::Services::Importers::ImportResult
    Hwaro::Services::Importers::ImportResult.new(success: true, message: "ok")
  end

  # Expose protected methods for testing
  def test_generate_frontmatter(fields)
    generate_frontmatter(fields)
  end

  def test_format_date(time)
    format_date(time)
  end

  def test_claim_slug(claims, slug, section = "", date = nil)
    claim_slug(claims, slug, section, date)
  end

  def test_write_content_file(output_dir, section, slug, frontmatter, body, verbose = false, force = false)
    write_content_file(output_dir, section, slug, frontmatter, body, verbose, force)
  end

  def test_strip_redundant_title_h1(body, title)
    strip_redundant_title_h1(body, title)
  end

  def test_walk_files(dir, extensions = [".md", ".markdown"] of String, source_root = dir)
    walk_files(dir, extensions, source_root: source_root)
  end
end

describe Hwaro::Services::Importers::Base do
  describe "#claim_slug" do
    it "respects authored suffixes, preferred dates and separate sections" do
      importer = TestImporter.new
      claims = {} of String => Int32
      date = Time.utc(2024, 4, 1)
      importer.test_claim_slug(claims, "post-1", "blog").should eq("post-1")
      importer.test_claim_slug(claims, "post", "blog", date).should eq("post")
      importer.test_claim_slug(claims, "post", "blog", date).should eq("post-2024-04-01")
      importer.test_claim_slug(claims, "post", "blog", date).should eq("post-2")
      importer.test_claim_slug(claims, "post-3", "blog").should eq("post-3")
      importer.test_claim_slug(claims, "post", "blog").should eq("post-4")
      importer.test_claim_slug(claims, "post", "news").should eq("post")
      importer.test_claim_slug(claims, "post-2", "blog").should eq("post-2-1")
    end
  end

  describe "#walk_files" do
    it "skips markdown symlinks that resolve outside the source tree" do
      Dir.mktmpdir do |dir|
        source = File.join(dir, "source")
        outside = File.join(dir, "outside")
        FileUtils.mkdir_p(source)
        FileUtils.mkdir_p(outside)
        File.write(File.join(source, "local.md"), "local")
        File.write(File.join(outside, "secret.md"), "secret")
        File.symlink(File.join(outside, "secret.md"), File.join(source, "leak.md"))

        files = TestImporter.new.test_walk_files(source)
        files.map { |path| File.basename(path) }.should eq(["local.md"])
      end
    end
  end

  describe "#generate_frontmatter" do
    it "generates TOML frontmatter with string values" do
      importer = TestImporter.new
      result = importer.test_generate_frontmatter({
        "title" => "My Post".as((String | Bool | Array(String))?),
        "date"  => "2024-01-15".as((String | Bool | Array(String))?),
      })
      result.should contain("+++")
      result.should contain(%(title = "My Post"))
      result.should contain(%(date = "2024-01-15"))
    end

    it "generates TOML frontmatter with bool values" do
      importer = TestImporter.new
      result = importer.test_generate_frontmatter({
        "draft" => true.as((String | Bool | Array(String))?),
      })
      result.should contain("draft = true")
    end

    it "generates TOML frontmatter with array values" do
      importer = TestImporter.new
      result = importer.test_generate_frontmatter({
        "tags" => ["crystal", "web"].as((String | Bool | Array(String))?),
      })
      result.should contain(%(tags = ["crystal", "web"]))
    end

    it "skips nil and empty values" do
      importer = TestImporter.new
      result = importer.test_generate_frontmatter({
        "title" => "Valid".as((String | Bool | Array(String))?),
        "desc"  => nil.as((String | Bool | Array(String))?),
        "empty" => "".as((String | Bool | Array(String))?),
      })
      result.should contain("title")
      result.should_not contain("desc")
      result.should_not contain("empty")
    end
  end

  describe "slugs (TextUtils.slugify)" do
    it "converts title to slug" do
      Hwaro::Utils::TextUtils.slugify("Hello World").should eq("hello-world")
    end
  end

  describe "import dates (DateUtils.parse_import)" do
    it "parses ISO date" do
      time = Hwaro::Utils::DateUtils.parse_import("2024-01-15")
      time.should_not be_nil
      time.not_nil!.year.should eq(2024)
      time.not_nil!.month.should eq(1)
      time.not_nil!.day.should eq(15)
    end

    it "parses datetime" do
      time = Hwaro::Utils::DateUtils.parse_import("2024-01-15 10:30:00")
      time.should_not be_nil
      time.not_nil!.hour.should eq(10)
    end

    it "returns nil for invalid date" do
      Hwaro::Utils::DateUtils.parse_import("not-a-date").should be_nil
    end

    it "does not misread a month-and-year string as a day of year 22" do
      Hwaro::Utils::DateUtils.parse_import("May 2022").should be_nil
      Hwaro::Utils::DateUtils.parse_import("July 8 2022 10:00").should eq(Time.utc(2022, 7, 8))
    end

    it "keeps the offset of a zoned slash date" do
      Hwaro::Utils::DateUtils.parse_import("2024/01/20 14:00:00 +0900").should eq(Time.utc(2024, 1, 20, 5))
      Hwaro::Utils::DateUtils.parse_import("2024/01/20 14:00 +09:00").should eq(Time.utc(2024, 1, 20, 5))
      Hwaro::Utils::DateUtils.parse_import("2024/01/20 14:00:00 +0900").not_nil!.offset.should eq(9 * 3600)
    end

    it "parses the date shapes Jekyll, Hexo and Astro front matter use" do
      {
        # Astro's blog template (`pubDate: 'Jul 08 2022'`) — was dropped
        "Jul 08 2022"  => Time.utc(2022, 7, 8),
        "July 8, 2022" => Time.utc(2022, 7, 8),
        # minute precision — the time was silently dropped
        "2024-01-21 14:05"       => Time.utc(2024, 1, 21, 14, 5),
        "2024-01-21T14:05"       => Time.utc(2024, 1, 21, 14, 5),
        "2024-01-21 14:05 +0900" => Time.utc(2024, 1, 21, 5, 5),
        # Hexo slash dates — were dropped
        "2024/01/20 14:00:00" => Time.utc(2024, 1, 20, 14),
        "2024/01/20"          => Time.utc(2024, 1, 20),
        # unchanged
        "2024-01-15 10:30:45" => Time.utc(2024, 1, 15, 10, 30, 45),
        "2024-01-15"          => Time.utc(2024, 1, 15),
      }.each do |input, expected|
        Hwaro::Utils::DateUtils.parse_import(input).should eq(expected), "#{input.inspect}"
      end
    end
  end

  describe "#write_content_file" do
    it "keeps exact bytes when alternating buffered and streamed writes" do
      Dir.mktmpdir do |dir|
        importer = TestImporter.new
        header = "+++\ntitle = \"예시\"\n+++"
        ["a" * 32_768, "x", "한글" * 40_000, "ok", ""].each_with_index do |body, i|
          importer.test_write_content_file(dir, "posts", i.to_s, header, body).should be_true
          File.read(File.join(dir, "posts", "#{i}.md")).should eq("#{header}\n\n#{body}\n")
        end
      end
    end

    it "writes a markdown file" do
      Dir.mktmpdir do |dir|
        importer = TestImporter.new
        result = importer.test_write_content_file(dir, "posts", "hello-world", "+++\ntitle = \"Hello\"\n+++", "Content here")
        result.should be_true

        path = File.join(dir, "posts", "hello-world.md")
        File.exists?(path).should be_true
        content = File.read(path)
        content.should contain("title = \"Hello\"")
        content.should contain("Content here")
      end
    end

    # A second importer instance stands in for a re-import: "existing" means
    # a file that was already on disk before this run, not one this same run
    # just wrote (that case is a destination collision — see
    # spec/unit/importer_regression_spec.cr).
    it "skips existing files" do
      Dir.mktmpdir do |dir|
        TestImporter.new.test_write_content_file(dir, "", "existing", "+++\n+++", "First")
        result = TestImporter.new.test_write_content_file(dir, "", "existing", "+++\n+++", "Second")
        result.should be_false

        content = File.read(File.join(dir, "existing.md"))
        content.should contain("First")
        content.should_not contain("Second")
      end
    end

    # An interrupted write must never leave a truncated post that the next
    # run skips as "already exists": a replaced file is written beside it and
    # renamed, so an old hard link still sees the complete previous bytes.
    it "replaces an existing file instead of truncating it in place" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "existing.md")
        TestImporter.new.test_write_content_file(dir, "", "existing", "+++\n+++", "First")
        old_link = File.join(dir, "old-inode.md")
        File.link(path, old_link)
        TestImporter.new.test_write_content_file(dir, "", "existing", "+++\n+++", "Second", false, true)
        File.read(path).should contain("Second")
        File.read(old_link).should contain("First")
      end
    end

    it "overwrites existing files when force is true" do
      Dir.mktmpdir do |dir|
        TestImporter.new.test_write_content_file(dir, "", "existing", "+++\n+++", "First")
        result = TestImporter.new.test_write_content_file(dir, "", "existing", "+++\n+++", "Second", false, true)
        result.should be_true

        content = File.read(File.join(dir, "existing.md"))
        content.should contain("Second")
        content.should_not contain("First")
      end
    end
  end

  describe "#format_date" do
    it "formats a UTC timestamp as RFC 3339" do
      t = Time.utc(2026, 4, 17, 9, 30, 45)
      TestImporter.new.test_format_date(t).should eq("2026-04-17T09:30:45Z")
    end

    it "emits a bare date for midnight values" do
      t = Time.utc(2026, 4, 17)
      TestImporter.new.test_format_date(t).should eq("2026-04-17")
    end

    it "round-trips through parse_date without changing the instant" do
      importer = TestImporter.new
      parsed = Hwaro::Utils::DateUtils.parse_import("2026-04-17 09:30:45").not_nil!
      importer.test_format_date(parsed).should eq("2026-04-17T09:30:45Z")
    end

    it "preserves the source offset instead of dropping it" do
      # The zone-less "%Y-%m-%d %H:%M:%S" output dropped the offset, so a
      # +09:00 post re-parsed as UTC shifted by nine hours.
      t = Time.local(2026, 12, 31, 23, 59, 59, location: Time::Location.fixed(9 * 3600))
      TestImporter.new.test_format_date(t).should eq("2026-12-31T23:59:59+09:00")
    end

    it "parses an offset date without silently ignoring the zone" do
      importer = TestImporter.new
      parsed = Hwaro::Utils::DateUtils.parse_import("2026-07-01T10:00:00+09:00").not_nil!
      parsed.offset.should eq(9 * 3600)
      importer.test_format_date(parsed).should eq("2026-07-01T10:00:00+09:00")
    end

    it "parses Jekyll's space-separated offset format" do
      parsed = Hwaro::Utils::DateUtils.parse_import("2024-01-15 10:00:00 +0900").not_nil!
      parsed.offset.should eq(9 * 3600)
    end
  end
end

describe Hwaro::Services::Importers::ImportResult do
  it "defaults all counters to 0 and success to true" do
    r = Hwaro::Services::Importers::ImportResult.new
    r.success.should be_true
    r.message.should eq("")
    r.imported_count.should eq(0)
    r.skipped_count.should eq(0)
    r.error_count.should eq(0)
  end

  it "accepts custom counters and message" do
    r = Hwaro::Services::Importers::ImportResult.new(
      success: false,
      message: "import failed",
      imported_count: 7,
      skipped_count: 2,
      error_count: 1,
    )
    r.success.should be_false
    r.message.should eq("import failed")
    r.imported_count.should eq(7)
    r.skipped_count.should eq(2)
    r.error_count.should eq(1)
  end
end

# Hwaro page templates render `<h1>{{ page.title }}</h1>` already, so
# importers that preserve the body's leading `# Title` ship pages with two
# H1 elements — bad for accessibility and SEO. Same rationale as the
# gh#525 fix for `hwaro new`.
describe Hwaro::Services::Importers::Base do
  describe "#strip_redundant_title_h1" do
    it "preserves the exact prefix, trailing whitespace and final unterminated line" do
      importer = TestImporter.new
      body = "\u3000\n# 제목 ##\n \t\n\nbody  \n끝"
      importer.test_strip_redundant_title_h1(body, "제목").should eq("\u3000\n\nbody  \n끝")
      importer.test_strip_redundant_title_h1("# 제목", "제목").should eq("")
    end

    it "drops a leading H1 that matches the front-matter title" do
      importer = TestImporter.new
      body = "# My Post\n\nBody paragraph.\n\n## Heading 2\n"
      result = importer.test_strip_redundant_title_h1(body, "My Post")
      result.should eq("Body paragraph.\n\n## Heading 2\n")
    end

    it "preserves intermediate blank lines after dropping the H1" do
      # Regression: an earlier draft used `String#lines` (chomp: true),
      # which stripped newlines and smashed paragraphs together when
      # rejoined.
      importer = TestImporter.new
      body = "# Title\n\nPara 1.\n\nPara 2.\n"
      importer.test_strip_redundant_title_h1(body, "Title").should eq("Para 1.\n\nPara 2.\n")
    end

    it "leaves the body alone when the leading H1 doesn't match the title" do
      # Don't drop *every* leading H1 — only the one that duplicates what
      # the template will render. A different H1 was probably intentional.
      importer = TestImporter.new
      body = "# Different Heading\n\nBody.\n"
      importer.test_strip_redundant_title_h1(body, "My Title").should eq(body)
    end

    it "handles leading blank lines before the H1" do
      importer = TestImporter.new
      body = "\n\n# Title\n\nBody.\n"
      importer.test_strip_redundant_title_h1(body, "Title").should eq("\n\nBody.\n")
    end

    it "is a no-op when there is no title" do
      importer = TestImporter.new
      body = "# Anything\n\nBody.\n"
      importer.test_strip_redundant_title_h1(body, nil).should eq(body)
      importer.test_strip_redundant_title_h1(body, "").should eq(body)
    end

    it "tolerates ATX-style closing hashes (`# Title #`)" do
      importer = TestImporter.new
      importer.test_strip_redundant_title_h1("# Title ##\n\nBody.\n", "Title").should eq("Body.\n")
    end

    it "doesn't touch H2/H3 even if they would otherwise match" do
      importer = TestImporter.new
      body = "## Title\n\nBody.\n"
      importer.test_strip_redundant_title_h1(body, "Title").should eq(body)
    end
  end

  describe "#write_content_file path-traversal safety" do
    it "writes a normal slug inside the output dir" do
      Dir.mktmpdir do |tmpdir|
        out_dir = File.join(tmpdir, "content")
        importer = TestImporter.new
        importer.test_write_content_file(out_dir, "posts", "hello-world", "+++\n+++", "Body").should be_true
        File.exists?(File.join(out_dir, "posts", "hello-world.md")).should be_true
      end
    end

    it "collapses a traversal slug to a basename and never writes outside the output dir" do
      Dir.mktmpdir do |tmpdir|
        out_dir = File.join(tmpdir, "content")
        Dir.mkdir_p(out_dir)
        # Where a naive File.join + File.write would have planted the file.
        sentinel = File.expand_path(File.join(out_dir, "..", "hwaro_pwn.md"))
        importer = TestImporter.new
        # A malicious WordPress <wp:post_name> / Hugo front-matter slug.
        importer.test_write_content_file(out_dir, "posts", "../../hwaro_pwn", "+++\n+++", "Body")
        File.exists?(sentinel).should be_false
        # The traversal is neutralised: the file lands safely inside output_dir.
        File.exists?(File.join(out_dir, "posts", "hwaro_pwn.md")).should be_true
      end
    end

    it "refuses a slug that is pure traversal (no real component)" do
      Dir.mktmpdir do |tmpdir|
        out_dir = File.join(tmpdir, "content")
        importer = TestImporter.new
        importer.test_write_content_file(out_dir, "posts", "../../..", "+++\n+++", "Body").should be_false
      end
    end

    it "strips traversal from the section so output stays inside the output dir" do
      Dir.mktmpdir do |tmpdir|
        out_dir = File.join(tmpdir, "content")
        escaped = File.expand_path(File.join(out_dir, "..", "..", "evil", "note.md"))
        importer = TestImporter.new
        importer.test_write_content_file(out_dir, "../../evil", "note", "+++\n+++", "Body")
        File.exists?(escaped).should be_false
        File.exists?(File.join(out_dir, "evil", "note.md")).should be_true
      end
    end
  end
end
