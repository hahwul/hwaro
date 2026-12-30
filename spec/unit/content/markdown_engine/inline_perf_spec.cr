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
end
