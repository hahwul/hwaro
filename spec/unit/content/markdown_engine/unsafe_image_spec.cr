require "../../../spec_helper"

# under safe mode an image with an unsafe
# destination closed its alt attribute early, so the alt text became
# attributes (`![x onerror=alert(1)//](javascript:x)` => a live onerror).

describe "Native Markdown safe-mode image with an unsafe destination" do
  it "keeps the alt text inside the alt attribute" do
    html = Hwaro::Content::MarkdownEngine.to_html("![x onerror=alert(1)//](javascript:x)", Hwaro::Content::MarkdownEngine::Options.new(safe: true))
    html.should eq(%(<p><img src="" alt="x onerror=alert(1)//" /></p>\n))
  end

  it "leaves safe destinations unchanged" do
    html = Hwaro::Content::MarkdownEngine.to_html(%(![a](/a.png "t")), Hwaro::Content::MarkdownEngine::Options.new(safe: true))
    html.should eq(%(<p><img src="/a.png" alt="a" title="t" /></p>\n))
  end
end
