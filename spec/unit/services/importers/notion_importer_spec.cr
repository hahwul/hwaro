require "../../../spec_helper"
require "../../../../src/services/importers/notion_importer"

describe Hwaro::Services::Importers::NotionImporter do
  describe "#run" do
    it "leaves an apparent property in prose when the next line continues it" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "Trip.md"), "# Trip\n\nTags: maps\nare useful.\n\nTail\n")
        output = File.join(dir, "output")
        Hwaro::Services::Importers::NotionImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion", path: dir, output_dir: output))

        File.read(File.join(output, "posts", "trip.md")).should contain("Tags: maps\nare useful.\n\nTail")
      end
    end

    it "maps a database page's Created/Tags properties to front matter and keeps the rest" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "Trip abcdefabcdefabcdefabcdefabcdefab.md"),
          "# Trip\n\nCreated: October 10, 2022 10:30 AM\nTags: travel, asia\nStatus: Done\n\nBody text\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::NotionImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion", path: dir, output_dir: output_dir))

        out = File.read(File.join(output_dir, "posts", "trip.md"))
        out.should contain(%(date = "2022-10-10))
        out.should contain(%(tags = ["travel", "asia"]))
        out.should contain("Status: Done")
        out.should_not contain("Created:")
      end
    end

    it "imports a Notion markdown export with YAML frontmatter" do
      Dir.mktmpdir do |dir|
        post_content = <<-NOTION
          ---
          title: "My Notion Page"
          date: 2024-03-15
          tags:
            - notion
            - productivity
          ---
          This is exported from Notion.
          NOTION

        File.write(File.join(dir, "my-notion-page.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        result = importer.run(options)

        result.success.should be_true
        result.imported_count.should eq(1)

        output_file = File.join(output_dir, "posts", "my-notion-page.md")
        File.exists?(output_file).should be_true

        content = File.read(output_file)
        content.should contain("+++")
        content.should contain("title = \"My Notion Page\"")
        content.should contain("tags = [\"notion\", \"productivity\"]")
        content.should contain("This is exported from Notion.")
      end
    end

    it "extracts title from H1 heading when no frontmatter" do
      Dir.mktmpdir do |dir|
        post_content = "# My Page Title\n\nSome content here."
        File.write(File.join(dir, "page.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "page.md"))
        content.should contain("title = \"My Page Title\"")
        content.should contain("Some content here.")
      end
    end

    it "strips Notion hex ID from filename for slug" do
      Dir.mktmpdir do |dir|
        post_content = "# Test Page\n\nContent."
        File.write(File.join(dir, "Test Page abc123def456789a.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        importer.run(options)

        output_file = File.join(output_dir, "posts", "test-page.md")
        File.exists?(output_file).should be_true
      end
    end

    it "recursively scans subdirectories" do
      Dir.mktmpdir do |dir|
        subdir = File.join(dir, "Subpage")
        FileUtils.mkdir_p(subdir)

        File.write(File.join(dir, "page1.md"), "# Page 1\nContent 1.")
        File.write(File.join(subdir, "page2.md"), "# Page 2\nContent 2.")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        result = importer.run(options)

        result.imported_count.should eq(2)
      end
    end

    it "returns error result for non-existent directory" do
      options = Hwaro::Config::Options::ImportOptions.new(
        source_type: "notion",
        path: "/non/existent/path",
        output_dir: "/tmp/output",
      )

      importer = Hwaro::Services::Importers::NotionImporter.new
      result = importer.run(options)

      result.success.should be_false
      result.message.should contain("not found")
    end

    it "converts Notion bookmark embeds to standard links" do
      Dir.mktmpdir do |dir|
        post_content = "# Bookmarks\n\n[bookmark](https://example.com)\n\nMore text."
        File.write(File.join(dir, "bookmarks.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "bookmarks.md"))
        content.should contain("[https://example.com](https://example.com)")
        content.should_not contain("[bookmark]")
      end
    end

    it "returns success with zero imports when no files exist" do
      Dir.mktmpdir do |dir|
        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        result = importer.run(options)

        result.success.should be_true
        result.imported_count.should eq(0)
      end
    end

    it "handles slug collisions by appending suffix and logging a warning" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "Meeting Notes abc123def4567890.md"), "# Meeting Notes\nContent 1")
        File.write(File.join(dir, "Meeting Notes def123def4567890.md"), "# Meeting Notes\nContent 2")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        result = importer.run(options)

        result.imported_count.should eq(2)
        File.exists?(File.join(output_dir, "posts", "meeting-notes.md")).should be_true
        File.exists?(File.join(output_dir, "posts", "meeting-notes-1.md")).should be_true
      end
    end

    it "handles callouts correctly with FE0F and handles multiple callouts in same file" do
      Dir.mktmpdir do |dir|
        post_content = "# Page\n\n> 💡\u{FE0F} First callout\n\nSome text\n\n> ⚠️ Second callout"
        File.write(File.join(dir, "page.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "page.md"))
        content.should contain("> First callout")
        content.should contain("> Second callout")
      end
    end

    it "rewrites internal subpage links with 32-hex suffix to flattened posts links" do
      Dir.mktmpdir do |dir|
        post_content = "# Main Page\n\nLink: [Subpage](Parent%20Name%20abc123def4567890abc123def4567890/Sub%20Name%20def123def4567890def123def4567890.md)\n\nHTTP: [Google](https://google.com)"
        File.write(File.join(dir, "main.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "notion",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::NotionImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "main.md"))
        content.should contain("[Subpage](/posts/sub-name/)")
        content.should contain("[Google](https://google.com)")
      end
    end
  end
end
