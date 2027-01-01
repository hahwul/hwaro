require "../../../../spec_helper"

# The lazy `~~`, `==`, `++` (and, in table cells, footnotes and definition
# lists, `**`/`*`/`_`) patterns rescanned to the end of the line for every
# opener that never closes.
describe "inline delimiters that never close" do
  # 40k unclosed openers on one line took ~20 s each (a scan to the end of
  # the line per opener; ~10 s in a spec build); linear, they take ~30 ms.
  it "is linear in the number of openers that never close" do
    config = Hwaro::Models::MarkdownConfig.new
    config.ins = true
    config.mark = true
    {"~~a ", "==a ", "++a "}.each do |unit|
      elapsed = Time.measure { Hwaro::Content::Processors::MarkdownExtensions.preprocess(unit * 40_000 + "\n", config) }
      elapsed.should be < 500.milliseconds
    end
    elapsed = Time.measure { Hwaro::Content::Processors::InlineMarkdown.render("**a " * 40_000) }
    elapsed.should be < 500.milliseconds
  end
end

describe "strikethrough next to an HTML tag holding link syntax" do
  # The tag was stashed after its `](b)` link destination, so restoring the
  # destination first left the destination's placeholder in the output.
  it "keeps the tag's attribute intact" do
    html, _ = Hwaro::Processor::Markdown.render(%(<span title="see [a](b)">~~old~~ new</span>\n), markdown_config: Hwaro::Models::MarkdownConfig.new)
    html.should eq %(<p><span title="see [a](b)"><del>old</del> new</span></p>\n)
  end
end

describe "Markdown extensions in reference data" do
  it "keeps destinations and titles literal in definitions with escaped brackets and list prefixes" do
    config = Hwaro::Models::MarkdownConfig.new
    {"[go][a\\]b]\n\n[a\\]b]:", "[go][ref]\n\n- [ref]:"}.each do |prefix|
      md = %(#{prefix} /~~path~~ "~~title~~")
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain(%(<a href="/~~path~~" title="~~title~~">go</a>))
    end
  end

  it "does not let a backtick in a reference label open a code span" do
    config = Hwaro::Models::MarkdownConfig.new
    md = "[go][id`] and `~~code~~`\n\n[id`]: /u"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should eq(%(<p><a href="/u">go</a> and <code>~~code~~</code></p>\n))
  end
end

describe "Markdown link extension boundaries" do
  it "keeps strikethrough on the same side of a link boundary" do
    config = Hwaro::Models::MarkdownConfig.new
    {"[left ~~gone](u) end~~"     => %(<a href="u">left ~~gone</a> end~~),
     "~~start [gone~~ right](u)"  => %(~~start <a href="u">gone~~ right</a>),
     "~~[left ~~gone~~](u) end~~" => %(<del><a href="u">left <del>gone</del></a> end</del>),
    }.each do |md, expected|
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain(expected)
    end
  end
end

describe "Reference labels containing extension syntax" do
  it "keeps paired backticks literal in reference keys" do
    config = Hwaro::Models::MarkdownConfig.new
    md = "[go][`~~old~~`] ![pic][`~~old~~`]\n\n[`~~old~~`]: /u"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should eq(%(<p><a href="/u">go</a> <img src="/u" alt="pic" /></p>\n))
  end

  it "formats visible shortcut links without editing the key or the image description" do
    config = Hwaro::Models::MarkdownConfig.new
    {"", "[]"}.each do |suffix|
      md = "[pic ~~old~~]#{suffix} ![pic ~~old~~]#{suffix}\n\n[pic ~~old~~]: /url"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should eq(%(<p><a href="/url">pic <del>old</del></a> <img src="/url" alt="pic ~~old~~" /></p>\n))
    end
  end

  it "keeps reference link markup balanced" do
    config = Hwaro::Models::MarkdownConfig.new
    md = "[left ~~gone][r] end~~\n\n[r]: /url"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should eq(%(<p><a href="/url">left ~~gone</a> end~~</p>\n))
  end

  it "preserves autolink text and angle destination whitespace in generated cells and definitions" do
    config = Hwaro::Models::MarkdownConfig.new
    md = "A | B\n- | -\n<https://example.org/~~old~~> | [x](< /a b >)\n\nTerm\n: <https://example.org/a[^n]> ![y](<\ta b\t>)\n\n[^n]: n"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should contain(%(href="%20/a%20b%20"))
    html.should contain(%(src="%09a%20b%09"))
    html.should contain(%(href="https://example.org/~~old~~"))
    html.should_not contain("<del>")
    html.should_not contain("footnote-ref")
  end
end

describe "Shortcut references around code and task markers" do
  it "keeps the original key when a formatted label wraps" do
    config = Hwaro::Models::MarkdownConfig.new
    {"", "[]"}.each do |suffix|
      md = "> [a ~~b~~\n> c]#{suffix}\n\n[a ~~b~~ c]: /u"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain(%(<a href="/u">a <del>b</del>\nc</a>))
    end
  end

  it "keeps an adjacent wrapped code span separate from a reference" do
    md = "[x]`foo\n~~code~~`\n\n[x]: /u"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
    html.should eq(%(<p><a href="/u">x</a><code>foo ~~code~~</code></p>\n))
  end

  it "does not duplicate a lone backtick or consume a task marker" do
    config = Hwaro::Models::MarkdownConfig.new
    md = "[id`] ~~test~~\n\n- [x] Done\n\n[id`]: /u\n[x]: /x"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
    html.should contain(%(<a href="/u">id`</a> <del>test</del>))
    html.should contain(%(type="checkbox"))
  end

  it "keeps a strike marker inside a table link from pairing outside it" do
    md = "A | B\n- | -\n[left ~~gone](u) end~~ | b"
    html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
    html.should_not contain("<del>")
    html.should contain(%(</a> end~~))
  end
end

describe "Backticks in formatted reference keys" do
  it "does not turn an unmatched tick into code when preserving a shortcut key" do
    config = Hwaro::Models::MarkdownConfig.new
    {"", "[]"}.each do |suffix|
      {"`", "``", "`code`"}.each do |ticks|
        label = "~~x~~#{ticks}"
        md = "[#{label}]#{suffix} ~~more~~\n\n[#{label}]: /u"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
        visible = ticks == "`code`" ? "<code>code</code>" : ticks
        html.should eq(%(<p><a href="/u"><del>x</del>#{visible}</a> <del>more</del></p>\n))
      end
    end
  end
end
