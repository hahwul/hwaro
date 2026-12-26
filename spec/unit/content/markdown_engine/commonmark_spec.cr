require "../../../spec_helper"
require "json"

describe "CommonMark 0.31.2" do
  # Each line number is the official example number. The processor adds
  # heading IDs and extensions, so compare the standalone HTML sink here.
  it "matches every example byte for byte with LF, CRLF and CR" do
    path = File.join(__DIR__, "fixtures/commonmark-0.31.2.jsonl")
    count = 0
    File.each_line(path) do |line|
      count += 1
      source, expected = Tuple(String, String).from_json(line)
      {"\n", "\r\n", "\r"}.each do |ending|
        input = source.gsub('\n', ending)
        actual = Hwaro::Content::MarkdownEngine.to_html(input)
        actual.should eq(expected), "Example #{count}: #{input.inspect}, expected #{expected.inspect}, got #{actual.inspect}"
      end
    end
    count.should eq(652)
  end
end
