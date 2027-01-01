require "../../../spec_helper"

private def feed(lines : Array(String)) : Array(Bool)
  tracker = Hwaro::Content::Processors::FenceTracker.new
  lines.map { |line| tracker.fence_line?(line) }
end

describe Hwaro::Content::Processors::FenceTracker do
  it "distinguishes paragraph continuations from code after blank lines" do
    feed(["한글 문단\n", "    continuation\n", "\r\n", "    code\n", "text\n", "    more\n"]).should eq [
      false, false, false, true, false, false,
    ]
  end

  describe "top-level fences" do
    it "keeps a fence open when a delimiter has a Unicode space on either side" do
      feed(["~~~", "\u3000~~~", "inside", "~~~\u00a0", "still inside", "~~~\t\n", "outside"]).should eq [
        true, true, true, true, true, true, false,
      ]
    end

    it "tracks opener, content, and closer" do
      feed(["```", "code", "```", "after"]).should eq [true, true, true, false]
    end

    it "requires a closer at least as long as the opener" do
      feed(["````", "```", "inner", "````", "after"]).should eq [true, true, true, true, false]
    end

    it "treats a backtick in a backtick fence's info string as inline code" do
      feed(["``` `not a fence`", "text"]).should eq [false, false]
    end

    it "treats a 4-space-indented delimiter as indented code, not a fence" do
      # Verbatim as indented-code content — but no fence opens, so the
      # following flush-left line is ordinary markdown again.
      feed(["    ```", "text"]).should eq [true, false]
    end

    it "keeps a blockquoted delimiter literal inside an open top-level fence" do
      feed(["```", "> ```", "still code", "```"]).should eq [true, true, true, true]
    end
  end

  describe "raw HTML code blocks" do
    it "only treats Markdown indentation and separators as syntax" do
      feed(["<pre\u00a0id=x>", "text", "\u3000~~~", "more"]).should eq [false, false, false, false]
      feed(["<pre>", "</pre >", "still raw", "</pre>", "text"]).should eq [true, true, true, true, false]
      tracker = Hwaro::Content::Processors::FenceTracker.new
      lines = ["<span>", "\u3000", "raw", " \t\n", "\u00a0<span>", "text"]
      lines.map { |line| tracker.fence_line?(line); tracker.html_block_line? }.should eq [true, true, true, false, false, false]
    end

    it "tracks content until a raw-code element closes" do
      feed(["<pre>", "$x$", "</pre>", "~~outside~~"]).should eq [true, true, true, false]
    end

    it "ends the block at any raw-code closing tag, as CommonMark type-1 blocks do" do
      feed(["<pre>", "$x$", "</script>", "~~outside~~"]).should eq [true, true, true, false]
      feed(["<textarea>", "text", "</style>", "~~outside~~"]).should eq [true, true, true, false]
    end

    it "does not open on custom elements whose name starts with a raw-code tag" do
      %w[<style-guide> <pre-view> <script-x> <textarea-foo> <prefix>].each do |tag|
        feed([tag, "~~x~~", "</#{tag[1..]}"]).should eq [false, false, false]
      end
    end

    it "opens on a raw-code tag followed by attributes or the line end" do
      feed(["<pre class=\"x\">", "~~x~~", "</pre>"]).should eq [true, true, true]
      feed(["<script", "~~x~~", "</script>"]).should eq [true, true, true]
    end

    it "tracks raw-code blocks inside blockquotes" do
      feed(["> <pre>", "> $x$", "> </pre>", "> ~~outside raw block~~"])
        .should eq [true, true, true, false]
    end

    it "tracks raw code relative to list and quote boundaries" do
      feed(["- <pre>", "  ~~code~~", "", "  </pre>", "  ~~text~~"]).should eq [true, true, true, true, false]
      feed(["1. <script>", "   content", "2. ~~visible~~"]).should eq [true, true, false]
      feed(["- item", "", "    <style>", "  body", "outside"]).should eq [false, false, true, true, false]
      feed(["> - <textarea>", ">   value", "> outside"]).should eq [true, true, false]
      feed(["<pre>", "> text", "</pre>", "outside"]).should eq [true, true, true, false]
    end
  end

  describe "blockquoted fences" do
    it "opens and closes a fence behind a single marker" do
      feed(["> ```", "> code", "> ```", "> after"]).should eq [true, true, true, false]
    end

    it "opens and closes a fence behind nested markers" do
      feed(["> > ```", "> > code", "> > ```", "> > after"]).should eq [true, true, true, false]
    end

    it "keeps a deeper-quoted delimiter literal inside a quoted fence" do
      feed(["> ```", "> > ```", "> ```", "> after"]).should eq [true, true, true, false]
    end

    it "treats marker-only blank lines as fence content" do
      feed(["> ```", ">", "> code", "> ```"]).should eq [true, true, true, true]
    end

    it "force-closes when the marker disappears" do
      # CommonMark: fenced code gets no lazy continuation, so the quote —
      # and the fence — end at the unmarked line.
      feed(["> ```", "outside", "~~x~~"]).should eq [true, false, false]
    end

    it "re-evaluates the force-closing line as a new opener" do
      feed(["> ```", "```", "code", "```"]).should eq [true, true, true, true]
    end

    it "allows up to 3 leading spaces before a marker" do
      feed(["   > ```", "   > code", "   > ```"]).should eq [true, true, true]
    end

    it "does not open a fence on indented code inside a blockquote" do
      feed(["> mono:", ">     ```", "> text"]).should eq [false, false, false]
    end
  end

  describe "indented code runs" do
    it "opens after a blank line and survives interior blanks" do
      feed(["para", "", "    code", "", "\tmore", "back"])
        .should eq [false, false, true, true, true, false]
    end

    it "opens at the start of the document" do
      feed(["    code", "text"]).should eq [true, false]
    end

    it "does not open without a preceding blank line" do
      # Indented code cannot interrupt a paragraph (lazy continuation).
      feed(["para", "    still para"]).should eq [false, false]
    end

    it "opens directly after an ATX heading" do
      # CommonMark only forbids indented code from interrupting a
      # *paragraph*; a heading is a leaf block, so Markd opens `<pre><code>`
      # here with no blank line in between. Reporting the line as ordinary
      # text let the walkers transform content Markd renders verbatim.
      feed(["## Example", "    code", "", "back"])
        .should eq [false, true, true, false]
    end

    # Controls (they hold against the pre-fix tracker too): the new
    # heading-arms-indented-code rule must not widen beyond the one line it is
    # about, or ordinary indented prose starts being treated as code.
    it "only arms the line immediately after the heading" do
      feed(["## Example", "text", "    still para"]).should eq [false, false, false]
    end

    it "does not treat a bare `#hashtag` as a heading" do
      feed(["#hashtag", "    still para"]).should eq [false, false]
    end

    it "does not open inside an open list" do
      feed(["- item", "", "    continuation"]).should eq [false, false, false]
    end

    it "opens again once a flush-left block has closed the list" do
      feed(["- item", "", "para", "", "    code"])
        .should eq [false, false, false, false, true]
    end

    it "keeps the list open across indented continuations" do
      feed(["- item", "", "  wrapped", "", "    still list"])
        .should eq [false, false, false, false, false]
    end
  end

  describe "list-indented code" do
    it "tracks code indented four columns beyond a list item's content indent" do
      feed(["- item", "", "      - [ ] code", "      ~~still code~~", "", "- next"])
        .should eq [false, false, true, true, true, false]
    end

    it "tracks nested items indented four or more columns" do
      feed([
        "- a", "", "    - b", "", "        - c", "", "        - d",
        "", "      paragraph of b", "", "          code in b",
      ]).should eq [false, false, false, false, false, false, false, false, false, false, true]
    end

    it "expands tabs to four-column stops for nested items" do
      feed(["- a", "", "\t- b", "", "\t  text of b", "", "\t      code in b"])
        .should eq [false, false, false, false, false, false, true]
    end

    it "keeps deep two-space nesting out of indented code" do
      feed(["- a", "  - b", "    - c", "      - d", "", "        text of d"])
        .should eq [false, false, false, false, false, false]
    end

    it "ends an indented code run where the item's content resumes" do
      feed(["- a", "", "      code", "    text"]).should eq [false, false, true, false]
    end

    it "closes a list when a blockquote starts left of its content" do
      feed(["- item one", "- item two", "", "> A note", "", "    code"])
        .should eq [false, false, false, false, false, true]
      feed(["- item", "> quote", "", "    code"]).should eq [false, false, false, true]
    end

    it "closes a quoted list when a nested blockquote starts left of its content" do
      feed(["> - item", ">", "> > nested quote", ">", ">     code"])
        .should eq [false, false, false, false, true]
    end

    it "opens indented code right after quoted code ends" do
      feed([">     quoted code", "    unquoted code"]).should eq [true, true]
      feed(["    code", "> >       more code"]).should eq [true, true]
    end

    it "closes an empty list item at the blank line after it" do
      feed(["-", "", "    code"]).should eq [false, false, true]
    end

    it "closes a list item at a heading left of its content" do
      feed(["- a", "# h", "    code"]).should eq [false, false, true]
    end

    it "measures a tab after a quote marker the way Markd consumes it" do
      feed(["> >\t# h"]).should eq [false]
      feed([" - a", "", "   >   \tx"]).should eq [false, false, false]
    end

    it "never opens indented code inside a generic HTML block" do
      feed(["<div>", "> >     y", "</div>"]).should eq [false, false, false]
    end

    it "closes an HTML comment block when its list item ends" do
      feed(["- item one", "  <!-- draft note, never closed", "", "Text after list.", "", "    code"])
        .should eq [false, false, false, false, false, true]
    end

    it "does not open an HTML block on a paragraph continuation indented four columns" do
      feed(["Paragraph text", "    <!-- not a comment block", "", "Later.", "", "    code"])
        .should eq [false, false, false, false, false, true]
    end

    it "closes the empty HTML comments <!--> and <!---> on their own line" do
      feed(["<!-->", "", "Text.", "", "    code"]).should eq [false, false, false, false, true]
      feed(["<!--->", "", "Text.", "", "    code"]).should eq [false, false, false, false, true]
    end

    it "tracks processing-instruction, declaration and CDATA blocks as raw HTML up to their marker" do
      html_lines = ->(lines : Array(String)) do
        tracker = Hwaro::Content::Processors::FenceTracker.new
        lines.map { |line| tracker.fence_line?(line); tracker.html_block_line? }
      end
      html_lines.call(["<?php a ?>", "text", "<?xml", "", "b", "?>", "text"]).should eq [true, false, true, true, true, true, false]
      html_lines.call(["<![CDATA[ a ]]>", "text", "<![CDATA[", "", "b", "]]>", "text"]).should eq [true, false, true, true, true, true, false]
      html_lines.call(["<!DOCTYPE html>", "text", "<!ELEMENT", "b>", "text"]).should eq [true, false, true, true, false]
    end

    it "reads a shortcode placeholder followed by text as paragraph text, alone as a block" do
      html_lines = ->(lines : Array(String)) do
        tracker = Hwaro::Content::Processors::FenceTracker.new
        lines.map { |line| tracker.fence_line?(line); tracker.html_block_line? }
      end
      ph = "<!--HWARO-SHORTCODE-PLACEHOLDER-0-->"
      html_lines.call(["#{ph} see [[about]]", "", "#{ph}", "", "- #{ph} <del>x</del>"]).should eq [false, false, true, false, false]
    end

    it "does not open a lone-tag HTML block inside a paragraph" do
      feed(["para", "<span>", "> >     y"]).should eq [false, false, true]
    end

    it "tracks paragraph interruptions across omitted quote and list markers" do
      {"> Read", "- Read", "- > Read"}.each do |start|
        tracker = Hwaro::Content::Processors::FenceTracker.new
        lines = [start, "<span>", "more", "</span>", "<source>", "<search>", "raw", "", "<span>"]
        lines.map { |line| tracker.fence_line?(line); tracker.html_block_line? }.should eq [
          false, false, false, false, false, true, true, false, true,
        ]
      end
    end

    it "starts raw HTML at the beginning of a new item and stops at its sibling" do
      tracker = Hwaro::Content::Processors::FenceTracker.new
      lines = ["- first", "- <span>", "  *raw*", "- next", "- <div>text", "  *raw*", "- last"]
      lines.map { |line| tracker.fence_line?(line); tracker.html_block_line? }.should eq [
        false, true, true, false, true, true, false,
      ]
    end

    it "opens a lone tag after a heading or rule, including in a list" do
      ["Title\n===\n", "---\n", "- # Title\n  ", "- Title\n  --\n  "].each do |prefix|
        tracker = Hwaro::Content::Processors::FenceTracker.new
        "#{prefix}<span>\n".each_line(chomp: false) { |line| tracker.fence_line?(line) }
        tracker.html_block_line?.should be_true, prefix.inspect
      end
      ["---x", "Title\n    ---", "===", "> Title\n==="].each do |prefix|
        tracker = Hwaro::Content::Processors::FenceTracker.new
        "#{prefix}\n<span>\n".each_line(chomp: false) { |line| tracker.fence_line?(line) }
        tracker.html_block_line?.should be_false, prefix.inspect
      end
    end

    it "leaves generic HTML blocks to the walkers that see inside raw HTML" do
      tracker = Hwaro::Content::Processors::FenceTracker.new(raw_html_code: false)
      ["<!-- open", "", "    code"].map { |line| tracker.fence_line?(line) }.should eq [false, false, true]
    end

    it "drops a quote's stale empty item once an unquoted line closes the quote" do
      feed([">1.", "   text", "", "  >         code", "      code", "  >       code ~~x~~"])
        .should eq [false, false, false, true, true, true]
    end

    it "does not open indented code on a lazy quote continuation" do
      feed(["> para", "lazy", ">     more para"]).should eq [false, false, false]
    end

    it "keeps list items behind a blockquote inside an outer item" do
      feed(["- a", "", "  > quote", "", "  b", "", "     not code"])
        .should eq [false, false, false, false, false, false, false]
    end
  end

  it "does not raise when a blockquote marker closes an empty item before its blank line" do
    feed(["* ", "> > "]).should eq [false, false]
    feed(["  - ", ">", "    - text"]).size.should eq 3
  end

  describe "fences inside list items" do
    it "sees a fence indented four columns under an ordered item" do
      feed(["1. a", "    ```", "    {{ x }}", "    ```", "after"])
        .should eq [false, true, true, true, false]
    end

    it "sees a fence indented four columns under a bullet item" do
      feed(["- Bullet", "    ```", "    B", "    ```", "", "- Bullet 2"])
        .should eq [false, true, true, true, false, false]
    end

    it "sees a fence two columns beyond a nested item's content" do
      feed(["- a", "  - b", "      ```", "      x", "      ```", "tail"])
        .should eq [false, false, true, true, true, false]
    end

    it "sees a tab-indented fence under an item" do
      feed(["- a", "\t```", "\tcode", "\t```", "x"]).should eq [false, true, true, true, false]
    end

    it "measures the closer against the item too" do
      # Four columns beyond the item's content is content, not a closer.
      feed(["1. a", "   ```", "   x", "       ```", "   y", "   ```", "z"])
        .should eq [false, true, true, true, true, true, false]
      feed(["1. a", "    ```", "    x", "    ```", "z"]).should eq [false, true, true, true, false]
    end

    it "keeps a delimiter four columns beyond the item as indented code" do
      feed(["- a", "", "      ```", "text"]).should eq [false, false, true, false]
    end

    it "keeps a fence inside a quoted item" do
      feed(["> - a", ">     ```", ">     x", ">     ```", "after"])
        .should eq [false, true, true, true, false]
    end

    it "sees a fence opened on the item's marker line" do
      feed(["- ```", "  x", "  ```", "after"]).should eq [true, true, true, false]
      feed(["1. ~~~sh", "   x", "   ~~~", "after"]).should eq [true, true, true, false]
      feed(["- - ```", "    x", "    ```", "after"]).should eq [true, true, true, false]
      feed(["> - ```", ">   x", ">   ```", "after"]).should eq [true, true, true, false]
    end

    it "follows a quote that opens on a marker line or sits deep in an item" do
      feed(["- > ```", "  > x", "  > ```", "  > y"]).should eq [true, true, true, false]
      feed(["1. a", "", "10. > - ```", "    >   x", "", "y"]).should eq [false, false, true, true, false, false]
      feed(["-   a", "", "    > ```", "    > x", "    > ```", "    > y"]).should eq [false, false, true, true, true, false]
      feed([">- > ```", ">   > x", ">   > ```"]).should eq [true, true, true]
      # Left of the item, `>` opens another quote.
      feed(["3) > ```", "  > x"]).should eq [true, false]
      feed(["- > a", "- >     x", "", "- > b", ">     y"]).should eq [false, true, true, false, true]
      # These markers start no item.
      feed(["<!--", "-     x", "- > ```", "x"]).should eq [false, false, false, false]
      feed(["a", "10. > ```", "    > x"]).should eq [false, false, false]
      # The same with tabs, whose width counts.
      feed(["- > ```", "\t> x", "\t> ```", "y"]).should eq [true, true, true, false]
    end

    it "keeps the text of an item that follows no paragraph" do
      {"{{ fig() }}", "<!-- c -->", "***", "Steps\n-----", "| a | b |\n|---|---|\n| 1 | 2 |"}.each do |before|
        feed(before.lines + ["2. b", "", "    x", "    - c", "", "        y"]).none?.should be_true, before
      end
    end

    it "knows code on a marker line and right after a fence" do
      feed(["-     x", "", "      y", "  z"]).should eq [true, true, true, false]
      feed(["```", "x", "```", "    y", "z"]).should eq [true, true, true, true, false]
      # In raw HTML neither is, also for a walker that reads on in it.
      tracker = Hwaro::Content::Processors::FenceTracker.new(raw_html_code: false)
      ["<div>", "-     x", "- > ```", "```", "x", "```", "    y"].map { |line| tracker.fence_line?(line) }
        .should eq [false, false, false, true, true, true, false]
    end

    it "opens no fence after a marker followed by indented code" do
      feed(["-     ```", "text"]).should eq [true, false]
    end

    it "ends an item's fence at a line left of the item's content" do
      # Fenced code has no lazy continuation: the line closes the item, and
      # the fence with it, and is read again as ordinary markdown.
      feed(["- a", "", "  ```", "  x", "y", "z"]).should eq [false, false, true, true, false, false]
      feed(["-  ```", "   aaa", "  aaa", "  ```", "tail"]).should eq [true, true, false, true, true]
      feed(["> - ```", ">   x", "> y", "after"]).should eq [true, true, false, false]
      # Blank lines stay fence content.
      feed(["- ```", "", "  x", "  ```", "y"]).should eq [true, true, true, true, false]
    end

    it "opens no fence in an item that cannot interrupt a paragraph" do
      feed(["text", "2. ```", "x"]).should eq [false, false, false]
    end
  end

  describe "footnote bodies" do
    it "reads a footnote's indented continuation as text with footnote_bodies: true" do
      lines = ["[^1]: note\n", "\n", "    Second paragraph\n", "\tthird\n", "after\n", "\n", "    code\n"]
      tracker = Hwaro::Content::Processors::FenceTracker.new(footnote_bodies: true)
      lines.map { |line| tracker.fence_line?(line) }.should eq [false, false, false, false, false, false, true]
      # Block-level walkers keep the old reading: an indented-code run.
      feed(lines).should eq [false, false, true, true, false, false, true]
    end

    it "only starts a footnote body on a definition line outside code" do
      tracker = Hwaro::Content::Processors::FenceTracker.new(footnote_bodies: true)
      ["```\n", "[^1]: in fence\n", "```\n", "\n", "    code\n"].map { |line| tracker.fence_line?(line) }.should eq [true, true, true, false, true]
      tracker = Hwaro::Content::Processors::FenceTracker.new(footnote_bodies: true)
      ["> [^1]: quoted\n", "\n", "    code\n"].map { |line| tracker.fence_line?(line) }.should eq [false, false, true]
    end
  end
end
