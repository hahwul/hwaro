require "../../../spec_helper"

describe Hwaro::Content::Processors::MarkdownAttributes do
  describe ".parse" do
    it "parses a full valid block (#id .a .b k=v k2=\"v 2\")" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(#id .a .b k=v k2="v 2")).not_nil!
      parsed.id.should eq("id")
      parsed.classes.should eq(["a", "b"])
      parsed.attrs.should eq([{"k", "v"}, {"k2", "v 2"}])
    end

    it "accepts a digit-leading id token (#1x), matching the HTML5 id rule" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("#1x").not_nil!
      parsed.id.should eq("1x")
    end

    it "returns nil for an id token that is only a `#`" do
      Hwaro::Content::Processors::MarkdownAttributes.parse("#").should be_nil
    end

    it "returns nil for an invalid class token (.9)" do
      Hwaro::Content::Processors::MarkdownAttributes.parse(".9").should be_nil
    end

    it "returns nil for an invalid kv value (k=<)" do
      Hwaro::Content::Processors::MarkdownAttributes.parse("k=<").should be_nil
    end

    it "returns nil for an empty block" do
      Hwaro::Content::Processors::MarkdownAttributes.parse("").should be_nil
    end

    it "returns nil for a block that is only whitespace" do
      Hwaro::Content::Processors::MarkdownAttributes.parse("   ").should be_nil
    end

    it "last id wins when multiple #id tokens are given" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("#a #b").not_nil!
      parsed.id.should eq("b")
    end

    it "dedupes classes, keeping the first occurrence's position" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(".a .b .a").not_nil!
      parsed.classes.should eq(["a", "b"])
    end

    it "aliases id=value to the same field as #id" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("id=x").not_nil!
      parsed.id.should eq("x")
    end

    it "aliases class=value to the same field as .class" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("class=x").not_nil!
      parsed.classes.should eq(["x"])
    end

    it "last value wins for a duplicated key=value pair" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("k=1 k=2").not_nil!
      parsed.attrs.should eq([{"k", "2"}])
    end

    it "drops event handlers and keeps the rest of the block" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(#a onclick="alert(1)" .b ONERROR=x width=3 data-on=1)).not_nil!
      parsed.id.should eq("a")
      parsed.classes.should eq(["b"])
      parsed.attrs.should eq([{"width", "3"}, {"data-on", "1"}])
      Hwaro::Content::Processors::MarkdownAttributes.parse("onload=x").not_nil!.attrs.should be_empty
    end

    it "accepts a bare (unquoted) value" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("width=300").not_nil!
      parsed.attrs.should eq([{"width", "300"}])
    end

    it "accepts a quoted value containing spaces" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(title="hello world")).not_nil!
      parsed.attrs.should eq([{"title", "hello world"}])
    end

    it "rejects a token with a malformed key=value (no closing quote)" do
      Hwaro::Content::Processors::MarkdownAttributes.parse(%(k="unterminated)).should be_nil
    end

    it "rejects unrelated garbage mixed with otherwise-valid tokens" do
      Hwaro::Content::Processors::MarkdownAttributes.parse("#id ,,, .c").should be_nil
    end
  end

  describe ".encode / .decode" do
    it "round-trips arbitrary text through hex" do
      original = %(#id .a k="v 2")
      encoded = Hwaro::Content::Processors::MarkdownAttributes.encode(original)
      encoded.should match(/\A[0-9a-f]*\z/)
      Hwaro::Content::Processors::MarkdownAttributes.decode(encoded).should eq(original)
    end

    it "round-trips text containing HTML-comment-hostile bytes (-->)" do
      original = %(title="a-->b")
      encoded = Hwaro::Content::Processors::MarkdownAttributes.encode(original)
      Hwaro::Content::Processors::MarkdownAttributes.decode(encoded).should eq(original)
    end

    it "returns nil for a payload with odd length" do
      Hwaro::Content::Processors::MarkdownAttributes.decode("abc").should be_nil
    end

    it "returns nil for a payload with non-hex characters" do
      Hwaro::Content::Processors::MarkdownAttributes.decode("zz").should be_nil
    end

    it "returns nil for valid hex that decodes to invalid UTF-8 (never raises)" do
      # An author-typed `<!--HATTR:ff-->` reaches decode in non-safe mode;
      # 0xff is not valid UTF-8, and parse must get nil rather than a String
      # that would make Regex#match raise and abort the build.
      Hwaro::Content::Processors::MarkdownAttributes.decode("ff").should be_nil
      Hwaro::Content::Processors::MarkdownAttributes.parse(
        Hwaro::Content::Processors::MarkdownAttributes.decode("ff") || "").should be_nil
    end
  end

  describe ".merge_attrs (heading attrs)" do
    it "appends id/class/other attrs when the tag has none" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("#i .c k=v").not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs("", parsed)
      result.should eq(%( id="i" class="c" k="v"))
    end

    it "replaces an existing id attribute in place" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("#new").not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%( id="old"), parsed)
      result.should eq(%( id="new"))
    end

    it "merges classes into an existing class attribute" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(".b").not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%( class="a"), parsed)
      result.should eq(%( class="a b"))
    end

    it "HTML-escapes attribute values" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(k="<script>")).not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs("", parsed)
      result.should contain("&lt;script&gt;")
      result.should_not contain("<script>")
    end

    # `String#sub(Regex, String)` expands `\0`-`\9` / `\k<name>` found inside
    # the REPLACEMENT; author text ends up there, so the replace-in-place
    # branches must opt out of backreferences.
    it "keeps a literal id backreference instead of expanding it" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(id="a\\1b")).not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%( id="old"), parsed)
      result.should eq(%( id="a\\1b"))
    end

    it "keeps a literal class backreference instead of splicing the existing class" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(class="b\\1")).not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%( class="a"), parsed)
      result.should eq(%( class="a b\\1"))
    end

    it "keeps a literal \\0 instead of splicing the whole matched attribute" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(title="a\\0b")).not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%( title="old"), parsed)
      result.should eq(%( title="a\\0b"))
    end
  end

  describe ".merge_attrs (img tag)" do
    it "appends attrs onto an <img> opening tag" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(".r width=300").not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%(<img src="p.png" alt="a"), parsed)
      result.should eq(%(<img src="p.png" alt="a" class="r" width="300"))
    end

    it "round-trips a literal backslash-digit in a replaced attribute value" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse(%(alt="use \\1 for the first group")).not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%(<img src="a.png" alt="alt text"), parsed)
      result.should eq(%(<img src="a.png" alt="use \\1 for the first group"))
    end

    # `\b` matches right after `-`, so `width` used to find `data-width`.
    it "keeps an attribute whose name is a dash-suffix of another distinct" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("data-width=1 width=800").not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%(<img src="a.png" alt="p"), parsed)
      result.should eq(%(<img src="a.png" alt="p" data-width="1" width="800"))
    end

    it "replaces only the exact attribute when a dash-prefixed one precedes it" do
      parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("width=800").not_nil!
      result = Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(%(<img src="a.png" data-width="1" width="10"), parsed)
      result.should eq(%(<img src="a.png" data-width="1" width="800"))
    end
  end
end

describe "Merging rendered attributes" do
  it "consumes quoted values and merges single-quoted or unquoted attributes in place" do
    parsed = Hwaro::Content::Processors::MarkdownAttributes.parse("#new .extra width=240").not_nil!
    input = %( title='id="other" class="other"' ID='old' class='prior' width=12)
    Hwaro::Content::Processors::MarkdownAttributes.merge_attrs(input, parsed).should eq(
      %( title='id="other" class="other"' id="new" class="prior extra" width="240"))
  end
end
