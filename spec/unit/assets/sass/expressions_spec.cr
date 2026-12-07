require "../../../spec_helper"
require "../../../../src/assets/sass"

describe "SassScript expressions in values" do
  # ===========================================================================
  # Arithmetic
  # ===========================================================================
  it "evaluates arithmetic on numbers with units" do
    css = compile(<<-SCSS)
      $base: 4px;
      .a { margin: $base * 2; padding: $base + 2px; top: 10px - $base; }
      SCSS
    css.should contain("margin: 8px;")
    css.should contain("padding: 6px;")
    css.should contain("top: 6px;")
  end

  it "evaluates arithmetic in variable declarations" do
    css = compile("$w: 100px;\n$half: $w * 0.5;\n.a { width: $half; }")
    css.should contain("width: 50px;")
  end

  it "formats computed floats like dart-sass" do
    css = compile(".a { width: 1px * 0.5; opacity: 0.1 + 0.2; }")
    css.should contain("width: 0.5px;")
    css.should contain("opacity: 0.3;")
  end

  it "supports modulo with spaces" do
    css = compile(".a { width: 7 % 3px; }")
    css.should contain("width: 1px;")
  end

  it "never treats / as division" do
    css = compile(".a { font: 12px/1.5 sans-serif; grid-area: 1 / 2 / 3 / 4; }")
    css.should contain("font: 12px/1.5 sans-serif;")
    css.should contain("grid-area: 1 / 2 / 3 / 4;")
  end

  it "concatenates strings with +" do
    css = compile(<<-SCSS)
      $name: "card";
      .a { content: $name + "-header"; }
      SCSS
    css.should contain(%q(content: "card-header";))
  end

  it "evaluates expressions in mixin arguments and parameter defaults" do
    css = compile(<<-SCSS)
      @mixin pad($x, $y: $x * 2) { padding: $y $x; }
      .a { @include pad(2px + 2px); }
      SCSS
    css.should contain("padding: 8px 4px;")
  end

  it "evaluates expressions inside interpolation" do
    css = compile(<<-'SCSS')
      $i: 3;
      .w-#{$i * 4} { width: #{$i * 4}px; }
      SCSS
    css.should contain(".w-12 {")
    css.should contain("width: 12px;")
  end

  it "omits declarations whose computed value is null" do
    css = compile(<<-SCSS)
      $on: false;
      .a { color: if($on, red, null); background: blue; }
      SCSS
    css.should_not contain("color")
    css.should contain("background: blue;")
  end

  # ===========================================================================
  # Lenient fallback — anything uncomputable keeps its verbatim text
  # ===========================================================================
  it "keeps unit-incompatible arithmetic verbatim instead of erroring" do
    css = compile("$a: 4px;\n.x { width: $a + 2em; }")
    css.should contain("width: 4px + 2em;")
  end

  it "passes through CSS math functions with viewport units" do
    css = compile(".a { width: min(100% - 10px, 20rem); height: max(10vh, 5em); }")
    css.should contain("width: min(100% - 10px, 20rem);")
    css.should contain("height: max(10vh, 5em);")
  end

  it "passes through calc/var/env/url spans untouched" do
    css = compile(<<-SCSS)
      .a {
        width: calc((100% - 10px) / 3);
        color: var(--x, #fff);
        padding: env(safe-area-inset-top);
        background: url(a+b.png);
      }
      SCSS
    css.should contain("width: calc((100% - 10px) / 3);")
    css.should contain("color: var(--x, #fff);")
    css.should contain("padding: env(safe-area-inset-top);")
    css.should contain("background: url(a+b.png);")
  end

  it "passes through unicode-range values" do
    css = compile("@font-face { font-family: X; src: url(x.woff2); unicode-range: U+0025-00FF; }")
    css.should contain("unicode-range: U+0025-00FF;")
  end

  it "passes through unknown functions while evaluating their arguments" do
    css = compile("$x: 20px;\n.a { transform: translate($x * 2, -50%); }")
    css.should contain("transform: translate(40px, -50%);")
  end

  it "does not evaluate and/or between plain idents" do
    css = compile(".a { font-family: Franklin and Marshall; }")
    css.should contain("font-family: Franklin and Marshall;")
  end

  it "keeps IE filter junk verbatim" do
    css = compile(".a { filter: progid:DXImageTransform.Microsoft.gradient(startColorstr='#aa000000'); }")
    css.should contain("progid:DXImageTransform.Microsoft.gradient(startColorstr='#aa000000')")
  end

  it "treats space-separated negatives as lists, spaced minus as subtraction" do
    css = compile("$x: 10px;\n.a { margin: $x -5px; top: $x - 5px; }")
    css.should contain("margin: 10px -5px;")
    css.should contain("top: 5px;")
  end

  # ===========================================================================
  # At-rule prelude feature values
  # ===========================================================================
  it "evaluates expressions in media-feature values" do
    css = compile(<<-SCSS)
      $bp: (md: 768px);
      $w: 700px;
      .a {
        @media (min-width: map-get($bp, md)) { color: red; }
        @media (max-width: $w - 1px) { color: blue; }
      }
      SCSS
    css.should contain("@media (min-width: 768px) {")
    css.should contain("@media (max-width: 699px) {")
  end

  it "keeps uncomputable prelude values verbatim" do
    css = compile("@media screen and (min-resolution: 2dppx), print { .a { color: red; } }")
    css.should contain("@media screen and (min-resolution: 2dppx), print {")
  end

  # ===========================================================================
  # Comparisons & equality feed @if (values stay strings elsewhere)
  # ===========================================================================
  it "compares quoted and unquoted strings as equal" do
    css = compile(<<-SCSS)
      $theme: "dark";
      .a { @if $theme == dark { color: white; } }
      SCSS
    css.should contain("color: white;")
  end

  it "compares numbers with compatible units" do
    css = compile(".a { @if 1px < 2px and 3 >= 3 { width: ok; } }")
    css.should contain("width: ok;")
  end

  it "errors on incompatible-unit comparison in strict contexts" do
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /incompatible units/) do
      compile(".a { @if 1px < 2em { width: no; } }")
    end
  end
end

describe "Sass grouping parentheses" do
  # Grouping parens are Sass syntax with no meaning in CSS. The lenient
  # verbatim fallback only kicks in when nothing "computes", and a paren
  # around a bare literal or a slash/space list computes nothing — so the
  # parens were emitted into the stylesheet as part of the declaration
  # value, which no browser accepts.
  it "divides a parenthesized slash expression" do
    # Parens force `/` division (classic Sass rule, dart-sass parity).
    css = Hwaro::Assets::Sass.compile("a { width: (10px / 2); }")
    css.should contain("width: 5px;")
    css.should_not contain("(10px")
  end

  it "does not leak parentheses around a space list" do
    css = Hwaro::Assets::Sass.compile("a { margin: (1px 2px); }")
    css.should contain("margin: 1px 2px;")
    css.should_not contain("(1px")
  end

  it "does not leak parentheses around a bare literal" do
    css = Hwaro::Assets::Sass.compile("a { width: (10px); }")
    css.should contain("width: 10px;")
    css.should_not contain("(10px)")
  end

  it "still evaluates arithmetic inside parentheses" do
    css = Hwaro::Assets::Sass.compile("a { width: (1px + 2px) * 2; }")
    css.should contain("width: 6px;")
  end

  it "leaves genuine CSS function calls untouched" do
    css = Hwaro::Assets::Sass.compile("a { width: calc(100% - 10px); background: url(a.png); }")
    css.should contain("calc(100% - 10px)")
    css.should contain("url(a.png)")
  end

  it "resolves explicit Sass functions inside CSS calculations" do
    css = compile(<<-SCSS)
      @use "sass:math";
      $gutter: 6px;
      @function double($n) { @return $n * 2; }
      .a {
        width: calc(100% - math.div(6px, 2));
        height: calc(100% - math.div($gutter, 2));
        padding: calc(1px + double(2px));
        margin: calc(var(--space) + math.div($gutter, 2));
        inset: calc(100% - calc(math.div(6px, 2)));
        font: calc(math.div(32px, 2))/1.5 system-ui;
      }
      SCSS
    css.should contain("width: calc(100% - 3px);")
    css.should contain("height: calc(100% - 3px);")
    css.should contain("padding: 5px;")
    css.should contain("margin: calc(var(--space) + 3px);")
    css.should contain("inset: calc(100% - 3px);")
    css.should match(%r{font: 16px\s*/\s*1\.5 system-ui;})
  end

  it "resolves Sass calls in CSS feature checks while preserving the calculation" do
    css = compile(<<-SCSS)
      @use "sass:math";
      @supports (width: calc(1px + math.div(6px, 2))) {
        .a { color: red; }
      }
      SCSS
    css.should contain("@supports (width: calc(1px + 3px))")
  end

  # The expression parser is recursive descent, so one nesting level costs one
  # native stack frame: a generated or corrupted stylesheet with a few thousand
  # nested parens used to take the whole build down with SIGSEGV. The depth cap
  # demotes it to an ordinary unparsable expression, which the lenient value
  # path already handles by emitting the text verbatim.
  it "caps nesting depth instead of overflowing the native stack" do
    depth = 2000
    css = Hwaro::Assets::Sass.compile("a { width: #{"(" * depth}1#{")" * depth}; }")
    css.should contain("width: (((")
    css.should_not contain("width: 1;")
  end

  it "still evaluates nesting far below the cap" do
    depth = 100
    css = Hwaro::Assets::Sass.compile("a { width: #{"(" * depth}1px + 1px#{")" * depth}; }")
    css.should contain("width: 2px;")
  end
end

private def capture_warnings(&) : String
  io = IO::Memory.new
  previous = Hwaro::Logger.io
  Hwaro::Logger.io = io
  begin
    yield
  ensure
    Hwaro::Logger.io = previous
  end
  io.to_s
end

describe "Sass namespaced-reference failures" do
  it "warns when a namespaced call falls back to literal text" do
    warnings = capture_warnings do
      Hwaro::Assets::Sass.compile("a { width: math.div(10px, 2); }").should contain("math.div(10px, 2)")
    end
    warnings.should contain("no module namespace")
    warnings.should contain("not valid CSS")
  end

  it "warns when a namespaced call fails inside the function" do
    warnings = capture_warnings do
      Hwaro::Assets::Sass.compile(%(@use "sass:math";\na { width: math.div(1px, 0); }))
    end
    warnings.should contain("division by zero")
  end

  it "reports the failing location" do
    warnings = capture_warnings do
      Hwaro::Assets::Sass.compile("a {\n  width: math.div(10px, 2);\n}", "css/x.scss")
    end
    warnings.should contain("css/x.scss:2:")
  end

  it "stays silent for unknown plain CSS functions" do
    warnings = capture_warnings do
      Hwaro::Assets::Sass.compile("a { background: -webkit-linear-gradient(red, blue); }")
    end
    warnings.should_not contain("not valid CSS")
  end

  it "stays silent for the IE progid filter" do
    warnings = capture_warnings do
      Hwaro::Assets::Sass.compile(%(a { filter: progid:DXImageTransform.Microsoft.gradient(startColorstr='#fff'); }))
    end
    warnings.should_not contain("not valid CSS")
  end

  it "reads a CSS-escaped identifier as a map value (Font Awesome icon map)" do
    css = compile(<<-'SCSS')
      $v0: \30;
      $icons: ("0": $v0, "a": \f63f);
      @each $name, $icon in $icons { .fa-#{$name} { content: "#{$icon}"; } }
      .x { n: length($icons); v: map-get($icons, "a"); }
      SCSS
    css.should contain(%(.fa-0 {\n  content: "\\30";))
    css.should contain(%(.fa-a {\n  content: "\\f63f";))
    css.should contain("n: 2;")
    css.should contain("v: \\f63f;")
  end

  it "keeps full precision in variables between evaluations" do
    css = compile(<<-'SCSS')
      @function tiny() { $x: 1; @for $i from 1 through 12 { $x: $x * 0.1; } @return $x * 1000000000000; }
      $t: 0.1 + 0.2;
      .a { w: tiny() * 1px; v: $t; t: $t == 0.3; m: $t * 10; i: "#{$t}"; }
      SCSS
    css.should contain("w: 1px;")
    css.should contain("v: 0.3;")
    css.should contain("t: true;")
    css.should contain("m: 3;")
    css.should contain(%(i: "0.3";))
  end

  it "evaluates a user function whose name ends in calc" do
    css = compile(<<-SCSS)
      @function rem-calc($v) { @return $v * 2; }
      .a { w: rem-calc(2px); x: -webkit-calc(1px + 2px); y: calc(100% - 2px); }
      SCSS
    css.should contain("w: 4px;")
    css.should contain("x: -webkit-calc(1px + 2px);")
    css.should contain("y: calc(100% - 2px);")
  end
end

describe "Sass map literal duplicate keys" do
  rejected = ->(keys : Array(String)) do
    begin
      compile("$m: (#{keys.map_with_index { |key, i| "#{key}: #{i}" }.join(", ")}); x { y: length($m); }")
      false
    rescue ex : Hwaro::Assets::Sass::SyntaxError
      raise ex unless ex.message.to_s.includes?("Duplicate key")
      true
    end
  end

  # String keys are looked up by their decoded text instead of compared
  # with every earlier key, so the answer must stay the pairwise one: a
  # key is a duplicate when an earlier key `eq?`s it.
  it "rejects exactly the maps in which an earlier key equals a later one" do
    pool = ["a", %("a"), "'a'", "b", %("b c"), %("\\e900"), %("\\E900"), "\\61", "1", "1.0", "1px", "96px", "1in", "100%",
            "#fff", "#ffffff", "white", "red", "true", %("true"), "null", "(1 2)", "(1, 2)", "[1 2]"]
    values = pool.map { |key| Hwaro::Assets::Sass::Expr.coerce(key) }
    rng = Random.new(20261111)
    lists = pool.each_index.flat_map { |i| pool.each_index.map { |j| [i, j] } }.to_a
    1500.times { lists << Array.new(rng.rand(3..6)) { rng.rand(pool.size) } }
    duplicates = 0
    lists.each do |list|
      want = list.each_with_index.any? { |key, at| list.first(at).any? { |earlier| values[earlier].eq?(values[key]) } }
      duplicates += 1 if want
      rejected.call(list.map { |i| pool[i] }).should eq(want), list.map { |i| pool[i] }.inspect
    end
    duplicates.should be > 100
  end

  # Scaling, not a wall-clock constant: every reference to the variable
  # re-reads the map, and checking each key against all earlier ones made
  # that quadratic in the key count (~16x on a 4x map; linear is ~4x).
  it "reads a map of many string keys in linear time" do
    source = ->(count : Int32) { "$m: (#{Array.new(count) { |i| "k#{i}: #{i}" }.join(", ")}); x { y: map-get($m, k0); }" }
    best = ->(scss : String) { best_cpu_time { compile(scss).should contain("y: 0;") } }
    small = best.call(source.call(3000))
    large = best.call(source.call(12000))
    ratio = large / {small, 1.millisecond}.max
    ratio.should be < 9.0, "#{small.total_milliseconds.round}ms -> #{large.total_milliseconds.round}ms"
  end
end
