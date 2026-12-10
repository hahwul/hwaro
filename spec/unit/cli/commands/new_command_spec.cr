require "../../../spec_helper"
require "../../../../src/cli/commands/new_command"

describe Hwaro::CLI::Commands::NewCommand do
  describe "#parse_options" do
    it "parses path argument" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["posts/hello.md"])
      options.path.should eq("posts/hello.md")
    end

    it "parses title flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["--title", "Hello World"])
      options.title.should eq("Hello World")

      options, _json = cmd.parse_options(["-t", "My Title"])
      options.title.should eq("My Title")
    end

    it "parses archetype flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["--archetype", "blog"])
      options.archetype.should eq("blog")

      options, _json = cmd.parse_options(["-a", "news"])
      options.archetype.should eq("news")
    end

    it "parses combinations of flags and arguments" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["posts/new.md", "--title", "New Post", "-a", "blog"])

      options.path.should eq("posts/new.md")
      options.title.should eq("New Post")
      options.archetype.should eq("blog")
    end

    it "parses --date flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md", "--date", "2026-03-22"])
      options.date.should eq("2026-03-22")
    end

    it "parses --draft flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md", "--draft"])
      options.draft.should be_true
    end

    it "defaults draft to nil (auto-detect)" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md"])
      options.draft.should be_nil
    end

    it "parses --tags flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md", "--tags", "go,web,api"])
      options.tags.should eq(["go", "web", "api"])
    end

    it "parses --tags with spaces" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md", "--tags", "go, web, api"])
      options.tags.should eq(["go", "web", "api"])
    end

    it "defaults tags to empty" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md"])
      options.tags.should be_empty
    end

    it "parses --section flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["post.md", "--section", "blog"])
      options.section.should eq("blog")

      options, _json = cmd.parse_options(["post.md", "-s", "docs"])
      options.section.should eq("docs")
    end

    it "handles empty arguments" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options([] of String)

      options.path.should be_nil
      options.title.should be_nil
      options.archetype.should be_nil
      options.date.should be_nil
      options.draft.should be_nil
      options.tags.should be_empty
      options.section.should be_nil
    end

    it "raises on unknown flags" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      expect_raises(OptionParser::InvalidOption) do
        cmd.parse_options(["--unknown"])
      end
    end

    it "defaults bundle to nil (fall back to archetype/config)" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _ = cmd.parse_options(["post.md"])
      options.bundle.should be_nil
    end

    it "parses --bundle as true and --no-bundle as false" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _ = cmd.parse_options(["post.md", "--bundle"])
      options.bundle.should be_true

      options, _ = cmd.parse_options(["post.md", "--no-bundle"])
      options.bundle.should be_false
    end

    it "parses --json flag" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      _, json_output = cmd.parse_options(["post.md", "--json"])
      json_output.should be_true

      _, json_output = cmd.parse_options(["post.md"])
      json_output.should be_false
    end

    it "raises on extra positional arguments instead of silently dropping them" do
      # `hwaro new post.md --title My Post` (unquoted title) used to scaffold
      # `post.md` and silently discard `Post` — now it's a classified error.
      cmd = Hwaro::CLI::Commands::NewCommand.new
      err = expect_raises(Hwaro::HwaroError) do
        cmd.parse_options(["a.md", "b.md"])
      end
      err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
      (err.message || "").should contain("b.md")
    end

    it "accepts a leading-dash path after `--`" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      options, _json = cmd.parse_options(["--", "-dash.md"])
      options.path.should eq("-dash.md")
    end

    it "still reports unknown flags as invalid options, not extra arguments" do
      cmd = Hwaro::CLI::Commands::NewCommand.new
      expect_raises(OptionParser::InvalidOption) do
        cmd.parse_options(["--bogus", "x.md"])
      end
    end
  end

  # A malformed `config.toml` must surface as the same classified
  # HWARO_E_CONFIG error that every other command raises. Silently falling
  # back to defaults would hide user typos from `hwaro new`.
  describe "#run with malformed config" do
    it "raises HwaroError(HWARO_E_CONFIG) when config.toml is broken" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", "this = = broken\n")
          FileUtils.mkdir_p("content/drafts")

          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["post.md", "-t", "Hello"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
        end
      end
    end
  end

  # `hwaro new` must refuse to run outside a Hwaro project — otherwise a
  # mis-typed `cd` would silently scatter `content/…` files in arbitrary
  # directories. Same contract as `hwaro build`.
  describe "#run outside a Hwaro project" do
    it "raises HwaroError(HWARO_E_CONFIG) when config.toml is missing" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["post.md", "-t", "Hello"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
          (err.message || "").should contain("config.toml not found")
          # Crucially, nothing was written.
          Dir.exists?(File.join(dir, "content")).should be_false
        end
      end
    end
  end

  # Path-shape validation happens at the CLI boundary so each bad path
  # surfaces as a classified usage error (exit 2, JSON payload if --json).
  # The Creator class itself is tested more thoroughly in creator_spec.cr.
  describe "#run path validation" do
    it "rejects `..`-escaping paths with HWARO_E_USAGE" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["../escaped.md", "-t", "X"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
          err.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
          (err.message || "").should contain("escapes the content/ directory")

          # Nothing should have been written anywhere.
          File.exists?(File.join(dir, "escaped.md")).should be_false
          File.exists?("escaped.md").should be_false
        end
      end
    end

    it "rejects absolute paths with HWARO_E_USAGE" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["/tmp/hwaro-evil.md", "-t", "X"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
          (err.message || "").should contain("Absolute path")

          File.exists?("/tmp/hwaro-evil.md").should be_false
          File.exists?("content/tmp/hwaro-evil.md").should be_false
        end
      end
    end

    it "rejects empty path with HWARO_E_USAGE" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["", "-t", "X"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
          (err.message || "").should contain("missing <path>")
        end
      end
    end

    it "rejects `..`-escaping --section with HWARO_E_USAGE" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          # Benign path arg isolates the --section guard (the section
          # validate_and_normalize_path! block).
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["post.md", "--section", "../escape"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)

          # `--section ..` must not write a file outside content/.
          File.exists?(File.join(dir, "escape", "post.md")).should be_false
          File.exists?("escape/post.md").should be_false
        end
      end
    end

    it "sanitizes a URL-unsafe --section to a safe on-disk directory" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          Hwaro::CLI::Commands::NewCommand.new.run(["post.md", "--section", "my section!"])

          # The space/`!` are rewritten before the section becomes a directory,
          # so the file lands under a sanitized dir, not a literal "my section!".
          Dir.exists?("content/my section!").should be_false
          File.exists?("content/my-section/post.md").should be_true
        end
      end
    end

    it "normalizes double slashes in the input path" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          Hwaro::CLI::Commands::NewCommand.new.run(["posts//slashy.md", "-t", "Slashy"])

          # Canonical path on disk.
          File.exists?("content/posts/slashy.md").should be_true
          # No phantom dir from the stray slash.
          Dir.exists?("content/posts/").should be_true
          Dir.children("content/posts").includes?("").should be_false
        end
      end
    end

    it "rejects paths whose sanitized form would synthesize `..` (no file escapes content/)" do
      # `.>.` is not `..`, so it survived the first structural validation —
      # but sanitizing `>` → `-` and collapsing hyphens against dots turned it
      # into `..`, and the file landed OUTSIDE the project directory.
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["posts/.>./.>./.>./evil.md", "-t", "X"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)

          File.exists?(File.join(dir, "evil.md")).should be_false
          File.exists?(File.join(dir, "..", "evil.md")).should be_false
        end
      end
    end

    it "rejects a path that sanitizes to a hidden filename" do
      # `!.md` sanitizes to `.md` — a dotfile the build's glob never sees.
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          err = expect_raises(Hwaro::HwaroError) do
            Hwaro::CLI::Commands::NewCommand.new.run(["!.md", "-t", "X"])
          end
          err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
          (err.message || "").should contain("hidden segment")
          File.exists?("content/.md").should be_false
        end
      end
    end

    it "normalizes a case-variant .MD extension instead of double-suffixing" do
      # `Foo.MD` slipped past every `ends_with?(".md")` heuristic and
      # scaffolded `Foo.MD.md`.
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "T"\nbase_url = ""\n))
          FileUtils.mkdir_p("content")
          Hwaro::CLI::Commands::NewCommand.new.run(["Foo.MD", "-t", "T"])

          File.exists?("content/Foo.md").should be_true
          File.exists?("content/Foo.MD.md").should be_false
        end
      end
    end
  end
end

describe "hwaro new with a content schema" do
  it "combines archetype values, explicit fields and defaults in each front-matter dialect" do
    {
      "+++\nauthor = \"Mina\"\nstatus = \"draft\"\n+++",
      "---\nauthor: Mina\nstatus: draft\n---",
      %({"author":"Mina","status":"draft"}),
    }.each do |header|
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", <<-TOML)
            [[content.schema]]
            sections = ["posts"]
            strict = true

            [content.schema.fields.author]
            type = "string"
            required = true

            [content.schema.fields.status]
            type = "string"
            enum = ["draft", "ready"]

            [content.schema.fields."extra.featured"]
            type = "bool"
            default = false

            [content.schema.fields."extra.rating"]
            type = "int"
            min = 1
            max = 5
            required = true

            [content.schema.fields.metadata]
            type = "table"
            TOML
          Dir.mkdir("archetypes")
          body = "\n\n본문 {example}\n"
          File.write("archetypes/posts.md", header + "\n" + body)

          Hwaro::CLI::Commands::NewCommand.new.run([
            "posts/note", "--bundle", "--field", "status=ready",
            "--field", "extra.rating=3", "--field", %q(metadata={"key":"null","items":["a","b"]}),
          ])

          source = File.read("content/posts/note/index.md")
          source.ends_with?(body).should be_true
          Hwaro::Utils::FrontmatterScanner.detect(source).not_nil![0].should eq(
            Hwaro::Utils::FrontmatterScanner.detect(header + "\n").not_nil![0]
          )
          parsed = Hwaro::Processor::Markdown.parse(source)
          parsed[:extra]["author"].should eq("Mina")
          parsed[:extra]["status"].should eq("ready")
          parsed[:extra]["featured"].should be_false
          parsed[:extra]["rating"].should eq(3_i64)
          metadata = parsed[:extra]["metadata"].as(Hash(String, Hwaro::Models::ExtraValue))
          metadata["key"].should eq("null")
          metadata["items"].should eq(["a", "b"])
        end
      end
    end
  end

  it "overrides archetype taxonomy terms with an explicit schema field" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[taxonomies]]
          name = "genres"

          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.genres]
          type = "array"
          [content.schema.fields.categories]
          type = "array"
          TOML
        Dir.mkdir("archetypes")
        File.write("archetypes/posts.md", <<-MD)
          +++
          [taxonomies]
          genres = ["fiction"]
          categories = ["original"]
          topics = ["books"]
          +++
          MD

        Hwaro::CLI::Commands::NewCommand.new.run([
          "posts/note",
          "--field", %q(genres=["history"]),
          "--field", %q(categories=["updated"]),
        ])

        parsed = Hwaro::Processor::Markdown.parse(File.read("content/posts/note.md"))
        parsed[:taxonomies]["genres"].should eq(["history"])
        parsed[:taxonomies]["categories"].should eq(["updated"])
        parsed[:taxonomies]["topics"].should eq(["books"])
      end
    end
  end

  it "accepts cascaded required fields from the translation's ancestors" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          default_language = "en"
          [languages.en]
          language_name = "English"
          [languages.ko]
          language_name = "한국어"

          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields."extra.editor"]
          type = "string"
          enum = ["한국어"]
          required = true
          TOML
        FileUtils.mkdir_p("content/posts")
        File.write("content/posts/_index.md", "+++\n[cascade.extra]\neditor = \"English\"\n+++\n")
        File.write("content/posts/_index.ko.markdown", "+++\n[cascade.extra]\neditor = \"한국어\"\n+++\n")
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/note.ko.md", "--bundle"])
        File.exists?("content/posts/note/index.ko.md").should be_true
      end
    end
  end

  it "reports missing or invalid fields before creating a directory" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.rating]
          type = "int"
          required = true
          min = 1
          TOML

        error = expect_raises(Hwaro::HwaroError, /rating.*required but missing/) do
          Hwaro::CLI::Commands::NewCommand.new.run(["posts/note", "--bundle"])
        end
        error.hint.to_s.should contain("--field KEY=VALUE")
        expect_raises(Hwaro::HwaroError, /rating.*less than the minimum/) do
          Hwaro::CLI::Commands::NewCommand.new.run(["posts/note", "--bundle", "--field", "rating=0"])
        end

        Dir.mkdir("archetypes")
        File.write("archetypes/posts.md", %(+++\nrating = "three"\n+++\n))
        expect_raises(Hwaro::HwaroError, /rating.*expected int/) do
          Hwaro::CLI::Commands::NewCommand.new.run(["posts/note", "--bundle"])
        end
        Dir.exists?("content").should be_false
      end
    end
  end

  it "prompts for an enum and retries invalid typed input, with no write on EOF" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.status]
          type = "string"
          enum = ["review", "ready"]
          required = true
          [content.schema.fields.rating]
          type = "int"
          min = 1
          required = true
          TOML
        saved_input = Hwaro::CLI::Prompt.input
        Hwaro::CLI::Prompt.interactive = true
        begin
          Hwaro::CLI::Prompt.input = IO::Memory.new("2\n")
          log = with_captured_log { Hwaro::CLI::Commands::NewCommand.new.run(["posts/cancelled"]) }
          log.should contain("Cancelled.")
          Dir.exists?("content").should be_false

          Hwaro::CLI::Prompt.input = IO::Memory.new("2\n0\n5\n")
          log = with_captured_log { Hwaro::CLI::Commands::NewCommand.new.run(["posts/note"]) }
          log.should contain("rating: 0 is less than the minimum 1")
          parsed = Hwaro::Processor::Markdown.parse(File.read("content/posts/note.md"))
          parsed[:extra]["status"].should eq("ready")
          parsed[:extra]["rating"].should eq(5_i64)
        ensure
          Hwaro::CLI::Prompt.input = saved_input
          Hwaro::CLI::Prompt.interactive = nil
        end
      end
    end
  end
end

describe "schema-aware creation metadata preservation" do
  it "keeps TOML timestamps and the effective order of extra values" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields."extra.author"]
          type = "string"
          enum = ["outer"]
          [content.schema.fields."extra.enabled"]
          type = "bool"
          default = false
          TOML
        Dir.mkdir("archetypes")
        File.write("archetypes/posts.md", <<-MD)
          +++
          date = 2030-01-01T00:00:00Z
          updated = 2030-01-01T00:00:00+09:00
          extra = {author = "inner"}
          author = "outer"
          +++

          Body
          MD
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/note"])
        path = "content/posts/note.md"
        source = File.read(path)
        parsed = Hwaro::Processor::Markdown.parse(source, path)
        parsed[:date].should eq(Time.utc(2030, 1, 1))
        parsed[:updated].not_nil!.to_s("%Y-%m-%dT%H:%M:%S%:z").should eq("2030-01-01T00:00:00+09:00")
        parsed[:extra]["author"].should eq("outer")
        parsed[:extra]["enabled"].should be_false
        data = TOML.parse(Hwaro::Utils::FrontmatterScanner.detect(source).not_nil![1])
        data["date"].raw.should be_a(Time)
      end
    end
  end

  it "preserves aliased YAML and times when updating an effective extra value" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields."extra.author"]
          type = "string"
          TOML
        Dir.mkdir("archetypes")
        File.write("archetypes/posts.md", <<-MD)
          ---
          date: 2030-01-01T00:00:00+09:00
          settings: &common
            author: original
          extra: *common
          author: shadow
          ---

          Body
          MD
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/note", "--field", "extra.author=updated"])
        path = "content/posts/note.md"
        parsed = Hwaro::Processor::Markdown.parse(File.read(path), path)
        parsed[:extra]["author"].should eq("updated")
        parsed[:extra]["settings"].as(Hash(String, Hwaro::Models::ExtraValue))["author"].should eq("original")
        parsed[:date].should eq(Time.utc(2029, 12, 31, 15))
        parsed[:date].not_nil!.to_s("%Y-%m-%dT%H:%M:%S%:z").should eq("2030-01-01T00:00:00+09:00")
      end
    end
  end

  it "keeps YAML date keys with different instants during a schema edit" do
    previous = Time::Location.local
    Time::Location.local = Time::Location.fixed(9 * 3600)
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.editor]
          type = "string"
          TOML
        Dir.mkdir("archetypes")
        File.write("archetypes/posts.md", <<-MD)
          ---
          dates:
            2030-01-01: local
            2030-01-01T00:00:00Z: utc
          ---
          MD
        Hwaro::CLI::Commands::NewCommand.new.run(%w[posts/entry --field editor=Mina])
        source = File.read("content/posts/entry.md")
        source.should contain("2030-01-01: local")
        source.should contain("2030-01-01T00:00:00Z: utc")
      end
    end
  ensure
    Time::Location.local = previous if previous
  end

  it "uses schema defaults instead of generated placeholders" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [content.new]
          default_fields = ["description", "rating"]
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.description]
          type = "string"
          min = 4
          default = "A description"
          [content.schema.fields.rating]
          type = "int"
          default = 5
          TOML
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/note"])
        parsed = Hwaro::Processor::Markdown.parse(File.read("content/posts/note.md"))
        parsed[:description].should eq("A description")
        parsed[:extra]["rating"].should eq(5_i64)
        Dir.mkdir("archetypes")
        File.write("archetypes/posts.md", %(+++\ndescription = "{{ description }}"\n+++\n))
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/from-archetype"])
        from_archetype = Hwaro::Processor::Markdown.parse(File.read("content/posts/from-archetype.md"))
        from_archetype[:description].should eq("A description")
      end
    end
  end

  it "uses schema defaults for option placeholders in YAML and JSON archetypes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.description]
          type = "string"
          min = 4
          default = "Default description"
          [content.schema.fields.tags]
          type = "array"
          default = ["notes"]
          TOML
        Dir.mkdir("archetypes")
        {
          "yaml" => %(---\ndescription: "{{ description }}"\ntags: {{ tags }}\nextra:\n  description: "{{ description }}"\n---\n),
          "json" => %({"description":"{{ description }}","tags":{{ tags }},"extra":{"description":"{{ description }}"}}\n),
        }.each do |format, template|
          File.write("archetypes/posts.md", template + "\n# {{ title }}\n")
          Hwaro::CLI::Commands::NewCommand.new.run(["posts/#{format}"])
          source = File.read("content/posts/#{format}.md")
          parsed = Hwaro::Processor::Markdown.parse(source)
          parsed[:description].should eq("Default description")
          parsed[:tags].should eq(["notes"])
          parsed[:extra]["description"].should eq("")
          source.should contain("# #{format.capitalize}")
          Hwaro::Utils::FrontmatterScanner.detect(source).not_nil![0].to_s.should eq(format)
        end

        yaml_fields = %(---\ndescription: "{{ description }}"\ntags: {{ tags }}\n---\n)
        File.write("archetypes/posts.md", yaml_fields + "\nBlank header body.\n")
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/blank-header"])
        blank_header = File.read("content/posts/blank-header.md")
        Hwaro::Utils::FrontmatterScanner.detect(blank_header).not_nil![0].should eq(:yaml)
        Hwaro::Processor::Markdown.parse(blank_header)[:description].should eq("Default description")
        Hwaro::Utils::FrontmatterScanner.strip_frontmatter(blank_header).strip.should eq("Blank header body.")

        File.write("archetypes/posts.md", "\uFEFF" + yaml_fields + "\nBOM body.\n")
        Hwaro::CLI::Commands::NewCommand.new.run(["posts/bom-header"])
        bom_header = File.read("content/posts/bom-header.md")
        bom_header.starts_with?('\uFEFF').should be_true
        Hwaro::Processor::Markdown.parse(bom_header)[:description].should eq("Default description")

        File.write("archetypes/posts.md", %({"description":"","tags":[]}\n))
        expect_raises(Hwaro::HwaroError, /length 0 is less than the minimum 4/) do
          Hwaro::CLI::Commands::NewCommand.new.run(["posts/empty-description"])
        end
        File.exists?("content/posts/empty-description.md").should be_false
      end
    end
  end

  it "preserves a file created while waiting for a schema answer" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.author]
          type = "string"
          required = true
          TOML
        prompt = ->(_field : Hwaro::Models::ContentSchemaField) do
          FileUtils.mkdir_p("content/posts")
          File.write("content/posts/note.md", "other author's work")
          "Mina".as(String?)
        end
        options = Hwaro::Config::Options::NewOptions.new(path: "posts/note")
        expect_raises(Hwaro::HwaroError, /File already exists/) do
          Hwaro::Services::Creator.new.run(options, Hwaro::Models::Config.load, schema_prompt: prompt)
        end
        File.read("content/posts/note.md").should eq("other author's work")
      end
    end
  end
end
