require "../../spec_helper"

describe Hwaro::Content::DiscoveryPages do
  it "keeps path winners in their original positions" do
    loser = Hwaro::Models::Page.new("z.md")
    winner = Hwaro::Models::Page.new("a.md")
    other = Hwaro::Models::Page.new("b.md")
    loser.url = winner.url = "/shared/"
    other.url = "/other/"
    pages = [loser, other, winner]
    Hwaro::Content::DiscoveryPages.dedupe_by_url(pages).should eq([other, winner])
    pages.should eq([loser, other, winner])
    Hwaro::Content::DiscoveryPages.dedupe_by_url!(pages)
    pages.should eq([other, winner])
  end

  it "keeps unique ordered URLs and resolves an adjacent tie by source path" do
    first = Hwaro::Models::Page.new("first.md")
    first.url = "/a/"
    last = Hwaro::Models::Page.new("last.md")
    last.url = "/b/"
    ordered = [first, last]
    Hwaro::Content::DiscoveryPages.dedupe_by_url!(ordered).should be(ordered)
    ordered.should eq([first, last])

    winner = Hwaro::Models::Page.new("a.md")
    winner.url = last.url
    ordered << winner
    Hwaro::Content::DiscoveryPages.dedupe_by_url!(ordered).should eq([first, winner])
  end

  describe ".reject_excluded!" do
    it "drops pages under an excluded prefix" do
      keep = Hwaro::Models::Page.new("b/x.md")
      keep.url = "/b/x/"
      drop = Hwaro::Models::Page.new("a/x.md")
      drop.url = "/a/x/"

      Hwaro::Content::DiscoveryPages.reject_excluded!([keep, drop], ["/a/"]).should eq([keep])
    end

    it "matches an NFC pattern against an NFD url (and the reverse)" do
      nfc = "\uAC00sec"
      nfd = "가sec"

      {nfc => nfd, nfd => nfc}.each do |pattern, url_name|
        drop = Hwaro::Models::Page.new("#{url_name}/a.md")
        drop.url = "/#{url_name}/a/"
        keep = Hwaro::Models::Page.new("other/a.md")
        keep.url = "/other/a/"

        Hwaro::Content::DiscoveryPages.reject_excluded!([drop, keep], ["/#{pattern}/"]).should eq([keep])
      end
    end
  end
end
