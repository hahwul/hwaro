require "../../../spec_helper"
require "../../../../src/services/importers/eleventy_importer"

describe Hwaro::Services::Importers::EleventyImporter do
  describe "#run" do
    it "reads the content root declared by dir.input instead of prefixing it to every page" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "content", "blog"))
        File.write(File.join(dir, "eleventy.config.js"), %(module.exports = () => ({ dir: { input: "content" } });\n))
        File.write(File.join(dir, "content", "blog", "p.md"), "---\ntitle: P\n---\nbody\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::EleventyImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy", path: dir, output_dir: output_dir))

        File.exists?(File.join(output_dir, "blog", "p.md")).should be_true
        Dir.exists?(File.join(output_dir, "content")).should be_false
      end
    end

    it "applies directory data to nested directories and keeps unmapped keys in [extra]" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "blog", "2023"))
        File.write(File.join(dir, "blog", "blog.json"), %({"author": "Dir Author"}))
        File.write(File.join(dir, "blog", "2023", "p.md"), "---\ntitle: P\n---\nbody\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::EleventyImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy", path: dir, output_dir: output_dir))

        File.read(File.join(output_dir, "blog", "p.md")).should contain(%(author = "Dir Author"))
      end
    end

    it "isolates overrides between siblings and reloads defaults for a new run" do
      Dir.mktmpdir do |dir|
        posts = File.join(dir, "posts")
        sub = File.join(posts, "sub")
        FileUtils.mkdir_p(sub)
        File.write(File.join(posts, "posts.json"), %({"author":"Parent","tags":["inherited"]}))
        File.write(File.join(sub, "first.11tydata.json"), %({"author":"Sidecar"}))
        File.write(File.join(sub, "first.md"), "---\ntitle: First\ntags: [local]\n---\nBody")
        File.write(File.join(sub, "second.md"), "Second")
        File.write(File.join(posts, "third.md"), "Third")

        importer = Hwaro::Services::Importers::EleventyImporter.new
        %w[One Two].each do |author|
          File.write(File.join(sub, "sub.json"), %({"author":"#{author}"}))
          output = File.join(dir, "output")
          result = importer.run(Hwaro::Config::Options::ImportOptions.new(
            source_type: "eleventy", path: dir, output_dir: output, force: true))
          result.imported_count.should eq(3)
          first = File.read(File.join(output, "posts", "first.md"))
          first.should contain(%(author = "Sidecar"))
          first.should contain(%(tags = ["local"]))
          second = File.read(File.join(output, "posts", "second.md"))
          second.should contain(%(author = "#{author}"))
          second.should contain(%(tags = ["inherited"]))
          File.read(File.join(output, "posts", "third.md")).should contain(%(author = "Parent"))
        end
      end
    end

    it "applies template JSON data between directory defaults and front matter" do
      Dir.mktmpdir do |dir|
        docs = File.join(dir, "docs")
        Dir.mkdir(docs)
        File.write(File.join(docs, "docs.json"), %({"description":"Directory","author":"Author"}))
        File.write(File.join(docs, "preview.11tydata.json"), %({"title":"Sidecar","description":"Preview data","permalink":false}))
        File.write(File.join(docs, "preview.md"), "---\ntitle: Preview\n---\nPreview body.\n")
        File.write(File.join(docs, "guide.11tydata.json"), %({"permalink":"/custom/guide/"}))
        File.write(File.join(docs, "guide.md"), "Guide body.\n")

        output = File.join(dir, "output")
        result = Hwaro::Services::Importers::EleventyImporter.new.run(
          Hwaro::Config::Options::ImportOptions.new(source_type: "eleventy", path: dir, output_dir: output))
        result.success.should be_true
        result.imported_count.should eq(2)

        preview = File.read(File.join(output, "docs", "preview.md"))
        preview.should contain(%(title = "Preview"))
        preview.should contain(%(description = "Preview data"))
        preview.should contain("render = false")
        preview.should contain(%(author = "Author"))
        guide = File.read(File.join(output, "docs", "guide.md"))
        guide.should contain(%(path = "custom/guide"))
        guide.should contain(%(description = "Directory"))
      end
    end

    it "imports a basic Eleventy post" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        post_content = <<-ELEVENTY
          ---
          title: "My 11ty Post"
          date: 2024-05-01
          tags:
            - post
            - eleventy
            - ssg
          description: "A post about 11ty"
          ---
          Welcome to Eleventy.
          ELEVENTY

        File.write(File.join(posts_dir, "my-11ty-post.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.success.should be_true
        result.imported_count.should eq(1)

        output_file = File.join(output_dir, "posts", "my-11ty-post.md")
        File.exists?(output_file).should be_true

        content = File.read(output_file)
        content.should contain("+++")
        content.should contain("title = \"My 11ty Post\"")
        content.should contain("description = \"A post about 11ty\"")
        # "post" collection tag should be filtered out
        content.should contain("tags = [\"eleventy\", \"ssg\"]")
        content.should contain("Welcome to Eleventy.")
      end
    end

    it "uses file modification time when a filename date cannot be parsed" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)
        source = File.join(posts_dir, "2024-02-30-note.md")
        File.write(source, "---\ntitle: Note\n---\nBody\n")
        modified = Time.utc(2023, 4, 5, 12, 34, 56)
        File.utime(modified, modified, source)

        output_dir = File.join(dir, "output")
        result = Hwaro::Services::Importers::EleventyImporter.new.run(
          Hwaro::Config::Options::ImportOptions.new(source_type: "eleventy", path: dir, output_dir: output_dir))

        result.imported_count.should eq(1)
        output = Dir.glob(File.join(output_dir, "posts", "*.md")).first
        File.read(output).should contain(%(date = "2023-04-05T12:34:56Z"))
      end
    end

    it "filters out collection tags (post, posts, all)" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "blog")
        FileUtils.mkdir_p(posts_dir)

        post_content = <<-ELEVENTY
          ---
          title: "Tag Filter Test"
          tags:
            - posts
            - all
            - javascript
          ---
          Content.
          ELEVENTY

        File.write(File.join(posts_dir, "tag-filter.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "blog", "tag-filter.md"))
        content.should contain("tags = [\"javascript\"]")
        content.should_not contain("\"posts\"")
        content.should_not contain("\"all\"")
      end
    end

    it "skips drafts when options.drafts is false" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        post_content = <<-ELEVENTY
          ---
          title: "Draft Post"
          draft: true
          ---
          Draft content.
          ELEVENTY

        File.write(File.join(posts_dir, "draft.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
          drafts: false,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(0)
        result.skipped_count.should eq(1)
      end
    end

    it "skips eleventyExcludeFromCollections as draft" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        post_content = <<-ELEVENTY
          ---
          title: "Excluded Post"
          eleventyExcludeFromCollections: true
          ---
          Hidden content.
          ELEVENTY

        File.write(File.join(posts_dir, "excluded.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
          drafts: false,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(0)
        result.skipped_count.should eq(1)
      end
    end

    it "maps permalink: false to render = false and a literal permalink to path" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)
        File.write(File.join(posts_dir, "hidden.md"), "---\ntitle: Hidden\npermalink: false\n---\nX\n")
        File.write(File.join(posts_dir, "moved.md"), "---\ntitle: Moved\npermalink: /about-us/\n---\nX\n")
        File.write(File.join(posts_dir, "tpl.md"), "---\ntitle: Tpl\npermalink: \"{{ page.fileSlug }}/\"\n---\nX\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::EleventyImporter.new.run(
          Hwaro::Config::Options::ImportOptions.new(source_type: "eleventy", path: dir, output_dir: output_dir))

        File.read(File.join(output_dir, "posts", "hidden.md")).should contain("render = false")
        File.read(File.join(output_dir, "posts", "moved.md")).should contain(%(path = "about-us"))
        File.read(File.join(output_dir, "posts", "tpl.md")).should_not contain("path =")
      end
    end

    it "maps layout to template" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        post_content = <<-ELEVENTY
          ---
          title: "Layout Test"
          layout: post.njk
          ---
          Content.
          ELEVENTY

        File.write(File.join(posts_dir, "layout-test.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "layout-test.md"))
        content.should contain("template = \"post.njk\"")
      end
    end

    it "skips node_modules and _site directories" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        node_modules = File.join(dir, "node_modules", "some-pkg")
        site_dir = File.join(dir, "_site", "posts")
        FileUtils.mkdir_p(posts_dir)
        FileUtils.mkdir_p(node_modules)
        FileUtils.mkdir_p(site_dir)

        File.write(File.join(posts_dir, "real-post.md"), <<-ELEVENTY
          ---
          title: "Real Post"
          ---
          Content.
          ELEVENTY
        )

        File.write(File.join(node_modules, "readme.md"), "# Package readme")
        File.write(File.join(site_dir, "built.md"), "# Built output")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
      end
    end

    it "merges directory data defaults into posts" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        # Create directory data file (posts.json)
        File.write(File.join(posts_dir, "posts.json"), %({"layout": "post.njk", "tags": ["post"]}))

        # Create post without layout
        File.write(File.join(posts_dir, "data-merge.md"), <<-ELEVENTY
          ---
          title: "Data Merge Test"
          ---
          Content.
          ELEVENTY
        )

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "posts", "data-merge.md"))
        content.should contain("template = \"post.njk\"")
        content.should contain("title = \"Data Merge Test\"")
      end
    end

    it "preserves nested .11tydata.json directory data" do
      # Regression guard for json_any_to_yaml_any's recursive Array/Hash
      # branches and the .11tydata.json precedence path: nested objects/arrays
      # in the directory data must survive merging with page overrides.
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        # .11tydata.json takes precedence over posts.json (untested before).
        File.write(
          File.join(posts_dir, "posts.11tydata.json"),
          %({"tags": ["a", "b"], "meta": {"k": "v"}})
        )

        File.write(File.join(posts_dir, "nested-merge.md"), <<-ELEVENTY
          ---
          title: "Nested Merge"
          ---
          Content.
          ELEVENTY
        )

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
        content = File.read(File.join(output_dir, "posts", "nested-merge.md"))
        content.should contain("title = \"Nested Merge\"")
        # The nested array tags survive the merge.
        content.should contain("tags = [\"a\", \"b\"]")
      end
    end

    it "lets file frontmatter win over directory data on a type conflict" do
      # dir-data provides tags as an array, the file provides a scalar string.
      # File overrides win; the merge must not error.
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        FileUtils.mkdir_p(posts_dir)

        File.write(
          File.join(posts_dir, "posts.json"),
          %({"tags": ["a", "b"]})
        )

        File.write(File.join(posts_dir, "type-conflict.md"), <<-ELEVENTY
          ---
          title: "Type Conflict"
          tags: solo
          ---
          Content.
          ELEVENTY
        )

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
        result.error_count.should eq(0)
        content = File.read(File.join(output_dir, "posts", "type-conflict.md"))
        # File's scalar value wins over the dir-data array.
        content.should contain("tags = [\"solo\"]")
        content.should_not contain("\"a\"")
        content.should_not contain("\"b\"")
      end
    end

    it "returns error result for non-existent directory" do
      options = Hwaro::Config::Options::ImportOptions.new(
        source_type: "eleventy",
        path: "/non/existent/path",
        output_dir: "/tmp/output",
      )

      importer = Hwaro::Services::Importers::EleventyImporter.new
      result = importer.run(options)

      result.success.should be_false
      result.message.should contain("not found")
    end

    it "handles bundle-index files (index.md layout) correctly" do
      Dir.mktmpdir do |dir|
        posts_dir = File.join(dir, "posts")
        bundle_a = File.join(posts_dir, "post-a")
        bundle_b = File.join(posts_dir, "post-b")
        FileUtils.mkdir_p(bundle_a)
        FileUtils.mkdir_p(bundle_b)

        # A collection landing page (posts/index.md) carries author copy and
        # maps to hwaro's section index, posts/_index.md — it is not dropped.
        File.write(File.join(posts_dir, "index.md"), "Content at root index.")

        # Files at nested folders posts/post-a/index.md should use parent dir name as slug and fallback title
        File.write(File.join(bundle_a, "index.md"), "Content A.")
        # and if title is specified, it should still use the parent dir name as slug
        File.write(File.join(bundle_b, "index.md"), "---\ntitle: \"Custom Title\"\n---\nContent B.")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(3) # post-a, post-b, and the landing page
        result.skipped_count.should eq(0)

        landing = File.join(output_dir, "posts", "_index.md")
        File.exists?(landing).should be_true
        File.read(landing).should contain("Content at root index.")

        File.exists?(File.join(output_dir, "posts", "post-a.md")).should be_true
        content_a = File.read(File.join(output_dir, "posts", "post-a.md"))
        content_a.should contain("title = \"Post A\"")
        content_a.should contain("Content A.")

        File.exists?(File.join(output_dir, "posts", "post-b.md")).should be_true
        content_b = File.read(File.join(output_dir, "posts", "post-b.md"))
        content_b.should contain("title = \"Custom Title\"")
        content_b.should contain("Content B.")
      end
    end

    it "handles nested directory/slug collisions by appending a suffix and warning" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "blog")
        dir_2023 = File.join(blog_dir, "2023")
        dir_2024 = File.join(blog_dir, "2024")
        FileUtils.mkdir_p(dir_2023)
        FileUtils.mkdir_p(dir_2024)

        File.write(File.join(dir_2023, "foo.md"), "---\ntitle: \"Foo 2023\"\n---\nContent 2023.")
        File.write(File.join(dir_2024, "foo.md"), "---\ntitle: \"Foo 2024\"\n---\nContent 2024.")

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "eleventy",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::EleventyImporter.new
        result = importer.run(options)

        result.imported_count.should eq(2)
        File.exists?(File.join(output_dir, "blog", "foo.md")).should be_true
        File.exists?(File.join(output_dir, "blog", "foo-1.md")).should be_true

        content_foo = File.read(File.join(output_dir, "blog", "foo.md"))
        content_foo1 = File.read(File.join(output_dir, "blog", "foo-1.md"))

        if content_foo.includes?("Content 2023.")
          content_foo1.should contain("Content 2024.")
        else
          content_foo.should contain("Content 2024.")
          content_foo1.should contain("Content 2023.")
        end
      end
    end
  end
end
