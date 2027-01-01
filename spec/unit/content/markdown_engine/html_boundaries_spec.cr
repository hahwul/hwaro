require "spec"
require "../../../../src/content/markdown_engine"

private alias Engine = Hwaro::Content::MarkdownEngine

describe "HTML in Markdown paragraphs and containers" do
  it "keeps Markdown active after Unicode spaces that cannot open an HTML block" do
    {"\u00a0", "\u2003", "\u3000"}.each do |space|
      Engine.to_html("<pre#{space}class=x>\n*ok*").should eq("<p>&lt;pre#{space}class=x&gt;\n<em>ok</em></p>\n")
      Engine.to_html("<span>#{space}\n*ok*").should eq("<p><span>#{space}\n<em>ok</em></p>\n")
      Engine.to_html("a <b#{space}id=x> b </b#{space}>").should eq("<p>a &lt;b#{space}id=x&gt; b &lt;/b#{space}&gt;</p>\n")
    end
  end

  it "accepts one line ending per tag separator and keeps quoted values intact" do
    tag = "<a \ntitle\n='둘\u3000셋'\nhref=\n/guide>"
    Engine.to_html("See #{tag}x</a>").should eq("<p>See #{tag}x</a></p>\n")
    Engine::Lexical.html_tag_length("<a\n \nhref=x>", 0).should be_nil
    Engine.to_html("<span>\t \n*raw*").should eq("<span>\t \n*raw*\n")
  end

  it "matches block names case-insensitively within ASCII" do
    Engine.to_html("<ſcript>\n*ok*").should eq("<p>&lt;ſcript&gt;\n<em>ok</em></p>\n")
    Engine.to_html("a\n<ſearch>\n*ok*").should eq("<p>a\n&lt;ſearch&gt;\n<em>ok</em></p>\n")
    Engine.to_html("<ScRiPt>\n</ſcript>\n*raw*\n</STYLE>\n*ok*").should eq(
      "<ScRiPt>\n</ſcript>\n*raw*\n</STYLE>\n<p><em>ok</em></p>\n")
  end

  it "excludes type 1 opening tag names from type 7 even before a slash" do
    %w[pre sCrIpT style textarea].each do |name|
      Engine.to_html("<#{name}/>\n*next*").should eq("<p><#{name}/>\n<em>next</em></p>\n")
      Engine.to_html("<#{name} />\n*raw*").should eq("<#{name} />\n*raw*\n")
      Engine.to_html("</#{name}>\n*raw*").should eq("</#{name}>\n*raw*\n")
    end
    Engine.to_html("<pre-view/>\n*raw*").should eq("<pre-view/>\n*raw*\n")
    Engine.to_html("<prefix/>\n*raw*").should eq("<prefix/>\n*raw*\n")
  end

  it "requires ASCII URI schemes and excludes DEL from autolinks" do
    source = "<Ka:x> <aſ:x> <https://a\u007fb> <Ka:x>"
    Engine.to_html(source).should eq(%(<p>&lt;Ka:x&gt; &lt;aſ:x&gt; &lt;https://a\u007fb&gt; <a href="Ka:x">Ka:x</a></p>\n))
    targets = [] of String
    Engine.each_target(source, false) { |url, _| targets << url }
    targets.should eq(["Ka:x"])
  end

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
