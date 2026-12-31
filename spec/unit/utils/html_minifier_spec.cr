require "spec"
require "../../../src/utils/byte_scan"
require "../../../src/utils/html_minifier"

describe Hwaro::Utils::HtmlMinifier do
  describe ".minify" do
    it "collapses listing gaps around inline and protected content" do
      row = %(<li><a href="/한글/">한글</a> <code>a  b</code></li>)
      html = "<!DOCTYPE html>\n<ul>\n  \n    #{row}\n  \n   #{row}\n</ul>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq("<!DOCTYPE html>\n<ul>#{row}#{row}</ul>")
    end

    it "keeps the order of protected blocks across long prose and double-digit indices" do
      prose = "한글 and text\nwith line breaks " * 100
      code = (0...18).join(" ") { |i| "<code>  #{i}  </code>" }
      html = "<pre> first </pre>  <p>#{prose}#{code}</p>\n  <script> last </script>"
      expected = "<pre> first </pre><p>#{prose}#{code}</p><script> last </script>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq(expected)
      buffer = IO::Memory.new
      Hwaro::Utils::HtmlMinifier.minify(html, buffer).to_slice.should eq(expected.to_slice)
    end

    it "still trims spaces before later line breaks in long text" do
      text = "abc" * 200
      html = "<p>#{text}\nmore  \ntext</p>  <code>a  b</code>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq("<p>#{text}\nmore\ntext</p><code>a  b</code>")
    end

    it "reuses only identical listing tails and restores each page's protected bytes" do
      cache = Hwaro::Utils::HtmlMinifier::TailCache.new
      buffer = IO::Memory.new
      rows = %(<li>  <a href="/a">한글</a>  </li>\n) * 600
      ["one", "a longer title", "three", "four"].each_with_index do |title, index|
        label = index < 2 ? "A" : "B"
        html = "<h1>#{title}</h1>  <ul>\n#{rows}<li>#{label}</li>\n</ul>  <code> #{title}  </code>"
        expected = Hwaro::Utils::HtmlMinifier.minify(html)
        result = Hwaro::Utils::HtmlMinifier.minify(html, buffer, cache)
        result.to_slice.should eq(expected.to_slice)
      end
    end

    it "keeps the current gap and falls back on ambiguous markup after a cached listing" do
      cache = Hwaro::Utils::HtmlMinifier::TailCache.new
      rows = "<span>a</span>  <span>b</span>\n" * 600
      [rows, rows + "<a title='>  x'>y</a>", rows + "<!--x-->", rows].each do |tail|
        html = "<div>  </div>\n#{tail}"
        Hwaro::Utils::HtmlMinifier.minify(html, nil, cache).should eq(Hwaro::Utils::HtmlMinifier.minify(html))
      end
    end

    it "preserves quoted markup and trims prose after otherwise compact rows" do
      html = %(<ul>\n  <li>first</li>\n  <li title=">  <i>  </i>">a  \n\nb</li>\n</ul>)
      Hwaro::Utils::HtmlMinifier.minify(html).should eq(%(<ul><li>first</li><li title=">  <i>  </i>">a\nb</li></ul>))
    end

    it "restores protected byte ranges into a reusable worker buffer" do
      buffer = IO::Memory.new
      long = "<pre>#{("  한글\n" * 4096)}<code>a  b</code></pre>"
      short = "<code>x  y</code><script>  z  </script>"
      [long, short].each do |expected|
        html = " \t<!-- remove -->#{expected}\n "
        bytes = Hwaro::Utils::HtmlMinifier.minify(html, buffer).as(Bytes)
        String.new(bytes).should eq(expected)
        bytes.should eq(buffer.to_slice)
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(expected)
      end
    end

    it "keeps protected offsets relative to the scrubbed input" do
      html = "한\0글<pre> a\0 b </pre><!-- drop --><style>  p  </style>"
      bytes = Hwaro::Utils::HtmlMinifier.minify(html, IO::Memory.new).as(Bytes)
      String.new(bytes).should eq("한글<pre> a b </pre><style>  p  </style>")
    end

    it "trims text lines and folds blank lines without touching quoted or protected whitespace" do
      html = "<div  title='one \n\n two'>첫째 \t\n \n\t\n둘째 \r\n끝</div>\n<PrE>  a \n\n b </PrE>\t"
      expected = "<div title='one \n\n two'>첫째\n둘째 \r\n끝</div><PrE>  a \n\n b </PrE>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq(expected)
    end

    it "trims runs joined by removed comments before collapsing text and tag whitespace" do
      html = "<p>a \t<!-- drop --> \n\n b</p>\n<a title='<!-- keep -->'  href='/'>x</a>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq("<p>a\n b</p><a title='<!-- keep -->' href='/'>x</a>")
    end

    it "removes HTML comments" do
      html = "<p>Hello</p><!-- this is a comment --><p>World</p>"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should_not contain("<!-- this is a comment -->")
      result.should contain("<p>Hello</p>")
      result.should contain("<p>World</p>")
    end

    it "preserves conditional comments" do
      html = "<p>Hello</p><!--[if IE]><p>IE only</p><![endif]--><p>World</p>"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should contain("<!--[if IE]>")
    end

    it "keeps the content of a downlevel-revealed conditional comment" do
      html = "<!--[if gt IE 8]><!--> <html class=\"no-js\"> <!--<![endif]-->\n<p>x</p>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq("<!--[if gt IE 8]><!--> <html class=\"no-js\"> <!--<![endif]-->\n<p>x</p>")
    end

    it "keeps the closer of a downlevel-revealed conditional comment" do
      # Dropping `<!--<![endif]-->` leaves the `[if !IE]` block open to IE,
      # which then hides the rest of the page.
      html = "<!--[if !IE]><!-->\n<link rel=\"stylesheet\" href=\"a.css\">\n<!--<![endif]-->\n<p>x</p>"
      Hwaro::Utils::HtmlMinifier.minify(html).should contain("<!--<![endif]-->")
    end

    it "treats <!--> as a complete empty comment" do
      Hwaro::Utils::HtmlMinifier.minify("<p>a<!-->b</p><p>c-->d</p>").should eq("<p>ab</p><p>c-->d</p>")
    end

    it "preserves <!-- more --> markers" do
      html = "<p>Intro</p><!-- more --><p>Rest</p>"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should contain("<!-- more -->")
    end

    it "strips surrounding whitespace" do
      html = "  \n  <p>Hello</p>  \n  "
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should eq("<p>Hello</p>")
    end

    it "handles empty string" do
      Hwaro::Utils::HtmlMinifier.minify("").should eq("")
    end

    it "handles whitespace-only content" do
      Hwaro::Utils::HtmlMinifier.minify("   \n\n\n   ").should eq("")
    end

    it "handles html with no minifiable content" do
      html = "<p>Hello World</p>"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should eq("<p>Hello World</p>")
    end

    it "removes multiple comments" do
      html = "<!-- a --><p>Hello</p><!-- b --><p>World</p><!-- c -->"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should_not contain("<!-- a -->")
      result.should_not contain("<!-- b -->")
      result.should_not contain("<!-- c -->")
      result.should contain("<p>Hello</p>")
    end

    it "removes multi-line comments" do
      html = "<p>Hello</p>\n<!--\n  multi\n  line\n  comment\n-->\n<p>World</p>"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should_not contain("multi")
      result.should_not contain("line")
      result.should_not contain("comment")
    end

    it "handles nested comments edge case" do
      html = "<p>A</p><!-- outer <!-- inner --> --><p>B</p>"
      result = Hwaro::Utils::HtmlMinifier.minify(html)
      result.should contain("<p>A</p>")
      result.should contain("<p>B</p>")
    end

    describe "block-level whitespace collapse" do
      it "strips whitespace between two block-level tags" do
        html = "<div>\n  <p>indented</p>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div><p>indented</p></div>")
      end

      it "strips whitespace between adjacent block-level siblings" do
        html = "<p>A</p>\n<p>B</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<p>A</p><p>B</p>")
      end

      it "collapses deeply indented block markup" do
        html = "<html>\n  <head>\n    <title>T</title>\n  </head>\n  <body>\n    <p>Hi</p>\n  </body>\n</html>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<html><head><title>T</title></head><body><p>Hi</p></body></html>")
      end

      it "strips whitespace between adjacent <meta> tags in <head>" do
        html = "<head>\n  <meta charset=\"utf-8\">\n  <meta name=\"x\">\n</head>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<head><meta charset=\"utf-8\"><meta name=\"x\"></head>")
      end
    end

    describe "inline whitespace preservation" do
      it "preserves a single space between adjacent inline siblings" do
        html = "<span>x</span> <span>y</span>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<span>x</span> <span>y</span>")
      end

      it "collapses whitespace runs between inline siblings to a single space" do
        html = "<a>x</a>     <a>y</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a>x</a> <a>y</a>")
      end

      it "collapses newlines between inline siblings to a single space" do
        html = "<a>x</a>\n  <a>y</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a>x</a> <a>y</a>")
      end

      it "strips whitespace when an inline neighbor sits at a block boundary" do
        # Browsers collapse leading/trailing whitespace inside a block
        # parent, so `<p>\n  <span>only</span>\n</p>` and
        # `<p><span>only</span></p>` render identically.
        html = "<p>\n  <span>only</span>\n</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<p><span>only</span></p>")
      end

      it "strips whitespace when an inline closer butts against a block closer" do
        html = "<div>text<a>x</a>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div>text<a>x</a></div>")
      end

      it "strips whitespace when a block opener is followed by an inline child" do
        html = "<li>\n  <a href=\"x\">link</a>\n</li>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<li><a href=\"x\">link</a></li>")
      end

      it "does not collapse whitespace runs in body text" do
        html = "<p>two  spaces</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("two  spaces")
      end

      it "does not introduce whitespace where there was none" do
        html = "<a>x</a><b>y</b>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a>x</a><b>y</b>")
      end
    end

    describe "inline replaced elements (A14)" do
      # iframe/video/audio/canvas (and embed/object) default to
      # display:inline — whitespace adjacent to them is a rendered
      # space and must survive minification.
      it "keeps a space between an inline closer and a video element" do
        html = "<a>x</a>\n<video src=\"v.mp4\"></video>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a>x</a> <video src=\"v.mp4\"></video>")
      end

      it "treats iframe, audio and canvas as inline" do
        Hwaro::Utils::HtmlMinifier.minify("<span>see</span>\n<iframe src=\"x\"></iframe>")
          .should eq("<span>see</span> <iframe src=\"x\"></iframe>")
        Hwaro::Utils::HtmlMinifier.minify("<em>a</em>  <audio controls></audio>")
          .should eq("<em>a</em> <audio controls></audio>")
        Hwaro::Utils::HtmlMinifier.minify("<b>x</b>\n<canvas></canvas>")
          .should eq("<b>x</b> <canvas></canvas>")
      end

      it "treats embed and object as inline" do
        Hwaro::Utils::HtmlMinifier.minify("<em>a</em>\n<embed src=\"x\">")
          .should eq("<em>a</em> <embed src=\"x\">")
        Hwaro::Utils::HtmlMinifier.minify("<em>a</em>\n<object data=\"x\"></object>")
          .should eq("<em>a</em> <object data=\"x\"></object>")
      end

      it "treats picture as inline" do
        # Two images on one line of a paragraph, each wrapped in <picture>
        # by an image render hook: the space between them is visible.
        Hwaro::Utils::HtmlMinifier.minify("<p><picture><img src=\"a.png\"></picture>\n<picture><img src=\"b.png\"></picture></p>")
          .should eq("<p><picture><img src=\"a.png\"></picture> <picture><img src=\"b.png\"></picture></p>")
      end

      it "still strips whitespace between a block neighbour and a video element" do
        html = "<div>\n  <video src=\"v.mp4\"></video>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div><video src=\"v.mp4\"></video></div>")
      end
    end

    describe "hidden elements (script, style, noscript, meta, link, …)" do
      # They render nothing, so the whitespace beside one still separates
      # the inline content around it.
      it "keeps the space between inline siblings around a script" do
        Hwaro::Utils::HtmlMinifier.minify("<p><span>a</span>\n<script>x()</script>\n<span>b</span></p>")
          .should eq("<p><span>a</span> <script>x()</script> <span>b</span></p>")
      end

      it "keeps the space before a noscript between inline siblings" do
        Hwaro::Utils::HtmlMinifier.minify("<p><b>a</b> <noscript><i>n</i></noscript><b>c</b></p>")
          .should eq("<p><b>a</b> <noscript><i>n</i></noscript><b>c</b></p>")
      end

      it "keeps the space around a microdata <meta> between inline siblings" do
        Hwaro::Utils::HtmlMinifier.minify("<p><span itemprop=\"author\">Jane</span>\n<meta itemprop=\"datePublished\" content=\"2024-01-01\">\n<span>wrote</span></p>")
          .should eq("<p><span itemprop=\"author\">Jane</span> <meta itemprop=\"datePublished\" content=\"2024-01-01\"> <span>wrote</span></p>")
      end

      it "keeps the space before a <picture> whose first child is a <source>" do
        Hwaro::Utils::HtmlMinifier.minify("<p>see<picture>\n<source srcset=\"a.webp\" type=\"image/webp\">\n<img src=\"a.jpg\" alt=\"a\">\n</picture>here</p>")
          .should eq("<p>see<picture> <source srcset=\"a.webp\" type=\"image/webp\"> <img src=\"a.jpg\" alt=\"a\"> </picture>here</p>")
      end

      it "keeps the space around a <link> or <track> between inline siblings" do
        Hwaro::Utils::HtmlMinifier.minify("<p><b>a</b> <link rel=\"x\" href=\"y\"> <b>c</b></p>")
          .should eq("<p><b>a</b> <link rel=\"x\" href=\"y\"> <b>c</b></p>")
        Hwaro::Utils::HtmlMinifier.minify("<p><b>a</b> <track src=\"t.vtt\"/><b>c</b></p>")
          .should eq("<p><b>a</b> <track src=\"t.vtt\"/><b>c</b></p>")
      end

      # The whitespace between two hidden tokens used to be stripped
      # unconditionally, so when it was the only gap between the words
      # around the run they joined ("ab").
      it "keeps the only space between inline content around a run of hidden tokens" do
        Hwaro::Utils::HtmlMinifier.minify("<p>a<script>x()</script>\n<script>y()</script>b</p>")
          .should eq("<p>a<script>x()</script> <script>y()</script>b</p>")
        Hwaro::Utils::HtmlMinifier.minify("<p><b>a</b><meta itemprop=\"x\" content=\"1\">\n<meta itemprop=\"y\" content=\"2\"><b>c</b></p>")
          .should eq("<p><b>a</b><meta itemprop=\"x\" content=\"1\"> <meta itemprop=\"y\" content=\"2\"><b>c</b></p>")
        Hwaro::Utils::HtmlMinifier.minify("<p>a<style>i{}</style> <link rel=\"x\" href=\"y\"> <script>z()</script>b</p>")
          .should eq("<p>a<style>i{}</style> <link rel=\"x\" href=\"y\"><script>z()</script>b</p>")
      end

      it "decides a hidden run the same way in the regex fallback" do
        # A non-ASCII tag name between two tokens sends the whole page
        # through the regex version of the whitespace pass.
        Hwaro::Utils::HtmlMinifier.minify("<x-é>q</x-é>\n<p>a<script>x()</script>\n<script>y()</script>b</p>\n<div>\n<script>z()</script>\n<script>w()</script>\n</div>")
          .should eq("<x-é>q</x-é><p>a<script>x()</script> <script>y()</script>b</p><div><script>z()</script><script>w()</script></div>")
      end

      it "strips the space in a hidden run that already has one, or touches a block" do
        Hwaro::Utils::HtmlMinifier.minify("<p>a <script>x()</script> <script>y()</script>b</p>")
          .should eq("<p>a <script>x()</script><script>y()</script>b</p>")
        Hwaro::Utils::HtmlMinifier.minify("<div><p>a</p><script>x()</script> <script>y()</script>b</div>")
          .should eq("<div><p>a</p><script>x()</script><script>y()</script>b</div>")
        Hwaro::Utils::HtmlMinifier.minify("<div>a<script>x()</script> <script>y()</script></div>")
          .should eq("<div>a<script>x()</script><script>y()</script></div>")
      end

      it "still strips whitespace between two hidden void elements" do
        Hwaro::Utils::HtmlMinifier.minify("<head>\n<base href=\"/\">\n<link rel=\"a\" href=\"b\">\n<meta name=\"x\">\n<script src=\"a.js\"></script>\n</head>")
          .should eq("<head><base href=\"/\"><link rel=\"a\" href=\"b\"><meta name=\"x\"><script src=\"a.js\"></script></head>")
      end

      it "still strips whitespace between hidden and block neighbours" do
        html = "<head>\n  <meta charset=\"utf-8\">\n  <style>a{}</style>\n  <script src=\"a.js\"></script>\n  <script src=\"b.js\"></script>\n</head>\n<body>\n<script>x()</script>\n<div>y</div>\n</body>"
        Hwaro::Utils::HtmlMinifier.minify(html)
          .should eq("<head><meta charset=\"utf-8\"><style>a{}</style><script src=\"a.js\"></script><script src=\"b.js\"></script></head><body><script>x()</script><div>y</div></body>")
      end
    end

    describe "protected blocks (whitespace-sensitive elements)" do
      it "preserves content inside <pre><code> unchanged" do
        html = "<pre><code>  line1\n    line2\n  line3</code></pre>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("  line1\n    line2\n  line3")
      end

      it "preserves inline <code> whitespace exactly" do
        html = "<p>Use <code>two   spaces</code> here</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<code>two   spaces</code>")
      end

      it "preserves <textarea> content as-is" do
        html = "<form>\n  <textarea>line 1\n  line 2\nline 3</textarea>\n</form>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<textarea>line 1\n  line 2\nline 3</textarea>")
      end

      it "preserves <script> body unchanged" do
        html = "<head>\n  <script>\n    if (a < b) {\n      foo();\n    }\n  </script>\n</head>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("if (a < b) {\n      foo();\n    }")
      end

      it "preserves <style> body unchanged" do
        html = "<head><style>\n  .x {\n    color: red;\n  }\n</style></head>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain(".x {\n    color: red;\n  }")
      end

      it "preserves <svg> subtree unchanged" do
        html = "<div>\n  <svg width=\"10\">\n    <text x=\"0\" y=\"0\">hi</text>\n  </svg>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<svg width=\"10\">\n    <text x=\"0\" y=\"0\">hi</text>\n  </svg>")
      end

      it "does not pair an opening <pre> with a different protected closer" do
        # Regression: prior alternation-based regex could match
        # `<pre>...</script>` across a mix of protected tags. With per-tag
        # passes each tag's content is captured independently.
        html = "<pre>first</pre>\n<script>second</script>\n<pre>third</pre>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<pre>first</pre>")
        result.should contain("<script>second</script>")
        result.should contain("<pre>third</pre>")
      end

      it "does not mistake a custom element for a protected tag" do
        # `<pre-view>` is an inline custom element, not <pre>: the space
        # before it is visible and must survive.
        html = "<p><b>a</b> <pre-view>x</pre-view></p>\n<pre>y</pre>"
        Hwaro::Utils::HtmlMinifier.minify(html)
          .should eq("<p><b>a</b> <pre-view>x</pre-view></p><pre>y</pre>")
      end

      it "ignores protected tag openers in a removable HTML comment" do
        html = "<!-- <pre> is a tag -->\n<p>Keep this</p>\n<pre>x\n\ny</pre>\n<!-- footer -->\n<p>and this</p>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("<p>Keep this</p><pre>x\n\ny</pre><p>and this</p>")
      end

      it "preserves ordinary comments within protected elements and blocks within conditional comments" do
        html = "<pre>one\n\n<!-- <code> note -->\n\ntwo</pre><!--[if IE]><pre>ie\n\nonly</pre><![endif]-->"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(html)
      end

      it "ignores a protected closing tag inside a comment in a protected block" do
        html = "<pre>one\n\n<!-- </pre> note -->\n\ntwo\n\n</pre>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(html)
      end

      it "ignores comment delimiters in raw text and quoted attributes while finding real comments" do
        script = %(<script>const open = "<!--";\n\nconst close = "-->";</script>)
        paragraph = %(<p data-comment="<!--">Keep this</p>)
        html = %(#{script}#{paragraph}<!-- <pre> in a comment --><pre>x\n\ny</pre><!-- footer -->)
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("#{script}#{paragraph}<pre>x\n\ny</pre>")
      end

      it "preserves SVG comments and CDATA while finding later HTML comments" do
        svg = %(<svg><!-- keep --><style><![CDATA[.x::after { content: "</style><script><!--"; }]]></style><text>x\n\ny</text></svg>)
        html = %(#{svg}<!-- <pre> in a comment --><p>Keep this</p><pre>z\n\nw</pre><!-- footer -->)
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("#{svg}<p>Keep this</p><pre>z\n\nw</pre>")
      end

      it "does not let a literal <script> string inside <style> derail extraction" do
        # The style opens first, so its body is one block and the
        # `<script>` text inside it is never paired with a real
        # `</script>` elsewhere.
        html = "<style>p::before { content: \"<script>\" }</style>\n<p>hi</p>\n<script>real()</script>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<style>p::before { content: \"<script>\" }</style>")
        result.should contain("<script>real()</script>")
        result.should contain("<p>hi</p>")
      end

      it "does not pair a '<pre' string inside a script with a later real </pre>" do
        # Each protected tag used to be extracted in its own pass, `pre`
        # first: the `'<pre'` in the script opened a block that ran to the
        # code block's `</pre>`, taking the script's own `</script>` with it,
        # and the script source before the string was minified as markup.
        script = "<script>\nconst tpl = `\n  <p>a</p>\n\n  <p>b</p>  \n`;\nif (html.startsWith('<pre')) wrap();\n</script>"
        html = "<div>#{script}</div>\n<p>Code:</p>\n<pre><code>x = 1\n\ny = 2</code></pre>"
        Hwaro::Utils::HtmlMinifier.minify(html)
          .should eq("<div>#{script}</div><p>Code:</p><pre><code>x = 1\n\ny = 2</code></pre>")
      end

      it "does not pair a '<textarea' string inside a style with a later real </textarea>" do
        style = "<style>\n.note::before { content: \"<textarea\" }\n\n.a  .b { color: red }\n</style>"
        html = "#{style}\n<form><textarea>a\n\n b </textarea></form>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("#{style}<form><textarea>a\n\n b </textarea></form>")
      end

      it "preserves XML comments inside <svg>" do
        html = "<div>\n  <svg><!-- generator note --><circle/></svg>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<!-- generator note -->")
      end

      it "cleans template-induced whitespace inside pre/code" do
        # The protection covers <pre> first, so its content is opaque
        # afterward. Whitespace inside the <code> alone (without a
        # surrounding <pre>) is preserved verbatim too.
        html = "<pre><code>x\n  y</code></pre>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("x\n  y")
      end

      it "strips whitespace between a block tag and a protected-block sibling" do
        # <pre> is whitespace-sensitive (protected) AND a block element.
        # Indentation between an outer block and a <pre> placeholder
        # should be removed since <pre>'s body is opaque and both
        # neighbours are block.
        html = "<div>\n  <pre>x</pre>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div><pre>x</pre></div>")
      end

      it "keeps one space between two inline protected siblings" do
        # <code> placeholders are inline. Two inline neighbours keep a
        # single space.
        html = "<p><code>a</code>   <code>b</code></p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<p><code>a</code> <code>b</code></p>")
      end

      it "strips whitespace between an inline tag and an inline protected sibling at a block boundary" do
        # `<button>` (inline) wraps an `<svg>` (inline, protected). The
        # surrounding `<div>` is block, so whitespace between `<div>`
        # and `<button>` collapses; whitespace inside `<button>`
        # around the `<svg>` stays one space (inline neighbours).
        html = "<div>\n  <button>\n    <svg><path/></svg>\n    label\n  </button>\n</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should contain("<div><button>")
        result.should contain("<svg><path/></svg>")
        result.should_not contain("\n  <button")
      end

      it "scrubs a counterfeit preserve token's NUL delimiters on entry" do
        # This is a NUL-SCRUB assertion, not a guard assertion: minify() strips
        # every NUL before extraction, so the forged sentinel is inert literal
        # text by the time restore runs and neither the to_i? nor the bounds
        # branch is reached. (Asserting otherwise here is what let a mutation
        # delete both guards with the whole file still green — the guards are
        # pinned directly, in ".restore_sensitive_blocks" below.)
        html = "<pre>real</pre><p>\u{0}HW_HTML_PB_999\u{0}</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<pre>real</pre><p>HW_HTML_PB_999</p>")
        result.should_not contain("\u{0}")
      end

      it "scrubs the NUL delimiters of an index that would overflow Int32" do
        # Same: what this pins is that minification completes and emits the
        # digits as inert text, with the delimiters gone.
        html = "<pre>real</pre><p>\u{0}HW_HTML_PB_99999999999999999999\u{0}</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<pre>real</pre><p>HW_HTML_PB_99999999999999999999</p>")
      end

      it "emits the same bytes with and without minification for a NUL-bearing page" do
        # The scrub used to live only inside minify(), so `hwaro build` wrote
        # the raw NUL while `hwaro build --minify` dropped it — an optional
        # whitespace pass silently changing author-controlled page content.
        # scrub_nul is now applied by the render phase on both paths.
        html = "<p>a\u{0}b</p>"
        Hwaro::Utils::HtmlMinifier.scrub_nul(html).should eq("<p>ab</p>")
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(Hwaro::Utils::HtmlMinifier.scrub_nul(html))
      end
    end

    # Counterfeit-token guards, pinned directly. They are unreachable through
    # `minify` (its NUL scrub defuses any forged sentinel first), so driving
    # them through the public entry point tests nothing — a mutation deleting
    # both `to_i?` and the bounds check kept all 65 examples of this file green.
    describe ".restore_sensitive_blocks" do
      it "leaves an out-of-range token untouched instead of indexing past the array" do
        html = "<p>\u{0}HW_HTML_PB_999\u{0}</p>"
        result = Hwaro::Utils::HtmlMinifier.restore_sensitive_blocks(html, ["<pre>real</pre>"])
        result.should eq(html)
      end

      it "leaves a token whose index overflows Int32 untouched instead of raising" do
        # `$1.to_i` would raise ArgumentError here and abort the page.
        html = "<p>\u{0}HW_HTML_PB_99999999999999999999\u{0}</p>"
        result = Hwaro::Utils::HtmlMinifier.restore_sensitive_blocks(html, ["<pre>real</pre>"])
        result.should eq(html)
      end

      it "restores a real token" do
        # Control: the guards must not break the substitution they wrap.
        result = Hwaro::Utils::HtmlMinifier.restore_sensitive_blocks(
          "<p>\u{0}HW_HTML_PB_0\u{0}</p>", ["<pre>real</pre>"]
        )
        result.should eq("<p><pre>real</pre></p>")
      end

      it "terminates on a self-referential token instead of growing forever" do
        # The pass cap is the second layer behind the NUL scrub: a preserved
        # block that expands to a token pointing back at itself would otherwise
        # add one copy per pass and never reach a fixed point.
        result = Hwaro::Utils::HtmlMinifier.restore_sensitive_blocks(
          "<p>\u{0}HW_HTML_PB_0\u{0}</p>", ["x\u{0}HW_HTML_PB_0\u{0}"]
        )
        result.size.should be < 200
      end
    end

    describe "edge cases" do
      it "treats uppercase tag names the same as lowercase" do
        html = "<DIV>\n  <P>hi</P>\n</DIV>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<DIV><P>hi</P></DIV>")
      end

      # The byte-level passes defer to the Unicode-aware regex rules here:
      # KELVIN SIGN downcases to `k` (so the name is `blockquote`, a block
      # tag, or `link`, a hidden one) and LONG S matches `s`
      # case-insensitively (so the tag is protected).
      it "classifies a tag name with a non-ASCII letter by its Unicode downcase" do
        html = "<b>x</b>\n<blocKquote>\n<b>y</b>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("<b>x</b><blocKquote><b>y</b>")
        html = "<b>x</b>\n<linK rel=\"a\">\n<b>y</b>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("<b>x</b> <linK rel=\"a\"> <b>y</b>")
      end

      it "protects a script tag spelled with LONG S" do
        html = "<b>x</b>\n<ſcript>a  b</script>\n<b>y</b>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("<b>x</b> <ſcript>a  b</script> <b>y</b>")
      end

      it "collapses whitespace around self-closing void elements between blocks" do
        html = "<head>\n  <meta charset=\"utf-8\"/>\n  <link rel=\"icon\" href=\"x\"/>\n</head>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<head><meta charset=\"utf-8\"/><link rel=\"icon\" href=\"x\"/></head>")
      end

      it "preserves DOCTYPE and collapses whitespace before <html>" do
        html = "<!doctype html>\n<html>\n  <head></head>\n</html>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should start_with("<!doctype html>")
        result.should contain("<html><head></head></html>")
      end
    end

    describe "intra-tag whitespace collapse" do
      it "collapses runs of whitespace between attributes to a single space" do
        html = "<a   href=\"/x\"   class=\"y\">link</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a href=\"/x\" class=\"y\">link</a>")
      end

      it "strips trailing whitespace before the closing >" do
        html = "<a href=\"/x\"   >link</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a href=\"/x\">link</a>")
      end

      it "collapses multi-line attribute lists on a normal tag" do
        html = "<a\n  href=\"/x\"\n  class=\"y\"\n  data-x=\"1\"\n>link</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a href=\"/x\" class=\"y\" data-x=\"1\">link</a>")
      end

      it "preserves whitespace inside quoted attribute values" do
        html = "<a title=\"two  spaces\"   class=\"y\">link</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a title=\"two  spaces\" class=\"y\">link</a>")
      end

      it "preserves single-quoted attribute values verbatim" do
        html = "<a data-x='hello  world'   data-y='1'>x</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a data-x='hello  world' data-y='1'>x</a>")
      end

      it "handles tags with no attributes unchanged" do
        html = "<div><p>x</p></div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div><p>x</p></div>")
      end

      it "does not touch text content between tags" do
        html = "<p>two  spaces  and  more</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<p>two  spaces  and  more</p>")
      end

      it "leaves DOCTYPE unchanged" do
        html = "<!DOCTYPE html><html><head></head></html>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should start_with("<!DOCTYPE html>")
      end

      it "handles tags containing > inside a quoted attribute value" do
        html = "<a title=\"x > y\"   class=\"z\">link</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a title=\"x > y\" class=\"z\">link</a>")
      end

      it "collapses whitespace before /> on void elements" do
        html = "<meta charset=\"utf-8\"   />"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<meta charset=\"utf-8\"/>")
      end

      it "preserves UTF-8 in attribute values when stripping space before />" do
        # Regression: a prior implementation used char-indexed
        # `body[0, body.bytesize - 2]` to drop the trailing ` /`,
        # which over-ran the string for multi-byte UTF-8 and left
        # a stray `/` in the output.
        html = "<img alt=\"안녕 세계\"   />"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<img alt=\"안녕 세계\"/>")
      end

      it "preserves UTF-8 in attribute values when collapsing inter-attribute whitespace" do
        html = "<a   title=\"안녕\"   class=\"y\">x</a>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<a title=\"안녕\" class=\"y\">x</a>")
      end
    end

    describe "non-breaking and other Unicode spaces" do
      # `\s` under PCRE2's UCP flag (which Crystal enables) matches U+00A0
      # and friends, so the inter-token pass used to treat rendered `&nbsp;`
      # text as collapsible layout whitespace.
      it "keeps a non-breaking space between inline siblings" do
        html = "<em>a</em>\u{00A0}<em>b</em>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(html)
      end

      it "keeps a non-breaking space between block siblings" do
        html = "<p>a</p>\u{00A0}<p>b</p>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(html)
      end

      it "keeps an ideographic space between tags" do
        html = "<p>a</p>\u{3000}<p>b</p>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(html)
      end

      it "still collapses ASCII whitespace next to a non-breaking space" do
        html = "<p>a</p>\n<p>b</p>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq("<p>a</p><p>b</p>")
      end
    end

    describe "trailing and blank-line whitespace" do
      it "strips trailing spaces from each line" do
        html = "<div>A</div>   \n<div>B</div>\t\t\n<div>C</div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div>A</div><div>B</div><div>C</div>")
      end

      it "collapses runs of blank lines" do
        html = "<p>A</p>\n\n\n\n<p>B</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<p>A</p><p>B</p>")
      end

      # Regression: the blank-line collapse was a regex over the whole
      # document, so a quoted value lost its empty lines — a copy button's
      # `data-copy` payload, a multi-paragraph `content="…"`.
      it "keeps blank lines inside quoted attribute values" do
        html = "<button data-copy=\"one\n\nthree\">c</button>\n<p title='a\n\n\nb'>x\n\n\ny</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<button data-copy=\"one\n\nthree\">c</button><p title='a\n\n\nb'>x\ny</p>")
      end

      # Regression: the between-tags collapse matched tag-shaped text INSIDE
      # a quoted value, so an HTML snippet held in an attribute (a copy
      # button's payload, a popover's content) lost its whitespace.
      it "leaves tag-shaped text inside quoted attribute values alone" do
        html = "<button data-snippet='<div>\n  <p>hi</p>\n</div>'>c</button>\n<p data-x=\"<b>a</b>\n<i>b</i>\">x</p>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq(html.sub("</button>\n<p", "</button><p"))
        # A quote opens a value only after `=`: an apostrophe in an unquoted
        # value is no value, and the markup after it still collapses.
        Hwaro::Utils::HtmlMinifier.minify("<img alt=Bob's src=x.png>\n<p>a</p>\n<p>it's</p>").should eq("<img alt=Bob's src=x.png><p>a</p><p>it's</p>")
      end
    end

    describe "forged protected-block placeholders" do
      # The protected-block sentinels are `\x00`-delimited on the assumption
      # that NUL never reaches the rendered page. It does: a NUL inside a
      # data-file value (data/*.json, data/*.yml) is emitted verbatim by the
      # template, so author-controlled text can forge a real token.
      it "does not expand a forged token into a preserved block" do
        html = "<div>\u0000HW_HTML_PB_0\u0000</div><script>x</script>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        # Previously the forged token was indistinguishable from the sentinel
        # minted for the <script>, so the restore pass injected a second copy
        # of the script into the <div>.
        result.should eq("<div>HW_HTML_PB_0</div><script>x</script>")
      end

      it "terminates when a forged token names the block that contains it" do
        # NOTE: on the unfixed minifier this call never returns — restoring
        # index 0 re-emits the token, so each pass wraps another <script>
        # around it and the fixed-point loop grows the string forever.
        html = "<script>\u0000HW_HTML_PB_0\u0000</script>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<script>HW_HTML_PB_0</script>")
      end

      it "keeps a protected block quoted inside another one intact" do
        # The script opens first, so its body (with the `<style>` string) is
        # one block; nothing inside it is extracted separately.
        html = "<div> <script>var x = \"<style>body{}</style>\";</script> </div>"
        result = Hwaro::Utils::HtmlMinifier.minify(html)
        result.should eq("<div><script>var x = \"<style>body{}</style>\";</script></div>")
      end
    end

    # Regression: every quote in a tag toggled the quoted state, so the
    # apostrophe of an unquoted `alt=Bob's` paired with the next apostrophe
    # in the page; the "tag" ran on over the following markup, and the real
    # quoted values in it lost their inner whitespace.
    it "reads an apostrophe in an unquoted attribute value as part of the value" do
      html = "<p><img src=a.png alt=Bob's>\n<a title='x > y'  data-x=\"a  b\">link</a></p>"
      Hwaro::Utils::HtmlMinifier.minify(html)
        .should eq("<p><img src=a.png alt=Bob's> <a title='x > y' data-x=\"a  b\">link</a></p>")
      html = "<span title=it's\n  class=x>a</span>\n<span data-q='a  b'>c</span>"
      Hwaro::Utils::HtmlMinifier.minify(html)
        .should eq("<span title=it's class=x>a</span> <span data-q='a  b'>c</span>")
    end

    it "still opens a quoted value after = and whitespace" do
      html = "<a title =  'x  >  y'   href=\"/z\">w</a>"
      Hwaro::Utils::HtmlMinifier.minify(html).should eq("<a title = 'x  >  y' href=\"/z\">w</a>")
    end

    # Regression: ` />` after an UNQUOTED attribute value was tightened to
    # `/>`, which makes the slash part of the value — `href=/favicon.ico/`
    # (a 404) and `content=width=device-width/`.
    it "keeps the space before a self-closing slash after an unquoted value" do
      Hwaro::Utils::HtmlMinifier.minify("<link rel=icon href=/favicon.ico />").should eq("<link rel=icon href=/favicon.ico />")
      Hwaro::Utils::HtmlMinifier.minify("<img src=a.png alt=x />").should eq("<img src=a.png alt=x />")
      Hwaro::Utils::HtmlMinifier.minify("<img alt=\"a b\" />").should eq("<img alt=\"a b\"/>")
      Hwaro::Utils::HtmlMinifier.minify("<input disabled />").should eq("<input disabled/>")
      Hwaro::Utils::HtmlMinifier.minify("<br />").should eq("<br/>")
    end

    # Regression: whether the value before ` /` was quoted was read from its
    # last character, so an unquoted value ending in a quote char
    # (`alt=x''`, `href=/a/b'`) counted as quoted and the slash joined it.
    it "keeps the space before a self-closing slash after an unquoted value ending in a quote" do
      Hwaro::Utils::HtmlMinifier.minify("<img src=a.png alt=x' />").should eq("<img src=a.png alt=x' />")
      Hwaro::Utils::HtmlMinifier.minify("<a href=/a/b' />").should eq("<a href=/a/b' />")
      Hwaro::Utils::HtmlMinifier.minify("<img alt=x'' />").should eq("<img alt=x'' />")
      Hwaro::Utils::HtmlMinifier.minify("<img alt=x\"  />").should eq("<img alt=x\" />")
      # A quoted value holding `=` and spaces is still ended by its quote.
      Hwaro::Utils::HtmlMinifier.minify("<img alt=\"a b=c\"  />").should eq("<img alt=\"a b=c\"/>")
      Hwaro::Utils::HtmlMinifier.minify("<img title='k=v x' alt=y  />").should eq("<img title='k=v x' alt=y />")
      Hwaro::Utils::HtmlMinifier.minify("<img alt='x' \n />").should eq("<img alt='x'/>")
    end

    # Regression: the comment and trailing-space passes were plain regexes
    # over the whole document, so they also rewrote attribute values — a
    # `<!-- … -->` inside a value was deleted and a multi-line value lost
    # the spaces that ended its lines.
    it "leaves comments and line-final spaces inside attribute values alone" do
      Hwaro::Utils::HtmlMinifier.minify("<div data-x=\"<!-- keep -->\">y</div>").should eq("<div data-x=\"<!-- keep -->\">y</div>")
      Hwaro::Utils::HtmlMinifier.minify("<div title=\"one  \n two\">x</div>").should eq("<div title=\"one  \n two\">x</div>")
      # Text keeps the old behaviour.
      Hwaro::Utils::HtmlMinifier.minify("<p>a <!-- c --> b  \nc</p>").should eq("<p>a  b\nc</p>")
      Hwaro::Utils::HtmlMinifier.minify("<p>x</p><!-- more --><p>y</p>").should eq("<p>x</p><!-- more --><p>y</p>")
    end

    # Regression: the kept-comment test decoded a fixed 64-byte window after
    # `<!--`, which ran past a short comment and could cut a multi-byte UTF-8
    # character in half; PCRE2 then raised "UTF-8 error" and the whole
    # `--minify` build failed.
    it "drops a comment followed by multi-byte text without raising" do
      korean = Hwaro::Utils::HtmlMinifier.minify("<!-- note -->\n<p>한국어 문서입니다. 빠른 빌드와 작은 출력</p>")
      korean.should eq("<p>한국어 문서입니다. 빠른 빌드와 작은 출력</p>")
      em = "<p>Released 2026-09-23: faster builds, smaller output \u2014 and more.</p>"
      Hwaro::Utils::HtmlMinifier.minify("<!-- nav -->\n#{em}").should eq(em)
      # Every cut position of a 3-byte run inside the old 64-byte window.
      (0..8).each do |pad|
        html = "<p>#{"a" * pad}<!--x-->#{"가나다라마바사아자차카타파하" * 4}</p>"
        Hwaro::Utils::HtmlMinifier.minify(html).should eq(html.sub("<!--x-->", ""))
      end
      # The kept comments are still kept, next to multi-byte text too.
      Hwaro::Utils::HtmlMinifier.minify("<p>a</p><!--  more \t--><p>한</p>").should eq("<p>a</p><!--  more \t--><p>한</p>")
      Hwaro::Utils::HtmlMinifier.minify("<p>a</p><!-- more x --><p>한</p>").should eq("<p>a</p><p>한</p>")
      Hwaro::Utils::HtmlMinifier.minify("<!--[if IE]>한<![endif]--><!--#include x-->").should eq("<!--[if IE]>한<![endif]--><!--#include x-->")
    end
  end
end

describe Hwaro::Utils::HtmlMinifier do
  it "preserves comment-like text in title and iframe elements" do
    html = "<title>Guide <!-- example --> 2026</title><iframe><!-- text --></iframe>"
    Hwaro::Utils::HtmlMinifier.minify(html).should eq(html)
  end

  it "protects the complete outer element through nested tags and literal closing tags" do
    [
      "<svg><svg></svg><text>one  \n\ntwo</text></svg>",
      "<code><code>foo</code>  \n\nbar</code>",
      %(<pre><span title="</pre>">one  \n\ntwo</span></pre>),
      %(<pre><script>const x="</pre>";</script>one  \n\ntwo</pre>),
      "<svg><svg/><text><![CDATA[</svg>]]>one  \n\ntwo</text></svg>",
    ].each do |html|
      Hwaro::Utils::HtmlMinifier.minify("#{html}<!-- drop -->").should eq(html)
    end
  end
end
