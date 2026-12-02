require "../spec_helper"
require "../../src/services/server/server"

# Regression coverage for the serve watch-lane fixes:
# - S1: apply_changeset owns the @rebuild_failed reset (success only)
# - S2: post-rebuild stale pruning must not delete outputs the rebuilt
#   site re-created from a different source
# - S3: the watcher baseline is captured BEFORE the initial build
# - A2: plain (non-Sass) bundle-source saves refresh fingerprinted
#   bundles AND the pages that reference them
# - A13: a draft flip on the content+template path refreshes the SEO
#   surfaces even when the template edit was a bare touch

# Reopened for the private seams; names are prefixed so they can't collide
# with the shims other spec files install.
module Hwaro
  module Services
    class Server
      def watch_fixes_builder : Hwaro::Core::Build::Builder
        @builder
      end

      def watch_fixes_apply_changeset(changeset : ChangeSet, options : Config::Options::BuildOptions)
        apply_changeset(changeset, options)
      end

      def watch_fixes_rebuild_failed? : Bool
        @rebuild_failed
      end

      def watch_fixes_set_rebuild_failed(value : Bool)
        @rebuild_failed = value
      end

      def watch_fixes_capture_baseline
        capture_watch_baseline
      end

      def watch_fixes_initial_watch_mtimes : Hash(String, FileStamp)
        initial_watch_mtimes
      end

      def watch_fixes_scan_mtimes : Hash(String, FileStamp)
        scan_mtimes
      end

      def watch_fixes_detect_changes(old_mtimes : Hash(String, FileStamp), new_mtimes : Hash(String, FileStamp)) : ChangeSet
        detect_changes(old_mtimes, new_mtimes)
      end

      def watch_fixes_session_options(options : Config::Options::ServeOptions) : Config::Options::BuildOptions
        @env_config_file = options.env.try { |env| "config.#{env}.toml" }
        serve_build_options(options)
      end
    end
  end
end

private def watch_changeset(
  modified_content = [] of String,
  modified_static = [] of String,
  added = [] of String,
  removed = [] of String,
) : Hwaro::Services::ChangeSet
  Hwaro::Services::ChangeSet.new(
    modified_content: modified_content,
    modified_templates: [] of String,
    modified_static: modified_static,
    added_files: added,
    removed_files: removed,
    config_changed: false,
  )
end

private def watch_options : Hwaro::Config::Options::BuildOptions
  options = Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public",
    parallel: false,
    highlight: false,
  )
  options.serve_mode = true
  options
end

private def write_minimal_site
  File.write("config.toml", <<-TOML
    title = "Watch Fixes"
    base_url = "https://example.com"

    [sitemap]
    enabled = true
    TOML
  )
  FileUtils.mkdir_p("content")
  FileUtils.mkdir_p("templates")
  File.write("templates/page.html", "<html><body>{{ content }}</body></html>")
end

describe "serve watch-lane regressions" do
  it "reapplies build defaults on config edits and uses them for later incremental saves" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        base_config = File.read("config.toml")
        preview_config = base_config + "\n[build]\ndrafts = true\ncache = true\nparallel = false\n"
        File.write("config.toml", preview_config)
        File.write("content/draft.md", "---\ntitle: Draft\ndraft: true\n---\nDraft body")
        File.write("content/post.md", "---\ntitle: Post\n---\nPublic body")

        server = Hwaro::Services::Server.new
        options = server.watch_fixes_session_options(Hwaro::Config::Options::ServeOptions.new)
        builder = server.watch_fixes_builder
        builder.run(options).should be_true
        options.preserve_output = true
        draft_output = File.join(options.output_dir, "draft/index.html")
        File.file?(draft_output).should be_true

        snapshot = server.watch_fixes_scan_mtimes
        File.write("config.toml", base_config + "\n[build]\ndrafts = false\ncache = false\nparallel = true\n")
        updated = server.watch_fixes_scan_mtimes
        server.watch_fixes_apply_changeset(server.watch_fixes_detect_changes(snapshot, updated), options)
        current = builder.context.not_nil!.options
        current.drafts.should be_false
        current.cache.should be_false
        current.parallel.should be_true
        File.exists?(draft_output).should be_false

        File.write("config.toml", preview_config)
        server.watch_fixes_apply_changeset(server.watch_fixes_detect_changes(updated, server.watch_fixes_scan_mtimes), options)
        File.file?(draft_output).should be_true

        File.write("content/post.md", "---\ntitle: Post\ndraft: true\n---\nNew draft body")
        server.watch_fixes_apply_changeset(watch_changeset(modified_content: ["content/post.md"]), options)
        File.read(File.join(options.output_dir, "post/index.html")).should contain("New draft body")
      end
    end
  end

  {"creation", "deletion", "edit"}.each do |action|
    it "reports that allowed hosts require a restart after env config #{action}" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          write_minimal_site
          overlay = "config.preview.toml"
          File.write(overlay, "[serve]\nallowed_hosts = ['old.example.test']\n") unless action == "creation"
          server = Hwaro::Services::Server.new
          options = server.watch_fixes_session_options(Hwaro::Config::Options::ServeOptions.new(env: "preview"))
          server.watch_fixes_builder.run(options).should be_true
          options.preserve_output = true
          before = server.watch_fixes_scan_mtimes

          if action == "deletion"
            File.delete(overlay)
          else
            File.write(overlay, "[serve]\nallowed_hosts = ['updated.example.test']\n")
          end
          changes = server.watch_fixes_detect_changes(before, server.watch_fixes_scan_mtimes)
          changes.display.should eq(overlay)
          log = with_captured_log { server.watch_fixes_apply_changeset(changes, options) }
          log.should contain("restart `hwaro serve` to apply them")
        end
      end
    end
  end

  # S1: a failed rebuild must never clear @rebuild_failed — the reset lives at
  # the one point in apply_changeset where success is actually known. A
  # failing `[build] hooks.pre` command now raises a classified
  # HWARO_E_CONFIG (a user command in config.toml exiting non-zero is a
  # configuration failure, not an hwaro bug, and exit 70 is reserved for
  # those); the watch loop's own rescue turns that into the flag plus the
  # browser overlay, so what apply_changeset owes here is simply never
  # reaching the success reset.
  it "keeps the failure flag set when the rebuild fails (S1)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/foo.md", "---\ntitle: Foo\n---\nBody")
        File.write("config.toml", <<-TOML
          title = "Watch Fixes"
          base_url = "https://example.com"

          [build.hooks]
          pre = ["false"]
          TOML
        )

        server = Hwaro::Services::Server.new
        server.watch_fixes_set_rebuild_failed(true)
        err = expect_raises(Hwaro::HwaroError) do
          server.watch_fixes_apply_changeset(watch_changeset(modified_content: ["content/foo.md"]), watch_options)
        end

        err.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
        err.message.to_s.should contain("hooks.pre")
        server.watch_fixes_rebuild_failed?.should be_true
      end
    end
  end

  # S1: the reset now lives inside apply_changeset, gated on success — the
  # recovery contract (next changeset escalates to :full, then clears).
  it "clears the failure flag only through a successful apply_changeset (S1)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/foo.md", "---\ntitle: Foo\n---\nBody")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true

        server.watch_fixes_set_rebuild_failed(true)
        server.watch_fixes_apply_changeset(watch_changeset(modified_content: ["content/foo.md"]), options)

        server.watch_fixes_rebuild_failed?.should be_false
      end
    end
  end

  # S2: one changeset deletes foo.md and re-creates the same URL from
  # foo/index.md. The stale list (mapped through the OLD site) contains
  # public/foo/index.html — which the rebuild just rewrote for the new
  # owner. It must survive the post-rebuild pruning.
  it "does not delete an output the rebuilt site re-created from a different source (S2)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/foo.md", "---\ntitle: Foo\n---\nfirst body")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true
        File.exists?("public/foo/index.html").should be_true

        File.delete("content/foo.md")
        FileUtils.mkdir_p("content/foo")
        File.write("content/foo/index.md", "---\ntitle: Foo\n---\nsecond body")

        server.watch_fixes_apply_changeset(
          watch_changeset(removed: ["content/foo.md"], added: ["content/foo/index.md"]),
          options,
        )

        File.exists?("public/foo/index.html").should be_true
        File.read("public/foo/index.html").should contain("second body")
      end
    end
  end

  # S2: pruning must still remove outputs the rebuilt site does NOT claim.
  it "still prunes outputs whose source is gone for good (S2)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/foo.md", "---\ntitle: Foo\n---\nBody")
        File.write("content/keep.md", "---\ntitle: Keep\n---\nBody")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true
        File.exists?("public/foo/index.html").should be_true

        File.delete("content/foo.md")
        server.watch_fixes_apply_changeset(watch_changeset(removed: ["content/foo.md"]), options)

        File.exists?("public/foo/index.html").should be_false
        File.exists?("public/keep/index.html").should be_true
      end
    end
  end

  # S3: the baseline snapshot is taken before the initial build, so an edit
  # saved while the build runs shows up in the watcher's first diff.
  it "seeds the watcher baseline from the pre-build snapshot (S3)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/foo.md", "---\ntitle: Foo\n---\nbefore")

        server = Hwaro::Services::Server.new
        server.watch_fixes_capture_baseline

        # Simulates a save landing during the initial build (size change so
        # the FileStamp differs even under coarse mtime granularity).
        File.write("content/foo.md", "---\ntitle: Foo\n---\nafter — a longer body")

        initial = server.watch_fixes_initial_watch_mtimes
        changes = server.watch_fixes_detect_changes(initial, server.watch_fixes_scan_mtimes)
        changes.modified_content.should eq(["content/foo.md"])

        # The baseline is consumed exactly once; afterwards the loop falls
        # back to a fresh scan.
        second = server.watch_fixes_initial_watch_mtimes
        server.watch_fixes_detect_changes(second, server.watch_fixes_scan_mtimes).empty?.should be_true
      end
    end
  end

  # A2: a plain JS bundle-source save under the :static strategy must
  # re-run the bundle pipeline (new fingerprinted file) AND re-render pages
  # so their asset() references point at the new hash.
  it "refreshes fingerprinted bundles and page references on a plain bundle-source save (A2)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML
          title = "Watch Fixes"
          base_url = "https://example.com"

          [assets]
          enabled = true
          minify = false
          fingerprint = true

          [[assets.bundles]]
          name = "app.js"
          files = ["js/app.js"]
          TOML
        )
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static/js")
        File.write("templates/page.html", %(<script src="{{ asset(name='app.js') }}"></script>{{ content }}))
        File.write("content/page.md", "---\ntitle: Test\n---\nHello")
        File.write("static/js/app.js", "console.log('one');")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true

        old_bundles = Dir.glob("public/assets/app.*.js")
        old_bundles.size.should eq(1)
        old_name = File.basename(old_bundles[0])
        File.read("public/page/index.html").should contain(old_name)

        File.write("static/js/app.js", "console.log('two, changed');")
        server.watch_fixes_apply_changeset(watch_changeset(modified_static: ["static/js/app.js"]), options)

        new_name = Dir.glob("public/assets/app.*.js").map { |p| File.basename(p) }.find { |n| n != old_name }
        new_name = new_name.should_not be_nil
        File.read(File.join("public/assets", new_name)).should contain("two, changed")
        File.read("public/page/index.html").should contain(new_name)
      end
    end
  end

  ["content", "templates"].each do |root|
    it "recompiles styles and fingerprinted bundles when a Sass partial under #{root}/ changes" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          write_minimal_site
          File.open("config.toml", "a") do |file|
            file << <<-TOML

              [content]
              ignore = ["_palette.scss"]

              [sass]
              enabled = true
              minify = false

              [assets]
              enabled = true
              minify = false
              fingerprint = true

              [[assets.bundles]]
              name = "theme.css"
              files = ["entry.scss"]
              TOML
          end
          FileUtils.mkdir_p("static")
          partial = "#{root}/_palette.scss"
          File.write(partial, "$color: red;")
          File.write("static/entry.scss", %(@use "../#{partial}" as palette;\nbody { color: palette.$color; }))
          File.write("content/page.md", "---\ntitle: Test\n---\nHello")
          File.write("templates/page.html", %(<link rel="stylesheet" href="{{ asset(name='theme.css') }}">{{ content }}))

          server = Hwaro::Services::Server.new
          options = watch_options
          server.watch_fixes_builder.run(options).should be_true
          old_name = File.basename(Dir.glob("public/assets/theme.*.css").first)
          File.read("public/entry.css").should contain("color: red;")
          File.read("public/page/index.html").should contain(old_name)

          before = server.watch_fixes_scan_mtimes
          File.write(partial, "$color: rebeccapurple;")
          after = server.watch_fixes_scan_mtimes
          changes = server.watch_fixes_detect_changes(before, after)
          changes.all_changed_files.should eq([partial])
          server.watch_fixes_apply_changeset(changes, options)

          File.read("public/entry.css").should contain("color: rebeccapurple;")
          new_bundle = Dir.glob("public/assets/theme.*.css").find! { |path| File.basename(path) != old_name }
          File.read(new_bundle).should contain("color: rebeccapurple;")
          File.read("public/page/index.html").should contain(File.basename(new_bundle))

          # A pre-build hook rewriting the same bytes must let the watcher settle.
          File.touch(partial, File.info(partial).modification_time + 2.seconds)
          server.watch_fixes_detect_changes(after, server.watch_fixes_scan_mtimes).empty?.should be_true
        end
      end
    end
  end

  it "rebuilds when a Sass partial is edited through a linked directory" do
    posix_only!("directory symlinks")
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.open("config.toml", "a") { |file| file << "\n[sass]\nenabled = true\nminify = false\n" }
        Dir.mkdir("static")
        Dir.mkdir("styles")
        File.symlink("../styles", "static/theme")
        File.write("styles/_palette.scss", "$color: red;")
        File.write("static/entry.scss", %(@use "theme/palette";\nbody { color: palette.$color; }))

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true
        File.read("public/entry.css").should contain("color: red;")

        before = server.watch_fixes_scan_mtimes
        File.write("styles/_palette.scss", "$color: rebeccapurple;")
        after = server.watch_fixes_scan_mtimes
        changes = server.watch_fixes_detect_changes(before, after)
        changes.all_changed_files.should eq(["static/theme/_palette.scss"])
        server.watch_fixes_apply_changeset(changes, options)
        File.read("public/entry.css").should contain("color: rebeccapurple;")
      end
    end
  end

  # Serve bakes the dev origin into its tags, so `[assets] sri` adds no
  # integrity there (another host name for the same server would fail every
  # check). `asset_integrity()` still answers, and the static lane — which
  # only copies — must re-render so its value follows the bytes.
  it "keeps asset_integrity() current after a static save and emits no sri tags" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML
          title = "Watch Fixes"
          base_url = "https://example.com"

          [assets]
          sri = true

          [auto_includes]
          enabled = true
          dirs = ["inc"]
          TOML
        )
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static/inc")
        FileUtils.mkdir_p("static/js")
        File.write("templates/page.html", %({{ auto_includes_css }}<script integrity="{{ asset_integrity(name='js/app.js') }}"></script>))
        File.write("content/page.md", "---\ntitle: Test\n---\nHello")
        File.write("static/inc/a.css", "a{}")
        File.write("static/js/app.js", "one()")

        server = Hwaro::Services::Server.new
        options = watch_options
        options.cache_busting = false
        server.watch_fixes_builder.run(options).should be_true
        html = File.read("public/page/index.html")
        html.should contain(%(<link rel="stylesheet" href="https://example.com/inc/a.css">))
        html.should contain(Hwaro::Utils::DigestUtils.sri("one()"))

        File.write("static/js/app.js", "two()")
        log = with_captured_log do
          server.watch_fixes_apply_changeset(watch_changeset(modified_static: ["static/js/app.js"]), options)
        end
        File.read("public/page/index.html").should contain(Hwaro::Utils::DigestUtils.sri("two()"))
        log.should contain("asset_integrity()")
        log.should_not contain("?v= hash")
      end
    end
  end

  # The content-files lane only copies too; an `asset_integrity()` naming a
  # `[content.files]` asset must follow its new bytes.
  it "keeps asset_integrity() current after a content-file save" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML
          title = "Watch Fixes"
          base_url = "https://example.com"

          [content.files]
          allow_extensions = ["js"]
          TOML
        )
        FileUtils.mkdir_p("content/docs")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", %(<script integrity="{{ asset_integrity(name='docs/app.js') }}"></script>))
        File.write("content/page.md", "---\ntitle: Test\n---\nHello")
        File.write("content/docs/app.js", "one()")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true
        File.read("public/page/index.html").should contain(Hwaro::Utils::DigestUtils.sri("one()"))

        File.write("content/docs/app.js", "two()")
        changeset = Hwaro::Services::ChangeSet.new(
          modified_content: [] of String, modified_templates: [] of String, modified_static: [] of String,
          added_files: [] of String, removed_files: [] of String, config_changed: false,
          modified_content_files: ["content/docs/app.js"],
        )
        server.watch_fixes_apply_changeset(changeset, options)
        File.read("public/docs/app.js").should eq("two()")
        File.read("public/page/index.html").should contain(Hwaro::Utils::DigestUtils.sri("two()"))
      end
    end
  end

  # `[build] write_stats` must cover the whole site after an incremental pass
  # that re-renders one page, and the watcher must not see the rewrite.
  it "updates hwaro_stats.json on an incremental pass without dropping other pages" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", "title = \"T\"\nbase_url = \"https://example.com\"\n[build]\nwrite_stats = true\n")
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", %(<p class="k-{{ page.extra.k }}">{{ content }}</p>))
        File.write("content/a.md", "+++\ntitle = \"A\"\n[extra]\nk = \"a\"\n+++\na")
        File.write("content/b.md", "+++\ntitle = \"B\"\n[extra]\nk = \"b\"\n+++\nb")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true
        baseline = server.watch_fixes_scan_mtimes

        File.write("content/a.md", "+++\ntitle = \"A\"\n[extra]\nk = \"a2\"\n+++\na")
        server.watch_fixes_apply_changeset(watch_changeset(modified_content: ["content/a.md"]), options)

        classes = JSON.parse(File.read("hwaro_stats.json"))["htmlElements"]["classes"].as_a.map(&.as_s)
        classes.should contain("k-a2")
        classes.should contain("k-b")
        changes = server.watch_fixes_detect_changes(baseline, server.watch_fixes_scan_mtimes)
        changes.modified_content.should eq(["content/a.md"])
        (changes.added_files + changes.removed_files + changes.modified_static).should be_empty
      end
    end
  end

  # The static-only strategy re-renders nothing, so a `static/` file that
  # publishes where a page renders replaced that page on its own URL for the
  # rest of the session (incremental rebuilds only touch changed content).
  # The copy now reports the collision and the watcher escalates to a full
  # rebuild, where the render runs after the copy and the page wins.
  it "rebuilds when a static save lands on a page's own output" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/about.md", "---\ntitle: About\n---\nPAGE BODY")
        FileUtils.mkdir_p("static/about")
        File.write("static/about/index.html", "<p>STATIC ABOUT</p>")

        server = Hwaro::Services::Server.new
        options = watch_options
        server.watch_fixes_builder.run(options).should be_true
        File.read("public/about/index.html").should contain("PAGE BODY")

        File.write("static/about/index.html", "<p>STATIC ABOUT v2</p>")
        server.watch_fixes_apply_changeset(watch_changeset(modified_static: ["static/about/index.html"]), options)

        File.read("public/about/index.html").should contain("PAGE BODY")
        File.read("public/about/index.html").should_not contain("STATIC ABOUT")
      end
    end
  end

  # A13: on the content+template path, a page flipped to draft alongside a
  # bare template touch (identical template bytes) must vanish from the
  # sitemap — the SEO refresh used to be gated on template semantics only,
  # and the identical-templates early return skipped everything.
  it "drops a page flipped to draft from the sitemap on the content+template path (A13)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_minimal_site
        File.write("content/post.md", "---\ntitle: Post\n---\nBody")
        # A second, live page: Sitemap.generate keeps the OLD file on disk
        # when the page set is empty, so the refresh is only observable with
        # a survivor in the set (the realistic shape anyway).
        File.write("content/keep.md", "---\ntitle: Keep\n---\nBody")

        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        options = watch_options
        builder.run(options).should be_true
        File.read("public/sitemap.xml").should contain("/post/")

        File.write("content/post.md", "---\ntitle: Post\ndraft: true\n---\nBody")
        FileUtils.touch("templates/page.html")

        builder.run_incremental_then_rerender(["content/post.md"], options).should be_true

        File.exists?("public/post/index.html").should be_false
        File.read("public/sitemap.xml").should_not contain("/post/")
      end
    end
  end
end
