require "../spec_helper"
require "../../src/services/server/server"

# Regression coverage for the serve lane's "the watcher ran but the browser
# still shows the old bytes" defects:
#
# - L1: a `.markdown` page landed in the content-ASSET bucket, whose
#   republish path drops page extensions — so editing one rebuilt nothing.
# - L2: pages that render a GLOBAL listing (the homepage's "latest posts",
#   an archive, a nav built from `site.menus`) were never selected by the
#   incremental strategies, so a retitled post left them stale.
# - L3: an `[assets] source_dir` outside `static/` was not watched at all,
#   so bundle edits produced no event and the fingerprinted bundle kept
#   serving its pre-edit bytes.
#
# Reopened for the private seams; names are prefixed so they can't collide
# with the shims other spec files install.
module Hwaro
  module Services
    class Server
      def staleness_builder : Hwaro::Core::Build::Builder
        @builder
      end

      def staleness_apply_changeset(changeset : ChangeSet, options : Config::Options::BuildOptions)
        apply_changeset(changeset, options)
      end

      def staleness_detect_changes(old_mtimes : Hash(String, FileStamp), new_mtimes : Hash(String, FileStamp)) : ChangeSet
        detect_changes(old_mtimes, new_mtimes)
      end

      def staleness_scan_mtimes(prev : Hash(String, FileStamp)? = nil) : Hash(String, FileStamp)
        scan_mtimes(prev)
      end

      def staleness_resolve_extra_roots(env : String? = nil, output_dir : String = "public") : Array(String)
        @extra_watch_roots = resolve_extra_watch_roots(load_config_or_nil(env), output_dir)
      end
    end
  end
end

private def staleness_options : Hwaro::Config::Options::BuildOptions
  options = Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public",
    parallel: false,
    highlight: false,
  )
  options.serve_mode = true
  options
end

# A site with a listing page that owns none of the content it prints —
# `content/misc/archive.md` is neither the edited page, its section, nor one
# of its ancestors (the edits below all land under `content/posts/`), so no
# incremental selection reaches it. That is the shape the KNOWN LIMITATION
# used to leave stale.
private def write_listing_site
  File.write("config.toml", <<-TOML
    title = "Listing Site"
    base_url = "https://example.com"
    TOML
  )
  FileUtils.mkdir_p("content/posts")
  FileUtils.mkdir_p("templates")
  File.write("templates/page.html", "<html><body>{{ page.title }}|{{ content }}</body></html>")
  File.write("templates/archive.html", <<-HTML
    <html><body>{% for p in site.pages %}<a href="{{ p.url }}">{{ p.title }}</a>{% endfor %}</body></html>
    HTML
  )
  FileUtils.mkdir_p("content/misc")
  File.write("content/index.md", "---\ntitle: Home\nweight: 1\n---\nhome")
  File.write("content/misc/archive.md", "---\ntitle: Archive\nweight: 2\ntemplate: archive.html\n---\nlist")
  # Neighbours for the edited post, so the reading-order rule (which pulls a
  # page's prev/next into the render set) cannot be what selects the listing
  # page — the fan-out under test has to be. The `posts` section index sorts
  # them by weight (pad0, pad1, one, pad2, …) and keeps the listing, an
  # orphan, at the tail of the chain. Without it `posts` pages are orphans
  # too, ordered by the default `date` sort with a path tiebreak — which puts
  # `posts/one.md` first, right after the archive, and legitimately makes the
  # archive the edited page's neighbour.
  File.write("content/posts/_index.md", "---\ntitle: Posts\nsort_by: weight\n---\n")
  5.times do |i|
    File.write("content/posts/pad#{i}.md", "---\ntitle: Pad #{i}\nweight: #{10 + i}\n---\npadding")
  end
end

describe "serve incremental staleness" do
  # L1: `.markdown` is a first-class page extension (ReadContent::PAGE_EXTENSIONS),
  # but the watcher's own `.md`-only test sent it to the content-asset bucket.
  # The asset republish then skipped it (a page extension is never in
  # `[content.files] allow_extensions`), so the rebuild was a silent no-op.
  it "classifies a .markdown page as content, not a content asset (L1)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("content/posts/note.markdown", "---\ntitle: Note\n---\nORIGINAL")

        server = Hwaro::Services::Server.new
        before = server.staleness_scan_mtimes
        File.write("content/posts/note.markdown", "---\ntitle: Note\n---\nCHANGED")
        # Force a stamp move on filesystems with coarse mtimes.
        File.touch("content/posts/note.markdown", Time.local + 2.seconds)

        changeset = server.staleness_detect_changes(before, server.staleness_scan_mtimes)
        changeset.modified_content.should eq(["content/posts/note.markdown"])
        changeset.modified_content_files.should be_empty
        changeset.rebuild_strategy.should eq(:incremental)
      end
    end
  end

  it "re-renders an edited .markdown page through the incremental strategy (L1)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("content/posts/note.markdown", "---\ntitle: Note\n---\nORIGINAL")

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.read("public/posts/note/index.html").should contain("ORIGINAL")

        # Driven through detect_changes, not a hand-built changeset: the bug
        # was in classification, so the spec has to let the watcher classify.
        before = server.staleness_scan_mtimes
        File.write("content/posts/note.markdown", "---\ntitle: Note\n---\nCHANGED")
        File.touch("content/posts/note.markdown", Time.local + 2.seconds)
        server.staleness_apply_changeset(
          server.staleness_detect_changes(before, server.staleness_scan_mtimes),
          options,
        )

        File.read("public/posts/note/index.html").should contain("CHANGED")
      end
    end
  end

  # L2: the homepage lists `site.pages`. It owns no changed file, so none of
  # the incremental selections reach it — it kept printing the pre-edit title
  # until something unrelated re-rendered it.
  it "re-renders a global listing page when an edit moves the page set (L2)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("content/posts/one.md", "---\ntitle: First Title\nweight: 12\n---\nbody")

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.read("public/misc/archive/index.html").should contain("First Title")

        File.write("content/posts/one.md", "---\ntitle: Second Title\nweight: 12\n---\nbody")
        server.staleness_builder.run_incremental(["content/posts/one.md"], options).should be_true

        listing = File.read("public/misc/archive/index.html")
        listing.should contain("Second Title")
        listing.should_not contain("First Title")
      end
    end
  end

  # The fingerprint gate is what keeps the fan-out cheap: an edit that moves
  # nothing a listing prints must not drag the listings into the render set.
  #
  # "Not re-rendered" is checked with a sentinel planted in the built listing,
  # not by comparing mtimes: a sentinel only disappears if the file is written
  # again, whatever the filesystem's timestamp clock or resolution. When it
  # does disappear, the failure carries the incremental pass's own verbose
  # log (which files it wrote) so the selection that pulled the listing in
  # can be read straight from CI.
  it "leaves listing pages alone when the edit moves nothing they print (L2)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("content/posts/one.md", "---\ntitle: Only Title\nweight: 12\n---\nfirst body")

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        sentinel = "<!-- listing not re-rendered -->"
        File.write("public/misc/archive/index.html", sentinel)

        File.write("content/posts/one.md", "---\ntitle: Only Title\nweight: 12\n---\nsecond body")
        options.verbose = true
        log = with_captured_log do
          server.staleness_builder.run_incremental(["content/posts/one.md"], options).should be_true
        end

        File.read("public/posts/one/index.html").should contain("second body")
        listing = File.read("public/misc/archive/index.html")
        unless listing == sentinel
          fail "the incremental pass re-rendered the listing although the edit moved nothing it prints.\nIncremental log:\n#{log}"
        end
      end
    end
  end

  # Same gap on the content+template strategy, whose selective re-render
  # only covers template-affected pages.
  it "re-renders a global listing page on the content+template strategy (L2)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("content/posts/one.md", "---\ntitle: First Title\nweight: 12\n---\nbody")

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.read("public/misc/archive/index.html").should contain("First Title")

        File.write("content/posts/one.md", "---\ntitle: Second Title\nweight: 12\n---\nbody")
        File.write("templates/page.html", "<html><body>v2 {{ page.title }}|{{ content }}</body></html>")
        server.staleness_builder.run_incremental_then_rerender(["content/posts/one.md"], options).should be_true

        File.read("public/misc/archive/index.html").should contain("Second Title")
      end
    end
  end

  # L3: the watcher scanned five fixed roots. A project that keeps bundle
  # sources outside static/ got no event for them at all.
  {"relative", "absolute"}.each do |kind|
    it "watches #{kind} project paths for [assets] source_dir (L3)" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          write_listing_site
          FileUtils.mkdir_p("assets/js")
          File.write("assets/js/app.js", "console.log(1)")
          source_dir = kind == "absolute" ? File.expand_path("assets") : "assets"
          File.write("config.toml", <<-TOML
            title = "Listing Site"
            base_url = "https://example.com"

            [assets]
            enabled = true
            source_dir = #{source_dir.inspect}

            [[assets.bundles]]
            name = "app.js"
            files = ["js/app.js"]
            TOML
          )

          server = Hwaro::Services::Server.new
          server.staleness_resolve_extra_roots.should eq(["assets"])

          before = server.staleness_scan_mtimes
          before.has_key?("assets/js/app.js").should be_true

          File.write("assets/js/app.js", "console.log(2)")
          File.touch("assets/js/app.js", Time.local + 2.seconds)
          changeset = server.staleness_detect_changes(before, server.staleness_scan_mtimes)
          changeset.modified_static.should eq(["assets/js/app.js"])
          changeset.rebuild_strategy.should eq(:static)
        end
      end
    end
  end

  it "adds no extra root when the asset sources already live under static/ (L3)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("config.toml", <<-TOML
          title = "Listing Site"
          base_url = "https://example.com"

          [assets]
          enabled = true

          [[assets.bundles]]
          name = "app.js"
          files = ["js/app.js"]
          TOML
        )

        server = Hwaro::Services::Server.new
        server.staleness_resolve_extra_roots.should be_empty
      end
    end
  end

  # Every rejection here leaves the directory simply unwatched, which is
  # never worse than before the fix. Scanning the project root would sweep
  # the build output and `.git` every 500ms, and an absolute root — `"/"`, or
  # any typo that normalizes to one — would put a full-filesystem glob on the
  # poll loop.
  it "refuses project-root and external [assets] source_dir paths (L3)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        outside_sibling = File.expand_path("../#{File.basename(Dir.current)}-elsewhere")
        {".", "", "../elsewhere", "/", Dir.current, outside_sibling}.each do |source_dir|
          File.write("config.toml", <<-TOML
            title = "Listing Site"
            base_url = "https://example.com"

            [assets]
            enabled = true
            source_dir = #{source_dir.inspect}
            TOML
          )
          Hwaro::Services::Server.new.staleness_resolve_extra_roots.should be_empty
        end
      end
    end
  end

  # Watching the build output would re-stat the whole generated tree every
  # poll and read the build's own writes back as source changes.
  it "refuses an [assets] source_dir that overlaps the output directory (L3)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        FileUtils.mkdir_p("target/public/js")
        output_dir = File.expand_path("target/public")
        {"target", "target/public", "target/public/js"}.each do |overlap|
          {overlap, File.expand_path(overlap)}.each do |source_dir|
            File.write("config.toml", <<-TOML
              title = "Listing Site"
              base_url = "https://example.com"

              [assets]
              enabled = true
              source_dir = #{source_dir.inspect}
              TOML
            )
            server = Hwaro::Services::Server.new
            server.staleness_resolve_extra_roots(output_dir: "target/public").should be_empty
            server.staleness_resolve_extra_roots(output_dir: output_dir).should be_empty
          end
        end
      end
    end
  end

  it "resolves directory symlinks before accepting an absolute asset watch root" do
    posix_only!("directory symlinks need privileges on Windows")
    Dir.mktmpdir do |outside|
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("build/output/vendor")
          FileUtils.mkdir_p("bundle-sources")
          File.symlink(outside, "outside-alias")
          File.symlink("build/output/vendor", "output-subdir-alias")
          File.symlink(".", "project-alias")
          File.symlink("bundle-sources", "sources-alias")

          {"outside-alias", "output-subdir-alias", "project-alias", "sources-alias"}.each do |source|
            File.write("config.toml", <<-TOML
              title = "Listing Site"
              base_url = "https://example.com"

              [assets]
              enabled = true
              source_dir = #{File.expand_path(source).inspect}
              TOML
            )
            server = Hwaro::Services::Server.new
            roots = server.staleness_resolve_extra_roots(output_dir: "build/output")
            roots.should eq(source == "sources-alias" ? [source] : [] of String)
          end

          # Also reject an output whose parent is a symlink into the source.
          Hwaro::Services::Server.new.staleness_resolve_extra_roots(output_dir: "sources-alias/missing").should be_empty
        end
      end
    end
  end

  # A disabled pipeline reads nothing from source_dir, so watching it would
  # only cost stat calls on every poll.
  it "adds no extra root while the asset pipeline is disabled (L3)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_listing_site
        File.write("config.toml", <<-TOML
          title = "Listing Site"
          base_url = "https://example.com"

          [assets]
          enabled = false
          source_dir = "assets"
          TOML
        )

        Hwaro::Services::Server.new.staleness_resolve_extra_roots.should be_empty
      end
    end
  end
end

describe "serve watch parity: dependencies in an asset source directory" do
  old_logo = %(<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" fill="red"/></svg>)
  new_logo = old_logo.sub("red", "blue")
  old_data = %({"label":"before-settings"})
  new_data = %({"label":"after-settings"})

  {
    {"settings.json", new_data, "public/about/index.html", "before-settings", "after-settings"},
    {"logo.svg", new_logo, "public/og-images/about.svg", Base64.strict_encode(old_logo), Base64.strict_encode(new_logo)},
  }.each do |filename, replacement, output, before_text, after_text|
    it "refreshes the output that reads #{filename}" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          FileUtils.mkdir_p("content")
          FileUtils.mkdir_p("templates")
          File.write("content/about.md", "+++\ntitle = 'About'\n+++\nAbout")
          File.write("config.toml", <<-TOML
            title = "Listing Site"
            base_url = "https://example.com"

            [assets]
            enabled = true
            source_dir = "frontend"

            [[assets.bundles]]
            name = "app.js"
            files = ["app.js"]

            [og.auto_image]
            enabled = true
            format = "svg"
            logo = "frontend/logo.svg"
            TOML
          )
          FileUtils.mkdir_p("frontend")
          File.write("frontend/app.js", "console.log('app')")
          File.write("frontend/settings.json", old_data)
          File.write("frontend/logo.svg", old_logo)
          File.write("templates/page.html", %(<html><body>{{ load_data('frontend/settings.json').label }}</body></html>))

          server = Hwaro::Services::Server.new
          options = staleness_options
          options.preserve_output = true
          source = File.join("frontend", filename)
          stable_mtime = Time.utc - 10.seconds
          File.touch(source, stable_mtime)
          server.staleness_resolve_extra_roots.should eq(["frontend"])
          startup = server.staleness_scan_mtimes
          server.staleness_builder.run(options).should be_true
          File.read(output).should contain(before_text)

          before = server.staleness_scan_mtimes(startup)
          server.staleness_detect_changes(startup, before).empty?.should be_true
          File.write(source, replacement)
          File.touch(source, stable_mtime + 2.seconds)
          after = server.staleness_scan_mtimes(before)
          changes = server.staleness_detect_changes(before, after)
          changes.all_changed_files.should eq([source])
          server.staleness_apply_changeset(changes, options)

          File.read(output).should contain(after_text)

          # Pre-build hooks may rewrite the dependency with identical bytes.
          File.touch(source, stable_mtime + 4.seconds)
          server.staleness_detect_changes(after, server.staleness_scan_mtimes(after)).empty?.should be_true
        end
      end
    end
  end
end

describe "serve watch parity: colocated bundle inputs" do
  [
    {"templates/theme", false}, {"content/theme", false}, {"content/ignored", false},
    {"content/ignored", true}, {"static/linked/theme", false}, {"static/linked/theme", true},
  ].each do |source_dir, absolute|
    description = absolute ? "absolute #{source_dir}" : source_dir
    it "refreshes the bundle and its page URL after #{description} changes" do
      linked = source_dir.starts_with?("static/linked/")
      posix_only!("directory symlinks need privileges on Windows") if linked
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          write_listing_site
          if linked
            FileUtils.mkdir_p("static")
            FileUtils.mkdir_p("bundle-inputs")
            File.symlink("../bundle-inputs", "static/linked")
          end
          File.write("content/posts/note.md", "+++\ntitle = \"Notes\"\n+++\nNotes\n")
          File.write("templates/page.html", %(<html><body>{{ content }}<script src="{{ asset(name='app.js') }}"></script></body></html>))
          configured_source_dir = absolute ? File.expand_path(source_dir) : source_dir
          File.write("config.toml", <<-TOML
            title = "Listing Site"
            base_url = "https://example.com"

            [assets]
            enabled = true
            source_dir = #{configured_source_dir.inspect}

            [[assets.bundles]]
            name = "app.js"
            files = ["app.js"]

            [content]
            ignore = ["ignored/**"]

            [content.files]
            allow_extensions = ["js"]
            TOML
          )
          FileUtils.mkdir_p(source_dir)
          source = File.join(source_dir, "app.js")
          File.write(source, "window.message = 'before';")

          server = Hwaro::Services::Server.new
          options = staleness_options
          options.preserve_output = true
          server.staleness_resolve_extra_roots
          server.staleness_builder.run(options).should be_true
          original_bundle = Dir.glob("public/assets/app.*.js").first

          before = server.staleness_scan_mtimes
          File.write(source, "window.message = 'after change';")
          File.touch(source, Time.local + 2.seconds)
          changes = server.staleness_detect_changes(before, server.staleness_scan_mtimes)
          changes.empty?.should be_false
          server.staleness_apply_changeset(changes, options)

          clean = options.dup
          clean.output_dir = "clean"
          clean.serve_mode = false
          clean.preserve_output = false
          Hwaro::Services::Server.new.staleness_builder.run(clean).should be_true
          clean_bundle = Dir.glob("clean/assets/app.*.js").first
          served_bundle = File.join("public/assets", File.basename(clean_bundle))

          File.exists?(original_bundle).should be_false
          File.read(served_bundle).should eq(File.read(clean_bundle))
          File.read("public/posts/note/index.html").should eq(File.read("clean/posts/note/index.html"))
          if source_dir == "content/theme"
            File.read("public/theme/app.js").should eq(File.read("clean/theme/app.js"))
          elsif source_dir == "content/ignored"
            File.exists?("public/ignored/app.js").should be_false
          elsif linked
            File.exists?("public/linked/theme/app.js").should be_false
          end

          # A pre-build hook can rewrite the bundle input without changing
          # its bytes. Do not send that rewrite through another full build.
          before = server.staleness_scan_mtimes
          File.touch(source, Time.local + 4.seconds)
          after = server.staleness_scan_mtimes
          server.staleness_detect_changes(before, after).empty?.should be_true

          if linked
            FileUtils.mkdir_p("public/theme")
            File.write("public/theme/app.js", "Output files must stay outside the watch roots")
            File.delete("static/linked")
            File.symlink("../public", "static/linked")
            retargeted = server.staleness_scan_mtimes
            retargeted.has_key?(source).should be_false
            change = server.staleness_detect_changes(after, retargeted)
            change.modified_data.should eq([source])
            change.removed_files.should be_empty
            server.staleness_apply_changeset(change, options)
            File.exists?(served_bundle).should be_false

            File.delete("static/linked")
            File.symlink("../bundle-inputs", "static/linked")
            restored = server.staleness_scan_mtimes
            change = server.staleness_detect_changes(retargeted, restored)
            change.added_files.should eq([source])
            server.staleness_apply_changeset(change, options)
            File.read(served_bundle).should eq(File.read(clean_bundle))
            File.read("public/posts/note/index.html").should eq(File.read("clean/posts/note/index.html"))

            File.delete("static/linked")
            missing = server.staleness_scan_mtimes
            server.staleness_apply_changeset(server.staleness_detect_changes(restored, missing), options)
            File.exists?(served_bundle).should be_false

            File.symlink("../bundle-inputs", "static/linked")
            server.staleness_apply_changeset(server.staleness_detect_changes(missing, server.staleness_scan_mtimes), options)
            File.read(served_bundle).should eq(File.read(clean_bundle))
          end
        end
      end
    end
  end
end

# The fan-out is only usable on a dev server if it stays proportional. A
# nav partial in the shared base layout puts `get_menu` in EVERY page's
# template closure, and tag pills put `get_taxonomy_url` in every post's —
# gating those on the broad page-set digest (what `--cache` does) selects the
# whole site for any metadata edit. Each marker class is paired with a digest
# of what it actually reads instead.
private def write_chrome_site
  File.write("config.toml", <<-TOML
    title = "Chrome Site"
    base_url = "https://example.com"

    [[taxonomies]]
    name = "tags"
    TOML
  )
  FileUtils.mkdir_p("content/posts")
  FileUtils.mkdir_p("templates")
  File.write("templates/base.html", <<-HTML
    <html><body><nav>{% for item in get_menu(name="main") %}<a href="{{ item.href }}">{{ item.name }}</a>{% endfor %}</nav>{% block main %}{% endblock %}</body></html>
    HTML
  )
  File.write("templates/page.html", <<-HTML
    {% extends "base.html" %}{% block main %}<h1>{{ page.title }}</h1>{% for t in page.tags %}<a href="{{ get_taxonomy_url(kind='tags', term=t) }}">{{ t }}</a>{% endfor %}{{ content }}{% endblock %}
    HTML
  )
  File.write("templates/index.html", <<-HTML
    {% extends "base.html" %}{% block main %}{% for p in site.pages %}<a href="{{ p.url }}">{{ p.title }}</a>{% endfor %}{% endblock %}
    HTML
  )
  File.write("content/index.md", "---\ntitle: Home\ntemplate: index.html\nmenus: [main]\n---\nhome")
  8.times do |i|
    File.write("content/posts/p#{i}.md", "---\ntitle: Post #{i}\nweight: #{10 + i}\ntags: [t#{i % 3}]\n---\nbody #{i}")
  end
end

# Count the output files a rebuild rewrote, by mtime.
private def rewritten_since(marker : Time) : Int32
  Dir.glob("public/**/*.html").count { |f| File.info(f).modification_time > marker }
end

describe "serve listing fan-out proportionality" do
  it "does not re-render the whole site when only the shared nav carries a marker" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_chrome_site

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        total = Dir.glob("public/**/*.html").size
        total.should be > 5

        marker = Time.local
        sleep 1.1.seconds
        File.write("content/posts/p3.md", "---\ntitle: Post 3 RETITLED\nweight: 13\ntags: [t0]\n---\nbody 3")
        server.staleness_builder.run_incremental(["content/posts/p3.md"], options).should be_true

        # The edited post, its reading-order neighbours and the one page that
        # really prints `site.pages` — not the nav on all nine.
        rewritten_since(marker).should be < total
        File.read("public/index.html").should contain("Post 3 RETITLED")
      end
    end
  end

  # The menu projection is not merely ignored: an edit that DOES move a menu
  # entry has to reach every page that renders the nav.
  it "re-renders every page when a menu entry's title changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_chrome_site

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true

        File.write("content/index.md", "---\ntitle: Renamed Home\ntemplate: index.html\nmenus: [main]\n---\nhome")
        server.staleness_builder.run_incremental(["content/index.md"], options).should be_true

        File.read("public/posts/p5/index.html").should contain("Renamed Home")
      end
    end
  end

  # Same for the taxonomy-slug projection behind `get_taxonomy_url`.
  it "re-renders tag-pill pages when the term set changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_chrome_site

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true

        File.write("content/posts/p2.md", "---\ntitle: Post 2\nweight: 12\ntags: [t2, brandnew]\n---\nbody 2")
        server.staleness_builder.run_incremental(["content/posts/p2.md"], options).should be_true

        File.read("public/posts/p2/index.html").should contain("tags/brandnew")
      end
    end
  end
end

describe "serve watch reporting" do
  # The watch timeline used to print "config.toml" for every config event,
  # pointing the developer at a file they had not touched.
  it "names the env overlay a config change actually came from" do
    changeset = Hwaro::Services::ChangeSet.new(
      modified_content: [] of String,
      modified_templates: [] of String,
      modified_static: [] of String,
      added_files: [] of String,
      removed_files: [] of String,
      config_changed: true,
      config_files: ["config.staging.toml"],
    )
    changeset.display.should eq("config.staging.toml")
  end

  it "falls back to config.toml when no file was recorded" do
    changeset = Hwaro::Services::ChangeSet.new(
      modified_content: [] of String,
      modified_templates: [] of String,
      modified_static: [] of String,
      added_files: [] of String,
      removed_files: [] of String,
      config_changed: true,
    )
    changeset.display.should eq("config.toml")
  end
end

# Retitling a top-level section's `_index.md` changes what the homepage (the
# root `_index.md`) lists, but the incremental affected-section set only held
# the edited section and its ancestors — never the root, which is not an
# ancestor — so the homepage kept the old title.
describe "serve incremental: root listing follows a top-level section edit" do
  it "re-renders the homepage when a top-level section is retitled" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", "title = \"S\"\nbase_url = \"https://example.com\"\n")
        FileUtils.mkdir_p("content/docs")
        FileUtils.mkdir_p("templates")
        File.write("content/_index.md", "+++\ntitle = \"Home\"\n+++\n")
        File.write("content/docs/_index.md", "+++\ntitle = \"Docs\"\n+++\n")
        File.write("templates/page.html", "{{ content }}")
        File.write("templates/section.html",
          "{% for p in section.pages %}[{{ p.title }}]{% endfor %}{% for s in section.subsections %}<{{ s.title }}>{% endfor %}")

        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.read("public/index.html").should eq("[Docs]<Docs>")

        File.write("content/docs/_index.md", "+++\ntitle = \"Docs Renamed\"\n+++\n")
        server.staleness_builder.run_incremental(["content/docs/_index.md"], options).should be_true

        File.read("public/index.html").should eq("[Docs Renamed]<Docs Renamed>")
      end
    end
  end
end

# Two readers the fan-out never selected: a page fetching another through
# `get_page(path=...)` (here in the shared footer, so in every page's
# closure), and a page whose CONTENT calls a listing shortcode — the closure
# scan only ever looked at the entry template.
private def write_lookup_site
  File.write("config.toml", "title = \"S\"\nbase_url = \"https://example.com\"\n")
  FileUtils.mkdir_p("content/posts")
  FileUtils.mkdir_p("templates/shortcodes")
  File.write("templates/page.html",
    %(<h1>{{ page.title }}</h1>{{ content }}<footer>{{ get_page(path="about.md").title }}</footer>))
  File.write("templates/shortcodes/recent.html",
    %({% for p in get_section(path="posts/_index.md").pages %}[{{ p.title }}]{% endfor %}))
  File.write("content/about.md", "+++\ntitle = \"About Me\"\n+++\n{{ recent() }}")
  File.write("content/posts/_index.md", "+++\ntitle = \"Posts\"\nsort_by = \"weight\"\n+++\n")
  6.times do |i|
    File.write("content/posts/p#{i}.md", "+++\ntitle = \"Post #{i}\"\nweight = #{10 + i}\n+++\nbody #{i}")
  end
end

describe "serve incremental: get_page and shortcode readers" do
  it "re-renders every get_page reader when the fetched page is retitled" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_lookup_site
        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.read("public/posts/p4/index.html").should contain("<footer>About Me</footer>")

        File.write("content/about.md", "+++\ntitle = \"About Us\"\n+++\n{{ recent() }}")
        server.staleness_builder.run_incremental(["content/about.md"], options).should be_true

        File.read("public/posts/p4/index.html").should contain("<footer>About Us</footer>")
      end
    end
  end

  it "does not re-render get_page readers when another page is edited" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_lookup_site
        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.write("public/posts/p4/index.html", "SENTINEL")

        File.write("content/posts/p0.md", "+++\ntitle = \"Post 0 RETITLED\"\nweight = 10\n+++\nbody 0")
        server.staleness_builder.run_incremental(["content/posts/p0.md"], options).should be_true

        File.read("public/posts/p4/index.html").should eq("SENTINEL")
      end
    end
  end

  it "re-renders a page whose content calls a listing shortcode" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_lookup_site
        server = Hwaro::Services::Server.new
        options = staleness_options
        server.staleness_builder.run(options).should be_true
        File.read("public/about/index.html").should contain("[Post 3]")

        File.write("content/posts/p3.md", "+++\ntitle = \"Post 3 RETITLED\"\nweight = 13\n+++\nbody 3")
        server.staleness_builder.run_incremental(["content/posts/p3.md"], options).should be_true

        File.read("public/about/index.html").should contain("[Post 3 RETITLED]")
      end
    end
  end
end
