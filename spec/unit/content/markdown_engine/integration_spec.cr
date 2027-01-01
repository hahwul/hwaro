require "../../../spec_helper"

describe "Markdown renderer integration" do
  it "keeps links after a lone tag when safe mode omits the tag in a continued quote" do
    html, _ = Hwaro::Processor::Markdown.render("> Read\n<br>\n[more](/guide)", safe: true)
    html.should eq(%(<blockquote>\n<p>Read\n<!-- raw HTML omitted -->\n<a href="/guide">more</a></p>\n</blockquote>\n))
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
