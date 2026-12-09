require "../../../support/build_helper"

describe "glossary definitions in Markdown" do
  it "uses shared definitions and unique inline controls while preserving unmarked text and code" do
    source = <<-MD
      +++
      title = "First"
      +++

      Read the {{ glossary("permalink") }} or its {{ glossary(key="permalink", label="address") }} first.
      Slug is plain text here; {{ glossary("slug") }} is marked.

      Inline code: `{{ glossary("inline-code") }}`.

      ```md
      {{ glossary("fenced-code") }}
      ```

          {{ glossary("indented-code") }}

      Raw code: <code>{{ glossary("raw-inline") }}</code>.

      <pre><code>{{ shortcode("glossary", "raw-block") }}</code></pre>

      <!-- {{ glossary("commented") }} -->
      MD

    glossary = <<-YAML
      permalink:
        term: "Permanent & stable"
        definition: "A page URL <with> an address."
      slug: "The final part of a URL."
      YAML

    log = with_captured_log do
      build_site(
        BASIC_CONFIG + "\n[outputs]\nprint_sections = [\"docs\"]\n",
        content_files: {"docs/_index.md" => "+++\ntitle = \"Docs\"\n+++\n", "docs/first.md" => source, "docs/second.md" => %(Shared {{ glossary("permalink") }}.)},
        template_files: {"page.html" => "{{ content }}"},
        data_files: {"glossary.yml" => glossary},
      ) do |_dir, _builder|
        first = File.read("public/docs/first/index.html")
        second = File.read("public/docs/second/index.html")
        first.should contain("<p>Read the <button")
        first.should contain("Permanent &amp; stable")
        first.should contain("A page URL &lt;with&gt; an address.")
        first.should contain(">address</button>")
        first.should contain("Slug is plain text here")
        first.should contain("The final part of a URL.")
        first.should contain(%(popover="auto" tabindex="-1" autofocus))
        first.should contain(%q({{ glossary(&quot;inline-code&quot;) }}))
        first.should contain(%q({{ glossary(&quot;fenced-code&quot;) }}))
        first.should contain(%q({{ glossary(&quot;indented-code&quot;) }}))
        first.should contain(%q(<code>{{ glossary(&quot;raw-inline&quot;) }}</code>))
        first.should contain(%q({{ shortcode("glossary", "raw-block") }}))
        first.should contain(%q({{ glossary("commented") }}))

        first_ids = first.scan(/popovertarget="([^"]+)"/).map { |m| m[1] }
        first_ids.size.should eq(3)
        first_ids.uniq.size.should eq(3)
        first_ids.each { |id| first.should contain(%(id="#{id}")) }
        second.should contain("A page URL &lt;with&gt; an address.")
        second_id = second.match!(/popovertarget="([^"]+)"/)[1]
        first_ids.should_not contain(second_id)

        printed = File.read("public/docs/print.html")
        print_ids = printed.scan(/popovertarget="([^"]+)"/).map { |m| m[1] }
        print_ids.uniq.size.should eq(4)
        print_ids.each { |id| printed.should contain(%(id="#{id}")) }
      end
    end
    log.should_not contain("Unknown glossary term")
  end

  it "warns on missing and malformed definitions and leaves readable, escaped labels" do
    log = with_captured_log do
      build_site(
        BASIC_CONFIG,
        content_files: {"notes.md" => %q(See {{ glossary("missing", "<marked>") }}, {{ glossary("numeric") }}, and {{ glossary("invalid") }}.)},
        template_files: {"page.html" => "{{ content }}"},
        data_files: {"glossary.yml" => "numeric: 4\ninvalid:\n  definition: true\n"},
      ) do |_dir, _builder|
        html = File.read("public/notes/index.html")
        html.should contain(">See <span class=\"sc-glossary-label\">&lt;marked&gt;</span>")
        html.should contain(">numeric</span>, and <span class=\"sc-glossary-label\">invalid</span>.")
        html.should_not contain("popovertarget")
      end
    end
    log.should contain(%(notes.md: Unknown glossary term "missing".))
    log.should contain(%(notes.md: Glossary term "numeric" needs a non-empty text definition))
    log.should contain(%(notes.md: Glossary term "invalid" needs a non-empty text definition))
  end

  it "keeps a summary reusable without repeating the body popover controls" do
    build_site(
      BASIC_CONFIG + "\n[content]\nsummary_length = 100\n",
      content_files: {
        "notes.md" => "Summary: {{ glossary(\"slug\") }}.\n\n<!-- more -->\n\nBody.",
        "auto.md"  => "Excerpt: {{ glossary(\"slug\") }}.",
      },
      template_files: {"page.html" => "<header>{{ page.summary }}</header><main>{{ content }}</main>"},
      data_files: {"glossary.yml" => "slug: A page URL segment.\n"},
    ) do |_dir, _builder|
      html = File.read("public/notes/index.html")
      summary = html.match!(/<header>(.*?)<\/header>/m)[1]
      summary.should contain(%(Summary: <span class="sc-glossary-label">slug</span>.))
      summary.should_not contain("popovertarget")
      html.scan("popovertarget").size.should eq(1)
      auto = File.read("public/auto/index.html").match!(/<header>(.*?)<\/header>/m)[1]
      auto.should contain("Excerpt: slug.")
      auto.should_not contain("A page URL segment.")
    end
  end

  it "uses the label within links and the table of contents" do
    source = <<-MD
      +++
      toc = true
      +++

      ## About {{ glossary("slug") }}

      See [the {{ glossary("slug") }} page](https://example.org/) for details.
      MD
    build_site(
      BASIC_CONFIG,
      content_files: {"notes.md" => source},
      template_files: {"page.html" => "<header>{{ toc }}</header>{{ content }}"},
      data_files: {"glossary.yml" => "slug: A page URL segment.\n"},
    ) do |_dir, _builder|
      html = File.read("public/notes/index.html")
      html.should contain(%(<a href="https://example.org/">the slug page</a>))
      html.scan("popovertarget").size.should eq(1)
      toc = html.match!(/<header>(.*?)<\/header>/m)[1]
      toc.should contain(">About slug</a>")
      toc.should_not contain("A page URL segment.")
    end
  end

  [false, true].each do |heading_hook|
    it "uses glossary labels in heading IDs (heading hook: #{heading_hook})" do
      source = <<-MD
        +++
        toc = true
        +++

        ## {{ glossary("slug") }}

        ## About {{ glossary("slug") }}

        ## About {{ glossary("permalink", "Permanent link") }}

        ## About {{ glossary("slug") }}

        ## {{ glossary("slug") }} {#custom-id}
        MD
      templates = {"page.html" => "<header>{{ toc }}</header>{{ content }}"}
      if heading_hook
        templates["hooks/render-heading.html"] = %(<h{{ level }} id="{{ id }}">{{ text }}</h{{ level }}>)
      end
      build_site(
        BASIC_CONFIG + "\n[markdown]\nheading_ids = true\ninsert_anchor_links = \"right\"\n",
        content_files: {"notes.md" => source},
        template_files: templates,
        data_files: {"glossary.yml" => "slug: A page URL segment.\npermalink: A stable URL.\n"},
      ) do |_dir, _builder|
        html = File.read("public/notes/index.html")
        ids = %w[slug about-slug about-permanent-link about-slug-1 custom-id]
        html.scan(/<h2 id="([^"]+)">/).map(&.[1]).should eq(ids)
        html.match!(/<header>(.*?)<\/header>/m)[1].scan(/href="#([^"]+)"/).map(&.[1]).should eq(ids)
        html.scan(/class="anchor" href="#([^"]+)"/).map(&.[1]).should eq(ids)
      end
    end
  end

  it "keeps a call inside an attribute or a broken code example from emitting popover markup" do
    source = <<-MD
      <img alt="{{ glossary("quoted") }}" src="photo.jpg">
      <div title='{{ glossary("slug") }}'>Text</div>

      <code>{{ glossary("permalink" }}</code> means {{ glossary("permalink") }}.
      MD
    glossary = <<-YAML
      slug: A page URL segment.
      permalink:
        term: Permalink
        definition: The permanent URL for a page.
      quoted:
        term: say "A & B"
        definition: A quoted term.
      YAML
    build_site(
      BASIC_CONFIG,
      content_files: {"notes.md" => source},
      template_files: {"page.html" => "{{ content }}"},
      data_files: {"glossary.yml" => glossary},
    ) do |_dir, _builder|
      html = File.read("public/notes/index.html")
      html.should contain(%(alt="say &quot;A &amp; B&quot;"))
      html.should contain(%(title='slug'))
      html.should contain("<code>{{ glossary(&quot;permalink&quot; }}</code>")
      html.should contain("The permanent URL for a page.")
      html.should_not contain(%(alt="say &quot;A &amp; B&quot;"><))
      html.scan("popovertarget").size.should eq(1)
      html.scan(/<button/).size.should eq(1)
    end
  end

  it "ignores tag-like text when choosing whether to show a popover" do
    source = <<-MD
      <!-- An example of an opening <a> tag. -->

      After a comment: {{ glossary("slug") }}.

      <span title="An opening <button> tag">Markup</span> {{ glossary("slug") }}.

      <textarea>An opening <button> tag</textarea> {{ glossary("slug") }}.

      <a href="/example/" title="Closing </a> tag">Inside a link: {{ glossary("slug") }}</a>.

      <svg><a/><rect width="20" height="20"/></svg>

      After the link: {{ glossary("slug") }}.
      MD
    build_site(
      BASIC_CONFIG,
      content_files: {"notes.md" => source},
      template_files: {"page.html" => "{{ content }}"},
      data_files: {"glossary.yml" => "slug: A page URL segment.\n"},
    ) do |_dir, _builder|
      html = File.read("public/notes/index.html")
      html.scan("popovertarget").size.should eq(4)
      html.should contain(%(<a href="/example/" title="Closing </a> tag">Inside a link: slug</a>))
    end
  end

  it "keeps glossary label delimiters as text when called from a layout" do
    build_site(
      BASIC_CONFIG,
      content_files: {"notes.md" => "Page body."},
      template_files: {"page.html" => %q(<header>{{ glossary("term") }}</header>{{ content }})},
      data_files: {"glossary.yml" => %q(term: {term: "{{ example }}", definition: A template variable})},
    ) do |_dir, _builder|
      html = File.read("public/notes/index.html")
      html.should contain("&#123;&#123; example &#125;&#125;")
      html.should_not contain("popovertarget")
    end
  end

  it "refreshes cached definitions after a data edit" do
    build_site(
      BASIC_CONFIG,
      content_files: {"notes.md" => %q(Read {{ glossary("slug") }} here.)},
      template_files: {"page.html" => "{{ content }}"},
      data_files: {"glossary.yml" => "slug: First definition\n"},
      cache: true,
    ) do |_dir, builder|
      target = "public/notes/index.html"
      File.read(target).should contain("First definition")
      File.write("data/glossary.yml", "slug: New definition\n")
      builder.run(Hwaro::Config::Options::BuildOptions.new(cache: true, highlight: false)).should be_true
      html = File.read(target)
      html.should contain("New definition")
      html.should_not contain("First definition")
    end
  end
end
