require "../../spec_helper"
require "../../support/sass_helper"
require "../../support/build_helper"

# Small inputs that took minutes, gigabytes or the whole process. Each time
# limit is far above what the fixed code needs and far below what it took.

private alias ResourceLimitsOG = Hwaro::Content::Seo::OgPngRenderer

private def html(source : String, smart : Bool = false) : String
  config = Hwaro::Models::MarkdownConfig.new
  config.smart_punctuation = smart
  Hwaro::Content::Processors::Markdown.new.render(source, markdown_config: config)[0]
end

private def within(span : Time::Span, &)
  value = nil
  Time.measure { value = yield }.should be < span
  value.not_nil!
end

private def bmp(width : Int32, height : Int32) : Bytes
  io = IO::Memory.new
  io << "BM"
  {54_u32, 0_u32, 54_u32, 40_u32, width, height, 1_u16, 24_u16, 0_u32, 0_u32, 0, 0, 0_u32, 0_u32}.each { |v| io.write_bytes(v, IO::ByteFormat::LittleEndian) }
  io.to_slice
end

# A baseline JPEG header with nothing after it.
private def jpeg_without_scan(side : UInt16) : Bytes
  io = IO::Memory.new
  io.write Bytes[0xff, 0xd8, 0xff, 0xdb, 0, 67, 0]
  64.times { io.write_byte 1_u8 }
  io.write Bytes[0xff, 0xc0, 0, 17, 8]
  2.times { io.write_bytes(side, IO::ByteFormat::BigEndian) }
  io.write Bytes[3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0, 0xff, 0xd9]
  io.to_slice
end

describe "resource limits on untrusted input" do
  describe "Markdown" do
    it "gives up on a link destination whose parentheses never close" do
      within(2.seconds) { html("[](" * 8000 + " b") }.should contain("[](")
      html("[a](b(c)d) [a](b(c)").should eq("<p><a href=\"b(c)d\">a</a> [a](b(c)</p>\n")
    end

    it "stops nesting lists and quotes opened on one line" do
      within(3.seconds) { html("- " * 24_000 + "a") }.scan("<ul>").size.should eq(200)
      within(3.seconds) { html("> " * 12_000 + "한") }.scan("<blockquote>").size.should eq(200)
      html("- - > - a").scan("<ul>").size.should eq(3)
    end

    it "reads leading whitespace before a non-ASCII character once" do
      within(1.second) { html(" " * 48_000 + "한") }.should contain("한")
      html("- a\n\n  한\n\n\t\t코드").should eq("<ul>\n<li>\n<p>a</p>\n<p>한</p>\n<pre><code>  코드\n</code></pre>\n</li>\n</ul>\n")
    end

    it "reads headings that never close once" do
      page = "<div>\n" + "<h2>" * 40_000 + "\n</div>\n\n<h3>x</h3>\n\n<H1 id=\"y\">z</h1>"
      result = within(3.seconds) { Hwaro::Content::Processors::Markdown.new.render(page) }
      result[1].map(&.id).should eq(["x", "y"])
    end

    it "searches for the end of code spans and tags that never close once" do
      {"\\``", "``\\`", "<?", "<![CDATA[", "<!A x", "[a](`"}.each do |open|
        within(2.seconds) { html("x " + open * 20_000) }.should start_with("<p>x ")
      end
      html("`` a ` b `` ` c").should eq("<p><code>a ` b</code> ` c</p>\n")
      html("\\`` a ` b").should eq("<p>`<code>a</code> b</p>\n")
      html("x <?a\nb?> <?c?> <?d <![CDATA[e]]> <![CDATA[f").should eq("<p>x &lt;?a\nb?&gt; <?c?> &lt;?d <![CDATA[e]]> &lt;![CDATA[f</p>\n")
    end

    it "matches smart quotes across thousands of open delimiters" do
      within(2.seconds) { html(%(">**a +) * 14_000, smart: true) }.should contain("**a +")
      within(2.seconds) { html(%('a" *b) * 14_000, smart: true) }.should contain("*b")
      html(%("a" 'b' *"c"* **"d** e"), smart: true).should eq("<p>“a” ‘b’ <em>“c”</em> <strong>“d</strong> e”</p>\n")
    end
  end

  describe "Sass" do
    it "refuses a mixin or function that calls itself twice" do
      mixin = "@mixin m($n) { @if $n > 0 { @include m($n - 1); @include m($n - 1); } }\na { @include m(60); }"
      function = "@function f($n) { @if $n > 0 { @return f($n - 1) + f($n - 1); } @return 1; }\na { b: f(60); }"
      {mixin, function}.each do |scss|
        ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, "runaway recursion") { compile(scss) }
        ex.line.should be > 0
      end
    end

    it "refuses a value that doubles in a loop" do
      {"$s: $s + $s", "$s: $s, $s", "$s: \#{$s}\#{$s}"}.each do |step|
        expect_raises(Hwaro::Assets::Sass::SyntaxError, "too large") do
          compile("$s: \"abcdefgh\"; @for $i from 1 through 60 { #{step} !global; } a { b: $s; }")
        end
      end
    end

    it "resolves a long chain of extends without trying every pair" do
      scss = String.build do |io|
        400.times { |i| io << ".a" << i << "{@extend .a" << i + 1 << ";x:y}" }
        io << ".a400{x:y}"
      end
      css = within(6.seconds) { compile(scss) }
      css.should contain(".a400, .a399, .a398")
    end

    it "refuses extends that multiply the size of the stylesheet" do
      rules = String.build { |io| 100.times { |i| io << ".b .c" << i << "{x:y}" } }
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "@extend went through more than 30 MB") do
        compile("#{rules}.#{"l" * 400_000}{@extend .b;}")
      end
    end

    it "extends the arguments of a pseudo-class once each" do
      compile(".a:not(.b, .c){x:y} .d{@extend .b; @extend .c;}").should contain(".a:not(.b, .c, .d)")
    end
  end

  describe "minifiers" do
    it "does not overflow the stack on nested template literals" do
      source = "`${" * 66_667
      Hwaro::Utils::JsMinifier.minify(source).should contain("`${`${")
      Hwaro::Utils::JsMinifier.minify("x = `a${`b${ 1 }`}`;  // c\ny").should contain("`a${`b${ 1 }`}`")
    end

    it "reads unclosed CSS functions and custom properties once" do
      within(2.seconds) { Hwaro::Utils::CssMinifier.minify("url(" * 40_000) }.should contain("url(url(")
      within(2.seconds) { Hwaro::Utils::CssMinifier.minify("--a:{" * 40_000) }.should contain("--a:{--a:{")
      Hwaro::Utils::CssMinifier.minify("a { --x: { b: c; }; d: url( \"e f\" ) }").should eq(%(a{--x: { b: c; };d:url("e f")}))
    end

    it "reads unclosed XML markup once" do
      {"<", "<?", "<!--", "<![CDATA["}.each do |open|
        within(2.seconds) { Hwaro::Content::Processors::Xml.minify("<r>" + open * 50_000) }.should start_with("<r>")
      end
      Hwaro::Content::Processors::Xml.minify("<?a b?>\n<r>\n  <c/>\n  <d>e</d>\n</r>").should eq("<?a b?><r><c/><d>e</d></r>")
    end
  end

  describe "paths and includes" do
    it "does not list the parents of a path no system can hold" do
      deep = "a/" * 20_000
      {"path = \"#{deep}\"", "aliases = [\"/#{deep}\"]"}.each do |line|
        before = GC.stats.total_bytes
        expect_raises(Hwaro::HwaroError, "Unable to create directory") do
          build_site(BASIC_CONFIG, {"p.md" => "+++\ntitle = \"p\"\n#{line}\n+++\nx\n"}, {"page.html" => "{{ content }}"}) { }
        end
        (GC.stats.total_bytes - before).should be < 100_000_000
      end
    end

    it "stops includes that multiply a small file" do
      {"include_md" => "data/b.txt", "include_code" => "data/c.txt"}.each do |call, file|
        expect_raises(Hwaro::HwaroError, "includes bring more than 20 MB into the page") do
          build_site(BASIC_CONFIG,
            {"p.md" => "+++\ntitle = \"p\"\n+++\n" + "{{ #{call}(\"#{file}\") }}\n\n" * (call == "include_md" ? 30 : 600)},
            {"page.html" => "{{ content }}"},
            data_files: {"b.txt" => "{{ include_md(\"data/c.txt\") }}\n\n" * 30, "c.txt" => "word word\n" * 4_000}) { }
        end
      end
    end
  end

  describe "images and fonts" do
    it "refuses a top-down BMP that claims more pixels than it holds" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.bmp")
        File.write(path, bmp(26_000, -26_000))
        Hwaro::Content::Processors::ImageProcessor.implausible_size?(path).should be_true
        File.write(path, bmp(4, -4) + Bytes.new(48))
        Hwaro::Content::Processors::ImageProcessor.implausible_size?(path).should be_false
      end
    end

    it "never publishes old memory for a JPEG without picture data" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "a.jpg")
        File.write(path, jpeg_without_scan(400_u16))
        # What the decoder is about to allocate, left dirty.
        blocks = [160_000, 160_015, 480_000, 480_001, 640_000].flat_map { |size| Array.new(8) { LibC.malloc(size).as(UInt8*).tap(&.fill(size, 0xab_u8)) } }
        blocks.each { |block| LibC.free(block.as(Void*)) }
        width = height = channels = 0
        pixels = LibStb.stbi_load(path, pointerof(width), pointerof(height), pointerof(channels), 0)
        unless pixels.null?
          Slice.new(pixels, width * height * channels).each_slice(channels).to_set.size.should eq(1)
          LibStb.stbi_image_free(pixels.as(Void*))
        end
      end
    end

    it "falls back to the bundled fonts when a font file is malformed" do
      font = ResourceLimitsOG::BUNDLED_FONT_BOLD.to_slice
      far = font.dup
      # Every table past the end of the file.
      (far[4].to_i * 256 + far[5]).times { |i| far[12 + 16 * i + 8] = 0x7f_u8 }
      {"ttcf\0\1\0\0\0\0\0\1\x7f\xff\xff\xff".to_slice, far, font[0, 300], "OTTO".to_slice, Bytes.empty}.each do |data|
        Dir.mktmpdir do |dir|
          path = File.join(dir, "f.ttf")
          File.write(path, data)
          log = with_captured_log { ResourceLimitsOG.load_fonts(path).should_not be_nil }
          log.should contain("Using bundled fonts")
        end
      end
    end

    it "gives up on kerning tables that repeat one table" do
      font = ResourceLimitsOG::BUNDLED_FONT_BOLD.to_slice
      count = 32_000_u16
      gpos = IO::Memory.new
      {1_u16, 0_u16, 0_u16, 0_u16, 10_u16, count}.each { |v| gpos.write_bytes(v, IO::ByteFormat::BigEndian) }
      count.times { gpos.write_bytes(2_u16 + 2_u16 * count, IO::ByteFormat::BigEndian) }
      {2_u16, 0_u16, count}.each { |v| gpos.write_bytes(v, IO::ByteFormat::BigEndian) }
      count.times { gpos.write_bytes(6_u16 + 2_u16 * count, IO::ByteFormat::BigEndian) }
      {1_u16, 4_u16, 1_u16, 0xffff_u16}.each { |v| gpos.write_bytes(v, IO::ByteFormat::BigEndian) }
      gpos.write Bytes.new(131_070, 0xff_u8)
      data = Bytes.new(font.size + gpos.size)
      font.copy_to(data)
      gpos.to_slice.copy_to(data + font.size)
      entry = 12 + 16 * (0...(font[4].to_i * 256 + font[5])).find! { |i| String.new(font[12 + 16 * i, 4]) == "GPOS" }
      IO::ByteFormat::BigEndian.encode(font.size.to_u32, data[entry + 8, 4])
      IO::ByteFormat::BigEndian.encode(gpos.size.to_u32, data[entry + 12, 4])
      Dir.mktmpdir do |dir|
        path = File.join(dir, "f.ttf")
        File.write(path, data)
        context = ResourceLimitsOG.load_fonts(path).not_nil!
        within(5.seconds) { ResourceLimitsOG.chain_measure(context.display, 60_f32, "Hello") }.should be > 100
      end
    end

    it "draws the rest of a text when one glyph is unusable" do
      font = ResourceLimitsOG::BUNDLED_FONT_BOLD.to_slice.dup
      # Compound glyphs whose parts name the glyph itself recursed for ever.
      Dir.mktmpdir do |dir|
        path = File.join(dir, "f.ttf")
        table = ->(tag : String) do
          entry = 12 + 16 * (0...(font[4].to_i * 256 + font[5])).find! { |i| String.new(font[12 + 16 * i, 4]) == tag }
          IO::ByteFormat::BigEndian.decode(UInt32, font[entry + 8, 4]).to_i
        end
        glyf, loca = table.call("glyf"), table.call("loca")
        long = font[table.call("head") + 51] == 1
        glyphs = IO::ByteFormat::BigEndian.decode(UInt16, font[table.call("maxp") + 4, 2]).to_i
        glyphs.times do |i|
          at = glyf + (long ? IO::ByteFormat::BigEndian.decode(UInt32, font[loca + i * 4, 4]).to_i : IO::ByteFormat::BigEndian.decode(UInt16, font[loca + i * 2, 2]).to_i * 2)
          next unless font[at]? == 0xff_u8
          IO::ByteFormat::BigEndian.encode(i.to_u16, font[at + 12, 2])
        end
        File.write(path, font)
        context = ResourceLimitsOG.load_fonts(path).not_nil!
        pixels = Bytes.new(ResourceLimitsOG::WIDTH * ResourceLimitsOG::HEIGHT * 4)
        width = ResourceLimitsOG.chain_measure(context.display, 60_f32, "AéïöB")
        ResourceLimitsOG.chain_render(context.display, pixels.to_unsafe, 10_f32, 10_f32, 60_f32, "AéïöB", 0xffffff_u32, 1_f32).should be_close(10 + width, 0.5)
        pixels.any?(&.> 0).should be_true
      end
    end
  end
end
