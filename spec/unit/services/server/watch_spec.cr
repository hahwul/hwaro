require "../../../spec_helper"
require "../../../../src/services/server/server"

module Hwaro
  module Services
    class Server
      def self.watch_spec_first_walk(root : String, limit : Int32)
        names = [] of String
        WatchSnapshot.new(nil).each_child(root, limit) { |name| names << name }
        names
      end

      def watch_spec_builder : Hwaro::Core::Build::Builder
        @builder
      end

      def watch_spec_scan(prev : Hash(String, FileStamp)? = nil, spare : Hash(String, FileStamp)? = nil) : Hash(String, FileStamp)
        scan_mtimes(prev, spare)
      end

      def watch_spec_detect(old_mtimes : Hash(String, FileStamp), new_mtimes : Hash(String, FileStamp)) : ChangeSet
        detect_changes(old_mtimes, new_mtimes)
      end

      def watch_spec_apply(changeset : ChangeSet, options : Config::Options::BuildOptions)
        apply_changeset(changeset, options)
      end

      def watch_spec_resolve_roots : Array(String)
        @extra_watch_roots = resolve_extra_watch_roots(@builder.config, "public")
      end

      # How often the watcher asked whether a path is ignored.
      class_property watch_spec_ignore_probes = 0

      private def content_ignored?(path : String) : Bool
        Server.watch_spec_ignore_probes += 1
        previous_def
      end
    end
  end
end

private class WatchBatchSpecServer < Hwaro::Services::Server
  alias Snapshot = Hash(String, FileStamp)

  private class Finished < Exception
  end

  getter applied = [] of Hwaro::Services::ChangeSet
  getter last_baseline : Snapshot?

  def initialize(@snapshots : Array(Snapshot?))
    super()
  end

  def self.snapshot(path : String, size : Int64) : Snapshot
    {path => FileStamp.new(Time::UNIX_EPOCH, size, nil, nil)}
  end

  def run_watch
    watch_for_changes(Hwaro::Config::Options::BuildOptions.new)
  rescue Finished
  end

  getter waits = [] of Time::Span

  def settle(before : Snapshot, edited : Snapshot, hint : String?)
    debounce_changes(detect_changes(before, edited), before, edited, hint)
  end

  private def sleep(duration : Time::Span)
    @waits << duration
    raise Finished.new if @snapshots.empty?
  end

  private def scan_mtimes(prev : Snapshot? = nil, spare : Snapshot? = nil) : Snapshot
    @last_baseline = prev
    @snapshots.shift || raise IO::Error.new("scripted watcher scan failure")
  end

  private def apply_changeset(changeset : Hwaro::Services::ChangeSet, _build_options : Hwaro::Config::Options::BuildOptions)
    @applied << changeset
  end
end

describe "serve: watcher snapshots" do
  it "continues the first directory at the exact end of the buffered prefix" do
    Dir.mktmpdir do |dir|
      names = ["a.md", "b.md", "c.md"]
      names.each { |name| File.touch(File.join(dir, name)) }
      [1, 2, 3, 4].each do |limit|
        Hwaro::Services::Server.watch_spec_first_walk(dir, limit).sort.should eq(names)
      end
    end
  end

  it "keeps the digest of each input separate across same-tick saves" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        Dir.mkdir("data")
        tick = Time.utc + 1.minute
        files = {"content/a.md" => "one", "content/b.md" => "two", "data/site.txt" => "three"}
        files.each do |path, text|
          File.write(path, text)
          File.touch(path, tick)
        end
        server = Hwaro::Services::Server.new
        before = server.watch_spec_scan
        files.each { |path, text| before[path].digest.should eq(Digest::MD5.hexdigest(text)) }

        File.write("content/b.md", "six")
        File.touch("content/b.md", tick)
        after = server.watch_spec_scan(before)
        server.watch_spec_detect(before, after).modified_content.should eq(["content/b.md"])
        after["content/b.md"].digest.should eq(Digest::MD5.hexdigest("six"))
        server.watch_spec_scan(after).should eq(after)
      end
    end
  end

  it "recycles a retired table only on a changed walk without touching the baseline" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        path = "content/post.md"
        File.write(path, "one")
        server = Hwaro::Services::Server.new
        retired = server.watch_spec_scan
        File.write(path, "second")
        baseline = server.watch_spec_scan(retired)
        server.watch_spec_scan(baseline, retired).should be(baseline)
        retired[path].size.should eq(3)
        File.write(path, "third revision")
        latest = server.watch_spec_scan(baseline, retired)
        latest.should be(retired)
        baseline[path].size.should eq(6)
        latest[path].size.should eq(14)
        File.write(path, "last")
        server.watch_spec_scan(latest, latest).should_not be(latest)
        latest[path].size.should eq(14)
      end
    end
  end

  it "reuses the paths of a stable walk even when the first file changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        8.times { |i| File.write("content/p#{i}.md", "one") }
        server = Hwaro::Services::Server.new
        before = server.watch_spec_scan
        path = before.keys.first
        File.write(path, "updated")
        after = server.watch_spec_scan(before)
        after[path].size.should eq(7)
        before[path].size.should eq(3)
        before.keys.zip(after.keys) { |old, current| current.should be(old) }
      end
    end
  end

  it "adopts a reordered walk for the next poll without rebuilding" do
    one = WatchBatchSpecServer.snapshot("content/one.md", 1_i64)
    two = WatchBatchSpecServer.snapshot("content/two.md", 2_i64)
    before = one.merge(two)
    reordered = two.merge(one)
    server = WatchBatchSpecServer.new([before, reordered, reordered] of WatchBatchSpecServer::Snapshot?)

    server.run_watch

    server.applied.should be_empty
    server.last_baseline.should be(reordered)
  end

  it "reuses an unchanged walk and preserves the baseline across edits and removals" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        File.write("content/page.md", "one")
        File.write("config.toml", %(title = "a"))
        server = Hwaro::Services::Server.new
        before = server.watch_spec_scan
        server.watch_spec_scan(before).same?(before).should be_true

        # Config is scanned last, after the unchanged content prefix.
        File.write("config.toml", %(title = "b"))
        edited = server.watch_spec_scan(before)
        server.watch_spec_detect(before, edited).config_changed.should be_true
        edited["content/page.md"].should eq(before["content/page.md"])

        File.delete("config.toml")
        shorter = server.watch_spec_scan(edited)
        shorter.keys.should eq(["content/page.md"])
        edited.has_key?("config.toml").should be_true
        File.delete("content/page.md")
        server.watch_spec_scan(shorter).should be_empty
        shorter.size.should eq(1)
      end
    end
  end

  it "accepts reordered walks and detects a replacement at the same file count" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        File.write("content/one.md", "one")
        File.write("content/two.md", "two")
        server = Hwaro::Services::Server.new
        before = server.watch_spec_scan.to_a.reverse.to_h
        server.watch_spec_scan(before).should eq(before)
        File.rename("content/one.md", "content/new.md")
        changes = server.watch_spec_detect(before, server.watch_spec_scan(before))
        changes.added_files.should eq(["content/new.md"])
        changes.removed_files.should eq(["content/one.md"])
      end
    end
  end
end

describe "serve: debounced watcher batches" do
  it "shortens only the first wait for a confirmed page save and rescans a later edit" do
    path = "content/page.md"
    before = WatchBatchSpecServer.snapshot(path, 10_i64)
    edited = {path => Hwaro::Services::Server::FileStamp.new(Time::UNIX_EPOCH, 20_i64, "digest", nil)}
    final = WatchBatchSpecServer.snapshot(path, 30_i64)
    server = WatchBatchSpecServer.new([final, final] of WatchBatchSpecServer::Snapshot?)
    changes, settled = server.settle(before, edited, path)
    server.waits.should eq([Hwaro::Services::Server::PAGE_SAVE_INTERVAL, Hwaro::Services::Server::DEBOUNCE_INTERVAL])
    settled.should eq(final)
    changes.modified_content.should eq([path])
  end

  it "keeps the full debounce for an unrelated hint, truncated file, failed read or mixed batch" do
    path = "content/page.md"
    before = WatchBatchSpecServer.snapshot(path, 10_i64)
    edited = {path => Hwaro::Services::Server::FileStamp.new(Time::UNIX_EPOCH, 20_i64, "digest", nil)}
    empty = {path => Hwaro::Services::Server::FileStamp.new(Time::UNIX_EPOCH, 0_i64, "empty", nil)}
    mixed = edited.merge(WatchBatchSpecServer.snapshot("static/a.css", 42_i64))
    [{edited, nil}, {edited, "content/other.md"}, {empty, path}, {WatchBatchSpecServer.snapshot(path, 20_i64), path}, {mixed, path}].each do |snapshot, hint|
      server = WatchBatchSpecServer.new([snapshot] of WatchBatchSpecServer::Snapshot?)
      server.settle(before, snapshot, hint)
      server.waits.should eq([Hwaro::Services::Server::DEBOUNCE_INTERVAL])
    end
  end

  it "reports a tracked file removed after a brief replacement" do
    path = "content/page.md"
    before = WatchBatchSpecServer.snapshot(path, 10_i64)
    missing = WatchBatchSpecServer::Snapshot.new
    replacement = WatchBatchSpecServer.snapshot(path, 20_i64)
    server = WatchBatchSpecServer.new([before, missing, replacement, missing, missing] of WatchBatchSpecServer::Snapshot?)

    server.run_watch

    server.applied.map(&.removed_files).should eq([[path]])
  end

  it "rebuilds for tracked files replaced with the same stamp" do
    first_path = "content/first.md"
    second_path = "content/second.md"
    first = WatchBatchSpecServer.snapshot(first_path, 10_i64)
    second = WatchBatchSpecServer.snapshot(second_path, 20_i64)
    before = first.merge(second)
    server = WatchBatchSpecServer.new([before, second, first, before, before] of WatchBatchSpecServer::Snapshot?)

    server.run_watch

    server.applied.map(&.added_files).should eq([[first_path, second_path]])
  end

  it "skips a file created, edited and deleted during the same batch" do
    path = "content/temporary.md"
    missing = WatchBatchSpecServer::Snapshot.new
    created = WatchBatchSpecServer.snapshot(path, 10_i64)
    edited = WatchBatchSpecServer.snapshot(path, 20_i64)
    server = WatchBatchSpecServer.new([missing, created, edited, missing, missing] of WatchBatchSpecServer::Snapshot?)

    server.run_watch

    server.applied.should be_empty
  end

  it "retries a detected change when a debounce scan fails" do
    path = "content/page.md"
    before = WatchBatchSpecServer.snapshot(path, 10_i64)
    edited = WatchBatchSpecServer.snapshot(path, 20_i64)
    server = WatchBatchSpecServer.new([before, edited, nil, edited, edited] of WatchBatchSpecServer::Snapshot?)

    with_captured_log { server.run_watch }

    server.applied.map(&.modified_content).should eq([[path]])
  end
end

# A literal `load_data()` path outside every watch root was never stamped, so
# editing it rebuilt nothing for the rest of the session.
describe "serve: load_data sources outside the watch roots" do
  [{"static/prices.json", false}, {"inputs/prices.json", true}, {"static/linked/prices.json", true}].each do |path, cache|
    it "rebuilds when a dynamically resolved #{path} changes or disappears" do
      linked = path.starts_with?("static/linked/")
      posix_only!("directory symlinks need privileges on Windows") if linked
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n))
          FileUtils.mkdir_p("content")
          FileUtils.mkdir_p("templates")
          if linked
            FileUtils.mkdir_p("static")
            FileUtils.mkdir_p("inputs")
            File.symlink("../inputs", "static/linked")
          end
          FileUtils.mkdir_p(File.dirname(path))
          File.write("templates/page.html", %({% set data = load_data(path=page.extra.source) %}{{ data.v | default("missing") }}))
          File.write("content/p.md", %(+++\ntitle = "P"\n[extra]\nsource = "#{path}"\n+++\n))
          File.write(path, %({"v":"one"}))

          server = Hwaro::Services::Server.new
          options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
          options.serve_mode = true
          options.preserve_output = true
          options.cache = cache
          with_captured_log { server.watch_spec_builder.run(options).should be_true }
          File.read("public/p/index.html").should eq("one")

          if cache
            server = Hwaro::Services::Server.new
            with_captured_log { server.watch_spec_builder.run(options).should be_true }
            server.watch_spec_builder.load_data_sources.should contain(path)
          end

          before = server.watch_spec_scan
          File.write(path, %({"v":"two"}))
          File.touch(path, Time.utc + 2.seconds)
          after = server.watch_spec_scan
          change = server.watch_spec_detect(before, after)
          change.empty?.should be_false
          server.watch_spec_apply(change, options)
          File.read("public/p/index.html").should eq("two")

          File.delete(path)
          missing = server.watch_spec_scan(after)
          server.watch_spec_apply(server.watch_spec_detect(after, missing), options)
          File.read("public/p/index.html").should eq("missing")

          File.write(path, %({"v":"back"}))
          restored = server.watch_spec_scan(missing)
          server.watch_spec_apply(server.watch_spec_detect(missing, restored), options)
          File.read("public/p/index.html").should eq("back")

          if linked
            File.write("templates/page.html", "No data needed")
            server.watch_spec_builder.run(options).should be_true
            change = server.watch_spec_detect(restored, server.watch_spec_scan(restored))
            change.removed_files.should be_empty
            change.modified_data.should be_empty
          end
        end
      end
    end
  end

  it "rebuilds the pages printing the data when the file changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n))
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("extra")
        File.write("templates/page.html", %({{ load_data(path="extra/m.json").v }}))
        File.write("extra/m.json", %({"v": "one"}))
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        options.preserve_output = true
        server.watch_spec_builder.run(options).should be_true
        File.read("public/p/index.html").should eq("one")

        before = server.watch_spec_scan
        File.write("extra/m.json", %({"v": "three"}))
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.empty?.should be_false
        server.watch_spec_apply(changeset, options)
        File.read("public/p/index.html").should eq("three")
      end
    end
  end
end

describe "serve: Sass imports outside watch roots" do
  [false, true].each do |bundle|
    entry_type = bundle ? "bundle" : "static entry"

    it "rebuilds a Sass #{entry_type} when its transitive partial changes or returns" do
      Dir.mktmpdir do |dir|
        Dir.cd(dir) do
          config = %(title = "t"\nbase_url = "https://example.com"\n[sass]\nenabled = true\nminify = false\n)
          if bundle
            config += <<-TOML

              [assets]
              enabled = true
              source_dir = "bundle-src"
              fingerprint = false
              minify = false

              [[assets.bundles]]
              name = "style.css"
              files = ["style.scss"]
              TOML
          end
          File.write("config.toml", config)
          source_dir = bundle ? "bundle-src" : "static"
          output = bundle ? "public/assets/style.css" : "public/style.css"
          FileUtils.mkdir_p(source_dir)
          FileUtils.mkdir_p("shared")
          partial = "shared/_palette.scss"
          File.write(File.join(source_dir, "style.scss"), %(@use "../shared/tokens";\nbody { color: tokens.$color; }\n))
          File.write("shared/_tokens.scss", %(@use "palette";\n$color: palette.$accent;\n))
          File.write(partial, "$accent: red;\n")

          server = Hwaro::Services::Server.new
          options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
          options.serve_mode = true
          options.preserve_output = true
          with_captured_log { server.watch_spec_builder.run(options).should be_true }
          File.read(output).should contain("color: red")
          server.watch_spec_resolve_roots

          before = server.watch_spec_scan
          File.write(partial, "$accent: blue;\n")
          after = server.watch_spec_scan
          change = server.watch_spec_detect(before, after)
          change.modified_data.should eq([partial])
          server.watch_spec_apply(change, options)
          File.read(output).should contain("color: blue")

          File.delete(partial)
          missing = server.watch_spec_scan
          expect_raises(Hwaro::HwaroError, "can't find stylesheet") do
            server.watch_spec_apply(server.watch_spec_detect(after, missing), options)
          end

          File.write(partial, "$accent: lime;\n")
          restored = server.watch_spec_detect(missing, server.watch_spec_scan)
          server.watch_spec_apply(restored, options)
          File.read(output).should contain("color: lime")
        end
      end
    end
  end
end

# Same for the auto OG images' logo: `logo = "brand/logo.png"` sits outside
# every root, so swapping it never regenerated the images.
describe "serve: OG image assets outside the watch roots" do
  it "reports a logo edit as a full-rebuild change" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[og.auto_image]\nenabled = true\nlogo = "brand/logo.png"\n))
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("brand")
        File.write("brand/logo.png", "old")
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, skip_og_image: true)
        options.serve_mode = true
        server.watch_spec_builder.run(options).should be_true

        before = server.watch_spec_scan
        File.write("brand/logo.png", "newer")
        server.watch_spec_detect(before, server.watch_spec_scan).needs_full_rebuild?.should be_true
      end
    end
  end
end

# `[content] ignore` (#890): the build never reads an ignored path, so its
# edits, additions and removals are not changes; editing the patterns is a
# config change and runs the full rebuild that applies them.
describe "serve: [content] ignore" do
  it "reports no change for an ignored path and still reports real content" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[content]\nignore = ["_templates"]\n))
        FileUtils.mkdir_p("content/_templates")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\none\n")
        File.write("content/_templates/n.md", "# n\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        server.watch_spec_builder.run(options).should be_true
        Dir.exists?("public/_templates").should be_false

        before = server.watch_spec_scan
        File.write("content/_templates/n.md", "# edited, and longer\n")
        File.write("content/_templates/new.md", "# new\n")
        File.write("content/_templates/pic.png", "png")
        after = server.watch_spec_scan
        server.watch_spec_detect(before, after).empty?.should be_true

        File.delete("content/_templates/n.md")
        server.watch_spec_detect(after, server.watch_spec_scan).empty?.should be_true

        before = server.watch_spec_scan
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\ntwo, longer\n")
        server.watch_spec_detect(before, server.watch_spec_scan).modified_content.should eq(["content/p.md"])
      end
    end
  end

  # The watcher diffs every poll; an unchanged path must cost only the stamp
  # compare, never a pattern match.
  it "does not match unchanged paths against the ignore list" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[content]\nignore = ["_templates"]\n))
        FileUtils.mkdir_p("content/_templates")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\n")
        File.write("content/_templates/n.md", "# n\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        server.watch_spec_builder.run(options).should be_true

        snapshot = server.watch_spec_scan
        Hwaro::Services::Server.watch_spec_ignore_probes = 0
        server.watch_spec_detect(snapshot, snapshot.dup).empty?.should be_true
        Hwaro::Services::Server.watch_spec_ignore_probes.should eq(0)
      end
    end
  end

  it "applies an edited ignore list through a full rebuild" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[content]\nignore = ["README.md"]\n))
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/README.md", "readme\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        server.watch_spec_builder.run(options).should be_true
        File.exists?("public/README/index.html").should be_false

        before = server.watch_spec_scan
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n))
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.needs_full_rebuild?.should be_true
        server.watch_spec_apply(changeset, options)
        File.exists?("public/README/index.html").should be_true
      end
    end
  end

  # Ignoring a partials folder hides it from discovery, not from
  # `include_md` or `load_data()`: an edit must re-render the readers.
  it "rebuilds when an ignored include_md or load_data source changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[content]\nignore = ["_snippets"]\n))
        FileUtils.mkdir_p("content/_snippets")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", %({{ content }}|{{ load_data(path="content/_snippets/d.json").v }}))
        File.write("content/_snippets/s.md", "snippet one\n")
        File.write("content/_snippets/d.json", %({"v": "data one"}))
        File.write("content/_snippets/other.md", "unread\n")
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\n{{ include_md(path=\"content/_snippets/s.md\") }}\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        server.watch_spec_builder.run(options).should be_true
        File.read("public/p/index.html").should contain("snippet one")
        Dir.exists?("public/_snippets").should be_false

        before = server.watch_spec_scan
        File.write("content/_snippets/s.md", "snippet two, longer\n")
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.needs_full_rebuild?.should be_true
        server.watch_spec_apply(changeset, options)
        File.read("public/p/index.html").should contain("snippet two")

        before = server.watch_spec_scan
        File.write("content/_snippets/d.json", %({"v": "data two, longer"}))
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.needs_full_rebuild?.should be_true
        server.watch_spec_apply(changeset, options)
        File.read("public/p/index.html").should contain("data two")
        Dir.exists?("public/_snippets").should be_false

        # A file of the same folder that nothing reads stays no change.
        before = server.watch_spec_scan
        File.write("content/_snippets/other.md", "still unread, longer\n")
        server.watch_spec_detect(before, server.watch_spec_scan).empty?.should be_true
      end
    end
  end
end

# `[highlight] lexers_dir` grammars feed every highlighted page: the
# directory is watched, and an edit, an added file or a removed one takes
# the full rebuild that re-registers them.
describe "serve: [highlight] lexers_dir grammars" do
  grammar = ->(keywords : String) do
    <<-XML
      <lexer><config><name>MyDSL</name></config><rules><state name="root">
      <rule pattern="\\b(#{keywords})\\b"><token type="Keyword"/></rule>
      <rule pattern="[\\s\\S]"><token type="Text"/></rule>
      </state></rules></lexer>
      XML
  end

  it "re-highlights pages when a grammar is added or edited" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[highlight]\nlexers_dir = "lexers"\n))
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\n\n```mydsl\nlet x\n```\n")

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, highlight: true)
        options.serve_mode = true
        options.preserve_output = true
        with_captured_log { server.watch_spec_builder.run(options).should be_true }
        File.read("public/p/index.html").should contain(%(hljs">let x))
        server.watch_spec_resolve_roots.should eq(["lexers"])

        before = server.watch_spec_scan
        FileUtils.mkdir_p("lexers")
        File.write("lexers/mydsl.xml", grammar.call("let"))
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.added_files.should eq(["lexers/mydsl.xml"])
        server.watch_spec_apply(changeset, options)
        File.read("public/p/index.html").should contain(%(<span class="hljs-keyword">let</span> x))

        before = server.watch_spec_scan
        File.write("lexers/mydsl.xml", grammar.call("emit"))
        File.touch("lexers/mydsl.xml", Time.local + 2.seconds)
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.modified_data.should eq(["lexers/mydsl.xml"])
        changeset.rebuild_strategy.should eq(:full)
        server.watch_spec_apply(changeset, options)
        File.read("public/p/index.html").should contain(%(hljs">let x))
      end
    end
  ensure
    Hwaro::Content::Processors::CustomLexers.apply(Hwaro::Models::Config.new)
  end

  it "sends a grammar under a fixed root to the full rebuild, not that root's bucket" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[highlight]\nlexers_dir = "templates/lexers"\n))
        FileUtils.mkdir_p("templates/lexers")
        File.write("templates/page.html", "{{ content }}")
        File.write("templates/lexers/mydsl.xml", grammar.call("let"))

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, highlight: true)
        options.serve_mode = true
        with_captured_log { server.watch_spec_builder.run(options).should be_true }
        # Already scanned through templates/; no second root.
        server.watch_spec_resolve_roots.should be_empty

        before = server.watch_spec_scan
        File.write("templates/lexers/mydsl.xml", grammar.call("emit"))
        File.touch("templates/lexers/mydsl.xml", Time.local + 2.seconds)
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.modified_templates.should be_empty
        changeset.modified_data.should eq(["templates/lexers/mydsl.xml"])
      end
    end
  ensure
    Hwaro::Content::Processors::CustomLexers.apply(Hwaro::Models::Config.new)
  end

  it "ignores byte-identical grammar rewrites from build hooks" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n[highlight]\nlexers_dir = "lexers"\n))
        FileUtils.mkdir_p("lexers")
        path = "lexers/mydsl.xml"
        File.write(path, grammar.call("let"))
        File.touch(path, Time.utc - 10.seconds)

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, highlight: true)
        options.serve_mode = true
        with_captured_log { server.watch_spec_builder.run(options).should be_true }
        server.watch_spec_resolve_roots.should eq(["lexers"])

        before = server.watch_spec_scan
        File.touch(path, Time.utc - 5.seconds)
        rewritten = server.watch_spec_scan
        rewritten[path].mtime.should_not eq(before[path].mtime)
        server.watch_spec_detect(before, rewritten).empty?.should be_true

        File.write(path, grammar.call("mut"))
        File.touch(path, Time.utc - 3.seconds)
        server.watch_spec_detect(rewritten, server.watch_spec_scan).modified_data.should eq([path])
      end
    end
  ensure
    Hwaro::Content::Processors::CustomLexers.apply(Hwaro::Models::Config.new)
  end

  it "re-highlights pages when a grammar is under an ignored content directory" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          title = "t"
          base_url = "https://example.com"
          [highlight]
          lexers_dir = "content/lexers"
          [content]
          ignore = ["lexers/**"]
          TOML
        FileUtils.mkdir_p("content/lexers")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/p.md", "+++\ntitle = \"P\"\n+++\n\n```mydsl\nlet x\n```\n")
        path = "content/lexers/mydsl.xml"
        File.write(path, grammar.call("let"))

        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, highlight: true)
        options.serve_mode = true
        options.preserve_output = true
        with_captured_log { server.watch_spec_builder.run(options).should be_true }
        File.read("public/p/index.html").should contain(%(<span class="hljs-keyword">let</span> x))

        before = server.watch_spec_scan
        File.write(path, grammar.call("emit"))
        changeset = server.watch_spec_detect(before, server.watch_spec_scan)
        changeset.modified_data.should eq([path])
        server.watch_spec_apply(changeset, options)
        File.read("public/p/index.html").should contain(%(hljs">let x))
      end
    end
  ensure
    Hwaro::Content::Processors::CustomLexers.apply(Hwaro::Models::Config.new)
  end
end

describe "serve: watch root traversal" do
  it "skips editor state but keeps publishable dotfiles and directories with backup-like names" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        {"static/.well-known", "static/assets.tmp", "static/.git", "static/sub/.obsidian", "static/.vscode", "static/.idea"}.each do |folder|
          FileUtils.mkdir_p(folder)
          File.write("#{folder}/file.txt", "v1")
        end
        server = Hwaro::Services::Server.new
        before = server.watch_spec_scan
        before.keys.sort!.should eq(["static/.well-known/file.txt", "static/assets.tmp/file.txt"])
        File.write("static/sub/.obsidian/file.txt", "changed")
        File.write("static/.well-known/file.txt", "changed")
        change = server.watch_spec_detect(before, server.watch_spec_scan(before))
        change.all_changed_files.should eq(["static/.well-known/file.txt"])
      end
    end
  end

  it "does not open excluded subtrees during polling" do
    posix_only!("chmod-based permissions")
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        folder = "content/notes/.obsidian"
        FileUtils.mkdir_p(folder)
        File.chmod(folder, 0o000)
        begin
          next if File::Info.readable?(folder)
          Hwaro::Services::Server.new.watch_spec_scan
          Dir.take_denied(folder).should be_empty
        ensure
          File.chmod(folder, 0o755)
        end
      end
    end
  end

  it "refreshes nested files when the static root link switches between trees with identical stamps" do
    posix_only!("directory symlinks need privileges on Windows")
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "t"\nbase_url = "https://example.com"\n))
        Dir.mkdir("content")
        File.write("content/p.md", "Hello")
        time = Time.utc - 2.hours
        {"one", "two"}.each do |tree|
          FileUtils.mkdir_p("#{tree}/css")
          File.write("#{tree}/css/app.css", tree)
          File.touch("#{tree}/css/app.css", time)
        end
        File.symlink("one", "static")
        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false)
        options.serve_mode = true
        server.watch_spec_builder.run(options).should be_true
        File.read("public/css/app.css").should eq("one")
        before = server.watch_spec_scan

        File.symlink("two", "replacement")
        File.rename("replacement", "static")
        after = server.watch_spec_scan(before)
        change = server.watch_spec_detect(before, after)
        change.modified_static.should eq(["static/css/app.css"])
        server.watch_spec_apply(change, options)
        File.read("public/css/app.css").should eq("two")
        server.watch_spec_scan(after).should eq(after)
      end
    end
  end

  # The build rewrites that file each time, so watching it never ends.
  it "does not watch a file through a link into .hwaro or out of the project" do
    posix_only!("symlinks need privileges on Windows")
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "site", ".hwaro", "serve"))
      File.write(File.join(dir, "outside.json"), "{}")
      Dir.cd(File.join(dir, "site")) do
        File.write("config.toml", "title = \"t\"\n")
        {"data", "content", "shared"}.each { |name| Dir.mkdir(name) }
        File.write(".hwaro/serve/search.json", "[]")
        File.write("shared/ok.json", "{}")
        File.symlink("../.hwaro/serve/search.json", "data/loop.json")
        File.symlink("../../outside.json", "data/outside.json")
        File.symlink("../shared/ok.json", "data/ok.json")
        File.symlink("../.hwaro/serve/search.json", "content/loop.md")
        watched = Hwaro::Services::Server.new.watch_spec_scan.keys.map { |path| File.basename(path) }
        watched.should contain("ok.json")
        (watched & ["loop.json", "outside.json", "loop.md"]).should be_empty
      end
    end
  end

  it "watches a grammar through a link out of the project, as the build reads it" do
    posix_only!("symlinks need privileges on Windows")
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "site", "grammars"))
      File.write(File.join(dir, "zz.xml"), "<lexer/>")
      Dir.cd(File.join(dir, "site")) do
        File.write("config.toml", "title = \"t\"\n[highlight]\nenabled = true\nmode = \"server\"\nlexers_dir = \"grammars\"\n")
        File.symlink("../../zz.xml", "grammars/zz.xml")
        File.symlink("../../zz.xml", "grammars/other.txt")
        server = Hwaro::Services::Server.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public")
        with_captured_log { server.watch_spec_builder.run(options) }
        server.watch_spec_resolve_roots.should eq(["grammars"])
        watched = server.watch_spec_scan.keys
        watched.should contain("grammars/zz.xml")
        watched.should_not contain("grammars/other.txt")
      end
    end
  end
end

describe "serve: rendered bodies" do
  it "releases unused HTML and restores the content pipeline when an edit enables a feed" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        FileUtils.mkdir_p("content/posts")
        FileUtils.mkdir_p("templates/shortcodes")
        File.write("config.toml", %(title = "Test"\nbase_url = "https://example.org"))
        File.write("templates/page.html", "{{ content | safe }}")
        File.write("templates/section.html", "{{ section.title }}")
        File.write("templates/shortcodes/note.html", "Expanded note")
        File.write("content/_index.md", "+++\ntitle = \"Posts\"\n+++\n")
        # A root feed can include an untouched post through a transparent
        # subsection, even when the post is outside the edit's render set.
        File.write("content/posts/_index.md", "+++\ntransparent = true\n+++\n")
        path = "content/posts/post.md"
        File.write(path, "+++\ntitle = \"Article\"\ndate = 2024-02-03\n+++\n{{ note() }}\n")
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true)
        builder = Hwaro::Services::Server.new.watch_spec_builder
        builder.run(options).should be_true
        File.read("public/posts/post/index.html").should contain("Expanded note")
        page = builder.site.not_nil!.pages.first
        page.raw_content.should contain("note()")
        page.content.should be_empty

        File.write(path, File.read(path) + "\n**Changed**\n")
        builder.run_incremental([path], options).should be_true
        File.read("public/posts/post/index.html").should contain("<strong>Changed</strong>")
        page.content.should be_empty

        File.write("content/_index.md", "+++\ntitle = \"Posts\"\ngenerate_feeds = true\n+++\n")
        builder.run_incremental(["content/_index.md"], options).should be_true
        rss = File.read("public/rss.xml")
        rss.should contain("Expanded note")
        rss.should_not contain("note()")
        page.content.should contain("<strong>Changed</strong>")
      end
    end
  end

  it "keeps expanded HTML for search on cold and warm starts without changing library builders" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates/shortcodes")
        File.write("config.toml", %(title = "Test"\nbase_url = "https://example.org"))
        File.write("templates/page.html", "{{ content | safe }}")
        File.write("templates/shortcodes/note.html", "Expanded note")
        File.write("content/post.md", "{{ note() }}\n")
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true, serve_mode: true, parallel: false)
        library = Hwaro::Core::Build::Builder.new
        library.run(options).should be_true
        library.site.not_nil!.pages.first.content.should contain("Expanded note")

        File.write("config.toml", File.read("config.toml") + "\n[search]\nenabled = true\n")
        2.times do
          builder = Hwaro::Services::Server.new.watch_spec_builder
          builder.run(options).should be_true
          builder.site.not_nil!.pages.first.content.should contain("Expanded note")
          File.read("public/search.json").should contain("Expanded note")
        end
      end
    end
  end
end
