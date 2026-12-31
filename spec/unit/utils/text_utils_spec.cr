require "spec"
require "../../../src/utils/text_utils"

describe Hwaro::Utils::TextUtils do
  describe ".srcset_url_spans" do
    it "returns character offsets even after multibyte candidates and descriptors" do
      value = "/가.png 1x, /猫.png type(동,물), /c.png"
      ranges = Hwaro::Utils::TextUtils.srcset_url_spans(value)
      ranges.map { |first, last| value[first...last] }.should eq(["/가.png", "/猫.png", "/c.png"])
    end
  end

  describe ".slugify" do
    # Regression: combining vowel signs/virama (Mn/Mc) were dropped, so Indic
    # and Thai words came out as consonant skeletons and NFD text lost its
    # accent (colliding with the plain word).
    it "keeps combining marks that belong to a word" do
      Hwaro::Utils::TextUtils.slugify("हिंदी भाषा").should eq("हिंदी-भाषा")
      Hwaro::Utils::TextUtils.slugify("สวัสดี ชาวโลก").should eq("สวัสดี-ชาวโลก")
      Hwaro::Utils::TextUtils.slugify("நன்றி").should eq("நன்றி")
    end

    it "slugifies NFD text like NFC" do
      Hwaro::Utils::TextUtils.slugify("cafe\u0301").should eq("café")
      Hwaro::Utils::TextUtils.slugify("café").should eq("café")
    end

    it "does not keep marks that follow dropped characters" do
      Hwaro::Utils::TextUtils.slugify("I \u2764\uFE0F you").should eq("i-you")
      Hwaro::Utils::TextUtils.slugify("\u0301abc").should eq("abc")
    end

    it "keeps emoji variation selectors and keycap enclosures out of slugs" do
      Hwaro::Utils::TextUtils.slugify("1\uFE0F\u20E3 Step").should eq("1-step")
      Hwaro::Utils::TextUtils.slugify("\u2139\uFE0F Info").should eq("\u2139-info")
    end

    it "converts basic text to slug" do
      Hwaro::Utils::TextUtils.slugify("Hello World").should eq("hello-world")
    end

    it "converts uppercase to lowercase" do
      Hwaro::Utils::TextUtils.slugify("MY BLOG POST").should eq("my-blog-post")
    end

    it "replaces multiple spaces with single hyphen" do
      Hwaro::Utils::TextUtils.slugify("hello   world").should eq("hello-world")
    end

    it "removes leading and trailing hyphens" do
      Hwaro::Utils::TextUtils.slugify("  hello  ").should eq("hello")
    end

    it "removes punctuation and symbols" do
      Hwaro::Utils::TextUtils.slugify("Hello, World!").should eq("hello-world")
    end

    it "preserves numbers" do
      Hwaro::Utils::TextUtils.slugify("post 123").should eq("post-123")
    end

    it "handles underscores as separators" do
      Hwaro::Utils::TextUtils.slugify("hello_world").should eq("hello-world")
    end

    it "handles hyphens in input" do
      Hwaro::Utils::TextUtils.slugify("hello-world").should eq("hello-world")
    end

    it "collapses mixed separators" do
      Hwaro::Utils::TextUtils.slugify("hello - _ world").should eq("hello-world")
    end

    it "preserves CJK characters" do
      Hwaro::Utils::TextUtils.slugify("한글 제목").should eq("한글-제목")
    end

    it "preserves mixed ASCII and CJK" do
      Hwaro::Utils::TextUtils.slugify("CJK 테스트!").should eq("cjk-테스트")
    end

    it "preserves Japanese hiragana and katakana" do
      Hwaro::Utils::TextUtils.slugify("テスト記事").should eq("テスト記事")
    end

    it "preserves Unicode letters (e.g. accented)" do
      Hwaro::Utils::TextUtils.slugify("café résumé").should eq("café-résumé")
    end

    it "lowercases uppercase Unicode letters" do
      Hwaro::Utils::TextUtils.slugify("CAFÉ").should eq("café")
      Hwaro::Utils::TextUtils.slugify("Über Café").should eq("über-café")
    end

    it "handles empty string" do
      Hwaro::Utils::TextUtils.slugify("").should eq("")
    end

    it "handles string with only symbols" do
      Hwaro::Utils::TextUtils.slugify("!@#$%").should eq("")
    end
  end

  describe ".slugify (extended)" do
    it "handles consecutive separators of mixed types" do
      Hwaro::Utils::TextUtils.slugify("a - _ - b").should eq("a-b")
    end

    it "handles CJK followed immediately by ASCII" do
      Hwaro::Utils::TextUtils.slugify("한글abc").should eq("한글abc")
    end

    it "handles ASCII followed immediately by CJK" do
      Hwaro::Utils::TextUtils.slugify("abc한글").should eq("abc한글")
    end

    it "drops emoji characters" do
      Hwaro::Utils::TextUtils.slugify("Hello 👋 World").should eq("hello-world")
    end

    it "handles very long string" do
      long = "a" * 1000
      Hwaro::Utils::TextUtils.slugify(long).should eq(long)
    end

    it "handles string ending with symbols" do
      Hwaro::Utils::TextUtils.slugify("hello!!!").should eq("hello")
    end

    it "handles only spaces" do
      Hwaro::Utils::TextUtils.slugify("   ").should eq("")
    end

    it "handles Hangul Jamo characters" do
      # ㄱ is in Hangul Jamo range 0x1100-0x11FF
      Hwaro::Utils::TextUtils.slugify("ᄀᄁ test").should eq("ᄀᄁ-test")
    end

    # Word-joining punctuation must separate, not vanish — dropping it
    # welded the words together ("CI/CD" → "cicd", "security/xss" →
    # "securityxss"), unlike every slug convention and Hwaro's own
    # Creator.slugify for filenames.
    it "treats a slash between words as a separator" do
      Hwaro::Utils::TextUtils.slugify("CI/CD").should eq("ci-cd")
      Hwaro::Utils::TextUtils.slugify("security/xss").should eq("security-xss")
      Hwaro::Utils::TextUtils.slugify("a/b testing").should eq("a-b-testing")
    end

    it "treats a backslash as a separator" do
      Hwaro::Utils::TextUtils.slugify("dir\\file").should eq("dir-file")
    end

    it "treats Unicode dashes as separators" do
      Hwaro::Utils::TextUtils.slugify("보안—우회").should eq("보안-우회")               # em dash
      Hwaro::Utils::TextUtils.slugify("2010–2020").should eq("2010-2020")       # en dash
      Hwaro::Utils::TextUtils.slugify("non‑breaking").should eq("non-breaking") # U+2011
      Hwaro::Utils::TextUtils.slugify("−5 degrees").should eq("5-degrees")      # minus sign, leading hyphen suppressed
    end

    it "collapses slash runs mixed with spaces" do
      Hwaro::Utils::TextUtils.slugify("a / b // c").should eq("a-b-c")
    end

    it "still drops other interior punctuation" do
      Hwaro::Utils::TextUtils.slugify("don't panic").should eq("dont-panic")
      Hwaro::Utils::TextUtils.slugify("v1.2.3").should eq("v123")
    end

    it "returns empty for separator-only input" do
      Hwaro::Utils::TextUtils.slugify("///").should eq("")
      Hwaro::Utils::TextUtils.slugify("—").should eq("")
    end
  end

  describe ".safe_slugify" do
    # A pasted phrase in `tags` became an unbounded directory name and the
    # build aborted at the first mkdir with ENAMETOOLONG. The cap lives here,
    # the single source of truth, so the path, page.url, feeds, sitemap and
    # get_taxonomy_url all shorten together.
    it "leaves a slug at or under the cap byte-identical" do
      Hwaro::Utils::TextUtils.safe_slugify("Hello World").should eq("hello-world")
      Hwaro::Utils::TextUtils.safe_slugify("한글 제목").should eq("한글-제목")
      long = "a" * Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
      Hwaro::Utils::TextUtils.safe_slugify(long).should eq(long)
    end

    it "bounds an over-long ASCII term" do
      slug = Hwaro::Utils::TextUtils.safe_slugify("word-" * 60)
      slug.bytesize.should be <= Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
    end

    # ext4 caps a name at 255 BYTES while APFS caps it at 255 CHARACTERS, so a
    # CJK term can be legal on macOS and fatal on Linux. Both units must be
    # under the limit, and the cut must never split a codepoint.
    it "bounds an over-long CJK term on a character boundary" do
      slug = Hwaro::Utils::TextUtils.safe_slugify("한글단어" * 22)
      slug.bytesize.should be <= Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
      slug.size.should be < 255
      slug.valid_encoding?.should be_true
    end

    # An emoji-only term takes the hexstring fallback, which emits two
    # characters per input byte — the longer of the two paths.
    it "bounds the symbol-only fallback token" do
      slug = Hwaro::Utils::TextUtils.safe_slugify("🎉" * 200)
      slug.bytesize.should be <= Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
    end

    it "keeps two over-long terms sharing a prefix on distinct slugs" do
      # Truncating alone would fold every term sharing a long prefix onto one
      # slug — two tags silently rendering as one page. Asserted on the shape
      # the cap produces (both bounded, differing in the digest tail) so this
      # cannot pass by the cap simply not being applied.
      base = "word-" * 60
      a = Hwaro::Utils::TextUtils.safe_slugify(base)
      b = Hwaro::Utils::TextUtils.safe_slugify(base + " tail")
      a.should_not eq(b)
      a.bytesize.should be <= Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
      b.bytesize.should be <= Hwaro::Utils::TextUtils::MAX_SLUG_BYTES
      # The heads are identical; only the digest tail separates them.
      a[0, a.size - Hwaro::Utils::TextUtils::SLUG_DIGEST_CHARS]
        .should eq(b[0, b.size - Hwaro::Utils::TextUtils::SLUG_DIGEST_CHARS])
    end

    # Reports whether a term's slug was shortened, so the taxonomy generator
    # can warn once per build instead of `safe_slugify` warning per link.
    it "reports which terms the cap shortened" do
      Hwaro::Utils::TextUtils.slug_truncated?("Hello World").should be_false
      Hwaro::Utils::TextUtils.slug_truncated?("word-" * 60).should be_true
    end
  end

  describe ".disambiguated_slugs" do
    it "leaves non-colliding terms unchanged" do
      map = Hwaro::Utils::TextUtils.disambiguated_slugs(["Crystal", "Ruby"])
      map["Crystal"].should eq("crystal")
      map["Ruby"].should eq("ruby")
    end

    it "gives distinct terms that slugify identically unique slugs" do
      map = Hwaro::Utils::TextUtils.disambiguated_slugs(["C++", "C#"])
      # Both base-slugify to "c"; the sorted-first term keeps the base slug.
      map.values.sort!.should eq(["c", "c-2"])
      map["C++"].should_not eq(map["C#"])
    end

    it "is deterministic regardless of input order" do
      a = Hwaro::Utils::TextUtils.disambiguated_slugs(["C#", "C++"])
      b = Hwaro::Utils::TextUtils.disambiguated_slugs(["C++", "C#"])
      a.should eq(b)
    end

    it "does not collide a generated suffix with a real term that already uses it" do
      # "A"/"A " both slugify to "a"; a real "a-2" must not be overwritten.
      map = Hwaro::Utils::TextUtils.disambiguated_slugs(["A", "A ", "a-2"])
      values = map.values
      values.size.should eq(values.uniq.size)
      values.size.should eq(3)
    end

    # The `-N` suffix stacks on top of an already-capped base, so the headroom
    # under the 255-byte/character filesystem limit has to absorb it.
    it "keeps a disambiguated over-long slug within the filesystem limit" do
      terms = ["word-" * 60, ("word-" * 60) + "!"]
      map = Hwaro::Utils::TextUtils.disambiguated_slugs(terms)
      map.values.uniq!.size.should eq(2)
      map.each_value do |slug|
        slug.bytesize.should be < 255
        slug.size.should be < 255
      end
    end
  end

  describe ".encode_url_path_keep_query" do
    it "encodes the path and keeps the query and fragment as written" do
      Hwaro::Utils::TextUtils.encode_url_path_keep_query("/img/사진.png?v=2&s=1#top")
        .should eq("/img/%EC%82%AC%EC%A7%84.png?v=2&s=1#top")
      Hwaro::Utils::TextUtils.encode_url_path_keep_query("/a b.png#x y").should eq("/a%20b.png#x y")
      Hwaro::Utils::TextUtils.encode_url_path_keep_query("/a b.png").should eq("/a%20b.png")
      Hwaro::Utils::TextUtils.encode_url_path_keep_query("/plain.png?v=1").should eq("/plain.png?v=1")
    end
  end

  describe ".encode_url_path" do
    it "encodes RFC 3986-illegal ASCII in the path, with or without a non-ASCII neighbour" do
      enc = ->(u : String) { Hwaro::Utils::TextUtils.encode_url_path(u) }
      enc.call("https://e.com/sub/posts/100%/").should eq("https://e.com/sub/posts/100%25/")
      enc.call("https://e.com/sub/posts/[b]/").should eq("https://e.com/sub/posts/%5Bb%5D/")
      enc.call("https://e.com/posts/{c}/").should eq("https://e.com/posts/%7Bc%7D/")
      enc.call("/posts/a|b/").should eq("/posts/a%7Cb/")
      enc.call("/posts/x^y/").should eq("/posts/x%5Ey/")
      enc.call("/posts/\"q\"/").should eq("/posts/%22q%22/")
      enc.call("/posts/[b]/한글/").should eq("/posts/%5Bb%5D/%ED%95%9C%EA%B8%80/")
    end

    it "leaves valid escapes, queries and IPv6 hosts alone" do
      enc = ->(u : String) { Hwaro::Utils::TextUtils.encode_url_path(u) }
      enc.call("/posts/a%20b/").should eq("/posts/a%20b/")
      enc.call("/posts/100%25/").should eq("/posts/100%25/")
      enc.call("/search/?d[]=1&x={y}").should eq("/search/?d[]=1&x={y}")
      enc.call("http://[::1]:8080/posts/").should eq("http://[::1]:8080/posts/")
      enc.call("/posts/[b]/?d[]=1").should eq("/posts/%5Bb%5D/?d[]=1")
      # A URL inside the query is not an authority: only the path is encoded.
      enc.call("/x?u=http://y/z[1]").should eq("/x?u=http://y/z[1]")
      enc.call("/x[1]?u=http://y/z[1]").should eq("/x%5B1%5D?u=http://y/z[1]")
    end

    it "keeps a nested scheme inside the path or suffix" do
      enc = ->(u : String) { Hwaro::Utils::TextUtils.encode_url_path(u) }
      enc.call("x/[a]://host/end#q[]?a").should eq("x/%5Ba%5D%3A//host/end#q[]?a")
      enc.call("x[1]#url=https://host/[x]").should eq("x%5B1%5D#url=https://host/[x]")
      enc.call("https://[::1]").should eq("https://[::1]")
    end

    it "leaves plain ASCII URLs unchanged" do
      Hwaro::Utils::TextUtils.encode_url_path("https://example.com/posts/hello/").should eq("https://example.com/posts/hello/")
    end

    it "percent-encodes non-ASCII path segments, keeping scheme and host" do
      Hwaro::Utils::TextUtils.encode_url_path("https://example.com/posts/한글-포스트/")
        .should eq("https://example.com/posts/%ED%95%9C%EA%B8%80-%ED%8F%AC%EC%8A%A4%ED%8A%B8/")
    end

    it "encodes spaces in paths" do
      Hwaro::Utils::TextUtils.encode_url_path("https://example.com/a b/").should eq("https://example.com/a%20b/")
    end

    it "encodes root-relative paths without a scheme" do
      Hwaro::Utils::TextUtils.encode_url_path("/tags/한국어/rss.xml").should eq("/tags/%ED%95%9C%EA%B5%AD%EC%96%B4/rss.xml")
    end

    it "does not double-encode already-encoded URLs" do
      pre = "https://example.com/posts/%ED%95%9C%EA%B8%80/"
      Hwaro::Utils::TextUtils.encode_url_path(pre).should eq(pre)
    end

    it "leaves a bare domain without path unchanged" do
      Hwaro::Utils::TextUtils.encode_url_path("https://한글.example").should eq("https://한글.example")
    end

    # "contains an escape" is not "is fully escaped". Bailing out at the first
    # `%XX` emitted raw UTF-8 into sitemap `<loc>` and RSS `<link>` for a page
    # whose URL mixes an escape with a non-ASCII segment — the shape a file
    # named `한글#x.md` produces once `#` is encoded at the Page level.
    it "encodes the rest of a partly-escaped URL without double-encoding" do
      Hwaro::Utils::TextUtils.encode_url_path("/posts/한글%23x/")
        .should eq("/posts/%ED%95%9C%EA%B8%80%23x/")
    end

    it "encodes a raw space that sits beside an existing escape" do
      Hwaro::Utils::TextUtils.encode_url_path("https://example.com/a b%20c/")
        .should eq("https://example.com/a%20b%20c/")
    end
  end

  describe ".escape_xml" do
    it "matches the XML writer for every ASCII byte and EF-prefixed character" do
      utils = Hwaro::Utils::TextUtils
      io = IO::Memory.new
      [0..127, 0xF000..0xFFFF].each do |range|
        range.each do |code|
          text = "before#{code.chr}after"
          io.clear
          utils.escape_xml(text, io)
          utils.escape_xml(text).should eq(io.to_s)
        end
      end
    end

    it "escapes HTML text nested inside XML in one pass" do
      text = "한글\u0002 <tag attr=\"'\"> &amp; \uFFFE\uFFFF\uFFFD\t\n\r\u007f"
      io = IO::Memory.new
      Hwaro::Utils::TextUtils.escape_xml(text, io, html_text: true)
      io.to_s.should eq("한글 &amp;lt;tag attr=&quot;&apos;&quot;&amp;gt; &amp;amp;amp; \uFFFD\t\n\r\u007f")
      Hwaro::Utils::TextUtils.clean_xml_chars(text).should eq("한글 <tag attr=\"'\"> &amp; \uFFFD\t\n\r\u007f")
    end

    it "replaces malformed bytes when streaming escaped XML" do
      text = String.new(Bytes[0xFF, 0x26, 0x80])
      Hwaro::Utils::TextUtils.escape_xml(text).should eq("�&amp;�")
    end

    it "drops the U+FFFE/U+FFFF noncharacters XML forbids" do
      Hwaro::Utils::TextUtils.escape_xml("a\uFFFEb\uFFFFc").should eq("abc")
      Hwaro::Utils::TextUtils.escape_xml("a\uFFFE&").should eq("a&amp;")
      Hwaro::Utils::TextUtils.escape_xml("，￼").should eq("，￼")
    end

    it "escapes ampersand" do
      Hwaro::Utils::TextUtils.escape_xml("Tom & Jerry").should eq("Tom &amp; Jerry")
    end

    it "escapes less than" do
      Hwaro::Utils::TextUtils.escape_xml("<script>").should eq("&lt;script&gt;")
    end

    it "escapes greater than" do
      Hwaro::Utils::TextUtils.escape_xml("a > b").should eq("a &gt; b")
    end

    it "escapes double quote" do
      Hwaro::Utils::TextUtils.escape_xml("say \"hello\"").should eq("say &quot;hello&quot;")
    end

    it "escapes single quote" do
      Hwaro::Utils::TextUtils.escape_xml("it's").should eq("it&apos;s")
    end

    it "escapes all special characters together" do
      Hwaro::Utils::TextUtils.escape_xml("<a href=\"x\">&'</a>").should eq("&lt;a href=&quot;x&quot;&gt;&amp;&apos;&lt;/a&gt;")
    end

    it "returns plain text unchanged" do
      Hwaro::Utils::TextUtils.escape_xml("hello world").should eq("hello world")
    end

    it "handles empty string" do
      Hwaro::Utils::TextUtils.escape_xml("").should eq("")
    end
  end

  describe ".strip_html" do
    it "distinguishes explicit spaces from tag boundaries before punctuation" do
      text = " \n<p>A</p>。<p>B </p>！ <i>다</i>\n"
      Hwaro::Utils::TextUtils.strip_html(text).should eq("A。 B ！ 다")
    end

    it "distinguishes mixed-case inline tags from longer names" do
      html = "a<StRoNg>b</STRONG>c<stronger>d</stronger>e"
      Hwaro::Utils::TextUtils.strip_html(html).should eq("abc d e")
    end

    it "stays linear on many unclosed raw-text and aria-hidden openers" do
      t = Time.instant
      Hwaro::Utils::TextUtils.strip_html("<script>" * 20_000 + "x").should eq("x")
      Hwaro::Utils::TextUtils.strip_html(%(<b aria-hidden="true">) * 20_000 + "x").should eq("x")
      Hwaro::Utils::TextUtils.excerpt_text("<pre>" * 20_000 + "x").should eq("x")
      Hwaro::Utils::TextUtils.strip_html("#{"<script " * 100_000}>x").should eq("x")
      Hwaro::Utils::TextUtils.strip_html(%(<i aria-hidden="true">y</i>#{"<b " * 200_000}>x)).should eq("x")
      Hwaro::Utils::TextUtils.strip_html("x<b>\n<a #{%(aria-hidden="true" ) * 50_000}").should start_with("x")
      Hwaro::Utils::TextUtils.excerpt_text("#{"<h2 " * 200_000}>x").should eq("x")
      (Time.instant - t).should be < 10.seconds # quadratic took 16s+; slack for a loaded suite
    end

    it "still drops an element that follows a start tag with a stray quote" do
      Hwaro::Utils::TextUtils.excerpt_text("<h2 title=Bob's>A</h2> it's <pre>code</pre> b").should_not contain("code")
    end

    it "matches excerpt closers across case and whitespace without folding aria-hidden names" do
      html = %(Start<H2 id="title">Hidden</h2  ><Pre>Code</PRE>가<sup class="footnote-ref">1</SUP>나)
      Hwaro::Utils::TextUtils.excerpt_text(html).should eq("Start 가 나")
      hidden = %(<span aria-hidden="true">One</span><span aria-hidden="true">Two</SPAN>)
      Hwaro::Utils::TextUtils.strip_html(hidden).should eq("Two")
      Hwaro::Utils::TextUtils.excerpt_text("<H2>Unclosed").should eq("Unclosed")
    end

    it "stays linear on many closed aria-hidden elements" do
      # Footnote back-references and heading anchors: one closed element per
      # note. PCRE2 re-validated the whole subject's UTF-8 on every match.
      html = %(<p>café<sup aria-hidden="true">x</sup></p>) * 40_000
      t = Time.instant
      text = Hwaro::Utils::TextUtils.strip_html(html)
      (Time.instant - t).should be < 5.seconds # quadratic took 20s+
      text.scan("café").size.should eq(40_000)
      text.should_not contain("x")
    end

    it "strips simple tags" do
      Hwaro::Utils::TextUtils.strip_html("<p>Hello</p>").should eq("Hello")
    end

    it "strips nested tags" do
      Hwaro::Utils::TextUtils.strip_html("<p>Hello <b>World</b></p>").should eq("Hello World")
    end

    it "normalizes whitespace" do
      Hwaro::Utils::TextUtils.strip_html("<p>  hello   world  </p>").should eq("hello world")
    end

    it "adds space at tag boundaries between words" do
      Hwaro::Utils::TextUtils.strip_html("<p>Hello</p><p>World</p>").should eq("Hello World")
    end

    it "handles self-closing tags" do
      Hwaro::Utils::TextUtils.strip_html("Hello<br/>World").should eq("Hello World")
    end

    it "returns plain text unchanged" do
      Hwaro::Utils::TextUtils.strip_html("no tags here").should eq("no tags here")
    end

    it "handles empty string" do
      Hwaro::Utils::TextUtils.strip_html("").should eq("")
    end

    it "handles tags with attributes" do
      Hwaro::Utils::TextUtils.strip_html("<a href=\"url\">link</a>").should eq("link")
    end

    # `aria-hidden="true"` marks decoration a screen reader skips, and every
    # plain-text projection (search index, feed summaries, excerpts) must skip
    # it too. Both emitters live in rendered page content: the heading anchor
    # link that `insert_anchor_links` adds, and the line-number gutter from
    # `[highlight] line_numbers`.
    it "drops the heading anchor link that insert_anchor_links adds" do
      html = %(<h2 id="x">Title <a class="anchor" href="#x" aria-hidden="true">🔗</a></h2>)
      Hwaro::Utils::TextUtils.strip_html(html).should eq("Title")
    end

    it "drops the code-block line-number gutter" do
      html = %(<span class="line"><span class="ln" aria-hidden="true">1 </span>a = 1</span>) +
             %(<span class="line"><span class="ln" aria-hidden="true">2 </span>b = 2</span>)
      Hwaro::Utils::TextUtils.strip_html(html).should eq("a = 1 b = 2")
    end

    it "accepts single-quoted and extra attributes on the marked element" do
      Hwaro::Utils::TextUtils.strip_html(%(a<i class='x' aria-hidden='true' role="img">★</i>b)).should eq("a b")
    end

    it "keeps an element whose aria-hidden is false" do
      Hwaro::Utils::TextUtils.strip_html(%(<span aria-hidden="false">kept</span>)).should eq("kept")
    end

    it "keeps text that merely mentions aria-hidden" do
      Hwaro::Utils::TextUtils.strip_html("<p>set aria-hidden=\"true\" on it</p>")
        .should eq("set aria-hidden=\"true\" on it")
    end
  end

  describe ".strip_html (extended)" do
    it "handles unclosed tag at end" do
      Hwaro::Utils::TextUtils.strip_html("Hello <b>world").should eq("Hello world")
    end

    it "handles tag-only input" do
      Hwaro::Utils::TextUtils.strip_html("<div><span></span></div>").should eq("")
    end

    it "does not add space before punctuation after tag" do
      Hwaro::Utils::TextUtils.strip_html("Hello</b>!").should eq("Hello!")
    end

    it "handles deeply nested tags" do
      Hwaro::Utils::TextUtils.strip_html("<div><p><span><b><i>deep</i></b></span></p></div>").should eq("deep")
    end

    it "handles multiple consecutive tags" do
      Hwaro::Utils::TextUtils.strip_html("<br/><br/><hr/>Text").should eq("Text")
    end

    it "handles mixed inline and block tags" do
      Hwaro::Utils::TextUtils.strip_html("<p>Para 1</p><p>Para 2</p>").should eq("Para 1 Para 2")
    end

    it "handles tags with complex attributes" do
      Hwaro::Utils::TextUtils.strip_html("<a href=\"url\" class=\"link\" data-x=\"y\">text</a>").should eq("text")
    end

    it "handles > in text content (treated as tag close)" do
      # The simple parser treats < as tag-open and > as tag-close,
      # so bare > in text gets consumed as a tag boundary
      Hwaro::Utils::TextUtils.strip_html("a > b").should eq("a b")
    end

    # Regression: an HTML comment's body (author-hidden text) was published
    # as text in og:description, search.json and feeds, and `alt="a > b"`
    # leaked the attribute tail after the quoted `>`.
    describe "comments and quoted attributes" do
      it "drops HTML comments, including commented-out markup" do
        Hwaro::Utils::TextUtils.strip_html("Visible.<!-- <p>SECRET</p> -->Tail").should eq("Visible. Tail")
        Hwaro::Utils::TextUtils.strip_html("a <!-- TODO: rewrite -> later --> b").should eq("a b")
        Hwaro::Utils::TextUtils.strip_html("a<!---->b").should eq("a b")
      end

      it "drops an unterminated comment to the end" do
        Hwaro::Utils::TextUtils.strip_html("Visible <!-- never closed <p>x</p>").should eq("Visible")
      end

      it "does not end a tag at a > inside a quoted attribute" do
        Hwaro::Utils::TextUtils.strip_html(%(<img src="/a.png" alt="Home > Docs" width="10"> Tail)).should eq("Tail")
        Hwaro::Utils::TextUtils.strip_html(%(<a title='a > b' href="x">link</a>)).should eq("link")
      end

      it "drops a <script> with tens of thousands of quoted attributes without exhausting the regex stack" do
        html = %(<script #{%(a="" ) * 30_000}>var x = 1;</script>Tail)
        Hwaro::Utils::TextUtils.strip_html(html).should eq("Tail")
      end

      it "keeps a < that does not start a tag as text" do
        Hwaro::Utils::TextUtils.strip_html("1 < 2 and x<3").should eq("1 < 2 and x<3")
      end
    end

    # Regression: every tag boundary became a space, splitting words at
    # inline markup (Korean particles after **bold**, H<sub>2</sub>O, Ctrl+<kbd>C</kbd>).
    describe "inline tags" do
      it "does not split words at inline markup" do
        Hwaro::Utils::TextUtils.strip_html("<strong>한글</strong>은 <em>강조</em>가 <code>code</code>를 쓴다").should eq("한글은 강조가 code를 쓴다")
        Hwaro::Utils::TextUtils.strip_html("H<sub>2</sub>O and <b>bold</b>ness").should eq("H2O and boldness")
        Hwaro::Utils::TextUtils.strip_html("Ctrl+<kbd>C</kbd>").should eq("Ctrl+C")
        Hwaro::Utils::TextUtils.strip_html("<p>a<span>b</span>c</p>").should eq("abc")
      end

      it "still separates at block, void and unknown tags" do
        Hwaro::Utils::TextUtils.strip_html("a<br>b<hr>c").should eq("a b c")
        Hwaro::Utils::TextUtils.strip_html("<ul><li>a</li><li>b</li></ul>").should eq("a b")
        Hwaro::Utils::TextUtils.strip_html("<table><tr><td>a</td><td>b</td></tr></table>").should eq("a b")
        Hwaro::Utils::TextUtils.strip_html("a<img src=x>b").should eq("a b")
        Hwaro::Utils::TextUtils.strip_html("a<my-widget>b</my-widget>c").should eq("a b c")
        Hwaro::Utils::TextUtils.strip_html("<p>a</p><p>b</p><div>c</div>").should eq("a b c")
      end

      it "separates a block boundary from a following quote, bracket or emoji" do
        Hwaro::Utils::TextUtils.strip_html(%(<ul><li>a</li><li>"b"</li><li>(c)</li><li>✅ d</li></ul>)).should eq(%(a "b" (c) ✅ d))
        Hwaro::Utils::TextUtils.strip_html(%(Line one<br>"after")).should eq(%(Line one "after"))
        Hwaro::Utils::TextUtils.strip_html("<p>中文</p>。").should eq("中文。")
      end

      it "matches tag names case-insensitively" do
        Hwaro::Utils::TextUtils.strip_html("a<B>b</B>c").should eq("abc")
        Hwaro::Utils::TextUtils.strip_html("a<P>b</P>c").should eq("a b c")
      end
    end

    # Raw-text elements: <style>/<script> bodies are code, not display text,
    # and must be dropped along with their tags. Otherwise the CSS/JS source
    # leaks into search indexes, feed summaries, and excerpts.
    it "drops <style> element bodies, keeping surrounding text" do
      input = "<style>.gallery { display: grid; gap: 10px; }</style><p>Real text</p>"
      Hwaro::Utils::TextUtils.strip_html(input).should eq("Real text")
    end

    it "drops <script> element bodies, keeping surrounding text" do
      input = "<p>Before</p><script>console.log(\"x\"); var y = 1;</script><p>After</p>"
      Hwaro::Utils::TextUtils.strip_html(input).should eq("Before After")
    end

    it "drops multi-line and attributed <style>/<script> blocks" do
      input = <<-HTML
        <style type="text/css">
          .a { color: red; }
          .b { color: blue; }
        </style>
        <h1>Heading</h1>
        <script src="x.js">
          if (a < b) { doThing(); }
        </script>
        Tail
        HTML
      Hwaro::Utils::TextUtils.strip_html(input).should eq("Heading Tail")
    end

    it "is case-insensitive for raw-text element names" do
      input = "<STYLE>.x{}</STYLE><p>Kept</p><SCRIPT>bad()</SCRIPT>"
      Hwaro::Utils::TextUtils.strip_html(input).should eq("Kept")
    end

    # Pin the documented intentional fall-through (src/utils/text_utils.cr:174-175):
    # RAW_TEXT_ELEMENT only matches a balanced <script>/<style>...</tag> pair, so an
    # unterminated raw-text element does NOT match and its code body leaks through the
    # tag stripper as text. These lock that behavior so a future regex edit can't
    # silently widen the leak or regress the balanced case.
    it "leaks the body of an unterminated <script> (documented fall-through)" do
      Hwaro::Utils::TextUtils.strip_html("<p>a</p><script>var x = 1;").should eq("a var x = 1;")
    end

    it "leaks the body of an unterminated <style> at EOF (documented fall-through)" do
      Hwaro::Utils::TextUtils.strip_html("<style>.x{color:red}").should eq(".x{color:red}")
    end

    # Plain ASCII runs are copied in one write; these pin the run's edges.
    it "ends a copied run at a non-tag `<`, a bare `>`, whitespace and non-ASCII" do
      Hwaro::Utils::TextUtils.strip_html("a<3 b>c\td한e").should eq("a<3 bc d한e")
      Hwaro::Utils::TextUtils.strip_html("<p>x</p>.y").should eq("x.y")
    end
  end

  describe ".cjk_char?" do
    it "returns true for CJK Unified Ideograph" do
      Hwaro::Utils::TextUtils.cjk_char?('中').should be_true
    end

    it "returns true for Hangul syllable" do
      Hwaro::Utils::TextUtils.cjk_char?('한').should be_true
    end

    it "returns true for Hiragana" do
      Hwaro::Utils::TextUtils.cjk_char?('あ').should be_true
    end

    it "returns true for Katakana" do
      Hwaro::Utils::TextUtils.cjk_char?('ア').should be_true
    end

    it "returns false for ASCII letter" do
      Hwaro::Utils::TextUtils.cjk_char?('a').should be_false
    end

    it "returns false for digit" do
      Hwaro::Utils::TextUtils.cjk_char?('1').should be_false
    end

    it "returns false for accented letter" do
      Hwaro::Utils::TextUtils.cjk_char?('é').should be_false
    end
  end

  describe ".tokenize_cjk" do
    it "copies overlapping bigrams around multibyte separators and malformed bytes" do
      text = "🔍가나다🙂中文語" + String.new(Bytes[0xFF]) + "世界"
      Hwaro::Utils::TextUtils.tokenize_cjk(text).should eq("🔍가나 나다🙂中文 文語�世界")
    end

    it "restarts overlapping pairs after punctuation and singletons" do
      Hwaro::Utils::TextUtils.tokenize_cjk("가나다라!中-あいう").should eq("가나 나다 다라!中-あい いう")
    end

    it "splits CJK run into overlapping bigrams" do
      Hwaro::Utils::TextUtils.tokenize_cjk("검색엔진").should eq("검색 색엔 엔진")
    end

    it "preserves non-CJK text" do
      Hwaro::Utils::TextUtils.tokenize_cjk("hello").should eq("hello")
    end

    it "handles mixed CJK and ASCII" do
      Hwaro::Utils::TextUtils.tokenize_cjk("hello世界测试").should eq("hello世界 界测 测试")
    end

    it "handles single CJK character" do
      Hwaro::Utils::TextUtils.tokenize_cjk("中").should eq("中")
    end

    it "handles two CJK characters" do
      Hwaro::Utils::TextUtils.tokenize_cjk("中文").should eq("中文")
    end

    it "handles empty string" do
      Hwaro::Utils::TextUtils.tokenize_cjk("").should eq("")
    end

    it "handles pure ASCII" do
      Hwaro::Utils::TextUtils.tokenize_cjk("abc def").should eq("abc def")
    end

    it "handles multiple CJK runs separated by ASCII" do
      Hwaro::Utils::TextUtils.tokenize_cjk("한글test테스트").should eq("한글test테스 스트")
    end

    it "handles CJK run of exactly 3 characters" do
      Hwaro::Utils::TextUtils.tokenize_cjk("가나다").should eq("가나 나다")
    end

    it "handles mixed hiragana and kanji" do
      Hwaro::Utils::TextUtils.tokenize_cjk("あ漢字").should eq("あ漢 漢字")
    end
  end

  describe ".slugify with Unicode whitespace" do
    # `ascii_whitespace?` misses U+3000 (the CJK word separator) and U+00A0
    # (what `&nbsp;` decodes to), so those characters were dropped and the
    # words on either side were welded into one slug segment.
    it "treats the ideographic space as a separator" do
      Hwaro::Utils::TextUtils.slugify("日本語\u{3000}テスト").should eq("日本語-テスト")
    end

    it "treats a non-breaking space as a separator" do
      Hwaro::Utils::TextUtils.slugify("Hello\u{00A0}World").should eq("hello-world")
    end

    it "treats an em space as a separator" do
      Hwaro::Utils::TextUtils.slugify("a\u{2003}b").should eq("a-b")
    end

    it "collapses mixed ASCII and Unicode whitespace runs into one hyphen" do
      Hwaro::Utils::TextUtils.slugify("a \u{00A0} b").should eq("a-b")
    end

    it "does not emit a trailing hyphen for trailing Unicode whitespace" do
      Hwaro::Utils::TextUtils.slugify("한글 제목\u{3000}").should eq("한글-제목")
    end
  end

  describe ".cjk_char? (extended)" do
    it "returns true for CJK Extension A" do
      # U+3400 is in CJK Extension A range
      Hwaro::Utils::TextUtils.cjk_char?('\u{3400}').should be_true
    end

    it "returns true for CJK Compatibility" do
      # U+3300 is in CJK Compatibility range
      Hwaro::Utils::TextUtils.cjk_char?('\u{3300}').should be_true
    end

    it "returns true for CJK Compatibility Forms" do
      # U+FE30 is in CJK Compatibility Forms range
      Hwaro::Utils::TextUtils.cjk_char?('\u{FE30}').should be_true
    end

    it "returns false for space" do
      Hwaro::Utils::TextUtils.cjk_char?(' ').should be_false
    end

    it "returns false for emoji" do
      Hwaro::Utils::TextUtils.cjk_char?('😀').should be_false
    end
  end

  # Regression: a UTF-8 BOM (Notepad, PowerShell `>`, "UTF-8 with BOM") anchors
  # ahead of every parser hwaro feeds file text to — the `\A`-anchored front
  # matter fences, TOML's first token, JSON's first token — so leaving it in
  # place turned front matter into body text and made config/data files
  # unparseable.
  describe ".strip_bom" do
    it "removes a leading UTF-8 BOM" do
      Hwaro::Utils::TextUtils.strip_bom("\uFEFF+++\ntitle = \"x\"\n+++\n")
        .should eq("+++\ntitle = \"x\"\n+++\n")
    end

    it "leaves BOM-free content untouched" do
      Hwaro::Utils::TextUtils.strip_bom("+++\n").should eq("+++\n")
    end

    it "removes only the first BOM" do
      Hwaro::Utils::TextUtils.strip_bom("\uFEFF\uFEFFx").should eq("\uFEFFx")
    end

    it "leaves a BOM that is not at the start" do
      Hwaro::Utils::TextUtils.strip_bom("x\uFEFFy").should eq("x\uFEFFy")
    end

    it "handles an empty string" do
      Hwaro::Utils::TextUtils.strip_bom("").should eq("")
    end
  end

  describe ".count_words" do
    it "continues a partial ASCII word across non-ASCII bytes and bare closing brackets" do
      utils = Hwaro::Utils::TextUtils
      utils.count_words_and_cjk("one cafétéria two").should eq({3, 0})
      utils.count_words_and_cjk("one a>b 中日").should eq({4, 2})
      utils.count_words_and_cjk("one *café*<em>二</em> three").should eq({4, 1})
    end

    it "keeps ASCII word boundaries in mixed Korean and Latin prose" do
      128.times do |byte|
        char = byte.chr
        expected = case char
                   when ' ', '\t'..'\r', '#', '*', '_', '`', '[', ']', '(', ')', '~', '<', '|' then 2
                   else                                                                             1 # A lone '>' leaves the current word open.
                   end
        Hwaro::Utils::TextUtils.count_words("가#{char}b").should eq(expected), char.inspect
      end
    end

    it "does not read a `<` without a closing `>` as a tag" do
      # `a<b` used to enter tag mode and swallow everything up to the next `>`.
      Hwaro::Utils::TextUtils.count_words("if a<b then one two three four five six seven eight nine ten.\n\nsecond paragraph with more words.")
        .should eq(Hwaro::Utils::TextUtils.count_words("if a < b then one two three four five six seven eight nine ten.\n\nsecond paragraph with more words."))
      Hwaro::Utils::TextUtils.count_words("for (i=0;i<n;i++) { x }").should eq(6)
      Hwaro::Utils::TextUtils.count_words("x<y and a</b c").should eq(6)
    end

    it "still skips real tags, multi-line tags and comments" do
      Hwaro::Utils::TextUtils.count_words("<p>one two</p>").should eq(2)
      Hwaro::Utils::TextUtils.count_words("a <img\n  src=\"x.png\"\n  alt=\"q\"> b").should eq(2)
      Hwaro::Utils::TextUtils.count_words("a <!-- hidden words here --> b").should eq(2)
      Hwaro::Utils::TextUtils.count_words("a <!-- never closed b c d").should eq(7)
    end

    it "counts each Han/Kana character as a word, Hangul by spaces" do
      Hwaro::Utils::TextUtils.count_words("我爱北京天安门").should eq(7)
      Hwaro::Utils::TextUtils.count_words("今日は、いい天気です。").should eq(9)
      Hwaro::Utils::TextUtils.count_words("カタカナ ｶﾀｶﾅ").should eq(8)
      Hwaro::Utils::TextUtils.count_words("Hugo と hwaro").should eq(3)
      Hwaro::Utils::TextUtils.count_words("「中文」，（测试）！").should eq(4)
      Hwaro::Utils::TextUtils.count_words("안녕하세요 세계 입니다").should eq(3)
      Hwaro::Utils::TextUtils.count_words_and_cjk("hello 世界 wörld").should eq({4, 2})
      Hwaro::Utils::TextUtils.count_words("ＡＢＣ　１２３").should eq(2)
    end

    it "splits words on Unicode whitespace" do
      Hwaro::Utils::TextUtils.count_words("one\u00A0two\u3000three\u2003four").should eq(4)
    end

    it "reads non-ASCII and invalid UTF-8 bytes as word characters" do
      Hwaro::Utils::TextUtils.count_words("a <\u00E9 b> c").should eq(4)
      Hwaro::Utils::TextUtils.count_words(String.new(Bytes[0x61, 0x20, 0xFF, 0xFE, 0x20, 0x62])).should eq(3)
      Hwaro::Utils::TextUtils.count_words_and_cjk("x\u{1F600}y \u4E2D").should eq({2, 1})
    end
  end

  describe ".hide_userinfo" do
    it "drops only the credentials of a URL" do
      hide = ->(url : String) { Hwaro::Utils::TextUtils.hide_userinfo(url) }
      hide.call("https://user:t@ken@host/r.git").should eq("https://***@host/r.git")
      hide.call("https://ghp_x@github.com/o/r").should eq("https://***@github.com/o/r")
      hide.call("https://host/a@b").should eq("https://host/a@b")
      hide.call("https://user:to/k@en@host/r.git").should eq("https://***@host/r.git")
      hide.call("https://host:8080/@scope/pkg").should eq("https://host:8080/@scope/pkg")
      hide.call("git@github.com:o/r.git").should eq("git@github.com:o/r.git")
      hide.call("origin").should eq("origin")
    end
  end
end
