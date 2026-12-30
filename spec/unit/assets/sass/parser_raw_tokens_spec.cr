# Raw-token passthrough in the Sass parser: unquoted `url(//…)` in
# `@import` preludes and `//` inside custom-property values are text,
# never silent comments.

require "../../../support/sass_helper"

private def compile_source(source : String) : String
  Hwaro::Assets::Sass.compile(source, "raw.scss")
end

describe "Sass raw token passthrough" do
  it "keeps statement at-rules in their selector across nested rules and conditions" do
    css = compile_source(<<-SCSS)
      @layer reset, components;
      .card, .panel {
        color: red;
        .label { color: blue; }
        @apply p-4;
        @media (min-width: 48rem) {
          @apply p-6;
        }
        @custom-mode default;
      }
      SCSS
    css.should eq(<<-CSS + "\n")
      @layer reset, components;
      .card, .panel {
        color: red;
      }
      .card .label, .panel .label {
        color: blue;
      }
      .card, .panel {
        @apply p-4;
      }
      @media (min-width: 48rem) {
        .card, .panel {
          @apply p-6;
        }
      }
      .card, .panel {
        @custom-mode default;
      }
      CSS
  end

  describe "CSS functions" do
    it "distinguishes typed CSS custom functions from Sass functions" do
      css = compile_source(<<-'SCSS')
        $name: tint;
        @function double($n) { @return $n * 2; }
        @function --#{$name}(--base <color>) returns <color> {
          result: color-mix(in srgb, var(--base), white #{double(10%)});
        }
        .card { color: --tint(red); padding: double(1rem); }
        SCSS
      css.should contain("@function --tint(--base <color>) returns <color> {\n  result: color-mix(in srgb, var(--base), white 20%);")
      css.should contain("color: --tint(red);\n  padding: 2rem;")
      Hwaro::Utils::CssMinifier.minify(css).should contain("@function --tint(--base <color>) returns <color>{result:color-mix(in srgb,var(--base),white 20%)}")
    end

    it "keeps result tokens raw in CSS functions and nested conditions" do
      css = compile_source(<<-'SCSS')
        @FUNCTION --tokens() {
          result: $literal;
          @supports (display: grid) { RESULT: {value: 1 + 2;} #{1 + 2}; }
        }
        .other { result: 1 + 2; }
        SCSS
      css.should contain("result: $literal;")
      css.should contain("RESULT: {value: 1 + 2;} 3;")
      css.should contain(".other {\n  result: 3;")
      Hwaro::Utils::CssMinifier.minify(css).should contain("{RESULT: {value: 1 + 2;} 3}")
    end
  end

  describe "CSS selector escapes" do
    it "keeps ampersands literal after a square bracket in a quoted attribute" do
      css = compile_source(%([data-name="] &"] { color: red; }))
      css.should start_with(%([data-name="] &"] {))
    end

    it "substitutes the parent outside an attribute containing escaped quotes and brackets" do
      css = compile_source(<<-SCSS)
        .card {
          &[data-name="before\\" ] & :is(&)"] + & { color: red; }
        }
        SCSS
      css.should start_with(".card[data-name=\"before\\\" ] & :is(&)\"] + .card {")
    end

    it "only expands parent references outside attribute strings inside selector pseudos" do
      css = compile_source(%(.a, .b { :is(&[data-name="] &"]) { color: red; } }))
      css.should start_with(%(:is(.a[data-name="] &"], .b[data-name="] &"]) {))
    end

    it "still nests a pseudo-class when every ampersand is literal" do
      css = compile_source(%(.card { :is([data-name="&"], .label) { color: red; } }))
      css.should start_with(%(.card :is([data-name="&"], .label) {))
    end

    it "keeps the descendant combinator after a hex escape terminator" do
      css = compile_source(".\\31  .item { color: red; }")
      css.should start_with(".\\31  .item {")
      Hwaro::Utils::CssMinifier.minify(css).should eq(".\\31  .item{color:red}")
    end

    it "preserves escaped trailing spaces before braces and selector-list commas" do
      css = compile_source(".a\\  { color: red; } .b\\  , .c { color: blue; }")
      css.should contain(".a\\  {")
      css.should contain(".b\\ , .c {")
      Hwaro::Utils::CssMinifier.minify(css).should eq(".a\\ {color:red}.b\\ ,.c{color:blue}")
    end

    it "handles escaped quotes as selector characters and preserves escaped spaces in at-root" do
      css = compile_source(".a\\\"  .b { @at-root .c\\  { color: red; } color: blue; }")
      css.should contain(".a\\\" .b {")
      css.should contain(".c\\  {")
    end

    it "preserves an escaped space when expanding a parent selector in a pseudo-class" do
      css = compile_source(".outer { :is(& .tail\\ , .other) { color: red; } }")
      css.should start_with(":is(.outer .tail\\ , .other) {")
    end
  end

  describe "unquoted url() in @import" do
    it "preserves leading layer order while moving late CSS imports before style rules" do
      css = compile_source(<<-SCSS)
        @layer reset, theme;
        @import url(reset.css) layer(reset);
        @layer addons;
        .a { color: red; }
        @import url(theme.css) layer(theme);
        SCSS
      css.lines.first(4).should eq([
        "@layer reset, theme;",
        "@import url(reset.css) layer(reset);",
        "@layer addons;",
        "@import url(theme.css) layer(theme);",
      ])
    end

    it "preserves the meaning and spelling of uppercase CSS layer and import rules" do
      css = compile_source(<<-SCSS)
        @LAYER reset, theme;
        @IMPORT url(reset.css) layer(reset);
        @LAYER addons {}
        .a { color: red; }
        @Import url(theme.css) layer(theme);
        SCSS
      css.lines.first(4).should eq([
        "@LAYER reset, theme;",
        "@IMPORT url(reset.css) layer(reset);",
        "@Import url(theme.css) layer(theme);",
        "@LAYER addons {",
      ])
    end

    it "keeps a protocol-relative url and the rules after it" do
      css = compile_source("@import url(//fonts.googleapis.com/css?family=Lato);\n.a { x: y }")
      css.should contain("@import url(//fonts.googleapis.com/css?family=Lato);")
      css.should contain(".a {")
    end

    it "keeps an http url followed by a media query" do
      css = compile_source("@import url(http://fonts.googleapis.com/css?family=Open+Sans:400,700) screen;\n.a { x: y }")
      css.should contain("@import url(http://fonts.googleapis.com/css?family=Open+Sans:400,700) screen;")
      css.should contain("x: y;")
    end

    it "matches url( case-insensitively and does not substitute $vars" do
      css = compile_source("@import URL(//cdn/x.css);\n@import url($v);\n.a { x: y }")
      css.should contain("@import URL(//cdn/x.css);")
      css.should contain("@import url($v);")
    end

    it "does not treat a longer identifier as url(" do
      css = compile_source("@import myurl(// ignored\nx);\n.a { x: y }")
      css.should contain("@import myurl(")
      css.should contain(".a {")
      css.should_not contain("ignored")
    end
  end

  describe "custom properties" do
    it "publishes a mixin's custom property with tokens before and after a balanced block" do
      css = compile_source(<<-'SCSS')
        $size: 4px;
        @mixin theme {
          --tokens:12px /* keep */ { width: #{$size}; literal: $size; } end;
        }
        .a { @include theme; color: red; }
        SCSS
      css.should contain("--tokens: 12px /* keep */ { width: 4px; literal: $size; } end;")
      css.should contain("color: red;")
    end

    it "distinguishes custom properties from a type selector at the top level of a media rule" do
      css = compile_source(<<-SCSS)
        @media screen {
          --theme:hover { color: red; }
          .a { --tokens:12px { value: 1; }; }
        }
        SCSS
      css.should contain("--theme:hover {\n    color: red;")
      css.should contain(".a {\n    --tokens: 12px { value: 1; };")
    end

    it "parses a balanced custom property value in a descriptor block" do
      css = compile_source("@FONT-FACE { --tokens:12px { value: 1; }; font-family: Example; }")
      css.should contain("--tokens: 12px { value: 1; };")
      css.should contain("font-family: Example;")
    end

    it "interpolates balanced brace values while preserving literal tokens and priority" do
      css = compile_source(<<-'SCSS')
        $size: 4px;
        .a {
          --tokens: { { width: #{$size}; } escaped\} "$size" } !important;
          --map:{ $literal: (x; y); };
          color: red;
        }
        SCSS
      css.should contain(%(--tokens: { { width: 4px; } escaped\\} "$size" } !important;))
      css.should contain("--map: { $literal: (x; y); };")
      css.should contain("color: red;")
    end

    it "reads balanced values after interpolated custom property names" do
      css = compile_source(<<-'SCSS')
        $theme: palette;
        $size: 4px;
        .a {
          --#{$theme}-#{$size}: http://a.b/c { color: red; width: #{$size}; literal: $size; } end;
          color: blue;
        }
        SCSS
      css.should contain("--palette-4px: http://a.b/c { color: red; width: 4px; literal: $size; } end;")
      css.should contain("color: blue;")
    end

    it "preserves CSS escapes in custom property names through minification" do
      css = compile_source(<<-'SCSS')
        $theme: palette;
        $size: 4px;
        .a {
          --t\6f kens-#{$theme}\:override: start { width: #{$size}; literal: $size; } end;
          color: red;
        }
        SCSS
      value = %q(--t\6f kens-palette\:override: start { width: 4px; literal: $size; } end)
      css.should contain(value)
      Hwaro::Utils::CssMinifier.minify(css).should contain(value)
      css.should contain("color: red;")
    end

    it "keeps // in a value" do
      css = compile_source(".a { --u: http://a.b/c; x: y }")
      css.should contain("--u: http://a.b/c;")
      css.should contain("x: y;")
    end

    it "keeps // when the terminating semicolon is on the next line" do
      css = compile_source(".a { --u: http://a.b/c\n;\n x: y }")
      css.should contain("--u: http://a.b/c;")
      css.should contain("x: y;")
    end

    it "still strips // comments from ordinary declarations" do
      compile_source(".a { x: y; // note\n z: w }").should_not contain("note")
    end
  end
end
