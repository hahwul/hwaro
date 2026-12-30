require "../../../spec_helper"

describe Hwaro::Content::Processors::Markdown do
  describe "TOC generation" do
    it "generates correct TOC structure" do
      content = <<-MARKDOWN
        # Header 1
        ## Header 1.1
        ### Header 1.1.1
        ## Header 1.2
        # Header 2
        MARKDOWN

      _, toc = Hwaro::Content::Processors::Markdown.new.render(content)

      toc.size.should eq(2)
      toc[0].level.should eq(1)
      toc[0].title.should eq("Header 1")

      toc[0].children.size.should eq(2)
      toc[0].children[0].level.should eq(2)
      toc[0].children[0].title.should eq("Header 1.1")

      toc[0].children[0].children.size.should eq(1)
      toc[0].children[0].children[0].level.should eq(3)
      toc[0].children[0].children[0].title.should eq("Header 1.1.1")

      toc[1].level.should eq(1)
      toc[1].title.should eq("Header 2")
    end

    it "ignores non-header tags" do
      content = <<-MARKDOWN
        <hr>
        <div class="h1">Not a header</div>

        # Header
        MARKDOWN

      _, toc = Hwaro::Content::Processors::Markdown.new.render(content)
      toc.size.should eq(1)
      toc[0].title.should eq("Header")
    end

    it "handles header levels correctly with char check optimization" do
      content = <<-MARKDOWN
        # H1
        ## H2
        ### H3
        #### H4
        ##### H5
        ###### H6
        MARKDOWN

      _, toc = Hwaro::Content::Processors::Markdown.new.render(content)

      root = toc[0]
      root.level.should eq(1)
      root.children[0].level.should eq(2)
      root.children[0].children[0].level.should eq(3)
      root.children[0].children[0].children[0].level.should eq(4)
      root.children[0].children[0].children[0].children[0].level.should eq(5)
      root.children[0].children[0].children[0].children[0].children[0].level.should eq(6)
    end

    it "slugifies entity-escaped heading text from the decoded characters" do
      html, toc = Hwaro::Content::Processors::Markdown.new.render("## Tom & Jerry <3\n\ntext")

      toc[0].id.should eq("tom-jerry-3")
      html.should contain(%(<h2 id="tom-jerry-3">))
      # The TOC title keeps the escaped form — consumers interpolate it
      # into HTML verbatim.
      toc[0].title.should eq("Tom &amp; Jerry &lt;3")
    end

    it "does not mistake data-id for the heading's own id" do
      html, toc = Hwaro::Content::Processors::Markdown.new.render(
        %(<h2 data-id="tracker">Real Title</h2>\n\ntext)
      )

      toc[0].id.should eq("real-title")
      html.should contain(%(data-id="tracker"))
      html.should contain(%(id="real-title"))
    end

    it "keeps a quoted '>' in heading attributes out of the TOC title" do
      html, toc = Hwaro::Content::Processors::Markdown.new.render(
        %(<h2 title="a > b">Quoted</h2>\n\ntext)
      )

      toc[0].title.should eq("Quoted")
      toc[0].id.should eq("quoted")
      html.should contain(%(title="a > b"))
    end

    it "keeps a quoted '>' in inline HTML out of the TOC title" do
      _, toc = Hwaro::Content::Processors::Markdown.new.render(
        %(## Hello <img alt="Home > Docs" src="/x.png"> World\n\ntext)
      )

      toc[0].title.should eq("Hello  World")
    end

    # The renamed id is spliced into a `String#sub` REPLACEMENT, where Crystal
    # expands `\0`-`\9` and `\k<name>` unless told not to — `\k<x>` used to
    # raise IndexError and abort the whole render.
    it "does not expand backreferences when renaming a duplicate explicit id" do
      html, toc = Hwaro::Content::Processors::Markdown.new.render(
        %(<h2 id="a\\k<x>">One</h2>\n\n<h2 id="a\\k<x>">Two</h2>\n\ntext)
      )

      toc.size.should eq(2)
      html.should contain(%(id="a\\k<x>-1"))
    end

    it "ignores headings inside HTML comments" do
      content = <<-MARKDOWN
        ## Kept

        <!--
        <h2>Old section title</h2>
        -->

        text
        MARKDOWN

      html, toc = Hwaro::Content::Processors::Markdown.new.render(content)

      toc.size.should eq(1)
      toc[0].title.should eq("Kept")
      # The comment body is left byte-for-byte alone: no injected id.
      html.should contain("<h2>Old section title</h2>")
      html.should_not contain(%(id="old-section-title"))
    end

    it "does not inject anchor links into headings inside HTML comments" do
      content = <<-MARKDOWN
        ## Kept

        <!--
        <h2 id="old">Old</h2>
        -->

        text
        MARKDOWN

      html, _ = Hwaro::Content::Processors::Markdown.new.render_with_anchors(
        content, anchor_style: "before"
      )

      html.should contain(%(href="#kept"))
      html.should contain(%(<h2 id="old">Old</h2>))
      html.should_not contain(%(href="#old"))
    end
  end

  # An empty heading (`##` with nothing after it) produces `<h2></h2>`, which
  # the old `(.+?)` inner group could not match on its own — so the scan slid
  # past it and paired that opening tag with the NEXT heading's `</h2>`,
  # handing the empty heading the following heading's id and leaving the real
  # heading with none. `HookedRenderer#heading` never had this bug, so the
  # stock and render-hook paths also disagreed.
  describe "empty headings" do
    it "does not steal the following heading's id" do
      content = <<-MARKDOWN
        ##

        ## Real Heading
        MARKDOWN
      html, toc = Hwaro::Content::Processors::Markdown.new.render(content)

      html.should contain(%(<h2 id="heading"></h2>))
      html.should contain(%(<h2 id="real-heading">Real Heading</h2>))
      toc.map(&.id).should eq(["heading", "real-heading"])
    end

    it "gives a lone empty heading an id and a TOC entry" do
      content = <<-MARKDOWN
        ##

        text
        MARKDOWN
      html, toc = Hwaro::Content::Processors::Markdown.new.render(content)

      html.should contain(%(<h2 id="heading"></h2>))
      toc.map(&.id).should eq(["heading"])
    end

    it "dedups repeated empty headings" do
      content = <<-MARKDOWN
        ##

        ##
        MARKDOWN
      _, toc = Hwaro::Content::Processors::Markdown.new.render(content)

      toc.map(&.id).should eq(["heading", "heading-1"])
    end
  end
end

describe "Rendered heading boundaries" do
  renderer = Hwaro::Content::Processors::Markdown.new

  it "uses the actual ID regardless of case, spacing and quoting" do
    [%(id='real'), %(ID = "real"), "id=real", "Id = 'real'"].each do |attr|
      md = %(<H2 title='id="other"' #{attr}>Title</H2>)
      html, toc = renderer.render_with_anchors(md, anchor_style: "before")
      toc.map(&.permalink).should eq(["#real"])
      html.should start_with(%(<H2 title='id="other"' #{attr}><a class="anchor" href="#real"))
    end
  end

  it "does not take an id from the text of another attribute" do
    source = %(<h2 title='try id="example"' data-id="test">Real</h2>)
    html, toc = renderer.render_with_anchors(source, anchor_style: "after")
    html.should contain(%(title='try id="example"' data-id="test" id="real">Real <a class="anchor" href="#real"))
    toc.first.id.should eq("real")
  end

  it "keeps apostrophes in IDs and quotes the target of an anchor" do
    html, toc = renderer.render_with_anchors(%(<h2 id="it's">One</h2>\n<h2 id='a"b'>Two</h2>), anchor_style: "after")
    toc.map(&.id).should eq(["it's", "a&quot;b"])
    html.should contain(%(href="#it's"))
    html.should contain(%(href="#a&quot;b"))
  end

  it "replaces an empty ID and deduplicates equivalent anchors" do
    html, toc = renderer.render_with_anchors(%(<h2 id="">Start</h2>\n<h2 ID=start>Two</h2>\n<h2 id='st&#97;rt'>Three</h2>), anchor_style: "after")
    html.should contain(%(<h2 id="start">))
    html.should contain(%(<h2 id="start-1">))
    toc.map { |item| HTML.unescape(item.id) }.should eq(%w[start start-1 start-2])
    html.scan(%(class="anchor")).size.should eq(3)
  end

  it "does not pair a hidden opening tag with the next visible heading" do
    ["<!-- <h2> -->", "<script>let x = '<h2>'</script>", "<style>/* <h2> */</style>", "<textarea><h2></textarea>", %(<div title="<h2>">X</div>)].each do |hidden|
      html, toc = renderer.render_with_anchors("#{hidden}\n\n## Real", anchor_style: "after")
      html.should contain(hidden)
      html.should contain(%(<h2 id="real">Real <a class="anchor" href="#real"))
      toc.map(&.title).should eq(["Real"])
    end
  end

  it "does not parse heading markup inside a quoted value" do
    hidden = %(<div title="<h2 id='demo'>sample</h2>">text</div>)
    html, toc = renderer.render_with_anchors("#{hidden}\n\n## Real", anchor_style: "before")
    html.should contain(hidden)
    toc.map(&.title).should eq(["Real"])
    html.scan(%(class="anchor")).size.should eq(1)
  end

  it "ignores an entire inline comment when reading the title and locating the closing tag" do
    ["<!-- don't show -->", "<!-- x > y -->", "<!-- </h2> -->", "<!-- <h2> -->"].each do |hidden|
      source = "## 하나 #{hidden} 둘"
      html, toc = renderer.render_with_anchors(source, anchor_style: "after")
      toc.first.title.should eq("하나  둘")
      html.should contain(%(<h2 id="하나-둘">하나 #{hidden} 둘 <a class="anchor" href="#하나-둘"))
      renderer.render_with_anchors(source, anchor_style: "after", collect_toc: false).first.should eq(html)
    end
  end

  it "leaves the case and spacing of a raw closing tag intact" do
    html, toc = renderer.render_with_anchors("<H3>Mixed</h3 >\n", anchor_style: "after")
    html.should contain(%(<H3 id="mixed">Mixed <a class="anchor" href="#mixed"))
    html.should end_with("</h3 >\n")
    toc.first.level.should eq(3)
  end
end

describe "Literal HTML inside headings" do
  it "excludes processing instructions and declarations from heading titles" do
    ["<? instruction ?>", "<!FOO bar>", "<![CDATA[hide]]>"].each do |markup|
      _, toc = Hwaro::Processor::Markdown.render("## A #{markup} B")
      toc.first.title.should eq("A  B")
      toc.first.id.should eq("a-b")
    end
  end

  it "does not decode an entity prefix when comparing IDs" do
    _, toc = Hwaro::Processor::Markdown.render(%(<h2 id="x&copycat">One</h2>\n<h2 id="x©cat">Two</h2>))
    toc.map(&.id).should eq(["x&copycat", "x©cat"])
  end
end
