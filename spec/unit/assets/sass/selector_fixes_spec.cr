# Selector handling: `&` inside selector pseudos, backslash escapes in
# selectors, and pseudo-element ordering after @extend unification.

require "../../../support/sass_helper"

private def compile_source(source : String) : String
  Hwaro::Assets::Sass.compile(source, "selectors.scss")
end

describe "Sass selector fixes" do
  describe "& inside a selector pseudo's argument" do
    it "substitutes the whole parent list once" do
      css = compile_source(".a, .b { :not(&) { c: d } }")
      css.should contain(":not(.a, .b) {")
      css.should_not contain(":not(.a),")
    end

    it "interleaves the parent list with the other arguments (dart-sass order)" do
      compile_source(".a, .b { :is(&, .h) { c: d } }").should contain(":is(.a, .h, .b) {")
    end

    it "applies a suffix to every parent and keeps the compound prefix" do
      compile_source(".a, .b { .x:not(&-y) { c: e } }").should contain(".x:not(.a-y, .b-y) {")
    end

    it "keeps a top-level & as a per-parent slot" do
      compile_source(".a, .b { & :not(&) { c: f } }").should contain(".a :not(.a, .b), .b :not(.a, .b) {")
    end

    it "recurses into nested selector pseudos" do
      compile_source(".a, .b { :not(:is(&)) { c: g } }").should contain(":not(:is(.a, .b)) {")
    end

    it "expands the selector list after of without repeating the nth formula" do
      compile_source(".a, .b { :nth-child(2n + 1 of & > .item, .extra) & { x: y } }").should eq(
        ":nth-child(2n + 1 of .a > .item, .extra, .b > .item) .a, :nth-child(2n + 1 of .a > .item, .extra, .b > .item) .b {\n  x: y;\n}\n")
    end

    it "resolves nth-last-child inside another pseudo under @at-root" do
      compile_source(".a, .b { @at-root :not(:nth-last-child(odd of &)) { x: y } }").should eq(
        ":not(:nth-last-child(odd of .a, .b)) {\n  x: y;\n}\n")
    end

    it "leaves a single parent unchanged" do
      compile_source(".a { :not(&) { c: d } }").should contain(":not(.a) {")
    end

    it "resolves the same way under @at-root" do
      compile_source(".a, .b { @at-root :not(&) { c: d } }").should contain(":not(.a, .b) {")
    end
  end

  describe "backslash escapes" do
    it "lets @extend target an escaped class name" do
      css = compile_source(".sm\\:flex { display: flex }\n.h\\:i { @extend .sm\\:flex; }")
      css.should contain(".sm\\:flex, .h\\:i {")
    end

    it "does not read an escaped dot as a class when extending" do
      ex = expect_raises(Hwaro::Assets::Sass::SyntaxError) do
        compile_source(".q\\.r { x: 1 }\n.s { @extend .r }")
      end
      ex.message.to_s.should contain("was not found")
    end

    it "keeps an escaped & literal in a nested selector" do
      compile_source(".f { .g\\&h { x: 1 } }").should contain(".f .g\\&h {")
    end

    it "does not split a selector list on an escaped comma" do
      compile_source(".p { .c\\,d, .e { x: y } }").should contain(".p .c\\,d, .p .e {")
    end

    it "recognizes a pseudo-class beginning with an escape at either rule depth" do
      compile_source(".button:\\68 over { x: y } .box { .button:\\68 over { x: y } }").should eq(
        ".button:\\68 over {\n  x: y;\n}\n\n.box .button:\\68 over {\n  x: y;\n}\n")
    end
  end

  describe "@extend unification" do
    it "puts pseudo-elements after pseudo-classes" do
      css = compile_source(".btn:hover { color: red }\n.icon::before { @extend .btn; content: \"x\" }")
      css.should contain(".btn:hover, .icon:hover::before {")
    end

    it "treats the legacy single-colon pseudo-elements the same way" do
      css = compile_source(".btn:hover { color: red }\n.i:after { @extend .btn; }")
      css.should contain(".i:hover:after")
    end
  end

  describe "@extend into selector pseudo arguments" do
    it "folds every extender into one rewritten selector (no factorial blow-up)" do
      extenders = (1..8).map { |n| ".e#{n} { @extend .a; }" }.join("\n")
      css = compile_source(".a { x: 1 }\n.k:not(.a) { u: 6 }\n:is(.a, .z) .q { v: 1 }\n#{extenders}")
      css.should contain(".k:not(.a), .k:not(.a, .e1, .e2, .e3, .e4, .e5, .e6, .e7, .e8) {")
      css.should contain(":is(.a, .z) .q, :is(.a, .z, .e1, .e2, .e3, .e4, .e5, .e6, .e7, .e8) .q {")
    end

    it "still resolves chained extends through a pseudo argument" do
      css = compile_source(".k:not(.a) { u: 6 }\n.a { x: 1 }\n.b { @extend .a }\n.c { @extend .b }")
      css.should contain(".k:not(.a), .k:not(.a, .b, .c) {")
    end

    it "extends every pseudo occurrence of the target in one selector" do
      extenders = (1..3).map { |n| ".e#{n} { @extend .a; }" }.join("\n")
      css = compile_source(".a { x: 1 }\n.w:not(.a):not(.a) { u: 6 }\n.v:not(.a):is(.a) { u: 7 }\n#{extenders}")
      css.should contain(".w:not(.a):not(.a), .w:not(.a, .e1, .e2, .e3):not(.a, .e1, .e2, .e3) {")
      css.should contain(".v:not(.a):is(.a), .v:not(.a, .e1, .e2, .e3):is(.a, .e1, .e2, .e3) {")
    end
  end

  describe "placeholders in selector pseudo arguments" do
    it "keeps the real arms of selector lists and discards wholly unmatched pseudos" do
      css = compile_source(<<-SCSS)
        .a:has(> :where(%missing, .live), > %another) { x: y; }
        .b:nth-child(odd of %missing, .live) { x: y; }
        .c:is(%missing) { x: y; }
        SCSS
      css.should eq(".a:has(> :where(.live)) {\n  x: y;\n}\n\n.b:nth-child(odd of .live) {\n  x: y;\n}\n")
    end

    it "removes a wholly unmatched negation while keeping its selector compound" do
      css = compile_source(".a :not(%missing) + :not(:is(%more)) { x: y; } .b:not(%missing, .disabled) { x: y; }")
      css.should eq(".a * + * {\n  x: y;\n}\n\n.b:not(.disabled) {\n  x: y;\n}\n")
    end

    it "keeps placeholder extensions inside their pseudo without reviving the original negation" do
      css = compile_source(<<-SCSS)
        .a:not(%hidden, .archived) { x: y; }
        .b:nth-child(odd of %hidden) { x: y; }
        .hidden { @extend %hidden; }
        SCSS
      css.should eq(".a:not(.hidden, .archived) {\n  x: y;\n}\n\n.b:nth-child(odd of .hidden) {\n  x: y;\n}\n")
    end

    it "keeps the descendant space after a selector escape during placeholder removal" do
      compile_source(".\\31  :is(%missing, .live) { x: y; }").should start_with(".\\31  :is(.live) {")
    end
  end

  describe "& inside an @at-root block" do
    it "still names the enclosing rule, through mixins too" do
      css = compile_source(<<-SCSS)
        @mixin striped { &.unstriped tbody { a: b; } }
        .a { @at-root { .x { y: z; } &.b { c: d; } .p & { q: r; } } }
        table { @at-root { @include striped; } }
        SCSS
      css.should contain(".x {\n  y: z;")
      css.should contain(".a.b {\n  c: d;")
      css.should contain(".p .a {\n  q: r;")
      css.should contain("table.unstriped tbody {\n  a: b;")
    end

    it "still names the enclosing rule inside a nested @at-root" do
      css = compile_source(<<-SCSS)
        .a { @at-root { @at-root { &.b { x: 1; } } } }
        .c { @at-root { @at-root .p & { y: 2; } } }
        SCSS
      css.should contain(".a.b {\n  x: 1;")
      css.should contain(".p .c {\n  y: 2;")
    end
  end
end
