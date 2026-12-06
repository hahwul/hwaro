require "../spec_helper"
require "../../src/services/server/server"
require "http/client"

# Regression coverage for serve rebuilds that left output behind which a cold
# build of the same final source does not produce.
#
# Reopened for the private seams; names are prefixed so they can't collide
# with the shims other spec files install.
module Hwaro
  module Services
    class Server
      def orphan_builder : Hwaro::Core::Build::Builder
        @builder
      end

      def orphan_apply_changeset(changeset : ChangeSet, options : Config::Options::BuildOptions)
        apply_changeset(changeset, options)
      end
    end
  end
end

private def orphan_options : Hwaro::Config::Options::BuildOptions
  options = Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public",
    parallel: false,
    highlight: false,
  )
  options.serve_mode = true
  # What the watcher's rebuild options carry: rebuilds write over the
  # previous output instead of wiping it.
  options.preserve_output = true
  options
end

private def write_tagged_site
  File.write("config.toml", <<-TOML
    title = "Tagged"
    base_url = "https://example.com"

    [[taxonomies]]
    name = "tags"
    feed = true
    TOML
  )
  FileUtils.mkdir_p("content/posts")
  FileUtils.mkdir_p("templates")
  File.write("templates/page.html", "<html><body>{{ page.title }}</body></html>")
  File.write("templates/taxonomy.html", "<html><body>index</body></html>")
  File.write("templates/taxonomy_term.html", "<html><body>term</body></html>")
  File.write("content/posts/keep.md", "---\ntitle: Keep\ntags: [shared]\n---\nkeep")
  File.write("content/posts/gone.md", "---\ntitle: Gone\ntags: [shared, lonely]\n---\ngone")
end

describe "serve orphaned outputs" do
  # Taxonomy term pages have no source file, so only the `--cache` Finalize
  # prune ever removed one — a plain `hwaro serve` kept serving `/tags/lonely/`
  # (and its feed) after the last post carrying the tag was deleted.
  it "removes a term page whose last post was deleted (full rebuild)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/tags/lonely/index.html").should be_true
        File.exists?("public/tags/lonely/rss.xml").should be_true

        File.delete("content/posts/gone.md")
        changeset = Hwaro::Services::ChangeSet.new(
          modified_content: [] of String, modified_templates: [] of String,
          modified_static: [] of String, added_files: [] of String,
          removed_files: ["content/posts/gone.md"], config_changed: false,
        )
        server.orphan_apply_changeset(changeset, options)

        Dir.exists?("public/tags/lonely").should be_false
        File.exists?("public/tags/shared/index.html").should be_true
        File.exists?("public/tags/index.html").should be_true
      end
    end
  end

  it "removes a term page an incremental edit re-tagged away" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/tags/lonely/index.html").should be_true

        File.write("content/posts/gone.md", "---\ntitle: Gone\ntags: [shared]\n---\ngone")
        server.orphan_builder.run_incremental(["content/posts/gone.md"], options).should be_true

        Dir.exists?("public/tags/lonely").should be_false
        File.exists?("public/tags/shared/index.html").should be_true
      end
    end
  end

  # Alias stubs and `/page/N/` files are recorded only in a page's `--cache`
  # entry, so without `--cache` nothing ever deleted the ones a later render
  # stopped writing — and incremental rebuilds skip the cache prune even with
  # it.
  it "removes an alias stub the page no longer declares (incremental)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.write("content/posts/keep.md", "---\ntitle: Keep\naliases: [/old-keep/]\n---\nkeep")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/old-keep/index.html").should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\n---\nkeep")
        server.orphan_builder.run_incremental(["content/posts/keep.md"], options).should be_true

        Dir.exists?("public/old-keep").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end
  end

  it "removes the alias stubs of a deleted page (full rebuild)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.write("content/posts/gone.md", "---\ntitle: Gone\naliases: [/old-gone/]\n---\ngone")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/old-gone/index.html").should be_true

        File.delete("content/posts/gone.md")
        server.orphan_builder.run(options).should be_true

        Dir.exists?("public/old-gone").should be_false
      end
    end
  end

  it "keeps a stub another page takes over in the same rebuild" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.write("content/posts/gone.md", "---\ntitle: Gone\naliases: [/moved/]\n---\ngone")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true

        File.write("content/posts/gone.md", "---\ntitle: Gone\n---\ngone")
        File.write("content/posts/keep.md", "---\ntitle: Keep\naliases: [/moved/]\n---\nkeep")
        server.orphan_builder.run(options).should be_true

        File.read("public/moved/index.html").should contain("/posts/keep/")
      end
    end
  end

  it "removes a pagination page a shrinking section no longer fills" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.write("content/posts/_index.md", "---\ntitle: Posts\npaginate: 1\n---\n")
        File.write("templates/section.html", "<html><body>{{ section.title }}</body></html>")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/posts/page/2/index.html").should be_true

        File.write("content/posts/_index.md", "---\ntitle: Posts\npaginate: 5\n---\n")
        server.orphan_builder.run_incremental(["content/posts/_index.md"], options).should be_true

        Dir.exists?("public/posts/page/2").should be_false
        File.exists?("public/posts/index.html").should be_true
      end
    end
  end

  # Without `--cache` the claims diff that prunes source-less generated
  # outputs had nothing to diff against, so every CSS save in a serve session
  # left the previous fingerprinted bundle behind.
  it "drops a superseded fingerprinted bundle on a full rebuild" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.open("config.toml", "a") do |io|
          io << "\n[assets]\nenabled = true\nfingerprint = true\n\n"
          io << "[[assets.bundles]]\nname = \"main.css\"\nfiles = [\"css/a.css\"]\n"
        end
        FileUtils.mkdir_p("static/css")
        File.write("static/css/a.css", "body{color:red}")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        first = Dir.glob("public/assets/main.*.css")
        first.size.should eq(1)

        File.write("static/css/a.css", "body{color:blue}")
        server.orphan_builder.run(options).should be_true

        bundles = Dir.glob("public/assets/main.*.css")
        bundles.size.should eq(1)
        bundles.should_not eq(first)
      end
    end
  end

  it "drops the AMP tree once [amp] is switched off" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        base = File.read("config.toml")
        File.write("config.toml", base + "\n[amp]\nenabled = true\nsections = [\"posts\"]\n")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/amp/posts/keep/index.html").should be_true

        File.write("config.toml", base)
        server.orphan_builder.run(options).should be_true

        Dir.exists?("public/amp").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end
  end

  it "prunes a disabled output format after recovering from a pre-build hook failure" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        base = File.read("config.toml")
        File.write("config.toml", base + "\n[outputs]\npage = [\"json\"]\n")
        File.write("templates/page.json.jinja", %({"title":"{{ page.title }}"}))
        builder = Hwaro::Services::Server.new.orphan_builder
        options = orphan_options
        html = "public/posts/keep/index.html"
        json = "public/posts/keep/index.json"

        builder.run(options).should be_true
        File.read(json).should eq(%({"title":"Keep"}))

        File.write("config.toml", base + "\n[build]\nhooks.pre = [\"exit 17\"]\n")
        expect_raises(Hwaro::HwaroError, "hooks.pre command failed") do
          builder.run(options)
        end
        File.read(json).should eq(%({"title":"Keep"}))

        File.write("config.toml", base)
        builder.run(options).should be_true
        File.read(html).should contain("Keep")
        File.exists?(json).should be_false
      end
    end
  end

  it "cleans the previous session's output after recovering from a failed startup build" do
    binary = hwaro_binary
    pending! "bin/hwaro not built — run `shards build` first" unless File.exists?(binary)

    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        base = File.read("config.toml")
        options = orphan_options
        options.output_dir = Hwaro::Config::Options::ServeOptions::DEV_OUTPUT_DIR
        Hwaro::Services::Server.new.orphan_builder.run(options).should be_true

        File.delete("content/posts/gone.md")
        File.write("content/posts/new.md", "---\ntitle: New\n---\nnew")
        File.write("config.toml", base + "\n[build]\nhooks.pre = [\"exit 17\"]\n")
        port = TCPServer.open("127.0.0.1", 0, &.local_address.port)
        process = Process.new(binary, ["serve", "--json", "--no-live-reload", "-p", port.to_s],
          chdir: dir, output: Process::Redirect::Pipe, error: Process::Redirect::Close)
        begin
          ready = Channel(String?).new(1)
          spawn { ready.send(process.output.gets) }
          select
          when line = ready.receive
            JSON.parse(line || "")["event"].as_s.should eq("ready")
          when timeout(15.seconds)
            fail "serve did not signal readiness after the startup build failed"
          end

          HTTP::Client.new("127.0.0.1", port) do |client|
            client.connect_timeout = 2.seconds
            client.read_timeout = 5.seconds
            client.get("/posts/gone/").status_code.should eq(200)
            File.write("config.toml", base)

            deadline = Time.instant + 15.seconds
            until client.get("/posts/new/").status_code == 200
              fail "serve did not rebuild after the configuration was fixed" if Time.instant >= deadline
              sleep 100.milliseconds
            end
            client.get("/posts/gone/").status_code.should eq(404)
          end
        ensure
          process.terminate unless process.terminated?
          process.wait
        end
      end
    end
  end

  # A full serve rebuild (config/data edit, or a file added alongside the
  # edit) renders only the new site and never looked back at the old one's
  # page outputs.
  it "removes the old output of a page a full rebuild moved" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/posts/keep/index.html").should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: kept\ntags: [shared]\n---\nkeep")
        server.orphan_builder.run(options).should be_true

        File.exists?("public/posts/kept/index.html").should be_true
        Dir.exists?("public/posts/keep").should be_false
      end
    end
  end

  it "removes the output of a page a full rebuild drafted" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\ndraft: true\n---\nkeep")
        server.orphan_builder.run(options).should be_true

        Dir.exists?("public/posts/keep").should be_false
      end
    end
  end

  it "removes the output of a page an incremental edit turned render = false" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\nrender: false\ntags: [shared]\n---\nkeep")
        server.orphan_builder.run_incremental(["content/posts/keep.md"], options).should be_true

        Dir.exists?("public/posts/keep").should be_false
      end
    end
  end

  # `generate_feeds` lives in a section's front matter, so turning it off is
  # an incremental edit, and incremental passes run no claims diff.
  it "removes a section feed an incremental edit turned off" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.write("templates/section.html", "<html><body>{{ section.title }}</body></html>")
        File.write("content/posts/_index.md", "---\ntitle: Posts\ngenerate_feeds: true\n---\n")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/posts/rss.xml").should be_true

        File.write("content/posts/_index.md", "---\ntitle: Posts\n---\n")
        server.orphan_builder.run_incremental(["content/posts/_index.md"], options).should be_true
        File.exists?("public/posts/rss.xml").should be_false
      end
    end
  end

  # The neighbour edit pulled the page's old lower/higher into the render
  # set, which rewrote the file the exclusion pass had just pruned.
  it "keeps a page drafted in the same save as its neighbour unpublished (incremental)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/posts/gone/index.html").should be_true

        File.write("content/posts/gone.md", "---\ntitle: Gone\ndraft: true\n---\ngone")
        File.write("content/posts/keep.md", "---\ntitle: Keep\ntags: [shared]\n---\nkeep edited")
        server.orphan_builder.run_incremental(["content/posts/gone.md", "content/posts/keep.md"], options).should be_true

        Dir.exists?("public/posts/gone").should be_false
        File.read("public/posts/keep/index.html").should contain("Keep")
      end
    end
  end

  it "keeps a page drafted in the same save as its neighbour unpublished (content + template)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true

        File.write("content/posts/gone.md", "---\ntitle: Gone\ndraft: true\n---\ngone")
        File.write("content/posts/keep.md", "---\ntitle: Keep\ntags: [shared]\n---\nkeep edited")
        File.write("templates/page.html", "<html><body class=\"v2\">{{ page.title }}</body></html>")
        server.orphan_builder.run_incremental_then_rerender(["content/posts/gone.md", "content/posts/keep.md"], options).should be_true

        Dir.exists?("public/posts/gone").should be_false
        File.read("public/posts/keep/index.html").should contain("v2")
      end
    end
  end

  # A failed build never reaches Finalize, and the next build's "previous"
  # baselines were taken from its half-built state, so a source deleted while
  # the site was broken stayed published after the recovery build.
  it "prunes the output of sources deleted while a build was failing" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        FileUtils.mkdir_p("static")
        File.write("static/f.zip", "zip")
        server = Hwaro::Services::Server.new
        options = orphan_options
        server.orphan_builder.run(options).should be_true
        File.exists?("public/posts/gone/index.html").should be_true
        File.exists?("public/f.zip").should be_true

        good_template = File.read("templates/page.html")
        File.write("templates/page.html", "{% if %}")
        File.delete("content/posts/gone.md")
        File.delete("static/f.zip")
        failed = begin
          with_captured_log { server.orphan_builder.run(options) }
          false
        rescue
          true
        end
        # Whether it raised or returned false, it must not have recovered.
        File.exists?("public/posts/gone/index.html").should be_true if failed

        File.write("templates/page.html", good_template)
        server.orphan_builder.run(options).should be_true

        Dir.exists?("public/posts/gone").should be_false
        File.exists?("public/f.zip").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end
  end

  # With `--cache` the Finalize prune read only the cache file, and a rebuild
  # that fails saves none: the page it had already written at a new URL stayed
  # published after the edit was undone.
  it "removes the output of a page move a failed rebuild made (--cache)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_tagged_site
        File.write("config.toml", File.read("config.toml") + "\n[links]\nbroken_internal = \"error\"\n")
        server = Hwaro::Services::Server.new
        options = orphan_options
        options.cache = true
        server.orphan_builder.run(options).should be_true

        # The strict link check raises after the fan-out wrote the page.
        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: moved\ntags: [shared]\n---\n[x](@/missing.md)")
        expect_raises(Hwaro::HwaroError) do
          with_captured_log { server.orphan_builder.run_incremental(["content/posts/keep.md"], options) }
        end
        File.exists?("public/posts/moved/index.html").should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\ntags: [shared]\n---\nkeep")
        server.orphan_builder.run(options).should be_true

        Dir.exists?("public/posts/moved").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end
  end
end
