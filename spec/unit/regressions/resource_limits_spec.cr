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
  cpu_time { value = yield }.should be < span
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

class Hwaro::Assets::Sass::Evaluator
  getter ticks : Int64
  setter imports, started
end

describe "resource limits on untrusted input", tags: "resource" do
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
      {"\\``", "``\\`", "<?", "x <?\n", "<![CDATA[", "<!A x", "[a](`"}.each do |open|
        within(2.seconds) { html("x " + open * 20_000) }.should start_with("<p>x ")
      end
      html("`` a ` b `` ` c").should eq("<p><code>a ` b</code> ` c</p>\n")
      html("\\`` a ` b").should eq("<p>`<code>a</code> b</p>\n")
      # CommonMark allows a processing instruction to cross a soft break.
      # The first ?> closes it. Subsequent unmatched openers stay literal.
      html("x <?a\nb?> <?c?> <?d <![CDATA[e]]> <![CDATA[f").should eq("<p>x <?a\nb?> <?c?> &lt;?d <![CDATA[e]]> &lt;![CDATA[f</p>\n")
    end

    it "searches for the end of code spans, comments and TeX once per page" do
      markup = "title = \"T\"\nbase_url = \"http://localhost\"\n[markdown]\nmath = true\nfootnotes = true\nstrikethrough = true\nwikilinks = true\n"
      pages = {} of String => String
      {"\\``", "``\\`", "\\` ``", "<!--", "\\(", "\\"}.each_with_index do |open, i|
        run = open * (100_000 // open.bytesize)
        {"[[a]] {{ x }} #{run}", "| a | b |\n|---|---|\n| [[a]] #{run} | y |", "[[a]][^1]\n\n[^1]: x #{run}"}.each_with_index do |body, k|
          pages["p#{i}#{k}.md"] = "+++\ntitle = \"p\"\n+++\n#{body}\n"
        end
      end
      within(20.seconds) { build_site(markup, pages, {"page.html" => "{{ content }}"}) { Dir.glob("public/p*/index.html").size } }.should eq(pages.size)
    end

    it "matches smart quotes across thousands of open delimiters" do
      within(2.seconds) { html(%(">**a +) * 14_000, smart: true) }.should contain("**a +")
      within(2.seconds) { html(%('a" *b) * 14_000, smart: true) }.should contain("*b")
      html(%("a" 'b' *"c"* **"d** e"), smart: true).should eq("<p>“a” ‘b’ <em>“c”</em> <strong>“d</strong> e”</p>\n")
    end
  end

  describe "Sass" do
    it "refuses a mixin or function that calls itself twice" do
      mixin = "@mixin m($n) { @if $n > 0 { @include m($n - 1); @include m($n - 1); } }\na { @include m(7); }"
      function = "@function f($n) { @if $n > 0 { @return f($n - 1) + f($n - 1); } @return 1; }\na { b: f(7); }"
      {mixin, function}.each do |scss|
        # The binary call tree has 2**8 - 1 calls. Count both branches.
        Hwaro::Assets::Sass::Evaluator.evaluate_with_budget(scss, calls: 255)
        ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, "500000 calls") do
          Hwaro::Assets::Sass::Evaluator.evaluate_with_budget(scss, calls: 254)
        end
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

    it "reads long values with characters outside ASCII once" do
      css = within(3.seconds) { compile("$a: é; @for $i from 1 through 3000 { $a: $a + x; } a { b: $a; c: é #{"x " * 20_000}; }") }
      css.should contain("b: é#{"x" * 3000};")
      compile("$é: 3é; a { b: $é * 2; c: \"ü#{"\#{1 + 1}"}ö\" + é; d: map.get((ä: 1px), ä); }".sub("map.get", "map-get"))
        .should contain(%(b: 6é;\n  c: "ü2öé";\n  d: 1px;))
    end

    it "decides once whether a chain of slashes divides" do
      within(3.seconds) { compile("a { b: #{"1/" * 1_900}1; c: #{"x + " * 1_900}x; }") }.should contain("1/1/1")
      compile("$n: 6px; a { b: $n/2/3; c: 6px/2/3; d: (6px/2)/3; e: x + 1px + 2px; f: 1px + 2px + x; }")
        .should contain("b: 1px;\n  c: 6px/2/3;\n  d: 1px;\n  e: x1px2px;\n  f: 3pxx;")
    end

    # Evaluating the tree of a chain recurses once per operator.
    it "does not overflow the stack on a chain of operators" do
      {"1 + ", "1/", "$n * "}.each do |link|
        with_captured_log { compile("$n: 2; a { b: #{link * 60_000}1; }") }.should contain("chains more than 2000 operators")
      end
      {"true and ", "1 == ", "1 + "}.each do |link|
        expect_raises(Hwaro::Assets::Sass::SyntaxError, "chains more than 2000 operators") { compile("@if #{link * 60_000}1 { a { b: c; } }") }
      end
      compile("a { b: #{(["1 + 1"] * 5_000).join(", ")}; }").should contain("b: 2, 2, 2")
    end

    it "lets a stylesheet read a large map of tokens thousands of times" do
      tokens = String.build { |io| 400.times { |i| io << "'color-" << i << "': #" << (i + 100_000).to_s(16).rjust(6, '0') << ", " } }
      (tokens.bytesize.to_i64 * 100_000).should be < Hwaro::Assets::Sass::Evaluator::MAX_READ_BYTES
      # One that builds the map in a loop assigns it once per token.
      (100_i64 * 8_000 * 8_000 // 2).should be < Hwaro::Assets::Sass::Evaluator::MAX_ASSIGNED_BYTES
      compile("$t: (#{tokens}); @for $i from 1 through 20 { .a\#{$i} { b: map-get($t, 'color-\#{$i}'); } }").should contain(".a20")
    end

    # Loops and calls were counted, but not what each of them holds.
    it "limits what loops, imports and nested media queries add up to" do
      evaluator_class = Hwaro::Assets::Sass::Evaluator
      output_error = "writes more than 300 MB"
      within(10.seconds) do
        # Enough room for the loop overhead, but not the repeated text.
        comments = "@for $i from 1 through 100 {\n  /* #{"x" * 5_000} */ }"
        expect_raises(Hwaro::Assets::Sass::SyntaxError, output_error) do
          evaluator_class.evaluate_with_budget(comments, output_bytes: 1_000_000)
        end.line.should eq(2)
        media = "#{(1..8_000).join(",") { |i| ".a#{i}" }} { @for $i from 1 through 10 { @media (x) { b: c } } }"
        expect_raises(Hwaro::Assets::Sass::SyntaxError, output_error) do
          evaluator_class.evaluate_with_budget(media, output_bytes: 1_000_000)
        end
        expect_raises(Hwaro::Assets::Sass::SyntaxError, "combine to more than 8192 queries") do
          compile("#{"@media (a), (b) {" * 20}x { c: d }#{"}" * 20}")
        end
        condition = "@for $i from 1 through 100 { @if str-length(\"#{"x" * 50_000}\") == 1 { a { b: c } } }"
        expect_raises(Hwaro::Assets::Sass::SyntaxError, "too many steps") do
          evaluator_class.evaluate_with_budget(condition, steps: 100_000)
        end
      end
      compile("@media (a), (b) { @media (c), (d) { x { e: f } } }").should contain("@media (a) and (c), (a) and (d), (b) and (c), (b) and (d) {")
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "_a.scss"), "x { y: $z }")
        importer = Hwaro::Assets::Sass::Importer.new(dir)
        sheet = Hwaro::Assets::Sass::Parser.parse("$z: 1; @import 'a'; $z: 2; @import 'a';", "s.scss")
        Hwaro::Assets::Sass::Evaluator.new(importer, "s.scss").evaluate(sheet).size.should eq(2)
        evaluator = Hwaro::Assets::Sass::Evaluator.new(importer, "s.scss")
        evaluator.imports = Hwaro::Assets::Sass::Evaluator::MAX_IMPORTS - 1
        expect_raises(Hwaro::Assets::Sass::SyntaxError, "exceeded 100000 @imports") { evaluator.evaluate(sheet) }
      end
    end

    it "refuses recursion that only adds up to a deep one" do
      error = "nested too deeply (runaway recursion?)"
      chain = " + 1" * 200
      blocks = ->(depth : Int32, body : String) { "#{"@if true {" * depth}#{body}#{"}" * depth}" }
      {
        "@function f($n) { @if $n > 0 { @return f($n - 1)#{chain}; } @return 0; } a { b: f(90); }",
        "@function f($n) { @if $n > 0 { @return \"\#{\#{\#{#{"(" * 60}f($n - 1)#{")" * 60}}}}\"; } @return 0; } a { b: f(90); }",
        "@mixin m($n) { @if $n > 0 { #{blocks.call(200, "@include m($n - 1);")} } } @include m(90);",
        "@mixin m($n) { @if $n > 0 { #{blocks.call(100, "@include m($n - 1) { #{blocks.call(100, "@content;")} }")} } @content; } @include m(90) { a { b: c; } }",
      }.each do |scss|
        expect_raises(Hwaro::Assets::Sass::SyntaxError, error) { compile(scss) }
      end
      compile("@function f($n) { @if $n > 0 { @return 1 + f($n - 1); } @return 0; } a { b: f(90); }").should contain("b: 90;")
      compile("a { b: 1#{" + 1" * 1_900}; }").should contain("b: 1901;")
    end

    # On Windows the exception ran out of stack on its way up.
    it "survives an error at the bottom of a deep expression, and what follows it" do
      failing = "a { b: (1px + 1s)#{" + 1" * 1_900}; }"
      deep = "a { b: 1#{" + 1" * 1_900}; }"
      compile("#{failing}\n#{failing}\n#{deep}").should contain("b: 1901;")
      nested = "@function f($n) { @if $n > 0 { @return f($n - 1)#{" + 1" * 20}; } @return #{"(" * 600}1#{")" * 600}; }"
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "nesting exceeds 512 levels") { compile("#{nested} $x: 0; @if f(90) > 0 { a { b: c; } }") }
    end

    it "refuses selectors and values that multiply before building them" do
      error = "too large, over 16 MB"
      list = (0...3_000).join(",") { |i| ".class-name-#{i}" }
      {
        ".a { #{"& " * 1_500} { #{"& " * 1_500} { #{"& " * 1_500} { b: c; } } } }",
        "#{(0...10).join(",") { |i| ".a#{i}" }} { #{":is(& " * 10}#{")" * 10} { b: c; } }",
        "$l: \"#{list}\"; a { b: selector-nest($l, $l); }",
        "$l: \"#{list}\"; a { b: selector-append($l, $l); }",
        "$l: \"#{list}\"; a { b: selector-unify($l, $l); }",
        "$l: \"#{list}\"; a { b: selector-replace($l, \".class-name-1\", $l); c: selector-replace(\".a .a .a\", \".a\", $l); }",
        "$s: \"#{"x" * 60_000}\"; a { b: \"#{"\#{$s}" * 400}\"; }",
        "$s: \"#{"x" * 60_000}\"; a { b: #{"\#{$s}" * 400}; }",
        "$s: #{"x" * 9_000_000}; a { b: $s + $s; }",
      }.each do |scss|
        expect_raises(Hwaro::Assets::Sass::SyntaxError, error) { within(5.seconds) { compile(scss) } }
      end
      compile("a { b: selector-nest(\".x, .y\", \"&:hover, .z\"); }").should contain("b: .x:hover, .x .z, .y:hover, .y .z;")
    end

    it "counts the indentation of nested at-rules as output" do
      nested = "#{"@supports (a:b) {" * 200}@include m($n - 1);#{"}" * 200}"
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "writes more than 300 MB") do
        compile("@mixin m($n) { @if $n > 0 { #{nested} } @else { @for $i from 1 through 100000 { a { b: c; } } } } @include m(8);")
      end
    end

    it "limits the time and memory of one stylesheet" do
      sheet = Hwaro::Assets::Sass::Parser.parse("a {\n  b: #{"x" * 400_000}; }", "s.scss")
      evaluator = Hwaro::Assets::Sass::Evaluator.new(Hwaro::Assets::Sass::Importer.new(Dir.current), "s.scss")
      evaluator.started = Time.instant - 1.hour
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "more than 5 minutes") { evaluator.evaluate(sheet) }

      # Values read back from storage, and keys compared with one another.
      {"$l: #{"a " * 6_000}; a { b: length($l $l $l); }" => 18_000, "$m: (#{(0...2_000).join(", ") { |i| "#{i}: 1" }});" => 100_000}.each do |text, work|
        evaluator = Hwaro::Assets::Sass::Evaluator.new(Hwaro::Assets::Sass::Importer.new(Dir.current), "s.scss")
        evaluator.evaluate(Hwaro::Assets::Sass::Parser.parse(text, "s.scss"))
        evaluator.ticks.should be > work
      end
    end

    it "counts work that no statement of its own causes" do
      {
        "@use \"sass:map\"; $k: (); @for $i from 1 through 1000 { $k: append($k, 1); } $m: map.set((), join($k, 1 2)...);"                                                                        => "lists and maps are nested too deeply",
        "@use \"sass:map\"; $k: 1 #{"1 " * 60_000}; a { b: map.get(map.set((), $k...), 1); }"                                                                                                     => "lists and maps are nested too deeply",
        "@function f($n) { @if $n > 90 { @return 1px; } @return calc(f($n + 1)#{" + 1px" * 1_000}); } a { b: f(1); }"                                                                             => "nested too deeply",
        "@function f($n) { @if $n > 90 { @return 1px; } @return #{"calc(1px + " * 200}f($n + 1)#{")" * 200}; } a { b: f(1); }"                                                                    => "nested too deeply",
        "$s: #{"x" * 4_000}; $t: \"#{"\#{$s}" * 6_000}\";"                                                                                                                                        => "too large, over 16 MB",
        "@mixin m($n) { @if $n > 0 { @supports (a: b) { @include m($n - 1); } } @else { @for $i from 1 through 100 { #{(0...8_000).join(",\n") { |i| ".a#{i}" }} { b: c; } } } } @include m(90);" => "more than 300 MB of CSS",
      }.each do |scss, error|
        within(10.seconds) { expect_raises(Hwaro::Assets::Sass::SyntaxError, error) { compile(scss) } }
      end
    end

    it "takes time in proportion to nested values and characters outside ASCII" do
      within(20.seconds) do
        compile("a { b: #{"[" * 60}1 + 1#{"]" * 60}; }").should contain("b: #{"[" * 60}2#{"]" * 60};")
        compile("a { b: \#{#{"[" * 60}\"x\" null#{"]" * 60}}; }").should contain("b: #{"[" * 60}x#{"]" * 60};")
        compile("$s: \".a \"; @for $i from 1 through 16 { $s: $s + $s; } a { b: length(selector-parse(\"é \" + $s)); }").should contain("b: 1;")
        compile("$m: (#{(0...20_000).join(", ") { |i| "k#{i}: 1" }}); a { b: $m == $m; }").should contain("b: true;")
        compile("a { b: #{"calc(" * 20_000}1#{")" * 20_000}; }").should contain("b: calc(")
      end
    end

    it "names the statement at fault after a call into another file" do
      files = {
        "s.scss"  => "@import 'f';\n$s: #{"x" * 9_000_000};\na {\n  b: f(1) + $s + $s; }",
        "_f.scss" => "#{"\n" * 50}@function f($x) {\n  @return $x;\n}",
      }
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "too large") { compile_with(files, "s.scss") }.line.should eq(4)
    end

    it "prints only so many messages" do
      log = with_captured_log { compile("@for $i from 1 through 3000 { @warn \"#{"x" * 1_000}\"; } a { b: c; }").should contain("b: c") }
      log.bytesize.should be < 1_500_000
      log.scan("the rest are not shown").size.should eq(1)
      log = with_captured_log { compile("@use \"sass:math\"; $s: #{"x" * 3_000}; @for $i from 1 through 2000 { $x: math.div($s, 1); } a { b: c; }") }
      log.bytesize.should be < 1_500_000
      log.scan("the rest are not shown").size.should eq(1)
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
      expect_raises(Hwaro::Assets::Sass::SyntaxError, "@extend went through more than 100 MB") do
        Hwaro::Assets::Sass::Evaluator.evaluate_with_budget("#{rules}.#{"l" * 1_200}{@extend .b;}", extend_bytes: 100_000)
      end
    end

    it "stops looking for a target in deeply nested pseudo-classes" do
      nested = ->(depth : Int32) { "#{":not(" * depth}.x#{")" * depth}{b:c} .x{d:e} .y{@extend .x}" }
      within(3.seconds) { compile(nested.call(2_000)) }.should contain(".x, .y")
      compile(nested.call(3)).should contain(":not(:not(:not(.x))), :not(:not(:not(.x)), :not(:not(.x), :not(.x, .y))) {")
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
      # Keep 40 KB per inclusion and the same fan-out. Long lines cross
      # the byte limit without allocating millions of tiny line strings.
      {"include_md" => "data/b.txt", "include_code" => "data/c.txt"}.each do |call, file|
        expect_raises(Hwaro::HwaroError, "includes bring more than 20 MB into the page") do
          build_site(BASIC_CONFIG,
            {"p.md" => "+++\ntitle = \"p\"\n+++\n" + "{{ #{call}(\"#{file}\") }}\n\n" * (call == "include_md" ? 30 : 600)},
            {"page.html" => "{{ content }}"},
            data_files: {"b.txt" => "{{ include_md(\"data/c.txt\") }}\n\n" * 30, "c.txt" => ("x" * 999 + "\n") * 40}) { }
        end
      end
    end
  end

  it "counts the lines an include brings in, with what is put in front of them" do
    # The full files still exceed 20 MB across 60 reads. Only the first
    # 65 lines can be selected, so keep the rest as a single long line.
    source = {"big.c" => "line of code\n" * 65 + "x" * 400_000, "s.txt" => "x\n" * 30_000}
    calls = (1..60).join('\n') { |i| "{{ include_code(\"data/big.c\", lines=\"#{i}-#{i + 5}\") }}\n" }
    build_site(BASIC_CONFIG, {"p.md" => "+++\ntitle = \"p\"\n+++\n#{calls}"}, {"page.html" => "{{ content }}"}, data_files: source) do
      File.read("public/p/index.html").scan("<pre").size.should eq(60)
    end
    expect_raises(Hwaro::HwaroError, "includes bring more than 20 MB into the page") do
      build_site(BASIC_CONFIG, {"p.md" => "+++\ntitle = \"p\"\n+++\n#{"> " * 500}{{ include_md(\"data/s.txt\") }}\n"}, {"page.html" => "{{ content }}"}, data_files: source) { }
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
