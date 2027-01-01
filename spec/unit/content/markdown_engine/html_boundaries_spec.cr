require "spec"
require "../../../../src/content/markdown_engine"

private alias Engine = Hwaro::Content::MarkdownEngine

describe "HTML in Markdown paragraphs and containers" do
  it "keeps lone tags in a paragraph continued without its quote or list prefix" do
    Engine.to_html("> Read\n<span>\n*more*\n</span>").should eq(
      "<blockquote>\n<p>Read\n<span>\n<em>more</em>\n</span></p>\n</blockquote>\n")
    source = "- > Read\n  <br />\n  [more](/guide)"
    Engine.to_html(source).should eq(
      %(<ul>\n<li>\n<blockquote>\n<p>Read\n<br />\n<a href="/guide">more</a></p>\n</blockquote>\n</li>\n</ul>\n))
    targets = [] of String
    Engine.each_target(source, true) { |url, _| targets << url }
    targets.should eq(["/guide"])
  end

  it "still starts raw HTML after a blank or in a new container" do
    Engine.to_html("- Read\n\n<br />\n*more*").should eq("<ul>\n<li>Read</li>\n</ul>\n<br />\n*more*\n")
    Engine.to_html("Read\n> <span>\n> *more*").should eq("<p>Read</p>\n<blockquote>\n<span>\n*more*\n</blockquote>\n")
  end

  it "lets search interrupt a paragraph and treats source like other inline tags" do
    Engine.to_html("> Read\n<SEARCH class='box'>*raw*\n\n*next*").should eq(
      "<blockquote>\n<p>Read</p>\n</blockquote>\n<SEARCH class='box'>*raw*\n<p><em>next</em></p>\n")
    Engine.to_html("Read\n<source src='a'>\n*more*").should eq("<p>Read\n<source src='a'>\n<em>more</em></p>\n")
    Engine.to_html("<source>\n*raw*").should eq("<source>\n*raw*\n")
  end

  it "recognizes declarations beginning with any ASCII letter and ending at the first greater-than sign" do
    Engine.to_html("Read\n<!doctype\nhtml>\n*next*").should eq("<p>Read</p>\n<!doctype\nhtml>\n<p><em>next</em></p>\n")
    Engine.to_html("a <!x-1> *b* <!2>").should eq("<p>a <!x-1> <em>b</em> &lt;!2&gt;</p>\n")
    Engine.to_html("a <!x> *b*", Engine::Options.new(safe: true)).should eq(
      "<p>a <!-- raw HTML omitted --> <em>b</em></p>\n")
  end

  it "requires the exact CDATA opener even in inline text" do
    Engine.to_html("a <![CDATA[*x*]]> <![cdata[*y*]]>").should eq(
      "<p>a <![CDATA[*x*]]> &lt;![cdata[<em>y</em>]]&gt;</p>\n")
  end
end
