require "spec"
require "../../../../src/content/markdown_engine"

private alias Entities = Hwaro::Content::MarkdownEngine::Entities

describe Hwaro::Content::MarkdownEngine::Entities do
  it "requires a whole name and a terminator in prose and link titles" do
    text = "&amp; &amp &amply; &fjlig; &CounterClockwiseContourIntegral;"
    Entities.unescape(text).should eq("& &amp &amply; fj ∳")
    html = Hwaro::Content::MarkdownEngine.to_html("[#{text}](/url '#{text}')")
    escaped = "&amp; &amp;amp &amp;amply; fj ∳"
    html.should eq(%(<p><a href="/url" title="#{escaped}">#{escaped}</a></p>\n))
  end

  it "limits decimal and hex references and preserves Windows-1252 mappings" do
    Entities.unescape("&#0000065; &#00000065; &#X000041; &#x0000041;").should eq("A &#00000065; A &#x0000041;")
    Entities.unescape("&#128; &#x9f; &#0; &#xDFFF; &#x110000; &#x1F4DD;").should eq("€ Ÿ � � � 📝")
    Entities.unescape("&#; &#x; &#-1; &#x+2; &#123").should eq("&#; &#x; &#-1; &#x+2; &#123")
  end

  it "handles backslashes once and leaves them literal in HTML IDs" do
    input = %q(\&copy; \\&amp; &#92;&copy; &amp;amp;)
    Entities.unescape(input).should eq(%q(&copy; \& \© &amp;))
    Entities.unescape(input, escapes: false).should eq(%q(\© \\& \© &amp;))
  end

  it "borrows query strings without replacements" do
    query = "/search?a=1&b=2&lang=en"
    Entities.unescape(query).should be(query)
  end
end
