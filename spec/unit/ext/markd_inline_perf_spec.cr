require "../../spec_helper"

class Markd::Parser::Inline
  def test_plain_run(text : String, offset : Int32)
    @text = text
    @pos = offset
    expected_end = offset
    while (char = char_at?(expected_end)) && main_char?(char)
      expected_end += 1
    end
    expected = text.byte_slice(offset, expected_end - offset) if expected_end > offset
    match_main.should eq(expected)
    @pos.should eq(expected_end)
  end
end

describe Markd::Parser::Inline do
  it "stops at exactly the upstream plain-text boundaries for every byte" do
    parser = Markd::Parser::Inline.new(Markd::Options.new)
    256.times do |byte|
      text = "한글" + String.new(Bytes[byte.to_u8]) + "abc*"
      parser.test_plain_run(text, 0)
      parser.test_plain_run(text, "한글".bytesize)
    end
    parser.test_plain_run("끝", "끝".bytesize)
  end
end
