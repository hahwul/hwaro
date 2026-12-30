require "../../../../spec_helper"

private def render_wrapped_links(md : String, safe = false) : String
  config = Hwaro::Models::MarkdownConfig.new
  config.attributes = config.ins = config.mark = config.sub = config.sup = config.math = true
  config.safe = safe
  Hwaro::Processor::Markdown.render(md, safe: safe, markdown_config: config)[0]
end

describe "Wrapped Markdown links and extensions" do
  it "prevents formatting from crossing either edge of a multiline label" do
    {"~~", "==", "++", "^", "~"}.each do |mark|
      {false, true}.each do |safe|
        render_wrapped_links("[a\n#{mark}x](u) end#{mark}", safe).should eq(
          %(<p><a href="u">a\n#{mark}x</a> end#{mark}</p>\n))
        render_wrapped_links("#{mark}a [x#{mark}\ny](u)", safe).should eq(
          %(<p>#{mark}a <a href="u">x#{mark}\ny</a></p>\n))
      end
    end
  end

  it "keeps link boundaries when the destination, title or reference wraps" do
    {"(\nu)", "(u\n'T')", "[name]\n\n[name]: /u", "[the\nname]\n\n[the name]: /u"}.each do |tail|
      html = render_wrapped_links("~~start [end~~]#{tail}")
      html.should contain("~~start <a href=")
      html.should contain(">end~~</a>")
    end
  end

  it "formats complete pairs separately in the label and the adjacent text" do
    html = render_wrapped_links("> ~~one~~ [==two==\n> ++three++](u) ~~four~~")
    html.should contain(%(<del>one</del> <a href="u"><mark>two</mark>\n<ins>three</ins></a> <del>four</del>))
  end

  it "protects tabs and literal backslashes in angle destinations" do
    {"\t" => "%09", "\\" => "%5C"}.each do |space, encoded|
      render_wrapped_links("[~~go~~](<a#{space}b~~c~~>)").should eq(
        %(<p><a href="a#{encoded}b~~c~~"><del>go</del></a></p>\n))
    end
  end

  it "attaches an attribute block to the image after a wrapped label or destination" do
    {"![a\nb](u)", "![`a\nb`](u)", "![a](\nu)", "![a](u \"a\nb\")", "> ![a\n> b](u)"}.each do |image|
      html = render_wrapped_links("#{image}{.pic width=80}")
      html.should contain(%(class="pic" width="80" />))
      html.should_not contain("HATTR:")
      safe = render_wrapped_links("#{image}{.pic width=80}", true)
      safe.should contain(%(<img src="u"))
      safe.should_not contain("pic")
    end
  end

  it "leaves invalid blocks and image examples alone" do
    render_wrapped_links("![a\nb](u){not valid}").should contain("{not valid}")
    render_wrapped_links("`![a\nb](u){.pic}`").should contain("<code>![a b](u){.pic}</code>")
    render_wrapped_links("See <code>![a\nb](u){.pic}</code>").should contain("/>{.pic}</code>")
    render_wrapped_links("$$\n![a\nb](u){.pic}\n$$").should contain("![a\nb](u){.pic}")
  end

  it "protects link data and Markdown code inside a wrapped HTML code example" do
    render_wrapped_links("See <code>[a\nb](u \"~~x~~\")</code>").should contain(%(title="~~x~~"))
    render_wrapped_links("See <code>[a\n[^n]](u)</code>\n\n[^n]: note").should contain("[^n]</a>")
    render_wrapped_links("See <code>`a\n![img](u){.pic}`</code>").should contain("<code>a ![img](u){.pic}</code>")
  end

  it "does not split a closing label into a term for the next line" do
    {"b", ": b"}.each do |text|
      render_wrapped_links("[a\n#{text}](u)\n: def").should eq(%(<p><a href="u">a\n#{text}</a>\n: def</p>\n))
    end
    html = render_wrapped_links("![![a\n: b](y){.inner}](x){.outer}")
    html.should contain(%(alt="a\n: b{.inner}" class="outer"))
  end

  it "continues the current definition through a colon inside a link" do
    html = render_wrapped_links("Term\n: [first\n    : second](u)\n: third")
    html.should contain(%(<dd><a href="u">first : second</a></dd>\n<dd>third</dd>))
  end

  it "distinguishes wrapped reference definitions from actual definitions" do
    render_wrapped_links("[ref]: /url \"title\n: part\"\n\n[ref]").should contain(%(<a href="/url" title="title\n: part">ref</a>))
    render_wrapped_links("[a\n: b]: /u\n\n[go][a : b]").should contain(%(<a href="/u">go</a>))
    {"  ", "Term\n: def\n\n"}.each do |prefix|
      render_wrapped_links("#{prefix}[ref]: /url\n: part\n\n[ref]").should contain(%(<a href="/url">ref</a>))
    end
    render_wrapped_links("intro\0\n\nTerm `a`\n: def").should contain("<dd>def</dd>")
  end

  it "keeps colon lines in wrapped links and code out of definition lists" do
    render_wrapped_links("[`a\n: b`](u)").should eq(%(<p><a href="u"><code>a : b</code></a></p>\n))
    render_wrapped_links("[a\n: b](u)").should eq(%(<p><a href="u">a\n: b</a></p>\n))
    render_wrapped_links("[x](u \"foo\n: bar\")").should contain(%(title="foo\n: bar"))
    render_wrapped_links("`a\n: b`\n\nTerm\n: def").should contain("<dt>Term</dt>")
  end
end

describe "Images in code examples and footnotes" do
  it "keeps literal attributes inside inline HTML code even with angles and nested tags" do
    {"<code>", "<CODE>", %(<CoDe title="a > b">)}.each do |opener|
      {"![a\nb](<file name>)", "![a](u)", "![a\nb](u){title=\"a < b\"}"}.each do |image|
        md = "See #{opener}<b>#{image}{.example}</b></code > ![real](v){.real}"
        html = render_wrapped_links(md)
        html.should contain("{.example}</b>")
        html.should_not contain(%(class="example"))
        html.should contain(%(class="real"))
      end
    end
    render_wrapped_links("See <code>![a\nb](<file name>){.pic}</code>").should contain("/>{.pic}</code>")
    render_wrapped_links("See <code>\n![a](u){.pic}\n</code>").should contain("/>{.pic}")
    render_wrapped_links("`<code>` ![a\nb](u){.pic} `</code>`").should contain(%(class="pic"))
  end

  it "keeps formatting and footnotes in example attributes literal" do
    {"<CODE>![a](u)", "<code>\n![a](u)", "<code>![a\nb](<file name>)"}.each do |example|
      html = render_wrapped_links("See #{example}{title=\"~~demo~~ [^n]\"}</code>\n\n[^n]: Note")
      html.should contain("~~demo~~ [^n]")
      html.should_not contain("footnote-ref")
    end
    render_wrapped_links("See <CODE>![a](u){title=\"~~demo~~\"}</CODE>").should contain("~~demo~~")
  end

  it "does not start a footnote body inside code or a link title" do
    {"`example\n  [^n]: code`", "[a](u \"foo\n  [^n]: bar\")"}.each do |example|
      html = render_wrapped_links("- See #{example}\n\n    ![a\n    b](u){.pic}")
      html.should contain(%(class="pic"))
    end
  end

  it "ends footnote collection at a fence or raw block in a list" do
    {"  ~~~\n  ~~~", "  ```\n  ```", "  <pre>code</pre>"}.each do |block|
      html = render_wrapped_links("- [^n]\n  [^n]: Note\n#{block}\n    ![a\n    b](u){.pic}")
      html.should contain(%(class="pic"))
    end
  end

  it "leaves wrapped image attributes literal in a separate footnote paragraph" do
    {false, true}.each do |safe|
      {"![a\n    b](u)", "![a](\n    u)", "![a](u \"one\n    two\")"}.each do |image|
        html = render_wrapped_links("- Item [^n]\n\n  [^n]: Note\n\n    #{image}{.pic}\n\nAfter", safe)
        html.should contain(%(<img src="u"))
        html.should contain(">{.pic}")
        html.should_not contain("HATTR:")
      end
    end
  end
end
