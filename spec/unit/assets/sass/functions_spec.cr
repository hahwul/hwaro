require "../../../spec_helper"
require "../../../../src/assets/sass"

describe "Sass functions with CSS names" do
  it "resolves a scoped function from a nested Sass import" do
    source = <<-SCSS
      .parent {
        @function local($value) { @return $value * 2; }
        @import "child";
      }
      @font-face { src: local("Example"); }
      SCSS
    css = compile_with({
      "_child.scss" => ".child { value: local(2px); }",
      "main.scss"   => source,
    }, "main.scss")
    css.should contain(".parent .child {\n  value: 4px;")
    css.should contain(%(src: local("Example");))
  end

  it "revisits CSS calls in a mixin after a Sass function of that name becomes visible" do
    css = compile(<<-SCSS)
      @mixin padding { padding: env(safe-area-inset-top, 3px); }
      .before { @include padding; }
      @function env($name, $value) { @return $value * 2; }
      .after { @include padding; }
      SCSS
    css.should contain(".before {\n  padding: env(safe-area-inset-top, 3px);")
    css.should contain(".after {\n  padding: 6px;")
  end

  it "calls a scoped calc inside SassScript and folds CSS calc outside it" do
    css = compile(<<-SCSS)
      .inner {
        @function calc($value) { @return $value + 4px; }
        @if calc(2px) == 6px { width: calc($value: 1px); }
      }
      .outer { width: calc(1px + 2px); }
      SCSS
    css.should eq(".inner {\n  width: 5px;\n}\n\n.outer {\n  width: 3px;\n}\n")
  end
end

describe "Sass functions" do
  it "returns an empty comma list when zipping zero inputs" do
    css = compile(<<-SCSS)
      @use "sass:list";
      .a { count: list.length(list.zip()); separator: list.separator(list.zip()); }
      SCSS
    css.should contain("count: 0;")
    css.should contain("separator: comma;")
  end

  it "honors an explicit separator on an empty or singleton list when joining" do
    css = compile(<<-SCSS)
      @use "sass:list";
      .a {
        first: list.join((a,), b);
        second: list.join(a, (b,));
        third: list.join(list.join((), (), $separator: slash), a b);
      }
      SCSS
    css.should contain("first: a, b;")
    css.should contain("second: a, b;")
    css.should contain("third: a / b;")
  end

  it "matches different spellings of a color in list and map operations" do
    css = compile(<<-SCSS)
      @use "sass:list";
      @use "sass:map";
      $palette: (white: 1, red: 2);
      .a {
        index: list.index((white, "red", red), #f00);
        quoted-index: list.index((red, "red"), "red");
        lookup: map.get($palette, #ff0000);
        replaced: map.get(map.set($palette, #f00, 3), red);
        removed: map.has-key(map.remove($palette, #fff), white);
      }
      SCSS
    css.should contain("index: 3;")
    css.should contain("quoted-index: 2;")
    css.should contain("lookup: 2;")
    css.should contain("replaced: 3;")
    css.should contain("removed: false;")
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /Duplicate key/) do
      compile("$palette: (white: 1, #fff: 2);")
    end
  end

  it "compares empty maps to empty lists in either order" do
    css = compile(<<-SCSS)
      @use "sass:map";
      $empty: map.remove((a: 1), a);
      .a {
        map-first: $empty == ();
        list-first: [] == $empty;
        lookup: map.get(((): 1), $empty);
        nonempty: (a: 1) == ();
      }
      SCSS
    css.should contain("map-first: true;")
    css.should contain("list-first: true;")
    css.should contain("lookup: 1;")
    css.should contain("nonempty: false;")
  end

  # ===========================================================================
  # @function / @return
  # ===========================================================================
  it "defines and calls a user function in a value" do
    css = compile(<<-SCSS)
      @function double($n) { @return $n * 2; }
      .a { width: double(21px); }
      SCSS
    css.should contain("width: 42px;")
  end

  it "supports defaults, keyword arguments, and control flow in bodies" do
    css = compile(<<-SCSS)
      @function spacing($step, $base: 4px) {
        @if $step == 0 { @return 0; }
        @return $base * $step;
      }
      .a { padding: spacing(3); margin: spacing($step: 0); gap: spacing(2, $base: 8px); }
      SCSS
    css.should contain("padding: 12px;")
    css.should contain("margin: 0;")
    css.should contain("gap: 16px;")
  end

  it "supports recursion" do
    css = compile(<<-SCSS)
      @function fib($n) {
        @if $n <= 2 { @return 1; }
        @return fib($n - 1) + fib($n - 2);
      }
      .a { order: fib(10); }
      SCSS
    css.should contain("order: 55;")
  end

  it "stops at an @return nested in loops, running nothing after it" do
    css = compile(<<-SCSS)
      @function fib($n) {
        @if $n <= 2 { @return 1; }
        @return fib($n - 1) + fib($n - 2);
      }
      @function first-big($list) {
        @each $n in $list {
          @for $i from 1 through 3 {
            @if $n * $i > 10 { @return $n * $i; }
          }
        }
        @error "unreachable";
      }
      @function countdown($n) {
        @while $n > 0 {
          @if $n == 3 { @return $n; }
          $n: $n - 1;
        }
        @error "unreachable";
      }
      @function down() {
        @for $i from 5 through 1 { @if $i == 4 { @return $i; } }
        @error "unreachable";
      }
      @function outer() {
        @each $x in 1 2 3 {
          $y: fib(5);
          @if $x == 2 { @return $y + $x; }
        }
        @error "unreachable";
      }
      .a { width: first-big(2 4 6); height: countdown(9); order: down(); z-index: outer(); }
      SCSS
    css.should contain("width: 12;")
    css.should contain("height: 3;")
    css.should contain("order: 4;")
    css.should contain("z-index: 7;")
  end

  it "supports variadic parameters via list functions" do
    css = compile(<<-SCSS)
      @function sum($nums...) {
        $total: 0;
        @each $n in $nums { $total: $total + $n; }
        @return $total;
      }
      .a { width: sum(1px, 2px, 3px); }
      SCSS
    css.should contain("width: 6px;")
  end

  it "errors when a function body emits CSS" do
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /may only contain/) do
      compile("@function bad() { .x { color: red; } @return 1; }\n.a { width: bad(); }")
    end
  end

  it "errors when a function never returns" do
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /finished without @return/) do
      compile("@function nope() { $x: 1; }\n.a { @if nope() { color: red; } }")
    end
  end

  it "errors on @return outside a function" do
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /within a @function/) do
      compile("@return 1;")
    end
  end

  it "guards runaway recursion" do
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /too much recursion/) do
      compile("@function loop($n) { @return loop($n); }\n.a { @if loop(1) { color: red; } }")
    end
  end

  # ===========================================================================
  # sass:math
  # ===========================================================================
  it "provides math.div and friends via @use \"sass:math\"" do
    css = compile(<<-SCSS)
      @use "sass:math";
      .a {
        width: math.div(100px, 4);
        flex: math.div(6px, 3px);
        top: math.percentage(math.div(1, 3));
        z-index: math.max(3, 7, 5);
        order: math.floor(2.9);
      }
      SCSS
    css.should contain("width: 25px;")
    css.should contain("flex: 2;")
    css.should contain("top: 33.3333333333%;")
    css.should contain("z-index: 7;")
    css.should contain("order: 2;")
  end

  it "exposes math module variables" do
    css = compile("@use \"sass:math\";\n.a { line-height: math.$e; }")
    css.should contain("line-height: 2.7182818285;")
  end

  it "supports as-alias and as-* for built-in modules" do
    css = compile(<<-SCSS)
      @use "sass:math" as m;
      .a { width: m.div(10px, 2); }
      SCSS
    css.should contain("width: 5px;")

    css2 = compile(<<-SCSS)
      @use "sass:math" as *;
      .a { width: div(10px, 2); }
      SCSS
    css2.should contain("width: 5px;")
  end

  it "errors on math.div without @use in strict contexts but passes through in values" do
    css = compile(".a { width: math.div(10px, 2); }")
    css.should contain("width: math.div(10px, 2);") # no @use "sass:math"
  end

  it "rejects unknown built-in modules" do
    expect_raises(Hwaro::Assets::Sass::SyntaxError, /unknown built-in module/) do
      compile(%q(@use "sass:no-such-module";))
    end
  end

  it "loads the sass:color module" do
    css = compile(%q(@use "sass:color"; .a { b: color.scale(#336699, $lightness: 20%); }))
    css.should contain("b: #4785c2;")
  end

  # ===========================================================================
  # Global built-ins
  # ===========================================================================
  it "provides if(), string, list, and map globals" do
    css = compile(<<-SCSS)
      $map: (primary: #336699, accent: #cc3333);
      $list: 4px 8px 16px;
      .a {
        color: map-get($map, primary);
        width: nth($list, 2);
        order: length($list);
        content: quote(hello);
        background: if(map-has-key($map, accent), map-get($map, accent), black);
      }
      SCSS
    css.should contain("color: #336699;")
    css.should contain("width: 8px;")
    css.should contain("order: 3;")
    css.should contain(%q(content: "hello";))
    css.should contain("background: #cc3333;")
  end

  it "provides string helpers" do
    css = compile(<<-SCSS)
      .a {
        content: to-upper-case("abc") + str-slice("hello", 2, 3);
        order: str-length("four");
      }
      SCSS
    css.should contain(%q(content: "ABCel";))
    css.should contain("order: 4;")
  end

  it "supports nth with negative indices and index()" do
    css = compile(<<-SCSS)
      $l: a, b, c;
      .x { order: index($l, b); grid-row: nth($l, -1); }
      SCSS
    css.should contain("order: 2;")
    css.should contain("grid-row: c;")
  end

  it "merges and removes map keys" do
    css = compile(<<-SCSS)
      $a: (x: 1, y: 2);
      $b: map-merge($a, (y: 3, z: 4));
      .m { order: map-get($b, y); flex: length(map-keys(map-remove($b, x))); }
      SCSS
    css.should contain("order: 3;")
    css.should contain("flex: 2;")
  end

  it "keeps CSS round()/min()/max() forms it can't evaluate" do
    css = compile(".a { width: round(up, 101px, 10px); height: min(5vw, 100px); }")
    css.should contain("width: round(up, 101px, 10px);")
    css.should contain("height: min(5vw, 100px);")
  end

  it "lets user functions shadow global built-ins" do
    css = compile(<<-SCSS)
      @function round($n) { @return 999; }
      .a { width: round(1.2); }
      SCSS
    css.should contain("width: 999;")
  end

  it "reports type-of and unit checks" do
    css = compile(<<-SCSS)
      .a { @if type-of(1px) == number and unitless(3) and unit(1rem) == "rem" { width: ok; } }
      SCSS
    css.should contain("width: ok;")
  end

  it "unquote() decodes single-character escapes like dart-sass" do
    css = compile(<<-'SCSS')
      $icon: \f102;
      .a { a: unquote("\"#{$icon}\""); b: unquote('it\'s'); c: unquote("a\\b"); d: unquote("a\:b"); e: unquote("\f101"); }
      SCSS
    css.should contain(%(a: "\\f102";))
    css.should contain("b: it's;")
    css.should contain("c: a\\b;")
    css.should contain("d: a:b;")
    css.should contain("e: \\f101;")
  end
end
