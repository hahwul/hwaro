require "../../spec_helper"
require "../../support/build_helper"
require "xml"

# Page text and data that reached the output as markup or template source.

private def event_handlers(html : String) : Array(String)
  XML.parse_html("<body>#{html}</body>").xpath_nodes("//*").flat_map do |node|
    node.attributes.compact_map { |attr| "#{node.name}[#{attr.name}]" if attr.name.starts_with?("on") }
  end
end

private def live_images(markdown : String) : Int32
  html = Hwaro::Processor::Markdown.render(markdown)[0]
  XML.parse_html("<body>#{html}</body>").xpath_nodes("//img|//a[starts-with(@href,'javascript:')]").size
end

describe "inline Markdown in tables, footnotes and definition lists" do
  inline = Hwaro::Content::Processors::InlineMarkdown

  it "never reads a generated tag's attributes as Markdown again" do
    {
      %(![a](x "[b](onerror=alert(1)//)")),
      %([x](http://a "<http://a/onmouseover=alert(3)//>")),
      %(![a](x "[b](<\tonerror=alert(1)\tx=>)")),
      "![[]()](on)",
      "![]([<](on))",
      "[_](![](onerror=alert(1)))",
      "<http://a![x](onerror=1)>",
    }.each do |text|
      html = inline.render(text)
      event_handlers(html).should be_empty, "#{text} => #{html}"
      html.should_not match(/="[^"]*<(?:a|img)\b/)
    end
  end

  it "keeps the text of a link or image inside a title or destination" do
    inline.render(%(![a](x "[b](c)"))).should eq(%(<img src="x" alt="a" title="[b](c)">))
    inline.render(%([x](y "<http://z>"))).should eq(%(<a href="y" title="&lt;http://z&gt;">x</a>))
    inline.render("[_](![](on))").should eq(%(<a href="![](on)">_</a>))
    inline.render(%([![a](b "c"){width=10 height=20}](d "e"))).should eq(%(<a href="d" title="e"><img src="b" alt="a" title="c" width="10" height="20"></a>))
  end

  it "escapes a shortcode placeholder inside an autolink" do
    html = inline.render("<http://a<!--HWARO-SHORTCODE-PLACEHOLDER-0-->>")
    html.should_not contain("<!--HWARO-SHORTCODE-PLACEHOLDER-0-->")
  end
end

describe "shortcodes called from a layout" do
  config = BASIC_CONFIG + "\n[markdown]\nsafe = true\n"

  it "prints template syntax from front matter and data files as text" do
    front = <<-TOML
      +++
      title = '{{ 7*7 }} {{ env(name=page.extra.n) }} {{ page.extra.h | safe }} {'
      [extra]
      n = "HWARO_SPEC_CANARY"
      h = "<img src=x onerror=alert(1)>"
      f = "config.toml"
      v = '{{ load_data(path=page.extra.f) }}'
      p = '% if %} {#'
      +++
      Body
      TOML
    ENV["HWARO_SPEC_CANARY"] = "s3cret"
    build_site(config, {"p.md" => front}, {
      "page.html"            => "A{{ card() }}\nB{{ lead() }}\n{{ content }}",
      "shortcodes/card.html" => "<b>{{ page.title }}</b>|{{ page.extra.v }}|{{ site.data.d.k }}",
      "shortcodes/lead.html" => "{{ page.extra.p }}",
    }, data_files: {"d.json" => %({"k": "{{ env(name=page.extra.n) }}"})}) do
      html = File.read("public/p/index.html")
      html.should contain("A<b>{{ 7*7 }} {{ env(name=page.extra.n) }} {{ page.extra.h | safe }} {</b>|{{ load_data(path=page.extra.f) }}|{{ env(name=page.extra.n) }}")
      html.should contain("B% if %} {#")
      html.should_not contain("s3cret")
      html.should_not contain("onerror")
    end
  ensure
    ENV.delete("HWARO_SPEC_CANARY")
  end

  it "joins a brace of the layout and a brace of the page into no tag" do
    ENV["HWARO_SPEC_CANARY"] = "s3cret"
    page = "+++\ntitle = \"T\"\n[extra]\nn = \"HWARO_SPEC_CANARY\"\nv = '{ env(name=page.extra.n) }}'\nw = '% if true %}x{% endif %}'\n+++\nBody\n"
    build_site(BASIC_CONFIG, {"p.md" => page}, {
      "page.html"         => ".a{{{ v() }}\n.b{{{ w() }}\n.c{ {{ v() }}",
      "shortcodes/v.html" => "{{ page.extra.v }}",
      "shortcodes/w.html" => "{{ page.extra.w }}",
    }) do
      html = File.read("public/p/index.html")
      html.should contain(".a{{ env(name=page.extra.n) }}\n.b{% if true %}x{% endif %}\n.c{ { env(name=page.extra.n) }}")
      html.should_not contain("s3cret")
    end
  ensure
    ENV.delete("HWARO_SPEC_CANARY")
  end

  it "still compiles what the layout wrote in the call's arguments and body" do
    layout = <<-HTML
      {% note(t="{{ page.title }}") %}<i>{{ content }}</i>{% if page.title %}yes{% endif %}{{ "q" | upper }}{% note(t="in") %}{{ page.title }}{% end %}{% end %}
      {% for i in [1, 2] %}{% note(t="n") %}[{{ i }}]{% end %}{% endfor %}
      {{ js() }}
      HTML
    build_site(BASIC_CONFIG, {"p.md" => "+++\ntitle = \"{{ 1 }}\"\n+++\nBody {{ 2 }}\n"}, {
      "page.html"            => layout,
      "shortcodes/note.html" => %(<div title="{{ t }}">{{ body }}</div>),
      "shortcodes/js.html"   => %(<script>var a={"b":{"c":1}}</script>),
    }) do
      html = File.read("public/p/index.html")
      html.should contain(%(<div title="{{ 1 }}"><i><p>Body {{ 2 }}</p>\n</i>yesQ<div title="in">{{ 1 }}</div></div>))
      html.should contain(%(<div title="n">[1]</div><div title="n">[2]</div>))
      html.should contain(%(<script>var a={"b":{"c":1}}</script>))
    end
  end
end

describe "text imported from WordPress HTML" do
  convert = ->(html : String) { Hwaro::Services::Importers::HtmlToMarkdown.convert(html) }

  it "keeps escaped sample code inert wherever its <pre> sits" do
    sample = "&lt;img src=x onerror=alert(1)&gt;"
    {
      "Example:<pre>#{sample}</pre>",
      "<table><tr><td>h</td></tr><tr><td><pre>#{sample}</pre></td></tr></table>",
      "<ul><li>step<pre>a\n\n#{sample}</pre></li></ul>",
      "<ul><li><pre>a\n#{sample}</pre></li></ul>",
      "<ol><li>x</li><li>y<pre>#{sample}</pre>z</li></ol>",
      "<ul><li>a<ol><li>b<pre>c\n\n#{sample}</pre></li></ol></li></ul>",
      "<blockquote><p>q</p><pre>a\n\n#{sample}</pre>r</blockquote>",
      "<h2>t<pre>a\n#{sample}</pre></h2>",
      "<p>use <code>a\n\n#{sample}</code></p>",
      "<pre>a</pre> <pre>#{sample}</pre>b<pre>#{sample}</pre>",
    }.each { |html| live_images(convert.call(html)).should eq(0), "#{html}\n=>\n#{convert.call(html)}" }
  end

  it "keeps typed template syntax, sample code and entities as text" do
    sample = "&lt;img src=x onerror=alert(1)&gt;"
    {
      "<h2>&amp;lt;img src=x onerror=alert(1)&gt;<pre></pre></h2>",
      "<table><tr><td>h</td></tr><tr><td>&lt;img src=x onerror=alert(1)&gt;<pre></pre></td></tr></table>",
      "<p>&#92;<code>#{sample}</code> &#96;<code>#{sample}</code></p>",
      "<p>- typed</p><ul><li>&gt; x<pre>#{sample}\n\nb</pre></li></ul>",
      "<p>&#126;&#126;&#126;</p><pre>#{sample}</pre>",
      "<p><code>#{sample}</code><code>`</code><code>#{sample}</code></p>",
    }.each { |html| live_images(convert.call(html)).should eq(0), "#{html}\n=>\n#{convert.call(html)}" }

    posts = {
      "prose"   => "<p>{{ include_code(\"config.toml\") }} {% if x %} {# c #}</p>",
      "alt"     => %(<p><img src="/a.png" alt="{{ include_code('config.toml') }}"></p>),
      "code"    => "<p>&#96; <code>{{ include_code(\"config.toml\") }}</code></p>",
      "list"    => "<ul><li><pre>{{ include_code(\"config.toml\") }}\n\n{{ include_code(\"config.toml\") }}</pre></li></ul>",
      "table"   => "<table><tr><td>a &#96; b</td><td><code>{{ include_code(\"config.toml\") }}</code></td></tr></table>",
      "heading" => "<h2>x<pre>{{ include_code(\"config.toml\") }}</pre></h2>",
      "both"    => "<ul><li><blockquote><pre>{{ include_code(\"config.toml\") }}</pre></blockquote></li></ul>",
      "quote"   => "<blockquote><pre>{{ include_code(\"config.toml\") }}</pre></blockquote>",
    }.to_h { |name, html| {"#{name}.md", "+++\ntitle = \"t\"\n+++\n#{convert.call(html)}\n"} }
    build_site("#{BASIC_CONFIG}\n# IMPORT-CANARY\n", posts, {"page.html" => "{{ content }}"}) do
      posts.each_key do |name|
        html = File.read("public/#{name.rchop(".md")}/index.html")
        html.should contain("include_code("), name
        html.should_not contain("IMPORT-CANARY"), name
      end
    end
  end

  it "takes each code element out whole, however its end is spelled" do
    sample = "&lt;img src=x onerror=alert(1)&gt;"
    {
      "<p><pre>`</pre > <code>#{sample}</code></p>",
      "<pre>```<pre><code>#{sample}</code></pre>",
      %(<p>[caption <b title="]`"><code>#{sample}</code>[/caption]</p>),
      %(<pre title="<">a</prefix>`</pre x="y"> <code title=">">#{sample}</code>),
      "<p>&&#35;x60; and <code>#{sample}</code></p>",
      %(<p><a href="/x">&&#35;x60;</a> and <code>#{sample}</code></p>),
      "<ol><li>a</li><li>b<ol start=\"3\"><li><pre>#{sample}</pre></li></ol></li></ol>",
      "Steps:<ol><li></li><li><pre>#{sample}</pre></li></ol>",
      "&#12;<table><tr><td><pre>1</pre></td></tr><tr><td>&#10;<pre>#{sample}</pre></td></tr></table>",
    }.each { |html| live_images(convert.call(html)).should eq(0), "#{html}\n=>\n#{convert.call(html)}" }
    convert.call("<pre>```<pre><code>{{ boom() }}</code></pre>").should eq("\\`\\`\\`\n```\n{{ boom() }}\n```")
    convert.call("<pre>List<PreparedStatement> l;</pre>").should eq("```\nList<PreparedStatement> l;\n```")
    convert.call("<p>Use <code>foo to list.</p>\n<pre><code>ls\ncd /</code></pre>\n<p>end</p>").should contain("```\nls\ncd /\n```\n\nend")
    convert.call("<p>C:\\\nx</p><p>---\ny</p>").should eq("C:\\\\\nx\n\n\\---\ny")
    convert.call(%(<p><a href="/x">if a &lt; b</a> and <a href="/y">List&lt;String&gt;</a></p>)).should eq("[if a < b](/x) and [List&lt;String>](/y)")
    convert.call("<ol><li>a</li><li>b</li></ol>").should eq("1. a\n2. b")
    convert.call(%(<p><img src="/x.png" alt="&#&#120;60;"></p>)).should eq("![&amp;#x60;](/x.png)")
  end

  it "keeps typed Markdown links as text" do
    {
      "<p>[click](javascript:alert(7))</p>",
      "<p>[click]<span>(javascript:alert(7))</span></p>",
      "<p>[click]&#40;javascript:alert(7))</p>",
      "<p>[a\\](javascript:alert(7))</p>",
      "<p>[x]</p><p>[x]: javascript:alert(8)</p>",
      "<p>[x][y]</p><p>[y]: javascript:alert(8)</p>",
    }.each { |html| live_images(convert.call(html)).should eq(0), "#{html} => #{convert.call(html)}" }
    convert.call("<p>[click](/x) and <a href=\"/y\">a [b]</a></p>").should eq("[click\\](/x) and [a [b]](/y)")
  end

  it "keeps an embed's source on one line and out of its list" do
    {
      "<iframe src=\"/x\n\n[one](https://e.example/onload=alert(1)//)\n\n\"></iframe>",
      "<video src=\"/x.mp4&#10;&#10;[click](javascript:alert(1))&#10;&#10;\"></video>",
    }.each do |html|
      page = Hwaro::Processor::Markdown.render(convert.call(html))[0]
      page.scan(/<a\b|\n\n/).should be_empty, page
      page.should contain("src=\"/x")
    end
    convert.call("<ul><li>a<ul><li>b <iframe src=\"/v\"></iframe> c<pre>x</pre></li></ul></li></ul>")
      .should eq("- a\n  - b <iframe src=\"/v\" allowfullscreen></iframe>\n\n    c\n    ```\n    x\n    ```")
  end

  it "escapes what precedes sample code after an unfinished tag or comment" do
    sample = "&lt;img src=x onerror=alert(1)&gt;"
    {
      "<p>x <y \\<code>#{sample}</code></p>",
      "<p><b>a <x &#96;</b> <code>#{sample}</code></p>",
      "<p>x <!-- \\<code>#{sample}</code></p>",
      "<p>x <y a=\"\\<code\" b>#{sample}</code></p>",
      "<ul><li>[x]<pre>#{sample}</pre></li><li>[ ]<br><code>#{sample}</code></li></ul>",
    }.each { |html| live_images(convert.call(html)).should eq(0), "#{html}\n=>\n#{convert.call(html)}" }
    convert.call(%(<p>a<!-- <b>hidden</b> --> b <a href="/x" title="1 < 2 > 0">l</a> 3 < 4</p>)).should eq("a b [l](/x) 3 < 4")
    convert.call("<code><pre>puts 1\nputs 2</pre></code>").should eq("`puts 1 puts 2`")
  end

  it "opens no block with a line of a paragraph" do
    html = Hwaro::Processor::Markdown.render(convert.call("<p>\n    We\n    - old\n    &gt; q\n    # no\n    2024. x\n    ---\n    [^1]: first\n    end</p>"))[0]
    html.should eq("<p>We\n- old\n&gt; q\n# no\n2024. x\n---\n[^1]: first\nend</p>\n")
  end

  it "writes a fence with its container's prefix on every line" do
    convert.call("<ul><li>step<pre>a\n\nb</pre></li><li>next</li></ul>").should eq("- step\n  ```\n  a\n\n  b\n  ```\n- next")
    convert.call("<blockquote><p>q</p><pre>a\n\nb</pre></blockquote>").should eq("> q\n>\n> ```\n> a\n>\n> b\n> ```")
    convert.call("Example:<pre>a</pre>").should eq("Example:\n```\na\n```")
  end
end

describe "a NUL in page metadata" do
  it "does not abort the build" do
    build_site(BASIC_CONFIG + "\n[content]\nbacklinks = true\n",
      {"a.md" => "+++\ntitle = \"A\"\nimage = \"a\\u0000b.png\"\n+++\n[x](b\0c)\n"},
      {"page.html" => "{{ og_tags }}{{ twitter_tags }}{{ jsonld }}{{ content }}"}) do
      File.exists?("public/a/index.html").should be_true
    end
  end

  it "names no image variant and no stylesheet" do
    build_site(BASIC_CONFIG, {"a/index.md" => "+++\ntitle = \"A\"\n[extra]\ni = \"b\\u0000c.png\"\n+++\nx\n"},
      {"page.html" => "[{{ resize_image(path=page.extra.i, width=10).url }}]"}) do
      File.exists?("public/a/index.html").should be_true
    end
    {"@import \"x\0\";", "@use \"x\0\";"}.each do |scss|
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "can't find stylesheet to import") { Hwaro::Assets::Sass.compile(scss) }
    end
    bundle = "\n[assets]\nenabled = true\n[[assets.bundles]]\nname = \"b.css\"\nfiles = [\"css/s.css\"]\n"
    build_site(BASIC_CONFIG + bundle, {"a.md" => "x"}, {"page.html" => "x"}, {"css/s.css" => "a{b:url(x\0.png)}"}) do
      Dir.glob("public/**/b*.css").size.should eq(1)
    end
  end
end

describe "AMP pages" do
  convert = ->(html : String) do
    page = Hwaro::Models::Page.new("posts/a.md")
    page.url = "/posts/a/"
    config = Hwaro::Models::Config.new
    config.base_url = "https://example.com"
    Hwaro::Content::Seo::Amp.convert_to_amp(html, page, config)
  end

  # `'` is plain text in Markdown and in a double-quoted attribute.
  it "strips style and handlers one attribute at a time" do
    {
      "![pic style='b](/missing.png)\n\ntext ' more [x](/onerror=alert(1)//) end",
      "[l](/z \"tip onx='b\") text ' more [x](/onmouseover=alert(1)//) end",
      "![a](/x.png \"t style='\") and ' then [x](/onfocus=alert(1)//)",
    }.each do |markdown|
      html = Hwaro::Processor::Markdown.render(markdown, safe: true)[0]
      amp = convert.call("<html><head></head><body>#{html}</body></html>")
      event_handlers(amp).should be_empty, amp
      amp.should match(/(?:text|and) ' /)
    end
    convert.call(%(<html><head></head><body><p class="a" style="x:'y'" title="style='z'" onclick='f("q")' data-on="1">style="kept"</p><!-- <p style="c"> --><textarea style="d"><p style="e"></textarea></body></html>))
      .should contain(%(<p class="a" title="style='z'" data-on="1">style="kept"</p><!-- <p style="c"> --><textarea><p style="e"></textarea>))
  end

  it "strips them after every form of comment and attribute" do
    {
      %(<div><!--><p onclick="f()" style="a:b">x</p></div>)        => %(<div><!--><p>x</p></div>),
      %(<div><!--->a<p onclick="f()">x</p></div>)                  => %(<div><!--->a<p>x</p></div>),
      %(<div><!-- a --!><p style="a:b">x</p></div>)                => %(<div><!-- a --!><p>x</p></div>),
      %(<p onclick=f() class=b ONLOAD = "g()">x</p>)               => %(<p class=b>x</p>),
      %(<p style="a:b"class="a"onclick="f()"title="t">x</p>)       => %(<p class="a"title="t">x</p>),
      %(<svg/onload="f()"><path d="M0"/></svg><a on="tap:x">y</a>) => %(<svg><path d="M0"/></svg><a on="tap:x">y</a>),
    }.each do |html, expected|
      convert.call("<html><head></head><body>#{html}</body></html>").should contain("<body>#{expected}</body>")
    end
  end

  it "reads elements without an end tag once" do
    head = "<html><head></head><body>"
    started = Time.instant
    {"<video>", "<video ", "<iframe>", "<script>", "<script ", "<style>", "<style a ", "<picture>"}.each do |unit|
      html = "#{head}#{unit * 30_000}></body></html>"
      convert.call(html).should contain(unit * 100)
    end
    spaces = "<style>a{x:y#{" " * 200_000}}</style>"
    convert.call("#{head}#{spaces}</body></html>").should contain("a{x:y")
    (Time.instant - started).should be < 5.seconds

    # An exempt or complete element after an unfinished tag is still handled.
    html = convert.call(%(#{head}<script type="application/ld+json">{"a": "<script>"}</script><script async src=/x.js>x</script><video src=/a.mp4></video><video src=/b.mp4>b</body></html>))
    html.should contain(%(<script type="application/ld+json">{"a": "<script>"}</script>))
    html.should_not contain("/x.js")
    html.should contain(%(<amp-video src=/a.mp4 layout="responsive"></amp-video><video src=/b.mp4>b))
  end

  it "strips a script after a comment or text that mentions one" do
    [%(<!-- <script type="application/ld+json"> -->), %(<style>a{}/* <!-- */</style>), %(<textarea><!-- <script type="application/ld+json"></textarea>), "<title/>"].each do |before|
      html = convert.call(%(<html><head></head><body>#{before}<script src="/x.js"></script><p>end</p></body></html>))
      html.should_not contain("/x.js"), before
      html.should contain("<p>end</p>")
    end
  end

  it "keeps backslashes in the page's CSS" do
    css = %(.q:before{content:"\\201C"} .n:after{content:"\\00a0"} .k{content:"\\k<zz>"})
    amp = convert.call("<html><head><style>#{css}</style></head><body></body></html>")
    amp.should contain(css)
    amp.scan("rel=\"canonical\"").size.should eq(1)
    amp.scan(/<\/head>/).size.should eq(1)
  end
end

describe "code spans after an escaped backtick" do
  it "expands no sample call" do
    source = <<-MD
      A \\` tick then `{{ hit() }}` end. \\\\`{{ hit() }}` x.

      One ```` ``` {{ hit() }} ```` two.

      | a \\` b | `{{ hit() }}` | `x|y` |
      |---|---|---|
      | 1 \\` | `x|y` | {{ hit() }} |
      MD
    build_site(BASIC_CONFIG, {"a.md" => "+++\ntitle = \"A\"\n+++\n#{source}\n"},
      {"page.html" => "{{ content }}", "shortcodes/hit.html" => "LIVE"}) do
      html = File.read("public/a/index.html")
      html.scan("LIVE").size.should eq(1)
      html.scan("<code>{{ hit() }}</code>").size.should eq(3)
      html.should contain("<code>``` {{ hit() }}</code>")
      html.should contain("<td>1 `</td>")
      html.scan("<code>x|y</code>").size.should eq(2)
      html.should_not contain("PLACEHOLDER")
    end
  end

  it "closes a span only at a run of the same length for math and strikethrough" do
    config = BASIC_CONFIG + "\n[markdown]\nmath = true\nstrikethrough = true\n"
    source = "``` a ` $x$ ~~y~~ ``` and $z$\n\n`` a ` $x$ ` ~~y~~ `` ~~w~~\n\nlone \\` $v$ ``\n"
    build_site(config, {"a.md" => "+++\ntitle = \"A\"\n+++\n#{source}"}, {"page.html" => "{{ content }}"}) do
      html = File.read("public/a/index.html")
      html.should contain("<code>a ` $x$ ~~y~~</code>")
      html.should contain("<code>a ` $x$ ` ~~y~~</code> <del>w</del>")
      html.scan("math-inline").size.should eq(2)
    end
  end
end
