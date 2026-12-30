require "../../../spec_helper"

describe Hwaro::Processor::Markdown do
  it "normalizes mixed line endings before tables and extensions read the source" do
    config = Hwaro::Models::MarkdownConfig.new
    render = ->(md : String) { Hwaro::Processor::Markdown.render(md, markdown_config: config)[0] }
    md = "A|B\n-|-\nx|y\n\n- [x] done[^a]\n\n[^a]: note\n"
    expected = render.call(md)
    expected.should contain("<td>x</td>")
    expected.should contain(%(type="checkbox"))
    expected.should contain(%(id="fn-a"))
    render.call(md.gsub('\n', "\r")).should eq(expected)
    render.call(md.gsub('\n', "\r\n")).should eq(expected)
    render.call("A|B\r\n-|-\rx|y\n\r- [x] done[^a]\r\n\r[^a]: note").should eq(expected)
  end
end
