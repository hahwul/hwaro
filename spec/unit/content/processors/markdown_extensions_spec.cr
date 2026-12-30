require "../../../spec_helper"
require "../../../../src/content/processors/markdown_extensions"

private def make_config(**opts) : Hwaro::Models::MarkdownConfig
  config = Hwaro::Models::MarkdownConfig.new
  config.task_lists = opts[:task_lists]? || false
  config.footnotes = opts[:footnotes]? || false
  config.definition_lists = opts[:definition_lists]? || false
  config.mermaid = opts[:mermaid]? || false
  config.math = opts[:math]? || false
  config.admonitions = opts[:admonitions]? || false
  config.heading_ids = opts[:heading_ids]? || false
  config.ins = opts[:ins]? || false
  config.mark = opts[:mark]? || false
  config.sub = opts[:sub]? || false
  config.sup = opts[:sup]? || false
  config.attributes = opts[:attributes]? || false
  config
end

describe Hwaro::Content::Processors::MarkdownExtensions do
  describe "wrapped inline code" do
    it "keeps inline extension syntax literal in every part of a wrapped span" do
      config = make_config(ins: true, mark: true, sub: true, sup: true, math: true)
      md = "``~~first~~ `\n++add++ ==mark== H~2~ x^2^\n$math$`` and ~~real~~"
      [false, true].each do |safe|
        config.safe = safe
        html, _ = Hwaro::Processor::Markdown.render(md, safe: safe, markdown_config: config)
        html.should contain("<code>~~first~~ ` ++add++ ==mark== H~2~ x^2^ $math$</code> and <del>real</del>")
      end
    end

    it "formats prose between a closing backtick and the next inline example" do
      config = make_config(math: true)
      md = "> `한 줄\n> 다음` ~~real~~ $x$ `~~sample~~`"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain("<code>한 줄 다음</code> <del>real</del>")
      html.should contain(%(<span class="math math-inline">))
      html.should contain("<code>~~sample~~</code>")
    end

    it "preserves image attributes written as code and applies the next real ones" do
      config = make_config(attributes: true)
      md = "- `example\n  ![a](a.png){.demo}` ![b](b.png){.real}"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain("<code>example ![a](a.png){.demo}</code>")
      html.should contain(%(class="real"))
    end

    it "protects math, formatting and footnote syntax together" do
      config = make_config(footnotes: true, math: true)
      md = "`start\n[^n]: ~~example~~ $x$` [^n] `tail`\n\n[^n]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain("<code>start [^n]: ~~example~~ $x$</code> <sup")
      html.scan("footnote-backref").size.should eq(1)
    end

    it "does not open a wrapped code span at a backtick inside math" do
      config = make_config(math: true)
      md = "$\\text{`}$\nRead ~~real~~ `value`"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain(%(<span class="math math-inline">))
      html.should contain("Read <del>real</del> <code>value</code>")
    end

    it "escapes display math around backticks even across Markdown block boundaries" do
      config = make_config(math: true)
      ["", "# label\n"].each do |prefix|
        md = "$$\n#{prefix}`a < b\nc & d` x\n$$"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
        html.should contain("`a &lt; b\nc &amp; d` x")
      end
    end

    it "keeps dollar signs in code and link destinations out of math" do
      config = make_config(math: true, footnotes: true)
      ["`$HOME`", "[home](/$HOME)"].each do |prefix|
        md = "#{prefix} and `dir=$HOME\n[^n]: example` [^n]\n\n[^n]: real"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
        html.should contain("<code>dir=$HOME [^n]: example</code> <sup")
        html.should contain("<p>real ")
      end
    end

    it "recognizes display math across blocks before reading code on the next line" do
      config = make_config(math: true)
      md = "$$\n# label\nx = `\n$$\nRead ~~real~~ `sample`"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
      html.should contain(%(class="math math-display"))
      html.should contain("Read <del>real</del> <code>sample</code>")
    end

    it "keeps physical line boundaries and leaves unrelated ticks in separate blocks alone" do
      config = make_config(mark: true)
      md = "==before `first\nlast` after==\n\nunmatched `\n# ==heading== `\n\n`start\n==code==`"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(md, config)
      result.should eq(md.sub("==heading==", "<mark>heading</mark>"))
    end
  end

  describe "task lists" do
    it "converts unchecked task items" do
      content = "- [ ] Todo item"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("<input type=\"checkbox\" disabled>")
      result.should_not contain("checked")
    end

    it "converts checked task items" do
      content = "- [x] Done item"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("<input type=\"checkbox\" checked disabled>")
    end

    it "handles uppercase X" do
      content = "- [X] Done"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("checked")
    end

    it "preserves non-task list items" do
      content = "- Normal item"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should eq("- Normal item")
    end

    it "handles mixed list items" do
      content = "- [x] Done\n- [ ] Todo\n- Normal"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("checked disabled")
      result.should contain("checkbox\" disabled")
      result.should contain("- Normal")
    end

    it "converts task items inside blockquotes" do
      cfg = make_config(task_lists: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "> - [ ] Todo\n> - [x] Done",
        markdown_config: cfg,
      )
      html.should contain(%(<input type="checkbox" disabled> Todo))
      html.should contain(%(<input type="checkbox" checked disabled> Done))
    end
  end

  describe "definition lists" do
    it "skips pages with only mid-line colons and keeps Unicode-indented definitions" do
      plain = "답변: yes\n\n<p style=\"color: red\">x</p>\nkey : value\n"
      Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(plain).should be(plain)
      {"", "  ", " ", "　", "  \t"}.each do |indent|
        content = "Term\r\n#{indent}: 뜻\r\n"
        html = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
        html.should contain("<dd>뜻</dd>")
      end
    end

    it "converts term and definition" do
      content = "Term\n: Definition text"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dl>")
      result.should contain("<dt>Term</dt>")
      result.should contain("<dd>Definition text</dd>")
      result.should contain("</dl>")
    end

    it "handles multiple definitions for one term" do
      content = "Term\n: First definition\n: Second definition"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dt>Term</dt>")
      result.should contain("<dd>First definition</dd>")
      result.should contain("<dd>Second definition</dd>")
    end

    it "preserves non-definition content" do
      content = "Normal paragraph\n\nAnother one"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should_not contain("<dl>")
      result.should contain("Normal paragraph")
    end

    it "does not emit an empty <dl> when a blank line precedes a ': ' line" do
      # An orphan definition (blank term line) must pass through unchanged
      # rather than producing a stray empty <dl></dl>.
      content = "\n: orphan def\n\nReal paragraph"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should_not contain("<dl>")
      result.should contain(": orphan def")
      result.should contain("Real paragraph")
    end
  end

  describe "footnotes" do
    it "replaces footnote references with superscript links" do
      content = "Text with a footnote[^1].\n\n[^1]: This is the footnote."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("fnref-1")
      result.should contain("fn-1")
      result.should contain("[1]")
      result.should_not contain("[^1]: This is the footnote.")
    end

    it "handles multiple footnotes" do
      content = "First[^a] and second[^b].\n\n[^a]: Note A\n[^b]: Note B"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("fnref-a")
      result.should contain("fnref-b")
      result.should contain("[1]")
      result.should contain("[2]")
    end

    it "postprocess generates footnotes section" do
      html = "<p>Text<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">[1]</a></sup></p>\n<!--HWARO-FOOTNOTES-START-->\n<!--HWARO-FN:1:1:Footnote text-->\n<!--HWARO-FOOTNOTES-END-->\n"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      result.should contain("<section class=\"footnotes\">")
      result.should contain("Footnote text")
      result.should contain("fn-1")
      result.should contain("footnote-backref")
    end

    it "does not promote author-typed HWARO markers into a footnotes section (injection)" do
      # A page literally containing the engine's internal comment markers must
      # NOT be turned into a fabricated footnotes section.
      content = "Text.\n\n<!--HWARO-FOOTNOTES-START-->\n<!--HWARO-FN:x:1:injected-->\n<!--HWARO-FOOTNOTES-END-->\n\nBye."
      pre = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      post = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(pre)
      post.should_not contain("class=\"footnotes\"")
      post.should_not contain("injected </a>") # not rendered as a real footnote
    end

    it "leaves footnote def/ref syntax inside a fenced code block verbatim" do
      content = "```\n[^1]: documentation example def\n```\n\nReal ref[^1].\n\n[^1]: actual def"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      # The def line inside the fence must NOT be eaten...
      result.should contain("documentation example def")
      # ...but the real def outside the fence IS extracted and its ref linked.
      result.should contain("fnref-1")
      result.should_not contain("[^1]: actual def")
    end

    it "does not drop footnotes after a >=4-space-indented ``` (indented code, not a fence)" do
      # A line indented >=4 spaces beginning with ``` is INDENTED code per
      # CommonMark, not a fence opener; mis-reading it stuck the fence state open
      # and dropped every footnote after it.
      content = "Intro.\n\n    ```\n\nReal ref[^1].\n\n[^1]: the real def"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("fnref-1")
      result.should_not contain("[^1]: the real def")
    end

    it "returns unchanged html if no footnotes" do
      html = "<p>No footnotes here</p>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      result.should eq(html)
    end
  end

  describe "math" do
    it "wraps display math in div" do
      content = "$$E = mc^2$$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("math-display")
      result.should contain("\\[E = mc^2\\]")
    end

    it "wraps inline math in span" do
      content = "The formula $x^2$ is simple."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("math-inline")
      # Doubled backslashes so Markd's inline parser yields `\(...\)` after rendering;
      # see "math (extended) keeps KaTeX delimiters" below.
      result.should contain("\\\\(x^2\\\\)")
    end

    it "does not match dollar signs with spaces" do
      content = "Price is $ 5 or $ 10"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should_not contain("math-inline")
    end

    it "escapes HTML in math" do
      content = "$$a < b > c$$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("&lt;")
      result.should contain("&gt;")
    end

    it "keeps math inside a 100k-deep blockquote" do
      quote = "> " * 100_000
      content = "#{quote}$$\n#{quote}x\n#{quote}$$\n"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("math-display")
    end
  end

  describe "mermaid" do
    it "converts mermaid code blocks to div" do
      html = "<pre><code class=\"language-mermaid hljs\">graph LR\n  A --&gt; B</code></pre>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_mermaid(html)
      result.should contain("<div class=\"mermaid\">")
      # Browser decodes &gt; to > when Mermaid.js reads textContent
      result.should contain("A --&gt; B")
      result.should_not contain("<pre>")
    end

    it "does not modify non-mermaid code blocks" do
      html = "<pre><code class=\"language-javascript hljs\">const x = 1;</code></pre>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_mermaid(html)
      result.should contain("<pre>")
      result.should_not contain("mermaid")
    end

    it "does not treat language-mermaidjs as a mermaid fence (full class token only)" do
      html = "<pre><code class=\"language-mermaidjs hljs\">not a diagram</code></pre>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_mermaid(html)
      result.should contain("<pre>")
      result.should contain("language-mermaidjs")
      result.should_not contain(%(<div class="mermaid">))
    end
  end

  describe "task lists (extended)" do
    it "handles * marker" do
      content = "* [x] Done with star"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("checked disabled")
    end

    it "handles + marker" do
      content = "+ [ ] Todo with plus"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("<input type=\"checkbox\" disabled>")
    end

    it "handles indented task items" do
      content = "  - [x] Indented done\n    - [ ] Deeper indent"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should contain("checked disabled")
      result.should contain("checkbox\" disabled>")
    end

    it "does not match inside paragraphs (no list marker)" do
      content = "This is [x] not a task"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists(content)
      result.should eq(content)
    end

    it "handles empty content" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists("")
      result.should eq("")
    end

    it "keeps a list item that opens with a link labelled x" do
      html, _ = Hwaro::Processor::Markdown.render("- [x](https://x.com) link\n- [ ] todo\n- [X]", markdown_config: make_config(task_lists: true))
      html.should contain(%(<li><a href="https://x.com">x</a> link</li>))
      html.should contain(%(<li><input type="checkbox" disabled> todo</li>))
      html.should contain(%(<input type="checkbox" checked disabled>))
    end

    it "converts task markers in ordered list items" do
      html, _ = Hwaro::Processor::Markdown.render("1. [ ] one\n2. [x] two\n\n3) [X] three", markdown_config: make_config(task_lists: true))
      html.should contain(%(<li><input type="checkbox" disabled> one</li>))
      html.should contain(%(<li><input type="checkbox" checked disabled> two</li>))
      html.should contain(%(<li><input type="checkbox" checked disabled> three</li>))
    end
  end

  describe "definition lists (extended)" do
    it "escapes HTML in terms" do
      content = "<img src=x onerror=alert(1)>\n: Safe definition"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("&lt;img")
      result.should_not contain("<img src=x")
    end

    it "escapes HTML in definitions" do
      content = "Term\n: <b>bold</b> text"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("&lt;b&gt;")
    end

    it "does not create dl when definition is on first line only" do
      content = ": orphan definition"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      # No term before the definition, so it should not be parsed as dl
      result.should_not contain("<dl>")
    end

    it "handles definition with leading whitespace" do
      content = "Term\n  : Indented definition"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dd>Indented definition</dd>")
    end

    it "handles multiple terms with blank line between groups" do
      content = "Term1\n: Def1\n\nTerm2\n: Def2"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dt>Term1</dt>")
      result.should contain("<dd>Def1</dd>")
    end

    it "handles content before and after definition list" do
      content = "Intro paragraph\n\nTerm\n: Definition\n\nOutro paragraph"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("Intro paragraph")
      result.should contain("<dl>")
      result.should contain("Outro paragraph")
    end

    it "does not infinite loop when empty line precedes orphan definition" do
      content = "\n: orphan definition"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should_not contain("<dt></dt>")
    end
  end

  describe "footnotes (extended)" do
    it "extracts definitions indented by up to three spaces" do
      md = "A[^a] B[^b]\n\n   [^a]: three spaces\n\nText.\n\n    [^b]: four is code"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: make_config(footnotes: true))
      html.should contain(%(<li id="fn-a">\n<p>three spaces <a))
      html.should contain(%(B[^b]))
      html.should contain(%(<pre><code>[^b]: four is code))
    end

    it "matches footnote labels case-insensitively, exact keys first" do
      md = "A[^Note] B[^my  key] C[^x] D[^X]\n\n[^note]: folded\n[^My Key]: spaced\n[^x]: lower\n[^X]: upper"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: make_config(footnotes: true))
      html.should contain(%(A<sup class="footnote-ref"><a href="#fn-note" id="fnref-note">[1]</a></sup>))
      html.should contain(%(B<sup class="footnote-ref"><a href="#fn-My-Key" id="fnref-My-Key">[2]</a></sup>))
      html.should contain(%(<li id="fn-x">\n<p>lower ))
      html.should contain(%(<li id="fn-X">\n<p>upper ))
    end

    it "handles footnote keys with special characters (dashes)" do
      content = "Text[^my--note].\n\n[^my--note]: Note with dashes"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("fnref-")
      result.should contain("[1]")
    end

    it "handles footnote keys with colons" do
      content = "Text[^key:val].\n\n[^key:val]: Note with colon"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("[1]")
    end

    it "produces whitespace-free, matching anchors for keys with spaces" do
      # `[^my note]` must not emit `id="fn-my note"` (invalid id/fragment).
      # Forward (fnref/fn) and backward (backref) anchors must still match.
      content = "Text[^my note].\n\n[^my note]: Note with a space"
      pre = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      pre.should_not contain("fn-my note")
      pre.should_not contain("fnref-my note")
      pre.should contain("id=\"fnref-my-note\"")
      pre.should contain("href=\"#fn-my-note\"")

      html = "<p>#{pre}</p>"
      post = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      post.should contain("id=\"fn-my-note\"")
      post.should contain("href=\"#fnref-my-note\"")
      post.should_not contain("my note\"")
    end

    it "ignores undefined footnote references" do
      content = "Text[^undefined] here."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("[^undefined]")
    end

    it "handles duplicate references to same footnote" do
      content = "First[^1] and second[^1].\n\n[^1]: Shared note"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      # Both should get the same number
      matches = result.scan(/\[1\]/)
      matches.size.should eq(2)
    end

    it "handles footnote content with HTML" do
      content = "Text[^1].\n\n[^1]: Note with <em>emphasis</em>"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      result.should contain("HWARO-FN")
    end

    it "postprocess handles footnotes with special chars roundtrip" do
      # Simulate the preprocess -> postprocess cycle
      content = "Text[^a--b].\n\n[^a--b]: Note with -- dashes"
      preprocessed = Hwaro::Content::Processors::MarkdownExtensions.preprocess_footnotes(content)
      # Wrap in paragraph tags like Markd would
      html = "<p>#{preprocessed}</p>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      result.should contain("<section class=\"footnotes\">")
      result.should contain("Note with -- dashes")
    end

    it "postprocess skips invalid footnote numbers" do
      html = "<p>Text</p>\n<!--HWARO-FOOTNOTES-START-->\n<!--HWARO-FN:key:0:text-->\n<!--HWARO-FOOTNOTES-END-->\n"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      # num <= 0 should be skipped, resulting in no footnotes section
      result.should_not contain("<section class=\"footnotes\">")
    end
  end

  describe "math (extended)" do
    it "keeps multi-line display math inside its blockquote" do
      html, _ = Hwaro::Processor::Markdown.render("> $$\n> a > b\n> $$\n\n> text $$x\n> y$$ end", markdown_config: make_config(math: true))
      html.should eq("<blockquote>\n<div class=\"math math-display\">\\[\na &gt; b\n\\]</div>\n</blockquote>\n" \
                     "<blockquote>\n<p>text <span class=\"math math-display\">\\[x\ny\\]</span> end</p>\n</blockquote>\n")
    end

    it "handles multiline display math" do
      content = "$$\na + b\n= c\n$$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("math-display")
      result.should contain("a + b")
    end

    it "does not match escaped dollar signs" do
      content = "Price is \\$5 each"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should_not contain("math-inline")
    end

    it "does not match dollar amount like $100" do
      content = "It costs $100 to buy"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      # $100 ends with digit, should not match due to (?!\d) lookahead
      result.should_not contain("math-inline")
    end

    it "handles math with ampersand" do
      content = "$$a & b$$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("&amp;")
    end

    it "handles multiple inline math expressions" do
      content = "Both $x$ and $y$ are variables."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      matches = result.scan(/math-inline/)
      matches.size.should eq(2)
    end

    it "handles empty display math" do
      content = "$$$$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("math-display")
    end

    # Regression for https://github.com/hahwul/hwaro/issues/484
    # Markd's inline parser interprets `\(` as a backslash-escape of `(`, so the
    # backslash needs to survive into the rendered HTML for KaTeX auto-render to
    # match the expression.
    it "keeps KaTeX delimiters in the rendered HTML for inline math" do
      cfg = make_config(math: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "Inline $x^2 + y^2$ here.",
        markdown_config: cfg,
      )
      html.should contain(%(<span class="math math-inline">\\(x^2 + y^2\\)</span>))
      html.should_not contain(">(x^2 + y^2)<")
    end

    it "keeps KaTeX delimiters in the rendered HTML for display math" do
      cfg = make_config(math: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "$$\nE = mc^2\n$$",
        markdown_config: cfg,
      )
      html.should contain(%(<div class="math math-display">\\[))
      html.should contain(%(\\]</div>))
    end

    it "keeps an escaped dollar inside inline math" do
      content = "The price $x = \\$5$ is fixed."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.scan("math-inline").size.should eq(1)
      # The whole formula (including the escaped dollar) lands in the span;
      # nothing dangles after it.
      result.should contain("$5")
      result.should_not contain("5$")
    end

    it "leaves a body ending in a lone backslash unmatched" do
      content = "literal $a\\$ text"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should_not contain("math-inline")
    end

    it "does not pair display math across a blank line" do
      content = "before $$ stray\n\nprose here\n\n$$x$$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("$$ stray")
      result.should contain("prose here")
      result.scan("math-display").size.should eq(1)
    end

    it "does not pair display math across a whitespace-only line" do
      content = "$$ stray\n \t\nprose"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should_not contain("math-display")
    end

    it "renders mid-paragraph display math as an inline-safe span" do
      cfg = make_config(math: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "Euler: $$e_a * e_b$$ inline.",
        markdown_config: cfg,
      )
      # Doubled delimiters and escaped `*`/`_` collapse back through Markd's
      # inline parser — no emphasis, no dropped brackets, wrapper stays a
      # span inside the paragraph.
      html.should contain(%(<span class="math math-display">\\[e_a * e_b\\]</span>))
      html.should_not contain("<em>")
      html.should_not contain("<div class=\"math math-display\">")
    end

    it "keeps blockquoted standalone display math as a div" do
      cfg = make_config(math: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "> $$x$$",
        markdown_config: cfg,
      )
      html.should contain(%(<div class="math math-display">\\[x\\]</div>))
      html.should_not contain("math-display\">\\\\[")
    end

    it "keeps standalone display math as a div HTML block" do
      cfg = make_config(math: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "before\n\n$$\nx * y\n$$\n\nafter",
        markdown_config: cfg,
      )
      html.should contain(%(<div class="math math-display">\\[))
      html.should_not contain("math-display\">\\\\[")
    end

    it "keeps display math in a table cell as a div (raw HTML context)" do
      cfg = make_config(math: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "| f |\n|---|\n| $$x$$ |",
        markdown_config: cfg,
      )
      html.should contain(%(<div class="math math-display">\\[x\\]</div>))
    end

    it "keeps a <code> span with a quoted '>' attribute opaque to math" do
      content = %(<code data-x="a>b">$x$</code> and $y$)
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("$x$")
      result.scan("math-inline").size.should eq(1)
    end
  end

  describe "mermaid (extended)" do
    it "decodes &amp; in mermaid content" do
      html = "<pre><code class=\"language-mermaid\">A --&amp;gt;|label&amp;| B</code></pre>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_mermaid(html)
      result.should contain("<div class=\"mermaid\">")
      result.should contain("A --&gt;|label&| B")
    end

    it "handles mermaid block with multiple lines" do
      html = "<pre><code class=\"language-mermaid\">graph TD\n  A --> B\n  B --> C</code></pre>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_mermaid(html)
      result.should contain("<div class=\"mermaid\">")
      result.should contain("A --> B")
      result.should contain("B --> C")
      result.should_not contain("<pre>")
    end

    it "preserves multiple mermaid blocks" do
      html = "<pre><code class=\"language-mermaid\">graph LR\nA-->B</code></pre><p>text</p><pre><code class=\"language-mermaid\">pie\n\"A\": 50</code></pre>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_mermaid(html)
      matches = result.scan(/class="mermaid"/)
      matches.size.should eq(2)
    end
  end

  describe "preprocess integration" do
    it "applies all enabled extensions" do
      config = make_config(task_lists: true, footnotes: true, definition_lists: true, math: true)
      content = "- [x] Done\n\nTerm\n: Def\n\nNote[^1].\n\n[^1]: Footnote\n\n$x^2$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should contain("checkbox")
      result.should contain("<dl>")
      result.should contain("fnref-1")
      result.should contain("math-inline")
    end

    it "skips disabled extensions" do
      config = make_config
      content = "- [ ] Todo\n\nTerm\n: Def"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should eq(content)
    end
  end

  describe "definition list with multiple blank lines" do
    it "keeps single dl across double blank lines between term groups" do
      content = "Term1\n: Def1\n\n\nTerm2\n: Def2"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.scan(/<dl>/).size.should eq(1)
      result.should contain("<dt>Term1</dt>")
      result.should contain("<dt>Term2</dt>")
    end

    it "keeps single dl across triple blank lines" do
      content = "Term1\n: Def1\n\n\n\nTerm2\n: Def2"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.scan(/<dl>/).size.should eq(1)
    end
  end

  describe "definition list inline markdown" do
    it "renders bold markdown inside terms" do
      content = "**Bold term**\n: Plain definition"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dt><strong>Bold term</strong></dt>")
    end

    it "renders links inside definitions" do
      content = "Term\n: See [docs](https://example.com)"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain(%(<a href="https://example.com">docs</a>))
    end

    it "renders italic and code spans inside definitions" do
      content = "Term\n: *emphasis* and `inline code`"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<em>emphasis</em>")
      result.should contain("<code>inline code</code>")
    end

    it "renders strikethrough inside definitions" do
      content = "Term\n: ~~deprecated~~ feature"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<del>deprecated</del>")
    end

    it "still escapes raw HTML alongside inline markdown" do
      content = "Term\n: <b>raw</b> and **md bold**"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("&lt;b&gt;raw&lt;/b&gt;")
      result.should contain("<strong>md bold</strong>")
    end

    it "rejects unsafe link schemes" do
      content = "Term\n: [click](javascript:alert(1))"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should_not contain("<a href")
      result.should contain("[click]")
    end
  end

  describe "admonitions" do
    it "rewrites a single-line GitHub-style note" do
      html = "<blockquote>\n<p>[!NOTE]\nUseful info here</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<div class="admonition admonition-note">))
      result.should contain(%(<p class="admonition-title">Note</p>))
      result.should contain("<p>Useful info here</p>")
      result.should_not contain("<blockquote>")
    end

    it "handles separate-paragraph body for warning" do
      html = "<blockquote>\n<p>[!WARNING]</p>\n<p>Body paragraph</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(admonition-warning))
      result.should contain(%(<p class="admonition-title">Warning</p>))
      result.should contain("<p>Body paragraph</p>")
    end

    it "supports title-only admonition with no body" do
      html = "<blockquote>\n<p>[!TIP]</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(admonition-tip))
      result.should contain(%(<p class="admonition-title">Tip</p>))
      result.should_not contain("<blockquote>")
    end

    it "recognises all five GitHub admonition types" do
      %w[NOTE TIP IMPORTANT WARNING CAUTION].each do |type|
        html = "<blockquote>\n<p>[!#{type}]\nbody</p>\n</blockquote>"
        result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
        result.should contain("admonition-#{type.downcase}")
      end
    end

    it "leaves regular blockquotes untouched" do
      html = "<blockquote>\n<p>Just a quote</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should eq(html)
    end

    it "ignores unknown admonition types" do
      html = "<blockquote>\n<p>[!UNKNOWN]\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should eq(html)
    end

    it "accepts case-insensitive type tokens" do
      %w[note Note NOTE tip Tip TIP warning Warning WARNING caution Caution CAUTION important Important IMPORTANT].each do |type|
        html = "<blockquote>\n<p>[!#{type}]\nbody</p>\n</blockquote>"
        result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
        result.should contain("admonition-#{type.downcase}")
        result.should contain("<p class=\"admonition-title\">#{type.capitalize}</p>")
      end
    end

    # Regression: text after the marker on the same line (`> [!NOTE] Custom
    # Title`, Obsidian / Hugo syntax) was swallowed into the first body
    # paragraph under the default "Note" heading.
    it "uses text on the marker line as the title" do
      html = "<blockquote>\n<p>[!NOTE] Custom <em>Title</em>\nBody here.</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Custom <em>Title</em></p>))
      result.should contain("<p>Body here.</p>")
      result.should_not contain("Custom <em>Title</em>\nBody")
    end

    it "uses a custom title with a separate-paragraph body" do
      html = "<blockquote>\n<p>[!WARNING] Read me</p>\n<p>Body paragraph</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Read me</p>))
      result.should contain("<p>Body paragraph</p>")
    end

    it "supports a custom title with no body" do
      html = "<blockquote>\n<p>[!TIP] Only a title</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Only a title</p>))
      result.should_not contain("<blockquote>")
    end

    it "accepts and drops Obsidian fold markers" do
      html = "<blockquote>\n<p>[!TIP]+ Folded\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Folded</p>))
      html = "<blockquote>\n<p>[!TIP]-\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Tip</p>))
      result.should contain("<p>body</p>")
    end

    # markd turns two or more trailing spaces into a hard break, so the real
    # shape of a bare marker with trailing spaces is `[!NOTE]<br />\n`, not
    # `[!NOTE]   \n` — the earlier spec fed a shape markd never produces.
    it "keeps the default title for a bare marker with trailing spaces" do
      html = "<blockquote>\n<p>[!NOTE]<br />\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Note</p>))
      result.should_not contain("<br")
      result.should contain("<p>body</p>")
    end

    it "drops the hard break left by trailing spaces after a custom title" do
      html = "<blockquote>\n<p>[!NOTE] Title<br />\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Title</p>))
      result.should_not contain("<br")
    end

    it "keeps an inline element that wraps past the marker line in the body" do
      html = "<blockquote>\n<p>[!WARNING] see <a href=\"https://x\">the\ndocs</a> now\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Warning</p>))
      result.should contain(%(<p>see <a href="https://x">the\ndocs</a> now\nbody</p>))
      html = "<blockquote>\n<p>[!NOTE] **Bold\ntitle**</p>\n</blockquote>".sub("**Bold\ntitle**", "<strong>Bold\ntitle</strong>")
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title">Note</p>))
      result.should contain(%(<p><strong>Bold\ntitle</strong></p>))
    end

    it "still accepts a title whose inline elements close on the marker line" do
      html = "<blockquote>\n<p>[!TIP] <em>Read</em> <a href=\"/x\">this</a><br />\nbody</p>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain(%(<p class="admonition-title"><em>Read</em> <a href="/x">this</a></p>))
      result.should contain("<p>body</p>")
    end
  end

  describe "heading ids" do
    it "extracts id from `## Heading {#custom-id}`" do
      content = "## My Heading {#custom-id}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should eq("## My Heading <!--HID:custom-id-->")
    end

    it "extracts explicit IDs from headings inside blockquotes" do
      cfg = make_config(heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "> ## Heading {#custom-id}",
        markdown_config: cfg,
      )
      html.should contain(%(<h2 id="custom-id">Heading</h2>))
    end

    it "applies attribute blocks to headings inside blockquotes" do
      cfg = make_config(attributes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "> ## Heading {#custom-id .feature}",
        markdown_config: cfg,
      )
      html.should contain(%(<h2 id="custom-id" class="feature">Heading</h2>))
    end

    it "extracts a digit-leading id (#792)" do
      content = "## 1. Fuzzer로 요청 보내기 {#1-send-a-request-to-the-fuzzer}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should end_with("<!--HID:1-send-a-request-to-the-fuzzer-->")
      result.should_not contain("{#")
    end

    it "renders a digit-leading custom id end-to-end (#792)" do
      cfg = make_config(heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "## 1. Create a project {#1-create-a-project}\n\nBody.\n",
        markdown_config: cfg,
      )
      html.should contain(%(<h2 id="1-create-a-project">))
      html.should_not contain("{#")
      html.should_not contain("HID:")
    end

    it "accepts an underscore-leading custom id" do
      content = "## Heading {#_private}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should eq("## Heading <!--HID:_private-->")
    end

    it "leaves a `{#}` with no id characters literal" do
      content = "## Heading {#}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should eq(content)
    end

    it "preserves headings without an id marker" do
      content = "## Plain heading"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should eq(content)
    end

    it "applies the marker to a rendered heading tag" do
      html = "<h2>My Heading <!--HID:custom-->\n</h2>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_heading_ids(html)
      result.should contain(%(<h2 id="custom">))
      result.should_not contain("HID:")
    end

    it "replaces an existing id attribute" do
      html = %(<h3 class="foo" id="auto-slug">Heading <!--HID:wanted--></h3>)
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_heading_ids(html)
      result.should contain(%(id="wanted"))
      result.should_not contain("auto-slug")
      result.should contain(%(class="foo"))
    end

    it "does not mistake data-id for an existing id attribute" do
      html = %(<h3 data-id="tracker">Heading <!--HID:wanted--></h3>)
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_heading_ids(html)
      result.should contain(%(data-id="tracker"))
      result.should contain(%(id="wanted"))
    end

    it "neutralizes an author-typed HID marker in prose" do
      cfg = make_config(heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "## Heading <!--HID:evil--> {#real}\n\ntext",
        markdown_config: cfg,
      )
      html.should contain(%(id="real"))
      html.should_not contain(%(id="evil"))
    end

    it "keeps author-typed markers verbatim in code spans and fences" do
      cfg = make_config(heading_ids: true, attributes: true)
      content = "Use `<!--HID:x-->` inline.\n\n```\n<!--HATTR:41-->\n```"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, cfg)
      result.should contain("`<!--HID:x-->`")
      result.should contain("\n<!--HATTR:41-->\n")
    end

    it "resolves the marker on a heading with a quoted '>' attribute" do
      html = %(<h2 title="a > b">Heading <!--HID:wanted--></h2>)
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_heading_ids(html)
      result.should contain(%(id="wanted"))
      result.should contain(%(title="a > b"))
      result.should_not contain("HID:")
    end

    it "handles each heading level h1-h6" do
      (1..6).each do |level|
        content = "#{"#" * level} Heading {#h#{level}}"
        result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
        result.should contain("<!--HID:h#{level}-->")
      end
    end

    it "renders end-to-end through Markdown.render" do
      cfg = make_config(heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "## Section {#intro}\n\nBody text.",
        markdown_config: cfg,
      )
      html.should contain(%(<h2 id="intro">))
      html.should_not contain("HID:")
    end

    it "leaves heading-id syntax inside fenced code blocks alone" do
      content = "```markdown\n## Example {#example}\n```\n\n## Real heading {#real}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      # Inside the code fence: untouched
      result.should contain("## Example {#example}")
      # Outside the code fence: marker injected
      result.should contain("## Real heading <!--HID:real-->")
    end

    it "supports tilde-fenced code blocks" do
      content = "~~~\n## Example {#x}\n~~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should contain("## Example {#x}")
      result.should_not contain("HID:")
    end

    it "matches headings indented up to 3 spaces (CommonMark)" do
      content = "   ## Indented heading {#deep}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should eq("   ## Indented heading <!--HID:deep-->")
    end

    it "does not match a heading-like line indented 4+ spaces (code block)" do
      content = "    ## Looks like heading {#nope}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true))
      result.should eq(content)
    end

    it "strips {#id} syntax under safe mode and skips marker injection" do
      content = "## Foo {#bar}"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(heading_ids: true).tap(&.safe=(true)))
      result.should eq("## Foo")
      result.should_not contain("HID:")
      result.should_not contain("{#")
    end

    it "leaves a clean heading end-to-end under safe mode" do
      cfg = make_config(heading_ids: true)
      cfg.safe = true
      html, _ = Hwaro::Processor::Markdown.render(
        "## Foo {#bar}\n",
        safe: cfg.safe,
        markdown_config: cfg,
      )
      html.should contain("Foo")
      html.should_not contain("{#")
      html.should_not contain("raw HTML omitted")
    end
  end

  describe "heading ids (TOC dedup)" do
    it "de-duplicates identical custom IDs across both HTML and TOC" do
      cfg = make_config(heading_ids: true)
      content = "## A {#x}\n\nbody\n\n## B {#x}\n\nbody2\n"
      html, toc = Hwaro::Content::Processors::Markdown.new.render_with_anchors(
        content, markdown_config: cfg)
      html.scan(/<h2 id="x">/).size.should eq(1)
      html.scan(/<h2 id="x-1">/).size.should eq(1)
      toc.size.should eq(2)
      toc[0].id.should eq("x")
      toc[1].id.should eq("x-1")
    end

    it "de-duplicates raw HTML headings that share an existing id" do
      content = %(<h2 id="dup">First</h2>\n\n<h2 id="dup">Second</h2>\n)
      html, toc = Hwaro::Content::Processors::Markdown.new.render_with_anchors(content)
      html.scan(/id="dup"/).size.should eq(1)
      html.should contain(%(id="dup-1"))
      toc.size.should eq(2)
      toc[0].id.should eq("dup")
      toc[1].id.should eq("dup-1")
    end
  end

  describe "admonitions (limitations)" do
    it "closes early on a nested blockquote (documented v1 limitation)" do
      # Inner </blockquote> ends the lazy match, so the outer admonition body
      # is truncated before the second </blockquote>. This locks the current
      # behaviour; lifting the restriction would mean a nest-aware matcher.
      html = "<blockquote>\n<p>[!NOTE]\nouter</p>\n<blockquote>\n<p>inner</p>\n</blockquote>\n</blockquote>"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_admonitions(html)
      result.should contain("admonition-note")
      # Trailing outer </blockquote> is left behind in the output.
      result.scan(/<\/blockquote>/).size.should eq(1)
    end
  end

  describe "admonitions end-to-end" do
    it "renders `> [!NOTE]` blockquotes via Markdown.render" do
      cfg = make_config(admonitions: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "> [!NOTE]\n> Pay attention.",
        markdown_config: cfg,
      )
      html.should contain(%(class="admonition admonition-note"))
      html.should contain("Pay attention.")
      html.should_not contain("<blockquote>")
    end

    it "leaves admonitions disabled when config flag is off" do
      cfg = make_config
      html, _ = Hwaro::Processor::Markdown.render(
        "> [!NOTE]\n> body",
        markdown_config: cfg,
      )
      html.should contain("<blockquote>")
      html.should contain("[!NOTE]")
    end
  end

  describe "strikethrough" do
    it "converts ~~text~~ to <del> in body text" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess("Some ~~deleted~~ thing.", make_config)
      result.should contain("<del>deleted</del>")
    end

    it "leaves ~~ inside fenced code blocks alone" do
      content = "```\n~~not strike~~\n```\n\n~~yes strike~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("~~not strike~~")
      result.should contain("<del>yes strike</del>")
    end

    it "leaves ~~ inside inline code spans alone" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess("inline `~~code~~` here, ~~real~~ there", make_config)
      result.should contain("`~~code~~`")
      result.should contain("<del>real</del>")
    end

    it "renders body strikethrough through the full pipeline" do
      cfg = make_config
      html, _ = Hwaro::Processor::Markdown.render("~~bye~~", markdown_config: cfg)
      html.should contain("<del>bye</del>")
    end

    it "leaves autolink URLs alone" do
      md = "<https://x.com/a~~b~~c> <https://x.com/~al/~bo> <https://x.com/?a==b==c> ~~real~~"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: make_config(sub: true, mark: true))
      html.should eq(%(<p><a href="https://x.com/a~~b~~c">https://x.com/a~~b~~c</a> <a href="https://x.com/~al/~bo">https://x.com/~al/~bo</a> <a href="https://x.com/?a==b==c">https://x.com/?a==b==c</a> <del>real</del></p>\n))
    end

    it "keeps backslash-escaped ~~ literal instead of leaking escaped tags" do
      html, _ = Hwaro::Processor::Markdown.render("a \\~~not\\~~ b and ~~x\\~~ y~~ and \\\\~~z~~", markdown_config: make_config)
      html.should eq("<p>a ~~not~~ b and <del>x~~ y</del> and \\<del>z</del></p>\n")
    end
  end

  describe "footnote inline markdown" do
    it "renders inline markdown inside footnote bodies" do
      html = "<p>Text<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">[1]</a></sup></p>\n" \
             "<!--HWARO-FOOTNOTES-START-->\n" \
             "<!--HWARO-FN:1:1:Has `code` and *emphasis* and ~~strike~~-->\n" \
             "<!--HWARO-FOOTNOTES-END-->\n"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      result.should contain("<code>code</code>")
      result.should contain("<em>emphasis</em>")
      result.should contain("<del>strike</del>")
    end

    it "blocks javascript: links inside footnote bodies" do
      html = "<p>x<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">[1]</a></sup></p>\n" \
             "<!--HWARO-FOOTNOTES-START-->\n" \
             "<!--HWARO-FN:1:1:bad [click](javascript:alert(1)) link-->\n" \
             "<!--HWARO-FOOTNOTES-END-->\n"
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_footnotes(html)
      result.should_not contain("href=\"javascript:")
    end
  end

  describe "nested fences (CommonMark closing-fence rules)" do
    it "leaves ``` examples nested inside ```` fences verbatim" do
      config = make_config(heading_ids: true)
      content = "````markdown\n```\n~~not strike~~\n```\n## Heading {#nope}\n````\n\n~~real~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should contain("~~not strike~~")
      result.should_not contain("HID:nope")
      result.should contain("<del>real</del>")
    end

    it "does not treat a ```lang line as closing an open fence" do
      content = "```text\n```ruby\n~~code~~\n```\n\n~~real~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("~~code~~")
      result.should contain("<del>real</del>")
    end
  end

  describe "blockquoted fences" do
    it "leaves transforms alone inside a > ``` fence" do
      config = make_config(heading_ids: true, task_lists: true)
      content = "> ```\n> ~~x~~\n> - [ ] task\n> ## H {#nope}\n> ```\n\n~~real~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should contain("~~x~~")
      result.should contain("- [ ] task")
      result.should_not contain("HID:nope")
      result.should contain("<del>real</del>")
    end

    it "leaves $ and $$ alone inside a > ``` fence" do
      content = "> ```make\n> echo $$PATH $HOME\n> ```"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should eq(content)
    end

    it "still transforms blockquote text outside the quoted fence" do
      content = "> ~~quoted~~\n> ```\n> ~~code~~\n> ```\n> ~~after~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("<del>quoted</del>")
      result.should contain("~~code~~")
      result.should contain("<del>after</del>")
    end

    it "resumes transforms when an unclosed quoted fence ends with its blockquote" do
      content = "> ```\n> ~~code~~\n\n~~real~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("~~code~~")
      result.should contain("<del>real</del>")
    end
  end

  describe "smart punctuation" do
    it "typographs quotes, dashes, and ellipses when enabled" do
      cfg = Hwaro::Models::MarkdownConfig.new
      cfg.smart_punctuation = true
      html, _ = Hwaro::Processor::Markdown.render(
        %(He said "wow" -- then... an em---dash),
        markdown_config: cfg,
      )
      html.should contain("“wow”") # curly quotes
      html.should contain("–")     # en dash
      html.should contain("…")     # ellipsis
      html.should contain("—")     # em dash
    end

    it "stays byte-identical when disabled" do
      html, _ = Hwaro::Processor::Markdown.render(%(He said "wow" -- then...))
      html.should contain("&quot;wow&quot;")
      html.should contain("--")
      html.should contain("...")
    end

    it "leaves code spans and fences untouched" do
      cfg = Hwaro::Models::MarkdownConfig.new
      cfg.smart_punctuation = true
      html, _ = Hwaro::Processor::Markdown.render(
        "Use `a -- b` and:\n\n```\nx = \"y\" -- z\n```",
        markdown_config: cfg,
      )
      html.should contain("a -- b")
      html.should contain("&quot;y&quot; -- z")
    end

    it "leaves math bodies untouched with smart on" do
      cfg = Hwaro::Models::MarkdownConfig.new
      cfg.smart_punctuation = true
      cfg.math = true
      html, _ = Hwaro::Processor::Markdown.render(
        "Formula $a -- b$ here.",
        markdown_config: cfg,
      )
      html.should contain("a -- b")
    end
  end

  describe "custom containers" do
    it "renders a basic container with a custom title" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        ":::note My Title\nBody with **bold**.\n:::",
        markdown_config: cfg,
      )
      html.should contain(%(<div class="admonition admonition-note">))
      html.should contain(%(<p class="admonition-title">My Title</p>))
      html.should contain("<strong>bold</strong>")
      html.should contain("</div>")
    end

    it "accepts whitespace between colons and container type" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        "::: note Space Title\nBody text\n:::",
        markdown_config: cfg,
      )
      html.should contain(%(<div class="admonition admonition-note">))
      html.should contain(%(<p class="admonition-title">Space Title</p>))
      html.should contain("Body text")
      html.should contain("</div>")
    end

    it "defaults the title to the capitalized type" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(":::warning\ncareful\n:::", markdown_config: cfg)
      html.should contain(%(<p class="admonition-title">Warning</p>))
    end

    it "nests containers with longer runs" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        "::::outer\nabove\n:::inner\ninside\n:::\nbelow\n::::",
        markdown_config: cfg,
      )
      html.scan("admonition-outer").size.should eq(1)
      html.scan("admonition-inner").size.should eq(1)
      html.scan("</div>").size.should eq(2)
    end

    it "keeps fences working inside a container and ::: inside fences literal" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        ":::note\n```\n:::not-a-container\n```\n:::",
        markdown_config: cfg,
      )
      html.should contain("admonition-note")
      html.should contain(":::not-a-container")
      # Exactly one container opened — the fenced ::: line spawned nothing.
      html.scan(%(<div class="admonition)).size.should eq(1)
      html.scan("</div>").size.should eq(1)
    end

    it "auto-closes at EOF" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(":::tip\nno closer", markdown_config: cfg)
      html.should contain("admonition-tip")
      html.should contain("</div>")
    end

    # The generated `</div>` opens a type-6 HTML block that runs to the next
    # blank line. Without one, the first line after the container was
    # swallowed into that block and emitted as raw, unparsed markdown.
    it "parses the line immediately after the closer as markdown" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        ":::note\nbody\n:::\nAfter with **bold**.",
        markdown_config: cfg,
      )
      html.should contain("<p>After with <strong>bold</strong>.</p>")
      html.should_not contain("After with **bold**.")
    end

    it "parses a heading immediately after the closer" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        ":::tip\nbody\n:::\n## Real Heading",
        markdown_config: cfg,
      )
      html.should contain("<h2")
      html.should contain("Real Heading</h2>")
      html.should_not contain("## Real Heading")
    end

    it "parses a list immediately after the closer" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(
        ":::warning\nbody\n:::\n- one\n- two",
        markdown_config: cfg,
      )
      html.should contain("<li>one</li>")
      html.should contain("<li>two</li>")
    end

    it "renders the title as inline markdown, escaping raw HTML" do
      cfg = make_config
      cfg.containers = true
      html, _ = Hwaro::Processor::Markdown.render(":::tip *Heads* `up` <b>x</b>\nbody\n:::", markdown_config: cfg)
      html.should contain(%(<p class="admonition-title"><em>Heads</em> <code>up</code> &lt;b&gt;x&lt;/b&gt;</p>))
    end

    it "is off by default and also renders in safe mode" do
      html, _ = Hwaro::Processor::Markdown.render(":::note\nx\n:::", markdown_config: make_config)
      html.should_not contain("admonition")

      cfg = make_config
      cfg.containers = true
      cfg.safe = true
      html, _ = Hwaro::Processor::Markdown.render(":::note\nx\n:::", markdown_config: cfg, safe: true)
      html.should eq(%(<div class="admonition admonition-note">\n<p class="admonition-title">Note</p>\n<p>x</p>\n</div>\n))
    end
  end

  describe "multi-line footnotes" do
    it "keeps the first of duplicate definitions and drops the rest" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render("a[^1]\n\n[^1]: first\n[^1]: second\n    more\n", markdown_config: cfg)
      html.should contain("<p>first <a href")
      html.should_not contain("second")
      html.should_not contain("more")
    end

    it "starts a bare `[^1]:` body on the next line without a leading newline" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render("a[^1] b[^2]\n\n[^1]:\n    one\n\n[^2]: \n\n    two", markdown_config: cfg)
      html.should contain(%(<li id="fn-1">\n<p>one <a href))
      html.should contain(%(<li id="fn-2">\n<p>two <a href))
    end

    it "joins indented continuation lines into one paragraph" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\n\n[^1]: first line\n    wrapped **bold** line",
        markdown_config: cfg,
      )
      html.should contain("first line\nwrapped <strong>bold</strong> line")
      html.scan("<p>").size.should eq(2) # body paragraph + one footnote <p>
    end

    it "renders blank-line-separated paragraphs with backrefs in the last" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\n\n[^1]: para one\n\n    para two",
        markdown_config: cfg,
      )
      html.should contain("<p>para one</p>")
      html.should contain(%(<p>para two <a href="#fnref-1" class="footnote-backref">))
    end

    it "ends collection at a blank line followed by unindented text" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\n\n[^1]: body\n\nregular paragraph",
        markdown_config: cfg,
      )
      html.should contain("<p>regular paragraph</p>")
      html.should contain("<p>body <a href=")
    end

    it "does not treat an unrelated indented code block as a continuation" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\n\n[^1]: body\n\nplain\n\n    indented code",
        markdown_config: cfg,
      )
      html.should contain("<pre><code>indented code")
    end

    it "keeps single-line definitions byte-identical" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\n\n[^1]: simple note",
        markdown_config: cfg,
      )
      html.should contain(%(<p>simple note <a href="#fnref-1" class="footnote-backref">↩</a></p>))
    end

    it "handles CRLF continuations" do
      cfg = make_config(footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\r\n\r\n[^1]: first\r\n    second\r\n",
        markdown_config: cfg,
      )
      html.should contain("first\nsecond")
    end
  end

  describe "multi-line definition lists" do
    it "joins indented continuation lines into the same dd" do
      content = "Term\n: first part\n    wrapped part"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dd>first part wrapped part</dd>")
    end

    it "keeps an indented ': …' line a separate definition" do
      content = "Term\n: one\n    : two"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dd>one</dd>")
      result.should contain("<dd>two</dd>")
    end

    it "still ends the group at a blank line" do
      content = "Term\n: def\n\n    indented code after"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should contain("<dd>def</dd>")
      result.should contain("    indented code after")
    end
  end

  describe "task list classes (GFM)" do
    it "adds item, checkbox, and list classes when enabled (tight list)" do
      cfg = make_config(task_lists: true)
      cfg.task_list_classes = true
      html, _ = Hwaro::Processor::Markdown.render("- [ ] a\n- [x] b", markdown_config: cfg)
      html.should contain(%(<ul class="contains-task-list">))
      html.scan(%(<li class="task-list-item">)).size.should eq(2)
      html.should contain(%(<input type="checkbox" disabled class="task-list-item-checkbox"> a))
      html.should contain(%(<input type="checkbox" checked disabled class="task-list-item-checkbox"> b))
    end

    it "handles loose lists" do
      cfg = make_config(task_lists: true)
      cfg.task_list_classes = true
      html, _ = Hwaro::Processor::Markdown.render("- [ ] a\n\n- [x] b", markdown_config: cfg)
      html.should contain(%(<ul class="contains-task-list">))
      html.should contain(%(<li class="task-list-item">\n<p><input type="checkbox" disabled class="task-list-item-checkbox">))
    end

    it "marks only the lists that contain task items" do
      cfg = make_config(task_lists: true)
      cfg.task_list_classes = true
      html, _ = Hwaro::Processor::Markdown.render(
        "- plain\n- [ ] task\n\nother:\n\n- just\n- items",
        markdown_config: cfg,
      )
      html.scan("contains-task-list").size.should eq(1)
    end

    it "marks nested task lists and their parents independently" do
      cfg = make_config(task_lists: true)
      cfg.task_list_classes = true
      html, _ = Hwaro::Processor::Markdown.render(
        "- plain\n  - [ ] nested task",
        markdown_config: cfg,
      )
      # Only the inner list directly contains a task item.
      html.scan("contains-task-list").size.should eq(1)
      html.should contain(%(<ul class="contains-task-list">\n<li class="task-list-item">))
    end

    it "is off by default (byte-identity)" do
      cfg = make_config(task_lists: true)
      html, _ = Hwaro::Processor::Markdown.render("- [ ] a", markdown_config: cfg)
      html.should_not contain("task-list-item")
      html.should_not contain("contains-task-list")
    end

    it "leaves fenced checkbox markup alone" do
      cfg = make_config(task_lists: true)
      cfg.task_list_classes = true
      html, _ = Hwaro::Processor::Markdown.render(
        "```\n- [ ] a\n```",
        markdown_config: cfg,
      )
      html.should_not contain("task-list-item")
    end
  end

  describe "external link policy" do
    it "adds target and noopener to absolute links when enabled" do
      cfg = make_config
      cfg.external_links_target_blank = true
      html, _ = Hwaro::Processor::Markdown.render(
        "[ext](https://example.com) and [int](/docs/)",
        markdown_config: cfg,
      )
      html.should contain(%(href="https://example.com" target="_blank" rel="noopener"))
      html.should contain(%(<a href="/docs/">int</a>))
    end

    it "merges rel tokens into an existing rel without duplicating" do
      cfg = make_config
      cfg.external_links_target_blank = true
      cfg.external_links_no_follow = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="https://e.com" rel="noopener me">x</a>), cfg
      )
      html.should contain(%(rel="noopener me nofollow"))
      html.scan("noopener").size.should eq(1)
    end

    # The merged rel string is spliced into a `String#sub` REPLACEMENT, where
    # Crystal expands `\0`-`\9` and `\k<name>` unless told not to.
    it "treats a backslash in an existing rel as literal text" do
      cfg = make_config
      cfg.external_links_no_follow = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="https://e.com" rel="a\\1b">x</a>), cfg
      )
      html.should contain(%(rel="a\\1b nofollow"))
    end

    it "does not raise on a named-group reference in an existing rel" do
      cfg = make_config
      cfg.external_links_no_follow = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="https://e.com" rel="\\k<g>">x</a>), cfg
      )
      html.should contain(%(rel="\\k<g> nofollow"))
    end

    it "respects an existing target attribute" do
      cfg = make_config
      cfg.external_links_target_blank = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="https://e.com" target="_self">x</a>), cfg
      )
      html.should contain(%(target="_self"))
      html.should_not contain("_blank")
    end

    it "adds nofollow and noreferrer without target_blank" do
      cfg = make_config
      cfg.external_links_no_follow = true
      cfg.external_links_no_referrer = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="http://e.com">x</a>), cfg
      )
      html.should contain(%(rel="nofollow noreferrer"))
      html.should_not contain("target=")
    end

    it "honors uppercase scheme hrefs (HTTPS://…)" do
      cfg = make_config
      cfg.external_links_target_blank = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="HTTPS://example.com">x</a>), cfg
      )
      html.should contain(%(target="_blank"))
      html.should contain(%(rel="noopener"))
    end

    it "honors case-insensitive href attribute names in raw HTML" do
      cfg = make_config
      cfg.external_links_target_blank = true
      html, _ = Hwaro::Processor::Markdown.render(
        %(<a HREF="https://example.com">x</a>),
        markdown_config: cfg,
      )
      html.should contain(%(HREF="https://example.com" target="_blank" rel="noopener"))
    end

    it "honors single-quoted href attributes in raw HTML" do
      cfg = make_config
      cfg.external_links_target_blank = true
      html, _ = Hwaro::Processor::Markdown.render(
        %(<a href='https://example.com'>x</a>),
        markdown_config: cfg,
      )
      html.should contain(%(href='https://example.com' target="_blank" rel="noopener"))
    end

    it "merges rel tokens into a single-quoted rel attribute" do
      cfg = make_config
      cfg.external_links_no_follow = true
      html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
        %(<a href="https://example.com" rel='me'>x</a>), cfg
      )
      html.should contain(%(rel='me nofollow'))
      html.scan("rel=").size.should eq(1)
    end

    it "leaves links inside code blocks and mailto links alone" do
      cfg = make_config
      cfg.external_links_target_blank = true
      html, _ = Hwaro::Processor::Markdown.render(
        "```\n<a href=\"https://e.com\">x</a>\n```\n\n[m](mailto:a@b.c)",
        markdown_config: cfg,
      )
      html.should_not contain("_blank")
    end

    it "processes footnote-body links" do
      cfg = make_config(footnotes: true)
      cfg.external_links_target_blank = true
      html, _ = Hwaro::Processor::Markdown.render(
        "text[^1]\n\n[^1]: see [ref](https://e.com)",
        markdown_config: cfg,
      )
      html.should contain(%(target="_blank"))
    end

    it "is off by default (byte-identity)" do
      html, _ = Hwaro::Processor::Markdown.render(
        "[ext](https://example.com)",
        markdown_config: make_config,
      )
      html.should eq(%(<p><a href="https://example.com">ext</a></p>\n))
    end
  end

  describe "inline markup in link destinations" do
    it "preserves link data separated by tabs while formatting the label" do
      md = "[~~old~~](\t/a~~b~~\t\"$x$ [^n]\"\t) and [^n]\n\n[^n]: note"
      cfg = make_config(math: true, footnotes: true)
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain(%(<a href="/a~~b~~" title="$x$ [^n]"><del>old</del></a> and <sup))
      html.scan("footnote-backref").size.should eq(1)
    end

    it "keeps extension syntax in wrapped destinations and titles literal in nested blocks" do
      cfg = make_config(math: true, footnotes: true, mark: true)
      md = "> - [한국어 ==표시==](\n>   /~~part~~\n>   \"cost $x$\n>   [^n] ~~old~~\") ~~real~~ [^n]\n\n[^n]: note"
      [false, true].each do |safe|
        cfg.safe = safe
        html, _ = Hwaro::Processor::Markdown.render(md, safe: safe, markdown_config: cfg)
        html.should contain(%(<a href="/~~part~~" title="cost $x$\n[^n] ~~old~~">한국어 <mark>표시</mark></a> <del>real</del> <sup))
        html.scan("footnote-backref").size.should eq(1)
      end
    end

    it "keeps a footnote-shaped link label when its destination starts on the next line" do
      cfg = make_config(footnotes: true)
      md = "[^n](\n/page) and [^n]\n\n[^n]: real"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain(%(<a href="/page">^n</a> and <sup))
      html.scan("footnote-backref").size.should eq(1)
    end

    it "keeps a wrapped image label and title free of extension markup" do
      cfg = make_config(footnotes: true, math: true)
      md = "![~~caption~~\n$x$ [^n]](img.png\n'~~title~~') and $x$ [^n]\n\n[^n]: real"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain(%(alt="~~caption~~\n$x$ [^n]" title="~~title~~"))
      html.scan("math-inline").size.should eq(1)
      html.scan("footnote-backref").size.should eq(1)
    end

    it "protects wrapped reference definitions without hiding the following paragraph" do
      cfg = make_config(math: true, footnotes: true)
      md = "[가]:\n  /a~~part~~\n  \"cost $x$ [^n]\"\n[b]: /b\n  '~~old~~'\n[one][가] [two][b] ~~real~~ [^n]\n\n[^n]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain(%(<a href="/a~~part~~" title="cost $x$ [^n]">one</a>))
      html.should contain(%(<a href="/b" title="~~old~~">two</a> <del>real</del> <sup))
      html.scan("footnote-backref").size.should eq(1)
    end

    it "does not pair a backtick in a title with the opener of a later code example" do
      cfg = make_config(math: true, footnotes: true)
      md = "[a](/page \"Use `\") ~~real~~ $x$ [^n] `example`\n\n[^n]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain(%(title="Use `">a</a> <del>real</del> <span class="math math-inline">))
      html.should contain("</sup> <code>example</code>")
    end

    it "keeps consecutive footnotes distinct from reference links" do
      cfg = make_config(footnotes: true)
      md = "[^a][^b]\n[go](/go)\n\n[^a]: First\n[^b]: Second"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.scan("footnote-backref").size.should eq(2)
      html.should contain(%(id="fn-a"))
      html.should contain(%(id="fn-b"))
    end

    it "still formats the text of a link beginning with a caret" do
      md = "[^ ~~old~~](url)\nnext"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: make_config(footnotes: true))
      html.should contain(%(<a href="url">^ <del>old</del></a>))
    end

    it "keeps HTML code opaque when an attribute contains a backtick" do
      md = %(<code title="`">~~old~~ [^a]</code> ~~real~~ [^a]\n\n[^a]: note)
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: make_config(footnotes: true))
      html.should contain(%(<code title="`">~~old~~ [^a]</code> <del>real</del> <sup))
      html.scan("footnote-backref").size.should eq(1)
    end

    it "keeps footnote syntax in resolved labels from producing nested links" do
      cfg = make_config(footnotes: true)
      ["(/go)", "[id]"].each do |suffix|
        md = "[~~old~~ [^n]]#{suffix} and [^n]\n\n[id]: /go\n\n[^n]: note"
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
        html.should contain(%(<a href="/go"><del>old</del> [^n]</a> and <sup))
        html.scan("footnote-backref").size.should eq(1)
      end
    end

    it "keeps notes in table and definition link labels literal" do
      cfg = make_config(footnotes: true, definition_lists: true)
      ["a | b\n- | -\n[see [^n]](u) | ![plot [^n]](x)", "term\n: [see [^n]](u) and ![plot [^n]](x)"].each do |example|
        html, _ = Hwaro::Processor::Markdown.render("#{example}\n\nReal [^n]\n\n[^n]: actual", markdown_config: cfg)
        HTML.unescape(html).should contain(%(<a href="u">see [^n]</a>))
        html.should contain(%(alt="plot [^n]"))
        html.scan("footnote-backref").size.should eq(1)
      end
    end

    it "preserves a footnote-shaped reference link but counts a note before an unresolved label" do
      cfg = make_config(footnotes: true)
      md = "[^n][id] [^n][missing]\n\n[id]: /go\n\n[^n]: note"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain(%(<a href="/go">^n</a> <sup))
      html.should contain("</sup>[missing]")
      html.scan("footnote-backref").size.should eq(1)
    end

    it "leaves extension delimiters in paragraph destinations unchanged" do
      cfg = make_config(ins: true, mark: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "[strike](https://example.com/a~~b~~) and [insert](https://example.com/c++d++)",
        markdown_config: cfg,
      )
      html.should contain(%(href="https://example.com/a~~b~~"))
      html.should contain(%(href="https://example.com/c++d++"))
      html.should_not contain("<del>")
      html.should_not contain("<ins>")
    end

    it "leaves extension delimiters in table-cell destinations unchanged" do
      cfg = make_config(ins: true, mark: true)
      html, _ = Hwaro::Processor::Markdown.render(
        "| Link |\n| --- |\n| [strike](https://example.com/a~~b~~) |",
        markdown_config: cfg,
      )
      html.should contain(%(href="https://example.com/a~~b~~"))
      html.should_not contain(%(href="https://example.com/a<del>b</del>"))
    end

    it "scans long lines of unmatched link syntax in linear time" do
      cfg = make_config
      ["x](" * 16000, "[x](" * 12000, "[x](a \"" * 7000, "[a](b (" * 7000, "[a](" * 8000 + " \"" + "t" * 8000].each do |line|
        started = Time.instant
        Hwaro::Content::Processors::MarkdownExtensions.preprocess(line + " ~~s~~", cfg).should contain("<del>s</del>")
        (Time.instant - started).should be < 1.second
      end
    end

    it "matches reference definitions on very long lines without exhausting the regex stack" do
      cfg = make_config
      ["> " * 100_000 + "[a]: b ~~x~~", "[a]: u \"" + "x" * 300_000 + "\" ~~x~~", "[a]: <" + "u" * 300_000 + "> ~~x~~"].each do |line|
        Hwaro::Content::Processors::MarkdownExtensions.preprocess(line, cfg).should be_a(String)
      end
      html_line = "<a" + %( b="c") * 50_000 + " ~~x~~>"
      Hwaro::Content::Processors::MarkdownExtensions.preprocess(html_line, cfg).should contain("<del>x</del>")
    end

    it "rewrites delimiters after text that is not an inline link" do
      html, _ = Hwaro::Processor::Markdown.render("[a](b ~~c~~)", markdown_config: make_config)
      html.should contain("<del>c</del>")
    end

    it "leaves extension delimiters in a titled reference definition unchanged" do
      html, _ = Hwaro::Processor::Markdown.render(
        "[ref][target]\n\n[target]: https://example.com/a~~b~~ \"T ~~t~~\"",
        markdown_config: make_config,
      )
      html.should contain(%(href="https://example.com/a~~b~~"))
      html.should contain(%(title="T ~~t~~"))
      html.should_not contain("<del>")
    end

    it "shields a reference definition whose label has multibyte characters" do
      html, _ = Hwaro::Processor::Markdown.render(
        "[참고][대상]\n\n[대상]: https://example.com/a~~b~~",
        markdown_config: make_config,
      )
      html.should contain(%(href="https://example.com/a~~b~~"))
    end

    it "rewrites delimiters on a line that only looks like a reference definition" do
      html, _ = Hwaro::Processor::Markdown.render(
        "[Label]: not ~~x~~ a def because trailing text",
        markdown_config: make_config,
      )
      html.should contain("<del>x</del>")
    end

    it "leaves delimiters in raw HTML attributes unchanged" do
      html, _ = Hwaro::Processor::Markdown.render(
        %(<span title="~~t~~">x</span> ~~s~~),
        markdown_config: make_config,
      )
      html.should contain(%(title="~~t~~"))
      html.should contain("<del>s</del>")
    end

    it "rewrites delimiters in text that only looks like an HTML tag" do
      html, _ = Hwaro::Processor::Markdown.render("<b ~~x~~ y>", markdown_config: make_config)
      html.should contain("<del>x</del>")
    end

    it "leaves extension delimiters in reference destinations unchanged" do
      html, _ = Hwaro::Processor::Markdown.render(
        "[ref][target]\n\n[target]: https://example.com/a~~b~~",
        markdown_config: make_config,
      )
      html.should contain(%(href="https://example.com/a~~b~~"))
    end
  end

  describe "indented code blocks" do
    it "leaves transforms alone inside an indented code run" do
      config = make_config(math: true)
      content = "Build:\n\n\techo ${A}/${B}\n\t~~x~~\n\n~~real~~ and $y$"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should contain("${A}/${B}")
      result.should contain("~~x~~")
      result.should contain("<del>real</del>")
      result.should contain("math-inline")
    end

    it "still transforms 4-space list continuations" do
      content = "- item\n\n    ~~strike~~ continues"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("<del>strike</del>")
    end

    it "still converts nested task lists at 4-space indent" do
      config = make_config(task_lists: true)
      content = "- [ ] outer\n    - [ ] nested"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.scan("checkbox").size.should eq 2
    end

    it "leaves indented code inside a list item untouched" do
      config = make_config(task_lists: true)
      content = "- item\n\n      - [ ] literal task\n      - ~~literal strike~~"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: config)
      html.should contain("- [ ] literal task")
      html.should contain("- ~~literal strike~~")
      html.should_not contain("checkbox")
      html.should_not contain("<del>")
    end

    it "leaves indented code alone after an unclosed HTML comment" do
      config = make_config(math: true)
      ["- item one\n  <!-- draft note, never closed\n\nText after list.\n\n    code ~~C1~~ $y$",
       "Paragraph text\n    <!-- not a comment block\n\nLater.\n\n    code ~~C1~~ $y$",
       "<!-->\n\nText.\n\n    code ~~C1~~ $y$"].each do |content|
        html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: config)
        html.should contain("code ~~C1~~ $y$")
        html.should_not contain("<del>")
        html.should_not contain("math-inline")
      end
    end

    it "leaves indented code alone after a blockquote closes the list above it" do
      config = make_config(math: true, footnotes: true)
      content = "- item one\n- item two\n\n> A note after the list.\n\n    code ~~C1~~ $y$\n\n" \
                "1. step\n\n> [!NOTE]\n> tip\n\n    $ echo ~~C2~~ [^n]\n\n[^n]: foot"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: config)
      html.should contain("code ~~C1~~ $y$")
      html.should contain("$ echo ~~C2~~ [^n]")
      html.should_not contain("<del>")
      html.should_not contain("math-inline")
      html.should_not contain(%(<section class="footnotes">))
    end

    it "applies extensions in nested list items indented four or more columns" do
      config = make_config(task_lists: true, math: true, ins: true, mark: true, footnotes: true)
      content = "- a\n\n    - b ~~S1~~\n\n        - c ~~S2~~ $x^2$ ++I1++\n\n" \
                "        - [ ] task\n\n      paragraph of b ~~S3~~ ==M1== [^f1]\n\n[^f1]: note"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: config)
      html.should_not contain("<pre>")
      html.should contain("<del>S1</del>")
      html.should contain("<del>S2</del>")
      html.should contain("<del>S3</del>")
      html.should contain("<ins>I1</ins>")
      html.should contain("<mark>M1</mark>")
      html.should contain("math-inline")
      html.should contain("checkbox")
      html.should contain(%(<sup class="footnote-ref">))
      html.should contain(%(<section class="footnotes">))
    end
  end

  describe "math fence and code-span awareness" do
    it "leaves $$ inside fenced code blocks verbatim" do
      content = "```make\nall:\n\techo $$PATH\n\techo $$HOME\n```"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should eq(content)
    end

    it "leaves $...$ inside inline code spans verbatim" do
      content = "Use `$HOME` and `$PATH` to read env vars."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should eq(content)
    end

    it "still renders math on a line that also has inline code" do
      content = "The value `x` equals $y+1$ here."
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("math-inline")
      result.should contain("`x`")
      result.should_not contain("$y+1$")
    end

    it "uses single-backslash delimiters inside raw HTML blocks" do
      content = "<td>$x+y$</td>"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config(math: true))
      result.should contain("\\(x+y\\)")
      result.should_not contain("\\\\(")
    end
  end

  describe "footnote refs in inline code" do
    it "leaves a literal `[^1]` code span verbatim" do
      config = make_config(footnotes: true)
      content = "Real ref[^1] and literal `[^1]` in code.\n\n[^1]: note"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should contain("`[^1]`")
      result.should contain("fnref-1")
    end
  end

  describe "CRLF line endings" do
    it "extracts heading ids from CRLF content" do
      config = make_config(heading_ids: true)
      content = "## Title {#custom}\r\n\r\nbody\r\n"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, config)
      result.should contain("<!--HID:custom-->")
    end
  end

  describe "definition lists inside fences" do
    it "leaves Term/: def syntax inside a fenced example verbatim" do
      content = "```\nTerm\n: Definition\n```"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_definition_lists(content)
      result.should eq(content)
    end
  end

  describe "extensions inside table cells and definitions (end-to-end)" do
    it "renders strikethrough inside a table cell" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| ~~del me~~ |", markdown_config: make_config)
      html.should contain("<td><del>del me</del></td>")
      html.should_not contain("&lt;del&gt;")
    end

    it "renders inline math inside a table cell with single-backslash delimiters" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| $x+y$ |", markdown_config: make_config(math: true))
      html.should contain("<td><span class=\"math math-inline\">\\(x+y\\)</span></td>")
    end

    it "escapes math bodies in cells, definitions and footnotes exactly once" do
      md = "| col |\n|-----|\n| $a<b$ and $c\\&d$ |\n\nT\n: $x<y$\n\nN[^1]\n\n[^1]: fn $f>g$"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: make_config(math: true, definition_lists: true, footnotes: true))
      html.should contain(%(<td><span class="math math-inline">\\(a&lt;b\\)</span> and <span class="math math-inline">\\(c\\&amp;d\\)</span></td>))
      html.should contain(%(<dd><span class="math math-inline">\\(x&lt;y\\)</span></dd>))
      html.should contain(%(<p>fn <span class="math math-inline">\\(f&gt;g\\)</span> <a href="#fnref-1"))
      html.should_not contain("&amp;lt;")
    end

    it "renders footnote refs inside a table cell" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| see[^1] |\n\n[^1]: note", markdown_config: make_config(footnotes: true))
      html.should contain("<td>see<sup class=\"footnote-ref\">")
      html.should contain("class=\"footnotes\"")
    end

    it "renders strikethrough inside a definition body" do
      html, _ = Hwaro::Processor::Markdown.render("Term\n: has ~~del~~ text", markdown_config: make_config(definition_lists: true))
      html.should contain("<dd>has <del>del</del> text</dd>")
    end

    it "renders strikethrough inside an extracted footnote body" do
      html, _ = Hwaro::Processor::Markdown.render("Note[^1].\n\n[^1]: has ~~del~~ text", markdown_config: make_config(footnotes: true))
      html.should contain("has <del>del</del> text")
      html.should_not contain("&lt;del&gt;")
    end
  end

  describe "strikethrough inside math" do
    it "keeps both references and definition lines in math literal" do
      cfg = make_config(math: true, footnotes: true)
      md = "$a[^n]$\n\n$$\n[^n]: example\n$$\n\nReal [^n]\n\n[^n]: actual"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain("a[^n]")
      html.should contain("\n[^n]: example\n")
      html.should contain("<p>actual <a")
      html.scan("footnote-backref").size.should eq(1)
    end

    it "decides which notes are inside math after protecting link data and wrapped code" do
      cfg = make_config(math: true, footnotes: true)
      md = "`use\n$HOME` [^n] `$PWD`\n\n[go](/go \"`\") $a[^n]$ `code` [^n]\n\n[^n]: real"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: cfg)
      html.should contain("<code>use $HOME</code> <sup")
      html.should contain("a[^n]")
      html.scan("footnote-backref").size.should eq(2)
    end

    it "keeps ~~ verbatim inside inline math" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess("$~~x~~$", make_config(math: true))
      result.should contain("math-inline")
      result.should contain("~~x~~")
      result.should_not contain("<del>")
    end

    it "still strikes outside math on the same line" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess("~~a~~ and $~~b~~$", make_config(math: true))
      result.should contain("<del>a</del>")
      result.should contain("~~b~~")
    end

    it "keeps ~~ verbatim inside multi-line display math" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess("$$\na ~~b~~ c\n$$", make_config(math: true))
      result.should contain("math-display")
      result.should contain("~~b~~")
      result.should_not contain("<del>")
    end

    it "applies strikethrough to $-delimited text when math is disabled" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess("$~~x~~$", make_config)
      result.should contain("$<del>x</del>$")
    end

    it "keeps ~~ verbatim inside math in a table cell (end-to-end)" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| $~~x~~$ |", markdown_config: make_config(math: true))
      html.should contain("\\(~~x~~\\)")
      html.should_not contain("<del>")
    end

    it "still strikes non-math cell text when math is enabled" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| ~~strike~~ and $x$ |", markdown_config: make_config(math: true))
      html.should contain("<del>strike</del>")
      html.should contain("\\(x\\)")
    end

    it "keeps ~~ verbatim inside math in a definition body" do
      html, _ = Hwaro::Processor::Markdown.render("Term\n: value $~~x~~$ here", markdown_config: make_config(math: true, definition_lists: true))
      html.should contain("~~x~~")
      html.should_not contain("<del>")
    end

    it "keeps math spans untouched in footnote bodies while striking the rest" do
      html, _ = Hwaro::Processor::Markdown.render("Note[^1].\n\n[^1]: formula $~~x~~$ and ~~real~~", markdown_config: make_config(math: true, footnotes: true))
      html.should contain(%(<span class="math math-inline">\\(~~x~~\\)</span>))
      html.should contain("<del>real</del>")
    end

    it "leaves links inside math untouched in table cells" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| $f([x])(y)$ |", markdown_config: make_config(math: true))
      html.should contain("\\(f([x])(y)\\)")
      html.should_not contain("<a href")
    end
  end

  describe "emphasis chars inside inline math" do
    it "keeps * inside inline math literal (no emphasis pairing across spans)" do
      html, _ = Hwaro::Processor::Markdown.render("Two products: $a*b$ and $c*d$.", markdown_config: make_config(math: true))
      html.should contain("\\(a*b\\)")
      html.should contain("\\(c*d\\)")
      html.should_not contain("<em>")
    end

    it "keeps _ inside inline math literal" do
      html, _ = Hwaro::Processor::Markdown.render("Indices $a_i$ and $b_j$.", markdown_config: make_config(math: true))
      html.should contain("\\(a_i\\)")
      html.should contain("\\(b_j\\)")
      html.should_not contain("<em>")
    end
  end

  describe "code spans already rendered to <code> HTML (cells, definitions)" do
    it "keeps `$x$` in a table cell as literal code, not math" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| `$x$` |", markdown_config: make_config(math: true))
      html.should contain("<code>$x$</code>")
      html.should_not contain("math-inline")
    end

    it "keeps `~~x~~` in a table cell as literal code" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| `~~x~~` |", markdown_config: make_config)
      html.should contain("<code>~~x~~</code>")
      html.should_not contain("<del>")
    end

    it "keeps `[^1]` in a table cell literal while the real ref still links" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| `[^1]` and real[^1] |\n\n[^1]: note", markdown_config: make_config(footnotes: true))
      html.should contain("<code>[^1]</code>")
      html.should contain("real<sup class=\"footnote-ref\">")
    end

    it "keeps `~~x~~` in a definition literal while striking outside it" do
      html, _ = Hwaro::Processor::Markdown.render("Term\n: has `~~x~~` and ~~real~~", markdown_config: make_config(definition_lists: true))
      html.should contain("<code>~~x~~</code>")
      html.should contain("<del>real</del>")
    end

    it "does not mathify author-written inline <code> content" do
      html, _ = Hwaro::Processor::Markdown.render("Author <code>$x$</code> in paragraph.", markdown_config: make_config(math: true))
      html.should contain("<code>$x$</code>")
      html.should_not contain("math-inline")
    end
  end

  describe "F10 inline markup — ins" do
    it "converts ++text++ to <ins>" do
      html, _ = Hwaro::Processor::Markdown.render("++inserted++ text", markdown_config: make_config(ins: true))
      html.should contain("<ins>inserted</ins>")
    end

    it "leaves ++text++ literal when the flag is off" do
      html, _ = Hwaro::Processor::Markdown.render("++inserted++ text", markdown_config: make_config)
      html.should contain("++inserted++")
      html.should_not contain("<ins>")
    end

    it "leaves ++text++ untouched inside a backtick code span" do
      html, _ = Hwaro::Processor::Markdown.render("`++inserted++`", markdown_config: make_config(ins: true))
      html.should contain("<code>++inserted++</code>")
      html.should_not contain("<ins>")
    end

    it "leaves ++text++ untouched inside a fenced code block" do
      content = "```\n++inserted++\n```"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: make_config(ins: true))
      html.should contain("++inserted++")
      html.should_not contain("<ins>")
    end

    it "leaves ++text++ untouched inside an author-written <code> HTML span" do
      html, _ = Hwaro::Processor::Markdown.render("Author <code>++x++</code> text.", markdown_config: make_config(ins: true))
      html.should contain("<code>++x++</code>")
      html.should_not contain("<ins>")
    end

    it "does not touch a lone C++ (no closing delimiter)" do
      html, _ = Hwaro::Processor::Markdown.render("C++ is nice", markdown_config: make_config(ins: true))
      html.should contain("C++ is nice")
      html.should_not contain("<ins>")
    end
  end

  describe "F10 inline markup — mark" do
    it "converts ==text== to <mark>" do
      html, _ = Hwaro::Processor::Markdown.render("==highlighted== text", markdown_config: make_config(mark: true))
      html.should contain("<mark>highlighted</mark>")
    end

    it "leaves ==text== literal when the flag is off" do
      html, _ = Hwaro::Processor::Markdown.render("==highlighted==", markdown_config: make_config)
      html.should contain("==highlighted==")
      html.should_not contain("<mark>")
    end

    it "leaves ==text== untouched inside a backtick code span" do
      html, _ = Hwaro::Processor::Markdown.render("`==x==`", markdown_config: make_config(mark: true))
      html.should contain("<code>==x==</code>")
      html.should_not contain("<mark>")
    end

    it "leaves ==text== untouched inside a fenced code block" do
      content = "```\n==x==\n```"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: make_config(mark: true))
      html.should contain("==x==")
      html.should_not contain("<mark>")
    end

    it "leaves ==text== untouched inside an author-written <code> HTML span" do
      html, _ = Hwaro::Processor::Markdown.render("Author <code>==x==</code> text.", markdown_config: make_config(mark: true))
      html.should contain("<code>==x==</code>")
      html.should_not contain("<mark>")
    end

    it "does not touch a setext heading underline (Title\\n=====)" do
      html, _ = Hwaro::Processor::Markdown.render("Title\n=====", markdown_config: make_config(mark: true))
      html.should contain(">Title</h1>")
      html.should_not contain("<mark>")
    end

    it "does not touch spaced == (a == b)" do
      html, _ = Hwaro::Processor::Markdown.render("a == b", markdown_config: make_config(mark: true))
      html.should contain("a == b")
      html.should_not contain("<mark>")
    end

    it "keeps == verbatim inside math even when mark is enabled" do
      html, _ = Hwaro::Processor::Markdown.render("$a == b$", markdown_config: make_config(math: true, mark: true))
      html.should contain("a == b")
      html.should_not contain("<mark>")
    end
  end

  describe "F10 inline markup — sub" do
    it "converts ~text~ to <sub>" do
      html, _ = Hwaro::Processor::Markdown.render("H~2~O", markdown_config: make_config(sub: true))
      html.should contain("H<sub>2</sub>O")
    end

    it "leaves ~text~ literal when the flag is off" do
      html, _ = Hwaro::Processor::Markdown.render("H~2~O", markdown_config: make_config)
      html.should contain("H~2~O")
      html.should_not contain("<sub>")
    end

    it "leaves ~text~ untouched inside a backtick code span" do
      html, _ = Hwaro::Processor::Markdown.render("`~x~`", markdown_config: make_config(sub: true))
      html.should contain("<code>~x~</code>")
      html.should_not contain("<sub>")
    end

    it "leaves ~text~ untouched inside a fenced code block" do
      content = "```\n~x~\n```"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: make_config(sub: true))
      html.should contain("~x~")
      html.should_not contain("<sub>")
    end

    it "leaves ~text~ untouched inside an author-written <code> HTML span" do
      html, _ = Hwaro::Processor::Markdown.render("Author <code>~x~</code> text.", markdown_config: make_config(sub: true))
      html.should contain("<code>~x~</code>")
      html.should_not contain("<sub>")
    end

    it "converts strikethrough and sub together on the same line (~~x~~ and ~y~)" do
      html, _ = Hwaro::Processor::Markdown.render("~~x~~ and ~y~", markdown_config: make_config(sub: true))
      html.should contain("<del>x</del>")
      html.should contain("<sub>y</sub>")
    end
  end

  describe "F10 inline markup — sup" do
    it "converts ^text^ to <sup>" do
      html, _ = Hwaro::Processor::Markdown.render("x^2^ formula", markdown_config: make_config(sup: true))
      html.should contain("x<sup>2</sup> formula")
    end

    it "leaves ^text^ literal when the flag is off" do
      html, _ = Hwaro::Processor::Markdown.render("x^2^", markdown_config: make_config)
      html.should contain("x^2^")
      html.should_not contain("<sup>")
    end

    it "leaves ^text^ untouched inside a backtick code span" do
      html, _ = Hwaro::Processor::Markdown.render("`x^2^`", markdown_config: make_config(sup: true))
      html.should contain("<code>x^2^</code>")
      html.should_not contain("<sup>")
    end

    it "leaves ^text^ untouched inside a fenced code block" do
      content = "```\nx^2^\n```"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: make_config(sup: true))
      html.should contain("x^2^")
      html.should_not contain("<sup>")
    end

    it "leaves ^text^ untouched inside an author-written <code> HTML span" do
      html, _ = Hwaro::Processor::Markdown.render("Author <code>x^2^</code> text.", markdown_config: make_config(sup: true))
      html.should contain("<code>x^2^</code>")
      html.should_not contain("<sup>")
    end

    it "does not mangle a footnote reference marker ([^1]) when sup is also enabled" do
      html, _ = Hwaro::Processor::Markdown.render("Note[^1].\n\n[^1]: text", markdown_config: make_config(footnotes: true, sup: true))
      html.should contain(%(<sup class="footnote-ref">))
      html.should_not contain(%(<sup>1]</sup>))
    end
  end

  describe "F10 inline markup inside table cells, definitions, and footnotes" do
    it "renders mark inside a table cell" do
      html, _ = Hwaro::Processor::Markdown.render("| col |\n|-----|\n| ==x== |", markdown_config: make_config(mark: true))
      html.should contain("<td><mark>x</mark></td>")
    end

    it "renders sub inside a definition body" do
      html, _ = Hwaro::Processor::Markdown.render("Term\n: H~2~O", markdown_config: make_config(definition_lists: true, sub: true))
      html.should contain("<dd>H<sub>2</sub>O</dd>")
    end

    it "renders sup inside a footnote body" do
      html, _ = Hwaro::Processor::Markdown.render("Note[^1].\n\n[^1]: x^2^ formula", markdown_config: make_config(footnotes: true, sup: true))
      html.should contain("x<sup>2</sup> formula")
    end
  end

  describe "F9 markdown attributes — headings and images" do
    it "renders id/class/other attrs end-to-end on a heading" do
      cfg = make_config(attributes: true, heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render("## H {#i .c k=v}", markdown_config: cfg)
      html.should contain(%(<h2 id="i" class="c" k="v">H</h2>))
    end

    it "renders a pure {#id} block byte-equal to attributes-off, when heading_ids is also on" do
      cfg_on = make_config(attributes: true, heading_ids: true)
      cfg_off = make_config(heading_ids: true)
      content = "## H {#id}\n\nBody.\n"
      html_on, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg_on)
      html_off, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg_off)
      html_on.should eq(html_off)
    end

    it "renders a digit-leading pure {#id} block byte-equal to attributes-off (#792)" do
      cfg_on = make_config(attributes: true, heading_ids: true)
      cfg_off = make_config(heading_ids: true)
      content = "## 1. Create a project {#1-create-a-project}\n\nBody.\n"
      html_on, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg_on)
      html_off, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg_off)
      html_on.should eq(html_off)
      html_on.should contain(%(<h2 id="1-create-a-project">))
    end

    it "applies a digit-leading id alongside other tokens (#792)" do
      cfg = make_config(attributes: true, heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render("## H {#1-intro .c}", markdown_config: cfg)
      html.should contain(%(<h2 id="1-intro" class="c">H</h2>))
    end

    it "publishes no event handler of a block" do
      cfg = make_config(attributes: true, heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render(%(## T {onclick="a()" .x}\n\n![a](b.png){onerror=c width=3}\n), markdown_config: cfg)
      html.should contain(%(<h2 class="x" id="t">T</h2>))
      html.should contain(%(<img src="b.png" alt="a" width="3" />))
    end

    it "leaves {#id .class key=val} literal when the attributes flag is off" do
      cfg = make_config(heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render("## H {#i .c k=v}", markdown_config: cfg)
      html.should contain("H {#i .c k=v}")
      html.should_not contain(%(class="c"))
    end

    it "strips the attribute block under safe mode instead of leaking a marker" do
      cfg = make_config(attributes: true)
      cfg.safe = true
      html, _ = Hwaro::Processor::Markdown.render("## H {#i .c}\n", safe: true, markdown_config: cfg)
      html.should contain("H")
      html.should_not contain("{#")
      html.should_not contain("HATTR")
    end

    it "leaves an attribute-block-like line verbatim inside a fenced code block" do
      cfg = make_config(attributes: true)
      content = "```\n## H {#i .c}\n```\n"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg)
      html.should contain("## H {#i .c}")
      html.should_not contain(%(class="c"))
    end

    it "handles a CRLF-terminated heading attribute line" do
      cfg = make_config(attributes: true)
      html, _ = Hwaro::Processor::Markdown.render("## H {#id}\r\n\r\nBody\r\n", markdown_config: cfg)
      html.should contain(%(<h2 id="id">H</h2>))
    end

    it "merges an inline image's attribute block onto the generated <img> tag" do
      cfg = make_config(attributes: true)
      html, _ = Hwaro::Processor::Markdown.render("![a](b){.r width=300}", markdown_config: cfg)
      html.should contain(%(<img src="b" alt="a" class="r" width="300" />))
    end

    it "leaves an invalid attribute block literal" do
      cfg = make_config(attributes: true, heading_ids: true)
      html, _ = Hwaro::Processor::Markdown.render("## H {#bad k=<}", markdown_config: cfg)
      html.should contain("H {#bad k=&lt;}")
    end

    it "keeps working alongside lazy_loading's own <img> attribute injection" do
      cfg = make_config(attributes: true)
      html, _ = Hwaro::Processor::Markdown.render("![a](b.png){.r width=300}", lazy_loading: true, markdown_config: cfg)
      html.should contain(%(<img loading="lazy" src="b.png" alt="a" class="r" width="300" />))
    end

    it "cleans up a stray/malformed HATTR marker rather than leaking it" do
      result = Hwaro::Content::Processors::MarkdownExtensions.postprocess_attributes("<p>x</p><!--HATTR:00-->")
      result.should_not contain("HATTR")
    end

    it "respects and dedupes an attribute id in the TOC, with anchors pointing at it" do
      cfg = make_config(attributes: true)
      content = "## A {#x}\n\nbody\n\n## B {#x}\n\nbody2\n"
      html, toc = Hwaro::Content::Processors::Markdown.new.render_with_anchors(content, markdown_config: cfg)
      html.scan(/<h2 id="x">/).size.should eq(1)
      html.scan(/<h2 id="x-1">/).size.should eq(1)
      toc.size.should eq(2)
      toc[0].id.should eq("x")
      toc[1].id.should eq("x-1")
    end
  end

  describe "code-span stash restore" do
    it "terminates when a code span forges its own placeholder token" do
      # Raw NULs in the source file can forge the internal "\x00CS0\x00"
      # stash token INSIDE the very code span that becomes index 0. An
      # unbounded fixed-point restore re-expands the span into itself on
      # every pass and hangs the build; the restore must hard-cap its
      # passes instead.
      content = "a `\u0000CS0\u0000` b ~~x~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("<del>x</del>")
    end

    it "restores a backtick span nested inside an HTML code span" do
      content = "<code>`tick`</code> ~~x~~"
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess(content, make_config)
      result.should contain("<code>`tick`</code>")
      result.should contain("<del>x</del>")
    end
  end

  describe "raw HTML code blocks" do
    it "keeps processing after a custom element named like a raw-code tag" do
      config = make_config(math: true)
      content = "<style-guide>\n\n~~S1~~ $x$\n\n</style-guide>\n\n~~S2~~"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: config)
      html.should contain("<del>S1</del>")
      html.should contain("<del>S2</del>")
      html.should contain("math-inline")
    end

    it "leaves math, strikethrough, and footnote references untouched" do
      config = make_config(math: true, footnotes: true)
      content = "<pre>\n$alpha$ ~~literal~~ [^1]\n</pre>\n\n[^1]: note text"
      html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: config)
      html.should contain("$alpha$ ~~literal~~ [^1]")
      html.should_not contain("math-inline")
      html.should_not contain("<del>")
      html.should_not contain(%(<sup class="footnote-ref">))
      html.should_not contain(%(<section class="footnotes">))
    end
  end

  describe "math next to links, tags and image alt text" do
    render = ->(content : String, cfg : Hwaro::Models::MarkdownConfig) { Hwaro::Processor::Markdown.render(content, markdown_config: cfg)[0] }

    it "does not find math in a link destination, title, autolink or tag attribute" do
      cfg = make_config(math: true)
      html = render.call("[odata](http://x.com/api?$filter=a&$top=2)", cfg)
      html.should contain(%(<a href="http://x.com/api?$filter=a&amp;$top=2">odata</a>))
      html.should_not contain("math-inline")

      html = render.call("<http://x.com/$a$/b>", cfg)
      html.should contain(%(<a href="http://x.com/$a$/b">))

      html = render.call("![img](http://x.com/$a$/b.png)", cfg)
      html.should contain(%(<img src="http://x.com/$a$/b.png" alt="img" />))

      html = render.call(%([t](http://x.com/ "cost $a$ and $b$")), cfg)
      html.should contain(%(title="cost $a$ and $b$"))

      html = render.call(%(<img src="http://x.com/$a$/b.png" alt="p">), cfg)
      html.should contain(%(<img src="http://x.com/$a$/b.png" alt="p">))
    end

    it "resolves a reference link whose definition has dollar signs" do
      cfg = make_config(math: true)
      html = render.call("see [ref][r1]\n\n[r1]: http://x.com/$a$/b \"T $a$\"\n", cfg)
      html.should contain(%(<a href="http://x.com/$a$/b" title="T $a$">ref</a>))
    end

    it "still renders math in link text and prose next to links" do
      cfg = make_config(math: true)
      html = render.call("[$x$](http://x.com/u) and $f[x](y)$ and $a$", cfg)
      html.scan("math-inline").size.should eq(3)
      html.should contain(%(href="http://x.com/u"))
    end

    it "keeps extension markup out of image alt text" do
      cfg = make_config(math: true, footnotes: true)
      html = render.call("![Chart of energy $E=mc^2$ per year](i.png)", cfg)
      html.should contain(%(alt="Chart of energy $E=mc^2$ per year"))
      html.should_not contain("math-inline")

      html = render.call("![Figure[^1]](j.png)\n\n[^1]: note", cfg)
      html.should contain(%(alt="Figure[^1]"))
      html.should_not contain("footnote-ref")

      cfg = make_config(ins: true, mark: true, sub: true, sup: true)
      html = render.call("![a ~~s~~ b ==m== c ++i++ H~2~O x^2^](k.png)", cfg)
      html.should contain(%(alt="a ~~s~~ b ==m== c ++i++ H~2~O x^2^"))
      html.should_not contain("<del>")
      html.should_not contain("<mark>")
    end

    it "keeps rewriting prose around an image and image attributes working" do
      cfg = make_config(attributes: true)
      html = render.call("~~gone~~ ![a ~~b~~](i.png){.r width=300} ~~too~~", cfg)
      html.should contain("<del>gone</del>")
      html.should contain("<del>too</del>")
      html.should contain(%(<img src="i.png" alt="a ~~b~~" class="r" width="300" />))
    end
  end
end

# `[markdown] safe = true` strips the author's raw HTML, but the extensions'
# own markup reaches markd as raw HTML too and used to be stripped with it.
private def render_safe(content : String) : String
  cfg = make_config(task_lists: true, footnotes: true, definition_lists: true, math: true,
    ins: true, mark: true, sub: true, sup: true)
  cfg.containers = true
  cfg.safe = true
  html, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg, safe: true)
  html.should_not match(/hwaro[0-9a-f]{24}/) # no safe-mode mark leaks
  html
end

describe "safe mode extension markup" do
  it "keeps every extension's markup" do
    html = render_safe(<<-MD)
      | h |
      |---|
      | **b** |

      Term
      : Def

      - [ ] todo
      - [x] done

      ~~del~~ ++ins++ ==mark== H~2~O x^2^ ref[^1] $x^2$

      $$
      y
      $$

      :::tip
      body
      :::

      [^1]: Note **n**.
      MD
    html.should contain("<table>\n<thead>\n<tr>\n<th>h</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n<td><strong>b</strong></td>\n</tr>\n</tbody>\n</table>")
    html.should contain("<dl>\n<dt>Term</dt>\n<dd>Def</dd>\n</dl>")
    html.should contain(%(<li><input type="checkbox" disabled> todo</li>))
    html.should contain(%(<li><input type="checkbox" checked disabled> done</li>))
    html.should contain(%(<del>del</del> <ins>ins</ins> <mark>mark</mark> H<sub>2</sub>O x<sup>2</sup> ref<sup class="footnote-ref"><a href="#fn-1" id="fnref-1">[1]</a></sup> <span class="math math-inline">\\(x^2\\)</span>))
    html.should contain(%(<div class="math math-display">\\[\ny\n\\]</div>))
    html.should contain(%(<div class="admonition admonition-tip">\n<p class="admonition-title">Tip</p>\n<p>body</p>\n</div>))
    html.should contain(%(<section class="footnotes">))
    html.should contain(%(<p>Note <strong>n</strong>. <a href="#fnref-1" class="footnote-backref">))
    html.should_not contain("raw HTML omitted")
  end

  it "still omits author raw HTML, wherever it sits" do
    html = render_safe(<<-MD)
      | <b>cell</b> | <img src=x onerror=alert(1)> |
      |---|---|
      | a | b |
      <script>alert(2)</script>
      <img src=x onerror=alert(3)

      ~~<script>alert(4)</script>~~ <b>inline</b>

      Term <i>t</i>
      : Def <script>alert(5)</script>

      <div>~~x~~ <span onclick="alert(6)">y</span></div>

      $$
      z
      $$
      </div></main><script>alert(7)</script>

      Ref[^n].

      [^n]: <img src=x onerror=alert(8)> body

      <!--HWARO-FOOTNOTES-START-->
      <!--HWARO-FN:x:1.1:<img src=x onerror=alert(9)>-->
      <!--HWARO-FOOTNOTES-END-->
      MD
    html.should_not match(/<(script|img|b|i|span|main)[\s>]/)
    html.should_not contain("</div></main>")
    html.should_not contain("onclick=")
    html.should contain("<!-- raw HTML omitted -->")
    # Cell, term and footnote text is escaped.
    html.should contain("<th>&lt;b&gt;cell&lt;/b&gt;</th>")
    html.should contain("<dt>Term &lt;i&gt;t&lt;/i&gt;</dt>")
    html.should contain("&lt;img src=x onerror=alert(8)&gt; body")
    html.scan(/<div\b/).size.should eq(html.scan(/<\/div>/).size)
  end

  it "renders the same markup as safe = false when there is no raw HTML" do
    content = "| a |\n|---|\n| ~~b~~ $c$ |\n\nT\n: d[^1]\n\n- [x] e\n\n[^1]: f"
    cfg = make_config(task_lists: true, footnotes: true, definition_lists: true, math: true,
      ins: true, mark: true, sub: true, sup: true)
    cfg.containers = true
    unsafe, _ = Hwaro::Processor::Markdown.render(content, markdown_config: cfg)
    render_safe(content).should eq(unsafe)
  end
end

describe "Hwaro::Content::Processors::MarkdownExtensions raw-text bodies" do
  bodies = ->(html : String) do
    Hwaro::Content::Processors::MarkdownExtensions.raw_text_spans(html).map { |r| html.byte_slice(r.begin, r.end - r.begin) }
  end

  it "closes a body at its end tag in any case" do
    bodies.call(%(<SCRIPT>a</SCRIPT><p>m</p><Style>b</STYLE ><script>c</script\n>)).should eq(["a", "b", "c"])
  end

  it "opens no body at an opener inside another tag's quoted value" do
    bodies.call(%(<a title="<textarea>" data-t='<script>'>x</a><p>m</p><textarea>t</textarea>)).should eq(["t"])
  end

  it "keeps the opening tag's own attributes out of the body" do
    bodies.call(%(<script src="/a.js" data-x="1>2">b</script>)).should eq(["b"])
  end

  it "opens no body at a custom element named script-*, style-* or textarea-*" do
    bodies.call(%(<style-guide>a</style-guide><script-loader x="1">b</script-loader><textarea-autosize>c</textarea-autosize><script>d</script>))
      .should eq(["d"])
  end

  # Regression: `<!-->` and `<!--->` are whole (empty) comments to a browser;
  # the scan ran them on to the next `-->`, past the script between.
  it "ends an abruptly closed comment at its own `>`" do
    bodies.call(%(<!--><script>a</script><!---><script>b</script><!----><script>c</script><!-- x -->)).should eq(["a", "b", "c"])
    html = Hwaro::Processor::Markdown.render(%(<!-->\n\n<script>var s = "<img src=x>";</script>\n\n<!-- n -->\n), lazy_loading: true)[0]
    html.should contain(%(var s = "<img src=x>";))
  end

  it "does not close a body at a longer tag name" do
    bodies.call(%(<style>a</styles>b</style>)).should eq(["a</styles>b"])
  end

  it "yields script bodies on their own when asked" do
    html = %(<p>a</p><script>b</script><textarea>c</textarea>)
    Hwaro::Content::Processors::MarkdownExtensions.outside_raw_text(html, scripts: true, &.upcase)
      .should eq(%(<P>A</P><SCRIPT>B</SCRIPT><TEXTAREA>c</TEXTAREA>))
  end

  it "applies the external-link policy between upper-case raw-text elements" do
    cfg = make_config
    cfg.external_links_target_blank = true
    html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
      %(<SCRIPT>a</SCRIPT><a href="https://e.com">x</a><script>b</script>), cfg
    )
    html.should contain(%(href="https://e.com" target="_blank"))
  end

  it "stays linear on tags whose quoted value holds a `<` and never ends" do
    t = Time.instant
    Hwaro::Content::Processors::MarkdownExtensions.raw_text_spans(%(<a x="<" ) * 40_000 + "<script>").should be_empty
    (Time.instant - t).should be < 5.seconds
  end
end
