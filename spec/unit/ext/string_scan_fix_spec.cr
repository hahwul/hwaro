require "../../spec_helper"

describe "String#gsub and #scan with a string (ext/string_scan_fix)" do
  it "never look past the end of the text" do
    text = String.new("--ab".to_slice)
    # What happens to be in memory after it, inside the same allocation.
    text.to_unsafe[4] = 'a'.ord.to_u8
    text.to_unsafe[5] = 'b'.ord.to_u8
    text.gsub("ab", "x").should eq("--x")
    text.scan("ab").should eq(["ab"])
  end

  it "find what they found before" do
    "ab ab-abab".gsub("ab", "x").should eq("x x-xx")
    "aaaaa".scan("aa").size.should eq(2)
    "abab한ab".gsub("ab") { "한" }.should eq("한한한한")
    "ab".gsub("abc", "x").should eq("ab")
  end
end
