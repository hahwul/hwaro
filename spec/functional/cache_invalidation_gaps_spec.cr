require "../support/build_helper"

# =============================================================================
# `build --cache` must converge on the same bytes a clean build produces.
#
# Each example below is a case where it did not:
#   * an output-affecting CLI flag (--minify, --skip-highlighting) was absent
#     from the invalidation key, so a warm build re-published unprocessed HTML
#   * a page's [extra] table and its content-derived values (summary,
#     word_count, reading_time) were absent from the page-set fingerprint, so
#     listings kept the previous build's values
#   * a static file whose mtime moved BACKWARDS (git checkout / stash pop /
#     rsync --times) was never re-copied
#   * alternating output directories left the older tree permanently stale
# =============================================================================

private CACHE_CONFIG = <<-TOML
  title = "Cache Site"
  base_url = "http://localhost"
  TOML

private def run_builder(output_dir : String, cache : Bool, minify : Bool, highlight : Bool, workers : Int32)
  builder = Hwaro::Core::Build::Builder.new
  Hwaro::Content::Hooks.all.each { |h| builder.register(h) }
  builder.run(Hwaro::Config::Options::BuildOptions.new(
    output_dir: output_dir, parallel: false, cache: cache,
    minify: minify, highlight: highlight, workers: workers))
end

private def cached_build(output_dir : String = "public", minify : Bool = false,
                         highlight : Bool = false, workers : Int32 = 0)
  run_builder(output_dir, true, minify, highlight, workers)
end

private def clean_build(output_dir : String = "public", minify : Bool = false,
                        highlight : Bool = false)
  FileUtils.rm_rf(output_dir)
  FileUtils.rm_rf(".hwaro_cache.json")
  run_builder(output_dir, false, minify, highlight, 0)
end

# A listing template: it iterates `site.pages`, which is what marks a template
# as page-set dependent and therefore subject to the set fingerprint.
private def listing_project(listing_body : String)
  File.write("config.toml", CACHE_CONFIG)
  FileUtils.mkdir_p("content/posts")
  FileUtils.mkdir_p("templates")
  File.write("content/index.md", "---\ntitle: Home\n---\nHome")
  File.write("templates/index.html",
    "{% for p in site.pages %}#{listing_body}{% endfor %}")
  File.write("templates/page.html", "{{ content }}")
  File.write("templates/section.html", "{{ content }}")
end

describe "cache: output-affecting CLI flags" do
  it "re-renders cached pages when --minify is added" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("content/about.md", "---\ntitle: About\n---\nAbout body")
        File.write("templates/page.html", "<html>\n  <body>\n    {{ content }}\n  </body>\n</html>")

        cached_build
        cached_build(minify: true)
        warm = File.read("public/about/index.html")

        clean_build(minify: true)
        clean = File.read("public/about/index.html")

        warm.should eq(clean)
      end
    end
  end

  it "re-renders cached pages when --skip-highlighting is added" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", "#{CACHE_CONFIG}\n\n[highlight]\nenabled = true\nmode = \"server\"\n")
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("content/code.md", "---\ntitle: Code\n---\n\n```ruby\nputs 1\n```\n")
        File.write("templates/page.html", "{{ content }}")

        cached_build(highlight: true)
        cached_build(highlight: false)
        warm = File.read("public/code/index.html")

        clean_build(highlight: false)
        clean = File.read("public/code/index.html")

        warm.should eq(clean)
      end
    end
  end

  it "keeps the cache warm for flags that do not change output" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("content/about.md", "---\ntitle: About\n---\nAbout body")
        File.write("templates/page.html", "{{ content }}")

        cached_build
        mark_cached_output("public/about/index.html")

        # --jobs / --no-parallel must not force a re-render.
        cached_build(workers: 4)
        expect_cached_output("public/about/index.html")
      end
    end
  end
end

describe "cache: page-set fingerprint covers what listings read" do
  it "re-renders listings when a page's [extra] changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        listing_project("[{{ p.extra.badge }}]")
        File.write("content/posts/ext.md", "+++\ntitle = \"Ext\"\n\n[extra]\nbadge = \"V1\"\n+++\n\nbody\n")
        backdate_cache_input("content/posts/ext.md")

        cached_build
        File.read("public/index.html").should contain("[V1]")

        File.write("content/posts/ext.md", "+++\ntitle = \"Ext\"\n\n[extra]\nbadge = \"V2\"\n+++\n\nbody\n")
        cached_build
        warm = File.read("public/index.html")

        clean_build
        warm.should eq(File.read("public/index.html"))
        warm.should contain("[V2]")
        warm.should_not contain("[V1]")
      end
    end
  end

  it "re-renders listings when a page body changes its summary and word count" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        listing_project("[{{ p.summary }}|{{ p.word_count }}]")
        File.write("content/posts/sum.md",
          "---\ntitle: Sum\n---\nLEAD ONE.\n\n<!-- more -->\n\ntail\n")
        backdate_cache_input("content/posts/sum.md")

        cached_build
        File.read("public/index.html").should contain("LEAD ONE.")

        File.write("content/posts/sum.md",
          "---\ntitle: Sum\n---\nLEAD TWO CHANGED.\n\n<!-- more -->\n\ntail with several more words appended here\n")
        cached_build
        warm = File.read("public/index.html")

        clean_build
        warm.should eq(File.read("public/index.html"))
        warm.should contain("LEAD TWO CHANGED.")
        warm.should_not contain("LEAD ONE.")
      end
    end
  end

  # A field named through a filter argument is a read too: the documented
  # `selectattr("extra.featured")`, and `selectattr("word_count", ">", 4)`.
  it "re-renders listings that name a field through a positional filter argument" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        listing_project("")
        File.write("templates/index.html",
          %({% for p in site.pages | selectattr("extra.featured") %}[{{ p.title }}]{% endfor %}) +
          %({% for p in site.pages | selectattr("word_count", ">", 4) %}<{{ p.title }}>{% endfor %}))
        File.write("content/posts/a.md", "+++\ntitle = \"Alpha\"\n\n[extra]\nfeatured = true\n+++\n\none two\n")
        File.write("content/posts/b.md", "+++\ntitle = \"Beta\"\n+++\n\none two\n")
        backdate_cache_input("content/posts/b.md")
        File.write("content/posts/c.md", "+++\ntitle = \"Gamma\"\n+++\n\none two\n")
        backdate_cache_input("content/posts/c.md")

        cached_build
        File.read("public/index.html").should eq("[Alpha]")

        File.write("content/posts/b.md", "+++\ntitle = \"Beta\"\n\n[extra]\nfeatured = true\n+++\n\none two\n")
        cached_build
        File.read("public/index.html").should eq("[Alpha][Beta]")

        File.write("content/posts/c.md", "+++\ntitle = \"Gamma\"\n+++\n\none two three four five\n")
        cached_build
        warm = File.read("public/index.html")

        clean_build
        warm.should eq(File.read("public/index.html"))
        warm.should eq("[Alpha][Beta]<Gamma>")
      end
    end
  end

  # A page's `translations` are derived from its counterparts: one turning
  # into a `redirect_to` stub leaves every switcher it was in, so listings
  # printing them must re-render.
  it "re-renders listings when a translation becomes a redirect stub" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        listing_project("[{{ p.title }}{% for t in p.translations %}:{{ t.code }}{% endfor %}]")
        File.write("config.toml", CACHE_CONFIG + "\ndefault_language = \"en\"\n\n[languages.en]\nweight = 1\n\n[languages.ko]\nweight = 2\n")
        File.write("content/posts/a.md", "---\ntitle: A\n---\na\n")
        backdate_cache_input("content/posts/a.md")
        File.write("content/posts/a.ko.md", "---\ntitle: Ka\n---\na\n")

        cached_build
        File.read("public/index.html").should contain("[Ka:en:ko]")

        File.write("content/posts/a.md", "---\ntitle: A\nredirect_to: https://other.example/\n---\na\n")
        cached_build
        warm = File.read("public/index.html")

        clean_build
        warm.should eq(File.read("public/index.html"))
        warm.should contain("[Ka]")
      end
    end
  end

  # `site.authors` is aggregated from every page's `authors`.
  it "re-renders a page listing site.authors when a page's authors change" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        listing_project("")
        File.write("templates/index.html", "{% for id, a in site.authors %}[{{ a.name }}]{% endfor %}")
        File.write("content/posts/a.md", "+++\ntitle = \"Alpha\"\nauthors = [\"ann\"]\n+++\n\nbody\n")
        File.write("content/posts/b.md", "+++\ntitle = \"Beta\"\nauthors = [\"ann\"]\n+++\n\nbody\n")
        backdate_cache_input("content/posts/b.md")

        cached_build
        File.read("public/index.html").should eq("[ann]")

        File.write("content/posts/b.md", "+++\ntitle = \"Beta\"\nauthors = [\"bob\"]\n+++\n\nbody\n")
        cached_build
        warm = File.read("public/index.html")

        clean_build
        warm.should eq(File.read("public/index.html"))
        warm.should contain("[bob]")
      end
    end
  end

  it "leaves listings cached when no listing template reads those fields" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        # The listing reads only title/url, so a body edit must NOT re-render it.
        listing_project("[{{ p.title }}]")
        File.write("content/posts/body.md", "---\ntitle: Body\n---\noriginal body\n")
        backdate_cache_input("content/posts/body.md")

        cached_build
        mark_cached_output("public/index.html")

        File.write("content/posts/body.md", "---\ntitle: Body\n---\ncompletely different body\n")
        cached_build

        # The edited page re-rendered...
        File.read("public/posts/body/index.html").should contain("completely different body")
        # ...but the listing, which cannot show the difference, did not.
        expect_cached_output("public/index.html")
      end
    end
  end
end

describe "cache: static files whose mtime moves backwards" do
  it "re-copies a static file restored to an older revision" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        File.write("static/app.js", "VERSION_A")

        cached_build
        File.read("public/app.js").should eq("VERSION_A")

        # git checkout / stash pop / rsync --times: new content, OLDER mtime.
        File.write("static/app.js", "VERSION_B")
        File.touch("static/app.js", Time.utc(2020, 1, 1))

        cached_build
        File.read("public/app.js").should eq("VERSION_B")
      end
    end
  end

  it "still skips an unchanged static file on a warm build" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        File.write("static/app.js", "VERSION_A")
        # Settled, not written a moment ago: a source mtime inside its
        # timestamp tick is not stamped onto the copy (racy-git, #857).
        File.touch("static/app.js", Time.utc - 1.hour)

        cached_build
        source_mtime = File.info("static/app.js").modification_time
        # The copy carries the source mtime, which is what makes the skip an
        # equality test rather than a "destination is newer" test.
        File.info("public/app.js").modification_time.should eq(source_mtime)

        # Mark the destination so a needless re-copy is detectable. Same LENGTH
        # as the source: the skip requires size equality too.
        File.write("public/app.js", "SENTINEL!")
        File.touch("public/app.js", source_mtime)
        cached_build
        File.read("public/app.js").should eq("SENTINEL!")
      end
    end
  end
end

# #859: a copy is stamped with the source mtime, so a same-size rewrite in
# the tick the copy was made in matches it exactly. Touching both sides to a
# settled time is that rewrite, seen by a build that runs 2s or more later.
describe "cache: copies made while their source mtime was racy" do
  it "byte-compares them once the source settles, then trusts the stamp again" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content/post")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("content/post/index.md", "---\ntitle: Post\n---\nPost")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        files = {"static/app.js" => "public/app.js", "content/post/data.txt" => "public/post/data.txt"}
        files.each_key { |src| File.write(src, "VERSION_A") }

        cached_build
        settled = Time.utc - 1.hour
        files.each do |src, dest|
          File.read(dest).should eq("VERSION_A")
          File.write(src, "VERSION_B")
          File.touch(src, settled)
          File.touch(dest, settled)
        end

        cached_build
        files.each_value { |dest| File.read(dest).should eq("VERSION_B") }

        # Settled copies are trusted again: a same-length sentinel survives.
        files.each_value do |dest|
          File.write(dest, "SENTINEL!")
          File.touch(dest, settled)
        end
        cached_build
        files.each_value { |dest| File.read(dest).should eq("SENTINEL!") }
      end
    end
  end
end

describe "cache: alternating output directories" do
  it "refreshes a stale tree when the output directory switches back" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("content/about.md", "---\ntitle: About\n---\nORIGINAL\n")
        backdate_cache_input("content/about.md")
        File.write("templates/page.html", "{{ content }}")

        cached_build("A")
        File.read("A/about/index.html").should contain("ORIGINAL")

        File.write("content/about.md", "---\ntitle: About\n---\nUPDATED\n")

        cached_build("B")
        File.read("B/about/index.html").should contain("UPDATED")

        cached_build("A")
        File.read("A/about/index.html").should contain("UPDATED")
      end
    end
  end

  it "still skips unchanged pages when the output directory does not move" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("content/about.md", "---\ntitle: About\n---\nORIGINAL\n")
        File.write("templates/page.html", "{{ content }}")

        cached_build("A")
        mark_cached_output("A/about/index.html")
        cached_build("A")
        expect_cached_output("A/about/index.html")
      end
    end
  end
end

describe "cache: linked site files" do
  it "refreshes linked pages and copies when the new source has identical file stamps" do
    posix_only!("symlinks need privileges on Windows")
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        %w[content/bundle inputs static templates].each { |path| FileUtils.mkdir_p(path) }
        File.write("content/bundle/index.md", "---\ntitle: Bundle\n---\nBundle")
        File.write("templates/page.html", "{{ content }}")
        stamp = Time.utc(2020, 1, 1)
        %w[one two sun].each do |text|
          File.write("inputs/#{text}.md", "---\ntitle: Linked\n---\n#{text}")
          File.write("inputs/#{text}.txt", text)
          File.touch("inputs/#{text}.md", stamp)
          File.touch("inputs/#{text}.txt", stamp)
        end
        links = {
          "content/linked.md"         => "../inputs/%s.md",
          "static/linked.txt"         => "../inputs/%s.txt",
          "content/bundle/linked.txt" => "../../inputs/%s.txt",
        }
        links.each { |path, target| File.symlink(target % "one", path) }

        cached_build.should be_true
        File.read("public/linked/index.html").should contain(">one<")
        File.read("public/linked.txt").should eq("one")
        File.read("public/bundle/linked.txt").should eq("one")

        links.each do |path, target|
          File.delete(path)
          File.symlink(target % "two", path)
        end
        cached_build.should be_true
        {
          "public/linked/index.html" => File.read("public/linked/index.html").strip,
          "public/linked.txt"        => File.read("public/linked.txt"),
          "public/bundle/linked.txt" => File.read("public/bundle/linked.txt"),
        }.should eq({
          "public/linked/index.html" => "<p>two</p>",
          "public/linked.txt"        => "two",
          "public/bundle/linked.txt" => "two",
        })

        # A regular file can take over the link's name with the same stamp.
        links.each_key do |path|
          File.delete(path)
          File.write(path, File.read("inputs/sun#{File.extname(path)}"))
          File.touch(path, stamp)
        end
        cached_build.should be_true
        File.read("public/linked/index.html").should contain(">sun<")
        File.read("public/linked.txt").should eq("sun")
        File.read("public/bundle/linked.txt").should eq("sun")
      end
    end
  end
end

describe "cache: data files read through load_data()" do
  it "re-reads a symlinked input when both targets have the same size and mtime" do
    posix_only!("symlinks need privileges on Windows")
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        listing_project("")
        File.write("templates/index.html", %({{ load_data("inputs/prices.json").value }}))
        FileUtils.mkdir_p("inputs")
        File.write("inputs/first.json", %({"value":"one"}))
        File.write("inputs/second.json", %({"value":"two"}))
        stamp = Time.utc(2020, 1, 1)
        File.touch("inputs/first.json", stamp)
        File.touch("inputs/second.json", stamp)
        File.symlink("first.json", "inputs/prices.json")

        cached_build.should be_true
        File.read("public/index.html").should eq("one")

        File.delete("inputs/prices.json")
        File.symlink("second.json", "inputs/prices.json")
        cached_build.should be_true
        warm = File.read("public/index.html")
        warm.should eq("two")
        clean_build.should be_true
        File.read("public/index.html").should eq(warm)
      end
    end
  end

  it "re-renders when a data/*.csv changes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("data")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        # `site.data` deliberately never exposes CSV, so the only way to read
        # one is load_data() — which is exactly the path the digest missed.
        File.write("templates/index.html",
          %({% set rows = load_data(path="data/team.csv") %}) +
          "{% for row in rows %}CELL:{{ row[0] }};{% endfor %}")
        File.write("templates/page.html", "{{ content }}")
        File.write("data/team.csv", "name\nAlice\n")

        cached_build
        File.read("public/index.html").should contain("CELL:Alice;")

        File.write("data/team.csv", "name\nZORBA\n")
        cached_build
        File.read("public/index.html").should contain("CELL:ZORBA;")
        File.read("public/index.html").should_not contain("CELL:Alice;")
      end
    end
  end

  # The example above flaked on CI: the data digest DID move and the page DID
  # re-render, but load_data() answered from its process-wide memo, which is
  # keyed by millisecond mtime — and a rewrite that lands inside the same
  # filesystem timestamp tick (ext4's coarse clock, 1–10ms) keeps the previous
  # mtime. The memo must not outlive the build that filled it. Pinning the
  # mtime explicitly makes the same-tick case deterministic.
  it "re-renders from the new bytes when a data/*.csv is rewritten within one mtime tick" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("data")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("templates/index.html",
          %({% set rows = load_data(path="data/team.csv") %}) +
          "{% for row in rows %}CELL:{{ row[0] }};{% endfor %}")
        File.write("templates/page.html", "{{ content }}")
        File.write("data/team.csv", "name\nAlice\n")

        cached_build
        File.read("public/index.html").should contain("CELL:Alice;")

        stamp = File.info("data/team.csv").modification_time
        File.write("data/team.csv", "name\nZORBA\n") # same size
        File.touch("data/team.csv", stamp)           # same mtime
        cached_build
        File.read("public/index.html").should contain("CELL:ZORBA;")
        File.read("public/index.html").should_not contain("CELL:Alice;")
      end
    end
  end
end

describe "cache: static files edited inside the mtime tolerance" do
  it "keeps bundle assets ahead of identically stamped static copies and restores static fallbacks" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content/post")
        FileUtils.mkdir_p("static/post")
        FileUtils.mkdir_p("templates")
        File.write("content/post/index.md", "---\ntitle: Post\n---\nBody")
        File.write("templates/page.html", "{{ content }}")
        static = "static/post/example.txt"
        asset = "content/post/example.txt"
        output = "public/post/example.txt"
        stamp = Time.utc(2024, 1, 1)
        File.write(static, "static")
        File.write(asset, "bundle")
        File.touch(static, stamp)
        File.touch(asset, stamp)

        clean_build.should be_true
        File.read(output).should eq("bundle")
        cached_build.should be_true
        File.read(output).should eq("bundle")
        cached_build.should be_true
        File.read(output).should eq("bundle")

        File.delete(asset)
        cached_build.should be_true
        File.read(output).should eq("static")
      end
    end
  end

  it "re-copies a same-size static edit made right after the previous build" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        File.write("static/app.css", "body { color: #fff; }\n")

        cached_build
        File.read("public/app.css").should eq("body { color: #fff; }\n")

        # Same byte size, mtime moved by well under MTIME_SKIP_TOLERANCE —
        # the shape of any quick edit-save-rebuild cycle. The old tolerance
        # window swallowed it and kept publishing the previous bytes.
        source_mtime = File.info("static/app.css").modification_time
        File.write("static/app.css", "body { color: #eee; }\n")
        File.touch("static/app.css", source_mtime + 200.milliseconds)

        cached_build
        File.read("public/app.css").should eq("body { color: #eee; }\n")
      end
    end
  end

  # Racy-git (#857): the copy stamped the destination with the source mtime,
  # so a same-size rewrite inside the source's timestamp tick (serve rebuilds
  # within ms of a save) matched exactly and was skipped. A future mtime is
  # never safely old, so the pinned rewrite is clock-independent.
  it "re-copies a same-size static edit that kept the source mtime" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        tick = Time.utc + 1.hour
        File.write("static/s.css", "body{color:#fff}\n")
        File.touch("static/s.css", tick)

        cached_build
        File.read("public/s.css").should eq("body{color:#fff}\n")

        File.write("static/s.css", "body{color:#eee}\n")
        File.touch("static/s.css", tick)
        cached_build
        File.read("public/s.css").should eq("body{color:#eee}\n")
      end
    end
  end

  # Sync tools (rsync, `aws s3 sync`) decide on size + mtime, so a copy must
  # carry its source's true mtime — also when that mtime is still inside its
  # timestamp tick, where the racy-git rule applies at check time instead.
  it "stamps static and bundle copies with the source mtime, even a just-written one" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content/bund")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("content/bund/index.md", "---\ntitle: B\n---\nb")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        File.write("static/s.css", "body{}\n")
        File.write("content/bund/app.js", "one()")

        cached_build
        File.info("public/s.css").modification_time.should eq(File.info("static/s.css").modification_time)
        File.info("public/bund/app.js").modification_time.should eq(File.info("content/bund/app.js").modification_time)
      end
    end
  end

  it "still skips a byte-identical static file whose mtime drifted inside the tolerance" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        FileUtils.mkdir_p("static")
        File.write("content/index.md", "---\ntitle: Home\n---\nHome")
        File.write("templates/index.html", "{{ content }}")
        File.write("templates/page.html", "{{ content }}")
        File.write("static/app.css", "body { color: #fff; }\n")

        cached_build
        # A coarse destination filesystem stores a truncated copy of the
        # stamped source mtime; the bytes still match, so the copy must
        # still be skipped. Simulated by drifting the destination stamp.
        dest_mtime = File.info("public/app.css").modification_time
        File.touch("public/app.css", dest_mtime - 1.second)
        marker = File.info("public/app.css").modification_time

        cached_build
        File.info("public/app.css").modification_time.should eq(marker)
      end
    end
  end
end

# A section index lists its child sections (`section.pages` entries and
# `section.subsections`), so retitling a child section must re-render the
# parent. The warm-build filter only treated sections as page-set dependent,
# and a child `_index.md` edit moves the SECTION set — the parent (and the
# homepage, for a top-level section) kept the old title.
describe "cache: parent section listings follow child section edits" do
  it "re-renders the parent and the homepage when a child section is retitled" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", CACHE_CONFIG)
        FileUtils.mkdir_p("content/a/b")
        FileUtils.mkdir_p("templates")
        File.write("content/_index.md", "+++\ntitle = \"Home\"\n+++\n")
        File.write("content/a/_index.md", "+++\ntitle = \"A\"\n+++\n")
        File.write("content/a/b/_index.md", "+++\ntitle = \"B\"\n+++\n")
        File.write("templates/page.html", "{{ content }}")
        File.write("templates/section.html",
          "{% for p in section.pages %}[{{ p.title }}]{% endfor %}{% for s in section.subsections %}<{{ s.title }}>{% endfor %}")

        cached_build
        File.read("public/index.html").should eq("[A]<A>")
        File.read("public/a/index.html").should eq("[B]<B>")

        File.write("content/a/_index.md", "+++\ntitle = \"A2\"\n+++\n")
        File.write("content/a/b/_index.md", "+++\ntitle = \"B2\"\n+++\n")
        File.touch("content/a/_index.md", Time.local + 2.seconds)
        File.touch("content/a/b/_index.md", Time.local + 2.seconds)
        cached_build

        File.read("public/index.html").should eq("[A2]<A2>")
        File.read("public/a/index.html").should eq("[B2]<B2>")
      end
    end
  end
end

describe "Cache: damaged page outputs" do
  it "repairs a truncated page, alternate format or alias independently" do
    build_site(
      CACHE_CONFIG + "\n[outputs]\npage = [\"json\"]",
      content_files: {"page.md" => "+++\ntitle = \"Hello\"\naliases = [\"/old/\"]\n+++\nBody"},
      template_files: {"page.html" => "{{ content }}", "page.json.jinja" => %({"key":"abc"})},
      cache: true,
    ) do
      %w[public/page/index.html public/page/index.json public/old/index.html].each do |path|
        original = File.read(path)
        File.write(path, original.byte_slice(0, 3))
        cached_build
        File.read(path).should eq(original)
      end
    end
  end
end
