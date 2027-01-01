require "../../../spec_helper"

describe Hwaro::Content::Processors::TableParser do
  # 60 KB of this made 50 million cells.
  it "leaves short rows short when filling them would multiply the page" do
    wide = "|a" * 3000 + "|\n" + "|-" * 3000 + "|\n" + "|b|\n" * 3000
    html = Hwaro::Content::Processors::TableParser.process("|a|b|\n|-|-|\n|c|\n\n#{wide}")
    html.should contain("<tr>\n<td>c</td>\n<td></td>\n</tr>")
    html.scan("<td>b</td>").size.should eq(3000)
    html.bytesize.should be < 500_000
  end

  describe ".has_table?" do
    it "returns false for pipe-only header without separator row" do
      Hwaro::Content::Processors::TableParser.has_table?("| a | b |").should be_false
    end

    it "returns false when content has no pipe characters" do
      Hwaro::Content::Processors::TableParser.has_table?("no table here").should be_false
    end

    it "returns false for empty string" do
      Hwaro::Content::Processors::TableParser.has_table?("").should be_false
    end

    it "returns false for a pipe without separator row" do
      Hwaro::Content::Processors::TableParser.has_table?("a | b").should be_false
    end

    it "returns true when content has a separator row with pipes" do
      content = "Header 1 | Header 2\n---------|--------\nCell 1   | Cell 2"
      Hwaro::Content::Processors::TableParser.has_table?(content).should be_true
    end

    it "returns true when content has a separator row with leading pipes" do
      content = "| Header 1 | Header 2 |\n|----------|----------|\n| Cell 1   | Cell 2   |"
      Hwaro::Content::Processors::TableParser.has_table?(content).should be_true
    end

    it "returns true when separator has alignment colons" do
      content = "| Left | Center | Right |\n|:-----|:------:|------:|\n| a    | b      | c     |"
      Hwaro::Content::Processors::TableParser.has_table?(content).should be_true
    end

    # The gate before its whitespace runs stopped crossing newlines: three
    # adjacent `\s*` made it cubic in the length of a whitespace run, so a
    # page of deeply indented lines took seconds and a 4000-space run raised
    # "match limit exceeded". It is only a gate, so the new one must answer
    # exactly as the old one did.
    it "answers exactly as the backtracking gate did" do
      old_gate = /^\s*(?:> ?)?\s*\|?\s*:?-+:?\s*\|/m
      ["|---|", "a | b\n---|---", "> | a |\n> |---|", ">\n|---|", "> \n \n| \n :-: \n\n |", "|\n---\n|", "--- \n\n\t|", "|---",
       "|---\n| 1 |", " | - |", "\r|\r-\r|", "-\n", "> > |---|", ">|-|", ": - |", ":-:\n\n\n|", "a\n\n\n-|"].each do |text|
        Hwaro::Content::Processors::TableParser.has_table?(text).should eq(old_gate.matches?(text)), text.inspect
      end
      rng = Random.new(20261111)
      alphabet = [" ", " ", "\t", "\r", "\n", "\n", "|", "|", "-", "-", ":", ">", "> ", "a", " ", "　", "\n\n", "---", "\\"]
      matched = 0
      100_000.times do
        text = String.build { |io| rng.rand(0..12).times { io << alphabet.sample(rng) } }
        want = old_gate.matches?(text)
        matched += 1 if want
        Hwaro::Content::Processors::TableParser.has_table?(text).should eq(want), text.inspect
      end
      matched.should be > 5_000 # the corpus does exercise the "yes" side
    end

    it "reads long whitespace runs and deep indentation without backtracking" do
      Hwaro::Content::Processors::TableParser.has_table?("intro\n\n" + " " * 600_000 + "a | b\n").should be_false
      Hwaro::Content::Processors::TableParser.has_table?("a\n" + "\n" * 600_000 + "b | c\n").should be_false
      table = "\n| a | b |\n|---|---|\n| 1 | 2 |\n"
      indented = "para\n\n" + (" " * 256 + "code line here\n") * 1500 + table
      nested = "```json\n" + Array.new(400) { |i| " " * (2 * i) + %("k": {\n) }.join + "```\n" + table
      started = Time.instant
      Hwaro::Content::Processors::TableParser.has_table?(indented).should be_true
      Hwaro::Content::Processors::TableParser.has_table?(nested).should be_true
      (Time.instant - started).should be < 2.seconds # 5 s and 20 s with the cubic gate
    end
  end

  describe ".process" do
    it "keeps pipe-containing headings, lists and quotes out of table headers and body rows" do
      table = "A | B\n---|---\nx | y\n"
      ["# Title", "   ######\tTitle", ">quote", "- x", "+ x", "* x", "1. x", "42) x", "- [x] done"].each do |start|
        line = "#{start} | more | end"
        md = "#{start} | B\n---|---\nx | y"
        Hwaro::Content::Processors::TableParser.process(md).should eq(md)
        out = Hwaro::Content::Processors::TableParser.process(table + line)
        out.should end_with("</table>\n\n#{line}")
      end
    end

    it "ends a table before a fenced code block whose info string has pipes" do
      %w[``` ~~~].each do |fence|
        block = "#{fence}lang | example\nA | B\n---|---\nx | y\n#{fence}"
        out = Hwaro::Content::Processors::TableParser.process("A | B\n---|---\n#{block}")
        out.should end_with("</table>\n\n#{block}")
      end
    end

    it "ends a table before a piped HTML block or indented code" do
      ["<div>left | right | end</div>", "<search>left | right | end</search>", "<!note left | right | end>",
       "<!-- left | right | end -->", "    code | line | end"].each do |line|
        out = Hwaro::Content::Processors::TableParser.process("A|B\n-|-\n#{line}")
        out.should end_with("</table>\n\n#{line}")
      end
    end

    it "keeps the next quoted heading in the page and its table of contents" do
      md = "> A | B\n> ---|---\n> 1 | 2\n> ## Next | part | end\n"
      html, toc = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain(%(</table>\n<h2 id="next-part-end">Next | part | end</h2>))
      toc.map(&.id).should eq(["next-part-end"])
    end

    it "counts tab stops and enclosing list indentation inside a quote" do
      [">\t", "> \t", "> 10. item\n>\n>     "].each do |first|
        prefix = first.lines.last
        md = "#{first}A|B\n#{prefix}-|-\n#{prefix}x|y"
        out = Hwaro::Content::Processors::TableParser.process(md)
        out.should contain("<th>A</th>")
        out.should contain("<td>y</td>")
      end
      md = "> - item\n>\n>   A|B\n>   -|-\n>     x|y"
      Hwaro::Content::Processors::TableParser.process(md).should contain("<td>y</td>")
    end

    it "keeps ordinary cells that resemble block markers" do
      ["#123", "####### seven", "*em*", "-3", "42.5", "1234567890) digits", "1２. mixed", "```a```", "<br>", "| - list"].each do |cell|
        out = Hwaro::Content::Processors::TableParser.process("A|B\n-|-\n#{cell} | value")
        out.should contain("<td>value</td>")
      end
    end

    it "preserves surrounding CRLF and renders mixed code spans like standalone cells" do
      cells = ["Use ` one ` or ``t`wo``", "값 `  ` and `a_b`", "`한글 & <x>`", "`open", "a_b", "`1` *two*"]
      source = "Before\r\n\r\n| text |\r\n| --- |\r\n" +
               cells.join { |cell| "| #{cell} |\r\n" } + "\r\nAfter\r\n"
      html = Hwaro::Content::Processors::TableParser.process(source)
      html.should start_with("Before\r\n\r\n<table>")
      cells.each do |cell|
        html.should contain("<td>#{Hwaro::Content::Processors::InlineMarkdown.render(cell)}</td>")
      end
      html.should end_with("</table>\n\r\nAfter\r\n")
    end

    it "returns content unchanged when no table is present" do
      content = "# Hello\n\nSome paragraph text."
      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should eq(content)
    end

    it "returns empty string unchanged" do
      Hwaro::Content::Processors::TableParser.process("").should eq("")
    end

    it "converts a simple two-column table to HTML" do
      content = <<-MD
        | Header 1 | Header 2 |
        |----------|----------|
        | Cell 1   | Cell 2   |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      result.should contain("<thead>")
      result.should contain("<tbody>")
      result.should contain("<th>Header 1</th>")
      result.should contain("<th>Header 2</th>")
      result.should contain("<td>Cell 1</td>")
      result.should contain("<td>Cell 2</td>")
      result.should contain("</table>")
    end

    it "converts a three-column table with alignment" do
      content = <<-MD
        | Left | Center | Right |
        |:-----|:------:|------:|
        | L    | C      | R     |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<th>Left</th>")
      result.should contain("<th style=\"text-align: center;\">Center</th>")
      result.should contain("<th style=\"text-align: right;\">Right</th>")
      result.should contain("<td>L</td>")
      result.should contain("<td style=\"text-align: center;\">C</td>")
      result.should contain("<td style=\"text-align: right;\">R</td>")
    end

    it "handles table without leading/trailing pipes" do
      content = <<-MD
        Header 1 | Header 2
        ---------|--------
        Cell 1   | Cell 2
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      result.should contain("<th>Header 1</th>")
      result.should contain("<td>Cell 1</td>")
    end

    it "handles table with multiple body rows" do
      content = <<-MD
        | Name  | Age |
        |-------|-----|
        | Alice | 30  |
        | Bob   | 25  |
        | Carol | 35  |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td>Alice</td>")
      result.should contain("<td>30</td>")
      result.should contain("<td>Bob</td>")
      result.should contain("<td>25</td>")
      result.should contain("<td>Carol</td>")
      result.should contain("<td>35</td>")
    end

    it "handles table with no body rows (header only)" do
      content = <<-MD
        | Header 1 | Header 2 |
        |----------|----------|
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      result.should contain("<thead>")
      result.should contain("<th>Header 1</th>")
      result.should_not contain("<tbody>")
    end

    it "handles left alignment with colon prefix" do
      content = <<-MD
        | Col |
        |:----|
        | Val |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      # Left alignment is default, so no style attribute
      result.should contain("<th>Col</th>")
      result.should contain("<td>Val</td>")
      result.should_not contain("text-align")
    end

    it "handles center alignment" do
      content = <<-MD
        | Col |
        |:---:|
        | Val |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("style=\"text-align: center;\"")
    end

    it "handles right alignment" do
      content = <<-MD
        | Col |
        |----:|
        | Val |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("style=\"text-align: right;\"")
    end

    it "escapes HTML characters in cell content" do
      content = <<-MD
        | Header |
        |--------|
        | <script>alert("xss")</script> |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<script>")
      result.should contain("&lt;script&gt;")
      result.should contain("&quot;")
    end

    it "escapes ampersands in cell content" do
      content = <<-MD
        | Header |
        |--------|
        | Tom & Jerry |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("Tom &amp; Jerry")
    end

    it "preserves content before and after the table" do
      content = <<-MD
        # Title

        Some text before.

        | A | B |
        |---|---|
        | 1 | 2 |

        Some text after.
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("# Title")
      result.should contain("Some text before.")
      result.should contain("<table>")
      result.should contain("Some text after.")
    end

    it "handles rows with fewer columns than headers" do
      content = <<-MD
        | A | B | C |
        |---|---|---|
        | 1 |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      result.should contain("<td>1</td>")
      # Should fill missing cells with empty <td> tags
      result.scan(/<td/).size.should be >= 1
    end

    it "drops overflow cells when a row has more columns than headers (GFM ex. 204)" do
      content = <<-MD
        | A | B |
        |---|---|
        | 1 | 2 | 3 |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      # /<th[ >]/ avoids matching the <thead> opening tag.
      result.scan(/<th[ >]/).size.should eq(2)
      result.scan(/<td/).size.should eq(2)
      result.should_not contain("3")
    end

    it "does not form a table when the delimiter row's cell count differs from the header (GFM ex. 203)" do
      content = <<-MD
        | abc | def |
        | --- |
        | bar |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<table>")
      result.should contain("| abc | def |")
    end

    it "handles escaped pipes within cells" do
      content = <<-MD
        | Command |
        |---------|
        | echo \\| grep |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      # The escaped pipe should be treated as literal text inside the cell
      result.should contain("|")
    end

    it "preserves an escaped final pipe with or without a closing delimiter" do
      input = "A | B\\|\n- | -\nleft | right\\|\nnext | end\\||\n"
      html = Hwaro::Content::Processors::TableParser.process(input)
      html.should contain("<th>B|</th>")
      html.should contain("<td>right|</td>")
      html.should contain("<td>end|</td>")
    end

    it "handles a single-column table" do
      content = <<-MD
        | Single |
        |--------|
        | Value  |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      result.should contain("<th>Single</th>")
      result.should contain("<td>Value</td>")
    end

    it "handles mixed content with multiple tables" do
      content = <<-MD
        | A | B |
        |---|---|
        | 1 | 2 |

        Some middle text.

        | X | Y |
        |---|---|
        | 3 | 4 |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.scan(/<table>/).size.should eq(2)
      result.scan(/<\/table>/).size.should eq(2)
      result.should contain("Some middle text.")
      result.should contain("<td>1</td>")
      result.should contain("<td>3</td>")
    end

    it "does not treat non-table pipe content as a table" do
      content = "This is a | pipe character without a table"
      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<table>")
      result.should eq(content)
    end

    it "handles cells with only whitespace" do
      content = <<-MD
        | A | B |
        |---|---|
        |   |   |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<table>")
      result.should contain("<td></td>")
    end

    it "strips leading and trailing whitespace from cell content" do
      content = <<-MD
        |  Spaced  |
        |----------|
        |  Value   |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<th>Spaced</th>")
      result.should contain("<td>Value</td>")
    end

    it "renders bold text in table cells" do
      content = <<-MD
        | Header |
        |--------|
        | **bold** text |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td><strong>bold</strong> text</td>")
    end

    it "renders italic text in table cells" do
      content = <<-MD
        | Header |
        |--------|
        | *italic* text |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td><em>italic</em> text</td>")
    end

    it "renders code spans in table cells" do
      content = <<-MD
        | Header |
        |--------|
        | `code` text |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td><code>code</code> text</td>")
    end

    it "renders links in table cells" do
      content = <<-MD
        | Header |
        |--------|
        | [link](https://example.com) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<a href=\"https://example.com\">link</a>")
    end

    it "renders images in table cells" do
      content = <<-MD
        | Header |
        |--------|
        | ![alt](https://example.com/img.png) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<img src=\"https://example.com/img.png\" alt=\"alt\">")
    end

    it "renders strikethrough in table cells" do
      content = <<-MD
        | Header |
        |--------|
        | ~~deleted~~ text |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td><del>deleted</del> text</td>")
    end

    it "renders inline markdown in header cells" do
      content = <<-MD
        | **Bold Header** | *Italic Header* |
        |-----------------|-----------------|
        | cell1           | cell2           |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<th><strong>Bold Header</strong></th>")
      result.should contain("<th><em>Italic Header</em></th>")
    end

    it "blocks javascript: URLs in links" do
      content = <<-MD
        | Header |
        |--------|
        | [click](javascript:alert(1)) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<a href=\"javascript:")
      result.should_not contain("href=\"javascript:")
    end

    it "does not process markdown inside code spans" do
      content = <<-MD
        | Header |
        |--------|
        | `**not bold**` |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<code>**not bold**</code>")
      result.should_not contain("<strong>")
    end

    it "does not split a cell on a pipe inside an inline code span" do
      content = <<-MD
        | A | B | C |
        |---|---|---|
        | p | a `b|c` d | q |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      # The pipe inside the code span is literal, so the row stays 3 columns
      # and the code span renders intact (no dangling backticks).
      result.should contain("<td>p</td>")
      result.should contain("<td>a <code>b|c</code> d</td>")
      result.should contain("<td>q</td>")
      result.should_not contain("`b")
      result.should_not contain("c`")
    end

    it "does not split a cell on a pipe inside a multi-backtick code span" do
      content = <<-MD
        | A | B |
        |---|---|
        | x | ``a | b`` |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      # A run of N backticks closes on the next run of N, so the interior
      # pipe stays in one cell: the row keeps exactly two body columns
      # instead of being split into three.
      result.should contain("<td>x</td>")
      result.scan(/<td/).size.should eq(2)
      result.should contain("a | b")
    end

    it "unescapes an escaped pipe inside a code span (GFM table escape)" do
      content = <<-MD
        | A | B |
        |---|---|
        | x | `b\\|c` |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td><code>b|c</code></td>")
      result.should_not contain("b\\|c")
    end

    it "still splits on a bare pipe when a backtick span is never closed" do
      content = <<-MD
        | A | B |
        |---|---|
        | a `unclosed | b |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      # No closing backtick, so the `|` after it still delimits the columns.
      result.should contain("<td>a `unclosed</td>")
      result.should contain("<td>b</td>")
    end

    it "renders underscore bold and italic" do
      content = <<-MD
        | Header |
        |--------|
        | __bold__ and _italic_ |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<strong>bold</strong>")
      result.should contain("<em>italic</em>")
    end

    it "renders multiple inline elements in one cell" do
      content = <<-MD
        | Header |
        |--------|
        | **bold** and *italic* and `code` |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<strong>bold</strong>")
      result.should contain("<em>italic</em>")
      result.should contain("<code>code</code>")
    end

    it "blocks data: URLs in links" do
      content = <<-MD
        | Header |
        |--------|
        | [click](data:text/html,test) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<a href=\"data:")
    end

    it "blocks vbscript: URLs in links" do
      content = <<-MD
        | Header |
        |--------|
        | [click](vbscript:msgbox) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<a href=\"vbscript:")
    end

    it "blocks case-variant dangerous URLs" do
      content = <<-MD
        | Header |
        |--------|
        | [click](JavaScript:alert(1)) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<a href=")
    end

    it "blocks percent-encoded javascript URLs" do
      content = <<-MD
        | Header |
        |--------|
        | [click](javascript%3Aalert(1)) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<a href=")
    end

    it "blocks javascript: URLs in image src" do
      content = <<-MD
        | Header |
        |--------|
        | ![img](javascript:alert(1)) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<img")
    end

    it "does not italicize underscores inside words" do
      content = <<-MD
        | Header |
        |--------|
        | some_var_name |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<td>some_var_name</td>")
      result.should_not contain("<em>")
    end

    it "allows mailto: links" do
      content = <<-MD
        | Header |
        |--------|
        | [email](mailto:test@example.com) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<a href=\"mailto:test@example.com\">email</a>")
    end

    it "allows fragment anchor links" do
      content = <<-MD
        | Header |
        |--------|
        | [section](#heading) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<a href=\"#heading\">section</a>")
    end

    it "allows relative path links" do
      content = <<-MD
        | Header |
        |--------|
        | [page](./page.html) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<a href=\"./page.html\">page</a>")
    end

    it "renders bold inside link text" do
      content = <<-MD
        | Header |
        |--------|
        | [**bold link**](https://example.com) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<a href=\"https://example.com\"><strong>bold link</strong></a>")
    end

    it "renders image with empty alt text" do
      content = <<-MD
        | Header |
        |--------|
        | ![](https://example.com/img.png) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<img src=\"https://example.com/img.png\" alt=\"\">")
    end

    it "renders multiple code spans in one cell" do
      content = <<-MD
        | Header |
        |--------|
        | `foo` and `bar` |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain("<code>foo</code> and <code>bar</code>")
    end

    it "allows image data: URLs in images" do
      content = <<-MD
        | Header |
        |--------|
        | ![photo](data:image/png;base64,abc) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should contain(%(<img src="data:image/png;base64,abc"))
    end

    it "blocks non-image data: URLs in images" do
      content = <<-MD
        | Header |
        |--------|
        | ![x](data:text/html,abc) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<img")
    end

    it "blocks javascript: URLs in table links" do
      content = <<-MD
        | Header |
        |--------|
        | [click](javascript:alert(1)) |
        MD

      result = Hwaro::Content::Processors::TableParser.process(content)
      result.should_not contain("<a href=\"javascript:")
    end
  end

  describe Hwaro::Content::Processors::TableParser::Table do
    describe "#to_html" do
      it "generates correct HTML structure" do
        table = Hwaro::Content::Processors::TableParser::Table.new(
          headers: ["Name", "Age"],
          alignments: [
            Hwaro::Content::Processors::TableParser::Alignment::Left,
            Hwaro::Content::Processors::TableParser::Alignment::Right,
          ],
          rows: [["Alice", "30"], ["Bob", "25"]]
        )

        html = table.to_html
        html.should start_with("<table>")
        html.should end_with("</table>")
        html.should contain("<thead>")
        html.should contain("</thead>")
        html.should contain("<tbody>")
        html.should contain("</tbody>")
        html.should contain("<th>Name</th>")
        html.should contain("<th style=\"text-align: right;\">Age</th>")
        html.should contain("<td>Alice</td>")
        html.should contain("<td style=\"text-align: right;\">30</td>")
        html.should contain("<td>Bob</td>")
        html.should contain("<td style=\"text-align: right;\">25</td>")
      end

      it "generates HTML without tbody when no rows" do
        table = Hwaro::Content::Processors::TableParser::Table.new(
          headers: ["Header"],
          alignments: [Hwaro::Content::Processors::TableParser::Alignment::Left],
          rows: [] of Array(String)
        )

        html = table.to_html
        html.should contain("<thead>")
        html.should_not contain("<tbody>")
      end

      it "fills missing cells with empty td tags" do
        table = Hwaro::Content::Processors::TableParser::Table.new(
          headers: ["A", "B", "C"],
          alignments: [
            Hwaro::Content::Processors::TableParser::Alignment::Left,
            Hwaro::Content::Processors::TableParser::Alignment::Left,
            Hwaro::Content::Processors::TableParser::Alignment::Left,
          ],
          rows: [["only one"]]
        )

        html = table.to_html
        # Should have 3 td elements: 1 with content + 2 empty
        html.scan(/<td/).size.should eq(3)
      end

      it "applies center alignment to all cells in a column" do
        table = Hwaro::Content::Processors::TableParser::Table.new(
          headers: ["Center"],
          alignments: [Hwaro::Content::Processors::TableParser::Alignment::Center],
          rows: [["value"]]
        )

        html = table.to_html
        html.should contain("<th style=\"text-align: center;\">Center</th>")
        html.should contain("<td style=\"text-align: center;\">value</td>")
      end

      it "escapes HTML entities in headers and cells" do
        table = Hwaro::Content::Processors::TableParser::Table.new(
          headers: ["<b>Bold</b>"],
          alignments: [Hwaro::Content::Processors::TableParser::Alignment::Left],
          rows: [["Tom & Jerry"]]
        )

        html = table.to_html
        html.should contain("&lt;b&gt;Bold&lt;/b&gt;")
        html.should contain("Tom &amp; Jerry")
      end

      it "handles mixed alignments across columns" do
        table = Hwaro::Content::Processors::TableParser::Table.new(
          headers: ["Left", "Center", "Right"],
          alignments: [
            Hwaro::Content::Processors::TableParser::Alignment::Left,
            Hwaro::Content::Processors::TableParser::Alignment::Center,
            Hwaro::Content::Processors::TableParser::Alignment::Right,
          ],
          rows: [["L", "C", "R"]]
        )

        html = table.to_html
        html.should contain("<th>Left</th>")
        html.should contain("<th style=\"text-align: center;\">Center</th>")
        html.should contain("<th style=\"text-align: right;\">Right</th>")
        html.should contain("<td>L</td>")
        html.should contain("<td style=\"text-align: center;\">C</td>")
        html.should contain("<td style=\"text-align: right;\">R</td>")
      end
    end
  end

  describe Hwaro::Content::Processors::TableParser::Alignment do
    it "has Left variant" do
      Hwaro::Content::Processors::TableParser::Alignment::Left.should_not be_nil
    end

    it "has Center variant" do
      Hwaro::Content::Processors::TableParser::Alignment::Center.should_not be_nil
    end

    it "has Right variant" do
      Hwaro::Content::Processors::TableParser::Alignment::Right.should_not be_nil
    end
  end

  describe "fence tracking" do
    it "does not convert a table example nested inside a ```` fence" do
      md = "````markdown\n```\n| a | b |\n|---|---|\n```\n| c | d |\n|---|---|\n````"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should_not contain("<table")
    end

    it "converts a table after an indented code block containing ```" do
      md = "text\n\n    ```\n    indented code\n\n| a | b |\n|---|---|\n| 1 | 2 |"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should contain("<table>")
      out.should contain("    ```")
    end

    it "does not treat a ```lang line as closing an open fence" do
      md = "```text\n```ruby\n| a | b |\n|---|---|\n```"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should_not contain("<table")
    end

    it "does not convert a table example inside a blockquoted fence" do
      md = "> ```\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n> ```"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should_not contain("<table")
    end

    # Regression: the parser only ever saw unprefixed lines, so a GFM table
    # inside a blockquote — which is how every admonition body is written —
    # stayed a paragraph of literal pipes (and smart punctuation then turned
    # its `|---|---|` row into em dashes).
    it "converts a table inside a single-level blockquote and keeps it quoted" do
      md = "> intro\n> | a | b |\n> |---|---|\n> | 1 | 2 |"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should contain("> <table>")
      out.should contain("> <td>1</td>")
      out.each_line(chomp: true, &.should(start_with(">")))
    end

    it "bounds lookahead for consecutive tables in one long quote" do
      # The parser used to strip and copy the rest of the quote for each header.
      table = "> | a | b |\n> | - | - |\n> | one | two |\n>\n"
      input = table * 300 + "> tail"
      before = GC.stats.total_bytes
      html = Hwaro::Content::Processors::TableParser.process(input)
      (GC.stats.total_bytes - before).should be < 8 * 1024 * 1024
      html.scan("> <table>").size.should eq(300)
      html.should end_with("> </table>\n>\n>\n> tail")
    end

    it "resumes after quoted headers with mismatched column counts" do
      invalid = "> | one |\n> | - | - |\n>\n" * 100
      html = Hwaro::Content::Processors::TableParser.process(invalid + "> | valid |\n> | - |\n> | cell |")
      html.should start_with(invalid)
      html.should contain("> <th>valid</th>")
      html.should contain("> <td>cell</td>")
    end

    it "stops at the first unquoted row even when it contains pipes" do
      input = "  >| a | b |\n> | - | - |\n > | x | y |\n| outside | quote |\n"
      html = Hwaro::Content::Processors::TableParser.process(input)
      html.should contain("  ><td>x</td>\n  ><td>y</td>")
      html.should end_with("  ></table>\n  >\n| outside | quote |\n")
    end

    it "ends the quoted table's HTML block so a following quoted paragraph is still markdown" do
      md = "> | a | b |\n> |---|---|\n> | 1 | 2 |\n> after **bold**"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should contain("> </table>\n>\n> after **bold**")
    end

    it "ends a table's HTML block so a block right after it is still markdown" do
      md = "| a | b |\n|---|---|\n| 1 | 2 |\n## Next\n\n| a |\n|---|\n| 1 |\n> quote\n"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain(%(</table>\n<h2 id="next">Next</h2>))
      html.should contain("</table>\n<blockquote>\n<p>quote</p>\n</blockquote>")
    end

    it "leaves a nested `> >` quote's pipes to the paragraph path" do
      md = "> > | a | b |\n> > |---|---|\n> > | 1 | 2 |"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should_not contain("<table")
    end

    it "does not convert a 4-space-indented table example after a blank line" do
      # CommonMark renders this as an indented code block, not a table.
      md = "Example:\n\n    | a | b |\n    |---|---|\n    | 1 | 2 |"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should_not contain("<table")
    end

    it "still converts a 4-space-indented table inside a list item" do
      md = "- item\n\n    | a | b |\n    |---|---|\n    | 1 | 2 |"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should contain("<table>")
    end

    it "indents the emitted table like its rows, so a list item keeps it" do
      md = "1. Step one:\n\n   | a | b |\n   |---|---|\n   | 1 | 2 |\n\n   More text.\n\n2. Step two"
      out = Hwaro::Content::Processors::TableParser.process(md)
      out.should contain("\n   <table>\n   <thead>")
      out.should contain("\n   </table>\n")
      out.lines.select(&.includes?("<")).all?(&.starts_with?("   ")).should be_true
    end

    it "keeps the table and the following paragraph inside the list item" do
      [
        "1. Step one:\n\n   | a | b |\n   |---|---|\n   | 1 | 2 |\n\n   More text.\n\n2. Step two",
        "- item\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n\n  More text.\n\n- item two",
      ].each do |md|
        html, _ = Hwaro::Processor::Markdown.render(md)
        (html.scan(/<ol|<ul/).size).should eq(1)
        html.index!("</table>").should be < html.index!("More text.")
        html.index!("More text.").should be < html.index!("</li>")
      end
    end

    it "leaves an unindented table byte-for-byte as before" do
      out = Hwaro::Content::Processors::TableParser.process("| a | b |\n|---|---|\n| 1 | 2 |")
      out.starts_with?("<table>").should be_true
    end
  end
end
describe "GFM delimiter-row lengths" do
  # The delimiter cell was matched with `:?-{3,}:?`, but GFM's cell is
  # `:?-+:?`. Any ALIGNED row shorter than three hyphens (`|:--|--:|`,
  # `|:-:|`, `| - |`) failed the check and the whole table was left as a
  # paragraph of literal pipes — the unaligned `|---|---|` form happened to
  # clear the bar, so the bug only appeared once an author added alignment.
  {
    {"two hyphens with left colon", "| a | b |\n|:--|---|\n| 1 | 2 |"},
    {"two hyphens with right colon", "| a | b |\n|---|--:|\n| 1 | 2 |"},
    {"single hyphen with both colons", "| a | b |\n|:-:|---|\n| 1 | 2 |"},
    {"short aligned on both columns", "| a | b |\n|:--|--:|\n| 1 | 2 |"},
    {"spaced short delimiters", "| a | b |\n| :-- | --- |\n| 1 | 2 |"},
    {"single hyphen cells", "| a | b |\n| - | - |\n| 1 | 2 |"},
    {"no outer pipes, short", "a | b\n:--|--:\n1 | 2"},
  }.each do |(label, md)|
    it "renders a table for #{label}" do
      result = Hwaro::Content::Processors::TableParser.process(md)
      result.should contain("<table>")
      result.should contain(">1</td>")
      result.should_not contain("|:--")
    end
  end

  it "keeps the alignment carried by a short delimiter cell" do
    result = Hwaro::Content::Processors::TableParser.process("| a | b |\n|:-:|--:|\n| 1 | 2 |")
    result.should contain("text-align: center;")
    result.should contain("text-align: right;")
  end

  it "still rejects a row that is not a delimiter row" do
    result = Hwaro::Content::Processors::TableParser.process("| a | b |\n| x | y |\n| 1 | 2 |")
    result.should_not contain("<table>")
  end

  it "does not treat a bare list item as a delimiter row" do
    result = Hwaro::Content::Processors::TableParser.process("intro | text\n- item\n- other")
    result.should_not contain("<table>")
  end
end

# A cell rendered every `<` as `&lt;`, so `a<br>b` showed the tag as text even
# with `safe = false`, where the same tag in a paragraph is markup. Cells now
# take inline HTML tags as a paragraph does; safe mode still escapes them.
describe "raw inline HTML in table cells" do
  cell = ->(text : String, safe : Bool) do
    html, _ = Hwaro::Processor::Markdown.render("| A |\n|---|\n| #{text} |", safe: safe)
    html[/<td>(.*)<\/td>/, 1]
  end

  it "passes <br> in each spelling through with safe off" do
    cell.call("- a<br>- b", false).should eq("- a<br>- b")
    cell.call("x<br/>y", false).should eq("x<br/>y")
    cell.call("x<br />y", false).should eq("x<br />y")
  end

  it "passes other inline tags and their attributes through as written" do
    cell.call("<span>span</span> <em>em</em>", false).should eq("<span>span</span> <em>em</em>")
    cell.call(%(<span class="a_b" title='x > "y" & *z*'>**t**</span>), false)
      .should eq(%(<span class="a_b" title='x > "y" & *z*'><strong>t</strong></span>))
    cell.call("[<b>x</b>](/u/)", false).should eq(%(<a href="/u/"><b>x</b></a>))
  end

  it "renders a cell as the same text renders in a paragraph" do
    ["a<br>b", "<kbd>k</kbd> *e*", "1 < 2 and 3 > 2", "<3", "a <b", "\\<br>", "\\\\<br>", "`<br>` <br>"].each do |text|
      paragraph, _ = Hwaro::Processor::Markdown.render(text)
      "<p>#{cell.call(text, false)}</p>\n".should eq(paragraph), text
    end
  end

  it "keeps a code span literal" do
    cell.call("`<br>`", false).should eq("<code>&lt;br&gt;</code>")
    cell.call("``<span title=\"x\">``", false).should eq("<code>&lt;span title=&quot;x&quot;&gt;</code>")
  end

  it "keeps escaping tags with safe on" do
    ["a<br>b", "x<br />y", "<span>s</span>", %(<img src=x onerror="alert(1)">), "<script>alert(1)</script>"].each do |text|
      cell.call(text, true).should eq(HTML.escape(text)), text
    end
  end

  it "keeps link destinations, URL sanitising and autolinks as they were" do
    cell.call("[a](<b>)", false).should eq(%(<a href="b">a</a>))
    cell.call("[a](<my file> \"<i>t</i>\")", false).should eq(%(<a href="my%20file" title="&lt;i&gt;t&lt;/i&gt;">a</a>))
    cell.call("![<b>](/i.png)", false).should eq(%(<img src="/i.png" alt="&lt;b&gt;">))
    cell.call("[x](javascript:alert(1))", false).should eq("[x](javascript:alert(1))")
    cell.call("<https://example.com/a_b_c>", false).should eq(%(<a href="https://example.com/a_b_c">https://example.com/a_b_c</a>))
    cell.call("<javascript:alert(1)>", false).should eq("&lt;javascript:alert(1)&gt;")
  end

  it "keeps a shortcode placeholder and math in a cell untouched" do
    placeholder = "<!--HWARO-SHORTCODE-PLACEHOLDER-0-->"
    cell.call("#{placeholder}<br>`#{placeholder}`", false).should eq("#{placeholder}<br><code>#{HTML.escape(placeholder)}</code>")
    config = Hwaro::Models::MarkdownConfig.new
    config.math = true
    html, _ = Hwaro::Processor::Markdown.render("| A |\n|---|\n| $a<b>c$ <br> |", markdown_config: config)
    html.should contain(%(<td><span class="math math-inline">\\(a&lt;b&gt;c\\)</span> <br></td>))
  end

  it "leaves what is not a tag escaped" do
    cell.call("<!-- c --> <?x?> <a b=>", false).should eq("&lt;!-- c --&gt; &lt;?x?&gt; &lt;a b=&gt;")
  end

  it "ends an indented table before what follows it" do
    html, _ = Hwaro::Processor::Markdown.render("- x\n  | a |\n  | - |\n  | b |\n  ```\n  <b>x</b>\n  ```\n- y\n")
    html.should contain("<pre><code>&lt;b&gt;x&lt;/b&gt;\n</code></pre>")
    html, _ = Hwaro::Processor::Markdown.render(" | a |\n | - |\n | b |\n**t**\n")
    html.should contain("<p><strong>t</strong></p>")
    # The next item ends it: the list stays tight.
    {
      "- x\n  | a |\n  | - |\n  | b |\n- y\n",
      "- x\n  | a |\n  | - |\n  | b |\n  <!-- c -->\n- y\n",
      "- x\n  - z\n\t| a |\n\t| - |\n\t| b |\n  - y\n",
    }.each do |text|
      html, _ = Hwaro::Processor::Markdown.render(text)
      html.should contain("<li>y</li>")
    end
    html, _ = Hwaro::Processor::Markdown.render("<div>\n  | a |\n  | - |\n  | b |\n  <b>x</b> *t*\n</div>\n")
    html.should contain("  <b>x</b> *t*\n</div>")
  end
end
