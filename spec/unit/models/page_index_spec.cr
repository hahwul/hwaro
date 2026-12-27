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
end
