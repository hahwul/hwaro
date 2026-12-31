require "../../../../spec_helper"
require "../../../../support/build_helper"

# A `<!-- more -->` summary is rendered from the text BEFORE the marker, in
# isolation. Definitions that normally sit at the end of a post (link
# references, footnotes) are after the marker, so they used to be lost: the
# summary showed literal `[^1]` and `[text][ref]` in every listing and feed.
private def summary_of(body : String, config : String = BASIC_CONFIG) : String
  summary = ""
  build_site(
    config,
    content_files: {"post.md" => "+++\ntitle = \"P\"\n+++\n#{body}"},
    template_files: {"page.html" => "SUM=[{{ page.summary }}]END{{ content }}", "section.html" => "{{ content }}"},
  ) do |dir|
    html = File.read(File.join(dir, "public", "post", "index.html"))
    summary = html[/SUM=\[(.*?)\]END/m, 1]
  end
  summary
end

describe "marker summary context" do
  it "resolves reference-style links defined after the marker" do
    summary = summary_of("See [the docs][d] here.\n\n<!-- more -->\n\nRest.\n\n[d]: https://example.com/docs \"Docs\"\n")
    summary.should contain(%(<a href="https://example.com/docs" title="Docs">the docs</a>))
    summary.should_not contain("[the docs][d]")
    summary.should_not contain("Rest")
  end

  it "does not pick definitions out of a fenced block after the marker" do
    summary = summary_of("See [the docs][d] here.\n\n<!-- more -->\n\n```\n[d]: https://evil.example\n```\n")
    summary.should_not contain("evil.example")
  end

  it "drops a footnote reference whose definition is after the marker" do
    summary = summary_of("Intro with footnote[^1] and `[^2]` code.\n\n<!-- more -->\n\nRest\n\n[^1]: Note text\n")
    summary.should_not contain("[^1]")
    summary.should_not contain("Note text")
    summary.should contain("Intro with footnote and")
    summary.should contain("<code>[^2]</code>")
  end

  it "keeps a footnote whose definition is inside the summary" do
    summary = summary_of("Intro[^1].\n\n[^1]: Inline note\n\n<!-- more -->\n\nRest")
    summary.should contain("footnote-ref")
  end
end

describe "marker summary and render hooks" do
  it "renders links through the body's render-link hook" do
    build_site(
      BASIC_CONFIG,
      content_files: {"post.md" => "+++\ntitle = \"P\"\n+++\nSee [x](https://example.com).\n\n<!-- more -->\n\nRest.\n"},
      template_files: {"page.html" => "SUM=[{{ page.summary }}]END", "section.html" => "{{ content }}",
                       "hooks/render-link.html" => %(<a class="hooked" href="{{ destination }}">{{ text }}</a>)},
    ) do |dir|
      summary = File.read(File.join(dir, "public", "post", "index.html"))[/SUM=\[(.*?)\]END/m, 1]
      summary.should contain(%(<a class="hooked" href="https://example.com">x</a>))
    end
  end
end

describe "marker summary inside a block shortcode" do
  it "closes the block where the summary ends" do
    summary = ""
    log = with_captured_log do
      build_site(
        BASIC_CONFIG,
        content_files: {"post.md" => "+++\ntitle = \"P\"\n+++\nIntro.\n\n{% note() %}\nInside.\n\n{% note() %}\nDeep.\n{% end %}\n\n<!-- more -->\n\nStill inside.\n{% end %}\n\nAfter.\n"},
        template_files: {"page.html" => "SUM=[{{ page.summary }}]END", "section.html" => "{{ content }}",
                         "shortcodes/note.html" => "<div class=\"note\">{{ body | markdownify }}</div>"},
      ) do |dir|
        summary = File.read(File.join(dir, "public", "post", "index.html"))[/SUM=\[(.*?)\]END/m, 1]
      end
    end
    summary.should contain(%(<div class="note"><p>Inside.</p>))
    summary.should contain(%(<div class="note"><p>Deep.</p>))
    summary.should_not contain("{%")
    summary.should_not contain("Still inside")
    log.should_not contain("never closed")
  end

  it "leaves an opener the body never closes literal, as the body does" do
    summary = summary_of("{% note() %}\nInside.\n\n<!-- more -->\n\nRest.\n")
    summary.should contain("{% note() %}")
  end
end

# The summary passes render the page's Markdown before the body render does;
# each diagnostic used to print once per pass.
describe "summary pass diagnostics" do
  it "prints each of a page's warnings once" do
    body = "See [a](@/missing.md).\n\n## A {#dup}\n\n## B {#dup}\n\n{{ bad() }}\n\n<!-- more -->\n\nRest.\n"
    {body, body.sub("<!-- more -->", "")}.each do |text|
      log = with_captured_log do
        build_site(
          BASIC_CONFIG,
          content_files: {"post.md" => "+++\ntitle = \"P\"\n+++\n#{text}"},
          template_files: {"page.html" => "{{ page.summary }}{{ content }}", "section.html" => "{{ content }}",
                           "shortcodes/bad.html" => "{% if x %}oops"},
        ) { }
      end
      log.scan("could not be resolved").size.should eq(1)
      log.scan("Duplicate explicit heading id").size.should eq(1)
      log.scan("Template error in shortcode").size.should eq(1)
    end
  end
end

# Listings print a summary at THEIR URL: a bundle's relative `photo.png`
# resolved against the listing and 404'd.
describe "marker summary relative links" do
  it "roots document-relative links at the page URL, subpath included" do
    build_site(
      "title = \"T\"\nbase_url = \"http://x.test/sub\"\n",
      content_files: {"blog/_index.md"    => "+++\ntitle = \"B\"\n+++\n",
                      "blog/bun/index.md" => "+++\ntitle = \"P\"\n+++\nSee ![p](pic.png) [n](./notes/) [a](#top).\n\n<!-- more -->\n\nRest.\n"},
      template_files: {"page.html" => "{{ content }}", "section.html" => "{% for p in section.pages %}L[{{ p.summary }}]{% endfor %}"},
    ) do |dir|
      html = File.read(File.join(dir, "public", "blog", "index.html"))
      html.should contain(%(src="/sub/blog/bun/pic.png"))
      html.should contain(%(href="/sub/blog/bun/notes/"))
      html.should contain(%(href="#top"))
    end
  end

  # `[see below](#more)` aimed at a heading past the marker stayed `#more`,
  # which on a listing names nothing (or another post's heading).
  it "points a fragment the summary does not carry at the page" do
    build_site(
      "title = \"T\"\nbase_url = \"http://x.test/sub\"\n",
      content_files: {"blog/_index.md" => "+++\ntitle = \"B\"\n+++\n",
                      "blog/it's.md"   => "+++\ntitle = \"P\"\n+++\nSee [below](#more), [top](#top) and a note[^1].\n\n[^1]: Inline note\n\n<!-- more -->\n\n## More\n\nRest.\n"},
      template_files: {"page.html" => "{{ content }}", "section.html" => "{% for p in section.pages %}L[{{ p.summary }}]{% endfor %}"},
    ) do |dir|
      html = File.read(File.join(dir, "public", "blog", "index.html"))
      html.should contain(%(href="/sub/blog/it&#39;s/#more"))
      html.should contain(%(href="#top"))
      html.should contain(%(href="#fn-1"))
      html.should contain(%(href="#fnref-1"))
    end
  end

  # Only navigation links name the page: an inline SVG sprite's
  # `<use href="#icon">` points at a symbol the layout defines everywhere.
  it "keeps the fragment of a non-hyperlink attribute" do
    build_site(
      "title = \"T\"\nbase_url = \"http://x.test/sub\"\n",
      content_files: {"blog/_index.md" => "+++\ntitle = \"B\"\n+++\n",
                      "blog/post.md"   => "+++\ntitle = \"P\"\n+++\n<p><svg><use href=\"#icon-x\"></use><use xlink:href=\"#icon-y\"></use></svg><img src=\"#img\"> <AREA HREF=\"#map\"> <a class=\"x\" href=\"#more\">more</a></p>\n\n<!-- more -->\n\n## More\n\nRest.\n"},
      template_files: {"page.html" => "{{ content }}", "section.html" => "{% for p in section.pages %}L[{{ p.summary }}]{% endfor %}"},
    ) do |dir|
      html = File.read(File.join(dir, "public", "blog", "index.html"))
      html.should contain(%(<svg><use href="#icon-x"></use><use xlink:href="#icon-y"></use></svg><img src="#img">))
      html.should contain(%(<AREA HREF="/sub/blog/post/#map">))
      html.should contain(%(<a class="x" href="/sub/blog/post/#more">))
    end
  end
end

describe "marker summary inside a raw HTML block" do
  it "closes the elements the marker leaves open" do
    summary = summary_of("<details>\n<summary>Click</summary>\n\n<div class=\"x\">\n\nHidden <span>a<br>b.\n\n<!-- more -->\n\nMore.</span>\n\n</div>\n</details>\n")
    summary.should contain("Hidden")
    summary.should end_with("b.</p>\n</div>\n</details>\n")
  end

  it "leaves a balanced summary untouched" do
    summary_of("<details>\n<summary>S</summary>\n\nIn.\n\n</details>\n\n<!-- x <div> -->\n\nText.\n\n<!-- more -->\n\nRest.\n")
      .should end_with("<p>Text.</p>\n")
  end
end

private def summary_png(w : Int32, h : Int32) : String
  Dir.mktmpdir do |dir|
    path = File.join(dir, "x.png")
    px = Bytes.new(w * h * 3, 90_u8)
    LibStb.stbi_write_png(path, w, h, 3, px.to_unsafe.as(Void*), w * 3)
    File.read(path)
  end
end

# Summaries render in ParseContent, before the BeforeRender `image:resize`
# hook fills the resize map: `resize_image()` in a summary shortcode returned
# the original URL and summary `<img>` never got the body's srcset.
describe "marker summary and image processing" do
  it "uses the resized variants the body gets, in listings and author lists" do
    config = BASIC_CONFIG + "\n[image_processing]\nenabled = true\nwidths = [100]\n"
    body = "+++\ntitle = \"P\"\nauthors = [\"ann\"]\n+++\nIntro {{ rz() }} [x](@/missing.md)\n\n![logo](/logo.png)\n\n<!-- more -->\n\nRest.\n"
    log = with_captured_log do
      build_site(
        config,
        content_files: {"blog/_index.md" => "+++\ntitle = \"B\"\n+++\n", "blog/post.md" => body},
        template_files: {"page.html"          => "{{ content }}",
                         "section.html"       => "{% for p in section.pages %}L[{{ p.summary }}]{% endfor %}A[{{ site.authors.ann.pages[0].summary }}]",
                         "shortcodes/rz.html" => %(<img src="{{ resize_image(path='/logo.png', width=100).url }}" alt="rz">)},
        static_files: {"logo.png" => summary_png(400, 200)},
      ) do |dir|
        html = File.read(File.join(dir, "public", "blog", "index.html"))
        listing = html[/L\[(.*?)\]A\[/m, 1]
        authors = html[/A\[(.*)\]/m, 1]
        {listing, authors}.each do |summary|
          summary.should contain(%(/logo_100w.png" alt="rz"))
          summary.should contain(%(srcset="/logo_100w.png 100w"))
        end
      end
    end
    log.scan("could not be resolved").size.should eq(1)
  end
end

class Hwaro::Core::Build::Builder
  def test_render_page_summaries(pages : Array(Models::Page), site : Models::Site)
    render_page_summaries(pages, site, {} of String => String, false)
  end

  def test_summary_cache_size
    @page_crinja_value_cache.size
  end
end

describe "summary shortcode snapshots" do
  it "does not materialize all page values for a body that cannot supply an excerpt" do
    {true, false}.each do |disabled|
      config = Hwaro::Models::Config.new
      config.summary.length = 0 if disabled
      site = Hwaro::Models::Site.new(config)
      page = Hwaro::Models::Page.new("post.md")
      page.raw_content = "{{ note() }}"
      page.description = "Description" unless disabled
      site.pages = [page, Hwaro::Models::Page.new("other.md")]
      builder = Hwaro::Core::Build::Builder.new
      builder.test_render_page_summaries([page], site)
      builder.test_summary_cache_size.should eq(0)
    end
  end

  it "keeps marker shortcodes even with a description and automatic excerpts disabled" do
    build_site(
      "title = \"Test\"\n[content]\nsummary_length = 0",
      content_files: {
        "a.md" => "+++\ndescription = \"Fallback\"\n+++\n{{ note() }}\n\n<!-- more -->\nBody",
        "b.md" => "+++\ntitle = \"Other\"\n+++\n",
      },
      template_files: {
        "page.html"            => "{{ page.summary }}",
        "shortcodes/note.html" => %({{ get_page(path="b.md").title }}),
      },
    ) do
      File.read("public/a/index.html").should contain("Other")
    end
  end
end

describe "marker summary on a page object that had an excerpt" do
  # serve re-parses a page into the same object: adding `<!-- more -->`
  # left the old auto excerpt's summary_truncated = true behind.
  it "clears the automatic excerpt state" do
    site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
    page = Hwaro::Models::Page.new("posts/p.md")
    page.url = "/posts/p/"
    page.raw_content = "Intro.\n\n<!-- more -->\n\nRest."
    page.summary = "Intro."
    page.auto_summary = "Intro. Rest…"
    page.summary_truncated = true
    Hwaro::Core::Build::Builder.new.test_render_page_summaries([page], site)
    page.summary_html.to_s.should contain("Intro.")
    page.auto_summary.should be_nil
    page.summary_truncated.should be_false
  end
end

# A summary shortcode reads the site's pages like the body's does. The full
# build renders summaries before Transform publishes `site.pages`, so
# `get_page` found nothing there and listings printed an empty `<b></b>`
# (serve, rendering summaries post-Transform, printed the title).
describe "summary shortcodes reading the page set" do
  it "resolves get_page in marker and automatic summaries" do
    build_site(
      BASIC_CONFIG,
      content_files: {
        "_index.md" => "+++\ntitle = \"Home\"\n+++\n",
        "a.md"      => "+++\ntitle = \"A\"\n+++\nA mentions {{ btitle() }} here.\n",
        "c.md"      => "+++\ntitle = \"C\"\n+++\nC {{ btitle() }} first\n<!-- more -->\nrest\n",
        "b.md"      => "+++\ntitle = \"Bee\"\n+++\nB body\n",
      },
      template_files: {
        "page.html"              => "{{ content }}",
        "section.html"           => "{% for p in section.pages %}[{{ p.title }}::{{ p.summary | safe }}]{% endfor %}",
        "shortcodes/btitle.html" => %(<b>{{ get_page(path="b.md").title }}</b>),
      },
    ) do |dir|
      html = File.read(File.join(dir, "public", "index.html"))
      html.should contain("[A::<p>A mentions Bee here.</p>")
      html.should contain("[C::<p>C <b>Bee</b> first</p>")
    end
  end
end

# The summary pass builds shortcode contexts — page values for every page
# and each page's neighbours — before og:auto_image sets `page.image`. Render
# reused those cached values, so listings printed no image for pages whose
# summary that pass did not recompute (a description, no marker) and for
# the neighbours of a page with a summary shortcode.
describe "summary shortcodes and later page fields" do
  it "lists og:auto_image images of every page" do
    config = BASIC_CONFIG + %(\n[og.auto_image]\nenabled = true\nformat = "svg"\n)
    content = {
      "posts/_index.md" => "+++\ntitle = \"Posts\"\n+++\n",
      "posts/a.md"      => "+++\ntitle = \"A\"\n+++\nHello {{ hi() }}.\n\n<!-- more -->\n\nRest.\n",
    }
    %w[b c d].each { |n| content["posts/#{n}.md"] = "+++\ntitle = \"#{n.upcase}\"\ndescription = \"#{n} desc\"\n+++\nBody.\n" }
    build_site(config, content_files: content, template_files: {
      "page.html"          => "{{ content }}",
      "section.html"       => "{% for p in section.pages %}[{{ p.title }}={{ p.image }}]{% endfor %}",
      "shortcodes/hi.html" => "HI",
    }) do |dir|
      html = File.read(File.join(dir, "public", "posts", "index.html"))
      %w[a b c d].each { |n| html.should contain("[#{n.upcase}=/og-images/posts-#{n}.svg]") }
    end
  end
end

# C's summary prints A's summary through a shortcode. While the summary pass
# runs, A's page value held its raw `<!-- more -->` chunk, so C published
# A's unrendered `{{ t(...) }}` source.
describe "summary shortcodes reading another page's summary" do
  it "prints the other page's rendered summary" do
    build_site(
      BASIC_CONFIG,
      content_files: {
        "_index.md" => "+++\ntitle = \"Home\"\n+++\n",
        "a.md"      => "+++\ntitle = \"A\"\n+++\nSee {{ t(path=\"b.md\") }} now.\n\n<!-- more -->\n\nRest.\n",
        "b.md"      => "+++\ntitle = \"Bee\"\n+++\nB body\n",
        "c.md"      => "+++\ntitle = \"C\"\n+++\nReads {{ s(path=\"a.md\") }} end.\n\n<!-- more -->\n\nRest.\n",
      },
      template_files: {
        "page.html"         => "{{ content }}",
        "section.html"      => "{% for p in section.pages %}[{{ p.title }}::{{ p.summary | safe }}]{% endfor %}",
        "shortcodes/t.html" => "{% set q = get_page(path=path) %}({{ q.title }})",
        "shortcodes/s.html" => "{% set q = get_page(path=path) %}<<{{ q.summary }}>>",
      },
    ) do |dir|
      html = File.read(File.join(dir, "public", "index.html"))
      html.should_not contain("{{")
      html.should contain("[C::<p>Reads <<<p>See (Bee) now.</p>\n>> end.</p>")
    end
  end
end

# The summary gets the body's subpath prefixing, including for a link that
# only resolves site-relative under a base path a section shares.
describe "marker summary under a base path a section shares" do
  it "prefixes a link only its site-relative reading resolves" do
    build_site(
      %(title = "T"\nbase_url = "https://example.com/docs"\n),
      content_files: {
        "post.md"        => "+++\ntitle = \"P\"\n+++\nSee [only](/docs/only/).\n\n<!-- more -->\n\nRest.\n",
        "docs/_index.md" => "+++\ntitle = \"Docs\"\n+++\n",
        "docs/only.md"   => "+++\ntitle = \"Only\"\n+++\no",
      },
      template_files: {"page.html" => "SUM=[{{ page.summary }}]END", "section.html" => "{{ content }}"},
    ) do |dir|
      summary = File.read(File.join(dir, "public", "post", "index.html"))[/SUM=\[(.*?)\]END/m, 1]
      summary.should contain(%(<a href="/docs/docs/only/">only</a>))
    end
  end
end
