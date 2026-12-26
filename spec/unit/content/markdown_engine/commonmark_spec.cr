require "../../../spec_helper"
require "json"
require "../../../support/commonmark_examples"

describe "CommonMark 0.31.2" do
  # Count in specification order to report the official example number. The processor adds
  # heading IDs and extensions, so compare the standalone HTML sink here.
  it "matches every example byte for byte with LF, CRLF and CR" do
    count = 0
    CommonMarkExamples::JSONL.each_line do |line|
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
