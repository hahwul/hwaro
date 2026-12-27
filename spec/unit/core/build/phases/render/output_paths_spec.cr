require "../../../../../support/build_helper"

describe Hwaro::Core::Build::Builder, "#output_losers" do
  it "uses the same source order for sorted and shuffled writers, including decoded file conflicts" do
    builder = Hwaro::Core::Build::Builder.new
    pages = ["/", "/blog/post-1/", "/blog/%70ost-1/", "/index.html/child/", "/blog//post-1/"].map_with_index do |url, i|
      Hwaro::Models::Page.new("p#{i}.md").tap(&.url=(url))
    end
    expected = Set{"p2.md", "p3.md", "p4.md"}
    builder.output_losers(pages).should eq(expected)
    builder.output_losers(pages.reverse).should eq(expected)
    pages.any?(&.output_suppressed).should be_false
  end

  it "rechecks URL ownership after transform hooks on a cold SEO build" do
    build_site(
      BASIC_CONFIG,
      content_files: {"a.md" => "Alpha", "b.md" => "Bravo"},
      template_files: {"page.html" => "{{ og_all_tags }}{{ content | safe }}"},
    ) do |_, builder|
      builder.test_lifecycle.on(Hwaro::Core::Lifecycle::HookPoint::AfterTransform, name: "swap-urls") do |ctx|
        a, b = ctx.pages
        a.url, b.url = b.url, a.url
        Hwaro::Core::Lifecycle::HookResult::Continue
      end
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "swapped", cache: true))
      File.read("swapped/a/index.html").should contain("<p>Bravo</p>")
      File.read("swapped/b/index.html").should contain("<p>Alpha</p>")
    end
  end
end

# Authored pages whose output collides with a GENERATED path: a paginator's
# `/page/N/`, a taxonomy page, or a generated file such as sitemap.xml.
describe "Render output paths: authored vs generated collisions" do
  it "keeps an authored page over a colliding paginator page, with a warning" do
    log = with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n\n[pagination]\nenabled = true\nper_page = 1\n",
        content_files: {
          "blog/_index.md" => "+++\ntitle = \"Blog\"\n+++\n",
          "blog/p1.md"     => "+++\ntitle = \"P1\"\n+++\nP1",
          "blog/p2.md"     => "+++\ntitle = \"P2\"\n+++\nP2",
          "blog/page/2.md" => "+++\ntitle = \"Authored\"\n+++\nAUTHORED-PAGE-2",
        },
        template_files: {
          "page.html"    => "{{ content }}",
          "section.html" => "PAGE={{ paginator.current_index }}",
        },
        parallel: true,
      ) do
        File.read("public/blog/page/2/index.html").should contain("AUTHORED-PAGE-2")
      end
    end
    log.should contain("content page 'blog/page/2.md' publishes the same path")
  end

  it "keeps the generated taxonomy term page over a colliding authored page, with a warning" do
    log = with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n\n[[taxonomies]]\nname = \"tags\"\n",
        content_files: {
          "post.md" => "+++\ntitle = \"Post\"\ntags = [\"c\"]\n+++\nPost",
          "tc.md"   => "+++\ntitle = \"TagC\"\npath = \"tags/c\"\n+++\nAUTHORED-TAG",
        },
        template_files: {
          "page.html"          => "{{ content }}",
          "taxonomy.html"      => "TAXONOMY",
          "taxonomy_term.html" => "TERM={{ taxonomy_term }}",
        },
      ) do
        File.read("public/tags/c/index.html").should contain("TERM=c")
        File.read("public/tags/index.html").should contain("TAXONOMY")
      end
    end
    log.should contain("replaces content page 'tc.md'")
  end

  it "keeps the generated taxonomy index over an authored tags/_index.md" do
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n\n[[taxonomies]]\nname = \"tags\"\n",
      content_files: {
        "post.md"        => "+++\ntitle = \"Post\"\ntags = [\"c\"]\n+++\nPost",
        "tags/_index.md" => "+++\ntitle = \"All tags\"\n+++\nAUTHORED-INDEX",
      },
      template_files: {
        "page.html"          => "{{ content }}",
        "section.html"       => "{{ content }}",
        "taxonomy.html"      => "TAXONOMY",
        "taxonomy_term.html" => "TERM={{ taxonomy_term }}",
      },
    ) do
      File.read("public/tags/index.html").should contain("TAXONOMY")
    end
  end

  it "keeps a pagination page over an alias stub naming it, cold and on --cache" do
    rebuild = -> {
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
    }
    log = with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n\n[pagination]\nenabled = true\nper_page = 1\n",
        content_files: {
          "blog/_index.md" => "+++\ntitle = \"Blog\"\n+++\n",
          "blog/p1.md"     => "+++\ntitle = \"P1\"\n+++\nP1",
          "blog/p2.md"     => "+++\ntitle = \"P2\"\naliases = [\"/blog/page/2/\"]\n+++\nP2",
        },
        template_files: {
          "page.html"    => "{{ content }}",
          "section.html" => "PAGER={{ paginator.current_index }}",
        },
        cache: true,
      ) do
        File.read("public/blog/page/2/index.html").should contain("PAGER=2")
        # A warm build that re-renders only the aliasing page.
        File.write("content/blog/p2.md", "+++\ntitle = \"P2\"\naliases = [\"/blog/page/2/\"]\n+++\nP2 edited")
        rebuild.call
        File.read("public/blog/page/2/index.html").should contain("PAGER=2")
      end
    end
    log.should contain("collides with a pagination page of 'blog/_index.md'")
  end

  # The pager URL escapes paginate_path (`/blog/p%23x/2/`) while its
  # directory keeps the raw name (`blog/p#x/2/`); an alias naming the pager
  # by its URL claims the same file and must lose to it the same way.
  it "keeps a pagination page over an alias naming its escaped URL, cold and on --cache" do
    rebuild = -> {
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
    }
    about = "+++\ntitle = \"About\"\naliases = [\"/blog/p%23x/2/\"]\n+++\nAbout"
    log = with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n",
        content_files: {
          "blog/_index.md" => "+++\ntitle = \"Blog\"\npaginate = 1\npaginate_path = \"p#x\"\n+++\n",
          "blog/p1.md"     => "+++\ntitle = \"P1\"\ndate = 2024-01-01\n+++\nP1",
          "blog/p2.md"     => "+++\ntitle = \"P2\"\ndate = 2024-01-02\n+++\nP2",
          "about.md"       => about,
        },
        template_files: {
          "page.html"    => "{{ content }}",
          "section.html" => "PAGER={{ paginator.current_index }}",
        },
        cache: true,
      ) do
        File.read("public/blog/p#x/2/index.html").should contain("PAGER=2")
        File.write("content/about.md", about + " edited")
        rebuild.call
        File.read("public/blog/p#x/2/index.html").should contain("PAGER=2")
      end
    end
    log.should contain("Duplicate alias output path '/blog/p%23x/2/' — alias on 'about.md' collides with a pagination page of 'blog/_index.md'")
  end

  it "replaces a removed page's directory with the alias stub file that now wins its path on --cache" do
    rebuild = -> {
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
    }
    with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n",
        content_files: {
          "about.md"       => "+++\ntitle = \"About\"\naliases = [\"/legacy.html\"]\n+++\nAbout",
          "legacy.html.md" => "+++\ntitle = \"Legacy\"\n+++\nLEGACY",
        },
        template_files: {"page.html" => "{{ content }}"},
        cache: true,
      ) do
        File.read("public/legacy.html/index.html").should contain("LEGACY")
        File.delete("content/legacy.html.md")
        File.write("content/about.md", "+++\ntitle = \"About\"\naliases = [\"/legacy.html\"]\n+++\nAbout edited")
        rebuild.call
        File.read("public/legacy.html").should contain("Redirecting to <a href=\"/about/\"")
      end
    end
  end

  it "writes an alias stub on --cache once the page or pager page holding its path is gone" do
    rebuild = -> {
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
    }
    with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n\n[pagination]\nenabled = true\nper_page = 1\n",
        content_files: {
          "about.md"       => "+++\ntitle = \"About\"\naliases = [\"/target/\", \"/blog/page/2/\", \"/legacy.html\"]\n+++\nAbout",
          "target.md"      => "+++\ntitle = \"Target\"\n+++\nTARGET",
          "legacy.html.md" => "+++\ntitle = \"Legacy\"\n+++\nLEGACY",
          "blog/_index.md" => "+++\ntitle = \"Blog\"\n+++\n",
          "blog/p1.md"     => "+++\ntitle = \"P1\"\n+++\nP1",
          "blog/p2.md"     => "+++\ntitle = \"P2\"\n+++\nP2",
        },
        template_files: {
          "page.html"    => "{{ content }}",
          "section.html" => "PAGER={{ paginator.current_index }}",
        },
        cache: true,
      ) do
        File.read("public/target/index.html").should contain("TARGET")
        # The aliasing page itself is untouched: only what held its paths goes.
        File.delete("content/target.md")
        File.delete("content/legacy.html.md")
        File.delete("content/blog/p2.md")
        rebuild.call
        File.read("public/target/index.html").should contain("Redirecting to <a href=\"/about/\"")
        File.read("public/legacy.html").should contain("Redirecting to <a href=\"/about/\"")
        File.read("public/blog/page/2/index.html").should contain("Redirecting to <a href=\"/about/\"")
      end
    end
  end

  it "fails with a classified I/O error when a page's slug shadows sitemap.xml" do
    err = expect_raises(Hwaro::HwaroError) do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n\n[sitemap]\nenabled = true\n",
        content_files: {"sm.md" => "+++\ntitle = \"SM\"\nslug = \"sitemap.xml\"\n+++\nx"},
        template_files: {"page.html" => "{{ content }}"},
      ) { }
    end
    err.code.should eq(Hwaro::Errors::HWARO_E_IO)
    err.message.to_s.should contain("a directory already exists at that path")
  end

  # A query or fragment is not part of the path a static host serves:
  # `/old/a?x=1` became the directory `public/old/a?x=1/` (and a Windows
  # build failure, `?` being illegal there).
  it "skips an alias carrying a ?query or #fragment with a warning" do
    log = with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost\"\n",
        content_files: {"p.md" => "+++\ntitle = \"P\"\naliases = [\"/old/a?x=1\", \"/old/b#frag\", \"/old/c/\"]\n+++\nP"},
        template_files: {"page.html" => "{{ content }}"},
      ) do
        Dir.exists?("public/old/a?x=1").should be_false
        Dir.exists?("public/old/b#frag").should be_false
        File.exists?("public/old/c/index.html").should be_true
      end
    end
    log.should contain(%(Skipping alias "/old/a?x=1" on p.md))
    log.should contain(%(Skipping alias "/old/b#frag" on p.md))
  end

  # #881: the alias stub's canonical is the target's absolute URL
  # (base_url + target), refreshed when base_url changes on --cache.
  it "gives an alias stub an absolute canonical and noindex" do
    build_site(
      "title = \"T\"\nbase_url = \"https://example.com/sub\"\n",
      content_files: {"projects/dalfox.md" => "+++\ntitle = \"D\"\naliases = [\"/archive/dalfox/\"]\n+++\nD"},
      template_files: {"page.html" => "{{ content }}"},
      cache: true,
    ) do
      html = File.read("public/archive/dalfox/index.html")
      html.should contain(%(<link rel="canonical" href="https://example.com/sub/projects/dalfox/">))
      html.should contain(%(<meta name="robots" content="noindex">))
      html.should contain(%(url=/sub/projects/dalfox/"))

      File.write("config.toml", "title = \"T\"\nbase_url = \"https://example.org/sub\"\n")
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
      File.read("public/archive/dalfox/index.html").should contain(%(href="https://example.org/sub/projects/dalfox/"))
    end
  end

  # `redirect_to = "@/…"` was written verbatim as `url=@/blog/b.md`.
  it "resolves an @/ redirect_to target base_path-aware, and refreshes it on --cache" do
    rebuild = -> {
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
    }
    log = with_captured_log do
      build_site(
        "title = \"T\"\nbase_url = \"http://localhost/sub\"\n",
        content_files: {
          "a.md"       => "+++\ntitle = \"A\"\nredirect_to = \"@/blog/b.md#top\"\n+++\n",
          "missing.md" => "+++\ntitle = \"M\"\nredirect_to = \"@/nope.md\"\n+++\n",
          "blog/b.md"  => "+++\ntitle = \"B\"\n+++\nB",
        },
        template_files: {"page.html" => "{{ content }}"},
        cache: true,
      ) do
        File.read("public/a/index.html").should contain(%(url=/sub/blog/b/#top"))
        # The target moves; the redirect page's own source does not change.
        File.write("content/blog/b.md", "+++\ntitle = \"B\"\nslug = \"moved\"\n+++\nB")
        rebuild.call
        File.read("public/a/index.html").should contain(%(url=/sub/blog/moved/#top"))
      end
    end
    log.should contain(%(`redirect_to` "@/nope.md" in 'missing.md' could not be resolved))
  end

  # A warm build skips the unchanged redirect stub, and with it the report of
  # its unresolved target: the warning showed once, then never again, while
  # a cold build and body `@/` links report it on every build.
  it "reports an unresolved @/ redirect_to target on every --cache build" do
    rebuild = -> {
      builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hookable| builder.register(hookable) }
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: false, cache: true, highlight: false))
    }
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n",
      content_files: {
        "missing.md" => "+++\ntitle = \"M\"\nredirect_to = \"@/nope.md\"\n+++\n",
        "b.md"       => "+++\ntitle = \"B\"\n+++\nB",
      },
      template_files: {"page.html" => "{{ content }}"},
      cache: true,
    ) do
      File.write("content/b.md", "+++\ntitle = \"B\"\n+++\nB edited")
      log = with_captured_log { rebuild.call }
      log.should contain(%(`redirect_to` "@/nope.md" in 'missing.md' could not be resolved))
    end
  end

  # Regression: get_taxonomy counted a collision loser (and listed a term
  # only it carried, linking an unwritten term page) while the term page
  # left it out.
  it "keeps a collision loser out of get_taxonomy" do
    build_site(
      "title = \"T\"\nbase_url = \"http://localhost\"\n\n[[taxonomies]]\nname = \"tags\"\n",
      content_files: {
        "index.md" => "+++\ntitle = \"H\"\n+++\n",
        "a.md"     => "+++\ntitle = \"A\"\ntags = [\"x\"]\n+++\nA",
        "b.md"     => "+++\ntitle = \"B\"\nslug = \"a\"\ntags = [\"x\", \"lost\"]\n+++\nB",
      },
      template_files: {
        "index.html" => "{% for t in get_taxonomy(kind='tags').items %}[{{ t.name }}={{ t.pages | length }}]{% endfor %}",
        "page.html"  => "{{ content }}",
      },
    ) do
      File.read("public/index.html").should eq("[x=1]")
    end
  end
end

# `static/reference/` and `content/Reference/` are one output directory on
# macOS and Windows; the build cannot pick a spelling for the author.
describe "Render output paths: static directory vs page directory letter case" do
  it "warns when they differ only in letter case, and not when they match" do
    build = ->(section : String) do
      with_captured_log do
        build_site(
          "title = \"T\"\nbase_url = \"http://localhost\"\n",
          content_files: {
            "#{section}/_index.md"   => "+++\ntitle = \"R\"\n+++\n",
            "#{section}/deep/api.md" => "+++\ntitle = \"A\"\n+++\n",
          },
          template_files: {"page.html" => "x", "section.html" => "x"},
          static_files: {"reference/x.txt" => "x", "reference/deep/y.txt" => "y"},
        ) { }
      end
    end
    log = build.call("Reference")
    log.scan("differ only in letter case").size.should eq(1)
    log.should contain("Output directory 'Reference/' of 'Reference/_index.md' and 'static/reference/'")
    build.call("reference").should_not contain("differ only in letter case")
  end
end
