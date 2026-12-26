require "../../../spec_helper"
require "../../../../src/content/markdown_engine"

private alias Native = Hwaro::Content::MarkdownEngine

describe Hwaro::Content::MarkdownEngine do
  it "retains an underline after consuming a reference-only paragraph" do
    Native.to_html("[foo]: /url\n===\n[foo]").should eq(%(<p>===\n<a href="/url">foo</a></p>\n))
  end

  it "keeps the opener floor across mixed delimiter runs" do
    Native.to_html("_**a*g**").should eq("<p>_**a*g**</p>\n")
  end

  it "trims long trailing runs of blank lines without recursive matches" do
    padding = "\n    " * 50_000
    Native.to_html("    x  " + padding).should eq("<pre><code>x  \n</code></pre>\n")
    Native.to_html("<!--x  " + padding).should eq("<!--x  \n")
  end

  it "scans a closing heading marker in one pass" do
    title = "a" + " " * 25_000 + "#b"
    Native.to_html("# " + title).should eq("<h1>#{title}</h1>\n")
  end

  it "preserves a trailing carriage return outside CRLF pairs" do
    Native.to_html("    x\r").should eq("<pre><code>x\r\n</code></pre>\n")
    Native.to_html("    x\r\n").should eq("<pre><code>x\n</code></pre>\n")
  end

  it "keeps the blank line after a reference-only list item" do
    Native.to_html("* [z]:y\n\n* `").should eq("<ul>\n<li></li>\n<li>\n<p>`</p>\n</li>\n</ul>\n")
  end

  it "retains a rule-of-three exclusion across matching delimiter floors" do
    Native.to_html("x**z*\\x*!**").should eq("<p>x<strong>z*\\x*!</strong></p>\n")
  end

  it "resolves the first matching definition and preserves reserved URI bytes" do
    text = "[see **this**][a]\n\n[A]: /x%2fy?q=%7e&z=1 \"A &amp; B\"\n[a]: /ignored"
    Native.to_html(text).should eq(%(<p><a href="/x%2Fy?q=~&amp;z=1" title="A &amp; B">see <strong>this</strong></a></p>\n))
  end

  it "emits complete HTML5 characters including supplementary planes" do
    Native.to_html("&Afr; &NotEqualTilde; &#x1F338; &#xD800; &copycat; &;").should eq("<p>𝔄 ≂̸ 🌸 � &amp;copycat; &amp;;</p>\n")
    Native.to_html("한글\0 & **강조**;").should eq("<p>한글� &amp; <strong>강조</strong>;</p>\n")
  end

  it "does not let an unmatched bracket capture a link in another block" do
    Native.to_html("[\n\n](/url)").should eq("<p>[</p>\n<p>](/url)</p>\n")
    Native.to_html("[\n> ](x)").should eq("<p>[</p>\n<blockquote>\n<p>](x)</p>\n</blockquote>\n")
  end

  it "escapes HTML in alt text and rejects unsafe destinations in safe mode" do
    text = %(![<b>"q"</b>](javascript:bad) [x](javascript&#58;bad))
    Native.to_html(text).should eq(%(<p><img src="javascript:bad" alt="&lt;b&gt;&quot;q&quot;&lt;/b&gt;" /> <a href="javascript:bad">x</a></p>\n))
    html = Native.to_html(text, Native::Options.new(safe: true))
    html.should_not contain("javascript")
    html.should contain(%(<img src="" alt="&lt;!-- raw HTML omitted --&gt;))
    html.should end_with(" <a>x</a></p>\n")
  end

  it "visits resolved targets and raw fragments in order and skips image descriptions and code" do
    text = "[a][x] ![[alt](/hidden)](/img) `[code](/skip)` <a href='/b'>b</a>\n\n<div>raw</div>\n\n[x]: /a?x=%2F&y=2"
    targets = [] of {String, Bool}
    Native.each_target(text, false) { |value, raw| targets << {value, raw} }
    targets.should eq([{"/a?x=%2F&y=2", false}, {"<a href='/b'>", true}, {"</a>", true}, {"<div>raw</div>", true}])
    targets.clear
    Native.each_target(text, true) { |value, raw| targets << {value, raw} }
    targets.should eq([{"/a?x=%2F&y=2", false}])
  end

  it "bounds container openings and keeps malformed runs literal" do
    Native.to_html("> " * 2_000 + "end").scan(/<blockquote>/).size.should eq(200)
    Native.to_html("1234567890. title").should eq("<p>1234567890. title</p>\n")
    ticks = String.build { |io| 200.times { |n| io << 'x' << "`" * (n + 1) } }
    Native.to_html(ticks).should eq("<p>#{ticks}</p>\n")
    Native.to_html("x" + "<?a>" * 4_000).should eq("<p>x" + "&lt;?a&gt;" * 4_000 + "</p>\n")
    brackets = "[a](x \"" * 5_000
    Native.to_html(brackets).should eq("<p>" + "[a](x &quot;" * 5_000 + "</p>\n")
  end

  it "keeps the four bare profiles compatible on nested and malformed inputs" do
    cases = [
      "## 한글 😀\r\n> 1. e\u0301 *one*\r\n> 2. **two**\r\n",
      "a\n===\n\n---\n\n- a\n\n- b\n  1. c\n  2. d\n",
      "~~~crystal extra\nx < y\n~~\n~~~~ \n",
      "````md\n~~~\n```\n```` trailing\n````",
      "    a\n    b\n\n<pre>\n**raw**\n</pre>\n",
      "a \\\nb  \nc\n\n`` a ` b `` &copy; &#x80;",
      "One 'word' -- \"two\" ... --- don't ----",
      "x ***a*** *[**b**](a(b)c \"title\")* _`hi`_",
      "a <foo@example.com> <https://example.org/a?x=y&b=c> ![a *b*](data:image/png;base64,X)",
      "<!--HWARO-SHORTCODE-PLACEHOLDER-1-->\n\n<!--HWARO-SHORTCODE-PLACEHOLDER-2--> and *more*",
      "<script>alert('hello')</script>\n\nx <span title='>'>**ok**</span>\n",
      "[x](<abc def> 'title') [a][b] [b][]\n\n[b]: /한글",
      "[x](#{"(" * 33}#{" )" * 33})\n\n[#{"a" * 1_000}]: /a",
    ]
    {false, true}.each do |safe|
      {false, true}.each do |smart|
        legacy = Markd::Options.new(safe: safe, smart: smart)
        native = Native::Options.new(safe: safe, smart: smart)
        cases.each do |source|
          Native.to_html(source, native).should eq(Markd.to_html(source, legacy)), source.inspect
        end
      end
    end
  end
end
