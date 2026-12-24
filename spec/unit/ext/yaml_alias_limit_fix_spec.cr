require "../../spec_helper"

describe "YAML alias limits" do
  # The first one overflowed the stack inside YAML.parse, which nothing can
  # rescue.
  {
    "as equal keys" => "x: &a [*a]\ny: {*a : 1, *a : 2}\n",
    "in a mapping"  => "x: &a\n  b: *a\n",
    "deeper down"   => "x: &a {b: [1, {c: *a}]}\n",
  }.each do |label, yaml|
    it "rejects an alias to a node around it #{label}" do
      expect_raises(YAML::ParseException, "refers to the node that contains it") { YAML.parse(yaml) }
    end
  end

  it "rejects aliases that expand to far more than the document holds" do
    keys = (0...1000).join(", ") { |i| "k#{i}: 1" }
    unused = Array.new(200, "&d 1").join(", ") # each one raises the stdlib's own limit
    bodies = {
      "m: &m {#{keys}}\nl: [#{Array.new(1500, "{<<: *m}").join(", ")}]",
      "s: &s #{"x" * 100_000}\nl: [#{Array.new(1500, "*s").join(", ")}]",
      "a: &a [#{keys.gsub(": 1", "")}]\nb: &b [#{Array.new(100, "*a").join(", ")}]\nc: [#{Array.new(100, "*b").join(", ")}]",
    }
    bodies.each do |body|
      expect_raises(YAML::ParseException, "expand to too much data") { YAML.parse("d: [#{unused}]\n#{body}\n") }
    end
  end

  it "keeps ordinary anchors, merges and redefined anchors working" do
    doc = YAML.parse("base: &b {x: 1, y: [2, 3]}\nn: {<<: *b, z: *b}\nr: &b [&b 7, *b]\ns: *b\n")
    doc["n"]["x"].should eq(1)
    doc["n"]["z"]["y"][1].should eq(3)
    doc["r"].should eq([7, 7])
    items = (0...3000).join { |i| "- {<<: *b, i: #{i}}\n" }
    YAML.parse("b: &b {x: 1, y: 2}\nd: [#{Array.new(400, "&d 1").join(", ")}]\nl:\n#{items}")["l"][2999]["i"].should eq(2999)
  end
end
