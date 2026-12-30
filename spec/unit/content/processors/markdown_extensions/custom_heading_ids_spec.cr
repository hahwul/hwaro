require "../../../../spec_helper"

private def render_md(content : String, attributes : Bool = false) : String
  md_config = Hwaro::Models::MarkdownConfig.new
  md_config.attributes = attributes
  html, _ = Hwaro::Processor::Markdown.render(content, safe: false, markdown_config: md_config)
  html
end

describe Hwaro::Content::Processors::MarkdownExtensions do
  describe "custom heading ids" do
    it "keeps an escaped {#id} as literal heading text" do
      html = render_md("## Escaped \\{#esc}\n")
      html.should contain("Escaped {#esc}</h2>")
      html.should_not contain(%(id="esc"))
      html.should_not contain("\\")
    end

    it "still applies the id after an escaped backslash" do
      html = render_md("## Path \\\\{#p}\n")
      html.should contain(%(id="p"))
      html.should contain("Path \\</h2>")
    end

    it "keeps an escaped attribute block literal" do
      html = render_md("## Escaped \\{#esc .c}\n", attributes: true)
      html.should contain("Escaped {#esc .c}</h2>")
      html.should_not contain(%(class="c"))
    end

    it "handles a long heading full of escapes without exhausting the regex stack" do
      html = render_md("## #{"a\\b" * 100_000} {#long}\n", attributes: true)
      html.should contain(%(id="long"))
    end

    it "applies an id after other escapes in the heading text" do
      render_md("## A \\* b {#ab}\n").should contain(%(<h2 id="ab">A * b</h2>))
    end
  end
end

describe "Heading and image attributes" do
  it "recognizes a suffix before closing hashes and on an otherwise empty heading" do
    render_md("## 한글 {#k} ###\n\n## {#empty}").should eq %(<h2 id="k">한글</h2>\n<h2 id="empty"></h2>\n)
    render_md("> ## Quoted {.part #k}\t###\n", true).should contain(%(<h2 id="k" class="part">Quoted</h2>))
  end

  it "keeps a custom ID in list headings and avoids list-like prose" do
    render_md("- ## Intro {#intro}\n\n1. ### Part {#item}").should contain(%(<h3 id="item">Part</h3>))
    render_md("> - ## Intro {#start} ##").should contain(%(<h2 id="start">Intro</h2>))
    render_md("Text\n2. ## Intro {#intro}").should contain("2. ## Intro {#intro}")
  end

  it "keeps literal examples in HTML blocks out of the attribute pass" do
    text = "<div>\n## Example {#demo}\n## Another {.red}\n</div>\n"
    render_md(text, true).should eq(text)
  end

  it "keeps the ID and class of an image separate from the heading's" do
    html = render_md("## ![Icon](i){#pic .icon} Title {#topic .main}", true)
    html.should eq %(<h2 id="topic" class="main"><img src="i" alt="Icon" id="pic" class="icon" /> Title</h2>\n)
    html = render_md("## ![Icon](i){#pic .icon} Title {#topic}", true)
    html.should contain(%(<h2 id="topic"><img src="i" alt="Icon" id="pic" class="icon" /> Title</h2>))
  end

  it "distinguishes an attached image block from a spaced heading block" do
    render_md("## Intro ![A](a){.icon}", true).should contain(%(<h2 id="intro">Intro <img src="a" alt="A" class="icon" /></h2>))
    render_md("## Intro ![A](a) {.main}", true).should contain(%(<h2 class="main" id="intro">Intro <img src="a" alt="A" /></h2>))
  end

  it "leaves an escaped image opener alone" do
    render_md("## \\![A](a){.icon} Intro", true).should contain(%(!<a href="a">A</a>{.icon} Intro</h2>))
  end

  it "does not take id= in alt text for an existing ID" do
    render_md("![id=x](a){#pic}", true).should contain(%(alt="id=x" id="pic"))
  end

  it "keeps inline extension syntax literal inside heading attributes" do
    config = Hwaro::Models::MarkdownConfig.new
    config.attributes = config.math = config.footnotes = true
    md = %(## ~~Topic~~ {.part title="~~old~~ $x$ [^n]"}\n\nReal [^n]\n\n[^n]: Note)
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should contain(%(title="~~old~~ $x$ [^n]" id="topic"><del>Topic</del></h2>))
    html.scan("footnote-backref").size.should eq(1)
  end
end

describe "Literal examples near heading attributes" do
  it "keeps image syntax in an inline comment untouched" do
    comment = "<!-- ![hidden](x){.icon} -->"
    html = render_md("## Start #{comment} End {#real}", true)
    html.should eq %(<h2 id="real">Start #{comment} End</h2>\n)
  end

  it "does not generate attribute markers inside math" do
    config = Hwaro::Models::MarkdownConfig.new
    config.attributes = config.math = true
    md = "$$\n## Example {#sample}\n$$\n\n$![x](a){.demo}$\n\n## Real {#real}"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should contain("## Example {#sample}")
    html.should contain("![x](a){.demo}")
    html.should contain(%(<h2 id="real">Real</h2>))
    html.should_not contain("HATTR:")
  end

  it "applies attributes to a real image after math on the same line" do
    config = Hwaro::Models::MarkdownConfig.new
    config.attributes = config.math = true
    md = "$x$ and ![A](a){.icon}"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should contain(%(<img src="a" alt="A" class="icon" />))
    html.should_not contain("{.icon}")
  end

  it "keeps image attributes literal inside alt text but applies them inside links" do
    html = render_md("![outer ![inner](i){.a}](o){.b} [![A](a){.c}](u)", true)
    html.should contain(%(<img src="o" alt="outer inner{.a}" class="b" />))
    html.should contain(%(<a href="u"><img src="a" alt="A" class="c" /></a>))
    html.should_not contain("HATTR:")
  end

  it "preserves image syntax in reference image labels and reference titles" do
    html = render_md(%(![outer ![inner](i){.a}][ref]\n\n[ref]: /out "X ![i](it){.x}"), true)
    html.should contain(%(alt="outer inner{.a}" title="X ![i](it){.x}"))
    html.should_not contain("HATTR:")
  end

  it "keeps image attribute examples in HTML code spans literal" do
    html = render_md("See <code>![example](x){.c}</code> and ![A](a){.icon}", true)
    html.should contain(%(<code><img src="x" alt="example" />{.c}</code>))
    html.should contain(%(<img src="a" alt="A" class="icon" />))
  end

  it "does not move image markers into footnote payloads" do
    html = render_md("Real [^n]\n\n[^n]: Some ![A](a){.icon}\n    and ![B](b){.icon}", true)
    html.should_not contain("HATTR:")
    html.scan("{.icon}").size.should eq(2)
  end

  it "resolves a nested heading after CRLF even in the standalone extension pass" do
    config = Hwaro::Models::MarkdownConfig.new
    source = "intro\r\n\r\n> ## Title {#custom}\r\n"
    result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(source, config)
    result.should contain("> ## Title <!--HID:custom-->")
  end
end
