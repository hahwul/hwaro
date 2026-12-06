require "../../../spec_helper"
require "../../../../src/assets/sass"

describe "Sass module system extensions" do
  # ===========================================================================
  # @use ... with (...)
  # ===========================================================================
  describe "@use with configuration" do
    it "overrides !default variables" do
      css = compile_with({
        "sass/_theme.scss" => "$primary: red !default;\n$radius: 2px !default;",
        "sass/main.scss"   => "@use \"theme\" with ($primary: blue);\n.a { color: theme.$primary; border-radius: theme.$radius; }",
      }, "sass/main.scss")
      css.should contain("color: blue;")
      css.should contain("border-radius: 2px;")
    end

    it "does not evaluate overridden defaults in a configured module" do
      css = compile_with({
        "sass/_theme.scss" => "$gap: $missing !default;",
        "sass/main.scss"   => %(@use "theme" with ($gap: 8px); .a { gap: theme.$gap; }),
      }, "sass/main.scss")
      css.should contain("gap: 8px;")
    end

    it "configures values the module builds on" do
      css = compile_with({
        "sass/_theme.scss" => "$base: 4px !default;\n$double: $base * 2;",
        "sass/main.scss"   => "@use \"theme\" with ($base: 10px);\n.a { padding: theme.$double; }",
      }, "sass/main.scss")
      css.should contain("padding: 20px;")
    end

    it "reports invalid configuration expressions at the value" do
      ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, /incompatible units/) do
        compile_with({
          "sass/_theme.scss" => "$width: 2px !default;",
          "sass/main.scss"   => "@use \"theme\" with (\n  $width: 2px + 1em\n);",
        }, "sass/main.scss")
      end
      ex.path.should eq("sass/main.scss")
      ex.line.should eq(2)
    end

    it "accepts evaluated expressions and CSS calls in configuration" do
      css = compile_with({
        "sass/_theme.scss" => "$width: 2px !default;\n$gap: 0 !default;",
        "sass/main.scss"   => <<-SCSS,
          @use "sass:math";
          @use "theme" with ($width: math.div(6px, 2), $gap: var(--gap));
          .a { width: theme.$width; gap: theme.$gap; }
          SCSS
      }, "sass/main.scss")
      css.should contain("width: 3px;")
      css.should contain("gap: var(--gap);")
    end

    it "rejects !default in @use configuration" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /!default is not allowed in @use configuration/) do
        compile_with({
          "sass/_theme.scss" => "$width: 2px !default;",
          "sass/main.scss"   => "@use \"theme\" with ($width: 3px !default);",
        }, "sass/main.scss")
      end
    end

    it "errors when configuring a variable not declared with !default" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /not declared with !default/) do
        compile_with({
          "sass/_theme.scss" => "$fixed: red;",
          "sass/main.scss"   => "@use \"theme\" with ($fixed: blue);",
        }, "sass/main.scss")
      end
    end

    it "errors when configuring an already-loaded module" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /already loaded/) do
        compile_with({
          "sass/_theme.scss" => "$p: red !default;",
          "sass/_mid.scss"   => "@use \"theme\";",
          "sass/main.scss"   => "@use \"mid\";\n@use \"theme\" with ($p: blue);",
        }, "sass/main.scss")
      end
    end
  end

  # ===========================================================================
  # @forward
  # ===========================================================================
  describe "@forward" do
    it "re-exports variables, mixins, and functions" do
      css = compile_with({
        "sass/_helpers.scss" => <<-SCSS,
          $gap: 8px;
          @mixin center { display: flex; justify-content: center; }
          @function double($n) { @return $n * 2; }
          SCSS
        "sass/_lib.scss" => "@forward \"helpers\";",
        "sass/main.scss" => <<-SCSS,
          @use "lib";
          .a { margin: lib.$gap; width: lib.double(4px); @include lib.center; }
          SCSS
      }, "sass/main.scss")
      css.should contain("margin: 8px;")
      css.should contain("width: 8px;")
      css.should contain("display: flex;")
    end

    it "does not bring forwarded members into the forwarding file's own scope" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /undefined variable/) do
        compile_with({
          "sass/_helpers.scss" => "$gap: 8px;",
          "sass/_lib.scss"     => "@forward \"helpers\";\n.lib { margin: $gap; }",
          "sass/main.scss"     => "@use \"lib\";",
        }, "sass/main.scss")
      end
    end

    it "emits forwarded CSS once" do
      css = compile_with({
        "sass/_base.scss" => ".base { margin: 0; }",
        "sass/_lib.scss"  => "@forward \"base\";",
        "sass/main.scss"  => "@use \"lib\";\n@use \"base\";\n.a { color: red; }",
      }, "sass/main.scss")
      css.scan(/\.base \{/).size.should eq(1)
    end

    it "reads the same live variable through multiple forwarding paths" do
      css = compile_with({
        "_counter.scss" => "$count: 0; @mixin increment { $count: $count + 1 !global; }",
        "_bridge.scss"  => %(@forward "counter" as stats-*;),
        "_lib.scss"     => %(@forward "counter" as stats-*; @forward "bridge";),
        "main.scss"     => <<-SCSS,
          @use "lib";
          @use "counter";
          .a { before: lib.$stats-count; @include counter.increment; after: lib.$stats-count; }
          SCSS
      }, "main.scss")
      css.should contain("before: 0;")
      css.should contain("after: 1;")
    end

    it "reports conflicts between distinct forwarded definitions" do
      {"$value" => /variable named \$value/, "paint" => /mixin named paint/, "width" => /function named width/}.each do |name, message|
        error = expect_raises(Hwaro::Assets::Sass::SyntaxError, message) do
          compile_with({
            "_first.scss"  => "$value: 1; @mixin paint { color: red; } @function width() { @return 1px; }",
            "_second.scss" => "$value: 1; @mixin paint { color: blue; } @function width() { @return 2px; }",
            "_lib.scss"    => %(@forward "first" show #{name};\n@forward "second" show #{name};),
            "main.scss"    => %(@use "lib";),
          }, "main.scss")
        end
        error.location.should eq("_lib.scss:2:1")
      end
    end

    it "applies show filters" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /undefined variable/) do
        compile_with({
          "sass/_helpers.scss" => "$shown: 1px;\n$hidden: 2px;",
          "sass/_lib.scss"     => "@forward \"helpers\" show $shown;",
          "sass/main.scss"     => "@use \"lib\";\n.a { width: lib.$hidden; }",
        }, "sass/main.scss")
      end
    end

    it "applies hide filters and as-prefixes" do
      css = compile_with({
        "sass/_helpers.scss" => "$gap: 8px;\n@function pad($n) { @return $n + 1px; }",
        "sass/_lib.scss"     => "@forward \"helpers\" as h-* hide pad;",
        "sass/main.scss"     => "@use \"lib\";\n.a { margin: lib.$h-gap; }",
      }, "sass/main.scss")
      css.should contain("margin: 8px;")

      expect_raises(Hwaro::Assets::Sass::SyntaxError, /undefined function/) do
        compile_with({
          "sass/_helpers.scss" => "@function pad($n) { @return $n + 1px; }",
          "sass/_lib.scss"     => "@forward \"helpers\" as h-* hide h-pad;",
          "sass/main.scss"     => "@use \"lib\";\n.a { @if lib.h-pad(1px) { width: 0; } }",
        }, "sass/main.scss")
      end
    end

    it "matches underscores and hyphens in forwarding prefixes, filters, and member references" do
      css = compile_with({
        "sass/_helpers.scss" => <<-SCSS,
          $gap: 8px;
          @mixin space { margin: $gap; }
          @function double($n) { @return $n * 2; }
          SCSS
        "sass/_lib.scss" => "@forward \"helpers\" as h_* show $h-gap, h_space, h-double;",
        "sass/main.scss" => <<-SCSS,
          @use "lib";
          .a { padding: lib.$h_gap; @include lib.h-space; width: lib.h_double(2px); }
          SCSS
      }, "sass/main.scss")
      css.should contain("padding: 8px;")
      css.should contain("margin: 8px;")
      css.should contain("width: 4px;")
    end

    it "own members win over forwarded members" do
      css = compile_with({
        "sass/_helpers.scss" => "$gap: 8px;",
        "sass/_lib.scss"     => "@forward \"helpers\";\n$gap: 16px;",
        "sass/main.scss"     => "@use \"lib\";\n.a { margin: lib.$gap; }",
      }, "sass/main.scss")
      css.should contain("margin: 16px;")
    end

    it "detects @forward cycles" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /circular/) do
        compile_with({
          "sass/_a.scss"   => "@forward \"b\";",
          "sass/_b.scss"   => "@forward \"a\";",
          "sass/main.scss" => "@use \"a\";",
        }, "sass/main.scss")
      end
    end

    it "rejects show and hide together" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /both show and hide/) do
        compile_with({
          "sass/_h.scss"   => "$x: 1;",
          "sass/main.scss" => "@forward \"h\" show $x hide $x;",
        }, "sass/main.scss")
      end
    end
  end
end

private def compile_ns_url : String
  compile_with({
    "sass/_assets.scss" => %($img: "a.png";),
    "sass/main.scss"    => %(@use "assets" as v;\n.a { b: url(v.$img); }),
  }, "sass/main.scss")
end

describe "Sass namespaced variables inside url()" do
  it "resolves ns.$var as a unit" do
    compile_ns_url.should contain(%(b: url("a.png");))
  end
end
