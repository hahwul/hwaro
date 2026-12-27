require "../../spec_helper"
require "../../../src/models/page_index"

describe Hwaro::Models::PageIndex do
  it "keeps exact keys ahead of NFC aliases and preserves the first URL claimant" do
    nfd = "café".unicode_normalize(:nfd)
    a = Hwaro::Models::Page.new("#{nfd}.md")
    b = Hwaro::Models::Page.new("café.md")
    a.url = "/alias/"
    b.url = "/alias"
    pages = [a, b]
    index = Hwaro::Models::PageIndex.new(pages)
    index.resolve("#{nfd}.md").should eq(1)
    index.resolve("café.md").should eq(1)
    index.position("#{nfd}.md").should eq(0)
    index.resolve("/alias").should eq(0)
    index.resolve("alias.markdown").should eq(0)
    index.resolve("/alias/").should eq(0)
    index.resolve("unknown.md").should be_nil

    a.title = "Retitled"
    index.matches?(pages).should be_true
    index.matches?(pages.reverse).should be_false
    index.matches?([b]).should be_false
    a.url = "/moved/"
    index.matches?(pages).should be_false
    Hwaro::Models::PageIndex.new(pages).resolve("/alias").should eq(1)
  end

  it "binds each render to its own array without rewriting the lookup table" do
    page = Hwaro::Models::Page.new("a.md")
    page.url = "/a/"
    index = Hwaro::Models::PageIndex.new([page])
    before = Hwaro::Models::PageIndex::Values.new(index, [Crinja::Value.new("before")])
    after = Hwaro::Models::PageIndex::Values.new(index, [Crinja::Value.new("after")])
    after.resolve("/a").try(&.to_s).should eq("after")
    before.resolve("a.md").try(&.to_s).should eq("before")
    before.dictionary.keys.map(&.to_s).should eq(["a.md", "/a/", "/a"])
  end

  it "only materializes a projected current page on a self-lookup and keeps that value local" do
    page = Hwaro::Models::Page.new("post.md")
    page.url = "/post/"
    pages = [page]
    calls = 0
    lookup = Hwaro::Models::PageIndex::Lookup.new(Hwaro::Models::PageIndex.new(pages), pages) do |_|
      calls += 1
      Crinja::Value.new(calls)
    end
    current = lookup.for_page(page, nil)
    current.resolve("missing").should be_nil
    calls.should eq(0)
    current.resolve("post.md").try(&.to_s).should eq("1")
    current.resolve("/post").try(&.to_s).should eq("1")
    lookup.resolve("/post/").try(&.to_s).should eq("2")
  end

  it "shares one conversion across workers without sharing their active page" do
    a = Hwaro::Models::Page.new("a.md")
    b = Hwaro::Models::Page.new("b.md")
    b.url = "/b/"
    pages = [a, b]
    index = Hwaro::Models::PageIndex.new(pages)
    calls = Atomic(Int32).new(0)
    lookup = Hwaro::Models::PageIndex::Lookup.new(index, pages) do |page|
      calls.add(1)
      Fiber.yield
      Crinja::Value.new(page.path)
    end
    results = Channel(String).new
    16.times do |i|
      spawn do
        view = lookup.for_page(a, Crinja::Value.new("local-#{i}"))
        current = view.resolve("a.md")
        other = view.resolve(i.even? ? "b.md" : "/b")
        results.send("#{current}:#{other}")
      end
    end
    Array.new(16) { results.receive }.sort.should eq(Array.new(16) { |i| "local-#{i}:b.md" }.sort)
    calls.get.should eq(1)
    lookup.resolve("missing.md").should be_nil
    lookup.resolve("a.md").try(&.to_s).should eq("a.md")
    calls.get.should eq(2)
  end
end
