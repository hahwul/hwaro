require "../../../spec_helper"
require "../../../../src/assets/sass"

describe "Hwaro::Assets::Sass imports" do
  it "decodes escaped local URLs and preserves escaped CSS import URLs" do
    css = compile_with({
      "_module.scss" => "$gap: 8px;",
      "_legacy.scss" => "$pad: 4px;",
      "_facade.scss" => %q(@forward "mo\64 ule";),
      "main.scss"    => <<-'SCSS',
        @use "fa\63 ade";
        @import "lega\63 y";
        @import "theme.\63 ss";
        .a { gap: facade.$gap; padding: $pad; }
        SCSS
    }, "main.scss")
    css.should contain("gap: 8px;")
    css.should contain("padding: 4px;")
    css.should contain(%q(@import "theme.\63 ss";))
  end

  it "rejects empty local URLs even when the importing directory has an index" do
    { %q(@use "" as theme;), %q(@forward "";), %q(@import "";) }.each do |directive|
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /can't find stylesheet to import/) do
        compile_with({"main.scss" => directive, "_index.scss" => ".index { color: red; }"}, "main.scss")
      end
    end
  end

  describe "@import" do
    it "merges partials into the current scope" do
      css = compile_with({
        "sass/_vars.scss" => "$c: #123;",
        "sass/main.scss"  => "@import \"vars\";\n.a { color: $c; }",
      }, "sass/main.scss")
      css.should contain("color: #123;")
    end

    it "emits imported CSS at the import site and re-emits on repeat" do
      css = compile_with({
        "sass/_base.scss" => ".base { margin: 0; }",
        "sass/main.scss"  => "@import \"base\";\n@import \"base\";",
      }, "sass/main.scss")
      css.scan(/\.base \{/).size.should eq(2)
    end

    it "loads local Sass alongside CSS URLs while preserving a comma-separated media query" do
      css = compile_with({
        "sass/_vars.scss" => "$width: 1px;",
        "sass/main.scss"  => <<-SCSS,
          @import "vars", url(//cdn.example.com/css/a,b.css) screen, print;
          .a { width: $width; }
          SCSS
      }, "sass/main.scss")
      css.should start_with("@import url(//cdn.example.com/css/a,b.css) screen, print;\n")
      css.should contain("width: 1px;")
    end

    it "loads Sass items after interpolated CSS imports" do
      css = compile_with({
        "sass/_vars.scss" => "$width: 1px; .part { height: $width; }",
        "sass/main.scss"  => <<-'SCSS',
          $theme: "default";
          @import url("https://cdn.example.com/#{$theme}.css"), "vars", "print.css", "vars";
          .a { width: $width; }
          SCSS
      }, "sass/main.scss")
      css.lines.first(2).should eq([
        %(@import url("https://cdn.example.com/default.css");),
        %(@import "print.css";),
      ])
      css.scan(/\.part \{/).size.should eq(2)
      css.should contain("width: 1px;")
    end

    it "resolves relative to the importing file" do
      css = compile_with({
        "sass/nested/_deep.scss" => ".deep { color: red; }",
        "sass/_mid.scss"         => "@import \"nested/deep\";",
        "sass/main.scss"         => "@import \"mid\";",
      }, "sass/main.scss")
      css.should contain(".deep {")
    end

    it "probes _partial, plain, and index candidates" do
      css = compile_with({
        "sass/lib/_index.scss" => ".lib { color: red; }",
        "sass/main.scss"       => "@import \"lib\";",
      }, "sass/main.scss")
      css.should contain(".lib {")
    end

    it "prefers import-only files for @import while @use finds the regular module" do
      source = <<-SCSS
        @use "theme";
        @import "theme.scss";
        .a { modern: theme.$width; classic: $width; }
        SCSS
      css = compile_with({
        "sass/_theme.scss"        => "$width: 4px;",
        "sass/_theme.import.scss" => "$width: 8px;",
        "sass/main.scss"          => source,
      }, "sass/main.scss")
      css.should eq(".a {\n  modern: 4px;\n  classic: 8px;\n}\n")
    end

    it "prefers file candidates over index candidates and honors an explicit trailing slash" do
      source = <<-SCSS
        @use "theme/" as theme;
        @import "theme";
        @import "theme/";
        SCSS
      css = compile_with({
        "sass/theme.scss"               => ".file { color: red; }",
        "sass/theme/_index.scss"        => ".module-index { color: blue; }",
        "sass/theme/_index.import.scss" => ".import-index { color: green; }",
        "sass/main.scss"                => source,
      }, "sass/main.scss")
      css.scan(/^\.[\w-]+/m).map(&.[0]).should eq([".module-index", ".file", ".import-index"])
    end

    it "reports ambiguity between partial and plain import-only candidates" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /ambiguous import .*_theme\.import\.scss.*theme\.import\.scss/) do
        compile_with({
          "sass/theme.import.scss"  => ".theme { color: blue; }",
          "sass/_theme.import.scss" => ".theme { color: green; }",
          "sass/theme.scss"         => ".theme { color: red; }",
          "sass/main.scss"          => %(@import "theme";),
        }, "sass/main.scss")
      end
    end

    it "observes absent import-only candidates that could take precedence after an edit" do
      Dir.mktmpdir do |root|
        File.write(File.join(root, "theme.scss"), ".theme { color: red; }")
        observed = {} of String => String?
        observer = ->(path : String, digest : String?) do
          observed[path] = digest
          nil
        end
        css = Hwaro::Assets::Sass.compile(%(@import "theme";), path: "main.scss", root: root, on_import: observer)
        css.should contain("color: red;")
        observed["_theme.import.scss"].should be_nil
        observed["theme.import.scss"].should be_nil
        observed["theme.scss"].should_not be_nil
      end
    end

    it "errors on missing imports with the directive location" do
      ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, /can't find stylesheet to import: "ghost"/) do
        compile_with({"sass/main.scss" => "@import \"ghost\";"}, "sass/main.scss")
      end
      ex.path.should eq("sass/main.scss")
    end

    it "errors when partial and non-partial are ambiguous" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /ambiguous import/) do
        compile_with({
          "sass/_dup.scss" => ".a { color: red; }",
          "sass/dup.scss"  => ".b { color: blue; }",
          "sass/main.scss" => "@import \"dup\";",
        }, "sass/main.scss")
      end
    end

    it "errors on circular imports with the chain" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /circular @use\/@import/) do
        compile_with({
          "sass/_a.scss"   => "@import \"b\";",
          "sass/_b.scss"   => "@import \"a\";",
          "sass/main.scss" => "@import \"a\";",
        }, "sass/main.scss")
      end
    end

    it "rejects imports escaping the project root" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /outside the project directory/) do
        compile_with({"sass/main.scss" => "@import \"../../../../etc/passwd.scss\";"}, "sass/main.scss")
      end
    end
  end

  describe "@use" do
    it "exposes members under the default namespace" do
      css = compile_with({
        "sass/_colors.scss" => "$primary: #123456;\n@mixin themed { border-color: $primary; }",
        "sass/main.scss"    => "@use \"colors\";\n.app { color: colors.$primary; @include colors.themed; }",
      }, "sass/main.scss")
      css.should contain("color: #123456;")
      css.should contain("border-color: #123456;")
    end

    it "supports namespace aliases" do
      css = compile_with({
        "sass/_colors.scss" => "$primary: red;",
        "sass/main.scss"    => "@use \"colors\" as c;\n.a { color: c.$primary; }",
      }, "sass/main.scss")
      css.should contain("color: red;")
    end

    it "derives the namespace from the URL for a directory or an explicit index" do
      {"theme/index", "theme/_index.scss"}.each do |url|
        css = compile_with({
          "sass/theme/_index.scss" => "$gap: 8px; .theme { padding: $gap; }",
          "sass/main.scss"         => <<-SCSS,
            @use "theme";
            @use "#{url}";
            .a { gap: theme.$gap + index.$gap; }
            SCSS
        }, "sass/main.scss")
        css.should contain("gap: 16px;")
        css.scan(/\.theme \{/).size.should eq(1)
      end
    end

    it "uses the part before the first dot in a module filename" do
      css = compile_with({
        "sass/_theme.tokens.scss" => "$gap: 8px;",
        "sass/main.scss"          => %(@use "_theme.tokens.scss"; .a { gap: theme.$gap; }),
      }, "sass/main.scss")
      css.should contain("gap: 8px;")
    end

    it "requires an explicit alias when the URL yields an invalid namespace" do
      files = {"sass/123theme.scss" => "$gap: 8px;"}
      ex = expect_raises(Hwaro::Assets::Sass::SyntaxError, /default namespace "123theme".*use as/i) do
        compile_with(files.merge({"sass/main.scss" => %(@use "123theme";)}), "sass/main.scss")
      end
      ex.path.should eq("sass/main.scss")
      ex.line.should eq(1)
      css = compile_with(files.merge({
        "sass/main.scss" => %(@use "123theme" as numeric; .a { gap: numeric.$gap; }),
      }), "sass/main.scss")
      css.should contain("gap: 8px;")
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /module namespace "123".*Sass identifier/) do
        compile_with(files.merge({"sass/main.scss" => %(@use "123theme" as 123;)}), "sass/main.scss")
      end
    end

    it "merges into globals with as *" do
      css = compile_with({
        "sass/_colors.scss" => "$primary: red;",
        "sass/main.scss"    => "@use \"colors\" as *;\n.a { color: $primary; }",
      }, "sass/main.scss")
      css.should contain("color: red;")
    end

    it "emits module CSS once before the using file" do
      css = compile_with({
        "sass/_base.scss" => ".base { margin: 0; }",
        "sass/_one.scss"  => "@use \"base\";\n.one { color: red; }",
        "sass/_two.scss"  => "@use \"base\";\n.two { color: blue; }",
        "sass/main.scss"  => "@use \"one\";\n@use \"two\";\n.app { color: green; }",
      }, "sass/main.scss")
      css.scan(/\.base \{/).size.should eq(1)
      css.index!(".base {").should be < css.index!(".one {")
      css.index!(".one {").should be < css.index!(".app {")
    end

    it "errors on undefined namespace members" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /undefined variable: "colors\.\$nope"/) do
        compile_with({
          "sass/_colors.scss" => "$primary: red;",
          "sass/main.scss"    => "@use \"colors\";\n.a { color: colors.$nope; }",
        }, "sass/main.scss")
      end
    end

    it "errors on unknown namespaces" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /no module namespace "ghost"/) do
        compile_with({"sass/main.scss" => ".a { color: ghost.$x; }"}, "sass/main.scss")
      end
    end

    it "errors on namespace collisions" do
      expect_raises(Hwaro::Assets::Sass::SyntaxError, /namespace "c" is already taken/) do
        compile_with({
          "sass/_a.scss"   => "$x: 1;",
          "sass/_b.scss"   => "$x: 2;",
          "sass/main.scss" => "@use \"a\" as c;\n@use \"b\" as c;",
        }, "sass/main.scss")
      end
    end

    it "allows re-using the same module under the same namespace" do
      css = compile_with({
        "sass/_colors.scss" => "$primary: red;",
        "sass/_widget.scss" => "@use \"colors\";\n.widget { color: colors.$primary; }",
        "sass/main.scss"    => "@use \"colors\";\n@use \"widget\";\n.a { color: colors.$primary; }",
      }, "sass/main.scss")
      css.should contain(".widget {")
      css.should contain(".a {")
    end
  end

  describe "byte-order marks" do
    it "strips a UTF-8 BOM from imported partials" do
      # Without the strip, U+FEFF counts as an identifier char and embeds
      # invisibly into the partial's first selector (`\u{FEFF}.from-bom`),
      # which then never matches in any browser.
      css = compile_with({
        "sass/_bom.scss" => "\u{FEFF}.from-bom { color: red; }",
        "sass/main.scss" => ".before { margin: 0; }\n@import \"bom\";",
      }, "sass/main.scss")
      css.should contain("\n.from-bom {")
      css.should_not contain('\u{FEFF}')
    end

    it "strips a UTF-8 BOM from the entry file" do
      css = compile_with({
        "sass/main.scss" => "\u{FEFF}.a { color: red; }",
      }, "sass/main.scss")
      css.should start_with(".a {")
    end
  end
end
