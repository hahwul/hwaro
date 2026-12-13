require "../../spec_helper"

# Finding 2: `collect_scan_text` only globbed `templates/**/*.{html,css,js}`
# and `static/**/*.{css,js}`. Assets referenced from any other file the build
# consumes — `.jinja`/`.j2`/`.ecr` templates, Sass sources, feed templates,
# PWA manifests, SVGs — were reported unused, and `--delete --force`
# (documented for CI) then removed files the site still needs.
private def unused_basenames(dir : String) : Array(String)
  service = Hwaro::Services::UnusedAssets.new(
    content_dir: File.join(dir, "content"),
    static_dir: File.join(dir, "static"),
    templates_dir: File.join(dir, "templates"),
  )
  service.run.unused_files.map { |f| File.basename(f) }.sort!
end

private def scaffold_project(dir : String)
  %w[content static templates].each { |d| FileUtils.mkdir_p(File.join(dir, d)) }
  File.write(File.join(dir, "content", "_index.md"), "---\ntitle: H\n---\nBody")
end

describe Hwaro::Services::UnusedAssets do
  describe "reference sources" do
    it "counts an asset only once when the static and content trees overlap" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        root = File.join(dir, "content")
        path = File.join(root, "orphan.png")
        File.write(path, "png")
        result = Hwaro::Services::UnusedAssets.new(content_dir: root, static_dir: "#{root}/.").run
        result.total_assets.should eq(1)
        result.unused_count.should eq(1)
        result.unused_files.map { |file| File.expand_path(file) }.should eq([path])
      end
    end

    it "keeps filenames with encoded dots, extensions and mixed literal and encoded characters" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "content", "post.md"), <<-MD)
          ![one](/one%2Epng) ![two](/two.p%6eg)
          <img src="/red&amp;blue%20sky%2epng"> %FF
          MD
        ["one.png", "two.png", "red&blue sky.png", "orphan.png"].each do |name|
          File.write(File.join(dir, "static", name), "png")
        end

        unused_basenames(dir).should eq(["orphan.png"])
      end
    end

    it "scans template and data extensions case-insensitively" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        Dir.mkdir(File.join(dir, "data"))
        File.write(File.join(dir, "templates", "card.HTML"), %(<img src="/hero.png">))
        File.write(File.join(dir, "data", "home.YML"), "cover: /cover.png")
        %w[hero.png cover.png orphan.png].each do |name|
          File.write(File.join(dir, "static", name), "png")
        end

        unused_basenames(dir).should eq(["orphan.png"])
      end
    end

    it "sees assets referenced from a .jinja template" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "templates", "base.html.jinja"), %(<img src="/img/hero.png">))
        File.write(File.join(dir, "static", "hero.png"), "png")

        unused_basenames(dir).should be_empty
      end
    end

    it "sees assets referenced from a .j2 / .ecr template" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "templates", "nav.j2"), %(<img src="/a.png">))
        File.write(File.join(dir, "templates", "card.ecr"), %(<img src="/b.png">))
        File.write(File.join(dir, "static", "a.png"), "png")
        File.write(File.join(dir, "static", "b.png"), "png")

        unused_basenames(dir).should be_empty
      end
    end

    it "sees fonts referenced from a Sass source under static/" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        FileUtils.mkdir_p(File.join(dir, "static", "css"))
        File.write(File.join(dir, "static", "css", "main.scss"), "@font-face{src:url(/fonts/inter.woff2)}")
        FileUtils.mkdir_p(File.join(dir, "static", "fonts"))
        File.write(File.join(dir, "static", "fonts", "inter.woff2"), "font")

        unused_basenames(dir).should be_empty
      end
    end

    it "keeps an asset referenced from a Sass partial under templates/" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "config.toml"), "[sass]\nenabled = true\n")
        File.write(File.join(dir, "static", "main.scss"), %(@use "../templates/theme";))
        File.write(File.join(dir, "templates", "_theme.scss"), "body{background:url(/used.png)}")
        File.write(File.join(dir, "static", "used.png"), "png")
        File.write(File.join(dir, "static", "orphan.png"), "png")

        unused_basenames(dir).should eq(["orphan.png"])
      end
    end

    it "sees icons referenced from a PWA web app manifest" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "static", "site.webmanifest"),
          %({"icons":[{"src":"/icons/app-192.png"}]}))
        FileUtils.mkdir_p(File.join(dir, "static", "icons"))
        File.write(File.join(dir, "static", "icons", "app-192.png"), "png")

        unused_basenames(dir).should be_empty
      end
    end

    it "sees images referenced from an XML feed template" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "templates", "rss.xml.jinja"), "<image>/feed-logo.png</image>")
        File.write(File.join(dir, "static", "feed-logo.png"), "png")

        unused_basenames(dir).should be_empty
      end
    end

    it "sees images referenced from inside an SVG" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "templates", "index.html"), %(<img src="/outer.svg">))
        File.write(File.join(dir, "static", "outer.svg"), %(<svg><image href="/inner.png"/></svg>))
        File.write(File.join(dir, "static", "inner.png"), "png")

        unused_basenames(dir).should be_empty
      end
    end

    it "still reports a genuinely unreferenced asset" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "templates", "base.html.jinja"), %(<img src="/used.png">))
        File.write(File.join(dir, "static", "used.png"), "png")
        File.write(File.join(dir, "static", "orphan.png"), "png")

        unused_basenames(dir).should eq(["orphan.png"])
      end
    end

    it "sees assets referenced from uppercase Markdown pages accepted by the build" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "content", "upper.MD"), "---\ntitle: Upper\n---\n![Logo](/hero.png)")
        File.write(File.join(dir, "static", "hero.png"), "png")

        unused_basenames(dir).should be_empty
      end
    end

    it "keeps assets referenced with HTML entities in static pages" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        File.write(File.join(dir, "static", "gallery.html"), %(<img src="/red&amp;blue.png"><img src="/x&#39;y.png">))
        %w[red&blue.png x'y.png orphan.png].each do |name|
          File.write(File.join(dir, "static", name), "png")
        end

        unused_basenames(dir).should eq(["orphan.png"])
      end
    end

    it "scans static pages with uppercase extensions or under dot directories" do
      Dir.mktmpdir do |dir|
        scaffold_project(dir)
        static = File.join(dir, "static")
        FileUtils.mkdir_p(File.join(static, ".well-known"))
        File.write(File.join(static, "gallery.HTML"), %(<img src="/gallery.png">))
        File.write(File.join(static, ".well-known", "widget.html"), %(<img src="/widget.png">))
        %w[gallery.png widget.png orphan.png].each do |name|
          File.write(File.join(static, name), "png")
        end

        unused_basenames(dir).should eq(["orphan.png"])
      end
    end

    describe "unreadable reference sources (review finding 10)" do
      it "skips a file containing invalid UTF-8 instead of aborting the scan" do
        # The corpus is concatenated and regex-scanned, so one bad byte made
        # every later PCRE2 call raise and the command exited 1 with no results.
        # Much more reachable now the static scan includes .json/.xml/.svg/.txt.
        Dir.mktmpdir do |dir|
          scaffold_project(dir)
          FileUtils.mkdir_p(File.join(dir, "static", "data"))
          File.write(File.join(dir, "static", "data", "bad.json"), Bytes[0xFF, 0xFE, 0x7B, 0x7D])
          File.write(File.join(dir, "templates", "index.html"), %(<img src="/used.png">))
          File.write(File.join(dir, "static", "used.png"), "png")
          File.write(File.join(dir, "static", "orphan.png"), "png")

          result = nil
          output = with_captured_log do
            result = Hwaro::Services::UnusedAssets.new(
              content_dir: File.join(dir, "content"),
              static_dir: File.join(dir, "static"),
              templates_dir: File.join(dir, "templates"),
            ).run
          end

          output.should contain("bad.json")
          r = result.not_nil!
          r.unused_files.map { |f| File.basename(f) }.should eq(["orphan.png"])
        end
      end

      it "skips a config.toml containing invalid UTF-8 instead of aborting" do
        # config.toml was the one scan source concatenated WITHOUT the UTF-8
        # gate every other source goes through, so one bad byte in it still
        # aborted the command with a PCRE2 ArgumentError.
        Dir.mktmpdir do |dir|
          Dir.cd(dir) do
            scaffold_project(dir)
            File.write("config.toml", Bytes[0x74, 0xFF, 0x0A])
            File.write(File.join("static", "orphan.png"), "png")

            result = nil
            output = with_captured_log do
              result = Hwaro::Services::UnusedAssets.new(
                content_dir: File.join(dir, "content"),
                static_dir: File.join(dir, "static"),
                templates_dir: File.join(dir, "templates"),
              ).run
            end

            output.should contain("config.toml")
            result.not_nil!.unused_files.map { |f| File.basename(f) }.should eq(["orphan.png"])
          end
        end
      end

      it "keeps working when a content file is invalid UTF-8" do
        Dir.mktmpdir do |dir|
          scaffold_project(dir)
          File.write(File.join(dir, "content", "bad.md"), Bytes[0xFF, 0xFE, 0x0A])
          File.write(File.join(dir, "static", "orphan.png"), "png")

          with_captured_log do
            Hwaro::Services::UnusedAssets.new(
              content_dir: File.join(dir, "content"),
              static_dir: File.join(dir, "static"),
              templates_dir: File.join(dir, "templates"),
            ).run.unused_count.should eq(1)
          end
        end
      end
    end
  end
end

describe "UnusedAssets: published text files" do
  it "sees assets referenced from a static ES module (.mjs)" do
    Dir.mktmpdir do |dir|
      scaffold_project(dir)
      FileUtils.mkdir_p(File.join(dir, "static", "js"))
      File.write(File.join(dir, "static", "js", "app.mjs"), %(const s = "/img/sprite.png";))
      File.write(File.join(dir, "static", "sprite.png"), "png")
      unused_basenames(dir).should be_empty
    end
  end

  it "sees assets referenced from an HTML file content/ publishes verbatim" do
    Dir.mktmpdir do |dir|
      scaffold_project(dir)
      FileUtils.mkdir_p(File.join(dir, "content", "demo"))
      File.write(File.join(dir, "content", "demo", "page.html"), %(<img src="shot.png">))
      File.write(File.join(dir, "content", "demo", "shot.png"), "png")
      unused_basenames(dir).should be_empty
    end
  end
end
