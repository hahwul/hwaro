require "../../spec_helper"

describe Hwaro::Utils::JsMinifier do
  describe ".minify" do
    # =========================================================================
    # Single-line comment removal
    # =========================================================================
    it "removes single-line comments" do
      js = "var x = 1; // this is a comment\nvar y = 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// this is a comment")
      result.should contain("var x = 1;")
      result.should contain("var y = 2;")
    end

    it "ends a single-line comment at a lone CR or U+2028" do
      Hwaro::Utils::JsMinifier.minify("var a = 1; // c\rf(a);").should eq("var a = 1; \rf(a);")
      Hwaro::Utils::JsMinifier.minify("var a = 1; // c f(a);").should eq("var a = 1;  f(a);")
      Hwaro::Utils::JsMinifier.minify("var t = `${a // c\rb}`;").should eq("var t = `${a // c\rb}`;")
    end

    it "removes single-line comment at start of line" do
      js = "// full line comment\nvar x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("full line comment")
      result.should contain("var x = 1;")
    end

    it "removes multiple single-line comments" do
      js = "var a = 1; // comment 1\nvar b = 2; // comment 2\nvar c = 3;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("comment 1")
      result.should_not contain("comment 2")
      result.should contain("var a = 1;")
      result.should contain("var c = 3;")
    end

    it "removes single-line comment at very start of file" do
      js = "// first line\nvar x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("first line")
      result.should contain("var x = 1;")
    end

    it "removes single-line comment at end of file without trailing newline" do
      js = "var x = 1; // end"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// end")
      result.should contain("var x = 1;")
    end

    it "removes consecutive single-line comments" do
      js = "// line 1\n// line 2\n// line 3\nvar x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("line 1")
      result.should_not contain("line 2")
      result.should_not contain("line 3")
      result.should contain("var x = 1;")
    end

    # =========================================================================
    # Multi-line comment removal
    # =========================================================================
    it "removes multi-line comments" do
      js = "var x = 1; /* multi\nline\ncomment */ var y = 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("multi")
      result.should contain("var x = 1;")
      result.should contain("var y = 2;")
    end

    it "removes JSDoc-style comments" do
      js = "/**\n * @param {string} name\n * @returns {void}\n */\nfunction greet(name) {}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("@param")
      result.should contain("function greet(name)")
    end

    it "removes inline multi-line comment" do
      js = "var x = /* inline */ 5;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("inline")
      result.should contain("5;")
    end

    it "removes empty multi-line comment" do
      js = "/**/var x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var x = 1;")
    end

    it "removes adjacent multi-line comments" do
      js = "/* first *//* second */var x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("first")
      result.should_not contain("second")
      result.should contain("var x = 1;")
    end

    it "handles unterminated multi-line comment at end" do
      js = "var x = 1; /* unclosed"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var x = 1;")
    end

    it "removes comment with stars inside" do
      js = "/*** stars ***/\nvar x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("stars")
      result.should contain("var x = 1;")
    end

    # =========================================================================
    # Mixed comment styles
    # =========================================================================
    it "removes both single and multi-line comments" do
      js = "var a = 1; // single\nvar b = /* multi */ 2;\nvar c = 3; // another"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("single")
      result.should_not contain("multi")
      result.should_not contain("another")
      result.should contain("var a = 1;")
      result.should contain("var b =  2;")
      result.should contain("var c = 3;")
    end

    # =========================================================================
    # Double-quoted string preservation
    # =========================================================================
    it "preserves strings with // inside" do
      js = %(var url = "http://example.com";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("http://example.com")
    end

    it "preserves strings with /* inside" do
      js = %(var s = "/* not a comment */";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("/* not a comment */")
    end

    it "preserves strings with escaped double quotes" do
      js = %(var s = "he said \\"hello\\"";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("he said \\\"hello\\\"")
    end

    it "preserves empty double-quoted strings" do
      js = %(var s = "";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%(""))
    end

    it "preserves strings with backslashes" do
      js = %(var s = "path\\\\to\\\\file";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("path\\\\to\\\\file")
    end

    it "preserves string with backslash-n" do
      js = %(var s = "line1\\nline2";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("line1\\nline2")
    end

    # =========================================================================
    # Single-quoted string preservation
    # =========================================================================
    it "preserves single-quoted strings with //" do
      js = "var url = 'http://example.com';"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("http://example.com")
    end

    it "preserves escaped single quotes inside single-quoted string" do
      js = "var s = 'it\\'s fine';"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("it\\'s fine")
    end

    it "preserves empty single-quoted strings" do
      js = "var s = '';"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("''")
    end

    # =========================================================================
    # Template literal preservation
    # =========================================================================
    it "preserves template literals" do
      js = "var s = `hello ${name}`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`hello ${name}`")
    end

    it "preserves template literal with // inside" do
      js = "var s = `http://example.com/${path}`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("http://example.com/${path}")
    end

    it "preserves multi-line template literals" do
      js = "var s = `line1\nline2\nline3`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`line1\nline2\nline3`")
    end

    it "preserves template literal with escaped backtick" do
      js = "var s = `value is \\`quoted\\``;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("\\`quoted\\`")
    end

    it "preserves empty template literal" do
      js = "var s = ``;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("``")
    end

    it "preserves template literal with /* */ inside" do
      js = "var s = `/* template comment */`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("/* template comment */")
    end

    it "preserves template literal with complex interpolation" do
      js = "var s = `${a + b} and ${fn(c)}`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("${a + b}")
      result.should contain("${fn(c)}")
    end

    it "does not terminate early on a string containing '}' inside interpolation" do
      # The '}' inside the string literal must not be counted as the
      # interpolation's closing brace, which would close the template early
      # and strip the trailing `/* ... */` as a comment.
      js = "let a = `A${ ('}') + 'x' }B`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`A${ ('}') + 'x' }B`")
    end

    it "preserves object literals inside interpolation" do
      js = "let a = `v=${ {x: 1}.x }`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`v=${ {x: 1}.x }`")
    end

    it "preserves nested template literals and their comment-like content" do
      js = "let a = `A${ ('}') + `/* not a comment */` }B`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      # The nested template and its `/* ... */` body must survive intact.
      result.should contain("`/* not a comment */`")
      result.should contain("}B`")
    end

    it "is not misaligned by a backtick inside a block comment in an interpolation" do
      # The backtick inside the `/* ` */` comment must not be treated as a
      # nested template start; the template ends at its real backtick and the
      # trailing standalone comment is still stripped.
      js = "fn(`${a + /* ` */ 1}`); /* strip */ var x = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`${a + /* ` */ 1}`")
      result.should_not contain("strip")
    end

    it "is not misaligned by a backtick inside a line comment in an interpolation" do
      js = "var s = `${a // ` b\n}`; /* gone */ var z = 1;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`${a // ` b\n}`")
      result.should_not contain("gone")
    end

    # =========================================================================
    # Consecutive string and comment
    # =========================================================================
    it "handles string followed by comment on same line" do
      js = %(var s = "value"; // comment\nvar t = "other";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%(var s = "value";))
      result.should_not contain("comment")
      result.should contain(%(var t = "other";))
    end

    it "handles comment followed by string" do
      js = "/* comment */var s = 'hello';"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("comment")
      result.should contain("var s = 'hello';")
    end

    it "handles adjacent strings" do
      js = %(var a = "one" + "two";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%("one"))
      result.should contain(%("two"))
    end

    # =========================================================================
    # Blank line handling
    # =========================================================================
    it "removes blank lines" do
      js = "var x = 1;\n\n\n\nvar y = 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("\n\n")
    end

    it "removes trailing whitespace from lines" do
      js = "var x = 1;   \nvar y = 2;  "
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.each_line do |line|
        line.should eq(line.rstrip)
      end
    end

    it "removes lines that become empty after comment removal" do
      js = "var x = 1;\n// removed\nvar y = 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should eq("var x = 1;\nvar y = 2;")
    end

    # =========================================================================
    # Edge cases — empty/degenerate input
    # =========================================================================
    it "handles empty input" do
      Hwaro::Utils::JsMinifier.minify("").should eq("")
    end

    it "handles whitespace-only input" do
      Hwaro::Utils::JsMinifier.minify("   \n\n   \n  ").should eq("")
    end

    it "handles single-line-comment-only input" do
      Hwaro::Utils::JsMinifier.minify("// just a comment").should eq("")
    end

    it "handles multi-line-comment-only input" do
      Hwaro::Utils::JsMinifier.minify("/* just\na\ncomment */").should eq("")
    end

    it "handles single character input" do
      Hwaro::Utils::JsMinifier.minify("x").should eq("x")
    end

    it "handles input that is just a string" do
      js = %("hello")
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should eq(%("hello"))
    end

    it "handles input that is just a number" do
      Hwaro::Utils::JsMinifier.minify("42").should eq("42")
    end

    # =========================================================================
    # Operators involving /
    # =========================================================================
    it "preserves division operator" do
      js = "var x = 10 / 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("10 / 2")
    end

    it "preserves /= assignment operator" do
      js = "x /= 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("x /= 2;")
    end

    it "preserves division in expression" do
      js = "var ratio = width / height;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("width / height")
    end

    it "reads a slash after a postfix ++/-- as division" do
      js = "var r = i++ / 2; var s = `a\n// keep\nb`;\nvar t = j-- / 2 + \"a/b // c\";"
      Hwaro::Utils::JsMinifier.minify(js).should eq(js)
    end

    # =========================================================================
    # Real-world JS patterns
    # =========================================================================
    it "handles function declarations" do
      js = "function greet(name) {\n  // Say hello\n  console.log('Hello ' + name);\n}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("Say hello")
      result.should contain("function greet(name)")
      result.should contain("console.log")
    end

    it "handles arrow functions" do
      js = "const add = (a, b) => a + b; // adds two numbers"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("adds two numbers")
      result.should contain("const add = (a, b) => a + b;")
    end

    it "handles object literals" do
      js = "var obj = {\n  // Key\n  key: 'value',\n  num: 42\n};"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// Key")
      result.should contain("key: 'value'")
    end

    it "handles async/await" do
      js = "async function fetch() {\n  // Get data\n  const res = await get('/api');\n  return res;\n}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("Get data")
      result.should contain("async function")
      result.should contain("await get")
    end

    it "handles class definition" do
      js = "class Foo {\n  // constructor\n  constructor() {\n    this.x = 1;\n  }\n}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// constructor")
      result.should contain("class Foo")
      result.should contain("this.x = 1;")
    end

    it "handles destructuring" do
      js = "const { a, b } = obj; // destructure"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("destructure")
      result.should contain("const { a, b } = obj;")
    end

    it "handles ternary operator" do
      js = "var x = a > b ? a : b; // max"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// max")
      result.should contain("a > b ? a : b")
    end

    it "preserves JSON-like content" do
      js = %(var config = {"url": "http://api.example.com", "timeout": 5000};)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%("url": "http://api.example.com"))
      result.should contain(%("timeout": 5000))
    end

    it "handles regex-like pattern in string" do
      js = %(var pattern = "/test/gi";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%("/test/gi"))
    end

    it "handles switch statement" do
      js = "switch(x) {\n  case 1: // first\n    break;\n  default:\n    break;\n}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// first")
      result.should contain("case 1:")
    end

    it "handles for loop" do
      js = "for (var i = 0; i < 10; i++) {\n  // loop\n  console.log(i);\n}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// loop")
      result.should contain("i < 10")
    end

    # =========================================================================
    # Unicode
    # =========================================================================
    it "preserves unicode in strings" do
      js = %(var name = "한글 이름";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%("한글 이름"))
    end

    it "preserves unicode in identifiers" do
      js = "var π = 3.14159;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var π = 3.14159;")
    end

    it "preserves emoji in strings" do
      js = %(var msg = "Hello 👋 World";)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain(%("Hello 👋 World"))
    end

    # =========================================================================
    # CRLF handling
    # =========================================================================
    it "handles CRLF line endings" do
      js = "var x = 1; // comment\r\nvar y = 2;\r\n"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should_not contain("// comment")
      result.should contain("var x = 1;")
      result.should contain("var y = 2;")
    end

    # =========================================================================
    # Idempotence
    # =========================================================================
    it "idempotent: minifying already-minified JS produces same output" do
      js = "var x = 1;\nvar y = 2;\nfunction f(a) { return a; }"
      pass1 = Hwaro::Utils::JsMinifier.minify(js)
      pass2 = Hwaro::Utils::JsMinifier.minify(pass1)
      pass1.should eq(pass2)
    end

    # =========================================================================
    # Large input
    # =========================================================================
    it "handles large JS with many lines" do
      lines = (1..200).map { |i| "var v#{i} = #{i}; // comment #{i}" }
      js = lines.join("\n")
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var v1 = 1;")
      result.should contain("var v200 = 200;")
      result.should_not contain("// comment")
    end

    # =========================================================================
    # Unterminated constructs
    # =========================================================================
    it "handles unterminated string at end of input" do
      js = %(var s = "unterminated)
      result = Hwaro::Utils::JsMinifier.minify(js)
      # Should not crash, output something reasonable
      result.should contain("var s = ")
    end

    it "handles unterminated single-quoted string" do
      js = "var s = 'unterminated"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var s = ")
    end

    it "handles unterminated template literal" do
      js = "var s = `unterminated"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var s = ")
    end

    it "handles */ without opening /*" do
      js = "var x = 1; */ var y = 2;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var x = 1;")
      # The */ is just literal characters
      result.should contain("*/")
    end

    it "handles nested braces inside template literal interpolation" do
      js = "var s = `${obj.map(x => { return x; })}`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("`${obj.map(x => { return x; })}`")
    end

    it "handles multiple template literal interpolations" do
      js = "var s = `${a} + ${b} = ${a + b}`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("${a}")
      result.should contain("${b}")
      result.should contain("${a + b}")
    end

    it "handles comment-like pattern in template literal" do
      js = "var s = `// not a comment\n/* also not */`;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("// not a comment")
      result.should contain("/* also not */")
    end

    it "preserves regex-like division after parenthesis" do
      js = "var x = (a + b) / c;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("(a + b) / c")
    end

    it "handles string with backslash at end" do
      js = %(var s = "end\\\\"; var x = 1;)
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("var x = 1;")
    end

    # =========================================================================
    # Regex literal preservation
    # =========================================================================
    it "preserves regex literal in assignment" do
      js = "var re = /foo/gi;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("/foo/gi")
    end

    it "preserves regex literal after operator" do
      js = "if (/bar/.test(x)) {}"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("/bar/.test(x)")
    end

    it "preserves regex literal after comma" do
      js = "fn(a, /pattern/)"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("/pattern/")
    end

    it "preserves regex with escaped slash" do
      js = "var re = /foo\\/bar/;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("/foo\\/bar/")
    end

    it "treats slash after identifier as division" do
      js = "var x = a / b;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("a / b")
    end

    it "treats slash after closing paren as division" do
      js = "var x = (a + b) / c;"
      result = Hwaro::Utils::JsMinifier.minify(js)
      result.should contain("(a + b) / c")
    end

    # =========================================================================
    # Block-comment removal must leave a token separator (A1)
    # =========================================================================
    it "keeps tokens separated when a block comment sits between them" do
      result = Hwaro::Utils::JsMinifier.minify("return/*x*/g(1)")
      result.should eq("return g(1)")
    end

    it "keeps the function keyword separated from its name across a block comment" do
      result = Hwaro::Utils::JsMinifier.minify("function/*c*/name(){}")
      result.should eq("function name(){}")
    end

    it "emits a newline for a block comment containing a line terminator (ASI)" do
      # A multi-line comment counts as a LineTerminator for automatic
      # semicolon insertion, so `return /*…*/ 42` must stay `return` and
      # `42` on separate lines — collapsing to one line changes semantics.
      ['\n', '\r', '\u2028', '\u2029'].each do |line_terminator|
        result = Hwaro::Utils::JsMinifier.minify("return /*#{line_terminator}*/ 42")
        result.should eq("return\n 42")
      end
    end

    it "handles terser-style pure annotations without fusing tokens" do
      result = Hwaro::Utils::JsMinifier.minify("return/*#__PURE__*/e(t)")
      result.should eq("return e(t)")
    end

    # Regression: a regex after `return` (and the other expression keywords)
    # was read as division, so a `/*` or `//` inside its body opened a
    # "comment" that swallowed the rest of the file — every later file of the
    # bundle included.
    it "keeps regex literals that follow an expression keyword" do
      src = "function g(u){ return /\\/*$/.test(u) }\nwindow.ok = 1;"
      result = Hwaro::Utils::JsMinifier.minify(src)
      result.should contain("return /\\/*$/.test(u)")
      result.should contain("window.ok = 1;")

      %w[typeof void throw case delete in instanceof new do else].each do |kw|
        Hwaro::Utils::JsMinifier.minify("x = #{kw} /a\\/\\/b/;\nlast()").should contain("last()")
      end
    end

    it "keeps a regex after default or extends" do
      Hwaro::Utils::JsMinifier.minify("export default /a//b/;\nlast()").should contain("/a//b/")
      Hwaro::Utils::JsMinifier.minify("export default /a//b/;\nlast()").should contain("last()")
      Hwaro::Utils::JsMinifier.minify("class A extends /a//b/ {}\nlast()").should contain("/a//b/")
      Hwaro::Utils::JsMinifier.minify("class A extends /a//b/ {}\nlast()").should contain("last()")
      Hwaro::Utils::JsMinifier.minify("export default 1 / 2 // note\nw = 1").should eq("export default 1 / 2\nw = 1")
      Hwaro::Utils::JsMinifier.minify("v = o.default / 2 // note\nw = 1").should eq("v = o.default / 2\nw = 1")
    end

    it "still treats a keyword-named property or identifier before a slash as division" do
      Hwaro::Utils::JsMinifier.minify("v = o.return / 2 // note\nw = 1").should eq("v = o.return / 2\nw = 1")
      Hwaro::Utils::JsMinifier.minify("v = of / 2 // note\nw = 1").should eq("v = of / 2\nw = 1")
      Hwaro::Utils::JsMinifier.minify("for (; of / 2 > 0;) break; // note\nw = 1").should eq("for (; of / 2 > 0;) break;\nw = 1")
    end

    it "keeps a regex at the start of a for-of iterable" do
      src = %q(for (const item of /[/*]/.test("*") ? [1, 2] : []) consume(item);)
      Hwaro::Utils::JsMinifier.minify(src + "\ndone();").should eq(src + "\ndone();")
      src = %q(for (const [item]/* binding */of /* iterable */ /[/*]/.test("*") ? [[1]] : []) consume(item);)
      Hwaro::Utils::JsMinifier.minify(src + "\ndone();").should contain(%q(/[/*]/.test("*")))
      Hwaro::Utils::JsMinifier.minify(src + "\ndone();").should contain("done();")
    end

    # Regression: the regex-or-division call looked back from the slash over
    # spaces and tabs only, so a division after a line break, a comment or a
    # string literal read as a regex. That "regex" ended at the first `/`
    # inside a later string, the string's closing quote then opened a new
    # one, and the next real string's `//` was stripped as a comment.
    it "reads a slash after a line break, comment or literal as division" do
      src = "var z = n\n  / m; var s = 'a/b';\nvar u = 'http://x';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      Hwaro::Utils::JsMinifier.minify("var h = 8 /* half */ / 2; var u = 'a/b'; var v = 'http://y';")
        .should eq("var h = 8  / 2; var u = 'a/b'; var v = 'http://y';")
      ["'6'", %("6"), "`6`"].each do |lit|
        src = "var d = #{lit} / 2; var s = 'a/b';\nvar u = 'http://z';"
        Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      end
    end

    it "still reads a slash after return on the previous line as a regex" do
      src = "function f(s) { return\n/'/.test(s) }\nvar u = 'http://x';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
    end

    # Regression: every `)` read as the end of an expression, so a regex
    # opening the body of an `if`/`while`/`for`/`with` was taken for a
    # division and the quote in its body opened a string that ran on.
    it "reads a slash after a statement head's closing paren as a regex" do
      src = "if (ok) /'/.test(s) && go()\nvar u = 'http://x';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      src = "while (i--) /\"/.exec(s)\nfor (;;) /'/g.exec(t)\nvar u = 'http://y';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
    end

    it "still reads a slash after a call's or member's closing paren as division" do
      src = "var a = f(x) / 2, b = o.if(y) / 3, c = (if_ok) / 4; var u = 'a/b';\nvar v = 'http://z';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      src = "if ((n) / 2 > 1) go() // c\nvar w = 'p/q';"
      Hwaro::Utils::JsMinifier.minify(src).should eq("if ((n) / 2 > 1) go()\nvar w = 'p/q';")
    end

    it "reads a slash after yield or await as a regex" do
      src = "function* g() { yield /a'/ }\nvar u = 'http://x';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      src = "async function h() { return await /b'/ }\nvar u = 'http://x';"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
    end

    it "leaves division after an object, function or class expression intact" do
      ["{ valueOf() { return 8 } }", "function () {}", "class {}"].each do |expression|
        src = "const value = #{expression} / 2; const route = 'a/b'; const url = 'http://example.test';\nlog(value, url);"
        Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      end
    end

    it "leaves division after sloppy-script identifiers await and yield intact" do
      %w[await yield].each do |name|
        src = "var #{name} = 8; const value = #{name} / 2; const route = 'a/b'; const url = 'http://example.test';\nlog(value, url);"
        Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      end
    end

    it "recognizes a regex at the start of a for-await-of loop body" do
      source = %q((async () => { for /* loop */ await (const x of [1]) /[/*]/.test('*') && consume(x); done(); })();)
      result = Hwaro::Utils::JsMinifier.minify(source)
      result.should contain(%q(/[/*]/.test('*')))
      result.should contain("done();")
      result.should_not contain("/* loop */")
    end

    it "preserves nested template text after an ambiguous regex inside interpolation" do
      head = %q(log(`${(() => { if (true) /[}}]/.test("}"); return `keep /* raw */`; })()}`);)
      iterable = %q(log(`${(() => { for (const x of /[}}]/.test("}") ? [1] : []) return `keep /* raw */ ${x}`; })()}`);)
      [head, iterable].each { |src| Hwaro::Utils::JsMinifier.minify(src).should eq(src) }
    end

    it "keeps division after a comment inside an interpolated expression" do
      src = %q(const value = `${amount /* half */ / 2}`;)
      Hwaro::Utils::JsMinifier.minify(src + " // external comment").should eq(src)
    end

    # Regression: an unescaped `/` inside a regex character class ended the
    # literal early, and its real closing `\//` then read as a `//` comment
    # that dropped the rest of the line (npm's own `/^[^\\/]*\//` broke).
    it "keeps a slash inside a regex character class" do
      src = "const p = path.replace(/^[^\\\\/]*\\//, '')\nnext()"
      Hwaro::Utils::JsMinifier.minify(src).should eq(src)
      Hwaro::Utils::JsMinifier.minify("var r = /[/]x/; // c\ngo()").should eq("var r = /[/]x/;\ngo()")
      Hwaro::Utils::JsMinifier.minify("var t = `${ s.replace(/[/]/g, '-') }` // c").should eq("var t = `${ s.replace(/[/]/g, '-') }`")
    end

    # Regression: `#in`, `#new`, `#do`, ... are private class members, not
    # keywords, but the keyword check only excluded a preceding `.`, so the
    # division after `this.#in` opened a regex that swallowed the line.
    it "treats a slash after a keyword-named private field as division" do
      %w[in new do delete typeof return].each do |kw|
        Hwaro::Utils::JsMinifier.minify("v = this.##{kw} / 2 // note\nw = 1").should eq("v = this.##{kw} / 2\nw = 1")
      end
      Hwaro::Utils::JsMinifier.minify("class A { #in = 4; h() { return this.#in / 2 / 1 } }\nok()").should contain("ok()")
    end

    it "leaves a counterfeit out-of-range JSPL placeholder token intact" do
      # A real template literal makes protected_spans non-empty so the restore
      # gsub actually runs; the bogus \x00JSPL999\x00 token has an out-of-range
      # index, so the bounds guard emits it unchanged rather than raising.
      # If the guard regressed, minify would raise IndexError here and fail.
      result = Hwaro::Utils::JsMinifier.minify("var t = `hi`; var s = \"\u{0}JSPL999\u{0}\";")
      result.should contain("\u{0}JSPL999\u{0}") # bogus token survives verbatim
      result.should contain("`hi`")              # real template literal restored
    end
  end
end
