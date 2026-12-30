require "../../../../spec_helper"

describe Hwaro::Content::Processors::MarkdownExtensions do
  describe ".preprocess_task_lists" do
    it "keeps ordered markers that continue a paragraph literal" do
      config = Hwaro::Models::MarkdownConfig.new
      ["Text\n2. [x] later", "> Text\n> 42) [ ] later", "- Text\n  2. [x] later"].each do |md|
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
        html.should_not contain("<input")
        html.should contain("] later")
      end
    end

    it "keeps subsequent markers literal after an ordered marker failed to open a list" do
      config = Hwaro::Models::MarkdownConfig.new
      ["Text\n2. [x] a\n3. [x] b", "Text\n2. ordinary\n3. [x] item", "> Text\n> 2. [x] a\n> 3. [ ] b", "Text\n2. [x] a\n    - [ ] b"].each do |md|
        html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: config)
        html.should_not contain("<input")
      end
    end

    it "does not insert checkbox markup in a raw HTML block" do
      md = "<div>\n- [x] example\n</div>"
      html, _ = Hwaro::Processor::Markdown.render(md, markdown_config: Hwaro::Models::MarkdownConfig.new)
      html.should contain(md)
    end

    it "still recognizes real ordered items after other blocks" do
      config = Hwaro::Models::MarkdownConfig.new
      ["", "Text\n\n", "Title\n===\n", "---\n", "1. first\n", "<!-- example -->\n", "# Title\n"].each do |prefix|
        html, _ = Hwaro::Processor::Markdown.render("#{prefix}2. [x] item", markdown_config: config)
        html.should contain(%(<li><input type="checkbox" checked disabled> item</li>))
      end
    end

    it "accepts up to four spaces after the list marker, like GFM" do
      result = Hwaro::Content::Processors::MarkdownExtensions.preprocess_task_lists("-   [x] wide\n1.  [ ] aligned\n-     [x] code")
      result.should contain(%(-   <input type="checkbox" checked disabled> wide))
      result.should contain(%(1.  <input type="checkbox" disabled> aligned))
      result.should contain("-     [x] code")
    end

    it "leaves a marker alone on its line when the item goes on below it" do
      config = Hwaro::Models::MarkdownConfig.new
      render = ->(text : String) { Hwaro::Processor::Markdown.render(text, markdown_config: config)[0] }
      {"- [x]\n  ```\n  <b>code</b>\n  ```\n", "> 1. [ ]  \n>    `<b>code</b>`\n", "  - [x]\n    ```\n    <b>code</b>\n    ```\n", "1. [x] \n   >\n   > ```\n   > <b>code</b>\n   > ```\n"}.each do |text|
        html = render.call(text)
        html.should contain("&lt;b&gt;code&lt;/b&gt;")
        html.should_not contain("<input")
      end
      {"- [x]\n- [ ]\n", "  - [x]\n  - [ ] a\n", "> - [x]\n> - [ ]\n", "- [ ]\n\n- [x]"}.each do |text|
        render.call(text).scan("<input").size.should eq(2)
      end
    end
  end
end
