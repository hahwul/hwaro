require "../../../spec_helper"
require "../../../../src/core/build/builder"
require "../../../../src/content/hooks"

# End-to-end cover for what a warm `--cache` build leaves behind.
#
# A cold build starts from an empty output directory; `--cache` keeps it, and
# the render phase only ever walks pages that still exist. So a page that was
# deleted, renamed or turned into a draft kept its HTML in `public/` — still
# served, still deployed — and a page turned `render = false` additionally
# stayed in every SEO surface, because it renders nothing and the "nothing
# rendered, set unchanged" skip then held.
private def with_cached_site(&)
  Dir.mktmpdir do |dir|
    Dir.cd(dir) do
      File.write("config.toml", <<-TOML)
        title = "T"
        base_url = "http://localhost"

        [sitemap]
        enabled = true

        [[taxonomies]]
        name = "tags"
        TOML
      FileUtils.mkdir_p("content/posts")
      # A section index is what paginates, so the pagination specs need one.
      File.write("content/posts/_index.md", "+++\ntitle = \"Posts\"\n+++\n")
      File.write("content/posts/keep.md", "+++\ntitle = \"Keep\"\ntags = [\"keep-tag\"]\n+++\nkeep body")
      File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\ntags = [\"gone-tag\"]\naliases = [\"/legacy/\"]\n+++\ngone body")
      FileUtils.mkdir_p("templates")
      File.write("templates/page.html", "<p>{{ content }}</p>")
      # A section listing is what paginates; without its own template the
      # section renders as a plain page and never emits /page/N/.
      File.write("templates/section.html", "<h1>{{ page.title }}</h1>{{ pagination_nav }}")
      yield dir
    end
  end
end

private def cached_build(stream : Bool = false, minify : Bool = false, full : Bool = false)
  builder = Hwaro::Core::Build::Builder.new
  Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
  builder.run(Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public", parallel: false, cache: true, highlight: false, stream: stream, minify: minify, full: full,
  )).should be_true
  builder
end

private def stale_flag_build(skip_og_image : Bool = false, skip_image_processing : Bool = false)
  builder = Hwaro::Core::Build::Builder.new
  Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
  builder.run(Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public", parallel: false, cache: true, highlight: false,
    skip_og_image: skip_og_image, skip_image_processing: skip_image_processing,
  )).should be_true
end

class Hwaro::Core::Build::Builder
  def run_delete_orphaned_outputs(paths : Array(String), output_dir : String)
    delete_orphaned_outputs(paths, output_dir)
  end
end

describe "warm --cache builds" do
  it "repairs directories that replaced primary, alternate and alias output files" do
    with_cached_site do
      File.open("config.toml", "a") { |file| file << "\n[outputs]\npage = [\"json\"]\n" }
      File.write("templates/page.json.jinja", %({"title":"{{ page.title }}"}))
      cached_build

      paths = %w[public/posts/gone/index.html public/posts/gone/index.json public/legacy/index.html]
      expected = paths.to_h { |path| {path, File.read(path)} }
      paths.each do |path|
        File.delete(path)
        Dir.mkdir(path)
        cached_build.context.not_nil!.stats.pages_rendered.should eq(1)
        File.read(path).should eq(expected[path])
      end
      cached_build.context.not_nil!.stats.pages_rendered.should eq(0)
    end
  end

  it "keeps unrelated files in a directory that replaced a cached page" do
    with_cached_site do
      cached_build
      path = "public/posts/keep/index.html"
      File.delete(path)
      Dir.mkdir(path)
      File.write("#{path}/local.txt", "keep this file")

      expect_raises(Hwaro::HwaroError, /a directory already exists/) { cached_build }
      File.read("#{path}/local.txt").should eq("keep this file")
    end
  end

  {false, true}.each do |stream|
    it "removes a cached alias when another page takes its URL (stream=#{stream})" do
      with_cached_site do
        File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\n+++\ngone body")
        File.write("content/posts/keep.md", "+++\ntitle = \"Keep\"\naliases = [\"/legacy/index.htm\"]\n+++\nkeep body")
        cached_build(stream)
        File.read("public/legacy/index.htm").should contain("/posts/keep/")

        File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\naliases = [\"/legacy/\"]\n+++\ngone body")
        cached_build(stream)

        cold = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| cold.register(hookable) }
        cold.run(Hwaro::Config::Options::BuildOptions.new(
          output_dir: "cold", parallel: false, highlight: false, stream: stream,
        )).should be_true
        Dir.children("public/legacy").sort.should eq(Dir.children("cold/legacy").sort)
        File.read("public/legacy/index.html").should eq(File.read("cold/legacy/index.html"))
      end
    end
  end

  it "restores a 404 alias when its overriding template is removed" do
    with_cached_site do
      File.write("content/posts/keep.md", <<-MD)
        +++
        title = "Keep"
        aliases = ["/%34%30%34.html"]
        +++
        keep body
        MD
      File.write("templates/404.html", "<h1>Not found</h1>")
      cached_build
      File.read("public/404.html").should eq("<h1>Not found</h1>")
      cached_build.context.not_nil!.stats.pages_rendered.should eq(0)

      File.delete("templates/404.html")
      cached_build.context.not_nil!.stats.pages_rendered.should eq(1)
      redirect = File.read("public/404.html")
      redirect.should contain(%(http-equiv="refresh" content="0; url=/posts/keep/"))
      cached_build.context.not_nil!.stats.pages_rendered.should eq(0)
      File.read("public/404.html").should eq(redirect)
    end
  end

  it "removes the output of a deleted page" do
    with_cached_site do
      cached_build
      File.exists?("public/posts/gone/index.html").should be_true

      File.delete("content/posts/gone.md")
      cached_build

      File.exists?("public/posts/gone/index.html").should be_false
      File.exists?("public/posts/keep/index.html").should be_true
    end
  end

  it "removes the output of a renamed page" do
    with_cached_site do
      cached_build
      File.rename("content/posts/gone.md", "content/posts/moved.md")
      cached_build

      File.exists?("public/posts/gone/index.html").should be_false
      File.exists?("public/posts/moved/index.html").should be_true
    end
  end

  it "removes the old output of a page moved onto another page's URL" do
    with_cached_site do
      cached_build
      File.exists?("public/posts/keep/index.html").should be_true

      # `posts/keep.md` sorts after `posts/gone.md`, so it loses the URL.
      File.write("content/posts/keep.md", "+++\ntitle = \"Keep\"\npath = \"posts/gone\"\n+++\nkeep body")
      cached_build

      File.exists?("public/posts/keep/index.html").should be_false
      File.read("public/posts/gone/index.html").should contain("gone body")

      # Still the winner's file on the next warm build, and the loser
      # publishes again once the collision is gone.
      cached_build
      File.read("public/posts/gone/index.html").should contain("gone body")
      File.write("content/posts/keep.md", "+++\ntitle = \"Keep\"\n+++\nkeep body")
      cached_build
      File.read("public/posts/keep/index.html").should contain("keep body")
      File.read("public/posts/gone/index.html").should contain("gone body")
    end
  end

  it "removes the output of a page turned draft" do
    with_cached_site do
      cached_build
      File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\ndraft = true\n+++\ngone body")
      cached_build

      File.exists?("public/posts/gone/index.html").should be_false
    end
  end

  it "drops a page turned render = false from the sitemap" do
    with_cached_site do
      cached_build
      File.read("public/sitemap.xml").should contain("/posts/gone/")

      File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\nrender = false\n+++\ngone body")
      cached_build

      File.exists?("public/posts/gone/index.html").should be_false
      File.read("public/sitemap.xml").should_not contain("/posts/gone/")
    end
  end

  it "removes the taxonomy term page of a term nobody uses any more" do
    with_cached_site do
      cached_build
      File.exists?("public/tags/gone-tag/index.html").should be_true

      File.delete("content/posts/gone.md")
      cached_build

      File.exists?("public/tags/gone-tag/index.html").should be_false
      # The surviving post's term page must not be touched.
      File.exists?("public/tags/keep-tag/index.html").should be_true
    end
  end

  it "removes an alias redirect stub with the page that declared it" do
    with_cached_site do
      cached_build
      File.exists?("public/legacy/index.html").should be_true

      File.delete("content/posts/gone.md")
      cached_build

      File.exists?("public/legacy/index.html").should be_false
    end
  end

  it "removes an alias the page stopped declaring" do
    with_cached_site do
      cached_build
      File.exists?("public/legacy/index.html").should be_true

      File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\ntags = [\"gone-tag\"]\n+++\ngone body")
      cached_build

      File.exists?("public/legacy/index.html").should be_false
      File.exists?("public/posts/gone/index.html").should be_true
    end
  end

  it "removes the pagination page a section no longer fills" do
    with_cached_site do
      File.write("config.toml", File.read("config.toml") + "\n[pagination]\nenabled = true\nper_page = 1\n")
      cached_build
      File.exists?("public/posts/page/2/index.html").should be_true

      File.delete("content/posts/gone.md")
      cached_build

      File.exists?("public/posts/page/2/index.html").should be_false
      File.exists?("public/posts/index.html").should be_true
    end
  end

  it "regenerates a deleted alias stub and pagination page" do
    with_cached_site do
      File.write("config.toml", File.read("config.toml") + "\n[pagination]\nenabled = true\nper_page = 1\n")
      cached_build
      File.exists?("public/legacy/index.html").should be_true
      File.exists?("public/posts/page/2/index.html").should be_true

      FileUtils.rm_rf("public/legacy")
      FileUtils.rm_rf("public/posts/page/2")
      cached_build

      File.exists?("public/legacy/index.html").should be_true
      File.exists?("public/posts/page/2/index.html").should be_true
    end
  end

  it "removes the AMP mirror of a deleted page" do
    with_cached_site do
      File.write("config.toml", File.read("config.toml") + "\n[amp]\nenabled = true\n")
      cached_build
      File.exists?("public/amp/posts/gone/index.html").should be_true

      File.delete("content/posts/gone.md")
      cached_build

      File.exists?("public/amp/posts/gone/index.html").should be_false
      File.exists?("public/amp/posts/keep/index.html").should be_true
    end
  end

  # AMP claims nothing when it is off, so every mirror the last build wrote is
  # stale — the whole tree goes.
  it "removes every AMP mirror once AMP is switched off" do
    with_cached_site do
      base_config = File.read("config.toml")
      File.write("config.toml", base_config + "\n[amp]\nenabled = true\n")
      cached_build
      File.exists?("public/amp/posts/keep/index.html").should be_true

      File.write("config.toml", base_config + "\n[amp]\nenabled = false\n")
      cached_build

      File.exists?("public/amp/posts/keep/index.html").should be_false
      File.exists?("public/posts/keep/index.html").should be_true
    end
  end

  # A config edit invalidates every cache entry, which used to take the record
  # of what the last build wrote with it — so nothing could be pruned, and
  # (once a prune existed) nothing must be over-pruned either.
  it "keeps live output across a config change that invalidates the cache" do
    with_cached_site do
      File.write("config.toml", File.read("config.toml") + "\n[pagination]\nenabled = true\nper_page = 1\n")
      cached_build
      File.exists?("public/posts/page/2/index.html").should be_true

      File.write("config.toml", File.read("config.toml").sub("per_page = 1", "per_page = 5"))
      cached_build

      # Everything still published survives...
      File.exists?("public/posts/keep/index.html").should be_true
      File.exists?("public/posts/gone/index.html").should be_true
      File.exists?("public/posts/index.html").should be_true
      File.exists?("public/legacy/index.html").should be_true
      # ...and the page the section no longer paginates into does not.
      File.exists?("public/posts/page/2/index.html").should be_false
    end
  end

  # OG images prune themselves inside the generator, against the manifest it
  # already keeps in its own output directory.
  it "removes the auto-generated OG image of a deleted page" do
    with_cached_site do
      File.write("config.toml", File.read("config.toml") + "\n[og.auto_image]\nenabled = true\n")
      cached_build
      images = Dir.glob("public/og-images/posts-gone.*")
      images.should_not be_empty

      File.delete("content/posts/gone.md")
      cached_build

      Dir.glob("public/og-images/posts-gone.*").should be_empty
      Dir.glob("public/og-images/posts-keep.*").should_not be_empty
    end
  end

  # Switching a generator off (or skipping it by flag) never reaches its own
  # manifest prune, so the claims diff in Finalize has to remove its files.
  describe "generated images once the feature stops running" do
    # A service worker that stays published keeps serving the precache it
    # was built for, to every returning visitor.
    it "removes sw.js and manifest.json when [pwa] is disabled" do
      with_cached_site do
        base = File.read("config.toml")
        File.write("config.toml", base + "\n[pwa]\nenabled = true\nname = \"X\"\n")
        cached_build
        cached_build
        File.exists?("public/sw.js").should be_true
        File.exists?("public/manifest.json").should be_true

        File.write("config.toml", base + "\n[pwa]\nenabled = false\n")
        cached_build
        File.exists?("public/sw.js").should be_false
        File.exists?("public/manifest.json").should be_false
      end
    end

    it "keeps a static sw.js and manifest.json once [pwa] is disabled" do
      with_cached_site do
        base = File.read("config.toml")
        FileUtils.mkdir_p("static")
        File.write("static/sw.js", "// mine")
        File.write("static/manifest.json", "{}")
        File.write("config.toml", base + "\n[pwa]\nenabled = true\nname = \"X\"\n")
        cached_build

        File.write("config.toml", base + "\n[pwa]\nenabled = false\n")
        cached_build
        File.read("public/sw.js").should eq("// mine")
        File.read("public/manifest.json").should eq("{}")
      end
    end

    it "removes auto-generated OG images when auto images are disabled" do
      with_cached_site do
        base = File.read("config.toml")
        File.write("config.toml", base + "\n[og.auto_image]\nenabled = true\n")
        cached_build
        Dir.glob("public/og-images/*").should_not be_empty

        File.write("config.toml", base + "\n[og.auto_image]\nenabled = false\n")
        cached_build
        Dir.glob("public/og-images/{*,.*}").should be_empty
      end
    end

    it "removes auto-generated OG images under --skip-og-image" do
      with_cached_site do
        File.write("config.toml", File.read("config.toml") + "\n[og.auto_image]\nenabled = true\n")
        cached_build
        Dir.glob("public/og-images/*").should_not be_empty

        stale_flag_build(skip_og_image: true)
        Dir.glob("public/og-images/{*,.*}").should be_empty
      end
    end

    it "removes responsive image variants when processing is disabled or skipped" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        pixels = Bytes.new(64 * 64 * 3, 128_u8)
        LibStb.stbi_write_png("static/pic.png", 64, 64, 3, pixels.to_unsafe.as(Void*), 64 * 3)
        base = File.read("config.toml")
        File.write("config.toml", base + "\n[image_processing]\nenabled = true\nwidths = [16, 32]\n")
        cached_build
        File.exists?("public/pic_16w.png").should be_true
        File.exists?("public/pic_32w.png").should be_true

        # A width that left `widths` goes on its own…
        File.write("config.toml", base + "\n[image_processing]\nenabled = true\nwidths = [16]\n")
        cached_build
        File.exists?("public/pic_16w.png").should be_true
        File.exists?("public/pic_32w.png").should be_false

        # …and so does everything once processing is skipped.
        stale_flag_build(skip_image_processing: true)
        File.exists?("public/pic_16w.png").should be_false
        File.exists?("public/pic.png").should be_true
      end
    end
  end

  # Files with a SOURCE but no cache entry: `static/` copies,
  # `[content.files]`/raw copies, page-bundle assets and the fingerprinted
  # asset bundles. A cold build starts from an empty directory, so all of
  # them vanish with their source; a warm `--cache` build kept publishing
  # (and deploying) them forever.
  describe "source-backed outputs with no cache entry" do
    it "removes the copy of a deleted static file" do
      with_cached_site do
        FileUtils.mkdir_p("static/css")
        File.write("static/css/site.css", "body{color:red}")
        cached_build
        File.exists?("public/css/site.css").should be_true

        File.delete("static/css/site.css")
        cached_build

        File.exists?("public/css/site.css").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end

    it "removes the compiled css of a deleted or renamed sass entry" do
      with_cached_site do
        File.write("config.toml", File.read("config.toml") + "\n[sass]\nenabled = true\n")
        FileUtils.mkdir_p("static/css")
        File.write("static/css/t.scss", ".a{b:1}")
        File.write("static/css/keep.scss", ".k{b:1}")
        cached_build
        cached_build
        File.exists?("public/css/t.css").should be_true

        File.rename("static/css/t.scss", "static/css/u.scss")
        cached_build
        File.exists?("public/css/t.css").should be_false
        File.exists?("public/css/u.css").should be_true
        File.exists?("public/css/keep.css").should be_true

        File.delete("static/css/u.scss")
        cached_build
        File.exists?("public/css/u.css").should be_false
        File.exists?("public/css/keep.css").should be_true
      end
    end

    it "keeps an unchanged static file that the warm build skipped copying" do
      with_cached_site do
        FileUtils.mkdir_p("static/css")
        File.write("static/css/site.css", "body{color:red}")
        cached_build
        # Second warm build copies nothing (mtime+size match) — the claim must
        # still be recorded, or the THIRD build would delete a live file.
        cached_build
        cached_build

        File.exists?("public/css/site.css").should be_true
        File.read("public/css/site.css").should eq("body{color:red}")
      end
    end

    it "removes the copy of a deleted content file" do
      with_cached_site do
        File.write("config.toml", File.read("config.toml") +
                                  "\n[content.files]\nallow_extensions = [\"txt\"]\n")
        File.write("content/posts/notes.txt", "hello")
        cached_build
        File.exists?("public/posts/notes.txt").should be_true

        File.delete("content/posts/notes.txt")
        cached_build

        File.exists?("public/posts/notes.txt").should be_false
      end
    end

    it "removes a page bundle asset deleted from the bundle" do
      with_cached_site do
        File.write("config.toml", File.read("config.toml") +
                                  "\n[content.files]\nallow_extensions = []\n")
        FileUtils.mkdir_p("content/posts/bundle")
        File.write("content/posts/bundle/index.md", "+++\ntitle = \"Bundle\"\n+++\nbody")
        File.write("content/posts/bundle/pic.svg", "<svg/>")
        cached_build
        File.exists?("public/posts/bundle/pic.svg").should be_true

        File.delete("content/posts/bundle/pic.svg")
        cached_build

        File.exists?("public/posts/bundle/pic.svg").should be_false
        File.exists?("public/posts/bundle/index.html").should be_true
      end
    end

    # A static file and a page can publish the SAME output path (the page
    # render overwrites the copy). Dropping the static claim must not delete
    # the file the page still writes — which is why the owned/still-written
    # filter runs after the source-less list is folded in, not before.
    it "keeps a path a page still writes when the static copy claiming it is deleted" do
      with_cached_site do
        FileUtils.mkdir_p("static/posts/keep")
        File.write("static/posts/keep/index.html", "<p>from static</p>")
        cached_build
        File.read("public/posts/keep/index.html").should contain("keep body")

        File.delete("static/posts/keep/index.html")
        cached_build

        File.exists?("public/posts/keep/index.html").should be_true
        File.read("public/posts/keep/index.html").should contain("keep body")
      end
    end

    # `static/` is copied in the Initialize phase and the render runs after it,
    # so a cold build lets the page win a shared output path. On a warm build
    # the page is a cache hit and never re-renders, so the static copy's bytes
    # replaced it — `public/posts/keep/index.html` served the static file.
    it "re-renders a page whose output the static copy overwrote" do
      with_cached_site do
        FileUtils.mkdir_p("static/posts/keep")
        File.write("static/posts/keep/index.html", "<p>from static</p>")
        cached_build
        File.read("public/posts/keep/index.html").should contain("keep body")

        File.write("static/posts/keep/index.html", "<p>from static v2</p>")
        # The copy is skipped on size+mtime equality; make the change
        # unambiguous rather than depend on filesystem timestamp granularity.
        File.utime(Time.utc, Time.utc + 1.hour, "static/posts/keep/index.html")
        cached_build

        File.read("public/posts/keep/index.html").should contain("keep body")
        File.read("public/posts/keep/index.html").should_not contain("from static")
      end
    end

    # A static file and a GENERATED file can be the same file:
    # `static/robots.txt` publishes exactly where the robots generator
    # writes, and only the static side is claimed. Deleting the source must
    # not take the generated output with it.
    it "keeps a generated file that a deleted static file shadowed" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        File.write("static/robots.txt", "User-agent: custom\n")
        File.write("templates/404.html", "<p>not found</p>")
        File.write("static/404.html", "<p>static 404</p>")
        cached_build
        File.exists?("public/robots.txt").should be_true

        File.delete("static/robots.txt")
        File.delete("static/404.html")
        cached_build

        File.exists?("public/robots.txt").should be_true
        File.read("public/robots.txt").should_not contain("custom")
        File.exists?("public/404.html").should be_true
        File.read("public/404.html").should contain("not found")

        cache = Hwaro::Core::Build::CacheData.from_json(File.read(".hwaro_cache.json"))
        cache.metadata.generated_outputs.should contain("robots.txt")
        cache.metadata.generated_outputs.should contain("404.html")
      end
    end

    # An `aliases` redirect stub and a section's `/page/N/` pagination pages
    # are written ONLY by a render, and the cache entry is the only record of
    # them — so a `static/` file publishing to one of those paths replaced it
    # outright on every warm build, the owning page being a cache hit.
    # The generators run after the static copy; on an all-hit warm build they
    # used to be skipped as unchanged, leaving the static bytes published.
    it "lets the generated sitemap win over an edited static file at its path" do
      with_cached_site do
        cached_build
        FileUtils.mkdir_p("static")
        File.write("static/sitemap.xml", "user v1")
        cached_build
        File.read("public/sitemap.xml").should contain("<urlset")

        File.write("static/sitemap.xml", "user v2")
        cached_build
        File.read("public/sitemap.xml").should contain("<urlset")
        File.read("public/sitemap.xml").should_not contain("user v2")
      end
    end

    # ...while a static edit anywhere else keeps the skip: regenerating the
    # SEO outputs also hydrates every cached page, which nearly doubled an
    # all-hit warm build of the docs site for a changed image.
    it "keeps skipping the SEO generators for a static edit elsewhere" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        File.write("static/logo.svg", "<svg/>")
        cached_build
        File.write("public/sitemap.xml", "SENTINEL")

        File.write("static/logo.svg", "<svg>v2</svg>")
        cached_build
        File.read("public/logo.svg").should eq("<svg>v2</svg>")
        File.read("public/sitemap.xml").should eq("SENTINEL")
      end
    end

    it "re-renders a page whose alias stub the static copy overwrote" do
      with_cached_site do
        FileUtils.mkdir_p("static/legacy")
        File.write("static/legacy/index.html", "<p>STATIC LEGACY</p>")
        cached_build
        File.read("public/legacy/index.html").should contain("0; url=")

        File.write("static/legacy/index.html", "<p>STATIC LEGACY v2</p>")
        File.utime(Time.utc, Time.utc + 1.hour, "static/legacy/index.html")
        cached_build

        File.read("public/legacy/index.html").should contain("0; url=")
        File.read("public/legacy/index.html").should_not contain("STATIC LEGACY")
      end
    end

    # Once the page whose alias shadowed the static file is gone, a cold
    # build publishes the static file there. The stale stub's path is the
    # static copy's, which this build claims: pruning the stub deleted it.
    it "keeps the static file an alias stub stops shadowing" do
      with_cached_site do
        FileUtils.mkdir_p("static/legacy")
        File.write("static/legacy/index.html", "<p>STATIC LEGACY</p>")
        cached_build
        File.read("public/legacy/index.html").should contain("0; url=")

        File.delete("content/posts/gone.md")
        cached_build

        File.exists?("public/legacy/index.html").should be_true
        File.read("public/legacy/index.html").should eq("<p>STATIC LEGACY</p>")
      end
    end

    # The static copy runs before any render. A build that then failed (a
    # front matter typo anywhere) left the static bytes on the page's output
    # with the previous cache file still vouching for that page, so the next
    # warm build skipped it and published the static file instead.
    it "re-renders a page the static copy overwrote in a build that failed" do
      with_cached_site do
        FileUtils.mkdir_p("static/posts/keep")
        File.write("static/posts/keep/index.html", "<p>STATIC KEEP</p>")
        cached_build
        File.read("public/posts/keep/index.html").should contain("keep body")

        File.write("content/posts/typo.md", "+++\ntitle = \"Typo\"\nfoo = [\n+++\nx")
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        expect_raises(Hwaro::HwaroError, /Invalid TOML frontmatter/) do
          builder.run(Hwaro::Config::Options::BuildOptions.new(
            output_dir: "public", parallel: false, cache: true, highlight: false,
          ))
        end

        File.delete("content/posts/typo.md")
        cached_build
        File.read("public/posts/keep/index.html").should contain("keep body")
      end
    end

    it "re-renders a section whose pagination page the static copy overwrote" do
      with_cached_site do
        File.write("config.toml", File.read("config.toml") +
                                  "\n[pagination]\nenabled = true\nper_page = 1\n")
        FileUtils.mkdir_p("static/posts/page/2")
        File.write("static/posts/page/2/index.html", "<p>STATIC P2</p>")
        cached_build
        File.read("public/posts/page/2/index.html").should contain("Posts")

        File.write("static/posts/page/2/index.html", "<p>STATIC P2 v2</p>")
        File.utime(Time.utc, Time.utc + 1.hour, "static/posts/page/2/index.html")
        cached_build

        File.read("public/posts/page/2/index.html").should contain("Posts")
        File.read("public/posts/page/2/index.html").should_not contain("STATIC P2")
      end
    end

    it "does not accumulate one fingerprinted asset bundle per edit" do
      with_cached_site do
        FileUtils.mkdir_p("static/css")
        File.write("static/css/site.css", ".a{color:red}")
        File.write("config.toml", File.read("config.toml") + <<-TOML)

          [assets]
          enabled = true
          minify = false
          fingerprint = true
          source_dir = "static"
          output_dir = "assets"

          [[assets.bundles]]
          name = "main.css"
          files = ["css/site.css"]
          TOML
        cached_build
        Dir.glob("public/assets/main.*.css").size.should eq(1)

        File.write("static/css/site.css", ".b{color:blue}")
        cached_build
        File.write("static/css/site.css", ".c{color:green}")
        cached_build

        remaining = Dir.glob("public/assets/main.*.css")
        remaining.size.should eq(1)
        File.read(remaining.first).should contain(".c{color:green}")
      end
    end
  end

  # The prune runs last, so an output that flipped between file and
  # directory met the previous build's entry still in the way: a FILE where
  # mkdir needed a directory failed this and every later warm build, and a
  # DIRECTORY where a file goes swallowed the copy (`public/x/x`).
  describe "an output that changed between file and directory" do
    {
      {"app.js", "app.js/notes.txt", false},
      {"app.js/nested.js", "app.js", false},
      {"app.js/nested.js", "app.js", true},
    }.each do |name, blocker, fingerprint|
      it "keeps the cache and unrelated file #{blocker} when a bundle is blocked (fingerprint=#{fingerprint})" do
        with_cached_site do
          cached_build
          original_cache = File.read(".hwaro_cache.json")
          unrelated_file = "public/assets/#{blocker}"
          FileUtils.mkdir_p(File.dirname(unrelated_file))
          File.write(unrelated_file, "Keep this file")
          FileUtils.mkdir_p("inputs")
          File.write("inputs/input.js", "newVersion();")
          File.open("config.toml", "a") do |file|
            file << <<-TOML

              [assets]
              enabled = true
              source_dir = "inputs"
              fingerprint = #{fingerprint}

              [[assets.bundles]]
              name = "#{name}"
              files = ["input.js"]

              TOML
          end

          {false, true}.each do |full|
            error = expect_raises(Hwaro::HwaroError, /Cannot publish asset bundle/) { cached_build(full: full) }
            error.code.should eq(Hwaro::Errors::HWARO_E_IO)
            File.read(unrelated_file).should eq("Keep this file")
            File.read(".hwaro_cache.json").should eq(original_cache)
          end

          File.delete("inputs/input.js")
          cached_build
          File.read(unrelated_file).should eq("Keep this file")
        end
      end
    end

    { {"app.js/old.js", "app.js"}, {"app.js", "app.js/new.js"} }.each do |old_name, new_name|
      it "publishes an asset bundle that moves from #{old_name} to #{new_name}" do
        with_cached_site do
          site_config = File.read("config.toml")
          bundle_config = ->(name : String) do
            site_config + <<-TOML

              [assets]
              enabled = true
              source_dir = "inputs"
              fingerprint = false
              minify = false

              [[assets.bundles]]
              name = "#{name}"
              files = ["input.js"]
              TOML
          end
          FileUtils.mkdir_p("inputs")
          File.write("inputs/input.js", "old();")
          File.write("config.toml", bundle_config.call(old_name))
          cached_build
          File.read("public/assets/#{old_name}").should eq("old();")

          File.write("inputs/input.js", "newVersion();")
          File.write("config.toml", bundle_config.call(new_name))
          cached_build

          File.file?("public/assets/#{old_name}").should be_false
          File.read("public/assets/#{new_name}").should eq("newVersion();")
        end
      end
    end

    it "publishes a generated 404 in place of a retired output directory" do
      with_cached_site do
        FileUtils.mkdir_p("static/404.html")
        File.write("static/404.html/old.txt", "retired")
        cached_build
        File.read("public/404.html/old.txt").should eq("retired")

        File.delete("static/404.html/old.txt")
        File.write("templates/404.html", "<h1>Not found</h1>")
        cached_build
        cached_build
        File.read("public/404.html").should eq("<h1>Not found</h1>")
      end
    end

    it "keeps unrelated files in a directory that blocks the generated 404" do
      with_cached_site do
        FileUtils.mkdir_p("static/404.html")
        File.write("static/404.html/old.txt", "retired")
        cached_build
        File.write("public/404.html/unrelated.txt", "keep")

        File.delete("static/404.html/old.txt")
        File.write("templates/404.html", "<h1>Not found</h1>")
        expect_raises(Hwaro::HwaroError, /a directory already exists/) { cached_build }
        File.read("public/404.html/unrelated.txt").should eq("keep")
        File.read("public/404.html/old.txt").should eq("retired")
      end
    end

    it "publishes generated metadata in place of retired output directories" do
      with_cached_site do
        config = <<-TOML
          title = "T"
          base_url = "https://example.com"
          [sitemap]
          enabled = false
          [feeds]
          enabled = false
          [robots]
          enabled = false
          [llms]
          enabled = false
          [search]
          enabled = false
          TOML
        File.write("config.toml", config)
        outputs = %w[sitemap.xml rss.xml robots.txt llms.txt search.json]
        outputs.each do |name|
          FileUtils.mkdir_p("static/#{name}")
          File.write("static/#{name}/old.txt", "retired")
        end
        cached_build

        outputs.each do |name|
          File.read("public/#{name}/old.txt").should eq("retired")
          File.delete("static/#{name}/old.txt")
        end
        File.write("config.toml", config.gsub("enabled = false", "enabled = true"))
        cached_build
        outputs.each { |name| File.file?("public/#{name}").should be_true }
      end
    end

    it "publishes a new search shard in place of a retired output directory" do
      with_cached_site do
        File.open("config.toml", "a") do |io|
          io << "\n[search]\nenabled = true\nshards = \"section\"\n"
        end
        FileUtils.mkdir_p("static/search/fresh.json")
        File.write("static/search/fresh.json/old.txt", "retired")
        cached_build
        File.read("public/search/fresh.json/old.txt").should eq("retired")

        File.delete("static/search/fresh.json/old.txt")
        FileUtils.mkdir_p("content/fresh")
        File.write("content/fresh/new.md", "+++\ntitle = \"New entry\"\n+++\nNew content")
        cached_build
        File.read("public/search/fresh.json").should contain("New entry")
      end
    end

    it "creates a search shard directory where a retired file was published" do
      with_cached_site do
        Dir.mkdir_p("static")
        File.write("static/search", "retired")
        cached_build
        File.read("public/search").should eq("retired")

        File.delete("static/search")
        File.open("config.toml", "a") do |io|
          io << "\n[search]\nenabled = true\nshards = \"section\"\n"
        end
        cached_build
        File.file?("public/search/index.json").should be_true
        File.file?("public/search/posts.json").should be_true
      end
    end

    it "preserves current raw files inside a directory needed by a generated file" do
      with_cached_site do
        FileUtils.mkdir_p("content/search.json")
        File.write("content/search.json/current.json", "{}")
        cached_build
        File.read("public/search.json/current.json").should eq("{}")

        File.open("config.toml", "a") { |io| io << "\n[search]\nenabled = true\n" }
        expect_raises(Hwaro::HwaroError, /a directory already exists/) { cached_build }
        File.read("public/search.json/current.json").should eq("{}")
      end
    end

    it "publishes a static directory that replaced a static file" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        File.write("static/thing", "file")
        cached_build

        File.delete("static/thing")
        FileUtils.mkdir_p("static/thing")
        File.write("static/thing/a.txt", "inside")
        cached_build

        File.read("public/thing/a.txt").should eq("inside")
      end
    end

    it "reclaims a retired alias file when uncached serve needs a static directory" do
      with_cached_site do
        File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\naliases = [\"/legacy.html\"]\n+++\ngone body")
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, highlight: false)
        options.serve_mode = true
        options.preserve_output = true
        builder.run(options).should be_true
        File.read("public/legacy.html").should contain("/posts/gone/")

        File.write("content/posts/gone.md", "+++\ntitle = \"Gone\"\n+++\ngone body")
        FileUtils.mkdir_p("static/legacy.html/deep")
        File.write("static/legacy.html/deep/readme.txt", "replacement")

        builder.run(options).should be_true
        File.read("public/legacy.html/deep/readme.txt").should eq("replacement")
      end
    end

    it "preserves an unrelated file that blocks a static directory, including on retries" do
      with_cached_site do
        cached_build
        File.write("public/archive", "locally managed file")
        cache = File.read(".hwaro_cache.json")
        FileUtils.mkdir_p("static/archive/nested")
        File.write("static/archive/nested/new.txt", "static file")

        {false, true, false}.each do |full|
          error = expect_raises(Hwaro::HwaroError, /already in use/) { cached_build(full: full) }
          error.code.should eq("HWARO_E_IO")
          File.read("public/archive").should eq("locally managed file")
          File.read(".hwaro_cache.json").should eq(cache)
        end

        File.rename("public/archive", "saved-archive")
        cached_build
        File.read("public/archive/nested/new.txt").should eq("static file")
        File.read("saved-archive").should eq("locally managed file")
      end
    end

    {"page.md", "raw.json"}.each do |name|
      it "preserves an unrelated file that blocks an output directory for #{name}" do
        with_cached_site do
          cached_build
          File.write("public/archive", "locally managed file")
          FileUtils.mkdir_p("content/archive/nested")
          File.write("content/archive/nested/#{name}", name.ends_with?(".json") ? "{}" : "+++\ntitle = \"Page\"\n+++\nNew page")

          error = expect_raises(Hwaro::HwaroError) { cached_build }
          error.code.should eq("HWARO_E_IO")
          File.read("public/archive").should eq("locally managed file")
        end
      end
    end

    it "publishes a static file that replaced a static directory" do
      with_cached_site do
        FileUtils.mkdir_p("static/dir")
        File.write("static/dir/x.txt", "inside")
        cached_build

        FileUtils.rm_rf("static/dir")
        File.write("static/dir", "file")
        cached_build

        File.file?("public/dir").should be_true
        File.read("public/dir").should eq("file")
      end
    end

    it "preserves unrelated files across retries when a static file would replace a directory" do
      with_cached_site do
        FileUtils.mkdir_p("static/photos")
        File.write("static/photos/old.txt", "retired")
        cached_build

        File.write("public/photos/keep.txt", "keep")
        cache = File.read(".hwaro_cache.json")
        File.delete("static/photos/old.txt")
        Dir.delete("static/photos")
        File.write("static/photos", "new static file")

        {false, true, false}.each do |full|
          error = expect_raises(Hwaro::HwaroError, /directory already exists/) { cached_build(full: full) }
          error.code.should eq("HWARO_E_IO")
          message = error.message.to_s.gsub(/\\+/, "/")
          message.should contain("static/photos")
          message.should contain("public/photos")
          File.read("public/photos/keep.txt").should eq("keep")
          File.read("public/photos/old.txt").should eq("retired")
          File.read(".hwaro_cache.json").should eq(cache)
        end

        File.delete("public/photos/keep.txt")
        cached_build
        File.read("public/photos").should eq("new static file")
      end
    end

    it "fails instead of nesting a static file in a directory of the same name in a shared output tree" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        File.write("static/photos", "new static file")
        FileUtils.mkdir_p("dist/photos")
        File.write("dist/photos/keep.txt", "keep")

        builder = Hwaro::Core::Build::Builder.new
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "dist", parallel: false, highlight: false)
        error = expect_raises(Hwaro::HwaroError) { builder.run(options) }
        error.code.should eq("HWARO_E_IO")
        File.read("dist/photos/keep.txt").should eq("keep")
        File.exists?("dist/photos/photos").should be_false
      end
    end

    it "renders a page where a deleted static file was published" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        File.write("static/thing", "file")
        cached_build

        File.delete("static/thing")
        File.write("content/thing.md", "+++\ntitle = \"Thing\"\n+++\nthing body")
        cached_build

        File.read("public/thing/index.html").should contain("thing body")
      end
    end

    {false, true}.each do |minify|
      it "publishes a raw file where a removed page bundle had a directory (minify=#{minify})" do
        with_cached_site do
          FileUtils.mkdir_p("content/catalog.json")
          File.write("content/catalog.json/index.md", "Original bundle page")
          cached_build(minify: minify)
          File.read("public/catalog.json/index.html").should contain("Original bundle page")

          File.rename("content/catalog.json", "previous-catalog")
          File.write("content/catalog.json", %({ "items": [] }\n))
          cached_build(minify: minify)

          cold = Hwaro::Core::Build::Builder.new
          Hwaro::Content::Hooks.all.each { |hookable| cold.register(hookable) }
          cold.run(Hwaro::Config::Options::BuildOptions.new(
            output_dir: "cold", parallel: false, highlight: false, minify: minify,
          )).should be_true
          File.file?("public/catalog.json").should be_true
          File.read("public/catalog.json").should eq(File.read("cold/catalog.json"))
        end
      end
    end

    it "keeps a cached page when a raw file needs its directory" do
      with_cached_site do
        File.write("content/catalog.md", %(+++\npath = "catalog.json"\n+++\nLive page))
        cached_build

        File.write("content/catalog.json", %({ "items": [] }\n))
        warm = cached_build
        warm.context.not_nil!.stats.pages_rendered.should eq(0)

        cold = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| cold.register(hookable) }
        cold.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "cold", parallel: false, highlight: false)).should be_true
        Dir.children("public/catalog.json").should eq(["index.html"])
        Dir.children("public/catalog.json").sort.should eq(Dir.children("cold/catalog.json").sort)
        File.read("public/catalog.json/index.html").should eq(File.read("cold/catalog.json/index.html"))
      end
    end

    it "publishes a raw file in place of a page's old directory after a path edit" do
      with_cached_site do
        File.write("content/catalog.md", %(+++\npath = "catalog.json"\n+++\nCatalog page))
        cached_build

        File.write("content/catalog.md", %(+++\npath = "archive"\n+++\nCatalog page))
        File.write("content/catalog.json", %({ "items": [] }\n))
        cached_build

        File.read("public/archive/index.html").should contain("Catalog page")
        File.read("public/catalog.json").should eq(%({ "items": [] }\n))
      end
    end

    it "preserves an unrelated file in the old output directory" do
      with_cached_site do
        FileUtils.mkdir_p("content/{catalog}.json")
        File.write("content/{catalog}.json/index.md", "Original bundle page")
        cached_build
        File.write("public/{catalog}.json/notes.txt", "Keep these notes")

        File.rename("content/{catalog}.json", "previous-catalog")
        File.write("content/{catalog}.json", %({ "items": [] }\n))
        cached_build

        File.read("public/{catalog}.json/notes.txt").should eq("Keep these notes")
        File.exists?("public/{catalog}.json/index.html").should be_false
        File.exists?("public/{catalog}.json/{catalog}.json").should be_false
      end
    end

    it "keeps a remapped bundle's asset directory when a raw file needs its path" do
      with_cached_site do
        FileUtils.mkdir_p("content/bundle/catalog.json")
        File.write("content/bundle/index.md", %(+++\npath = "published"\n+++\nBundle page))
        File.write("content/bundle/catalog.json/logo.png", "Logo bytes")
        cached_build

        FileUtils.mkdir_p("content/published")
        File.write("content/published/catalog.json", %({ "items": [] }\n))
        cached_build

        cold = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| cold.register(hookable) }
        cold.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "cold", parallel: false, highlight: false)).should be_true
        Dir.children("public/published/catalog.json").should eq(["logo.png"])
        Dir.children("cold/published/catalog.json").should eq(["logo.png"])
        File.read("public/published/catalog.json/logo.png").should eq("Logo bytes")
        File.read("cold/published/catalog.json/logo.png").should eq("Logo bytes")
      end
    end

    {false, true}.each do |unrelated_file|
      it "handles a bundle asset replacing an output directory (unrelated file: #{unrelated_file})" do
        with_cached_site do
          FileUtils.mkdir_p("content/bundle/download")
          File.write("content/bundle/index.md", %(+++\npath = "published"\n+++\nBundle page))
          File.write("content/bundle/download/old.txt", "Old asset")
          cached_build
          File.read("public/published/download/old.txt").should eq("Old asset")
          File.write("public/published/download/notes.txt", "Keep these notes") if unrelated_file

          File.delete("content/bundle/download/old.txt")
          Dir.delete("content/bundle/download")
          File.write("content/bundle/download", "New asset")
          cached_build

          if unrelated_file
            Dir.children("public/published/download").should eq(["notes.txt"])
            File.read("public/published/download/notes.txt").should eq("Keep these notes")
          else
            File.file?("public/published/download").should be_true
            File.read("public/published/download").should eq("New asset")
          end
        end
      end
    end

    it "still fails when a live static file and a page claim the same path" do
      with_cached_site do
        FileUtils.mkdir_p("static")
        File.write("static/thing", "file")
        cached_build

        File.write("content/thing.md", "+++\ntitle = \"Thing\"\n+++\nthing body")
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        expect_raises(Hwaro::HwaroError, /Unable to create directory/) do
          builder.run(Hwaro::Config::Options::BuildOptions.new(
            output_dir: "public", parallel: false, cache: true, highlight: false,
          ))
        end
        File.read("public/thing").should eq("file")
      end
    end
  end

  # A `[[content.generate]]` page has no source file, so no cache entry named
  # its output: when its record disappeared from the data, the page stayed in
  # `public/` for every later warm build.
  it "removes the page of a generated record that left the data" do
    with_cached_site do
      File.open("config.toml", "a") do |io|
        io << "\n[[content.generate]]\nsource = \"products\"\nsection = \"posts\"\nslug = \"sku\"\ntitle = \"name\"\n"
      end
      FileUtils.mkdir_p("data")
      File.write("data/products.json", %([{"sku": "stay", "name": "Stay"}, {"sku": "leave", "name": "Leave"}]))
      cached_build
      File.exists?("public/posts/leave/index.html").should be_true

      File.write("data/products.json", %([{"sku": "stay", "name": "Stay"}]))
      cached_build
      File.exists?("public/posts/leave/index.html").should be_false
      File.exists?("public/posts/stay/index.html").should be_true
    end
  end

  # The search generator claimed nothing, so the claims diff could not see
  # the files an earlier config published and this one does not.
  it "removes search outputs the search config stopped publishing" do
    with_cached_site do
      base = File.read("config.toml")
      File.write("config.toml", base + "\n[search]\nenabled = true\nshards = \"section\"\n")
      cached_build
      File.exists?("public/search.json").should be_true
      File.exists?("public/search/index.json").should be_true

      File.write("config.toml", base + "\n[search]\nenabled = true\nshards = \"section\"\nsingle_file = false\n")
      cached_build
      File.exists?("public/search.json").should be_false
      File.exists?("public/search/posts.json").should be_true

      File.write("config.toml", base + "\n[search]\nenabled = true\n")
      cached_build
      File.exists?("public/search.json").should be_true
      Dir.exists?("public/search").should be_false

      File.write("config.toml", base)
      cached_build
      File.exists?("public/search.json").should be_false
    end
  end

  # Sitemap, feed and llms files were never claimed, so the claims diff
  # could not see the ones an earlier config published and this one does not.
  it "removes sitemap.xml once the sitemap is disabled" do
    with_cached_site do
      cached_build
      File.exists?("public/sitemap.xml").should be_true

      File.write("config.toml", File.read("config.toml").sub("[sitemap]\nenabled = true", "[sitemap]\nenabled = false"))
      cached_build
      File.exists?("public/sitemap.xml").should be_false
    end
  end

  it "restores static files when the sitemap stops publishing split parts" do
    with_cached_site do
      FileUtils.mkdir_p("static")
      static_xml = "<static-sitemap/>\n"
      File.write("static/sitemap-1.xml", static_xml)
      cached_build

      # Model the index left by a previous build with more than 50,000 URLs.
      File.write("public/sitemap.xml", Hwaro::Content::Seo::Sitemap::INDEX_HEADER + <<-XML)
          <sitemap>
            <loc>http://localhost/sitemap-1.xml</loc>
          </sitemap>
        </sitemapindex>
        XML
      File.write("public/sitemap-1.xml", "<urlset/>\n")
      File.delete("content/posts/gone.md")

      cached_build
      File.read("public/sitemap.xml").should contain("<urlset")
      File.read("public/sitemap-1.xml").should eq(static_xml)
    end
  end

  it "removes the main feed once feeds are disabled" do
    with_cached_site do
      base = File.read("config.toml")
      File.write("config.toml", base + "\n[feeds]\nenabled = true\n")
      cached_build
      File.exists?("public/rss.xml").should be_true

      File.write("config.toml", base + "\n[feeds]\nenabled = false\n")
      cached_build
      File.exists?("public/rss.xml").should be_false
    end
  end

  it "removes a section feed once the section stops generating it" do
    with_cached_site do
      File.write("content/posts/_index.md", "+++\ntitle = \"Posts\"\ngenerate_feeds = true\n+++\n")
      cached_build
      File.exists?("public/posts/rss.xml").should be_true

      File.write("content/posts/_index.md", "+++\ntitle = \"Posts\"\n+++\n")
      cached_build
      File.exists?("public/posts/rss.xml").should be_false
      File.exists?("public/posts/index.html").should be_true
    end
  end

  it "removes taxonomy term feeds once the taxonomy stops generating them" do
    with_cached_site do
      base = File.read("config.toml")
      File.write("config.toml", base.sub("name = \"tags\"", "name = \"tags\"\nfeed = true"))
      cached_build
      File.exists?("public/tags/keep-tag/rss.xml").should be_true

      File.write("config.toml", base)
      cached_build
      File.exists?("public/tags/keep-tag/rss.xml").should be_false
      File.exists?("public/tags/keep-tag/index.html").should be_true
    end
  end

  it "removes the term feed of a removed term under a custom [feeds] filename" do
    with_cached_site do
      base = File.read("config.toml")
      # `filename` names the main feed only; a term feed keeps rss.xml.
      File.write("config.toml", base.sub("name = \"tags\"", "name = \"tags\"\nfeed = true") +
                                "\n[feeds]\nenabled = true\nfilename = \"feed.xml\"\n")
      cached_build
      File.exists?("public/feed.xml").should be_true
      File.exists?("public/tags/gone-tag/rss.xml").should be_true

      File.delete("content/posts/gone.md")
      cached_build
      File.exists?("public/tags/gone-tag/rss.xml").should be_false
      File.exists?("public/tags/keep-tag/rss.xml").should be_true
    end
  end

  it "removes llms files once they are disabled" do
    with_cached_site do
      base = File.read("config.toml")
      File.write("config.toml", base + "\n[llms]\nenabled = true\nfull_enabled = true\n")
      cached_build
      File.exists?("public/llms-full.txt").should be_true

      File.write("config.toml", base + "\n[llms]\nenabled = true\nfull_enabled = false\n")
      cached_build
      File.exists?("public/llms-full.txt").should be_false
      File.exists?("public/llms.txt").should be_true

      File.write("config.toml", base + "\n[llms]\nenabled = false\n")
      cached_build
      File.exists?("public/llms.txt").should be_false
    end
  end

  describe "when the cache does not describe the output directory" do
    it "removes a page deleted since a plain (uncached) build" do
      with_cached_site do
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        builder.run(Hwaro::Config::Options::BuildOptions.new(
          output_dir: "public", parallel: false, cache: false, highlight: false,
        )).should be_true
        File.exists?("public/posts/gone/index.html").should be_true

        File.delete("content/posts/gone.md")
        cached_build

        File.exists?("public/posts/gone/index.html").should be_false
        File.exists?("public/legacy/index.html").should be_false
        File.exists?("public/tags/gone-tag/index.html").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end

    it "removes a deleted page when the cache file is corrupt" do
      with_cached_site do
        cached_build
        File.write(".hwaro_cache.json", "{garbage")
        File.delete("content/posts/gone.md")
        cached_build

        File.exists?("public/posts/gone/index.html").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end

    # Serve keeps its own cache file, so a `serve --cache` session in between
    # does not make the next `build --cache` forget `public/` (and wipe it,
    # regenerating every image).
    it "keeps public/ across a serve --cache session" do
      with_cached_site do
        cached_build
        File.write("public/sentinel.txt", "kept")

        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        serve_options = Hwaro::Config::Options::BuildOptions.new(
          output_dir: ".hwaro/serve", parallel: false, cache: true, highlight: false,
        )
        serve_options.serve_mode = true
        builder.run(serve_options).should be_true
        File.exists?(".hwaro/serve_cache.json").should be_true

        cached_build
        File.read("public/sentinel.txt").should eq("kept")
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end

    it "removes a deleted page after the cache was used for another output directory" do
      with_cached_site do
        cached_build
        File.delete("content/posts/gone.md")
        builder = Hwaro::Core::Build::Builder.new
        Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
        builder.run(Hwaro::Config::Options::BuildOptions.new(
          output_dir: "other", parallel: false, cache: true, highlight: false,
        )).should be_true
        cached_build

        File.exists?("public/posts/gone/index.html").should be_false
        File.exists?("public/posts/keep/index.html").should be_true
      end
    end
  end

  it "leaves an untouched page's output alone" do
    with_cached_site do
      cached_build
      before = File.read("public/posts/keep/index.html")
      cached_build

      File.exists?("public/posts/keep/index.html").should be_true
      File.read("public/posts/keep/index.html").should eq(before)
      File.exists?("public/posts/gone/index.html").should be_true
    end
  end

  # CI restoring the cache under another checkout path, Docker vs native, a
  # renamed project directory: the entries named the old tree, the prune
  # refused every one of them, and the pages stayed published for good.
  it "prunes deleted, drafted and re-slugged pages after the workspace moved" do
    Dir.mktmpdir do |tmp|
      before = File.join(tmp, "a")
      after = File.join(tmp, "b")
      with_cached_site do |dir|
        File.write("content/posts/draft.md", "+++\ntitle = \"Draft\"\n+++\nbody")
        File.write("content/about.md", "+++\ntitle = \"About\"\n+++\nbody")
        cached_build
        FileUtils.cp_r(dir, before)
      end
      File.rename(before, after)

      Dir.cd(after) do
        File.exists?("public/legacy/index.html").should be_true
        File.delete("content/posts/gone.md")
        File.write("content/posts/draft.md", "+++\ntitle = \"Draft\"\ndraft = true\n+++\nbody")
        File.write("content/about.md", "+++\ntitle = \"About\"\nslug = \"about-us\"\n+++\nbody")
        kept = File.info("public/posts/keep/index.html").modification_time
        cached_build

        File.exists?("public/posts/gone/index.html").should be_false
        File.exists?("public/legacy/index.html").should be_false
        File.exists?("public/posts/draft/index.html").should be_false
        File.exists?("public/about/index.html").should be_false
        File.exists?("public/about-us/index.html").should be_true
        # Moving the tree is not an edit: the untouched page stays a cache hit.
        File.info("public/posts/keep/index.html").modification_time.should eq(kept)
        File.read(".hwaro_cache.json").should_not contain(File.basename(tmp))
      end
    end
  end
end

describe "orphaned output deletion" do
  it "does not follow a symlinked output parent outside the output directory" do
    Dir.mktmpdir do |dir|
      output_dir = File.join(dir, "public")
      outside_dir = File.join(dir, "outside", "nested")
      FileUtils.mkdir_p(output_dir)
      FileUtils.mkdir_p(outside_dir)
      victim = File.join(outside_dir, "victim.html")
      File.write(victim, "keep")
      File.symlink(File.dirname(outside_dir), File.join(output_dir, "escape"))

      builder = Hwaro::Core::Build::Builder.new
      stale = File.join(output_dir, "escape", "nested", "victim.html")
      builder.run_delete_orphaned_outputs([stale], output_dir)

      File.read(victim).should eq("keep")
      Dir.exists?(outside_dir).should be_true
    end
  end
end

# A section renamed by case only on a case-folding filesystem (macOS, Windows):
# the previous build's entries and claims spell the bundle asset's path the old
# way, and on that filesystem they name the very file this build publishes. The
# asset copy keeps its source mtime, so it reads as unwritten and the prune
# deleted it from both the default-language and the translated URL.
describe "cache: case-only section rename" do
  it "keeps the bundle asset copies a cold build publishes" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("probe", "")
        pending!("needs a case-insensitive filesystem") unless Hwaro::Utils::PathUtils.case_folding_fs?(File.join(dir, "probe"))
        File.write("config.toml", <<-TOML)
          title = "T"
          base_url = "http://localhost"
          default_language = "en"
          [languages.en]
          language_name = "English"
          [languages.ko]
          language_name = "Korean"
          TOML
        FileUtils.mkdir_p("content/docs/b")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("templates/section.html", "{{ content }}")
        File.write("content/docs/_index.md", "+++\ntitle = \"Docs\"\n+++\n")
        File.write("content/docs/b/index.md", "+++\ntitle = \"B\"\n+++\n![x](pic.png)\n")
        File.write("content/docs/b/index.ko.md", "+++\ntitle = \"B ko\"\n+++\n![x](pic.png)\n")
        File.write("content/docs/b/pic.png", "PNG")
        cached_build

        File.rename("content/docs", "content/Docs")
        cached_build

        File.exists?("public/Docs/b/pic.png").should be_true
        File.exists?("public/ko/Docs/b/pic.png").should be_true
        Dir.children("public").should contain("Docs")
      end
    end
  end

  # A static copy is skipped (unchanged) or rewritten in place, never
  # replaced by a rename, so the file kept the old spelling and a
  # case-sensitive host 404'd the new one after deploy.
  it "respells a static file renamed by case only" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("probe", "")
        pending!("needs a case-insensitive filesystem") unless Hwaro::Utils::PathUtils.case_folding_fs?(File.join(dir, "probe"))
        File.write("config.toml", "title = \"T\"\nbase_url = \"http://localhost\"\n")
        FileUtils.mkdir_p("static/Img")
        File.write("static/Logo.txt", "LOGO")
        File.write("static/Img/a.txt", "A")
        cached_build

        File.rename("static/Logo.txt", "static/logo.txt")
        File.rename("static/Img", "static/img")
        cached_build

        Dir.children("public").should contain("logo.txt")
        Dir.children("public").should_not contain("Logo.txt")
        Dir.children("public").should contain("img")
        File.read("public/logo.txt").should eq("LOGO")
      end
    end
  end
end
