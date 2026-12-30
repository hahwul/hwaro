require "../../../spec_helper"

# `safe_url?` percent-decodes before scheme matching, so any `%XX` in a link,
# image, or `redirect_to` value can hand PCRE2 an invalid-UTF-8 subject. These
# examples pin the scrub guard that keeps such a URL from aborting the build.
describe Hwaro::Content::Processors::InlineMarkdown do
  describe ".safe_url?" do
    it "accepts a legacy latin-1 percent escape without raising" do
      # `%E9` is `é` in latin-1 — what an old CMS or an importer emits. Decoding
      # it yields a lone 0xE9 byte, which is not valid UTF-8.
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("/caf%E9.html").should be_true
    end

    it "accepts a bare invalid percent escape without raising" do
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("%FF").should be_true
    end

    it "accepts a percent-encoded overlong sequence without raising" do
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("/a/%C0%AE%C0%AE/b").should be_true
    end

    it "keeps blocking unsafe schemes that also carry invalid escapes" do
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("javascript:alert(1)%FF").should be_false
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("java%09script:alert(1)%E9").should be_false
    end

    it "leaves ordinary URLs unchanged" do
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("https://example.com/a%20b").should be_true
      Hwaro::Content::Processors::InlineMarkdown.safe_url?("/relative/path").should be_true
    end
  end

  describe ".render" do
    it "renders a link whose URL carries an invalid percent escape" do
      # This is the table-cell / footnote-body / definition-list path: the same
      # link in an ordinary paragraph never reaches `safe_url?`.
      out = Hwaro::Content::Processors::InlineMarkdown.render("see [x](/caf%E9.html) here")
      out.should contain(%(<a href="/caf%E9.html">x</a>))
    end

    it "renders an image whose URL carries an invalid percent escape" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("![a](/caf%E9.png)")
      out.should contain(%(<img src="/caf%E9.png" alt="a">))
    end

    it "reads a {width=…} / {width=… height=…} block after an image as its size" do
      render = ->(text : String) { Hwaro::Content::Processors::InlineMarkdown.render(text) }
      render.call("![a](/p.png){width=300}").should eq(%(<img src="/p.png" alt="a" width="300">))
      render.call("![a](/p.png){width=300 height=200}!").should eq(%(<img src="/p.png" alt="a" width="300" height="200">!))
      # Any other block stays text.
      render.call("![a](/p.png){.big}").should eq(%(<img src="/p.png" alt="a">{.big}))
    end

    it "matches paragraph emphasis on mixed delimiters and Unicode" do
      rng = Random.new(48167)
      alphabet = ["*", "_", "**", "__", "a", "é", "한", "字", "9", ".", " ", "　"]
      3_000.times do
        text = String.build do |io|
          io << "start "
          rng.rand(1..36).times { io << alphabet.sample(rng) }
          io << " end"
        end
        actual = Hwaro::Content::Processors::InlineMarkdown.render(text)
        "<p>#{actual}</p>\n".should eq(Hwaro::Content::MarkdownEngine.to_html(text)), text.inspect
      end
    end

    it "keeps underscores inside words and identifiers literal" do
      text = "하나_둘_셋 my__function__name 변수___값___형"
      Hwaro::Content::Processors::InlineMarkdown.render(text).should eq(text)
    end

    it "closes shared emphasis runs from the inside out" do
      render = ->(text : String) { Hwaro::Content::Processors::InlineMarkdown.render(text) }
      render.call("**one *two***").should eq("<strong>one <em>two</em></strong>")
      render.call("__가 _둘___").should eq("<strong>가 <em>둘</em></strong>")
      render.call("***a** b*").should eq("<em><strong>a</strong> b</em>")
      render.call("`x`_t_ __`a`__").should eq("<code>x</code><em>t</em> <strong><code>a</code></strong>")
    end

    it "resolves emphasis inside each link before the surrounding text" do
      render = ->(text : String) { Hwaro::Content::Processors::InlineMarkdown.render(text) }
      render.call("[left *text](u) end*").should eq %(<a href="u">left *text</a> end*)
      render.call("*begin [label*](u)").should eq %(*begin <a href="u">label*</a>)
      render.call("*[see **here**](u)*").should eq %(<em><a href="u">see <strong>here</strong></a></em>)
    end

    it "nests a triple-delimited run as em around strong, as in a paragraph" do
      render = ->(text : String) { Hwaro::Content::Processors::InlineMarkdown.render(text) }
      render.call("***a*** and ___b___").should eq("<em><strong>a</strong></em> and <em><strong>b</strong></em>")
      render.call("**a** *b*").should eq("<strong>a</strong> <em>b</em>")
    end
  end

  # Code spans in this renderer used to be single-backtick-only, so a
  # multi-backtick span (the CommonMark way to show a literal backtick) had
  # its INNER backticks matched instead — shredding the span into stray
  # <code> tags and leaving the real delimiters as visible text.
  describe ".render link destinations" do
    render = ->(text : String) { Hwaro::Content::Processors::InlineMarkdown.render(text) }

    it "uses plain code content for alt text and the original spelling in titles" do
      render.call(%(![Use `` a ` b `` & `x`](a.png "see `<doc>`")))
        .should eq %(<img src="a.png" alt="Use a ` b &amp; x" title="see `&lt;doc&gt;`">)
      render.call(%([`label`](a "`title`")))
        .should eq %(<a href="a" title="`title`"><code>label</code></a>)
    end

    it "keeps backticks in link targets out of the code span pass" do
      render.call(%([go](<dir `item`> "Use `") ~~old~~ `example`))
        .should eq %(<a href="dir%20%60item%60" title="Use `">go</a> <del>old</del> <code>example</code>)
      render.call("<https://example.org/`item`>")
        .should eq %(<a href="https://example.org/%60item%60">https://example.org/`item`</a>)
    end

    it "does not change how a tag containing code is rendered when a link follows" do
      flags = Hwaro::Content::Processors::InlineMarkdown::Flags.new(raw_html: true)
      text = %(<i title="`c`"> [x](url))
      Hwaro::Content::Processors::InlineMarkdown.render(text, flags: flags)
        .should eq %(&lt;i title=&quot;<code>c</code>&quot;&gt; <a href="url">x</a>)
    end

    it "unwraps code in image descriptions even between dollar signs" do
      flags = Hwaro::Content::Processors::InlineMarkdown::Flags.new(math: true)
      Hwaro::Content::Processors::InlineMarkdown.render("![x $`alt`$](i)", flags: flags)
        .should eq %(<img src="i" alt="x $alt$">)
    end

    it "pairs balanced label brackets and keeps the innermost link" do
      render.call("[see [1] and [2]](u)").should eq %(<a href="u">see [1] and [2]</a>)
      render.call("![plot [a]](x)").should eq %(<img src="x" alt="plot [a]">)
      render.call("[very [small](a)](b)").should eq %([very <a href="a">small</a>](b))
      render.call("[![plot [a]](x)](u)").should eq %(<a href="u"><img src="x" alt="plot [a]"></a>)
    end

    it "keeps balanced parentheses in the destination" do
      render.call("[W](https://en.wikipedia.org/wiki/Foo_(bar)) after")
        .should eq %(<a href="https://en.wikipedia.org/wiki/Foo_(bar)">W</a> after)
    end

    it "splits a quoted title out of the destination" do
      render.call(%([T](http://x.y/ "the title"))).should eq %(<a href="http://x.y/" title="the title">T</a>)
      render.call("[T](http://x.y/ 'the title')").should eq %(<a href="http://x.y/" title="the title">T</a>)
      render.call("[T](http://x.y/ (the title))").should eq %(<a href="http://x.y/" title="the title">T</a>)
      render.call(%(![I](a.png "ttl"))).should eq %(<img src="a.png" alt="I" title="ttl">)
    end

    it "reads an angle-bracket destination" do
      render.call("[A](<http://x.y/a b>)").should eq %(<a href="http://x.y/a%20b">A</a>)
    end

    it "honours backslash escapes of ASCII punctuation" do
      render.call("\\*not em\\*").should eq "*not em*"
      render.call("snake\\_case\\_name and \\[x\\](y)").should eq "snake_case_name and [x](y)"
      render.call("[a](/u\\)v)").should eq "<a href=\"/u)v\">a</a>"
    end

    it "leaves a backslash before other characters alone" do
      render.call("C:\\Users\\me").should eq "C:\\Users\\me"
    end

    it "keeps simple links and the unbalanced-paren fallback as they were" do
      render.call("[a](/x)").should eq %(<a href="/x">a</a>)
      render.call("[a](foo(bar)").should eq "<a href=\"foo(bar\">a</a>"
      render.call("[a]()").should eq %(<a href="">a</a>)
    end

    it "still blocks unsafe schemes, including an escaped colon" do
      render.call("[a](javascript:alert(1))").should eq "[a](javascript:alert(1))"
      render.call("[a](javascript\\:alert(1))").should eq "[a](javascript:alert(1))"
      render.call(%([a](javascript:x "t"))).should eq %([a](javascript:x &quot;t&quot;))
    end

    # Each link re-validated the UTF-8 of the whole text. Scaling, not a
    # wall-clock constant: linear work grows ~4x on a 4x input, that ~16x.
    it "rewrites many links in linear time" do
      text = ->(count : Int32) { "see [a](http://x/y) and ![i](/i.png) é " * count }
      best = ->(input : String) { best_cpu_time { Hwaro::Content::Processors::InlineMarkdown.render(input) } }
      small = best.call(text.call(4000))
      large = best.call(text.call(16000))
      ratio = large / {small, 1.millisecond}.max
      ratio.should be < 9.0, "#{small.total_milliseconds.round}ms -> #{large.total_milliseconds.round}ms"
    end
  end

  describe ".render code spans" do
    it "renders a double-backtick span containing single backticks" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("x `` `tick` `` y")
      out.should eq("x <code>`tick`</code> y")
    end

    it "renders a double-backtick span with an interior backtick" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("``a`b``")
      out.should eq("<code>a`b</code>")
    end

    it "renders a triple-backtick span" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("```x``y```")
      out.should eq("<code>x``y</code>")
    end

    it "still renders plain single-backtick spans unchanged" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("a `b` c `d` e")
      out.should eq("a <code>b</code> c <code>d</code> e")
    end

    it "keeps an all-space code span padded" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("`` ``")
      out.should eq("<code> </code>")
    end

    it "leaves an unpaired backtick run alone" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("x `` y")
      out.should eq("x `` y")
    end

    # The opener must be a WHOLE backtick run. Without the opener lookbehind
    # the scan restarted on the second backtick of the unmatched `` and paired
    # it with the later single backtick: `` `<code> </code>a` ``.
    it "keeps an unmatched longer run literal and pairs the later whole runs" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("`` `a`")
      out.should eq("`` <code>a</code>")
    end

    it "does not start a span in the middle of a run" do
      out = Hwaro::Content::Processors::InlineMarkdown.render("``` `` x ``")
      out.should eq("``` <code>x</code>")
    end

    # Every backtick of an unclosed run used to be a fresh start position that
    # possessively re-consumed the rest of the run — O(N²); a 200 KB run did
    # not finish. The bound is generous on purpose: the quadratic form takes
    # minutes here, the linear form about a millisecond.
    it "renders a long unclosed backtick run in linear time" do
      input = "`" * 100_000
      started = Time.instant
      out = Hwaro::Content::Processors::InlineMarkdown.render(input)
      (Time.instant - started).should be < 5.seconds
      out.should eq(input)
    end

    # The placeholder restore ran one whole-string `gsub` per code span, so a
    # cell with N spans was O(N²) even after the scan itself became linear:
    # 20k spans took ~10 s. One pass per token kind now.
    it "restores many code spans in linear time" do
      input = Array.new(20_000) { |i| "`c#{i}`" }.join(" ")
      started = Time.instant
      out = Hwaro::Content::Processors::InlineMarkdown.render(input)
      (Time.instant - started).should be < 3.seconds
      out.should start_with("<code>c0</code> <code>c1</code>")
      out.should end_with("<code>c19999</code>")
      out.should_not contain("\x00")
    end
  end
end

# `redirect_to` front matter reaches `safe_url?` verbatim, with no markdown
# link involved — an independent entry point for the same crash. (The main
# RedirectHtml suite lives in redirect_html_spec.cr.)
describe "RedirectHtml via InlineMarkdown.safe_url?" do
  it "emits a redirect page for a URL with an invalid percent escape" do
    html = Hwaro::Utils::RedirectHtml.full_redirect("/caf%E9.html")
    html.should contain(%(content="0; url=/caf%E9.html"))
  end
end

describe "Hwaro::Content::Processors::InlineMarkdown.render entity references" do
  it "decodes entities in text but not in code, escapes or URLs" do
    out = Hwaro::Content::Processors::InlineMarkdown.render("a &copy; &#124; &nbsp; `&copy;` \\&amp; [x](javascript&#58;alert(1)) [y](/p?a=1&b=2) Tom & Jerry")
    out.should eq(%(a &copy; &#124; &nbsp; <code>&amp;copy;</code> &amp;amp; <a href="javascript&amp;#58;alert(1)">x</a> <a href="/p?a=1&amp;b=2">y</a> Tom &amp; Jerry))
  end
end

describe "Hwaro::Content::Processors::InlineMarkdown.render autolinks" do
  it "renders <scheme:...> autolinks like a paragraph does" do
    out = Hwaro::Content::Processors::InlineMarkdown.render("see <https://x.com/a_b_c?q=1&r=2> and <javascript:alert(1)> and a < b > c")
    out.should eq(%(see <a href="https://x.com/a_b_c?q=1&amp;r=2">https://x.com/a_b_c?q=1&amp;r=2</a> and &lt;javascript:alert(1)&gt; and a &lt; b &gt; c))
  end
end

describe "Hwaro::Content::Processors::InlineMarkdown::DISPLAY_MATH_RE" do
  display = Hwaro::Content::Processors::InlineMarkdown::DISPLAY_MATH_RE
  # The pattern before its body loop became possessive: a lazy group per
  # character kept one JIT frame each, so a stray `$$` with 150 KB of
  # blank-line-free text after it (a long list or table) failed the build
  # with "JIT stack limit reached".
  # A `>`-only line is a blockquote's blank line and ends the span too.
  lazy = /\$\$((?:(?!\n[ \t\r>]*\n).)*?)\$\$/m
  spans = ->(text : String, regex : Regex) { text.scan(regex).map { |m| {m.byte_begin, m.byte_end, m[1]} } }

  it "matches exactly what the lazy pattern matched" do
    ["$$$", "$$$$", "$$$$$", "$$a$$$", "$$$a$$", "$$a$", "$$a\n$$", "$$a\n\n$$", "$$a\n \t\r\n$$", "$$a\r\n\r\n$$",
     "$$a\r\n$$", "$$\n$$", "$$\n\n$$", "$$a$$b$$c$$", "$$a\n\n$$b$$", "x$$\\$$$", "$$a\n", "$$a\n\n", "$$é\n ü$$"].each do |text|
      spans.call(text, display).should eq(spans.call(text, lazy)), text.inspect
    end
    rng = Random.new(20261111)
    alphabet = ["$", "$", "$$", "a", "é", " ", "\t", "\r", "\n", "\n", "\\", "\n\n", "\r\n", "\n \n", ">", "\n>\n", "> "]
    100_000.times do
      text = String.build { |io| rng.rand(0..14).times { io << alphabet.sample(rng) } }
      spans.call(text, display).should eq(spans.call(text, lazy)), text.inspect
    end
  end

  it "reads past a stray $$ and through a long formula without a regex error" do
    math = Hwaro::Content::Processors::InlineMarkdown::Flags.new(math: true)
    stray = "A stray $$ here:\n" + "- item text\n" * 40_000
    display.match(stray).should be_nil
    Hwaro::Content::Processors::InlineMarkdown.render(stray, flags: math).should start_with("A stray $$ here:")
    formula = "$$\n" + "x^2 + y_1 \\\\\n" * 40_000 + "$$"
    display.match(formula).try(&.[0].bytesize).should eq(formula.bytesize)
    display.match("$$\n" + "x\n" * 200_000).should be_nil
  end

  it "does not cross the blank line of a blockquote" do
    # The math pass re-quotes every line of a quoted formula's <div>, so a
    # `>`-only line inside it split the div over two quote paragraphs: the
    # tail rendered as text and the closing `\]` lost its backslash.
    display.match("> $$\n> a\n>\n> b\n> $$").should be_nil
    display.match("> $$\n> a\n> > \r\n> b\n> $$").should be_nil
    display.match("> $$\n> a > b\n> $$").try(&.[1]).should eq("\n> a > b\n> ")
    config = Hwaro::Models::MarkdownConfig.new
    config.math = true
    html, _ = Hwaro::Processor::Markdown.render("> $$\n> a\n>\n> b\n> $$\n", markdown_config: config)
    html.should_not contain("math-display")
    html.should eq("<blockquote>\n<p>$$\na</p>\n<p>b\n$$</p>\n</blockquote>\n")
  end
end

describe "Hwaro::Content::Processors::InlineMarkdown::INLINE_MATH_RE" do
  inline = Hwaro::Content::Processors::InlineMarkdown::INLINE_MATH_RE
  # The per-character form the possessive runs replaced.
  per_char = /(?<![\\$])\$(?!\s)((?:[^\n$\\]|\\[^\n])+?)(?<![\s\\])\$(?!\d)/
  spans = ->(text : String, regex : Regex) { text.scan(regex).map { |m| {m.byte_begin, m.byte_end, m[1]} } }

  it "matches exactly what the per-character pattern matched" do
    rng = Random.new(20261114)
    alphabet = ["$", "$", "$$", "a", "é", " ", "\t", "\n", "\\", "\\$", "5", "x"]
    100_000.times do
      text = String.build { |io| rng.rand(0..14).times { io << alphabet.sample(rng) } }
      spans.call(text, inline).should eq(spans.call(text, per_char)), text.inspect
    end
  end

  it "matches a long formula without a regex error" do
    formula = "$" + "a" * 200_000 + "$"
    inline.match(formula).try(&.[0].bytesize).should eq(formula.bytesize)
  end
end

# `gsub_delimited` replaces `text.gsub(re)` for the lazy `(.+?)` delimiter
# patterns; the old call is the oracle here, so the two must agree byte for
# byte on any input.
describe "InlineMarkdown.gsub_delimited" do
  im = Hwaro::Content::Processors::InlineMarkdown
  all = [Hwaro::Content::Processors::InlineMarkdown::STRIKETHROUGH, Hwaro::Content::Processors::InlineMarkdown::INS,
         Hwaro::Content::Processors::InlineMarkdown::MARK]

  it "gives what gsub gives on random lines of delimiters, escapes and text" do
    alphabet = ["~", "~", "=", "=", "+", "+", "*", "*", "_", "_", "\\", "`", " ", " ", "\n",
                "a", "b", "x", "<", ">", "é", "한", "\t", "\r"]
    rng = Random.new(20261114)
    30_000.times do |i|
      line = String.build { |io| rng.rand(1..48).times { io << alphabet.sample(rng) } }
      d = all[i % all.size]
      expected = line.gsub(d.re) { "[#{$1}]" }
      actual = im.gsub_delimited(line, d) { |m| "[#{m[1]}]" }
      fail "#{d.delimiter} on #{line.inspect}: #{actual.inspect} != #{expected.inspect}" unless actual == expected
    end
  end

  it "keeps the gsub path (and its error) for invalid UTF-8" do
    bad = String.new(Bytes[0x7e, 0x7e, 0x61, 0xff, 0x7e, 0x7e])
    expect_raises(ArgumentError) { bad.gsub(Hwaro::Content::Processors::InlineMarkdown::STRIKETHROUGH.re) { "" } }
    expect_raises(ArgumentError) { im.gsub_delimited(bad, Hwaro::Content::Processors::InlineMarkdown::STRIKETHROUGH) { "" } }
  end
end

describe "InlineMarkdown.render with Flags#raw_html" do
  im = Hwaro::Content::Processors::InlineMarkdown
  raw = Hwaro::Content::Processors::InlineMarkdown::Flags.new(raw_html: true)

  it "escapes tags unless the flag is set" do
    im.render("a<br>b <span>s</span>").should eq("a&lt;br&gt;b &lt;span&gt;s&lt;/span&gt;")
    im.render("a<br>b <span>s</span>", flags: raw).should eq("a<br>b <span>s</span>")
  end

  it "gives a tag back byte for byte, whatever its attributes hold" do
    tag = %(<a href="?a=1&b=2&amp;c" title='"q" > &lt; it&#39;s' data-x=y_z*w* hidden >)
    im.render("#{tag}_t_</a >", flags: raw).should eq("#{tag}<em>t</em></a >")
  end

  it "keeps a tag out of code spans, escapes, destinations and math" do
    im.render("`<br>` \\<br> \\\\<br>", flags: raw).should eq("<code>&lt;br&gt;</code> &lt;br&gt; \\<br>")
    im.render("[a](<b> '<i>')", flags: raw).should eq(%(<a href="b" title="&lt;i&gt;">a</a>))
    math = Hwaro::Content::Processors::InlineMarkdown::Flags.new(raw_html: true, math: true)
    im.render("$a<b>c$ <b>", flags: math).should eq("$a&lt;b&gt;c$ <b>")
  end

  it "leaves a tag escaped when a token sits in its attribute" do
    im.render(%(<i title="`c`">), flags: raw).should eq("&lt;i title=&quot;<code>c</code>&quot;&gt;")
  end

  # `MarkdownExtensions::HTML_TAG_RE` reads the same grammar off raw text and
  # is the oracle: the two must find the same tags in any input.
  it "finds the tags HTML_TAG_RE finds, on random text" do
    alphabet = ["<", "<", "</", ">", ">", "/>", "a", "b", "br", " ", " ", "=", "\"", "'", "&", "&amp;", "&lt;", "&#39;",
                "&quot;", "`", "-", ":", "_", "x", "é", "\t", "/", "!", ";", "#", "\u00a0"]
    rng = Random.new(20261119)
    30_000.times do
      text = String.build { |io| rng.rand(1..24).times { io << alphabet.sample(rng) } }
      expected = HTML.escape(text.gsub(Hwaro::Content::Processors::MarkdownExtensions::HTML_TAG_RE) { "\u0001" })
      actual = HTML.escape(text).gsub(Hwaro::Content::Processors::InlineMarkdown::ESCAPED_HTML_TAG_RE) { "\u0001" }
      fail "#{text.inspect}: #{actual.inspect} != #{expected.inspect}" unless actual == expected
    end
  end

  it "reads a very long tag, closed or not, without a regex error" do
    long = "<a #{"b=c " * 50_000}t=\"#{"x" * 200_000}\">"
    im.render(long, flags: raw).should eq(long)
    unclosed = %(<a b="c ) * 20_000
    im.render(unclosed, flags: raw).should eq(HTML.escape(unclosed))
  end

  it "is switched off by TableParser when the table is trusted (safe mode)" do
    table = "| A |\n|---|\n| a<br>b |"
    process = ->(trusted : Bool) { Hwaro::Content::Processors::TableParser.process(table, flags: raw, trusted: trusted) }
    process.call(false).should contain("<td>a<br>b</td>")
    process.call(true).should contain(">a&lt;br&gt;b</td>")
    process.call(true).should_not contain("<br")
  end
end
