require "../../../spec_helper"

describe "Markdown renderer integration" do
  it "preserves Unicode padding in visible titles and keeps links after an invalid HTML opener" do
    {false, true}.each do |collect_toc|
      text = "# \u3000제목\u00a0\n\n<pre\u00a0class=x>\n[더 보기](/guide)"
      html, _ = Hwaro::Processor::Markdown.render(text, safe: true, collect_toc: collect_toc)
      html.should contain(">\u3000제목\u00a0</h1>")
      html.should contain(%(<p>&lt;pre\u00a0class=x&gt;\n<a href="/guide">더 보기</a></p>))
    end
  end

  it "keeps links after a lone tag when safe mode omits the tag in a continued quote" do
    html, _ = Hwaro::Processor::Markdown.render("> Read\n<br>\n[more](/guide)", safe: true)
    html.should eq(%(<blockquote>\n<p>Read\n<!-- raw HTML omitted -->\n<a href="/guide">more</a></p>\n</blockquote>\n))
  end

  it "keeps Unicode URI autolinks intact through math, strikethrough and table processing" do
    config = Hwaro::Models::MarkdownConfig.new
    config.math = true
    source = "<https://example.org/x\u00a0$y$>\n\n<https://example.org/한\u3000~~old~~>\n\n" \
             "URL | Tag\n--- | ---\n<https://example.org/x\u00a0$y$> | <span\u00a0id=x>\n" \
             "<https://example.org/a\u007fb> | <b\ttitle=x>hi</b>"
    html, _ = Hwaro::Processor::Markdown.render(source, markdown_config: config, safe: false)
    html.should contain(%(<a href="https://example.org/x%C2%A0$y$">https://example.org/x\u00a0$y$</a>))
    html.should contain(%(<a href="https://example.org/%ED%95%9C%E3%80%80~~old~~">https://example.org/한\u3000~~old~~</a>))
    html.should contain(%(<td><a href="https://example.org/x%C2%A0$y$">https://example.org/x\u00a0&#36;y&#36;</a></td>))
    html.should contain("<td>&lt;https://example.org/a\u007fb&gt;</td>")
    html.should contain("<td>&lt;span\u00a0id=x&gt;</td>")
    html.should contain("<td><b\ttitle=x>hi</b></td>")
  end

  it "resolves forward references and duplicate slugs with and without a TOC" do
    text = %(## A & B\nSee [this][ref].\n## A B\n\n[ref]: /guide/?q=a%2Fb&lang=ko "Guide")
    expected = %(<h2 id="a-b">A &amp; B</h2>\n<p>See <a href="/guide/?q=a%2Fb&amp;lang=ko" title="Guide">this</a>.</p>\n<h2 id="a-b-1">A B</h2>\n)
    html, toc = Hwaro::Processor::Markdown.render(text, safe: true)
    html.should eq(expected)
    toc.map { |h| {h.level, h.title, h.permalink} }.should eq([{2, "A &amp; B", "#a-b"}, {2, "A B", "#a-b-1"}])
    without_toc, empty = Hwaro::Processor::Markdown.render(text, safe: true, collect_toc: false)
    without_toc.should eq(html)
    empty.should be_empty
  end

  it "keeps table cell math, literal pipes, safe HTML and inline markup separate" do
    config = Hwaro::Models::MarkdownConfig.new
    config.math = true
    config.safe = true
    text = "| math | text | code | tag |\n|-|-|-|-|\n| $~~x~~$ | ~~gone~~ | `a|b` | <b>x</b> |"
    html, _ = Hwaro::Processor::Markdown.render(text, safe: config.safe, markdown_config: config)
    html.should contain(%(<td><span class="math math-inline">\\(~~x~~\\)</span></td>))
    html.should contain("<td><del>gone</del></td>")
    html.should contain("<td><code>a|b</code></td>")
    html.should contain("<td>&lt;b&gt;x&lt;/b&gt;</td>")
  end

  it "leaves raw code in a list alone and resumes extensions after the closing tag" do
    config = Hwaro::Models::MarkdownConfig.new
    config.math = true
    source = "- <pre>\n  $inside$\n  ~~code~~\n  </pre>\n  $outside$\n- ~~next~~"
    html, _ = Hwaro::Processor::Markdown.render(source, safe: false, markdown_config: config)
    html.should contain("<pre>\n$inside$\n~~code~~\n</pre>")
    html.should contain(%(<span class="math math-inline">\\(outside\\)</span>))
    html.should contain("<del>next</del>")
  end

  it "applies highlighting and preserves shortcode placeholders in safe mode" do
    source = "# a\n\n<!--HWARO-SHORTCODE-PLACEHOLDER-8-->\n\n```crystal\nputs 42\n```\n\n<div>raw</div>"
    {false, true}.each do |safe|
      {false, true}.each do |highlight|
        options = Hwaro::Content::MarkdownEngine::Options.new(safe: safe)
        html = Hwaro::Content::Processors::HighlightingRenderer.new(options, highlight).render(source)
        html.should contain("<!--HWARO-SHORTCODE-PLACEHOLDER-8-->")
        html.should contain(highlight ? "language-crystal hljs" : "language-crystal")
        html.should contain(safe ? "<!-- raw HTML omitted -->" : "<div>raw</div>")
      end
    end
  end
end
