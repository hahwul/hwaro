require "../../../spec_helper"
require "../../../../src/content/markdown_engine"

private alias Native = Hwaro::Content::MarkdownEngine

describe Hwaro::Content::MarkdownEngine do
  it "isolates nested renders while walking the outer document's links" do
    targets = [] of String
    Native.each_target("[before][id] and [after][id]\n\n[id]: /outer", false) do |value, _|
      targets << value
      Native.to_html("[id]\n\n[id]: /inner").should eq(%(<p><a href="/inner">id</a></p>\n))
    end
    targets.should eq(["/outer", "/outer"])
    Native.to_html("[id]").should eq("<p>[id]</p>\n")
  end

  it "discards interrupted walks and clears small workspaces before reuse" do
    expect_raises(Exception, "stop visiting") do
      Native.each_target("[id]\n\n[id]: /old", false) { |_, _| raise "stop visiting" }
    end
    Fiber.current.hwaro_markdown_workspace.should be_nil
    Native.to_html("[id]").should eq("<p>[id]</p>\n")
    workspace = Fiber.current.hwaro_markdown_workspace.not_nil!
    Native.to_html("1. **one**\n2. two").should eq("<ol>\n<li><strong>one</strong></li>\n<li>two</li>\n</ol>\n")
    Fiber.current.hwaro_markdown_workspace.should be(workspace)
    workspace.document.source.should be_empty
    workspace.document.entries.size.should eq(1)
  end

  it "does not retain large sources, block lists or dense inline buffers" do
    ["*" + "x" * 17_000 + "*", "- item\n" * 128, "*a* " * 512, "*" * 1024 + "x" + "*" * 1024].each do |text|
      Native.to_html(text)
      Fiber.current.hwaro_markdown_workspace.should be_nil
    end
  end

  it "checks the whole prose input for invalid bytes even after an ASCII prefix" do
    prefix = "A paragraph\n\n" * 200
    Native::Prose.render(prefix + "text\xff") { nil }.should be_nil
    Native::Prose.render(prefix + "text한글") { nil }.should eq("<p>A paragraph</p>\n" * 200 + "<p>text한글</p>\n")
  end

  it "leaves embedded NULs, inline syntax and HTML escaping to the full parser" do
    "\0\r\t`[]\\<>&*_\"".each_char do |marker|
      Native::Prose.render("Text 한글#{marker}more") { nil }.should be_nil
    end
    Native.to_html("Before\0after & more").should eq("<p>Before�after &amp; more</p>\n")
  end

  it "copies literal punctuation but still parses images and smart apostrophes" do
    source = "Text 한글!more\nWe're here!"
    expected = "<p>Text 한글!more\nWe're here!</p>\n"
    Native::Prose.render(source) { nil }.should eq(expected)
    Native::Html.new(Native::Options.new).render(source).should eq(expected)
    Native.to_html(source, Native::Options.new(smart: true)).should eq(expected.sub("'", "’"))

    image = "Text ![한글](/image)"
    Native::Prose.render(image).should be_nil
    Native.to_html(image).should eq(%(<p>Text <img src="/image" alt="한글" /></p>\n))
  end

  it "escapes plain spans and preserves nonbreaking spaces with smart punctuation" do
    source = "# a > b\n\n- 첫 항목\n- \u00a0word\u00a0\n- a -- b"
    html = "<h1>a &gt; b</h1>\n<ul>\n<li>첫 항목</li>\n<li>\u00a0word\u00a0</li>\n<li>a -- b</li>\n</ul>\n"
    Native.to_html(source).should eq(html)
    Native.to_html(source, Native::Options.new(smart: true)).should eq(html.sub("--", "–"))
  end

  it "copies soft breaks together and trims only at paragraph boundaries" do
    input = "One\n둘\u3000\n# Title\nThree\nFour\n\nFive  "
    Native::Prose.render(input).should eq("<p>One\n둘\u3000</p>\n<h1>Title</h1>\n<p>Three\nFour</p>\n<p>Five</p>\n")
    Native::Prose.render("One  \nTwo").should be_nil
    Native.to_html("One  \nTwo").should eq("<p>One<br />\nTwo</p>\n")
  end

  it "trims only Markdown padding before writing prose and passing headings to callbacks" do
    input = "#   \u3000제목\u00a0  \n\n한글 문장\u3000  \n\n## \n"
    html = Native::Prose.render(input) { |title| title.empty? ? "empty" : title }
    html.should eq(%(<h1 id="\u3000제목\u00a0">\u3000제목\u00a0</h1>\n<p>한글 문장\u3000</p>\n<h2 id="empty"></h2>\n))
    expected = "<h1>\u3000제목\u00a0</h1>\n<p>한글 문장\u3000</p>\n<h2></h2>\n"
    Native.to_html(input).should eq(expected)
    Native::Html.new(Native::Options.new).render(input).should eq(expected)
    Native.to_html("- 한글\n- \u00a0*둘*\u3000\n").should eq("<ul>\n<li>한글</li>\n<li>\u00a0<em>둘</em>\u3000</li>\n</ul>\n")
  end

  it "escapes link and image attributes once, including titles" do
    input = %q([a](/x?x=1&y=2 'a "b" &amp; c') ![alt](/x?a&b '<b>'))
    Native.to_html(input).should eq(
      %(<p><a href="/x?x=1&amp;y=2" title="a &quot;b&quot; &amp; c">a</a> <img src="/x?a&amp;b" alt="alt" title="&lt;b&gt;" /></p>\n))
  end

  it "replaces invalid UTF-8 when escaping link and image titles" do
    input = "[x](/path \"bad\xff\") ![alt][i]\n\n[i]: /img 'a&b\xff'"
    Native.to_html(input).should eq(
      %(<p><a href="/path" title="bad�">x</a> <img src="/img" alt="alt" title="a&amp;b�" /></p>\n))
  end

  it "replaces malformed bytes before entity matching and link collection" do
    source = "x&y\xff [text](/bad\xff?q=1&amp;b=2)"
    Native.to_html(source).should eq(%(<p>x&amp;y� <a href="/bad%EF%BF%BD?q=1&amp;b=2">text</a></p>\n))
    urls = [] of String
    Native.each_target(source, false) { |url, _| urls << url }
    urls.should eq(["/bad%EF%BF%BD?q=1&b=2"])
  end

  it "handles escaped label closers across the bounded lookahead and at EOF" do
    [1, 62, 63, 64, 65].each do |size|
      key = "x" * size + "\\]"
      input = "[text][#{key}]\n\n[#{key}]: /path \"title\\\"\""
      Native.to_html(input).should eq(%(<p><a href="/path" title="title&quot;">text</a></p>\n))
    end
  end

  it "treats a trailing CR as one line break after buffered quote lines" do
    Native.to_html("> 하나\r\n> 둘\r> 셋\r").should eq("<blockquote>\n<p>하나\n둘\n셋</p>\n</blockquote>\n")
  end

  it "recognizes a setext underline only inside the matched quote" do
    Native.to_html("> Heading\n> ===\n").should eq("<blockquote>\n<h1>Heading</h1>\n</blockquote>\n")
    Native.to_html("> Heading\n> ---\n").should eq("<blockquote>\n<h2>Heading</h2>\n</blockquote>\n")
    Native.to_html("> Heading\n---\n").should eq("<blockquote>\n<p>Heading</p>\n</blockquote>\n<hr />\n")
  end

  it "keeps a rule after a reference definition without an empty paragraph" do
    Native.to_html("[a]: /url\n---\n[a]\n").should eq(%(<hr />\n<p><a href="/url">a</a></p>\n))
    Native.to_html("> [a]: /url\n> ---\n> [a]\n").should eq(
      %(<blockquote>\n<hr />\n<p><a href="/url">a</a></p>\n</blockquote>\n))
  end

  it "retains an underline after consuming a reference-only paragraph" do
    Native.to_html("[foo]: /url\n===\n[foo]").should eq(%(<p>===\n<a href="/url">foo</a></p>\n))
  end

  it "allows a later strong closer after the rule of three rejects a single star" do
    Native.to_html("_**a*g**").should eq("<p>_<strong>a*g</strong></p>\n")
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

  it "accepts LF, CRLF and bare CR as line endings within a document" do
    Native.to_html("    x\r").should eq("<pre><code>x\n</code></pre>\n")
    Native.to_html("# H\r\n\rtext  \rnext\n\n    x\r\n").should eq(
      "<h1>H</h1>\n<p>text<br />\nnext</p>\n<pre><code>x\n</code></pre>\n")
  end

  it "accepts tab separators in links, titles and reference definitions" do
    Native.to_html("[x](\t/a\t\"title\"\t) [y]\n\n[y]:\t/b\t'title'\t\n").should eq(
      %(<p><a href="/a" title="title">x</a> <a href="/b" title="title">y</a></p>\n))
  end

  it "rejects unbalanced bare destinations and controls in bare links" do
    Native.to_html("[x]\n\n[x]: /foo(bar\n").should eq("<p>[x]</p>\n<p>[x]: /foo(bar</p>\n")
    Native.to_html("[x](a\u0001b)").should eq("<p>[x](a\u0001b)</p>\n")
  end

  it "handles literal backslashes and tabs inside angle destinations" do
    Native.to_html("[x](<a\\b\tc>)").should eq(%(<p><a href="a%5Cb%09c">x</a></p>\n))
  end

  it "does not reuse an escaped closer to complete a malformed title" do
    Native.to_html(%q([x](url "bad\"))).should eq("<p>[x](url &quot;bad&quot;)</p>\n")
    Native.to_html("[x](url (bad(title))").should eq("<p>[x](url (bad(title))</p>\n")
  end

  it "honors backslash escapes before entities exactly once" do
    Native.to_html(%q([x](a\&copy; "&#92;*"))).should eq(
      %(<p><a href="a&amp;copy;" title="\\*">x</a></p>\n))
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
    Native.to_html("x <?a\nb?> y", Native::Options.new(safe: true)).should eq("<p>x <!-- raw HTML omitted --> y</p>\n")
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

  it "parses raw text areas and comments with embedded hyphens" do
    area = "<textarea>\n\n*foo*\n\n_bar_\n\n</textarea>\n"
    Native.to_html(area).should eq(area)
    Native.to_html(area, Native::Options.new(safe: true)).should eq("<!-- raw HTML omitted -->\n")
    comment = "foo <!-- this is a --\ncomment - with hyphens -->"
    Native.to_html(comment).should eq("<p>#{comment}</p>\n")
    Native.to_html("foo <!--> foo -->").should eq("<p>foo <!--> foo --&gt;</p>\n")
    Native.to_html("foo <!---> foo -->").should eq("<p>foo <!---> foo --&gt;</p>\n")
    Native.to_html("a <?x\ny?> b").should eq("<p>a <?x\ny?> b</p>\n")
    Native.to_html("a " + "<!--x" * 20_000 + ">").should eq("<p>a " + "&lt;!--x" * 20_000 + "&gt;</p>\n")
  end

  it "uses Unicode flanking rules and folds reference keys" do
    Native.to_html("*£*bravo *€*charlie").should eq("<p>*£*bravo *€*charlie</p>\n")
    Native.to_html("Ü *글*　끝").should eq("<p>Ü <em>글</em>　끝</p>\n")
    Native.to_html("[ẞ a]\n\n[SS  a]: /url").should eq(%(<p><a href="/url">ẞ a</a></p>\n))
  end

  it "handles nested markup, escaped delimiters and unsafe HTML across profiles" do
    text = %(One -- ***a*** [**b**](a\\(b\\)c "title") _`hi`_ <b>ok</b>)
    {false, true}.each do |safe|
      {false, true}.each do |smart|
        options = Native::Options.new(safe, smart)
        tag = safe ? "<!-- raw HTML omitted -->ok<!-- raw HTML omitted -->" : "<b>ok</b>"
        Native.to_html(text, options).should eq(
          %(<p>One #{smart ? "–" : "--"} <em><strong>a</strong></em> <a href="a(b)c" title="title"><strong>b</strong></a> <em><code>hi</code></em> #{tag}</p>\n))
      end
    end
  end
end

describe "Markdown indentation and inline whitespace" do
  it "preserves Unicode spaces in fenced code languages up to the first ASCII separator" do
    {"\t", " ", "&#32;"}.each do |sep|
      input = "~~~ \t\u3000html\u00a0#{sep}more\ntext\n~~~"
      Native.to_html(input).should eq(%(<pre><code class="language-\u3000html\u00a0">text\n</code></pre>\n))
    end
  end

  it "keeps a form feed as content after a definition or a list marker" do
    Native.to_html("[a]: /u\n\f").should eq("<p>\f</p>\n")
    Native.to_html("a\n- \f").should eq("<p>a</p>\n<ul>\n<li>\f</li>\n</ul>\n")
  end

  it "keeps Unicode spaces in setext headings, continued lines and quoted definitions" do
    Native.to_html("  Title\u2003\t\n---").should eq("<h2>Title\u2003</h2>\n")
    Native.to_html("a\n\u00a0\nb\n\n\u3000").should eq("<p>a\n\u00a0\nb</p>\n<p>\u3000</p>\n")
    Native.to_html("> [id]: /u\n  [id]\u00a0 ").should eq(
      %(<blockquote>\n<p><a href="/u">id</a>\u00a0</p>\n</blockquote>\n))
  end

  it "uses Unicode space separators, tab, LF, FF and CR for emphasis flanking" do
    {"\u00a0", "\u3000", "\t", "\f"}.each do |space|
      Native.to_html("a *#{space}x* b").should eq("<p>a *#{space}x* b</p>\n")
    end
    {"\v", "\u2028", "\u2029"}.each do |other|
      Native.to_html("a *#{other}x* b").should eq("<p>a <em>#{other}x</em> b</p>\n")
    end
  end

  it "measures tabs after list and quote markers from the line's actual column" do
    Native.to_html(" -\ta\n    - b").should eq("<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul>\n</li>\n</ul>\n")
    Native.to_html(" >\t  a").should eq("<blockquote>\n<p>a</p>\n</blockquote>\n")
    Native.to_html("  - \té").should eq("<ul>\n<li>\n<pre><code>é\n</code></pre>\n</li>\n</ul>\n")
  end

  it "keeps the excess indentation of blank lines in code inside a list" do
    {"- ~~~\n  a\n    \n  b\n  ~~~", "-     a\n        \n      b"}.each do |md|
      Native.to_html(md).should eq("<ul>\n<li>\n<pre><code>a\n  \nb\n</code></pre>\n</li>\n</ul>\n")
    end
  end

  it "drops complete tab-only lines at the end of indented code" do
    Native.to_html("    a\t\n\t\t").should eq("<pre><code>a\t\n</code></pre>\n")
    Native.to_html("    a\n\t\t\n    b").should eq("<pre><code>a\n\t\nb\n</code></pre>\n")
  end

  it "keeps an outer list tight when a nested item has a blank before a heading or rule" do
    {"# h", "---", "~~~\n    ~~~"}.each do |block|
      html = Native.to_html("- - a\n\n    #{block}\n- b")
      html.should contain("<p>a</p>")
      html.should end_with("</ul>\n</li>\n<li>b</li>\n</ul>\n")
    end
  end

  it "keeps lazy continuation indentation inside wrapped code spans" do
    Native.to_html("> `a\n  b`").should eq("<blockquote>\n<p><code>a   b</code></p>\n</blockquote>\n")
    Native.to_html("> a\n  b").should eq("<blockquote>\n<p>a\nb</p>\n</blockquote>\n")
  end

  it "skips lazy indentation after either spelling of a hard break" do
    {"  ", "\\"}.each do |marker|
      Native.to_html("> a#{marker}\n \tb").should eq("<blockquote>\n<p>a<br />\nb</p>\n</blockquote>\n")
      Native.to_html("- a#{marker}\n b").should eq("<ul>\n<li>a<br />\nb</li>\n</ul>\n")
    end
    Native.to_html("> a  \\\n  b").should eq("<blockquote>\n<p>a  <br />\nb</p>\n</blockquote>\n")
  end

  it "only consumes source spaces before a line break, preserving internal tabs" do
    {"a", "a... "}.each do |s|
      {false, true}.each do |smart|
        options = Native::Options.new(smart: smart)
        text = smart ? s.gsub("...", "…") : s
        Native.to_html("#{s}\t  \nb", options).should eq("<p>#{text}\t<br />\nb</p>\n")
        Native.to_html("#{s}  \t\nb", options).should eq("<p>#{text}  \t\nb</p>\n")
        Native.to_html("#{s}\t \nb\t", options).should eq("<p>#{text}\t\nb</p>\n")
      end
    end
  end

  it "preserves spaces decoded from entities before a line break" do
    Native.to_html("a&#32;\nb").should eq("<p>a \nb</p>\n")
    Native.to_html("a&#32;\t\nb").should eq("<p>a \t\nb</p>\n")
  end

  it "treats spaces and tabs inside angle destinations as part of the URI" do
    Native.to_html("[x]( < /a b > )").should eq(%(<p><a href="%20/a%20b%20">x</a></p>\n))
    Native.to_html("[x]\n\n[x]: <\t/a b\t> 't'").should eq(%(<p><a href="%09/a%20b%09" title="t">x</a></p>\n))
    Native.to_html("![x](<&#32;x&#32;>)").should contain(%(src="%20x%20"))
    Native.to_html("![x](< >)").should contain(%(src="%20"))
    targets = [] of String
    Native.each_target("[x](< /a >) [y][id]\n\n[id]: <\tb%20>", false) { |value, _| targets << value }
    targets.should eq(["%20/a%20", "%09b%20"])
  end

  it "keeps nonbreaking spaces in reference keys distinct from ASCII whitespace" do
    Native.to_html("[a] [x][\u00a0a]\n\n[\u00a0a]: /other\n[a]: /a").should eq(
      %(<p><a href="/a">a</a> <a href="/other">x</a></p>\n))
  end
end

describe "Mixed emphasis delimiter runs" do
  it "retries a skipped opener when a later closer has a different length" do
    Native.to_html("__*b**b***").should eq("<p>__<em>b<strong>b</strong></em></p>\n")
    Native.to_html("**_~__!_").should eq("<p>**<em>~__!</em></p>\n")
  end

  it "keeps independent nesting inside links and images" do
    Native.to_html("[__*b**b***](x) ![__*b**b***](y)").should eq(
      %(<p><a href="x">__<em>b<strong>b</strong></em></a> <img src="y" alt="__bb" /></p>\n))
  end
end

describe "Text following a reference definition in a container" do
  it "trims the first visible line of a paragraph or setext heading after definitions" do
    Native.to_html("> [id]: /u\n  Read [id]").should eq(
      %(<blockquote>\n<p>Read <a href="/u">id</a></p>\n</blockquote>\n))
    Native.to_html("- [id]: /u\n next").should eq("<ul>\n<li>next</li>\n</ul>\n")
    Native.to_html("> [id]: /u\n\tRead\n> ===").should eq("<blockquote>\n<h1>Read</h1>\n</blockquote>\n")
  end

  it "recognizes up to three spaces before a subsequent lazy definition" do
    md = "> [id]: /u\n [id]: /ignored\n  [x]: /v\n   [y]: /w\n  [id] [x] [y]"
    Native.to_html(md).should eq(
      %(<blockquote>\n<p><a href="/u">id</a> <a href="/v">x</a> <a href="/w">y</a></p>\n</blockquote>\n))
    Native.to_html("> [id]: /u\n    [x]: /v\n\n[x]").should contain("<p>[x]: /v</p>")
    Native.to_html("> [id]: /u\n  text\n  [x]: /v").should contain("<p>text\n[x]: /v</p>")
    Native.to_html("> [id]: /u \"one\n  [x]: /v\"\n\n[id]").should contain(%(title="one\n  [x]: /v"))
  end

  it "counts tabs from the last matched container and keeps definition source ranges" do
    md = "> > [a]: /u\n> \t[b]: /v\n\n[b]"
    Native.to_html(md).should end_with(%(<p><a href="/v">b</a></p>\n))
    ranges = [] of Range(Int32, Int32)
    Native::Blocks.new(ranges).parse(md)
    ranges.map { |span| md.byte_slice(span) }.should eq(["[a]: /u\n", "> \t[b]: /v"])
    Native.to_html("> [a]: /u\n\t[b]: /v\n\n[b]").should end_with("<p>[b]</p>\n")
  end

  it "keeps newly opened quotes and list items after an outdented definition" do
    prefix = "- [r]: /u\n[s]: /v\n"
    Native.to_html(prefix + ">\n> a").should eq("<ul>\n<li></li>\n</ul>\n<blockquote>\n<p>a</p>\n</blockquote>\n")
    Native.to_html(prefix + "-\n  c").should eq("<ul>\n<li></li>\n<li>c</li>\n</ul>\n")
    Native.to_html(prefix + "2)\n   c").should end_with("<ol start=\"2\">\n<li>c</li>\n</ol>\n")
    Native.to_html("- [r]: /u\n [s]: /v\n\n  # c").should end_with("</ul>\n<h1>c</h1>\n")
  end

  it "still consumes structural indentation on matched lines" do
    Native.to_html("> [id]: /u\n>   Read").should eq("<blockquote>\n<p>Read</p>\n</blockquote>\n")
    Native.to_html("> First\n  Second").should eq("<blockquote>\n<p>First\nSecond</p>\n</blockquote>\n")
  end
end

describe "Markdown block boundaries" do
  it "counts a separated link definition as a block even in the last item" do
    {"", "\n", "\n\n", "\n# next", "\n> next", "\n1. next"}.each do |suffix|
      html = Native.to_html("- a\n- [b]\n\n  [b]: /url#{suffix}")
      html.should start_with(%(<ul>\n<li>\n<p>a</p>\n</li>\n<li>\n<p><a href="/url">b</a></p>\n</li>\n</ul>\n))
    end
    Native.to_html("- [r]: /u\n\n  [r]").should eq(%(<ul>\n<li>\n<p><a href="/u">r</a></p>\n</li>\n</ul>\n))
    Native.to_html("- [r]: /u\n  [r]").should eq(%(<ul>\n<li><a href="/u">r</a></li>\n</ul>\n))
    Native.to_html("- [r]: /u").should eq("<ul>\n<li></li>\n</ul>\n")
  end

  it "keeps a blank before a reference local to the nested list" do
    Native.to_html("- a\n  - b\n\n    [r]: /u\n- c").should eq(
      "<ul>\n<li>a\n<ul>\n<li>\n<p>b</p>\n</li>\n</ul>\n</li>\n<li>c</li>\n</ul>\n")
    Native.to_html("- a\n  - b\n\n    [r]: /u\n\n- c").should contain("<p>c</p>")
  end

  it "ends a reference-only item at a new outdented definition" do
    Native.to_html("- [r]: /u\n[s]: /v\n\n\n  # c").should eq("<ul>\n<li></li>\n</ul>\n<h1>c</h1>\n")
    Native.to_html("- a\n- [r]: /u\n[s]: /v\n\n  [t]: /w").should eq("<ul>\n<li>a</li>\n<li></li>\n</ul>\n")
    Native.to_html("- [r]: /u\n  [s]: /v\n\n\n  # c").should contain("<li>\n<h1>c</h1>")
    Native.to_html("- [r]: /u\n  [s]: /v\n[t]: /w\n\n  # c").should end_with("</ul>\n<h1>c</h1>\n")
    Native.to_html("- [r]: /u \"title\n[s]: text\"\n\n  # c").should contain("<li>\n<h1>c</h1>")
    Native.to_html("- - [r]: /u\n[s]: /v\n\n  # c").should end_with("</ul>\n<h1>c</h1>\n")
    Native.to_html("- [r]: /u\n[t]: /w \"A\n[z]: more\"\n\n\n  c").should end_with("</ul>\n<p>c</p>\n")
    Native.to_html("- a\n  > - [r]: /u\n[s]: /v\n\n  [y]: /x").should start_with("<ul>\n<li>a\n")
    Native.to_html("- [x] prose\n[s]: /v\n\n  # c").should contain("<p>[x] prose\n[s]: /v</p>")
  end

  it "keeps a quoted blank inside the quote even after a nested list" do
    Native.to_html("- a\n  > - b\n  >\n- c").should eq(
      "<ul>\n<li>a\n<blockquote>\n<ul>\n<li>b</li>\n</ul>\n</blockquote>\n</li>\n<li>c</li>\n</ul>\n")
    Native.to_html("- a\n  > - b\n  >\n  > - c\n- d").should contain("<li>\n<p>b</p>\n</li>")
    Native.to_html("- a\n  > - b\n\n- c").should contain("<p>c</p>")
  end

  it "preserves blank content in raw text elements up to their container boundary" do
    {"pre", "script", "style", "textarea"}.each do |tag|
      Native.to_html("> <#{tag}>\n>  x\n> \n>   \nnext").should eq(
        "<blockquote>\n<#{tag}>\n x\n\n  \n</blockquote>\n<p>next</p>\n")
    end
    Native.to_html("- <pre>\n  text\n\n# end").should contain("<pre>\ntext\n\n</li>")
    Native.to_html("<pre>\n\n").should eq("<pre>\n\n")
    Native.to_html("- <!-- example\n\nnext").should contain("<!-- example\n\n</li>")
  end
end
