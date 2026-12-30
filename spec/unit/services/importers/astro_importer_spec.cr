require "../../../spec_helper"
require "../../../../src/services/importers/astro_importer"

describe Hwaro::Services::Importers::AstroImporter do
  describe "#run" do
    it "keeps assets with colliding bundles and resets suffixes between runs" do
      Dir.mktmpdir do |dir|
        %w[guide-1 guide guide guide].each_with_index do |name, i|
          bundle = File.join(dir, "src/content/blog", i.to_s, name)
          FileUtils.mkdir_p(bundle)
          File.write(File.join(bundle, "index.md"), "Body #{i}")
          File.write(File.join(bundle, "cover.png"), "Cover #{i}")
        end
        importer = Hwaro::Services::Importers::AstroImporter.new
        2.times do |run|
          output = File.join(dir, "out-#{run}")
          importer.run(Hwaro::Config::Options::ImportOptions.new(
            source_type: "astro", path: dir, output_dir: output)).imported_count.should eq(4)
          %w[guide-1 guide guide-2 guide-3].each_with_index do |name, i|
            folder = File.join(output, "blog", name)
            File.read(File.join(folder, "index.md")).should contain("Body #{i}")
            File.read(File.join(folder, "cover.png")).should eq("Cover #{i}")
          end
        end
      end
    end

    it "keeps nested assets with an MDX page bundle" do
      Dir.mktmpdir do |dir|
        bundle = File.join(dir, "src/content/blog/guide")
        FileUtils.mkdir_p(File.join(bundle, "images"))
        File.write(File.join(bundle, "index.mdx"), "![Cover](./images/cover.svg)")
        File.write(File.join(bundle, "images/cover.svg"), "<svg/>")
        output = File.join(dir, "output")
        result = Hwaro::Services::Importers::AstroImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro", path: dir, output_dir: output))

        result.imported_count.should eq(1)
        File.read(File.join(output, "blog/guide/index.md")).should contain("./images/cover.svg")
        File.read(File.join(output, "blog/guide/images/cover.svg")).should eq("<svg/>")
        File.exists?(File.join(output, "blog/guide/index.mdx")).should be_false
      end
    end

    it "keeps a custom slug as the page's file name and carries unmapped keys into [extra]" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)
        File.write(File.join(blog_dir, "original-name.md"), "---\ntitle: T\nslug: custom-url\ncategory: news\norder: 2\n---\nbody\n")

        output_dir = File.join(dir, "output")
        Hwaro::Services::Importers::AstroImporter.new.run(Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro", path: dir, output_dir: output_dir))

        File.exists?(File.join(output_dir, "blog", "original-name.md")).should be_false
        out = File.read(File.join(output_dir, "blog", "custom-url.md"))
        out.should contain(%(category = "news"))
        out.should contain("order = 2")
        out.should_not contain("slug")
      end
    end

    it "imports a basic Astro content collection post" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "My Astro Post"
          pubDate: 2024-04-10
          description: "An Astro blog post"
          tags:
            - astro
            - web
          heroImage: "/images/hero.jpg"
          ---
          Welcome to my Astro blog.
          ASTRO

        File.write(File.join(blog_dir, "my-astro-post.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        result = importer.run(options)

        result.success.should be_true
        result.imported_count.should eq(1)

        output_file = File.join(output_dir, "blog", "my-astro-post.md")
        File.exists?(output_file).should be_true

        content = File.read(output_file)
        content.should contain("+++")
        content.should contain("title = \"My Astro Post\"")
        content.should contain("description = \"An Astro blog post\"")
        content.should contain("tags = [\"astro\", \"web\"]")
        content.should contain("image = \"/images/hero.jpg\"")
        content.should contain("Welcome to my Astro blog.")
      end
    end

    it "extracts src from a structured heroImage object" do
      # Astro's official starter blog ships `heroImage: { src, alt }` (a YAML
      # mapping), exercising the `when Hash` branch and the image["src"]?
      # YAML::Any indexing. A regression mapping the wrong key would silently
      # drop the cover image on every imported Astro post using that shape.
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "Structured Hero"
          heroImage:
            src: /images/hero.jpg
            alt: Hero
          ---
          Content.
          ASTRO

        File.write(File.join(blog_dir, "structured-hero.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
        content = File.read(File.join(output_dir, "blog", "structured-hero.md"))
        content.should contain("image = \"/images/hero.jpg\"")
      end
    end

    it "emits no image when a structured heroImage object lacks src" do
      # Object with only `alt:` — no src to extract, so no image field and
      # no crash on the YAML::Any indexing path.
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "Alt Only Hero"
          heroImage:
            alt: Just alt text
          ---
          Content.
          ASTRO

        File.write(File.join(blog_dir, "alt-only-hero.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
        content = File.read(File.join(output_dir, "blog", "alt-only-hero.md"))
        content.should_not contain("image =")
      end
    end

    it "maps pubDate to date" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "Date Test"
          pubDate: 2024-05-20
          ---
          Content.
          ASTRO

        File.write(File.join(blog_dir, "date-test.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "blog", "date-test.md"))
        content.should contain("date = \"2024-05-20\"")
      end
    end

    it "maps updatedDate to updated" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "Updated Test"
          pubDate: 2024-01-01
          updatedDate: 2024-06-01
          ---
          Content.
          ASTRO

        File.write(File.join(blog_dir, "updated-test.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "blog", "updated-test.md"))
        content.should contain("updated = \"2024-06-01\"")
      end
    end

    it "skips drafts when options.drafts is false" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "Draft Post"
          draft: true
          ---
          Draft content.
          ASTRO

        File.write(File.join(blog_dir, "draft-post.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
          drafts: false,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        result = importer.run(options)

        result.imported_count.should eq(0)
        result.skipped_count.should eq(1)
      end
    end

    it "handles .mdx files" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "MDX Post"
          pubDate: 2024-07-01
          ---
          Some content with standard markdown.
          ASTRO

        File.write(File.join(blog_dir, "mdx-post.mdx"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        result = importer.run(options)

        result.imported_count.should eq(1)
      end
    end

    it "preserves collection name as section" do
      Dir.mktmpdir do |dir|
        docs_dir = File.join(dir, "src", "content", "docs")
        FileUtils.mkdir_p(docs_dir)

        post_content = <<-ASTRO
          ---
          title: "Documentation Page"
          ---
          Doc content.
          ASTRO

        File.write(File.join(docs_dir, "getting-started.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        importer.run(options)

        File.exists?(File.join(output_dir, "docs", "getting-started.md")).should be_true
      end
    end

    it "returns error for missing src/content directory" do
      Dir.mktmpdir do |dir|
        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        result = importer.run(options)

        result.success.should be_false
        result.message.should contain("not found")
      end
    end

    it "returns error result for non-existent directory" do
      options = Hwaro::Config::Options::ImportOptions.new(
        source_type: "astro",
        path: "/non/existent/path",
        output_dir: "/tmp/output",
      )

      importer = Hwaro::Services::Importers::AstroImporter.new
      result = importer.run(options)

      result.success.should be_false
      result.message.should contain("not found")
    end

    it "maps a singular author to the authors array" do
      Dir.mktmpdir do |dir|
        blog_dir = File.join(dir, "src", "content", "blog")
        FileUtils.mkdir_p(blog_dir)

        post_content = <<-ASTRO
          ---
          title: "Author Test"
          author: "Jane"
          ---
          Content.
          ASTRO

        File.write(File.join(blog_dir, "author-test.md"), post_content)

        output_dir = File.join(dir, "output")
        options = Hwaro::Config::Options::ImportOptions.new(
          source_type: "astro",
          path: dir,
          output_dir: output_dir,
        )

        importer = Hwaro::Services::Importers::AstroImporter.new
        importer.run(options)

        content = File.read(File.join(output_dir, "blog", "author-test.md"))
        content.should contain("authors = [\"Jane\"]")
      end
    end
  end
end

describe "Astro import: MDX import statements" do
  it "drops top-level imports but keeps import lines inside code fences" do
    Dir.mktmpdir do |dir|
      blog_dir = File.join(dir, "src", "content", "blog")
      FileUtils.mkdir_p(blog_dir)
      File.write(File.join(blog_dir, "esm.mdx"), <<-MDX)
        ---
        title: "ESM"
        pubDate: 'Jul 08 2022'
        ---
        import Chart from '../../components/Chart.astro'
        import {
          Card,
          Grid,
        } from '../../components'

        How to import a module:

        ```js
        import { readFile } from 'node:fs/promises'
        import path from 'node:path'
        ```

        The end.
        MDX
      output_dir = File.join(dir, "out")
      Hwaro::Services::Importers::AstroImporter.new.run(
        Hwaro::Config::Options::ImportOptions.new(source_type: "astro", path: dir, output_dir: output_dir))

      content = File.read(File.join(output_dir, "blog", "esm.md"))
      content.should contain(%(date = "2022-07-08"))
      content.should contain("```js\nimport { readFile } from 'node:fs/promises'\nimport path from 'node:path'\n```")
      content.should_not contain("Chart.astro")
      content.should_not contain("Card,")
      content.should_not contain("} from '../../components'")
      content.should contain("How to import a module:")
      content.should contain("The end.")
    end
  end
end

describe "Astro import: unclosed multi-line MDX import" do
  it "keeps the lines an unclosed `import {` would have swallowed" do
    Dir.mktmpdir do |dir|
      blog_dir = File.join(dir, "src", "content", "blog")
      FileUtils.mkdir_p(blog_dir)
      File.write(File.join(blog_dir, "broken.mdx"), "---\ntitle: Broken\n---\nimport {\n  Card,\n\nThe whole article.\n\nMore text.\n")
      pending = "소개\n\nimport {\n" + ("  Card,\n" * 512) + "  Last"
      File.write(File.join(blog_dir, "trailing.mdx"), pending)
      File.write(File.join(blog_dir, "commented.mdx"), "---\ntitle: Commented\n---\nimport {\n  Card, // {legacy}\n  Grid,\n} from './c'\n\nBody here.\n")
      output_dir = File.join(dir, "out")
      Hwaro::Services::Importers::AstroImporter.new.run(
        Hwaro::Config::Options::ImportOptions.new(source_type: "astro", path: dir, output_dir: output_dir))

      broken = File.read(File.join(output_dir, "blog", "broken.md"))
      broken.should contain("The whole article.")
      broken.should contain("More text.")
      File.read(File.join(output_dir, "blog", "trailing.md")).should end_with("#{pending}\n")
      commented = File.read(File.join(output_dir, "blog", "commented.md"))
      commented.should_not contain("Grid,")
      commented.should_not contain("from './c'")
      commented.should contain("Body here.")
    end
  end
end

# `bundle_assets?` asked `File.file?` before `File.symlink?`: a self-loop
# symlink beside a bundle's index.md raised ELOOP and failed that page.
describe "Astro import: self-loop symlink in a page bundle" do
  it "imports the bundle and skips the link" do
    posix_only!("symlink loop")
    Dir.mktmpdir do |dir|
      bundle_dir = File.join(dir, "src", "content", "blog", "post")
      FileUtils.mkdir_p(bundle_dir)
      File.write(File.join(bundle_dir, "index.md"), "---\ntitle: Post\n---\nBody.\n")
      File.symlink("loop.png", File.join(bundle_dir, "loop.png"))
      output_dir = File.join(dir, "out")
      result = nil
      with_captured_log do
        result = Hwaro::Services::Importers::AstroImporter.new.run(
          Hwaro::Config::Options::ImportOptions.new(source_type: "astro", path: dir, output_dir: output_dir))
      end

      result.not_nil!.error_count.should eq(0)
      result.not_nil!.imported_count.should eq(1)
      File.exists?(File.join(output_dir, "blog", "post", "loop.png")).should be_false
    end
  end
end
