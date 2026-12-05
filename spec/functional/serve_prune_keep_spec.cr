require "../spec_helper"
require "../../src/services/server/server"

# Every serve prune deletes only what nothing in the current output still
# claims: a page output, an alias stub, a static or content-file copy, a
# generated output, or any file this pass wrote. The prunes used to guard
# against page outputs alone, and compared paths byte-for-byte while the
# filesystem (APFS, NTFS) folds case.

private def keep_options : Hwaro::Config::Options::BuildOptions
  options = Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public",
    parallel: false,
    highlight: false,
  )
  options.serve_mode = true
  options.preserve_output = true
  options
end

private def keep_builder : Hwaro::Core::Build::Builder
  Hwaro::Services::Server.new.@builder
end

private def write_keep_site(taxonomy_name : String = "tags")
  File.write("config.toml", <<-TOML
    title = "Keep"
    base_url = "https://example.com"

    [[taxonomies]]
    name = "#{taxonomy_name}"
    TOML
  )
  FileUtils.mkdir_p("content/posts")
  FileUtils.mkdir_p("templates")
  File.write("templates/page.html", "<html><body>{{ page.title }}</body></html>")
  File.write("templates/taxonomy.html", "<html><body>index</body></html>")
  File.write("templates/taxonomy_term.html", "<html><body>term</body></html>")
  File.write("content/posts/keep.md", "---\ntitle: Keep\n#{taxonomy_name}: [shared]\n---\nkeep")
  File.write("content/posts/tips.md", "---\ntitle: Tips\n#{taxonomy_name}: [shared, tips]\n---\ntips")
end

private def case_insensitive_fs? : Bool
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "probe"), "")
    File.exists?(File.join(dir, "PROBE"))
  end
end

private def redirect_stub?(path : String) : Bool
  File.exists?(path) && File.read(path).includes?("/posts/tips/")
end

describe "serve prune keep-set" do
  it "keeps an alias stub that takes over a pruned term page (incremental)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        File.exists?("public/tags/tips/index.html").should be_true

        File.write("content/posts/tips.md", "---\ntitle: Tips\ntags: [shared, howto]\naliases: [/tags/tips/]\n---\ntips")
        builder.run_incremental(["content/posts/tips.md"], options).should be_true

        redirect_stub?("public/tags/tips/index.html").should be_true
      end
    end
  end

  it "keeps an alias stub that takes over a pruned term page (full rebuild)" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true

        File.write("content/posts/tips.md", "---\ntitle: Tips\ntags: [shared, howto]\naliases: [/tags/tips/]\n---\ntips")
        builder.run(options).should be_true

        redirect_stub?("public/tags/tips/index.html").should be_true
      end
    end
  end

  it "keeps the static file a pruned term page was shadowing" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        FileUtils.mkdir_p("static/tags/tips")
        File.write("static/tags/tips/index.html", "STATIC")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true

        File.write("content/posts/tips.md", "---\ntitle: Tips\ntags: [shared]\n---\ntips")
        builder.run_incremental(["content/posts/tips.md"], options).should be_true
        File.read("public/tags/tips/index.html").should eq("STATIC")

        File.write("content/posts/keep.md", "---\ntitle: Keep again\ntags: [shared]\n---\nkeep")
        builder.run(options).should be_true
        File.read("public/tags/tips/index.html").should eq("STATIC")
      end
    end
  end

  it "keeps the static file a page that stopped rendering was shadowing" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        FileUtils.mkdir_p("static/posts/keep")
        File.write("static/posts/keep/index.html", "STATIC")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        File.read("public/posts/keep/index.html").should_not eq("STATIC")

        File.write("content/posts/keep.md", "---\ntitle: Keep\nrender: false\ntags: [shared]\n---\nkeep")
        builder.run_incremental(["content/posts/keep.md"], options).should be_true

        File.read("public/posts/keep/index.html").should eq("STATIC")
      end
    end
  end

  it "restores a content file ahead of a static copy when a page moves" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        File.open("config.toml", "a") { |file| file << "\n[content.files]\nallow_extensions = [\"html\"]\n" }
        FileUtils.mkdir_p("content/posts/keep")
        FileUtils.mkdir_p("static/posts/keep")
        File.write("content/posts/keep/index.html", "<p>CONTENT</p>")
        File.write("static/posts/keep/index.html", "<p>STATIC</p>")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        File.read("public/posts/keep/index.html").should contain("<body>Keep</body>")

        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: moved\ntags: [shared]\n---\nkeep")
        builder.run_incremental(["content/posts/keep.md"], options).should be_true

        File.read("public/posts/moved/index.html").should contain("<body>Keep</body>")
        File.read("public/posts/keep/index.html").should eq("<p>CONTENT</p>")
      end
    end
  end

  it "restores minified raw JSON when a page drops its JSON output" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        FileUtils.mkdir_p("content/posts/keep")
        File.write("content/posts/keep/index.json", %({\n  "source": "raw"\n}\n))
        File.write("content/posts/keep.md", "+++\ntitle = \"Keep\"\noutputs = [\"json\"]\n+++\nkeep")
        File.write("templates/page.json.jinja", %({"source":"page"}))
        builder = keep_builder
        options = keep_options
        options.minify = true
        builder.run(options).should be_true
        File.read("public/posts/keep/index.json").should eq(%({"source":"page"}))

        File.write("content/posts/keep.md", "+++\ntitle = \"Keep\"\n+++\nkeep")
        builder.run_incremental(["content/posts/keep.md"], options).should be_true

        File.read("public/posts/keep/index.json").should eq(%({"source":"raw"}))
      end
    end
  end

  it "restores a raw search file when the generated index becomes empty" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", %(title = "Search"\nbase_url = "https://example.com"\n[search]\nenabled = true\n))
        FileUtils.mkdir_p("content")
        FileUtils.mkdir_p("templates")
        File.write("templates/page.html", "{{ content }}")
        File.write("content/demo.md", "+++\ntitle = \"Demo\"\n+++\nBody")
        File.write("content/search.json", %({"source":"raw"}))
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        File.read("public/search.json").should contain("Demo")

        File.write("content/demo.md", "+++\ntitle = \"Demo\"\nin_search_index = false\n+++\nBody")
        builder.run_incremental(["content/demo.md"], options).should be_true

        File.read("public/search.json").should eq(%({"source":"raw"}))
      end
    end
  end

  it "keeps an alias whose case changed (case-insensitive filesystems)" do
    pending!("case-sensitive filesystem") unless case_insensitive_fs?
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        File.write("content/posts/tips.md", "---\ntitle: Tips\ntags: [shared]\naliases: [/Old/]\n---\ntips")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true

        File.write("content/posts/tips.md", "---\ntitle: Tips\ntags: [shared]\naliases: [/old/]\n---\ntips")
        builder.run_incremental(["content/posts/tips.md"], options).should be_true
        redirect_stub?("public/old/index.html").should be_true

        File.write("content/posts/tips.md", "---\ntitle: Tips\ntags: [shared]\naliases: [/OLD/]\n---\ntips")
        builder.run(options).should be_true
        redirect_stub?("public/OLD/index.html").should be_true
      end
    end
  end

  it "keeps the term pages of a taxonomy whose name changed case (case-insensitive filesystems)" do
    pending!("case-sensitive filesystem") unless case_insensitive_fs?
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site("Tags")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true

        write_keep_site("tags")
        builder.run(options).should be_true
        File.exists?("public/tags/shared/index.html").should be_true
        File.exists?("public/tags/index.html").should be_true
      end
    end
  end

  # The case-folded comparison only keeps a candidate that is the SAME file
  # as a kept path. On a case-sensitive filesystem `posts/Foo/` and
  # `posts/foo/` are two files, and the old spelling is stale.
  it "removes the old spelling of a slug renamed by case (case-sensitive filesystems)" do
    pending!("case-folding filesystem") if case_insensitive_fs?
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: Foo\ntags: [shared]\n---\nkeep")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        File.exists?("public/posts/Foo/index.html").should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: foo\ntags: [shared]\n---\nkeep")
        builder.run_incremental(["content/posts/keep.md"], options).should be_true

        File.exists?("public/posts/foo/index.html").should be_true
        Dir.exists?("public/posts/Foo").should be_false
      end
    end
  end

  it "keeps a slug renamed by case (case-folding filesystems)" do
    pending!("case-sensitive filesystem") unless case_insensitive_fs?
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: Foo\ntags: [shared]\n---\nkeep")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true

        File.write("content/posts/keep.md", "---\ntitle: Keep\nslug: foo\ntags: [shared]\n---\nkeep")
        builder.run_incremental(["content/posts/keep.md"], options).should be_true

        File.exists?("public/posts/foo/index.html").should be_true
      end
    end
  end

  # A static copy is skipped (unchanged) or rewritten in place, never replaced
  # by a rename, so the file kept the old spelling — and the dev server 404s a
  # case-mismatched path, so the new URL answered 404 for the whole session.
  it "respells a static file renamed by case only (case-folding filesystems)" do
    pending!("case-sensitive filesystem") unless case_insensitive_fs?
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        FileUtils.mkdir_p("static")
        File.write("static/Logo.txt", "LOGO")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        stale = builder.stale_outputs_for_removed(["static/Logo.txt"], "public")

        File.rename("static/Logo.txt", "static/logo.txt")
        builder.run(options).should be_true
        builder.prune_unclaimed_outputs(stale, "public") unless stale.empty?

        Dir.children("public").should contain("logo.txt")
        Dir.children("public").should_not contain("Logo.txt")
      end
    end
  end

  # A bundle asset publishes under its page's URL. Its source still being on
  # disk kept the copy at the OLD URL alive after the page moved.
  it "removes a moved bundle page's assets from the old URL" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        write_keep_site
        FileUtils.mkdir_p("content/posts/bund")
        File.write("content/posts/bund/index.md", "---\ntitle: Bund\n---\nbody")
        File.write("content/posts/bund/pic.png", "PNG")
        builder = keep_builder
        options = keep_options
        builder.run(options).should be_true
        File.exists?("public/posts/bund/pic.png").should be_true

        File.write("content/posts/bund/index.md", "---\ntitle: Bund\nslug: moved\n---\nbody")
        builder.run(options).should be_true

        File.exists?("public/posts/moved/pic.png").should be_true
        Dir.exists?("public/posts/bund").should be_false
      end
    end
  end
end
