require "spec"
require "../../../src/utils/text_utils"

# =============================================================================
# Automatic-summary text helpers (Utils::TextUtils.excerpt_text /
# truncate_excerpt). The page-level precedence and the build-level wiring
# are covered by spec/unit/auto_summary_spec.cr and
# spec/functional/auto_summary_spec.cr; this file pins the text rules.
# =============================================================================

private ELLIPSIS = "…"

describe Hwaro::Utils::TextUtils do
  describe ".collapse_whitespace" do
    it "trims edges and collapses only changed interior runs" do
      utils = Hwaro::Utils::TextUtils
      utils.collapse_whitespace("　한글 文書 🙂\n").should eq("한글 文書 🙂")
      utils.collapse_whitespace("　A B\tC D　E\u2028 F\r\n").should eq("A B C D E F")
      utils.collapse_whitespace("\t　\u00A0").should eq("")
      utils.collapse_whitespace(" a  b\xFF\tc ").should eq("a b� c")
    end
  end

  describe ".excerpt_text" do
    it "strips tags, decodes entities and collapses whitespace" do
      html = "<p>Hello &amp; <em>world</em>,\n\n  it&#39;s   <strong>fine</strong>.</p>"
      Hwaro::Utils::TextUtils.excerpt_text(html).should eq("Hello & world, it's fine.")
    end

    # Regression: the skipped-<img> pattern ended at the first `>`, so
    # `alt="Home > Docs"` left `Docs" width="10"` in the summary.
    it "drops an img whose quoted attribute contains >" do
      html = %(<p>Visible <img src="/a.png" alt="Home > Docs" width="10"> Tail.</p><h2 title='a > b'>Heading</h2><p>End.</p>)
      Hwaro::Utils::TextUtils.excerpt_text(html).should eq("Visible Tail. End.")
    end

    it "drops code blocks, script, style, figure, img and heading content but keeps inline code" do
      html = <<-HTML
        <h1 id="t">Title Heading</h1>
        <p>Lead paragraph.</p>
        <pre><code class="language-crystal">puts "CODE BLOCK"</code></pre>
        <p>Inline <code>INLINE_CODE</code> here.</p>
        <figure><img src="/a.png" alt="ALT TEXT"><figcaption>CAPTION</figcaption></figure>
        <img src="/b.png" alt="LONE ALT">
        <script>var SCRIPT = 1;</script>
        <style>.STYLE {}</style>
        <h2>Second Heading</h2>
        <p>Tail paragraph.</p>
        HTML
      text = Hwaro::Utils::TextUtils.excerpt_text(html)
      text.should eq("Lead paragraph. Inline INLINE_CODE here. Tail paragraph.")
      %w[Title Heading BLOCK ALT CAPTION LONE SCRIPT STYLE Second].each do |leak|
        text.should_not contain(leak)
      end
    end

    it "drops display math, footnote markers and the footnotes section but keeps inline math" do
      html = <<-HTML
        <p>Euler<sup class="footnote-ref"><a href="#fn-1" id="fnref-1">[1]</a></sup> wrote <span class="math math-inline">(e^{ipi})</span> first.</p>
        <div class="math math-display">[x^2]</div>
        <section class="footnotes">
        <hr>
        <ol><li id="fn-1">FOOTNOTE BODY</li></ol>
        </section>
        HTML
      Hwaro::Utils::TextUtils.excerpt_text(html).should eq("Euler wrote (e^{ipi}) first.")
    end

    it "drops mermaid diagram source like a code block" do
      html = %(<p>Intro.</p>\n<div class="mermaid">graph TD\nA--&gt;B\n</div>\n<p>Outro.</p>)
      Hwaro::Utils::TextUtils.excerpt_text(html).should eq("Intro. Outro.")
    end

    it "never reads a decoded entity as markup" do
      # `&lt;script&gt;` is literal text in the rendered HTML; decoding
      # happens after stripping so it survives as characters.
      Hwaro::Utils::TextUtils.excerpt_text("<p>use &lt;b&gt; sparingly</p>").should eq("use <b> sparingly")
    end
  end

  describe ".cjk_dominant?" do
    it "is true for Korean, Japanese and Chinese prose" do
      Hwaro::Utils::TextUtils.cjk_dominant?("정적 사이트 생성기 hwaro").should be_true
      Hwaro::Utils::TextUtils.cjk_dominant?("静的サイトジェネレーター").should be_true
      Hwaro::Utils::TextUtils.cjk_dominant?("静态网站生成器").should be_true
    end

    it "is false for Latin prose with a few CJK characters" do
      Hwaro::Utils::TextUtils.cjk_dominant?("The word 火 means fire in Chinese.").should be_false
      Hwaro::Utils::TextUtils.cjk_dominant?("").should be_false
    end
  end

  describe ".truncate_excerpt" do
    it "returns the text untouched when it fits" do
      text, cut = Hwaro::Utils::TextUtils.truncate_excerpt("one two three", 3, ELLIPSIS)
      text.should eq("one two three")
      cut.should be_false
    end

    it "cuts space-delimited text at a word boundary and appends the ellipsis" do
      text, cut = Hwaro::Utils::TextUtils.truncate_excerpt("one two three four five", 3, ELLIPSIS)
      text.should eq("one two three…")
      cut.should be_true
    end

    # CJK text is measured in characters at twice the setting, and doubling
    # a "no limit" `summary_length` overflowed Int32.
    it "takes a huge length for CJK text without overflowing" do
      text, cut = Hwaro::Utils::TextUtils.truncate_excerpt("이것은 한국어 본문입니다", Int32::MAX, ELLIPSIS)
      text.should eq("이것은 한국어 본문입니다")
      cut.should be_false
    end

    it "uses the configured ellipsis verbatim" do
      text, _ = Hwaro::Utils::TextUtils.truncate_excerpt("a b c d", 2, " [more]")
      text.should eq("a b [more]")
    end

    it "trims trailing punctuation before the ellipsis" do
      text, _ = Hwaro::Utils::TextUtils.truncate_excerpt("First clause, second clause; third.", 2, ELLIPSIS)
      text.should eq("First clause…")
      text, _ = Hwaro::Utils::TextUtils.truncate_excerpt("Alpha beta - gamma", 3, ELLIPSIS)
      text.should eq("Alpha beta…")
    end

    it "keeps sentence-ending punctuation" do
      text, _ = Hwaro::Utils::TextUtils.truncate_excerpt("Done. Next words here", 1, ELLIPSIS)
      text.should eq("Done.…")
    end

    it "counts CJK-dominant text in characters at twice the word setting" do
      korean = "하나둘셋넷다섯여섯일곱여덟아홉열" # 16 chars, no spaces
      text, cut = Hwaro::Utils::TextUtils.truncate_excerpt(korean, 5, ELLIPSIS)
      text.should eq("하나둘셋넷다섯여섯일#{ELLIPSIS}")
      text.chars.size.should eq(11)
      cut.should be_true

      fits, cut2 = Hwaro::Utils::TextUtils.truncate_excerpt(korean, 8, ELLIPSIS)
      fits.should eq(korean)
      cut2.should be_false
    end

    it "does not split a Latin word embedded in CJK text" do
      # 10 CJK chars, then "hwaro" starting at index 10; limit 6 words → 12 chars
      text, _ = Hwaro::Utils::TextUtils.truncate_excerpt("정적사이트생성기입니다hwaro입니다", 6, ELLIPSIS)
      text.should eq("정적사이트생성기입니다…")
    end

    it "never splits a multibyte sequence or a decoded entity" do
      emoji = "😀 " * 5 + "tail"
      text, _ = Hwaro::Utils::TextUtils.truncate_excerpt(emoji, 3, ELLIPSIS)
      text.should eq("😀 😀 😀…")
      text.valid_encoding?.should be_true

      amp, _ = Hwaro::Utils::TextUtils.truncate_excerpt("fish & chips & peas & beans", 4, ELLIPSIS)
      amp.should eq("fish & chips…")
    end

    it "cuts at the length-th word, and not when the text has exactly that many" do
      Hwaro::Utils::TextUtils.truncate_excerpt("one two three", 3, ELLIPSIS).should eq({"one two three", false})
      Hwaro::Utils::TextUtils.truncate_excerpt("one two three four", 3, ELLIPSIS).should eq({"one two three…", true})
      Hwaro::Utils::TextUtils.truncate_excerpt(" one\ttwo\u00A0 three four ", 2, ELLIPSIS).should eq({"one two…", true})
    end

    # Already-collapsed text is returned as is; an invalid byte must still be
    # rebuilt into U+FFFD like any other text.
    it "writes an invalid byte as U+FFFD even when the whitespace is already collapsed" do
      text, cut = Hwaro::Utils::TextUtils.truncate_excerpt("ab\xFFcd ef", 5, ELLIPSIS)
      text.should eq("ab\uFFFDcd ef")
      cut.should be_false
    end

    it "treats a non-positive length as no limit" do
      text, cut = Hwaro::Utils::TextUtils.truncate_excerpt("a b c", 0, ELLIPSIS)
      text.should eq("a b c")
      cut.should be_false
    end
  end
end
