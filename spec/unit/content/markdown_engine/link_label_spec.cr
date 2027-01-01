require "../../../spec_helper"

# A full reference link whose label is one
# character (`[text][1]`) fell through to a shortcut link on `[1]`.

describe "Native Markdown full reference link labels" do
  it "resolves one-character labels for links and images" do
    html = Hwaro::Content::MarkdownEngine.to_html("See [Crystal][1] and ![Logo][1].\n\n[1]: https://crystal-lang.org\n")
    html.should eq(%(<p>See <a href="https://crystal-lang.org">Crystal</a> and <img src="https://crystal-lang.org" alt="Logo" />.</p>\n))
  end

  it "still resolves collapsed and multi-character labels" do
    html = Hwaro::Content::MarkdownEngine.to_html("[x][] and [ab][cd].\n\n[x]: /x\n[cd]: /cd\n")
    html.should eq(%(<p><a href="/x">x</a> and <a href="/cd">ab</a>.</p>\n))
  end

  it "counts characters at the label limit and resets long scans between leaves" do
    label = "😀" * 999
    text = "[a][#{label}]\n\n[b][#{label}x]\n\n[#{label}]: /one\n[#{label}x]: /two"
    html = Hwaro::Content::MarkdownEngine.to_html(text)
    html.should start_with(%(<p><a href="/one">a</a></p>\n<p>[b][#{label}x]</p>))
    html.should_not contain(%(href="/two"))
  end

  it "keeps escaped closers inside long labels, destinations and titles" do
    prefix = "a" * 80
    text = "[x][#{prefix}\\]] [b](<#{prefix}\\>> '#{prefix}\\'')\n\n[#{prefix}\\]]: /url"
    Hwaro::Content::MarkdownEngine.to_html(text).should eq(
      %(<p><a href="/url">x</a> <a href="#{prefix}%3E" title="#{prefix}'">b</a></p>\n))
  end

  it "keeps failed lookahead independent of the size of the paragraph" do
    links = Hwaro::Content::MarkdownEngine::Links.new
    # A short title just past the old lookahead threshold, followed by a
    # long unrelated tail, used to allocate a four-byte index per byte.
    tail = "x" * 1_048_576
    links.start(%([a](/url "#{"t" * 80}" invalid) ) + tail)
    definition = "[#{tail}]: /url"
    before = GC.stats.total_bytes
    links.resolve(0, 3, false).should be_nil
    links.definitions(definition).should be(definition)
    (GC.stats.total_bytes - before).should be < 1_048_576
  end
end
