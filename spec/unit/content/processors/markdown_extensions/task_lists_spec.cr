require "../../../../spec_helper"

describe Hwaro::Content::Processors::MarkdownExtensions do
  describe ".preprocess_task_lists" do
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
