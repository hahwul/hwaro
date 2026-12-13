require "../../../../spec_helper"

# Review findings 5, 6, 11, 13 — all about WHAT the scanner treats as a link.
class Hwaro::CLI::Commands::Tool::DeadlinkCommand
  def scan_guard_internal_for_test(dir : String) : Array(Link)
    find_internal_links(dir)
  end

  def scan_guard_external_for_test(dir : String) : Array(Link)
    find_external_links(dir)
  end
end

private def guard_urls(body : String) : Array(String)
  urls = [] of String
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "a.md"), "+++\ntitle = \"A\"\n+++\n#{body}\n")
    urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_internal_for_test(dir).map(&.url)
  end
  urls
end

describe "check-links scan guards" do
  it "checks both the enclosing link and its image once" do
    guard_urls("[![pic](/photo.jpg)](/post/)").should eq(["/post/", "/photo.jpg"])
  end

  it "checks used relative reference destinations" do
    body = "[photo][My Image] [guide][] [file]\n\n[my image]: <red car.png>\n[guide]: docs/start/\n[file]: missing.pdf"
    guard_urls(body).should eq(["red car.png", "docs/start/", "missing.pdf"])
  end

  it "checks only the first definition of a used label" do
    guard_urls("[guide]\n\n[Guide]: /first/\n[guide]: /shadowed/").should eq(["/first/"])
  end

  it "decodes character references before splitting HTML and Markdown destinations" do
    body = <<-MD
      [one](/a&amp;b/)
      <a href="/one&#63;q=1">two</a>
      <img src="/blue&amp;red.png" srcset="/two&amp;three.png 2x">
      MD
    guard_urls(body).should eq(["/a&b/", "/one", "/blue&red.png", "/two&three.png"])
  end

  it "checks the decoded query string on external links" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.md"), %(<a href="https://example.com/?a=1&amp;b=2">link</a>))
      urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)
      urls.should eq(["https://example.com/?a=1&b=2"])
    end
  end

  it "skips escaped link openers but keeps links after an even number of backslashes" do
    guard_urls("\\[literal](/ghost/) \\\\[real](/ok/)").should eq(["/ok/"])
  end

  # Finding 5: the definition guard was shape-only, so a prose line whose first
  # token happens to be path-shaped was scanned as a link definition.
  describe "reference definitions require a matching reference (finding 5)" do
    it "ignores a prose line that merely looks like a definition" do
      guard_urls("[Note]: /usr/bin is where the binary lives on most systems").should be_empty
    end

    it "ignores a definition whose label is never referenced" do
      guard_urls("Body text.\n\n[unused]: /never-referenced/").should be_empty
    end

    it "still finds a definition used by a full reference" do
      guard_urls("See [docs][d].\n\n[d]: /guide/").should eq(["/guide/"])
    end

    it "still finds a definition used by a collapsed reference" do
      guard_urls("See [d][].\n\n[d]: /guide/").should eq(["/guide/"])
    end

    it "still finds a definition used by a shortcut reference" do
      guard_urls("See [d] here.\n\n[d]: /guide/").should eq(["/guide/"])
    end

    it "matches labels case-insensitively, as CommonMark does" do
      guard_urls("See [Docs][D].\n\n[d]: /guide/").should eq(["/guide/"])
    end
  end

  # Finding 6: `strip_code` handled fenced blocks and inline spans only.
  describe "indented code and HTML comments are not links (finding 6)" do
    it "ignores links inside an indented code block" do
      guard_urls("Example:\n\n    <a href=\"/indented-html/\">x</a>\n    [md](/indented-md/)\n")
        .should be_empty
    end

    it "ignores links inside an HTML comment" do
      guard_urls("<!-- <img src=\"/commented.png\"> -->").should be_empty
    end

    it "ignores links inside a multi-line HTML comment" do
      guard_urls("<!--\n<a href=\"/c1/\">x</a>\n[m](/c2/)\n-->").should be_empty
    end

    it "keeps text on either side of an inline comment" do
      guard_urls("[before](/b/) <!-- [hidden](/h/) --> [after](/a/)")
        .should eq(["/b/", "/a/"])
    end

    it "does NOT treat a list-item continuation as indented code" do
      # The reason the sibling validator gave up on indented blocks: a 4-space
      # continuation under a list item is prose, and its links are real.
      guard_urls("- item\n    continuation with [real](/guide/)\n")
        .should eq(["/guide/"])
    end

    it "still finds links in ordinary indented-but-not-code context" do
      guard_urls("1. step\n    see [here](/guide/)\n").should eq(["/guide/"])
    end
  end

  # Finding 13: `<source>` and `srcset` are the common hand-written HTML in
  # docs content, and an unquoted attribute is legal HTML.
  describe "HTML link forms (finding 13)" do
    it "finds every candidate in an img srcset" do
      guard_urls(%(<img srcset="/a.webp 1x, /b.webp 2x" src="/c.png">))
        .should eq(["/a.webp", "/b.webp", "/c.png"])
    end

    it "finds source src and srcset inside picture/video" do
      guard_urls(%(<picture><source srcset="/s1.webp"><source src="/s2.mp4"></picture>))
        .should eq(["/s1.webp", "/s2.mp4"])
    end

    it "finds an unquoted attribute value" do
      guard_urls("<a href=/unquoted/>x</a>").should eq(["/unquoted/"])
    end

    it "still skips template expressions and schemes" do
      guard_urls(%(<img src="{{ page.image }}"><a href="mailto:a@b.com">m</a>))
        .should be_empty
    end

    it "only checks link attributes belonging to the corresponding HTML tag" do
      body = <<-HTML
        <a data-href="/lazy/" title="text href='/example/' >" src="/wrong/" HREF="/real/" href="/duplicate/">link</a>
        <img href="/wrong/" data-src="/lazy.png" SRC="/real.png">
        <source srcset="/real.webp">
        <a-card href="/custom/">card</a-card>
        <span title="<a href='/text/'>">text</span>
        HTML

      guard_urls(body).should eq(["/real/", "/real.png", "/real.webp"])
    end

    it "keeps commas inside srcset URLs and skips the whole data URL" do
      guard_urls(%(<img srcset="data:image/png;base64,AAAA 1x, /이미지,large.png 2x, /fallback.png">))
        .should eq(["/이미지,large.png", "/fallback.png"])
    end

    it "preserves spaces inside a quoted HTML link destination" do
      guard_urls(%(<a href="/my page/?q=1#intro">x</a>)).should eq(["/my page/"])
    end

    it "uses the same HTML attribute rules when collecting external URLs" do
      Dir.mktmpdir do |dir|
        body = <<-HTML
          <a data-href="https://example.com/lazy" title="href='https://example.com/text'" href="https://example.com/real">link</a>
          <img srcset="data:image/png;base64,AAAA 1x, https://example.com/image,large.png 2x">
          HTML
        File.write(File.join(dir, "a.md"), body)

        urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)
        urls.should eq(["https://example.com/real", "https://example.com/image,large.png"])
      end
    end
  end

  # Finding 11: `run` scans the tree twice, so an unreadable file warned twice.
  describe "unreadable files warn once (finding 11)" do
    it "reads and reports each file a single time per invocation" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "bad.md"), Bytes[0x2B, 0x2B, 0x2B, 0x0A, 0xFF, 0x0A])

        cmd = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new
        output = with_captured_log do
          cmd.scan_guard_external_for_test(dir)
          cmd.scan_guard_internal_for_test(dir)
        end

        output.scan(/Skipping .*bad\.md/).size.should eq(1)
      end
    end
  end

  describe "HTTP schemes" do
    it "collects HTTP destinations with mixed-case schemes in Markdown and HTML" do
      Dir.mktmpdir do |dir|
        body = <<-MD
          [inline](HTTPS://example.com/Inline?q=Value) and [reference][doc].

          [doc]: Http://example.com/Reference

          <a href="hTTps://example.com/HTML">link</a>
          MD
        File.write(File.join(dir, "a.md"), body)

        urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)
        urls.should eq(["https://example.com/Inline?q=Value", "http://example.com/Reference", "https://example.com/HTML"])
      end
    end
  end

  # `<https://…>` autolinks render as links but were never scanned.
  describe "autolinks" do
    it "ignores autolink syntax inside quoted HTML attributes in a paragraph" do
      Dir.mktmpdir do |dir|
        body = %q(See <span title="<https://example.com/example>">this</span> and <https://example.com/real>.)
        File.write(File.join(dir, "a.md"), body)

        urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)
        urls.should eq(["https://example.com/real"])
      end
    end

    it "checks an autolinked external URL, but not one inside code" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.md"), "+++\ntitle = \"A\"\n+++\nSee <https://example.com/auto?q=1> and `<https://example.com/code>`.\n")

        urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)

        urls.should eq(["https://example.com/auto?q=1"])
      end
    end

    it "skips escaped autolinks and raw HTML blocks, and reads the scheme case-insensitively" do
      Dir.mktmpdir do |dir|
        body = <<-MD
          Escaped \\<https://example.com/escaped> but \\\\<https://example.com/after-backslash>.

          <div>
          <https://example.com/in-html-block>
          </div>

          <HTTPS://example.com/upper>
          MD
        File.write(File.join(dir, "a.md"), "+++\ntitle = \"A\"\n+++\n#{body}\n")

        urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)

        urls.sort!.should eq(["https://example.com/after-backslash", "https://example.com/upper"])
      end
    end

    it "does not count an angle-bracket link destination twice" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.md"), "+++\ntitle = \"A\"\n+++\n[x](<https://example.com/inline>) and [d][].\n\n[d]: <https://example.com/ref>\n")

        urls = Hwaro::CLI::Commands::Tool::DeadlinkCommand.new.scan_guard_external_for_test(dir).map(&.url)

        urls.sort!.should eq(["https://example.com/inline", "https://example.com/ref"])
      end
    end
  end
end
