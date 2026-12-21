require "../../../spec_helper"

private alias HighlighterMemo = Hwaro::Content::Processors::ServerHighlighter
private alias BodyMemo = Hwaro::Processor::Markdown

module Hwaro::Content::Processors::ServerHighlighter
  def self.test_unknown_count
    @@unknown_mutex.synchronize { @@unknown_languages.size }
  end
end

module Hwaro::Processor::Markdown
  def self.test_clear_body_cache
    @@body_cache.clear
  end
end

describe "render cache limits" do
  it "bounds the remembered unknown languages and skips oversized names" do
    HighlighterMemo.reset_memos
    HighlighterMemo.highlight("x", "z" * 4096).should be_nil
    HighlighterMemo.test_unknown_count.should eq(0)
    (HighlighterMemo::MAX_CACHE_ENTRIES + 1).times do |i|
      HighlighterMemo.highlight("x", "unknown-lang-#{i}").should be_nil
    end
    HighlighterMemo.test_unknown_count.should be <= HighlighterMemo::MAX_CACHE_ENTRIES
  ensure
    HighlighterMemo.reset_memos
  end

  it "evicts old bodies even when every new render has zero output bytes" do
    BodyMemo.test_clear_body_cache
    html = BodyMemo.render_body_cached("a small cached body")
    BodyMemo.render_body_cached("a small cached body").should be(html)
    BodyMemo::BODY_CACHE_MAX_ENTRIES.times { |i| BodyMemo.render_body_cached("[ref#{i}]: /url").should eq("") }
    again = BodyMemo.render_body_cached("a small cached body")
    again.should eq(html)
    again.should_not be(html)
  ensure
    BodyMemo.test_clear_body_cache
  end
end

describe Hwaro::Content::Processors::RenderCache do
  it "counts UTF-8 keys and expanded output, evicting only the oldest entries needed" do
    cache = Hwaro::Content::Processors::RenderCache(String).new(8, 10_i64)
    cache.fetch("가") { "12" }
    cache.fetch("b") { "3456" }
    cache.fetch("가") { "miss" }.should eq("12")
    cache.fetch("c") { "789" }
    cache.fetch("b") { "miss" }.should eq("3456")
    cache.fetch("가") { "miss" }.should eq("miss")
  end

  it "bypasses oversized results without displacing useful entries, including nil" do
    cache = Hwaro::Content::Processors::RenderCache(String?).new(2, 6_i64)
    cache.fetch("x") { nil }
    cache.fetch("y") { "too big" }.should eq("too big")
    cache.fetch("y") { "fits" }.should eq("fits")
    cache.fetch("x") { "miss" }.should be_nil
    cache.clear
    cache.fetch("x") { "fresh" }.should eq("fresh")
  end

  it "charges overlapping misses for the same key only once" do
    cache = Hwaro::Content::Processors::RenderCache(String).new(2, 4_i64)
    cache.fetch("a") do
      cache.fetch("a") { "1" }
      "1"
    end
    cache.fetch("b") { "2" }
    cache.fetch("a") { "miss" }.should eq("1")
  end
end
