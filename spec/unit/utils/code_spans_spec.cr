require "spec"
require "../../support/timing_helper"
require "../../../src/utils/code_spans"

private alias CodeSpans = Hwaro::Utils::CodeSpans

private def spans(text : String, limit : CodeSpans::Limit) : Array({Int32, Int32})
  found = [] of {Int32, Int32}
  CodeSpans.each(text, limit) { |start, _, finish| found << {start, finish} }
  found
end

# CommonMark's rule, one search per backtick run.
private def spans_by_hand(text : String, boundary : Regex) : Array({Int32, Int32})
  found = [] of {Int32, Int32}
  pos = 0
  while pos < text.bytesize
    if text.byte_at(pos) == '\\'.ord && {'\\'.ord, '`'.ord}.includes?(text.byte_at?(pos + 1))
      pos += 2
    elsif text.byte_at(pos) == '`'.ord
      ticks = text.byte_slice(pos)[/\A`+/].size
      rest = text.byte_slice(pos + ticks)
      block = rest[0, rest.index(boundary) || rest.size]
      at = block.byte_index(/(?<!`)`{#{ticks}}(?!`)/)
      found << {pos, pos + ticks + at + ticks} if at
      pos += ticks + (at ? at + ticks : 0)
    else
      pos += 1
    end
  end
  found
end

describe Hwaro::Utils::CodeSpans do
  it "finds the spans CommonMark reads" do
    rng = Random.new(20261114)
    alphabet = ["`", "`", "``", "```", "\\", "\\`", "a", "é", " ", "\t", "\n", "\n", "\n\n", "\n ~~~", "\r\n", "x"]
    limits = {CodeSpans::Limit::Text => /\z/, CodeSpans::Limit::Line => /\n/, CodeSpans::Limit::Paragraph => /\n[ \t]*(?:\r?\n|\r?\z|`{3}|~{3})/}
    40_000.times do
      text = String.build { |io| rng.rand(0..14).times { io << alphabet.sample(rng) } }
      limits.each { |limit, boundary| spans(text, limit).should eq(spans_by_hand(text, boundary)), text.inspect }
    end
  end

  it "replaces spans and leaves the rest alone" do
    CodeSpans.gsub("é `a` \\`b` ``c ` d`` e") { |span, ticks| "<#{ticks}:#{span}>" }.should eq("é <1:`a`> \\`b<1:` ``c `> d`` e")
    CodeSpans.gsub("`a", &.itself).should eq("`a")
    CodeSpans.gsub(String.new(Bytes[0x60, 0xff, 0x60, 0xfe])) { "x" }.to_slice.should eq(Bytes[0x78, 0xfe])
  end

  it "reads runs that never close once" do
    {"\\``", "``\\`"}.each do |open|
      cpu_time { spans(open * 100_000, :text).size.should eq(0) }.should be < 2.seconds
    end
  end
end
