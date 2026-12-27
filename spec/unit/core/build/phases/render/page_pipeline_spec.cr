require "../../../../../spec_helper"
require "../../../../../support/build_helper"

# Under a `…/docs` base_url, a `content/docs/` section makes a content link
# that starts with `/docs/` ambiguous: hand-prefixed (`/docs/about/` for the
# root page `/about/`) or site-relative (`/docs/only/` for the section page,
# served at `/docs/docs/only/`). It is prefixed only when the site-relative
# reading is the one that names a route.
private BASE_PATH_COLLISION_CONTENT = {
  "_index.md" => "+++\ntitle = \"Home\"\n+++\n" \
                 "[only](/docs/only/) [amb](/docs/intro/) [hand](/docs/about/) [none](/docs/missing/) " \
                 "[at-root](@/intro.md) [at-sec](@/docs/only.md)\n\n" \
                 "<a href=\"/docs/only/#x\">raw</a> <img src=\"/img/a.png\" srcset=\"/docs/file.pdf 1x, /docs/img/a.png 2x\">\n",
  "about.md"       => "+++\ntitle = \"About\"\n+++\na",
  "intro.md"       => "+++\ntitle = \"Root intro\"\n+++\nr",
  "docs/_index.md" => "+++\ntitle = \"Docs\"\n+++\n",
  "docs/intro.md"  => "+++\ntitle = \"Intro\"\n+++\ni",
  "docs/only.md"   => "+++\ntitle = \"Only\"\n+++\no",
}

private BASE_PATH_COLLISION_TEMPLATES = {"page.html" => "{{ content }}", "section.html" => "{{ content }}", "index.html" => "{{ content }}"}

describe "content links under a base path a section shares" do
  it "prefixes a link only its site-relative reading resolves, and nothing else" do
    build_site(
      %(title = "T"\nbase_url = "https://example.com/docs"\n),
      content_files: BASE_PATH_COLLISION_CONTENT,
      template_files: BASE_PATH_COLLISION_TEMPLATES,
      static_files: {"docs/file.pdf" => "pdf", "img/a.png" => "png"},
    ) do |dir|
      html = File.read(File.join(dir, "public", "index.html"))
      html.should contain(%(<a href="/docs/docs/only/">only</a>))
      html.should contain(%(<a href="/docs/docs/only/#x">raw</a>))
      html.should contain(%(srcset="/docs/docs/file.pdf 1x, /docs/img/a.png 2x"))
      html.should contain(%(src="/docs/img/a.png"))
      # Both readings resolve, only the prefixed one does, or neither: as written.
      html.should contain(%(<a href="/docs/intro/">amb</a>))
      html.should contain(%(<a href="/docs/about/">hand</a>))
      html.should contain(%(<a href="/docs/missing/">none</a>))
      # `@/` links carry the prefix exactly once.
      html.should contain(%(<a href="/docs/intro/">at-root</a>))
      html.should contain(%(<a href="/docs/docs/only/">at-sec</a>))
    end
  end

  it "counts the home and taxonomy pages as routes of the unprefixed reading" do
    build_site(
      %(title = "T"\nbase_url = "https://example.com/docs"\n\n[[taxonomies]]\nname = "tags"\n),
      content_files: {
        "about.md"       => "+++\ntitle = \"About\"\ntags = [\"x\"]\n+++\n[home](/docs/) [tags](/docs/tags/) [term](/docs/tags/x/) [only](/docs/only/)",
        "docs/_index.md" => "+++\ntitle = \"Docs\"\n+++\n",
        "docs/only.md"   => "+++\ntitle = \"Only\"\n+++\no",
        "docs/tags.md"   => "+++\ntitle = \"Tags guide\"\n+++\nt",
        "docs/tags/x.md" => "+++\ntitle = \"X guide\"\n+++\nx",
      },
      template_files: BASE_PATH_COLLISION_TEMPLATES,
    ) do |dir|
      html = File.read(File.join(dir, "public", "about", "index.html"))
      html.should contain(%(<a href="/docs/">home</a> <a href="/docs/tags/">tags</a> <a href="/docs/tags/x/">term</a> <a href="/docs/docs/only/">only</a>))
    end
  end
end

# `[content.files] allow_extensions` (every scaffold names images only) leaves
# a bundle's PDF out of the build, so a link to it is dead; say so.
describe "links to bundle files the build does not publish" do
  it "warns once per page and file, naming the file and allow_extensions" do
    log = with_captured_log do
      build_site(
        %(title = "T"\nbase_url = "http://localhost"\n\n[content.files]\nallow_extensions = ["png"]\n),
        content_files: {
          "posts/x/index.md"   => "+++\ntitle = \"X\"\n+++\n[pdf](report.pdf) [again](./report.pdf#page=2) ![c](chart.png)\n",
          "posts/x/report.pdf" => "pdf",
          "posts/x/chart.png"  => "png",
          "posts/x/unused.zip" => "zip",
          "posts/y/index.md"   => "+++\ntitle = \"Y\"\n+++\n[pdf](report.pdf)\n",
        },
        template_files: {"page.html" => "{{ content }}"},
      ) do
        File.exists?("public/posts/x/report.pdf").should be_false
        File.exists?("public/posts/x/chart.png").should be_true
      end
    end
    warnings = log.lines.select(&.includes?("does not publish"))
    warnings.size.should eq(1)
    warnings.first.should contain("posts/x/index.md links to report.pdf")
    warnings.first.should contain("[content.files] allow_extensions")
  end
end

describe "table of contents titles of headings holding a shortcode" do
  it "show the shortcode output, as the heading does" do
    # The shortcode was still its placeholder comment when the TOC was
    # built, and tag stripping dropped it: `## API {{ badge() }} docs`
    # was listed as "API  docs".
    build_site(
      %(title = "T"\nbase_url = "http://localhost"\n),
      content_files: {"p.md" => %(+++\ntitle = "P"\ntoc = true\n+++\n## API {{ badge(text="beta & co") }} docs\n\n### Plain\n)},
      template_files: {"page.html" => "<nav>{{ toc | safe }}</nav>{{ content | safe }}", "shortcodes/badge.html" => %(<span class="b">{{ text }}</span>)},
    ) do
      html = File.read("public/p/index.html")
      html.should contain(%(<a href="#api-docs">API beta &amp; co docs</a>))
      html.should contain(%(<a href="#plain">Plain</a>))
      html.should contain(%(<h2 id="api-docs">API <span class="b">beta &amp; co</span> docs</h2>))
      html.should_not contain("HWARO-SHORTCODE-PLACEHOLDER")
    end
  end
end

describe "CLI rendered bodies" do
  it "releases unused page HTML while keeping section bodies and library results" do
    build_site(
      %(title = "Test"\nbase_url = "https://example.org"),
      content_files: {"posts/_index.md" => "Section body", "posts/a.md" => "**Body**"},
      template_files: {"page.html" => "{{ canonical_tag }}{{ content | safe }}", "section.html" => "{{ content }}"},
    ) do |_, library|
      library.site.not_nil!.pages.first.content.should contain("<strong>Body</strong>")
      builder = Hwaro::Core::Build::Builder.new(release_unused_content: true)
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "cli", cache: true)
      builder.run(options).should be_true
      File.read("cli/posts/a/index.html").should eq(File.read("public/posts/a/index.html"))
      builder.site.not_nil!.sections.first.content.should contain("Section body")
      builder.site.not_nil!.pages.first.content.should be_empty
    end
  end

  it "keeps expanded bodies when search consumes them, including a warm regeneration" do
    build_site(
      %(title = "Test"\nbase_url = "https://example.org"\n[search]\nenabled = true),
      content_files: {"a.md" => "+++\ntitle = \"A\"\n+++\n{{ note() }}"},
      template_files: {"page.html" => "{{ content }}", "shortcodes/note.html" => "Expanded note"},
    ) do
      2.times do
        File.delete?("cli/search.json")
        builder = Hwaro::Core::Build::Builder.new(release_unused_content: true)
        options = Hwaro::Config::Options::BuildOptions.new(output_dir: "cli", cache: true)
        builder.run(options).should be_true
        builder.site.not_nil!.pages.first.content.should contain("Expanded note")
        File.read("cli/search.json").should contain("Expanded note")
      end
    end
  end
end
