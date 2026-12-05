require "../../spec_helper"
require "../../../src/services/initializer"
require "../../../src/services/creator"
require "file_utils"

describe Hwaro::Services::Initializer do
  describe "#run" do
    it "creates basic project structure" do
      Dir.mktmpdir do |dir|
        target = File.join(dir, "mysite")
        initializer = Hwaro::Services::Initializer.new
        initializer.run(Hwaro::Config::Options::InitOptions.new(path: target))

        Dir.exists?(File.join(target, "content")).should be_true
        Dir.exists?(File.join(target, "templates")).should be_true
        Dir.exists?(File.join(target, "static")).should be_true
        File.exists?(File.join(target, "config.toml")).should be_true
        File.exists?(File.join(target, "AGENTS.md")).should be_true
      end
    end

    it "points to the project directory when scaffolding elsewhere" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          initializer = Hwaro::Services::Initializer.new
          current = with_captured_log do
            initializer.run(Hwaro::Config::Options::InitOptions.new)
          end
          current.should contain("Run `hwaro build` to generate the site, then `hwaro serve` to preview.")

          elsewhere = with_captured_log do
            initializer.run(Hwaro::Config::Options::InitOptions.new(path: "Example Site"))
          end
          elsewhere.should contain("In the project directory, run `hwaro build`")
          File.exists?("Example Site/config.toml").should be_true
        end
      end
    end

    it "states [templates] autoescape = true in every generated config" do
      Hwaro::Config::Options::ScaffoldType.values.each do |scaffold|
        [{false, false}, {true, false}, {false, true}].each do |minimal, full|
          Dir.mktmpdir do |dir|
            target = File.join(dir, "mysite")
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
              path: target, scaffold: scaffold, minimal_config: minimal, full_config: full))
            text = File.read(File.join(target, "config.toml"))
            text.scan(/^\[templates\]$/m).size.should eq(1), "#{scaffold} minimal=#{minimal} full=#{full}"
            config = TOML.parse(text)
            config["templates"].as_h["autoescape"].as_bool.should be_true
          end
        end
      end
    end

    it "exposes math and mermaid toggles in the default [markdown] config" do
      # Discoverability: the balanced default config listed emoji/task_lists/
      # footnotes but omitted math/mermaid, so users couldn't tell the
      # features existed.
      Dir.mktmpdir do |dir|
        target = File.join(dir, "mysite")
        Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target))

        config = File.read(File.join(target, "config.toml"))
        config.should contain("mermaid =")
        config.should contain("math =")
        config.should contain("math_engine =")
      end
    end

    it "creates target directory if it does not exist" do
      Dir.mktmpdir do |dir|
        target = File.join(dir, "new", "nested", "site")
        initializer = Hwaro::Services::Initializer.new
        initializer.run(Hwaro::Config::Options::InitOptions.new(path: target))

        Dir.exists?(target).should be_true
        File.exists?(File.join(target, "config.toml")).should be_true
      end
    end

    it "refuses to write scaffold templates through a symlink outside the project" do
      Dir.mktmpdir do |dir|
        target = File.join(dir, "site")
        outside = File.join(dir, "outside")
        FileUtils.mkdir_p(target)
        FileUtils.mkdir_p(outside)
        File.symlink(outside, File.join(target, "templates"))

        expect_raises(Hwaro::HwaroError) do
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            force: true,
            skip_agents_md: true,
            skip_sample_content: true,
          ))
        end

        File.exists?(File.join(outside, "page.html")).should be_false
      end
    end

    it "re-inits with --force when templates/ links to a complete theme outside the project" do
      Dir.mktmpdir do |dir|
        target = File.join(dir, "site")
        theme = File.join(dir, "theme")
        Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target))
        FileUtils.mv(File.join(target, "templates"), theme)
        File.symlink(theme, File.join(target, "templates"))
        before = Dir.glob(File.join(theme, "**", "*")).sort

        Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

        Dir.glob(File.join(theme, "**", "*")).sort.should eq(before)
        File.symlink?(File.join(target, "templates")).should be_true
      end
    end

    it "leaves the target untouched when a scaffold destination escapes the project" do
      Dir.mktmpdir do |dir|
        target = File.join(dir, "site")
        outside = File.join(dir, "outside")
        FileUtils.mkdir_p(target)
        FileUtils.mkdir_p(outside)
        File.symlink(outside, File.join(target, "templates"))

        expect_raises(Hwaro::HwaroError) do
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))
        end

        Dir.children(target).should eq(["templates"])
        Dir.children(outside).should be_empty
      end
    end

    describe ".gitignore scaffold" do
      it "scaffolds a .gitignore covering the output dir and hwaro caches" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "mysite")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target))

          gitignore = File.read(File.join(target, ".gitignore"))
          gitignore.lines.should contain("/public/")
          gitignore.lines.should contain("/.hwaro/")
          gitignore.lines.should contain("/.hwaro_cache.json")
        end
      end

      it "never overwrites an existing .gitignore" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "mysite")
          Dir.mkdir_p(target)
          File.write(File.join(target, ".gitignore"), "my-own-rules\n")

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

          File.read(File.join(target, ".gitignore")).should eq("my-own-rules\n")
        end
      end

      it "ignores the literal output directory from a preserved config.toml" do
        Dir.mktmpdir do |target|
          config_path = File.join(target, "config.toml")
          config = "[build]\noutput_dir = \"./build/preview/../[release]//\"\n"
          File.write(config_path, config)

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

          gitignore = File.read(File.join(target, ".gitignore"))
          gitignore.lines.should contain("/build/\\[release\\]/")
          gitignore.lines.should_not contain("/public/")
          File.read(config_path).should eq(config)
        end
      end

      it "ignores the resolved output directory from an environment variable or its default" do
        name = "HWARO_INIT_SPEC_OUTPUT"
        previous = ENV[name]?
        config = %([build]\noutput_dir = "${HWARO_INIT_SPEC_OUTPUT:-dist}"\n)

        begin
          {nil => "/dist/", "build/Release [2026]" => "/build/Release \\[2026\\]/"}.each do |value, rule|
            value ? (ENV[name] = value) : ENV.delete(name)
            Dir.mktmpdir do |target|
              config_path = File.join(target, "config.toml")
              File.write(config_path, config)
              Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

              gitignore = File.read(File.join(target, ".gitignore"))
              gitignore.lines.should contain(rule)
              gitignore.should_not contain(name)
              File.read(config_path).should eq(config)
            end
          end
        ensure
          previous ? (ENV[name] = previous) : ENV.delete(name)
        end
      end

      it "ignores an absolute build output path inside the project" do
        Dir.mktmpdir do |target|
          output_dir = File.join(target, "build", "release")
          config_path = File.join(target, "config.toml")
          config = "[build]\noutput_dir = #{output_dir.to_json}\n"
          File.write(config_path, config)

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

          gitignore = File.read(File.join(target, ".gitignore"))
          gitignore.lines.should contain("/build/release/")
          gitignore.lines.should_not contain("/public/")
          File.read(config_path).should eq(config)
        end
      end

      it "omits an absolute build output path outside the project" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Dir.mkdir(target)
          output_dir = File.join(dir, "site-preview", "release")
          File.write(File.join(target, "config.toml"), "[build]\noutput_dir = #{output_dir.to_json}\n")

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

          File.read(File.join(target, ".gitignore")).should_not contain("# Build output")
        end
      end
    end

    describe "--force option" do
      it "rejects a file at a scaffold directory before creating any files" do
        Dir.mktmpdir do |target|
          templates = File.join(target, "templates")
          File.write(templates, "keep me")

          error = expect_raises(Hwaro::HwaroError, /templates.*expected a directory/) do
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))
          end

          error.code.should eq(Hwaro::Errors::HWARO_E_IO)
          Dir.children(target).should eq(["templates"])
          File.read(templates).should eq("keep me")
        end
      end

      it "rejects a directory at config.toml before creating any files" do
        Dir.mktmpdir do |target|
          Dir.mkdir(File.join(target, "config.toml"))

          error = expect_raises(Hwaro::HwaroError, /config\.toml.*expected a regular file/) do
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))
          end

          error.code.should eq(Hwaro::Errors::HWARO_E_IO)
          Dir.children(target).should eq(["config.toml"])
        end
      end

      it "overwrites non-empty directory with force=true" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "existing")
          Dir.mkdir_p(target)
          File.write(File.join(target, "existing_file.txt"), "hello")

          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true))

          File.exists?(File.join(target, "config.toml")).should be_true
          File.exists?(File.join(target, "existing_file.txt")).should be_true
        end
      end
    end

    describe "--clean option" do
      it "removes all existing files before scaffolding" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "existing")
          Dir.mkdir_p(File.join(target, "stale-subdir"))
          File.write(File.join(target, "stale-file.txt"), "old")
          File.write(File.join(target, "stale-subdir", "nested.txt"), "deep")

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))

          File.exists?(File.join(target, "stale-file.txt")).should be_false
          Dir.exists?(File.join(target, "stale-subdir")).should be_false
          File.exists?(File.join(target, "config.toml")).should be_true
        end
      end

      it "wipes stale files when switching scaffolds" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")

          # First init with blog scaffold leaves posts/, archives.md etc.
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            scaffold: Hwaro::Config::Options::ScaffoldType::Blog,
          ))
          Dir.exists?(File.join(target, "content", "posts")).should be_true
          File.exists?(File.join(target, "content", "archives.md")).should be_true

          # Re-init with simple scaffold + --clean should leave only the
          # simple scaffold's files behind.
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            clean: true,
            scaffold: Hwaro::Config::Options::ScaffoldType::Simple,
          ))

          Dir.exists?(File.join(target, "content", "posts")).should be_false
          File.exists?(File.join(target, "content", "archives.md")).should be_false
          File.exists?(File.join(target, "content", "index.md")).should be_true
          File.exists?(File.join(target, "content", "about.md")).should be_true
        end
      end

      it "refuses to clean a directory containing .git/" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "repo")
          Dir.mkdir_p(File.join(target, ".git"))
          File.write(File.join(target, ".git", "HEAD"), "ref: refs/heads/main")
          File.write(File.join(target, "README.md"), "# repo")

          expect_raises(Hwaro::HwaroError, /contains a \.git entry/) do
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))
          end

          # Original files stay in place.
          File.exists?(File.join(target, ".git", "HEAD")).should be_true
          File.exists?(File.join(target, "README.md")).should be_true
        end
      end

      it "refuses to clean a git worktree / submodule checkout (.git is a file)" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "worktree")
          Dir.mkdir_p(target)
          File.write(File.join(target, ".git"), "gitdir: /elsewhere/.git/worktrees/wt\n")
          File.write(File.join(target, "work.txt"), "uncommitted")

          expect_raises(Hwaro::HwaroError, /contains a \.git entry/) do
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))
          end

          File.read(File.join(target, ".git")).should contain("gitdir:")
          File.exists?(File.join(target, "work.txt")).should be_true
        end
      end

      it "refuses to initialize inside Git metadata with --clean" do
        Dir.mktmpdir do |dir|
          objects = File.join(dir, ".git", "objects")
          Dir.mkdir_p(objects)
          entry = File.join(objects, "existing")
          File.write(entry, "keep")
          missing = File.join(objects, "missing")
          initializer = Hwaro::Services::Initializer.new

          [objects, missing].each do |target|
            error = expect_raises(Hwaro::HwaroError, /inside Git metadata/) do
              initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))
            end
            error.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
          end

          File.read(entry).should eq("keep")
          Dir.children(objects).should eq(["existing"])
        end
      end

      it "keeps cleaning and scaffolding at the same directory when an alias is removed" do
        Dir.mktmpdir do |target|
          link = File.join(target, "alias")
          File.symlink(target, link)
          File.write(File.join(target, "old.txt"), "old")

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: link, clean: true))

          File.exists?(link).should be_false
          File.exists?(File.join(target, "old.txt")).should be_false
          File.file?(File.join(target, "config.toml")).should be_true
        end
      end

      it "does not recreate a deleted path component before a parent segment" do
        Dir.mktmpdir do |target|
          child = File.join(target, "child")
          Dir.mkdir(child)

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: File.join(child, ".."), clean: true))

          Dir.exists?(child).should be_false
          File.file?(File.join(target, "config.toml")).should be_true
        end
      end

      it "refuses to clean the home directory" do
        Dir.mktmpdir do |dir|
          home = File.join(dir, "home")
          Dir.mkdir_p(home)
          var = {{ flag?(:windows) ? "USERPROFILE" : "HOME" }}
          original = ENV[var]?
          begin
            ENV[var] = home
            options = Hwaro::Config::Options::InitOptions.new(path: home, clean: true)
            initializer = Hwaro::Services::Initializer.new
            expect_raises(Hwaro::HwaroError, /home directory/) { initializer.run(options) }.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
            Dir.children(home).should be_empty

            File.write(File.join(home, "notes.txt"), "keep")
            expect_raises(Hwaro::HwaroError, /home directory/) { initializer.run(options) }.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
            Dir.children(home).should eq(["notes.txt"])
          ensure
            original ? (ENV[var] = original) : ENV.delete(var)
          end
        end
      end

      it "preserves all entries when a nested directory is a git checkout" do
        Dir.mktmpdir do |target|
          nested = File.join(target, "examples", "worktree")
          Dir.mkdir_p(nested)
          File.write(File.join(nested, ".git"), "gitdir: /elsewhere/.git/worktrees/wt\n")
          File.write(File.join(nested, "work.txt"), "uncommitted")
          File.write(File.join(target, "notes.txt"), "keep")

          error = expect_raises(Hwaro::HwaroError, /contains a \.git entry/) do
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))
          end

          error.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
          error.message.to_s.should contain(File.join(nested, ".git"))
          File.read(File.join(nested, "work.txt")).should eq("uncommitted")
          Dir.children(target).sort.should eq(["examples", "notes.txt"])
        end
      end

      it "cleans symlinks without visiting their target directories" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          repo = File.join(dir, "repo")
          Dir.mkdir(target)
          Dir.mkdir_p(File.join(repo, ".git"))
          link = File.join(target, "repo-link")
          File.symlink(repo, link)

          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))

          File.symlink?(link).should be_false
          Dir.exists?(File.join(repo, ".git")).should be_true
          File.file?(File.join(target, "config.toml")).should be_true
        end
      end

      {% unless flag?(:win32) %}
        it "reports partial removal and can resume cleanup after permissions are fixed" do
          Dir.mktmpdir do |target|
            Dir.mkdir(File.join(target, "one"))
            Dir.mkdir(File.join(target, "two"))
            removed, blocked = Dir.children(target)
            locked = File.join(target, blocked)
            File.write(File.join(locked, "keep.txt"), "keep")
            File.chmod(locked, 0o555)
            begin
              next if File::Info.writable?(locked)

              options = Hwaro::Config::Options::InitOptions.new(path: target, clean: true)
              initializer = Hwaro::Services::Initializer.new
              error = expect_raises(Hwaro::HwaroError, /Failed to clean/) do
                initializer.run(options)
              end

              error.code.should eq(Hwaro::Errors::HWARO_E_IO)
              error.message.to_s.should contain("after removing 1 of 2 top-level entries")
              error.message.to_s.should contain(locked)
              Dir.children(target).should eq([blocked])
              File.exists?(File.join(target, removed)).should be_false

              File.chmod(locked, 0o755)
              initializer.run(options)
              Dir.exists?(locked).should be_false
              File.file?(File.join(target, "config.toml")).should be_true
            ensure
              File.chmod(locked, 0o755) if Dir.exists?(locked)
            end
          end
        end
      {% end %}

      it "is a no-op on a non-existent target" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "fresh")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))

          File.exists?(File.join(target, "config.toml")).should be_true
        end
      end

      it "is a no-op on an empty target" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "empty")
          Dir.mkdir_p(target)
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, clean: true))

          File.exists?(File.join(target, "config.toml")).should be_true
        end
      end
    end

    describe "--skip-agents-md option" do
      it "does not create AGENTS.md when skip_agents_md=true" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, skip_agents_md: true))

          File.exists?(File.join(target, "AGENTS.md")).should be_false
          File.exists?(File.join(target, "config.toml")).should be_true
        end
      end

      it "creates AGENTS.md by default" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target))

          File.exists?(File.join(target, "AGENTS.md")).should be_true
        end
      end
    end

    describe "--skip-sample-content option" do
      it "creates content dir but no sample files when skip_sample_content=true" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, skip_sample_content: true))

          Dir.exists?(File.join(target, "content")).should be_true
          # Templates should still be created
          Dir.exists?(File.join(target, "templates")).should be_true
        end
      end

      it "keeps front-matter-only stubs for the pages the nav links to" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, skip_sample_content: true,
            scaffold: Hwaro::Config::Options::ScaffoldType::Blog))

          content = File.join(target, "content")
          files = Dir.glob(File.join(content, "**", "*.md")).map { |f| Path[f].relative_to(content).to_s }.sort!
          files.should eq(["about.md", "archives.md", "index.md", "posts/_index.md"])
          # No sample posts, and the stubs carry no sample body.
          about = File.read(File.join(content, "about.md"))
          about.should start_with("+++")
          about.rstrip.should end_with("+++")
        end
      end

      it "keeps the translated stubs of a multilingual skeleton" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, skip_sample_content: true,
            multilingual_languages: ["en", "ko"],
            scaffold: Hwaro::Config::Options::ScaffoldType::Docs))

          File.exists?(File.join(target, "content", "guide", "_index.md")).should be_true
          File.exists?(File.join(target, "content", "guide", "_index.ko.md")).should be_true
          File.exists?(File.join(target, "content", "guide", "templates.md")).should be_false
        end
      end
    end

    describe "--skip-taxonomies option" do
      it "creates project without taxonomy content when skip_taxonomies=true" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, skip_taxonomies: true))

          File.exists?(File.join(target, "config.toml")).should be_true
          Dir.exists?(File.join(target, "content")).should be_true
        end
      end
    end

    describe "scaffold types" do
      it "initializes with simple scaffold" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, scaffold: Hwaro::Config::Options::ScaffoldType::Simple))

          File.exists?(File.join(target, "config.toml")).should be_true
          Dir.exists?(File.join(target, "content")).should be_true
        end
      end

      it "initializes with blog scaffold" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, scaffold: Hwaro::Config::Options::ScaffoldType::Blog))

          File.exists?(File.join(target, "config.toml")).should be_true
          Dir.exists?(File.join(target, "content")).should be_true
          Dir.exists?(File.join(target, "templates")).should be_true
        end
      end

      it "initializes with docs scaffold" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, scaffold: Hwaro::Config::Options::ScaffoldType::Docs))

          File.exists?(File.join(target, "config.toml")).should be_true
          Dir.exists?(File.join(target, "content")).should be_true
          Dir.exists?(File.join(target, "templates")).should be_true
        end
      end
    end

    describe "archetypes" do
      it "creates archetypes/default.md for built-in scaffolds" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target))

          archetype_path = File.join(target, "archetypes", "default.md")
          File.exists?(archetype_path).should be_true

          content = File.read(archetype_path)
          content.should contain("+++")
          content.should contain("title = \"{{ title }}\"")
          # `hwaro new` substitutes {{ description }} (empty when none given,
          # or the value collected by the interactive wizard).
          content.should contain("description = \"{{ description }}\"")
          # Regression for gh#525: archetype must not inject `# {{ title }}`
          # because every scaffold's `page.html` already renders the title
          # as `<h1>` — duplicating it produced two H1s on every new post.
          content.should_not contain("# {{ title }}")
        end
      end

      it "ships a posts archetype with the blog scaffold" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            scaffold: Hwaro::Config::Options::ScaffoldType::Blog,
          ))

          posts_path = File.join(target, "archetypes", "posts.md")
          File.exists?(posts_path).should be_true

          content = File.read(posts_path)
          content.should contain("authors = []")
          content.should contain("categories = []")
          # Regression for gh#525.
          content.should_not contain("# {{ title }}")
        end
      end

      it "ships section archetypes with the docs scaffold" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            scaffold: Hwaro::Config::Options::ScaffoldType::Docs,
          ))

          %w[getting-started guide reference].each do |name|
            File.exists?(File.join(target, "archetypes", "#{name}.md")).should be_true
          end
          content = File.read(File.join(target, "archetypes", "guide.md"))
          # `weight` is commented out so every new docs page doesn't
          # default to the same weight and collide on ordering.
          content.should contain("# weight = 10")
          content.should_not match(/^weight = /m)
          content.should contain("toc = true")
          # Regression for gh#525: docs page.html renders the title as
          # `<h1>` already; the archetype must not inject `# {{ title }}`.
          content.should_not contain("# {{ title }}")
        end
      end

      it "makes `hwaro new` pick up the scaffolded default archetype" do
        # Regression: the whole point of shipping `archetypes/default.md`
        # is that `Services::Creator#find_archetype` should match it for
        # fresh sites, producing TOML front matter with `description`
        # instead of the hardcoded built-in template.
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target))

          Dir.cd(target) do
            options = Hwaro::Config::Options::NewOptions.new(path: "hello.md", title: "Hello")
            Hwaro::Services::Creator.new.run(options)

            # `hwaro new foo.md` now honours the path the user typed —
            # so a bare filename lands at content/foo.md, not content/drafts/foo.md.
            content = File.read("content/hello.md")
            content.should contain("+++")
            content.should contain("title = \"Hello\"")
            content.should contain("description = \"\"")
          end
        end
      end
    end

    describe "multilingual initialization" do
      it "creates multilingual project with multiple languages" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, multilingual_languages: ["en", "ko"]))

          File.exists?(File.join(target, "config.toml")).should be_true
          config_content = File.read(File.join(target, "config.toml"))
          config_content.should contain("default_language = \"en\"")
          config_content.should contain("[languages.en]")
          config_content.should contain("[languages.ko]")

          # Default language content (no suffix)
          File.exists?(File.join(target, "content", "index.md")).should be_true
          # Second language content (with lang suffix)
          File.exists?(File.join(target, "content", "index.ko.md")).should be_true
        end
      end

      it "writes a parseable multilingual config.toml in default mode (real loader)" do
        # build_balanced_default_config assembles the [languages] block via raw
        # String concatenation (a prior duplicate-key TOML bug lived here). A
        # substring check can't catch a missing newline / duplicate key, so load
        # the generated file with the real config loader end-to-end.
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, multilingual_languages: ["en", "ko"]))

          config = Hwaro::Models::Config.load(File.join(target, "config.toml"))
          config.default_language.should eq("en")
          config.languages.has_key?("en").should be_true
          config.languages.has_key?("ko").should be_true
        end
      end

      it "enables languages in --full-config mode (regression: full config dropped multilingual)" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            multilingual_languages: ["en", "ko"],
            full_config: true
          ))

          config_content = File.read(File.join(target, "config.toml"))
          # Must be the real, *uncommented* block — not the placeholder.
          config_content.should contain("default_language = \"en\"")
          config_content.should contain("[languages.ko]")
          config_content.should_not contain("# default_language = \"en\"")
          config_content.should_not contain("# [languages.ko]")
        end
      end

      it "treats single language as non-multilingual" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, multilingual_languages: ["en"]))

          File.exists?(File.join(target, "config.toml")).should be_true
          config_content = File.read(File.join(target, "config.toml"))
          # Single language should use standard (non-multilingual) config
          config_content.should_not contain("[languages]")
        end
      end

      it "warns when --include-multilingual is given a single language" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          buffer = IO::Memory.new
          prev_io = Hwaro::Logger.io
          Hwaro::Logger.io = buffer
          begin
            Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, multilingual_languages: ["en"]))
          ensure
            Hwaro::Logger.io = prev_io
          end
          buffer.to_s.should contain("needs 2+ languages")
        end
      end

      it "preserves scaffold content layout in multilingual mode (blog -> posts/)" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            multilingual_languages: ["en", "ja"],
            scaffold: Hwaro::Config::Options::ScaffoldType::Blog,
          ))

          # Default language uses scaffold's own posts/ dir
          File.exists?(File.join(target, "content", "posts", "_index.md")).should be_true
          File.exists?(File.join(target, "content", "posts", "hello-world.md")).should be_true
          # Second language mirrors the same layout with .ja suffix
          File.exists?(File.join(target, "content", "posts", "_index.ja.md")).should be_true
          File.exists?(File.join(target, "content", "posts", "hello-world.ja.md")).should be_true
          # Should NOT create the generic /blog/ dir (old behavior)
          Dir.exists?(File.join(target, "content", "blog")).should be_false
        end
      end

      it "preserves scaffold content layout in multilingual mode (docs -> guide/, reference/)" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            multilingual_languages: ["en", "ko"],
            scaffold: Hwaro::Config::Options::ScaffoldType::Docs,
          ))

          %w[getting-started guide reference].each do |section|
            File.exists?(File.join(target, "content", section, "_index.md")).should be_true
            File.exists?(File.join(target, "content", section, "_index.ko.md")).should be_true
          end
        end
      end

      it "preserves scaffold content layout in multilingual mode (book -> chapter-N)" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            multilingual_languages: ["en", "ko"],
            scaffold: Hwaro::Config::Options::ScaffoldType::Book,
          ))

          %w[chapter-1 chapter-2 chapter-3].each do |chapter|
            File.exists?(File.join(target, "content", chapter, "_index.md")).should be_true
            File.exists?(File.join(target, "content", chapter, "_index.ko.md")).should be_true
          end
        end
      end

      it "inserts a translate-me notice into non-default language files" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(
            path: target,
            multilingual_languages: ["en", "ko"],
            scaffold: Hwaro::Config::Options::ScaffoldType::Simple,
          ))

          default_page = File.read(File.join(target, "content", "index.md"))
          translated = File.read(File.join(target, "content", "index.ko.md"))

          # Default language file is unmodified
          default_page.should_not contain("TODO: Translate")
          # Translated file retains original front matter but gets the notice
          translated.should contain("+++")
          translated.should contain("title = \"Welcome to Hwaro\"")
          translated.should contain("<!-- TODO: Translate this page to 'ko'. -->")
          # Notice sits AFTER the front-matter close delimiter
          fm_close = translated.index("+++\n", 4)
          notice_at = translated.index("<!-- TODO")
          fm_close.should_not be_nil
          notice_at.should_not be_nil
          (notice_at.not_nil! > fm_close.not_nil!).should be_true
        end
      end
    end

    describe "agents mode" do
      it "creates remote AGENTS.md by default" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target))

          agents_content = File.read(File.join(target, "AGENTS.md"))
          agents_content.should contain "hwaro.hahwul.com"
          agents_content.should contain "llms-full.txt"
        end
      end

      it "creates local AGENTS.md when agents_mode is local" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          initializer = Hwaro::Services::Initializer.new
          initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, agents_mode: Hwaro::Config::Options::AgentsMode::Local))

          agents_content = File.read(File.join(target, "AGENTS.md"))
          agents_content.should contain "## Content"
          agents_content.should contain "## Templates"
        end
      end
    end

    describe "InitOptions struct" do
      it "accepts InitOptions for run" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          options = Hwaro::Config::Options::InitOptions.new(
            path: target,
            force: false,
            skip_agents_md: true,
            skip_sample_content: false,
            skip_taxonomies: false,
          )

          initializer = Hwaro::Services::Initializer.new
          initializer.run(options)

          File.exists?(File.join(target, "config.toml")).should be_true
          File.exists?(File.join(target, "AGENTS.md")).should be_false
        end
      end

      it "respects agents_mode in InitOptions" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          options = Hwaro::Config::Options::InitOptions.new(
            path: target,
            agents_mode: Hwaro::Config::Options::AgentsMode::Local,
          )

          initializer = Hwaro::Services::Initializer.new
          initializer.run(options)

          agents_content = File.read(File.join(target, "AGENTS.md"))
          agents_content.should contain "## Templates"
        end
      end

      it "substitutes a wizard-collected site_title into config.toml" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          options = Hwaro::Config::Options::InitOptions.new(
            path: target,
            site_title: %(My "Quoted" Site),
          )

          Hwaro::Services::Initializer.new.run(options)

          config = File.read(File.join(target, "config.toml"))
          config.should contain(%(title = "My \\"Quoted\\" Site"))
          # Only the title line changes; the description default survives.
          config.should contain("description =")
        end
      end

      it "leaves config.toml untouched when site_title is nil" do
        Dir.mktmpdir do |dir|
          target = File.join(dir, "site")
          options = Hwaro::Config::Options::InitOptions.new(path: target)

          Hwaro::Services::Initializer.new.run(options)

          config = File.read(File.join(target, "config.toml"))
          config.should contain(%(title = "My Hwaro Site"))
        end
      end
    end
  end
end

class UnavailableRemoteInitializer < Hwaro::Services::Initializer
  REMOTE_SOURCE = "github:o/r"

  getter fetched = false

  private def fetch_remote_scaffold(source : String) : Hwaro::Services::Scaffolds::Base
    @fetched = true
    raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_NETWORK, message: "Stub remote is unavailable")
  end
end

describe "Hwaro::Services::Initializer remote target preflight" do
  it "rejects an occupied destination before fetching the remote scaffold" do
    Dir.mktmpdir do |target|
      existing = File.join(target, "notes.txt")
      File.write(existing, "keep me")
      initializer = UnavailableRemoteInitializer.new
      options = Hwaro::Config::Options::InitOptions.new(path: target, scaffold_remote: UnavailableRemoteInitializer::REMOTE_SOURCE)

      error = expect_raises(Hwaro::HwaroError, /is not empty/) { initializer.run(options) }
      error.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
      initializer.fetched.should be_false
      File.read(existing).should eq("keep me")
    end
  end

  it "rejects an existing file in the destination path even with --force" do
    Dir.mktmpdir do |dir|
      existing = File.join(dir, "file")
      File.write(existing, "keep me")
      [existing, File.join(existing, "nested", "site")].each do |target|
        initializer = UnavailableRemoteInitializer.new
        options = Hwaro::Config::Options::InitOptions.new(path: target, force: true, scaffold_remote: UnavailableRemoteInitializer::REMOTE_SOURCE)

        error = expect_raises(Hwaro::HwaroError, /Cannot create project directory/) { initializer.run(options) }
        error.code.should eq(Hwaro::Errors::HWARO_E_IO)
        initializer.fetched.should be_false
      end
      File.read(existing).should eq("keep me")
    end
  end

  it "refuses to clean a directory containing a Git worktree before fetching" do
    Dir.mktmpdir do |target|
      nested = File.join(target, "nested")
      Dir.mkdir(nested)
      git_file = File.join(nested, ".git")
      File.write(git_file, "gitdir: somewhere")
      initializer = UnavailableRemoteInitializer.new
      options = Hwaro::Config::Options::InitOptions.new(path: target, clean: true, scaffold_remote: UnavailableRemoteInitializer::REMOTE_SOURCE)

      error = expect_raises(Hwaro::HwaroError, /target contains a .git entry/) { initializer.run(options) }
      error.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
      initializer.fetched.should be_false
      File.read(git_file).should eq("gitdir: somewhere")
    end
  end

  it "leaves an existing --clean destination intact when the download fails" do
    Dir.mktmpdir do |target|
      existing = File.join(target, "notes.txt")
      File.write(existing, "keep me")
      initializer = UnavailableRemoteInitializer.new
      options = Hwaro::Config::Options::InitOptions.new(path: target, clean: true, scaffold_remote: UnavailableRemoteInitializer::REMOTE_SOURCE)

      error = expect_raises(Hwaro::HwaroError, /Stub remote is unavailable/) { initializer.run(options) }
      error.code.should eq(Hwaro::Errors::HWARO_E_NETWORK)
      initializer.fetched.should be_true
      Dir.children(target).should eq(["notes.txt"])
      File.read(existing).should eq("keep me")
    end
  end
end

describe "Hwaro::Services::Initializer --init audit regressions" do
  it "--force --full-config leaves an existing config.toml untouched" do
    Dir.mktmpdir do |dir|
      target = File.join(dir, "site")
      Dir.mkdir_p(target)
      original = "title = \"Mine\"\nbase_url = \"https://example.com\"\n"
      File.write(File.join(target, "config.toml"), original)

      Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true, full_config: true))

      File.read(File.join(target, "config.toml")).should eq(original)
    end
  end

  it "--force --full-config does not fail on an existing unparseable config.toml" do
    Dir.mktmpdir do |dir|
      target = File.join(dir, "site")
      Dir.mkdir_p(target)
      File.write(File.join(target, "config.toml"), "title = \n")

      Hwaro::Services::Initializer.new.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true, full_config: true))

      File.read(File.join(target, "config.toml")).should eq("title = \n")
    end
  end

  it "writes a wizard site title with backslashes and control characters as valid TOML" do
    Dir.mktmpdir do |dir|
      target = File.join(dir, "site")
      title = "C:\\Users\\me \"quoted\" \\0 tab\tend"
      options = Hwaro::Config::Options::InitOptions.new(path: target, site_title: title)
      Hwaro::Services::Initializer.new.run(options)

      TOML.parse(File.read(File.join(target, "config.toml")))["title"].as_s.should eq(title)
    end
  end

  it "keeps dollar signs in wizard titles when loading the generated config" do
    name = "HWARO_INIT_SPEC_TITLE"
    previous = ENV[name]?
    ENV[name] = "expanded title"
    begin
      Dir.mktmpdir do |target|
        title = "Guide to $HWARO_INIT_SPEC_TITLE and ${HWARO_INIT_SPEC_TITLE:-tips}"
        options = Hwaro::Config::Options::InitOptions.new(path: target, site_title: title)
        Hwaro::Services::Initializer.new.run(options)

        config_path = File.join(target, "config.toml")
        TOML.parse(File.read(config_path))["title"].as_s.should eq(title)
        Hwaro::Models::Config.load(config_path).title.should eq(title)
      end
    ensure
      previous ? (ENV[name] = previous) : ENV.delete(name)
    end
  end
end

# A scaffold carrying nested files like a remote scaffold.
class InitAuditNestedFilesScaffold < Hwaro::Services::Scaffolds::Simple
  def extra_files : Hash(String, String)
    {"data/sidebar.yml" => "- title: Intro\n", "i18n/ko.toml" => "hello = \"안녕\"\n"}
  end

  def shortcode_files : Hash(String, String)
    super.merge({"shortcodes/partials/grid/item.html" => "<span>Item</span>"})
  end
end

describe "Hwaro::Services::Initializer nested scaffold files" do
  it "writes a scaffold's root-relative extra files" do
    Dir.mktmpdir do |dir|
      target = File.join(dir, "site")
      initializer = Hwaro::Services::Initializer.new
      initializer.test_run_with_scaffold(target, InitAuditNestedFilesScaffold.new)

      File.read(File.join(target, "data", "sidebar.yml")).should eq("- title: Intro\n")
      File.read(File.join(target, "i18n", "ko.toml")).should contain("안녕")
    end
  end

  it "creates parent directories for nested shortcode files" do
    Dir.mktmpdir do |target|
      Hwaro::Services::Initializer.new.test_run_with_scaffold(target, InitAuditNestedFilesScaffold.new)

      File.read(File.join(target, "templates", "shortcodes", "partials", "grid", "item.html")).should eq("<span>Item</span>")
    end
  end
end

class Hwaro::Services::Initializer
  def test_run_with_scaffold(target : String, scaffold : Hwaro::Services::Scaffolds::Base)
    run_with_scaffold(target, false, false, false, false, [] of String, scaffold)
  end
end

describe "Hwaro::Services::Initializer instance reuse" do
  it "does not carry a previous run's config.toml creation into --force --full-config" do
    Dir.mktmpdir do |dir|
      target = File.join(dir, "site")
      initializer = Hwaro::Services::Initializer.new
      initializer.run(Hwaro::Config::Options::InitOptions.new(path: target))
      before = File.read(File.join(target, "config.toml"))

      initializer.run(Hwaro::Config::Options::InitOptions.new(path: target, force: true, full_config: true))

      File.read(File.join(target, "config.toml")).should eq(before)
      initializer.created_count.should eq(0)
    end
  end
end
