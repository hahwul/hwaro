require "../../../spec_helper"
require "../../../../src/assets/sass"

describe Hwaro::Assets::Sass do
  describe ".compile" do
    # =========================================================================
    # Variables & scoping
    # =========================================================================
    it "substitutes variables in values" do
      css = compile("$c: #336699;\n.a { color: $c; }")
      css.should contain("color: #336699;")
    end

    it "shadows outer variables in nested rules" do
      css = compile(<<-SCSS)
        $c: red;
        .outer {
          $c: blue;
          color: $c;
          .inner { color: $c; }
        }
        .after { color: $c; }
        SCSS
      css.should contain(".outer {\n  color: blue;")
      css.should contain(".outer .inner {\n  color: blue;")
      css.should contain(".after {\n  color: red;")
    end

    it "honors !default only when unset" do
      css = compile("$a: 1px;\n$a: 2px !default;\n$b: 3px !default;\n.x { margin: $a; padding: $b; }")
      css.should contain("margin: 1px;")
      css.should contain("padding: 3px;")
    end

    it "does not evaluate a default when a non-null value already exists" do
      css = compile(<<-SCSS)
        $a: false;
        $a: $missing !default;
        .x { $a: $missing !default; display: $a; }
        SCSS
      css.should contain("display: false;")
    end

    it "evaluates a default when the stored value is null" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /undefined variable.*missing/) do
        compile("$a: null; $a: $missing !default;")
      end
    end

    it "checks the visible value before writing a global default" do
      css = compile(<<-SCSS)
        $a: null;
        $b: 1px;
        .x {
          $a: false;
          $a: $missing !default !global;
          $b: null;
          $b: 2px !default !global;
        }
        .y { width: $a; height: $b; }
        SCSS
      css.should eq(".y {\n  height: 2px;\n}\n")
    end

    it "writes root scope with !global" do
      css = compile(<<-SCSS)
        $c: red;
        .a { $c: blue !global; }
        .b { color: $c; }
        SCSS
      css.should contain(".b {\n  color: blue;")
    end

    it "treats hyphens and underscores as equivalent in identifiers" do
      css = compile(<<-SCSS)
        $brand-color: #123;
        .a { color: $brand_color; }
        .b { color: $brand-color; }
        SCSS
      css.should contain(".a {\n  color: #123;")
      css.should contain(".b {\n  color: #123;")
    end

    it "errors on undefined variables with a location" do
      ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, /undefined variable: "\$missing"/) do
        compile(".a { color: $missing; }", path: "y.scss")
      end
      ex.path.should eq("y.scss")
      ex.line.should eq(1)
    end

    # =========================================================================
    # Nesting & parent selector
    # =========================================================================
    it "flattens nested rules with descendant combinators" do
      css = compile(".a { .b { color: red; } }")
      css.should contain(".a .b {")
    end

    it "combines selector lists as a cartesian product" do
      css = compile(".a, .b { .c & { color: red; } }")
      css.should contain(".c .a, .c .b {")
    end

    it "substitutes & for pseudo-classes and BEM suffixes" do
      css = compile(".block { &:hover { color: red; } &__elem { color: blue; } }")
      css.should contain(".block:hover {")
      css.should contain(".block__elem {")
    end

    it "keeps & literal inside strings and attribute selectors" do
      css = compile(%q(.a { [data-x="&"] { color: red; } }))
      css.should contain(".a [data-x=\"&\"]")
    end

    it "errors on top-level &" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /top-level selectors may not contain "&"/) do
        compile("&:hover { color: red; }")
      end
    end

    # The parent cross-product is `parents ** &-count`, and each level's output
    # is the next level's `parents` — so a comma list plus a few `& &` rules
    # compounds to 10 → 10² → 10⁴ → 10⁸ selectors. The build never crashed, it
    # just never finished; the cap turns that into an immediate error.
    it "errors instead of hanging on an exponential parent cross-product" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /expands to more than \d+ selectors/) do
        compile(<<-SCSS)
          .a,.b,.c,.d,.e,.f,.g,.h,.i,.j {
            & & { & & { & & { color: red; } } }
          }
          SCSS
      end
    end

    it "still expands ordinary nested & selectors" do
      css = compile(".btn, .link { &:hover, &:focus { &::before { color: red; } } }")
      css.should contain(".btn:hover::before")
      css.should contain(".link:focus::before")
    end

    it "expands nested properties" do
      css = compile(".a { font: 12px serif { family: serif; weight: bold; } margin: auto { top: 1px; } }")
      css.should contain("font: 12px serif;")
      css.should contain("font-family: serif;")
      css.should contain("font-weight: bold;")
      css.should contain("margin: auto;")
      css.should contain("margin-top: 1px;")
    end

    it "expands recursively nested properties without a value" do
      css = compile(".a { grid: { template: { columns: 1fr; } } }")
      css.should contain("grid-template-columns: 1fr;")
      css.should_not contain("grid:;")
    end

    # =========================================================================
    # Interpolation
    # =========================================================================
    it "interpolates in selectors, property names, and values" do
      css = compile(<<-'SCSS')
        $name: card;
        $side: left;
        .#{$name} {
          margin-#{$side}: 4px;
          content: "hello #{$name}";
        }
        SCSS
      css.should contain(".card {")
      css.should contain("margin-left: 4px;")
      css.should contain(%q(content: "hello card";))
    end

    it "interpolates in at-rule preludes and substitutes prelude variables" do
      css = compile("$bp: 600px;\n@media (min-width: #{"\#{$bp}"}) { .a { color: red; } }")
      css.should contain("@media (min-width: 600px) {")
      css2 = compile("$bp: 700px;\n@media (min-width: $bp) { .a { color: red; } }")
      css2.should contain("@media (min-width: 700px) {")
    end

    it "errors on unterminated interpolation" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /unterminated/) do
        compile(".a { color: #{"\#{$x"}; }")
      end
    end

    it "unquotes quoted string values inside interpolation (dart-sass parity)" do
      css = compile(<<-'SCSS')
        $q: "x";
        .a { content: "say #{$q} suffix"; }
        SCSS
      css.should contain(%q(content: "say x suffix";))
    end

    it "unquotes a quoted selector string interpolated as a selector" do
      css = compile(<<-'SCSS')
        $s: ".a, .b";
        #{$s} { color: red; }
        SCSS
      css.should_not contain(%q("))
      css.should contain("color: red;")
    end

    it "unquotes every string member of an interpolated list" do
      # dart-sass renders strings unquoted at EVERY nesting level inside
      # an interpolation, so a list of quoted strings comes out unquoted
      # too. This used to stop at the single-string case, which shipped
      # invalid CSS for a list (`content: ""a", "b""`).
      # Verified against dart-sass 1.103: `font-family: a b;`.
      css = compile(<<-'SCSS')
        $pair: "a" "b";
        .x { font-family: #{$pair}; }
        SCSS
      css.should contain("font-family: a b;")
    end

    it "errors on pathological block nesting instead of overflowing the stack" do
      scss = ".a{" * 300 + "color:red;" + "}" * 300
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /nested more than/) do
        compile(scss)
      end
    end

    it "errors on pathological interpolation nesting instead of overflowing the stack" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /interpolations nested more than/) do
        compile(".a{x:" + "\#{" * 300 + "1" + "}" * 300 + ";}")
      end
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /interpolations nested more than/) do
        compile(".a{x:" + "\#{" * 100_000 + ";}")
      end
    end

    # =========================================================================
    # At-rule bubbling
    # =========================================================================
    it "bubbles @media out of nested rules" do
      css = compile(".a { color: red; @media (min-width: 600px) { color: blue; } }")
      css.should contain("@media (min-width: 600px) {\n  .a {\n    color: blue;")
    end

    it "keeps rules nested inside @media" do
      css = compile("@media print { .a { color: red; } }")
      css.should contain("@media print {\n  .a {\n    color: red;")
    end

    it "bubbles @supports" do
      css = compile(".a { @supports (display: grid) { display: grid; } }")
      css.should contain("@supports (display: grid) {\n  .a {\n    display: grid;")
    end

    it "preserves declarations and comments on both sides of a page margin rule" do
      compile(<<-SCSS).should eq(<<-CSS + "\n")
        @page :first {
          margin: 1cm;
          @top-center { content: "Title"; }
          /* page size */
          size: A4;
        }
        SCSS
        @page :first {
          margin: 1cm;
          @top-center {
            content: "Title";
          }
          /* page size */
          size: A4;
        }
        CSS
    end

    it "reopens a bubbled media block for a comment after an inner query" do
      css = compile(<<-SCSS)
        @media screen {
          .a { color: red; }
          @media (width > 1px) { .b { color: blue; } }
          /* after the inner query */
          .c { color: green; }
        }
        SCSS
      css.should contain("@media screen {\n  /* after the inner query */\n  .c {")
    end

    it "keeps CSS style conditions raw and interpolates explicit Sass expressions" do
      css = compile(<<-'SCSS')
        $width: 3px;
        .card {
          @container theme (STYLE((--label: $literal) and (--gap: #{2 * $width}) and (--size: calc(1px + 2px)))) and (min-width: $width * 2) {
            color: red;
          }
        }
        SCSS
      css.should contain("@container theme (STYLE((--label: $literal) and (--gap: 6px) and (--size: calc(1px + 2px)))) and (min-width: 6px) {\n  .card {")
    end

    it "evaluates SassScript in either bound of a media range" do
      css = compile(<<-SCSS)
        @use "sass:math";
        $min: 40rem;
        $max: 60rem;
        @MEDIA ($min + 1rem <= width < $max - 1rem), ((width >= ($min / 2)) or (height = math.div(640px, 2))) {
          .a { color: red; }
        }
        SCSS
      css.should contain("@MEDIA (41rem <= width < 59rem), ((width >= 20rem) or (height = 320px)) {")
    end

    it "leaves literal ratios and separators in media ranges intact" do
      css = compile(<<-SCSS)
        $limit: 60rem;
        @media (aspect-ratio>3/2), (width<$limit / 2), (width > calc(100% - 10px)), (min-width: $limit + 2rem) {
          .a { color: red; }
        }
        SCSS
      css.should contain("@media (aspect-ratio>3/2), (width<30rem), (width > calc(100% - 10px)), (min-width: 62rem) {")
    end

    it "merges @media nested inside @media" do
      css = compile("@media screen { @media (min-width: 5px) { .a { color: red; } } }")
      css.should contain("@media screen and (min-width: 5px) {")
      css.should_not contain("@media screen {\n  @media")
    end

    it "keeps unmergeable nested @media literal" do
      css = compile("@media screen { @media not print { .a { color: red; } } }")
      css.should contain("@media screen {\n  @media not print {")
    end

    it "does not join @keyframes frame selectors with outer rules" do
      css = compile(".a { @keyframes spin { from { opacity: 0; } to { opacity: 1; } } }")
      css.should contain("@keyframes spin {")
      css.should contain("  from {")
      css.should_not contain(".a from")
    end

    it "keeps an empty keyframes definition that replaces an earlier animation" do
      css = compile(<<-SCSS)
        @keyframes fade { from { opacity: 0; } to { opacity: 1; } }
        @keyframes fade {}
        @media (prefers-reduced-motion: reduce) {
          @-webkit-keyframes fade { from { opacity: null; } }
        }
        SCSS
      css.scan(/@keyframes fade/).size.should eq(2)
      Hwaro::Utils::CssMinifier.minify(css).should eq("@keyframes fade{from{opacity:0}to{opacity:1}}@keyframes fade{}@media (prefers-reduced-motion:reduce){@-webkit-keyframes fade{}}")
    end

    it "preserves an unquoted URL prefix in nested document rules" do
      css = compile(<<-'SCSS')
        $origin: "https://example.test";
        .a {
          @-moz-document url-prefix(https://example.test/docs/), url-prefix(#{$origin}/blog/) {
            color: red;
          }
        }
        .after { color: blue; }
        SCSS
      css.should contain("@-moz-document url-prefix(https://example.test/docs/), url-prefix(https://example.test/blog/) {\n  .a {")
      css.should contain(".after {\n  color: blue;")
    end

    it "omits empty rules and at-rules" do
      css = compile(".a { }\n@media print { .b { } }")
      css.should_not contain(".a")
      css.should_not contain("@media")
    end

    it "keeps empty CSS at-rule definitions" do
      css = compile(<<-SCSS)
        @function --theme() returns <color> { result: red; }
        @function --theme() returns <color> {}
        @scope (.widget) {}
        @supports (display: grid) { .unused {} }
        SCSS
      css.scan(/@function --theme\(\)/).size.should eq(2)
      css.should contain("@scope (.widget) {")
      css.should_not contain("@supports")
    end

    # =========================================================================
    # Plain-CSS passthrough
    # =========================================================================
    it "passes through @font-face, custom properties, and data URIs" do
      css = compile(<<-SCSS)
        @charset "utf-8";
        :root { --brand: #f00; --gap:  4px   8px; }
        @font-face { font-family: "X"; src: url(x.woff2) format("woff2"); }
        .grid { background: url(data:image/png;base64,AAA/BBB==); }
        SCSS
      # A source @charset is dropped for ASCII-only output (the serializer
      # re-emits a single UTF-8 one only when the bytes need it).
      css.should_not contain("@charset")
      css.should contain("--brand: #f00;")
      css.should contain("--gap: 4px   8px;")
      css.should contain(%q(src: url(x.woff2) format("woff2");))
      css.should contain("url(data:image/png;base64,AAA/BBB==)")
    end

    it "keeps $var literal in custom property values" do
      css = compile("$c: red;\n.a { --x: $c; color: $c; }")
      css.should contain("--x: $c;")
      css.should contain("color: red;")
    end

    it "passes through quoted braces, semicolons, and escapes" do
      css = compile(<<-SCSS)
        a[href^="https://"]::after { content: " (ext, a{b;c})"; }
        .q { content: "quote \\" and brace {"; }
        SCSS
      css.should contain("content: \" (ext, a{b;c})\";")
      css.should contain("content: \"quote \\\" and brace {\";")
    end

    it "preserves !important" do
      css = compile(".a { color: red !important; }")
      css.should contain("color: red !important;")
    end

    it "preserves loud comments and drops silent comments" do
      css = compile("/* keep */\n.a { color: red; // gone\n }")
      css.should contain("/* keep */")
      css.should_not contain("gone")
    end

    it "passes through unknown functions untouched" do
      css = compile(".a { width: calc(100% - 2px); color: rgba(0, 0, 0, 0.5); inset: clamp(1px, 2vw, 3px); }")
      css.should contain("width: calc(100% - 2px);")
      css.should contain("color: rgba(0, 0, 0, 0.5);")
      css.should contain("inset: clamp(1px, 2vw, 3px);")
    end

    it "passes through grid-template-areas string stacks" do
      css = compile(%q(.g { grid-template-areas: "a a" "b b"; }))
      css.should contain(%q(grid-template-areas: "a a" "b b";))
    end

    it "passes through plain-CSS @import forms" do
      css = compile(<<-SCSS)
        @import url(theme.css);
        @import "https://example.com/x.css";
        @import "print.css" print;
        SCSS
      css.should contain("@import url(theme.css);")
      css.should contain(%q(@import "https://example.com/x.css";))
      css.should contain(%q(@import "print.css" print;))
    end

    it "does not mis-unquote non-string @import arguments" do
      # `"a" + "b"` has matching first/last quotes but is not one string —
      # it must pass through instead of becoming an ImportNode for `a" + "b`.
      css = compile(%q(@import "a" + "b";))
      css.should contain(%q(@import "a" + "b";))
    end

    it "does not wrap descriptor at-rules nested in rules with a selector" do
      css = compile(".a { @font-face { font-family: X; src: url(x.woff2); } }")
      css.should contain("@font-face {\n  font-family: X;")
      css.should_not contain("@font-face {\n  .a")
    end

    it "preserves calc support checks in CSS import qualifiers and uppercase at-rules" do
      css = compile(<<-SCSS)
        @import url("print.css") supports(width: calc(1px + 2px));
        @SUPPORTS (width: calc(1px + 2px)) { .a { width: calc(1px + 2px); } }
        SCSS
      css.should contain(%(@import url("print.css") supports(width: calc(1px + 2px));))
      css.should contain("@SUPPORTS (width: calc(1px + 2px))")
      css.should contain("width: 3px;")
    end

    it "bubbles uppercase CSS descriptor at-rules with their descriptors intact" do
      css = compile(".a { @FONT-FACE { font-family: X; src: url(x.woff2); } }")
      css.should contain("@FONT-FACE {\n  font-family: X;\n  src: url(x.woff2);")
    end

    it "preserves uppercase keyframe names and leaves frame selectors unscoped" do
      css = compile(".a { @-WEBKIT-KEYFRAMES spin { from { opacity: 0; } to { opacity: 1; } } }")
      css.should contain("@-WEBKIT-KEYFRAMES spin {\n  from {")
      css.should contain("\n  to {")
    end

    # =========================================================================
    # Unsupported directives fail loudly
    # =========================================================================
    it "rejects @extend of a missing target with a located error" do
      ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, /@extend target ".b" was not found/) do
        compile(".a { @extend .b; }", path: "d.scss")
      end
      ex.location.should eq("d.scss:1:6")
    end

    it "rejects a floating @else" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /@else without a preceding @if/) do
        compile("@else { color: red; }")
      end
    end

    # =========================================================================
    # Parse errors carry locations
    # =========================================================================
    it "reports unterminated blocks" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /unterminated block/) do
        compile(".a {\n  color: red;")
      end
    end

    it "reports unterminated strings" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /unterminated string/) do
        compile(%q(.a { content: "oops; }))
      end
    end

    it "ends silent comments and advances source locations on all CSS newlines" do
      {"\n", "\r\n", "\r", "\f"}.each do |newline|
        compile("// heading#{newline}.a { color: // value#{newline}red; }").should contain("color: red;")
        error = expect_raises(Hwaro::Assets::Sass::SyntaxError, /broken/) do
          compile("// heading#{newline}@error 'broken';")
        end
        error.location.should eq("test.scss:2:1")
      end
    end

    it "reports mismatched and unterminated delimiters in a declaration" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /expected .*\]/) do
        compile(".a { color: ([red)]; }")
      end
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /expected .*\)/) do
        compile(".a { color: (red; }")
      end
    end

    it "reports unmatched closing braces" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /unmatched "}"/) do
        compile(".a { color: red; }\n}")
      end
    end

    it "reports a missing colon in a declaration" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /expected "{"/) do
        compile(".a { nonsense; }")
      end
    end
  end
end
