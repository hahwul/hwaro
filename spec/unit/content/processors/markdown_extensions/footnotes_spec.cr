require "../../../../spec_helper"

describe Hwaro::Content::Processors::MarkdownExtensions do
  describe ".preprocess_footnotes" do
    it "counts only unescaped references after Unicode text and odd backslash runs" do
      config = Hwaro::Models::MarkdownConfig.new
      md = "본문\\[^n] \\\\[^n] \\\\\\[^n] [^N]\n\n[^n]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should start_with("<p>본문[^n] \\<sup")
      html.scan("footnote-ref").size.should eq(2)
      html.scan("footnote-backref").size.should eq(2)
      html.should_not contain("&lt;sup")
    end

    it "keeps footnotes with empty bodies linked with and without a final newline" do
      config = Hwaro::Models::MarkdownConfig.new
      ["", "\n", "   \r\n", "\n[^b]: second"].each do |ending|
        html, _ = Hwaro::Processor::Markdown.render("First[^a] second[^b]\n\n[^a]:#{ending}", markdown_config: config)
        html.should contain(%(<li id="fn-a">))
        html.should contain(%(href="#fnref-a"))
        html.should_not contain("HWARO-")
      end
    end

    it "round trips entity-like text in labels and literal code in bodies" do
      md = "Test[^a&#58;b]\n\n[^a&#58;b]: `&#10; &#58; &#45;&#45; &amp;`"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain(%(id="fn-a&amp;#58;b"))
      html.should contain(%(href="#fnref-a&amp;#58;b"))
      html.should contain("<code>&amp;#10; &amp;#58; &amp;#45;&amp;#45; &amp;amp;</code>")
    end

    it "keeps distinct anchors when labels normalize alike or resemble a repeated reference" do
      ["[^a b] [^a-b] [^a b]", "[^a] [^a] [^a-2]", "[^a-2] [^a] [^a]"].each do |refs|
        md = "#{refs}\n\n[^a b]: spaced\n[^a-b]: dashed\n[^a]: single\n[^a-2]: numbered"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
        ids = html.scan(/ id="([^"]+)"/).map(&.[1])
        ids.uniq.size.should eq(5)
        html.scan(/ href="#([^"]+)"/).map(&.[1]).uniq!.sort!.should eq(ids.sort)
      end
    end

    it "distinguishes escaped footnote markers from escaped backslashes in tables and definitions" do
      config = Hwaro::Models::MarkdownConfig.new
      [false, true].each do |safe|
        config.safe = safe
        (1..4).each do |count|
          sample = "#{"\\" * count}[^a] [^a]"
          ["A | B\n- | -\n#{sample} | end", "Term\n: #{sample}"].each do |body|
            md = "#{body}\n\n[^a]: note"
            html, _ = Hwaro::Processor::Markdown.render(md, safe: safe, markdown_config: config)
            html.scan("footnote-backref").size.should eq(count.odd? ? 1 : 2)
            HTML.unescape(html).should contain(("\\" * (count // 2)) + (count.odd? ? "[^a] <sup" : "<sup"))
          end
        end
      end
    end

    it "keeps escaped carets literal in table cells alongside code, links and real notes" do
      md = "A | B\n- | -\n[\\^a] \\[\\^a] `[^a]` | [go](/a) [^a]\n\n[^a]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      HTML.unescape(html).should contain("<td>[^a] [^a] <code>[^a]</code></td>")
      html.should contain(%(<a href="/a">go</a> <sup))
      html.scan("footnote-backref").size.should eq(1)
    end

    it "leaves a reference inside a multiline code span literal and counts the real one" do
      md = "``line ` one\n[^a]`` then [^a]\n\n[^a]: real"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain("<code>line ` one [^a]</code> then <sup")
      html.scan("footnote-backref").size.should eq(1)
    end

    it "preserves inline links with a footnote-shaped label and counts an adjacent reference" do
      md = "Follow [^a](/go) then [^a](unfinished\n\n[^a]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain(%(<a href="/go">^a</a> then <sup))
      html.scan("footnote-backref").size.should eq(1)
    end

    it "keeps a definition inside a wrapped code span without hiding text in later blocks" do
      md = "`line\n[^a]: example` see [^a]\n\nx`\n# Heading [^a] `\n\n[^a]: actual"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain("<code>line [^a]: example</code> see <sup")
      html.should contain("<p>actual <a")
      html.scan("footnote-backref").size.should eq(2)
    end

    it "preserves numbered labels when no repeat actually needs their id" do
      ["[^a] [^a-2025]", "[^a-2025] [^a]"].each do |refs|
        md = "#{refs} [jump](#fn-a-2025)\n\n[^a]: one\n[^a-2025]: two"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
        html.should contain(%(id="fn-a"))
        html.should contain(%(id="fn-a-2025"))
      end
    end

    it "counts real notes between a wrapped span and an inline code sample" do
      ["[^a]", "example"].each do |body|
        md = "`line\n#{body} end` [^a] `sample`\n\n[^a]: note"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
        html.should contain("<code>line #{body} end</code> <sup")
        html.scan("footnote-backref").size.should eq(1)
      end
    end

    it "ignores backticks inside link titles, definitions and inline HTML" do
      [%(A [link](/go "`")), %([link]: /go "`"), %(<span title="`">ok</span>), "A <!-- ` -->"].each do |first|
        md = "#{first}\nTest [^x] `code`\n\n[^x]: real"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
        html.should contain("Test <sup")
        html.should contain("<p>real <a")
      end
    end

    it "does not start a wrapped span inside a definition or its continuation" do
      ["[^x]: Press the ` key.", "[^x]: keyboard\n    Press the ` key.", "Intro\n[^x]: Press the ` key."].each do |body|
        html, _ = Hwaro::Processor::Markdown.render("#{body}\nHit [^x], then `go`.", markdown_config: Hwaro::Models::MarkdownConfig.new)
        html.should contain("Hit <sup")
        html.should contain("Press the ` key.")
      end
    end

    it "leaves definition examples in raw HTML intact" do
      md = "Example[^x]\n\n<div>\n[^x]: example\n</div>\n\n[^x]: actual"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain("<div>\n[^x]: example\n</div>")
      html.should contain("<p>actual <a")
    end

    it "stays linear in the footnote count on a long page" do
      # Each note's marker comment was appended with `result +=`, recopying
      # the whole page per note.
      content = String.build do |io|
        40_000.times { |i| io << "Paragraph #{i} with some filler text to make the page long[^n#{i}].\n\n[^n#{i}]: Note #{i}\n\n" }
      end
      t = Time.instant
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      (Time.instant - t).should be < 5.seconds # quadratic took 15s+
      result.should contain("<!--HWARO-FN:n0:1.1:Note 0-->\n<!--HWARO-FN:n1:2.1:Note 1-->\n")
      result.should end_with("<!--HWARO-FN:n39999:40000.1:Note 39999-->\n<!--HWARO-FOOTNOTES-END-->\n")
    end

    it "renders the footnotes of a page that ends inside an unclosed fence" do
      # CommonMark runs an unclosed fence to the end of the page, so the
      # appended marker block became code text: the engine comments showed
      # on the page and the footnotes section was never built.
      config = Hwaro::Models::MarkdownConfig.new
      %w[``` ~~~~].each do |fence|
        html, _ = Hwaro::Processor::Markdown.render("Text[^1]\n\n[^1]: the note\n\n#{fence}\ncode\n", markdown_config: config)
        html.should_not contain("HWARO-")
        html.should contain(%(<pre><code>code\n</code></pre>))
        html.should contain(%(<li id="fn-1">\n<p>the note))
      end
    end

    it "renders the footnotes of a page that ends inside an unclosed <pre> or <script>" do
      # A raw <pre>/<script>/<style>/<textarea> block also runs to the end of
      # the page, so the footnotes section was emitted inside it (as <pre>
      # text, or as script source), and safe mode omitted it with the block.
      config = Hwaro::Models::MarkdownConfig.new
      html, _ = Hwaro::Processor::Markdown.render("Text[^1]\n\n[^1]: the note\n\n<pre>\ncode\n", markdown_config: config)
      html.should contain(%(<pre>\ncode\n</pre><section class="footnotes">))
      html, _ = Hwaro::Processor::Markdown.render("Text[^1]\n\n[^1]: the note\n\n<SCRIPT>\nlet a = 1", markdown_config: config)
      html.should contain(%(<SCRIPT>\nlet a = 1\n</script><section class="footnotes">))
      config.safe = true
      html, _ = Hwaro::Processor::Markdown.render("Text[^1]\n\n[^1]: the note\n\n<pre>\ncode\n", safe: true, markdown_config: config)
      html.should contain(%(<li id="fn-1">\n<p>the note))
    end

    it "keeps the footnotes in safe mode when the page ends with raw HTML and no newline" do
      # The marker block joined the raw HTML block on the last line, which
      # safe mode omits whole, so the section silently disappeared.
      config = Hwaro::Models::MarkdownConfig.new
      config.safe = true
      html, _ = Hwaro::Processor::Markdown.render("Text[^1]\n\n[^1]: the note\n\n<div>raw</div>", safe: true, markdown_config: config)
      html.should contain(%(<li id="fn-1">\n<p>the note))
      with_newline, _ = Hwaro::Processor::Markdown.render("Text[^1]\n\n[^1]: the note\n\n<div>raw</div>\n", safe: true, markdown_config: config)
      html.should eq(with_newline)
    end
  end

  it "collects long continued notes in linear space and ignores duplicate bodies" do
    input = "ref[^n]\n\n[^n]: start\n" + "    another word\n" * 2000 + "\n\tend\n[^n]: ignored\n    ignored too"
    before = GC.stats.total_bytes
    result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(input)
    (GC.stats.total_bytes - before).should be < 6 * 1024 * 1024
    result.should contain("<!--HWARO-FN:n:1.1:start" + "&#10;another word" * 2000 + "&#10;&#10;end-->")
    result.should_not contain("ignored")
  end
end
