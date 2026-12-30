require "../../spec_helper"

describe Hwaro::Utils::MarkdownCode do
  it "keeps the plain suffix of a multiline comment and literal backslashes" do
    input = "문단 <!-- hidden\nmore --> 한글 \\\\ [keep](doc)\r\ntext `hidden` end"
    Hwaro::Utils::MarkdownCode.strip(input).should eq "문단  \n 한글 \\\\ [keep](doc)\r\ntext   end"
  end
end
