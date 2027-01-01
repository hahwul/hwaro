require "../../../spec_helper"

class Hwaro::Content::MarkdownEngine::Inline
  def self.test_special?(byte : UInt8) : Bool
    TRIGGER[byte]
  end
end

describe Hwaro::Content::MarkdownEngine::Inline do
  it "uses only syntax bytes to interrupt a plain run" do
    triggers = "\n`[]\\!<&*_'\"".to_slice
    256.times do |value|
      byte = value.to_u8
      Hwaro::Content::MarkdownEngine::Inline.test_special?(byte).should eq(triggers.includes?(byte))
    end
  end

  it "resumes plain text at multibyte boundaries" do
    Hwaro::Content::MarkdownEngine.to_html("시작*한글*끝`한글`끝").should eq(
      "<p>시작<em>한글</em>끝<code>한글</code>끝</p>\n")
  end

  it "keeps a mismatched backtick index usable across spans and resets it between paragraphs" do
    text = "a `one` ``two ` ticks`` ```open `last`\n\n``next``"
    Hwaro::Content::MarkdownEngine.to_html(text).should eq(
      "<p>a <code>one</code> <code>two ` ticks</code> ```open <code>last</code></p>\n<p><code>next</code></p>\n")
  end

  it "preserves soft and hard breaks in buffered and contiguous text" do
    input = "> first\n> 둘\n> three\n\none  \ntwo\nthree \nfour\n\n- one\n  two"
    Hwaro::Content::MarkdownEngine.to_html(input).should eq(
      "<blockquote>\n<p>first\n둘\nthree</p>\n</blockquote>\n<p>one<br />\ntwo\nthree\nfour</p>\n<ul>\n<li>one\ntwo</li>\n</ul>\n")
  end

  it "treats line endings as spaces before trimming inline code" do
    # The block parser already removed indentation at the start of each line.
    input = "start `\n가\n나\n` and ` \n ` and ` \nhi\n `"
    Hwaro::Content::MarkdownEngine.to_html(input).should eq(
      "<p>start <code>가 나</code> and <code>  </code> and <code> hi</code></p>\n")
  end

  it "finds HTML and autolinks after skipped leaves and across paragraph resets" do
    input = "*plain* <x-y>t</x-y>\n\n> plain\n> \n> [text][ref]\n\n<me@a.test> <ab:c> <i>\n\n[ref]: /x"
    targets = [] of String
    Hwaro::Content::MarkdownEngine.each_target(input, false) { |value, _| targets << value }
    targets.should eq(["<x-y>", "</x-y>", "/x", "mailto:me@a.test", "ab:c", "<i>"])
  end
end
