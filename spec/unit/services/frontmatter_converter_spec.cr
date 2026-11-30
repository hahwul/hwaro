require "../../spec_helper"
require "../../support/build_helper"
require "../../../src/core/build/builder"
require "../../../src/content/hooks"

private def converter_build_tree(root : String) : Hash(String, String)
  Dir.glob(File.join(root, "**", "*")).select { |f| File.file?(f) }.to_h { |f| {f.lchop(root), File.read(f)} }
end

describe Hwaro::Services::FrontmatterConverter do
  describe "#detect_format" do
    converter = Hwaro::Services::FrontmatterConverter.new

    it "detects TOML frontmatter" do
      content = "+++\ntitle = \"Test\"\n+++\n\n# Content"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::TOML)
    end

    it "detects YAML frontmatter" do
      content = "---\ntitle: Test\n---\n\n# Content"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::YAML)
    end

    it "returns Unknown for content without frontmatter" do
      content = "# Just a heading\n\nSome text."
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::Unknown)
    end

    it "returns Unknown for empty content" do
      converter.detect_format("").should eq(Hwaro::Services::FrontmatterFormat::Unknown)
    end

    it "detects TOML with Windows line endings" do
      content = "+++\r\ntitle = \"Test\"\r\n+++\r\n\r\n# Content"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::TOML)
    end

    it "detects YAML with Windows line endings" do
      content = "---\r\ntitle: Test\r\n---\r\n\r\n# Content"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::YAML)
    end

    it "does not detect TOML if +++ is not at start" do
      content = "Some text\n+++\ntitle = \"Test\"\n+++\n"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::Unknown)
    end

    it "does not detect YAML if --- is not at start" do
      content = "Some text\n---\ntitle: Test\n---\n"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::Unknown)
    end

    it "detects JSON frontmatter" do
      content = %({"title": "Test"}\n\n# Content)
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::JSON)
    end

    it "detects multiline JSON frontmatter" do
      content = "{\n  \"title\": \"Test\",\n  \"draft\": false\n}\n\n# Content"
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::JSON)
    end

    it "does not detect JSON when braces never balance" do
      content = %({"title": "Test")
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::Unknown)
    end

    it "does not detect JSON when { is not at start" do
      content = %( {"title": "Test"}\n\n# Content)
      converter.detect_format(content).should eq(Hwaro::Services::FrontmatterFormat::Unknown)
    end
  end

  describe "single-file conversion" do
    it "converts YAML file to TOML" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "---\ntitle: Hello World\ndraft: false\n---\n\n# Content")

        result = converter.convert_to_toml.converted_count == 1
        result.should be_true

        converted = File.read(file_path)
        converted.should start_with("+++\n")
        converted.should contain("title = \"Hello World\"")
        converted.should contain("draft = false")
        converted.should contain("+++\n")
        converted.should contain("# Content")
      end
    end

    # Regression: the temp file was "<name>.hwaro-convert.tmp", which pushed
    # a valid file name close to NAME_MAX past it ("File name too long").
    it "converts a file whose name is close to the file-name limit" do
      posix_only!("Windows caps the whole path at 260 characters")
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "#{"a" * 247}.md")
        File.write(file_path, "---\ntitle: Long\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)
        File.read(file_path).should start_with("+++\ntitle = \"Long\"")
        Dir.children(dir).should eq([File.basename(file_path)])
      end
    end

    it "does not rewrite a YAML file reached through a symlink outside the project" do
      Dir.mktmpdir do |dir|
        project = File.join(dir, "project")
        content_dir = File.join(project, "content")
        outside = File.join(dir, "outside")
        FileUtils.mkdir_p(content_dir)
        FileUtils.mkdir_p(outside)
        external_file = File.join(outside, "secret.md")
        original = "---\ntitle: Secret\n---\n\n# Content"
        File.write(external_file, original)
        link = File.join(content_dir, "leak.md")
        File.symlink(external_file, link)

        result = Hwaro::Services::FrontmatterConverter.new(content_dir).convert_to_toml.converted_count == 1

        result.should be_false
        File.read(external_file).should eq(original)
      end
    end

    it "converts TOML file to YAML" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "+++\ntitle = \"Hello World\"\ndraft = false\n+++\n\n# Content")

        result = converter.convert_to_yaml.converted_count == 1
        result.should be_true

        converted = File.read(file_path)
        converted.should start_with("---\n")
        converted.should contain("title: Hello World")
        converted.should contain("draft: false")
        converted.should contain("---\n")
        converted.should contain("# Content")
      end
    end

    it "skips file already in target format (TOML)" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        original = "+++\ntitle = \"Already TOML\"\n+++\n\n# Content"
        File.write(file_path, original)

        result = converter.convert_to_toml.converted_count == 1
        result.should be_false

        # File should remain unchanged
        File.read(file_path).should eq(original)
      end
    end

    it "skips file already in target format (YAML)" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        original = "---\ntitle: Already YAML\n---\n\n# Content"
        File.write(file_path, original)

        result = converter.convert_to_yaml.converted_count == 1
        result.should be_false

        File.read(file_path).should eq(original)
      end
    end

    it "skips file with unknown format" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        original = "# No frontmatter here\n\nJust content."
        File.write(file_path, original)

        result = converter.convert_to_toml.converted_count == 1
        result.should be_false

        File.read(file_path).should eq(original)
      end
    end

    it "preserves body content after YAML to TOML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        body = "\n# My Post\n\nParagraph 1.\n\n## Section\n\nParagraph 2.\n"
        File.write(file_path, "---\ntitle: Test\n---\n#{body}")

        converter.convert_to_toml

        converted = File.read(file_path)
        converted.should contain(body)
      end
    end

    it "preserves body content after TOML to YAML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        body = "\n# My Post\n\nParagraph 1.\n\n## Section\n\nParagraph 2.\n"
        File.write(file_path, "+++\ntitle = \"Test\"\n+++\n#{body}")

        converter.convert_to_yaml

        converted = File.read(file_path)
        converted.should contain(body)
      end
    end

    it "handles integer values in YAML to TOML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "---\ntitle: Test\nweight: 10\n---\n\nContent")

        converter.convert_to_toml

        converted = File.read(file_path)
        converted.should contain("weight = 10")
      end
    end

    it "handles boolean values in YAML to TOML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "---\ntitle: Test\ndraft: true\n---\n\nContent")

        converter.convert_to_toml

        converted = File.read(file_path)
        converted.should contain("draft = true")
      end
    end

    it "handles array values in YAML to TOML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "---\ntitle: Test\ntags:\n  - crystal\n  - programming\n---\n\nContent")

        converter.convert_to_toml

        converted = File.read(file_path)
        converted.should contain("tags = [\"crystal\", \"programming\"]")
      end
    end

    it "handles array values in TOML to YAML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "+++\ntitle = \"Test\"\ntags = [\"crystal\", \"programming\"]\n+++\n\nContent")

        converter.convert_to_yaml

        converted = File.read(file_path)
        converted.should contain("crystal")
        converted.should contain("programming")
      end
    end

    it "handles string values with special characters in YAML to TOML conversion" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "---\ntitle: 'He said \"hello\"'\n---\n\nContent")

        converter.convert_to_toml

        converted = File.read(file_path)
        converted.should start_with("+++\n")
        converted.should contain("title")
        converted.should contain("+++\n")
      end
    end
  end

  describe "#convert_to_yaml" do
    it "converts TOML files in content directory to YAML" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post1.md"), "+++\ntitle = \"Post 1\"\n+++\n\n# Post 1")
        File.write(File.join(content_dir, "post2.md"), "+++\ntitle = \"Post 2\"\n+++\n\n# Post 2")

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_yaml

        result.success.should be_true
        result.converted_count.should eq(2)
        result.error_count.should eq(0)

        File.read(File.join(content_dir, "post1.md")).should start_with("---\n")
        File.read(File.join(content_dir, "post2.md")).should start_with("---\n")
      end
    end

    it "skips files already in YAML format" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "yaml_post.md"), "---\ntitle: Already YAML\n---\n\n# Post")
        File.write(File.join(content_dir, "toml_post.md"), "+++\ntitle = \"TOML Post\"\n+++\n\n# Post")

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_yaml

        result.converted_count.should eq(1)
        result.skipped_count.should eq(1)
      end
    end

    it "returns failure if content directory does not exist" do
      converter = Hwaro::Services::FrontmatterConverter.new("/nonexistent/path")
      result = converter.convert_to_yaml

      result.success.should be_false
      result.message.should contain("not found")
    end

    it "skips unfollowable symlinks instead of counting them as errors" do
      # Regression: `Dir.glob` hands a symlink cycle back as a plain path, so
      # `File.read` failed with ELOOP and the file landed in `error_count` —
      # `tool convert` reported failure (exit non-zero) on a content tree
      # `hwaro build` walks fine.
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post.md"), "+++\ntitle = \"Post\"\n+++\n\n# Post")
        File.symlink("loop.md", File.join(content_dir, "loop.md"))
        File.symlink("gone.md", File.join(content_dir, "dangling.md"))

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_yaml

        result.success.should be_true
        result.converted_count.should eq(1)
        result.error_count.should eq(0)
        File.read(File.join(content_dir, "post.md")).should start_with("---\n")
      end
    end
  end

  describe "#convert_to_toml" do
    it "rejects duplicated YAML scalar keys in nested mappings" do
      Dir.mktmpdir do |dir|
        file_path = File.join(dir, "post.md")
        content = <<-MARKDOWN
          ---
          title: Post
          extra:
            - name: First
              "name": Second
          ---

          Body
          MARKDOWN
        File.write(file_path, content)

        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        log = with_captured_log do
          {converter.convert_to_toml, converter.convert_to_json}.each do |result|
            result.success.should be_false
            result.content_error_count.should eq(1)
            File.read(file_path).should eq(content)
          end
        end
        log.should contain(%(Duplicate YAML key "name"))
      end
    end

    it "preserves explicit values that override merged YAML defaults" do
      Dir.mktmpdir do |dir|
        file_path = File.join(dir, "post.md")
        File.write(file_path, <<-MARKDOWN)
          ---
          title: Post
          defaults: &defaults
            name: Default
            status: Ready
          extra:
            <<: *defaults
            name: Override
          ---

          Body
          MARKDOWN

        Hwaro::Services::FrontmatterConverter.new(dir).convert_to_json.success.should be_true
        converted = File.read(file_path)
        finish = Hwaro::Utils::FrontmatterScanner.find_json_end(converted).not_nil!
        extra = JSON.parse(converted.byte_slice(0, finish))["extra"]
        extra["name"].as_s.should eq("Override")
        extra["status"].as_s.should eq("Ready")
      end
    end

    it "rejects duplicate JSON keys without rewriting the source" do
      Dir.mktmpdir do |dir|
        file_path = File.join(dir, "post.md")
        content = %({"extra":[{"name":"first","na\\u006de":"second"}]}\n\nBody\n)
        File.write(file_path, content)

        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        log = with_captured_log do
          {converter.convert_to_toml, converter.convert_to_yaml}.each do |result|
            result.success.should be_false
            result.content_error_count.should eq(1)
            File.read(file_path).should eq(content)
          end
        end
        log.should contain(%(Duplicate JSON key "name"))
      end
    end

    it "reports invalid JSON front matter as a content error" do
      Dir.mktmpdir do |dir|
        file_path = File.join(dir, "post.md")
        [%({"title": "Test"), %({"title": })].each do |content|
          File.write(file_path, content)
          result = Hwaro::Services::FrontmatterConverter.new(dir).convert_to_toml

          result.success.should be_false
          result.error_count.should eq(1)
          result.content_error_count.should eq(1)
          result.skipped_count.should eq(0)
          File.read(file_path).should eq(content)
        end
      end
    end

    it "converts YAML files in content directory to TOML" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "post1.md"), "---\ntitle: Post 1\n---\n\n# Post 1")
        File.write(File.join(content_dir, "post2.md"), "---\ntitle: Post 2\n---\n\n# Post 2")

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_toml

        result.success.should be_true
        result.converted_count.should eq(2)
        result.error_count.should eq(0)

        File.read(File.join(content_dir, "post1.md")).should start_with("+++\n")
        File.read(File.join(content_dir, "post2.md")).should start_with("+++\n")
      end
    end

    it "skips files already in TOML format" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "toml_post.md"), "+++\ntitle = \"Already TOML\"\n+++\n\n# Post")
        File.write(File.join(content_dir, "yaml_post.md"), "---\ntitle: YAML Post\n---\n\n# Post")

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_toml

        result.converted_count.should eq(1)
        result.skipped_count.should eq(1)
      end
    end

    it "returns failure if content directory does not exist" do
      converter = Hwaro::Services::FrontmatterConverter.new("/nonexistent/path")
      result = converter.convert_to_toml

      result.success.should be_false
      result.message.should contain("not found")
    end
  end

  describe "nested content files" do
    it "finds and converts files in subdirectories" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(File.join(content_dir, "blog"))
        FileUtils.mkdir_p(File.join(content_dir, "docs", "guides"))

        File.write(File.join(content_dir, "index.md"), "---\ntitle: Home\n---\n\nHome page")
        File.write(File.join(content_dir, "blog", "post.md"), "---\ntitle: Blog Post\n---\n\nPost content")
        File.write(File.join(content_dir, "docs", "guides", "intro.md"), "---\ntitle: Guide\n---\n\nGuide content")

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_toml

        result.success.should be_true
        result.converted_count.should eq(3)

        File.read(File.join(content_dir, "index.md")).should start_with("+++\n")
        File.read(File.join(content_dir, "blog", "post.md")).should start_with("+++\n")
        File.read(File.join(content_dir, "docs", "guides", "intro.md")).should start_with("+++\n")
      end
    end

    it "skips files without frontmatter" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        File.write(File.join(content_dir, "no_fm.md"), "# Just a heading\n\nNo frontmatter here.")
        File.write(File.join(content_dir, "has_fm.md"), "---\ntitle: Has FM\n---\n\n# Content")

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_toml

        result.converted_count.should eq(1)
        result.skipped_count.should eq(1)
      end
    end
  end

  describe "round-trip fidelity" do
    it "keeps the body's leading blank line after CRLF JSON front matter" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.md")
        File.write(path, "{\r\n \"title\": \"x\"\r\n}\r\n\n\nlead\n")
        Hwaro::Services::FrontmatterConverter.new(dir).convert_to_yaml.converted_count.should eq(1)
        File.read(path).should end_with("---\n\n\nlead\n")
      end
    end

    it "writes keys that read back unchanged (numeric-looking, dash-led, inf/nan, date)" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.md")
        File.write(path, "---\ntitle: x\n\"-dash\": 1\n\"0x1\": 2\n\"1_0\": 3\ninf: 4\n2024-01-01: v\n---\nb\n")
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        converter.convert_to_toml.converted_count.should eq(1)
        toml = TOML.parse(File.read(path).split("+++\n")[1])
        toml.keys.sort!.should eq(["-dash", "0x1", "1_0", "2024-01-01", "inf", "title"])
        converter.convert_to_yaml.converted_count.should eq(1)
        yaml = YAML.parse(File.read(path).split("---\n")[1])
        yaml.as_h.keys.map(&.as_s).sort!.should eq(["-dash", "0x1", "1_0", "2024-01-01", "inf", "title"])
      end
    end
  end

  describe "JSON conversions" do
    it "converts YAML file to JSON" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "---\ntitle: Hello\ndraft: false\ntags:\n  - a\n  - b\n---\n\n# Body")

        converter.convert_to_json.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should start_with("{")
        parsed = JSON.parse(converted[0, converted.index!("}\n") + 1])
        parsed["title"].as_s.should eq("Hello")
        parsed["draft"].as_bool.should be_false
        parsed["tags"].as_a.map(&.as_s).should eq(["a", "b"])
        converted.should contain("# Body")
      end
    end

    it "converts TOML file to JSON" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, "+++\ntitle = \"Hello\"\nweight = 5\n+++\n\n# Body")

        converter.convert_to_json.converted_count.should eq(1)

        converted = File.read(file_path)
        parsed = JSON.parse(converted[0, converted.index!("}\n") + 1])
        parsed["title"].as_s.should eq("Hello")
        parsed["weight"].as_i.should eq(5)
      end
    end

    it "converts JSON file to TOML" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, %({"title": "Hi", "draft": true}\n\n# Body))

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should start_with("+++\n")
        converted.should contain(%(title = "Hi"))
        converted.should contain("draft = true")
        converted.should contain("# Body")
      end
    end

    # TOML has no null. The oracle is the build itself: converting must not
    # change what `hwaro build` produces. A null `slug`/`title`/`image`
    # written as `""` became a SET value (`slug = ""` collided with the
    # section index and dropped the page), while a null CASCADABLE key
    # (`draft: ~`) still declares the key and blocks a section's
    # `[cascade]`, and a null extra/custom value is `""` to the build.
    it "keeps the build output identical when YAML/JSON nulls are converted to TOML" do
      build_site(
        %(title = "T"\nbase_url = "https://example.com"\n),
        content_files: {
          "notes/_index.md" => "+++\ntitle = \"Notes\"\n[cascade]\ndraft = true\n[cascade.extra]\ncolor = \"red\"\n+++\n",
          "notes/kept.md"   => "---\ntitle:\ndescription: ~\nslug:\nimage: ~\ndraft: ~\ndate: 2024-05-01T10:00:00Z\nextra:\n  color: ~\n  only: ~\n  links:\n    - name: one\n      url: ~\n---\nBody.\n",
          "notes/json.md"   => %({"title": null, "slug": null, "draft": null, "date": "2024-05-02T10:00:00Z", "extra": {"color": null}}\nJSON body.\n),
        },
        template_files: {
          "page.html"    => "{{ page.title }}|{{ page.description }}|{{ page.image }}|{{ page.draft }}|{{ page.extra.color }}|{{ page.extra.only }}|{{ page.extra.links | tojson }}",
          "section.html" => "{% for p in section.pages %}{{ p.url }}={{ p.title }};{% endfor %}",
          "index.html"   => "home",
        },
      ) do |dir|
        before = converter_build_tree(File.join(dir, "public"))
        before.keys.should contain("/notes/kept/index.html")

        result = Hwaro::Services::FrontmatterConverter.new("content").convert_to_toml
        result.error_count.should eq(0)
        File.read("content/notes/kept.md").should start_with("+++\n")
        File.read("content/notes/kept.md").should_not contain("slug")

        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public-after", drafts: false, minify: false, parallel: false,
          cache: false, highlight: false, verbose: false, profile: false, stream: false))

        converter_build_tree(File.join(dir, "public-after")).should eq(before)
      end
    end

    it "omits nulls only for non-cascadable known front-matter keys" do
      known = Hwaro::Content::Processors::Markdown::KNOWN_FRONT_MATTER_KEYS
      cascadable = Hwaro::Core::Build::Phases::ParseContent::CASCADABLE_KEYS
      Hwaro::Services::FrontmatterConverter::NULL_OMITTED_KEYS.should eq(known - cascadable)
    end

    # Same build decision for convert: prose between two thematic breaks is
    # not front matter, so it is left alone instead of failing the run.
    it "skips prose between thematic breaks instead of failing the run" do
      Dir.mktmpdir do |dir|
        file_path = File.join(dir, "hr-note.md")
        content = "---\n\n*Note*: imported from an old blog.\n\n---\n\nBody text here.\n"
        File.write(file_path, content)

        result = Hwaro::Services::FrontmatterConverter.new(dir).convert_to_toml
        result.success.should be_true
        result.error_count.should eq(0)
        result.skipped_count.should eq(1)
        File.read(file_path).should eq(content)
      end
    end

    it "converts JSON file to YAML" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        File.write(file_path, %({"title": "Hi", "tags": ["x", "y"]}\n\n# Body))

        converter.convert_to_yaml.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should start_with("---\n")
        converted.should contain("title:")
        converted.should contain("Hi")
        converted.should contain("# Body")
      end
    end

    it "skips JSON files already in target JSON format" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")
        original = %({"title": "Hi"}\n\n# Body)
        File.write(file_path, original)

        converter.convert_to_json.converted_count.should eq(0)
        File.read(file_path).should eq(original)
      end
    end

    it "convert_to_json converts a mixed directory" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)
        File.write(File.join(content_dir, "a.md"), "+++\ntitle = \"A\"\n+++\n\n# A")
        File.write(File.join(content_dir, "b.md"), "---\ntitle: B\n---\n\n# B")
        File.write(File.join(content_dir, "c.md"), %({"title": "C"}\n\n# C))

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)
        result = converter.convert_to_json

        result.success.should be_true
        result.converted_count.should eq(2)
        result.skipped_count.should eq(1)
      end
    end
  end

  describe "round-trip conversion" do
    it "preserves data through YAML -> TOML -> YAML" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")

        original_body = "\n# Test Post\n\nSome content here.\n"
        File.write(file_path, "---\ntitle: Round Trip\ndraft: true\n---\n#{original_body}")

        # YAML -> TOML
        converter.convert_to_toml
        intermediate = File.read(file_path)
        intermediate.should start_with("+++\n")
        intermediate.should contain("title = \"Round Trip\"")
        intermediate.should contain("draft = true")

        # TOML -> YAML
        converter.convert_to_yaml
        final = File.read(file_path)
        final.should start_with("---\n")
        final.should contain("Round Trip")
        final.should contain("draft: true")
        final.should contain(original_body)
      end
    end

    # Regression: the close-delimiter regex `\s*$\n?` greedily ate two
    # trailing newlines, so a blank line between the front matter and the
    # body was silently dropped on every conversion. Round-tripping a
    # well-formatted file would visibly change its whitespace.
    it "preserves the blank line between front matter and body on round-trip" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "spaced.md")
        original = "+++\ntitle = \"Spaced\"\n+++\n\nFirst paragraph.\n"
        File.write(file_path, original)

        converter.convert_to_yaml.converted_count.should eq(1)
        intermediate = File.read(file_path)
        # YAML auto-decides quoting; what matters is the blank line is preserved
        # between the closing `---` and the first body paragraph.
        intermediate.should contain("---\n\nFirst paragraph.\n")

        converter.convert_to_toml.converted_count.should eq(1)
        File.read(file_path).should eq(original)
      end
    end

    # When the author didn't include a blank line, conversion must not add
    # one either — otherwise a "fix" would still drift formatting.
    it "does not invent a blank line that wasn't there" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "tight.md")
        original = "+++\ntitle = \"Tight\"\n+++\nFirst paragraph.\n"
        File.write(file_path, original)

        converter.convert_to_yaml.converted_count.should eq(1)
        converter.convert_to_toml.converted_count.should eq(1)
        File.read(file_path).should eq(original)
      end
    end

    it "preserves data through JSON -> TOML -> YAML -> JSON" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "test.md")

        original_body = "\n# Trip\n\nBody paragraph.\n"
        File.write(file_path, %({"title": "Round Trip", "draft": true, "weight": 5, "tags": ["a", "b"]}\n#{original_body}))

        # JSON -> TOML
        converter.convert_to_toml.converted_count.should eq(1)
        File.read(file_path).should start_with("+++\n")

        # TOML -> YAML
        converter.convert_to_yaml.converted_count.should eq(1)
        File.read(file_path).should start_with("---\n")

        # YAML -> JSON
        converter.convert_to_json.converted_count.should eq(1)
        final = File.read(file_path)
        final.should start_with("{")

        end_idx = final.index!("}\n") + 1
        parsed = JSON.parse(final[0, end_idx])
        parsed["title"].as_s.should eq("Round Trip")
        parsed["draft"].as_bool.should be_true
        parsed["weight"].as_i.should eq(5)
        parsed["tags"].as_a.map(&.as_s).should eq(["a", "b"])
        final.should contain(original_body)
      end
    end
  end

  describe "error handling" do
    it "handles file write errors gracefully" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "readonly.md")

        # Create a file with YAML frontmatter
        File.write(file_path, "---\ntitle: Test\n---\n\nContent")

        # Make it read-only
        File.chmod(file_path, 0o400)

        begin
          # Attempt to convert to TOML
          result = converter.convert_to_toml.converted_count == 1
          result.should be_false
        ensure
          # Restore permissions so it can be cleaned up
          File.chmod(file_path, 0o600)
        end
      end
    end

    it "reports errors correctly in batch conversion" do
      Dir.mktmpdir do |dir|
        content_dir = File.join(dir, "content")
        FileUtils.mkdir_p(content_dir)

        # Create one good file
        good_file = File.join(content_dir, "good.md")
        File.write(good_file, "---\ntitle: Good\n---\n\nGood content")

        # Create one bad file (read-only)
        bad_file = File.join(content_dir, "bad.md")
        File.write(bad_file, "---\ntitle: Bad\n---\n\nBad content")
        File.chmod(bad_file, 0o400)

        converter = Hwaro::Services::FrontmatterConverter.new(content_dir)

        begin
          result = converter.convert_to_toml

          result.success.should be_false
          result.converted_count.should eq(1) # The good file
          result.error_count.should eq(1)     # The bad file
        ensure
          File.chmod(bad_file, 0o600)
        end
      end
    end
  end
  describe "nested structure support" do
    it "converts nested YAML maps to TOML tables" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "nested.md")

        yaml_content = <<-YAML
          title: Nested Test
          owner:
            name: John Doe
            details:
              age: 30
              city: New York
          YAML
        File.write(file_path, "---\n#{yaml_content}\n---\n\nContent")

        result = converter.convert_to_toml.converted_count == 1
        result.should be_true

        converted = File.read(file_path)

        # Parse the result to verify validity
        toml_content = converted.match(/\+\+\+\n(.*?)\n\+\+\+/m).try(&.[1])
        toml_content.should_not be_nil

        toml = TOML.parse(toml_content.not_nil!)
        toml["owner"]["name"].as_s.should eq("John Doe")
        toml["owner"]["details"]["age"].as_i.should eq(30)
        toml["owner"]["details"]["city"].as_s.should eq("New York")
      end
    end

    it "converts array of maps to TOML array of tables" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "array_tables.md")

        yaml_content = <<-YAML
          title: Array Tables
          servers:
            - name: alpha
              ip: 10.0.0.1
            - name: beta
              ip: 10.0.0.2
          YAML
        File.write(file_path, "---\n#{yaml_content}\n---\n\nContent")

        result = converter.convert_to_toml.converted_count == 1
        result.should be_true

        converted = File.read(file_path)

        toml_content = converted.match(/\+\+\+\n(.*?)\n\+\+\+/m).try(&.[1])
        toml_content.should_not be_nil

        toml = TOML.parse(toml_content.not_nil!)
        servers = toml["servers"].as_a
        servers.size.should eq(2)
        servers[0]["name"].as_s.should eq("alpha")
        servers[0]["ip"].as_s.should eq("10.0.0.1")
        servers[1]["name"].as_s.should eq("beta")
      end
    end
  end
end

describe Hwaro::Services::FrontmatterFormat do
  it "has YAML variant" do
    Hwaro::Services::FrontmatterFormat::YAML.should_not be_nil
  end

  it "has TOML variant" do
    Hwaro::Services::FrontmatterFormat::TOML.should_not be_nil
  end

  it "has JSON variant" do
    Hwaro::Services::FrontmatterFormat::JSON.should_not be_nil
  end

  it "has Unknown variant" do
    Hwaro::Services::FrontmatterFormat::Unknown.should_not be_nil
  end
end

describe Hwaro::Services::ConversionResult do
  it "has default values" do
    result = Hwaro::Services::ConversionResult.new
    result.success.should be_true
    result.message.should eq("")
    result.converted_count.should eq(0)
    result.skipped_count.should eq(0)
    result.error_count.should eq(0)
  end

  it "accepts custom values" do
    result = Hwaro::Services::ConversionResult.new(
      success: false,
      message: "Something failed",
      converted_count: 5,
      skipped_count: 3,
      error_count: 1
    )
    result.success.should be_false
    result.message.should eq("Something failed")
    result.converted_count.should eq(5)
    result.skipped_count.should eq(3)
    result.error_count.should eq(1)
  end

  describe ".serialize_time" do
    # A TOML/YAML local date (e.g. `2026-05-20`) parses to midnight in the local
    # zone. Forcing it through `to_rfc3339` (UTC) rolls the day back in any
    # positive-offset zone; these cases must keep the calendar day regardless of
    # the zone the value was parsed in.
    it "keeps the calendar day for a fixed positive-offset midnight (no UTC rollback)" do
      # A FIXED-offset midnight is a genuine timestamp, not a local date, so
      # collapsing it to a bare `2026-05-20` silently shifted the instant.
      # The calendar day is still preserved — via the offset, not by
      # discarding it.
      time = Time.local(2026, 5, 20, 0, 0, 0, location: Time::Location.fixed(9 * 3600))
      Hwaro::Services::FrontmatterConverter.serialize_time(time).should eq("2026-05-20T00:00:00+09:00")
    end

    it "keeps the calendar day for a local-zone midnight (a parsed local date)" do
      time = Time.local(2026, 5, 20)
      Hwaro::Services::FrontmatterConverter.serialize_time(time).should eq("2026-05-20")
    end

    it "emits a bare date for a UTC midnight (no spurious time component)" do
      time = Time.utc(2026, 5, 20, 0, 0, 0)
      Hwaro::Services::FrontmatterConverter.serialize_time(time).should eq("2026-05-20")
    end

    it "keeps the calendar day for a fixed negative-offset midnight" do
      time = Time.local(2026, 5, 20, 0, 0, 0, location: Time::Location.fixed(-5 * 3600))
      Hwaro::Services::FrontmatterConverter.serialize_time(time).should eq("2026-05-20T00:00:00-05:00")
    end

    it "preserves genuine timestamps as RFC 3339" do
      time = Time.utc(2026, 5, 20, 1, 30, 0)
      Hwaro::Services::FrontmatterConverter.serialize_time(time).should eq("2026-05-20T01:30:00Z")
    end
  end

  describe "date round-trip" do
    # Regression: converting a file's frontmatter format must not shift a
    # date-only value by a day or graft a spurious time onto it.
    it "preserves a TOML local date when converting to YAML" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "post.md")
        File.write(file_path, "+++\ntitle = \"Post\"\ndate = 2026-05-20\n+++\n\n# Content")

        converter.convert_to_yaml.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should contain("2026-05-20")
        converted.should_not contain("2026-05-20T") # no time-of-day grafted on
        converted.should_not contain("2026-05-19")  # no day rollback
      end
    end

    it "preserves a TOML local date when converting to JSON" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "post.md")
        File.write(file_path, "+++\ntitle = \"Post\"\ndate = 2026-05-20\n+++\n\n# Content")

        converter.convert_to_json.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should contain("\"date\": \"2026-05-20\"")
        converted.should_not contain("2026-05-19")
      end
    end

    it "preserves the authored offset of a YAML timestamp when converting to TOML" do
      # Regression: `to_rfc3339` converted `08:00+09:00` to the *previous
      # day's* `23:00Z`, silently changing the post's calendar date.
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "post.md")
        File.write(file_path, "---\ntitle: Post\ndate: 2026-07-01T08:00:00+09:00\n---\n\nContent")

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should contain("2026-07-01T08:00:00+09:00")
        converted.should_not contain("2026-06-30")
      end
    end

    # Regression: a zone-less date-time was written with the converting
    # machine's offset (`2024-01-02T03:04:05+09:00`), pinning that zone.
    it "keeps a local date-time zone-less in every target format" do
      saved = Time::Location.local
      Time::Location.local = Time::Location.load("Asia/Seoul")
      begin
        Dir.mktmpdir do |dir|
          converter = Hwaro::Services::FrontmatterConverter.new(dir)
          file_path = File.join(dir, "post.md")
          File.write(file_path, "+++\ntitle = \"Post\"\nupdated = 2024-01-02T03:04:05.5\nz = 2024-01-02T03:04:05Z\n+++\n\nContent")

          converter.convert_to_yaml.converted_count.should eq(1)
          File.read(file_path).should contain(%(updated: "2024-01-02T03:04:05.500"\n))
          converter.convert_to_json.converted_count.should eq(1)
          File.read(file_path).should contain(%("updated": "2024-01-02T03:04:05.500"))
          converter.convert_to_toml.converted_count.should eq(1)
          File.read(file_path).should contain(%(updated = "2024-01-02T03:04:05.500"\n))
          File.read(file_path).should contain(%(z = "2024-01-02T03:04:05Z"\n))
        end
        Dir.mktmpdir do |dir|
          converter = Hwaro::Services::FrontmatterConverter.new(dir)
          file_path = File.join(dir, "post.md")
          File.write(file_path, "---\ntitle: Post\nupdated: 2024-01-02T03:04:05\n---\n\nContent")
          converter.convert_to_toml.converted_count.should eq(1)
          File.read(file_path).should contain("updated = 2024-01-02T03:04:05\n")
        end
      ensure
        Time::Location.local = saved
      end
    end
  end

  # Regression: a YAML `!!binary` value was written as `"Bytes[104, …]"`.
  it "writes a YAML binary value as its base64 text" do
    {"to_toml" => %(k = "aGVsbG8="\n), "to_json" => %("k": "aGVsbG8=")}.each do |target, expected|
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "post.md")
        File.write(file_path, "---\ntitle: Post\nk: !!binary aGVsbG8=\n---\n\nContent")
        result = target == "to_toml" ? converter.convert_to_toml : converter.convert_to_json
        result.converted_count.should eq(1)
        File.read(file_path).should contain(expected)
      end
    end
  end
  describe "non-frontmatter leading blocks" do
    # Regression: a document whose first lines form a `---` … `---` pair that
    # is NOT a mapping (horizontal rule + prose, a list, an unclosed rule) was
    # "converted" by replacing the block with empty frontmatter — silently
    # deleting the author's content.
    it "skips a horizontal-rule pair without touching the file" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "hr.md")
        original = "---\nIntro paragraph between two rules.\n---\n\nRest of document.\n"
        File.write(file_path, original)

        converter.convert_to_toml.converted_count.should eq(0)
        File.read(file_path).should eq(original)

        result = converter.convert_to_toml
        result.success.should be_true
        result.skipped_count.should eq(1)
        result.error_count.should eq(0)
        File.read(file_path).should eq(original)
      end
    end

    it "skips a list-shaped leading block without destroying it" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "list.md")
        original = "---\n- a\n- b\n---\n\nBody.\n"
        File.write(file_path, original)

        result = converter.convert_to_json
        result.success.should be_true
        result.error_count.should eq(0)
        File.read(file_path).should eq(original)
      end
    end

    it "skips a lone leading rule with no closing delimiter (no error exit)" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "lone.md")
        original = "---\n\nJust a thematic break at the top.\n"
        File.write(file_path, original)

        result = converter.convert_to_toml
        result.success.should be_true
        result.error_count.should eq(0)
        File.read(file_path).should eq(original)
      end
    end

    it "does not mistake a leading shortcode brace block for JSON frontmatter" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "shortcode.md")
        original = "{{< figure src=\"x.png\" >}}\n\nBody text.\n"
        File.write(file_path, original)

        converter.detect_format(original).should eq(Hwaro::Services::FrontmatterFormat::Unknown)

        result = converter.convert_to_yaml
        result.success.should be_true
        result.error_count.should eq(0)
        File.read(file_path).should eq(original)
      end
    end
  end

  describe "TOML value emission" do
    it "emits non-finite floats as TOML inf/nan and reparses cleanly" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "floats.md")
        File.write(file_path, "---\ntitle: F\nscore: .inf\npenalty: -.inf\nmiss: .nan\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should contain("score = inf")
        converted.should contain("penalty = -inf")
        converted.should contain("miss = nan")
        fm = converted.match!(/\A\+\+\+\n(.*?)\+\+\+/m)[1]
        TOML.parse(fm)["score"].raw.as(Float64).infinite?.should eq(1)
      end
    end

    # This in-place rewrite must never hand the next build front matter hwaro
    # can no longer read: Int64::MIN once failed to reparse (and the whole
    # front matter, `draft` included, with it). The reader takes it now, so it
    # is written as the integer it is.
    it "keeps a draft readable after converting an Int64::MIN value" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "min.md")
        File.write(file_path, "---\ntitle: D\ndraft: true\noffset: -9223372036854775808\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        fm = converted.match!(/\A\+\+\+\n(.*?)\+\+\+/m)[1]
        parsed = TOML.parse(fm)
        parsed["draft"].raw.should be_true
        parsed["offset"].raw.should eq(Int64::MIN)
      end
    end

    # Regression: mixed arrays were coerced to one type (toml.cr once refused
    # them), so the converted page rendered differently: `[1, 2.5]` became
    # `[1.0, 2.5]` and `[1, "two"]` became strings.
    it "keeps mixed-type arrays as written" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "mixed.md")
        File.write(file_path, "---\ntitle: M\nstuff:\n  - 1\n  - two\nratio:\n  - 9223372036854775807\n  - 2.5\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        fm = converted.match!(/\A\+\+\+\n(.*?)\+\+\+/m)[1]
        parsed = TOML.parse(fm)
        parsed["stuff"].raw.as(Array).map(&.as(TOML::Any).raw).should eq([1_i64, "two"])
        parsed["ratio"].raw.as(Array).map(&.as(TOML::Any).raw).should eq([Int64::MAX, 2.5])
      end
    end

    it "emits maps nested inside arrays as inline tables" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "inline.md")
        # An array OF arrays: the inner array is homogeneous, so its map member
        # can keep inline-table form and still reparse.
        File.write(file_path, "---\ntitle: I\ngroups:\n  - - name: home\n      url: /\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        converted.should contain("{name = \"home\", url = \"/\"}")
        fm = converted.match!(/\A\+\+\+\n(.*?)\+\+\+/m)[1]
        TOML.parse(fm)["groups"].as_a.first.as_a.first.as_h["name"].should eq("home")
      end
    end

    # A map mixed with a scalar stays an inline table: `["plain", {…}]` is
    # valid TOML 1.0, and the bundled reader takes it back.
    it "keeps a map mixed with a scalar as an inline table" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "mixed_inline.md")
        File.write(file_path, "---\ntitle: I\nlinks:\n  - name: home\n    url: /\n  - plain\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)

        fm = File.read(file_path).match!(/\A\+\+\+\n(.*?)\+\+\+/m)[1]
        links = TOML.parse(fm)["links"].as_a
        links.size.should eq(2)
        links.last.should eq("plain")
        links.first.as_h["name"].should eq("home")
      end
    end

    it "keeps an empty table's key instead of dropping it" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "empty.md")
        File.write(file_path, "---\ntitle: E\nextra: {}\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)
        File.read(file_path).should contain("[extra]")
      end
    end

    # A conversion that failed to PARSE reported a bare
    # "Failed to convert: <file>" and nothing else, while `hwaro build` and
    # `hwaro tool validate` both named the same error for the same file.
    # The per-format converters swallowed the reason into Logger.debug.
    it "names the parse error that made a conversion fail" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "mixed.md")
        # Whatever the cause, the author has to be told what it was.
        File.write(file_path, "+++\ntitle = \"T\"\nmixed = [\"a\" 1]\n+++\n\nBody")

        captured = IO::Memory.new
        previous = Hwaro::Logger.err_io
        Hwaro::Logger.err_io = captured
        begin
          converter.convert_to_yaml.converted_count.should eq(0)
        ensure
          Hwaro::Logger.err_io = previous
        end

        reported = captured.to_s
        reported.should contain("Failed to convert")
        reported.should contain("mixed.md")
        reported.should contain("expected ',', ']' or newline")
      end
    end

    it "escapes control characters with TOML-legal sequences" do
      Dir.mktmpdir do |dir|
        converter = Hwaro::Services::FrontmatterConverter.new(dir)
        file_path = File.join(dir, "ctrl.md")
        File.write(file_path, "---\ntitle: \"ding\\a dong\"\n---\n\nBody")

        converter.convert_to_toml.converted_count.should eq(1)

        converted = File.read(file_path)
        fm = converted.match!(/\A\+\+\+\n(.*?)\+\+\+/m)[1]
        TOML.parse(fm)["title"].raw.as(String).should contain("ding")
      end
    end
  end
end
