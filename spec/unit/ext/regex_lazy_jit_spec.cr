require "../../spec_helper"
require "../../../src/ext/regex_lazy_jit"

describe "CLI regex initialization" do
  it "still rejects malformed patterns during construction" do
    expect_raises(ArgumentError) { Regex.new("(") }
  end

  {% if Regex.has_constant?(:PCRE2) && compare_versions(Crystal::VERSION, "1.21.0") >= 0 && compare_versions(Crystal::VERSION, "1.23.0") < 0 %}
    it "prepares a pattern on the first match or metadata query" do
      regex = Regex.new("(?<lang>한글)")
      regex.@hwaro_jit_ready.get.should be_false
      regex.name_table.should eq({1 => "lang"})
      regex.@hwaro_jit_ready.get.should be_true
      regex.match!("한글")["lang"].should eq("한글")

      other = Regex.new("hello")
      other.@hwaro_jit_ready.get.should be_false
      other.matches?("other").should be_false
      other.@hwaro_jit_ready.get.should be_true
      other.matches?("hello").should be_true
    end
  {% end %}
end
