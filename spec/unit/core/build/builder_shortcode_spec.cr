require "../../../spec_helper"
require "../../../../src/core/build/builder"
require "../../../../src/content/processors/filters/html_filter"

# Reopen Builder to expose private methods for testing
module Hwaro::Core::Build
  class Builder
    def test_parse_shortcode_args_jinja(args_str)
      parse_shortcode_args_jinja(args_str)
    end

    def test_process_shortcodes_jinja(content, templates, context, shortcode_results = nil, crinja_env_override = nil)
      process_shortcodes_jinja(content, templates, context, shortcode_results, crinja_env_override: crinja_env_override)
    end

    def test_render_shortcode_result(name, args_str, templates, context, shortcode_results, fallback, warn_missing = true, extra_args = nil, crinja_env_override = nil, warnings = nil)
      render_shortcode_result(name, args_str, templates, context, shortcode_results, fallback, warn_missing: warn_missing, extra_args: extra_args, crinja_env_override: crinja_env_override, warnings: warnings)
    end

    def test_replace_shortcode_placeholders(html, shortcode_results)
      replace_shortcode_placeholders(html, shortcode_results)
    end

    def test_render_shortcode_jinja(template, args, context, crinja_env_override = nil, warnings = nil)
      render_shortcode_jinja(template, args, context, crinja_env_override: crinja_env_override, warnings: warnings)
    end

    def test_render_shortcode_jinja_with_name(template, args, context, name, crinja_env_override, warnings)
      render_shortcode_jinja(template, args, context, crinja_env_override: crinja_env_override, shortcode_name: name, warnings: warnings)
    end

    def test_set_template_paths(paths)
      @template_paths = paths
    end

    def test_control_tag_open?(tag : String) : Bool
      m = BLOCK_OPEN_RE.match(tag) || raise "#{tag.inspect} does not match BLOCK_OPEN_RE"
      control_tag_open?(m)
    end

    def test_warn_hugo_shortcode_syntax(raw, path)
      warn_hugo_shortcode_syntax(raw, path)
    end
  end
end

describe Hwaro::Core::Build::Builder do
  describe "#parse_shortcode_args_jinja" do
    it "parses quoted and unquoted arguments" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja("key1=\"value 1\" key2='value 2' key3=value3")

      args["key1"].should eq("value 1")
      args["key2"].should eq("value 2")
      args["key3"].should eq("value3")
    end

    it "handles empty arguments" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja("")
      args.should be_empty
    end

    it "handles nil arguments" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(nil)
      args.should be_empty
    end

    it "parses arguments with whitespace" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja("key1 = \"value1\"  key2=  'value2'")

      args["key1"].should eq("value1")
      args["key2"].should eq("value2")
    end

    # Regression: `"([^"]*)"` stopped at the first escaped quote, so a caption
    # containing the delimiter silently became a truncated value ending in a
    # stray backslash — and the comma inside it re-split the argument list, so
    # every later argument was lost too.
    it "resolves an escaped quote inside a double-quoted value" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%q(caption="The \"big\" reveal", color="c"))

      args["caption"].should eq(%q(The "big" reveal))
      args["color"].should eq("c")
    end

    it "keeps a comma that sits inside an escaped-quote run" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%q(label="a\"b,c", color="c"))

      args["label"].should eq(%q(a"b,c))
      args["color"].should eq("c")
    end

    it "resolves an escaped quote inside a single-quoted value" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%q(label='it\'s here', color='c'))

      args["label"].should eq("it's here")
      args["color"].should eq("c")
    end

    it "unescapes a doubled backslash" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%q(label="back\\slash"))
      args["label"].should eq(%q(back\slash))
    end

    # Only \\ \" \' are escapes; anything else keeps its backslash so Windows
    # paths and LaTeX-ish text survive a round trip.
    it "leaves a non-escape backslash verbatim" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%q(a="C:\new", b="\alpha"))

      args["a"].should eq(%q(C:\new))
      args["b"].should eq(%q(\alpha))
    end

    it "unescapes positional quoted arguments too" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%q("say \"hi\""))
      args["_0"].should eq(%q(say "hi"))
    end
  end

  describe "#process_shortcodes_jinja" do
    it "processes block shortcodes" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div class=\"note\">{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "{% note(type=\"warning\") %}This is important{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<div class=\"note\">This is important</div>")
    end

    it "renders markdown in a block shortcode body via markdownify (the scaffold alert pattern)" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      Hwaro::Content::Processors::Filters::HtmlFilters.register(env)
      templates = {"shortcodes/alert" => "<div class=\"alert\">{{ body | markdownify }}</div>"}
      context = {} of String => Crinja::Value

      content = "{% alert(type=\"info\") %}This is **bold** text{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<strong>bold</strong>")
      result.should_not contain("**bold**")
    end

    it "expands a block shortcode named after a Jinja keyword when it uses call syntax" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/include" => "<div class=\"inc\">{{ body }}</div>"}
      context = {} of String => Crinja::Value

      # `{% include(...) %}` is unambiguous shortcode-call syntax — Jinja's
      # own include form (`{% include "x.html" %}`) never matches the block
      # opener regex, so a user shortcode named `include` must keep working.
      content = "{% include(name=\"promo\") %}text{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<div class=\"inc\">text</div>")
      result.should_not contain("{% include")
    end

    it "expands a block shortcode whose hyphenated name starts with a Jinja keyword" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/include-code" => "<pre>{{ body }}</pre>"}
      context = {} of String => Crinja::Value

      content = "{% include-code(file=\"x\") %}code{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<pre>code</pre>")
      result.should_not contain("{% include-code")
    end

    it "pairs a block shortcode whose body contains Jinja control tags" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div class=\"note\">{{ body }}</div>"}
      context = {} of String => Crinja::Value

      # {% if %}/{% endif %} inside the body must not count toward block
      # nesting — previously {% endif %} matched as an opener, the {% end %}
      # was never paired, and the whole shortcode leaked as literal text.
      content = "{% note(type=\"info\") %}before {% if title %}x{% endif %} after{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<div class=\"note\">")
      result.should contain("before")
      result.should contain("after")
      result.should_not contain("{% note")
    end

    it "accepts named closers like {% endnote %}" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div class=\"note\">{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "{% note(type=\"info\") %}Named closer works{% endnote %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<div class=\"note\">Named closer works</div>")
    end

    # The named-closer normalizer used a keyword lookahead with no word
    # boundary, so `{% endcallout %}` was read as the Jinja `call` closer and
    # left alone. The block parser then never found a `{% end %}` and the raw
    # shortcode source leaked verbatim into the published page.
    %w[callout iframe setup format blockquote rawdata withdraw commentary doable fromage].each do |name|
      it "expands a block shortcode named '#{name}' closed by {% end#{name} %}" do
        builder = Hwaro::Core::Build::Builder.new
        env = Crinja.new
        templates = {"shortcodes/#{name}" => "<div class=\"x\">{{ body }}</div>"}
        context = {} of String => Crinja::Value

        content = "{% #{name}(type=\"info\") %}Body{% end#{name} %}"
        result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
        result.should eq("<div class=\"x\">Body</div>")
      end
    end

    %w[include-code if-banner do-not-translate].each do |name|
      it "expands a hyphenated block shortcode named '#{name}'" do
        builder = Hwaro::Core::Build::Builder.new
        env = Crinja.new
        templates = {"shortcodes/#{name}" => "<div>{{ body }}</div>"}
        context = {} of String => Crinja::Value

        content = "{% #{name}(type=\"i\") %}Body{% end#{name} %}"
        result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
        result.should eq("<div>Body</div>")
      end
    end

    it "leaves Jinja control closers untouched while normalizing shortcode closers" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div>{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "{% note() %}{% if x %}A{% endif %}{% for i in y %}B{% endfor %}{% endnote %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should eq("<div>{% if x %}A{% endif %}{% for i in y %}B{% endfor %}</div>")
    end

    it "leaves a bare {% raw %} block untouched" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      content = "{% raw %}{{ x }}{% endraw %}"
      result = builder.test_process_shortcodes_jinja(content, {} of String => String, {} of String => Crinja::Value, crinja_env_override: env)
      result.should eq(content)
    end

    it "keeps raw shortcode examples intact when a fenced block is inside the raw region" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      content = "{% raw %}\n{{ youtube(id=\"literal-id\") }}\n```text\nfence\n```\n{% endraw %}"

      result = builder.test_process_shortcodes_jinja(
        content,
        {} of String => String,
        {} of String => Crinja::Value,
        crinja_env_override: env,
      )

      result.should contain("{{ youtube(id=\"literal-id\") }}")
      result.should_not contain("<iframe")
    end

    # Raw tags are case-sensitive, as in Crinja: `{% RAW %}` is not a raw
    # block, so the fence around a shortcode inside it must still protect
    # that shortcode instead of pulling it into an unmasked raw chunk.
    it "treats an uppercase {% RAW %} around a fence as ordinary text" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      content = "{% RAW %}\n```text\n{{ youtube(id=\"x\") }}\n```\n{% ENDRAW %}"
      results = {} of String => String

      result = builder.test_process_shortcodes_jinja(
        content,
        {} of String => String,
        {} of String => Crinja::Value,
        results,
        crinja_env_override: env,
      )

      result.should eq(content)
      results.should be_empty
    end

    it "processes explicit shortcode calls" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/youtube" => "<iframe src=\"https://youtube.com/embed/{{ id }}\"></iframe>"}
      context = {} of String => Crinja::Value

      content = "{{ shortcode(\"youtube\", id=\"abc123\") }}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<iframe src=\"https://youtube.com/embed/abc123\"></iframe>")
    end

    it "processes direct shortcode calls" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/greeting" => "<p>Hello {{ name }}!</p>"}
      context = {} of String => Crinja::Value

      content = "{{ greeting(name=\"World\") }}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<p>Hello World!</p>")
    end

    it "skips shortcodes inside backtick code fences" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div>{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "```\n{{ shortcode(\"note\", text=\"skip\") }}\n```"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("{{ shortcode(\"note\", text=\"skip\") }}")
    end

    it "skips shortcodes inside tilde code fences" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div>{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "~~~\n{{ shortcode(\"note\", text=\"skip\") }}\n~~~"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("{{ shortcode(\"note\", text=\"skip\") }}")
    end

    it "processes shortcodes outside code fences but skips inside" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/greeting" => "<p>{{ name }}</p>"}
      context = {} of String => Crinja::Value

      content = "{{ greeting(name=\"before\") }}\n```\n{{ greeting(name=\"inside\") }}\n```\n{{ greeting(name=\"after\") }}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<p>before</p>")
      result.should contain("{{ greeting(name=\"inside\") }}")
      result.should contain("<p>after</p>")
    end

    it "still skips fenced shortcodes after a Crinja control tag (block_depth regression)" do
      # A `{% set %}` (and other Crinja control tags) must NOT count toward
      # block-shortcode depth; otherwise the unbalanced tag pins depth > 0 and
      # the following code fence is never recognized, expanding the fenced
      # shortcode example instead of showing it verbatim.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div>{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "{% set x = \"1\" %}\n\n```\n{{ shortcode(\"note\", text=\"skip\") }}\n```"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("{{ shortcode(\"note\", text=\"skip\") }}")
      result.should_not contain("<div>skip</div>")
    end

    it "keeps a shortcode literal in indented code after a blockquote ends a list" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/hi" => "hi {{ name }}"}
      context = {} of String => Crinja::Value

      content = "- item one\n- item two\n\n> A note after the list.\n\n    code block {{ hi(name=\"x\") }}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain(%(code block {{ hi(name="x") }}))
    end

    it "keeps a shortcode literal in indented code after an unclosed HTML comment in a list" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/hi" => "hi {{ name }}"}
      context = {} of String => Crinja::Value

      content = "- item one\n  <!-- draft note, never closed\n\nText after list.\n\n    code {{ hi(name=\"x\") }}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain(%(code {{ hi(name="x") }}))
    end

    it "expands shortcodes inside raw HTML code blocks" do
      # Raw <pre>/<script>/<textarea> blocks are opaque to the Markdown
      # extensions only; shortcode expansion has always run inside them
      # (a shortcode that fills a <pre> or a <script> config is a
      # supported pattern), and so does the pre-filter.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/greeting" => "hi {{ name }}"}
      context = {} of String => Crinja::Value

      %w[pre script textarea].each do |tag|
        content = "<#{tag}>\n{{ greeting(name=\"raw\") }}\n</#{tag}>"
        result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
        result.should contain("hi raw")
        result.should_not contain("greeting(")
      end
    end

    it "expands a block shortcode whose opener sits inside a raw HTML block" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<b>{{ body }}</b>"}
      context = {} of String => Crinja::Value

      content = "<pre>\n{% note %}\ninside\n{% end %}\n</pre>"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<b>")
      result.should_not contain("{% note %}")
    end

    it "keeps a fenced code block inside a block shortcode body intact" do
      # The original block-shortcode-wraps-a-fence fix must still hold: the
      # whole block (including its fenced body) stays together and renders.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/note" => "<div class=\"note\">{{ body }}</div>"}
      context = {} of String => Crinja::Value

      content = "{% note %}\nintro\n\n```ruby\nputs 1\n```\n{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<div class=\"note\">")
      result.should_not contain("{% note %}")
      result.should_not contain("{% end %}")
    end

    it "stores results in shortcode_results when provided" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/test" => "<b>{{ val }}</b>"}
      context = {} of String => Crinja::Value
      shortcode_results = {} of String => String

      content = "{{ test(val=\"hello\") }}"
      result = builder.test_process_shortcodes_jinja(content, templates, context, shortcode_results, crinja_env_override: env)
      result.should contain("<!--HWARO-SHORTCODE-PLACEHOLDER-")
      shortcode_results.size.should eq(1)
      shortcode_results.values.first.should eq("<b>hello</b>")
    end
  end

  describe "#render_shortcode_result" do
    it "renders a shortcode template and returns HTML" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/box" => "<div>{{ text }}</div>"}
      context = {} of String => Crinja::Value

      result = builder.test_render_shortcode_result(
        "box", "text=\"content\"", templates, context, nil, "fallback", crinja_env_override: env
      )
      result.should eq("<div>content</div>")
    end

    it "stores result as placeholder when shortcode_results provided" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/box" => "<div>{{ text }}</div>"}
      context = {} of String => Crinja::Value
      shortcode_results = {} of String => String

      result = builder.test_render_shortcode_result(
        "box", "text=\"hi\"", templates, context, shortcode_results, "fallback", crinja_env_override: env
      )
      result.should eq("<!--HWARO-SHORTCODE-PLACEHOLDER-0-->")
      shortcode_results["<!--HWARO-SHORTCODE-PLACEHOLDER-0-->"].should eq("<div>hi</div>")
    end

    it "drops the call as an HTML comment when template not found" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      # Regression for https://github.com/hahwul/hwaro/issues/480 — the
      # original `{{ missing() }}` text used to leak through as the
      # fallback; replace it with a source-only HTML comment so readers
      # don't see broken text and search.json doesn't index it.
      result = builder.test_render_shortcode_result(
        "missing", nil, templates, context, nil, "{{ missing() }}", warn_missing: false, crinja_env_override: env
      )
      result.should eq("<!-- hwaro: missing shortcode 'missing' -->")
    end

    it "passes Crinja-function names through verbatim so the page template can resolve them" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      env.functions["env"] = Crinja.function { |_| Crinja::Value.new("") }
      templates = {} of String => String
      context = {} of String => Crinja::Value

      # `env(...)`, `asset(...)`, `url_for(...)`, … aren't shortcodes —
      # they're template-engine functions that the page template
      # evaluates later. The shortcode processor must leave them alone.
      result = builder.test_render_shortcode_result(
        "env", "name=\"FOO\"", templates, context, nil, %({{ env(name="FOO") }}), crinja_env_override: env
      )
      result.should eq(%({{ env(name="FOO") }}))
    end

    it "passes extra_args to the template" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/wrap" => "<div>{{ body }}</div>"}
      context = {} of String => Crinja::Value
      extra = {"body" => "inner content"}

      result = builder.test_render_shortcode_result(
        "wrap", nil, templates, context, nil, "fallback", extra_args: extra, crinja_env_override: env
      )
      result.should eq("<div>inner content</div>")
    end
  end

  # A built-in call that omits a required slot still renders — into markup
  # nobody can use (`https://codepen.io//embed/abc`, `<img src="">`) — and the
  # build exits 0, so the only symptom used to be a dead embed on the page.
  describe "#render_shortcode_result missing built-in arguments" do
    it "warns and names the required argument" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      context = {} of String => Crinja::Value
      warnings = [] of String

      log = with_captured_log do
        builder.test_render_shortcode_result(
          "codepen", "id=\"abc\"", {} of String => String, context, nil, "fallback",
          crinja_env_override: env, warnings: warnings
        )
      end

      log.to_s.should contain("missing required argument `user`")
      warnings.size.should eq(1)
      warnings.first.should contain("codepen")
    end

    it "treats a blank value as missing" do
      builder = Hwaro::Core::Build::Builder.new
      warnings = [] of String
      builder.test_render_shortcode_result(
        "youtube", "id=\"   \"", {} of String => String, {} of String => Crinja::Value, nil,
        "fallback", crinja_env_override: Crinja.new, warnings: warnings
      )
      warnings.size.should eq(1)
    end

    it "stays quiet when every required argument is present" do
      builder = Hwaro::Core::Build::Builder.new
      warnings = [] of String
      builder.test_render_shortcode_result(
        "gist", "user=\"octo\", id=\"abc\"", {} of String => String, {} of String => Crinja::Value,
        nil, "fallback", crinja_env_override: Crinja.new, warnings: warnings
      )
      warnings.should be_empty
    end

    it "stays quiet for the positional form, which fills the same slots" do
      builder = Hwaro::Core::Build::Builder.new
      warnings = [] of String
      builder.test_render_shortcode_result(
        "gist", "\"octo\", \"abc\"", {} of String => String, {} of String => Crinja::Value,
        nil, "fallback", crinja_env_override: Crinja.new, warnings: warnings
      )
      warnings.should be_empty
    end

    # A file in templates/shortcodes/ defines its own contract, even when it
    # shadows a built-in name.
    it "stays quiet when a user template overrides the built-in" do
      builder = Hwaro::Core::Build::Builder.new
      warnings = [] of String
      templates = {"shortcodes/youtube" => "<div class=\"mine\">{{ id }}</div>"}
      result = builder.test_render_shortcode_result(
        "youtube", "", templates, {} of String => Crinja::Value, nil, "fallback",
        crinja_env_override: Crinja.new, warnings: warnings
      )
      result.should contain("class=\"mine\"")
      warnings.should be_empty
    end
  end

  describe "#replace_shortcode_placeholders" do
    it "reuses the source when only code examples and unknown placeholders match" do
      builder = Hwaro::Core::Build::Builder.new
      results = {"<!--HWARO-SHORTCODE-PLACEHOLDER-0-->" => "unused"}
      html = "<code>&lt;!--HWARO-SHORTCODE-PLACEHOLDER-0--&gt;</code><!--HWARO-SHORTCODE-PLACEHOLDER-99-->"
      builder.test_replace_shortcode_placeholders(html, results).same?(html).should be_true
    end

    it "preserves byte offsets across adjacent, repeated, empty and nested replacements" do
      builder = Hwaro::Core::Build::Builder.new
      a, b, c = (0..2).map { |i| "<!--HWARO-SHORTCODE-PLACEHOLDER-#{i}-->" }
      large = "🔔한글" * 1000
      results = {a => large, b => "", c => "<b>#{a}</b>"}
      html = "앞#{a}#{b}#{a}#{b}#{c}끝#{b}"
      builder.test_replace_shortcode_placeholders(html, results).should eq("앞#{large}#{large}<b>#{large}</b>끝")
    end

    it "keeps code examples literal beside escaped, bare and raw forms of the same token" do
      builder = Hwaro::Core::Build::Builder.new
      token = "HWARO-SHORTCODE-PLACEHOLDER-0"
      results = {"<!--#{token}-->" => "<em>♬</em>"}
      code = "<code>&lt;!–#{token}–&gt;</code>"
      escaped = "&lt;em&gt;♬&lt;/em&gt;"
      html = "#{code} &lt;!–#{token}--&gt; !--#{token}-- <!--#{token}-->"
      builder.test_replace_shortcode_placeholders(html, results).should eq("#{code} #{escaped} #{escaped} <em>♬</em>")
    end

    it "replaces placeholders with rendered HTML" do
      builder = Hwaro::Core::Build::Builder.new
      results = {
        "<!--HWARO-SHORTCODE-PLACEHOLDER-0-->" => "<b>bold</b>",
        "<!--HWARO-SHORTCODE-PLACEHOLDER-1-->" => "<i>italic</i>",
      }

      html = "<p><!--HWARO-SHORTCODE-PLACEHOLDER-0--> and <!--HWARO-SHORTCODE-PLACEHOLDER-1--></p>"
      output = builder.test_replace_shortcode_placeholders(html, results)
      output.should eq("<p><b>bold</b> and <i>italic</i></p>")
    end

    it "returns html unchanged when results are empty" do
      builder = Hwaro::Core::Build::Builder.new
      results = {} of String => String

      html = "<p>no placeholders</p>"
      output = builder.test_replace_shortcode_placeholders(html, results)
      output.should eq("<p>no placeholders</p>")
    end

    it "keeps unmatched placeholders as-is" do
      builder = Hwaro::Core::Build::Builder.new
      results = {
        "<!--HWARO-SHORTCODE-PLACEHOLDER-0-->" => "<b>found</b>",
      }

      html = "<!--HWARO-SHORTCODE-PLACEHOLDER-0--> <!--HWARO-SHORTCODE-PLACEHOLDER-99-->"
      output = builder.test_replace_shortcode_placeholders(html, results)
      output.should eq("<b>found</b> <!--HWARO-SHORTCODE-PLACEHOLDER-99-->")
    end

    it "does not restore a placeholder comment the author wrote in the source" do
      # The token is a plain in-band HTML comment, so a literal copy in
      # markdown (an imported WordPress/Jekyll post, a page documenting
      # hwaro) is byte-identical to one we emitted and used to be swapped
      # for an UNRELATED shortcode's rendered HTML. Processing drops the
      # authored copy instead, so only the emitted token is restored.
      builder = Hwaro::Core::Build::Builder.new
      templates = {"shortcodes/t" => "<b>SECRET-{{ _0 }}</b>"}
      results = {} of String => String
      literal = "#{Hwaro::Core::Build::ShortcodeProcessor::SHORTCODE_PLACEHOLDER_PREFIX}0" \
                "#{Hwaro::Core::Build::ShortcodeProcessor::SHORTCODE_PLACEHOLDER_SUFFIX}"
      processed = builder.test_process_shortcodes_jinja(
        %(Literal in source: #{literal}\n\nReal call: {{ t("real") }}\n),
        templates,
        {} of String => Crinja::Value,
        results,
      )
      output = builder.test_replace_shortcode_placeholders(processed, results)
      output.scan("<b>SECRET-real</b>").size.should eq(1)
      output.should_not contain("HWARO-SHORTCODE-PLACEHOLDER")
    end

    it "aliases the placeholder regex that InlineMarkdown stashes" do
      # InlineMarkdown owns the matching regex; the processor owns the
      # emitted text. Pin them together so neither can drift.
      placeholder = "#{Hwaro::Core::Build::ShortcodeProcessor::SHORTCODE_PLACEHOLDER_PREFIX}0" \
                    "#{Hwaro::Core::Build::ShortcodeProcessor::SHORTCODE_PLACEHOLDER_SUFFIX}"
      Hwaro::Core::Build::ShortcodeProcessor::SHORTCODE_PLACEHOLDER_RE.matches?(placeholder).should be_true
    end

    it "keeps placeholders unescaped through InlineMarkdown.render" do
      out = Hwaro::Content::Processors::InlineMarkdown.render(
        "a <!--HWARO-SHORTCODE-PLACEHOLDER-0--> b <!-- more -->"
      )
      out.should contain("<!--HWARO-SHORTCODE-PLACEHOLDER-0-->")
      # Ordinary comments still escape like any other cell text.
      out.should contain("&lt;!-- more --&gt;")
    end

    it "restores a backticked placeholder as literal code text" do
      # A placeholder inside a code span must display literally — never be
      # substituted with rendered HTML by the post-Markdown pass.
      out = Hwaro::Content::Processors::InlineMarkdown.render(
        "use `<!--HWARO-SHORTCODE-PLACEHOLDER-0-->` here"
      )
      out.should contain("<code>&lt;!--HWARO-SHORTCODE-PLACEHOLDER-0--&gt;</code>")
      out.should_not contain("<code><!--")
    end

    it "does not restore raw placeholders into image/link attributes" do
      # Raw comments inside alt/src/href would let the post-Markdown pass
      # inject rendered HTML into an attribute value (in-band injection).
      out = Hwaro::Content::Processors::InlineMarkdown.render(
        "![<!--HWARO-SHORTCODE-PLACEHOLDER-0-->](a.png) [x](<!--HWARO-SHORTCODE-PLACEHOLDER-1-->)"
      )
      out.should contain(%(alt="&lt;!--HWARO-SHORTCODE-PLACEHOLDER-0--&gt;"))
      out.should_not contain(%(alt="<!--))
      out.should_not contain(%(href="<!--))
    end

    it "resolves shortcodes inside table cells, definitions, and footnotes" do
      # End-to-end pipe: shortcode substitution → Markdown → placeholder
      # replace. The placeholder used to be HTML-escaped by the inline
      # renderer for all three surfaces, leaking
      # `&lt;!--HWARO-SHORTCODE-PLACEHOLDER-N--&gt;` into the page.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/badge" => "<em>badge</em>"}
      context = {} of String => Crinja::Value
      results = {} of String => String

      content = <<-MD
        | col |
        |-----|
        | {{ badge() }} |

        Term
        : has a {{ badge() }} definition

        Body text.[^1]

        [^1]: footnote with {{ badge() }}
        MD
      substituted = builder.test_process_shortcodes_jinja(content, templates, context, results, crinja_env_override: env)
      rendered, _ = Hwaro::Processor::Markdown.render(substituted, markdown_config: Hwaro::Models::MarkdownConfig.new)
      output = builder.test_replace_shortcode_placeholders(rendered, results)

      output.scan("<em>badge</em>").size.should eq 3
      output.should_not contain("HWARO-SHORTCODE-PLACEHOLDER")
    end

    it "restores placeholders Markd escaped or unbracketed, but not ones displayed in code" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/val" => "{{ v }}"}
      context = {} of String => Crinja::Value
      results = {} of String => String

      content = <<-MD
        [docs]({{ val(v="/docs/") }}) [r]

        [r]: {{ val(v="/ref/") }}

        ![x](/a.png "{{ val(v="c\\"ap") }}")

        :::note {{ val(v="T&i") }}
        body
        :::

        Escaped \\{{ val(v="lit") }} and `<!--HWARO-SHORTCODE-PLACEHOLDER-0-->`
        MD
      substituted = builder.test_process_shortcodes_jinja(content, templates, context, results, crinja_env_override: env)
      md = Hwaro::Models::MarkdownConfig.new
      md.containers = true
      rendered, _ = Hwaro::Processor::Markdown.render(substituted, markdown_config: md)
      output = builder.test_replace_shortcode_placeholders(rendered, results)

      output.should contain(%(<a href="/docs/">docs</a>))
      output.should contain(%(<a href="/ref/">r</a>))
      output.should contain(%(title="c&quot;ap"))
      # A container title is inline Markdown, so shortcode output lands in
      # it as raw HTML, the same as in a paragraph.
      output.should contain(%(<p class="admonition-title">T&i</p>))
      output.should contain("Escaped lit")
      output.should contain("<code>&lt;!--HWARO-SHORTCODE-PLACEHOLDER-0--&gt;</code>")
      output.scan("HWARO-SHORTCODE-PLACEHOLDER").size.should eq(1)
    end

    it "restores an escaped placeholder that smart punctuation rewrote" do
      # Smart punctuation turned the escaped token's `--` into en dashes, so
      # `\{{ … }}` shipped `&lt;!–HWARO-SHORTCODE-PLACEHOLDER-0–&gt;`.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/val" => "<b>{{ v }}</b>"}
      context = {} of String => Crinja::Value
      results = {} of String => String
      substituted = builder.test_process_shortcodes_jinja(%(Escaped \\{{ val(v="lit") }} -- "q"\n), templates, context, results, crinja_env_override: env)
      md = Hwaro::Models::MarkdownConfig.new
      md.smart_punctuation = true
      rendered, _ = Hwaro::Processor::Markdown.render(substituted, markdown_config: md)
      output = builder.test_replace_shortcode_placeholders(rendered, results)
      output.should eq("<p>Escaped &lt;b&gt;lit&lt;/b&gt; – “q”</p>\n")
    end

    it "does not wrap block-level shortcode output in <p> when on its own line" do
      # End-to-end pipe: shortcode substitution → Markdown → placeholder replace.
      # Regression test for https://github.com/hahwul/hwaro/issues/473.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/block" => "<div class=\"my-block\">Block</div>"}
      context = {} of String => Crinja::Value
      results = {} of String => String

      content = "Some paragraph.\n\n{{ block() }}\n\nAnother paragraph.\n"
      substituted = builder.test_process_shortcodes_jinja(content, templates, context, results, crinja_env_override: env)
      rendered, _ = Hwaro::Processor::Markdown.render(substituted)
      output = builder.test_replace_shortcode_placeholders(rendered, results)

      output.should contain("<div class=\"my-block\">Block</div>")
      output.should_not contain("<p><div")
      output.should_not contain("</div></p>")
    end

    it "keeps a shortcode at the start of a line inline when text follows it" do
      # The placeholder comment opened a raw HTML block there: it cut the
      # paragraph and left the rest of the line unrendered.
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {
        "shortcodes/badge" => %(<span class="b">{{ t }}</span>),
        "shortcodes/block" => %(<div class="my-block">Block</div>),
      }
      context = {} of String => Crinja::Value
      results = {} of String => String

      content = <<-MD
        Some *intro* text
        {{ badge(t="NEW") }} continued *emphasis* ~~old~~

        {{ badge(t="FIRST") }} at **start** with `code` $x$

        - {{ badge(t="LI") }} list *item*

        {{ block() }} {{ badge(t="Z") }}

        {{ badge(t="S") }} ~~gone~~ then *em*

        {{ badge(t="M") }} $y$ then *em2*

        MD
      substituted = builder.test_process_shortcodes_jinja(content, templates, context, results, crinja_env_override: env)
      md_config = Hwaro::Models::MarkdownConfig.new
      md_config.math = true
      rendered, _ = Hwaro::Processor::Markdown.render(substituted, markdown_config: md_config)
      output = builder.test_replace_shortcode_placeholders(rendered, results)

      output.should contain(%(<p>Some <em>intro</em> text\n<span class="b">NEW</span> continued <em>emphasis</em> <del>old</del></p>))
      output.should contain(%(<p><span class="b">FIRST</span> at <strong>start</strong> with <code>code</code> <span class="math math-inline">))
      output.should contain(%(<li><span class="b">LI</span> list <em>item</em></li>))
      # Placeholders alone on their line still form a raw HTML block.
      output.should contain(%(\n<div class="my-block">Block</div> <span class="b">Z</span>\n))
      output.should_not contain(%(<p><div))
      # hwaro's own passes run on that line too, and their `<del>`/math
      # spans do not turn it back into a raw HTML block.
      output.should contain(%(<p><span class="b">S</span> <del>gone</del> then <em>em</em></p>))
      output.should contain(%(<p><span class="b">M</span> <span class="math math-inline">\\(y\\)</span> then <em>em2</em></p>))
    end
  end

  describe "#render_shortcode_jinja" do
    it "renders a template with args and context" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      template = "<span>{{ greeting }} {{ name }}</span>"
      args = {"name" => "World"}
      context = {"greeting" => Crinja::Value.new("Hello")} of String => Crinja::Value

      result = builder.test_render_shortcode_jinja(template, args, context, crinja_env_override: env)
      result.should eq("<span>Hello World</span>")
    end

    it "returns a visible HTML-comment marker on template syntax error" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      template = "{% if %}"
      args = {} of String => String
      context = {} of String => Crinja::Value

      # Not an empty string: silently vanishing output made mid-edit
      # template errors invisible during serve (the rebuild "succeeded").
      result = builder.test_render_shortcode_jinja(template, args, context, crinja_env_override: env)
      result.should eq("<!-- hwaro: template error in shortcode -->")
    end

    it "records the template error in the warnings sink when provided" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      warnings = [] of String

      builder.test_render_shortcode_jinja("{% if %}", {} of String => String, {} of String => Crinja::Value, crinja_env_override: env, warnings: warnings)
      warnings.size.should eq(1)
      warnings.first.should contain("Template error in shortcode")
    end

    it "keeps source locations distinct for identical shortcode templates" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      builder.test_set_template_paths({
        "shortcodes/first"  => "templates/shortcodes/first.html",
        "shortcodes/second" => "templates/shortcodes/second.html",
      })
      template = "<div>{{ text.foo.bar }}</div>"
      context = {} of String => Crinja::Value
      warnings = [] of String

      first = expect_raises(Crinja::Error) do
        builder.test_render_shortcode_jinja_with_name(template, {"text" => "a"}, context, "first", env, warnings)
      end
      second = expect_raises(Crinja::Error) do
        builder.test_render_shortcode_jinja_with_name(template, {"text" => "b"}, context, "second", env, warnings)
      end

      first.message.not_nil!.should contain("first.html:1")
      second.message.not_nil!.should contain("second.html:1")
    end

    it "isolates assignments and restores shadowed arguments between shortcode calls" do
      builder = Hwaro::Core::Build::Builder.new
      vars = {"title" => Crinja::Value.new("page"), "name" => Crinja::Value.new("original")}
      templates = {
        "shortcodes/change" => "{{ name }}{% set title = 'local' %}{% set extra = 'added' %}{{ title }}",
        "shortcodes/read"   => "{{ name }}:{{ title }}:{{ extra | default('none') }}",
      }
      input = %({{ change(name="arg") }}|{{ read() }})
      builder.test_process_shortcodes_jinja(input, templates, vars).should eq("arglocal|original:page:none")
      vars.size.should eq(2)
    end

    it "restores the page and environment after a shortcode fails following an assignment" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      root = env.context
      vars = {"title" => Crinja::Value.new("page"), "text" => Crinja::Value.new("original")}
      expect_raises(Crinja::Error) do
        builder.test_render_shortcode_jinja("{% set title = 'local' %}{{ text.foo.bar }}", {"text" => "arg"}, vars, env)
      end
      env.context.same?(root).should be_true
      vars.should eq({"title" => Crinja::Value.new("page"), "text" => Crinja::Value.new("original")})
    end

    it "args override context values" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      template = "{{ val }}"
      args = {"val" => "from_args"}
      context = {"val" => Crinja::Value.new("from_context")} of String => Crinja::Value

      result = builder.test_render_shortcode_jinja(template, args, context, crinja_env_override: env)
      result.should eq("from_args")
    end
  end

  describe "positional arguments" do
    it "parses positional string arguments as _0, _1, etc" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%("warning", "Be careful!"))
      args["_0"].should eq("warning")
      args["_1"].should eq("Be careful!")
    end

    it "parses single positional argument" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%("hello"))
      args["_0"].should eq("hello")
    end

    it "prefers named args when = is present" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%(type="warning"))
      args["type"].should eq("warning")
      args.has_key?("_0").should be_false
    end

    it "keeps positional args when mixed with named args" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%("dQw4w9WgXcQ", width="560"))
      args["_0"].should eq("dQw4w9WgXcQ")
      args["width"].should eq("560")
    end

    it "keeps a comma inside a quoted positional value" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%("warning", "Be careful, really!"))
      args["_0"].should eq("warning")
      args["_1"].should eq("Be careful, really!")
    end

    it "does not misparse a URL query = inside a positional value as a named arg" do
      builder = Hwaro::Core::Build::Builder.new
      args = builder.test_parse_shortcode_args_jinja(%("https://example.com/watch?v=abc&t=10"))
      args["_0"].should eq("https://example.com/watch?v=abc&t=10")
    end

    it "renders shortcode with positional args" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      template = "{{ _0 }}: {{ _1 }}"
      args = {"_0" => "alert", "_1" => "message"}
      context = {} of String => Crinja::Value

      result = builder.test_render_shortcode_jinja(template, args, context, crinja_env_override: env)
      result.should eq("alert: message")
    end

    it "fills positional slots in order, skipping slots already provided by name" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      context = {} of String => Crinja::Value

      # gist's positional params are [user, id, file]; `user` is named, so
      # the lone positional must land in `id` — indexing purely by
      # positional order aliased it back onto the occupied user slot and
      # silently dropped it.
      content = %({{ gist(user="octocat", "abc123") }})
      result = builder.test_process_shortcodes_jinja(content, {} of String => String, context, crinja_env_override: env)
      result.should contain("gist.github.com/octocat/abc123.js")
    end

    # Regression for https://github.com/hahwul/hwaro/issues/479
    # docs/writing/shortcodes.md advertises `{{ youtube("ID") }}` as the
    # positional form for built-in shortcodes, but the templates only read
    # named slots (`{{ id }}`), so the positional value never reached them.
    # The dispatcher should alias each `_N` to the corresponding named slot
    # for built-in shortcodes that declare a positional parameter list.
    it "aliases _0 to the primary named arg for built-in youtube" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      context = {} of String => Crinja::Value

      content = %({{ youtube("dQw4w9WgXcQ") }})
      result = builder.test_process_shortcodes_jinja(content, {} of String => String, context, crinja_env_override: env)
      result.should contain("youtube.com/embed/dQw4w9WgXcQ")
      result.should_not contain("youtube.com/embed/\"")
      result.should_not contain("youtube.com/embed/ ")
    end

    it "aliases _0 and _1 for built-in shortcodes with two-arg signatures" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      context = {} of String => Crinja::Value

      # gist signature: user, id, [file]
      result = builder.test_process_shortcodes_jinja(
        %({{ gist("octocat", "abc123") }}),
        {} of String => String, context, crinja_env_override: env)
      result.should contain("gist.github.com/octocat/abc123.js")
    end

    it "still uses named args when the user mixes them" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      context = {} of String => Crinja::Value

      # Named takes precedence; no positional should leak in.
      result = builder.test_process_shortcodes_jinja(
        %({{ youtube(id="named-id") }}),
        {} of String => String, context, crinja_env_override: env)
      result.should contain("youtube.com/embed/named-id")
    end
  end

  describe "nested block shortcodes" do
    # Regression for https://github.com/hahwul/hwaro/issues/478
    # Inner block shortcodes were rendered into `shortcode_results` under
    # their own placeholder, then embedded literally in the outer's body.
    # The single-pass `replace_shortcode_placeholders` only resolved the
    # outer placeholder, leaving the inner one as
    # `<!--HWARO-SHORTCODE-PLACEHOLDER-N-->` in the final HTML.
    it "resolves inner-block placeholders inside outer-block bodies" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {
        "shortcodes/alert"   => %(<div class="alert">{{ body }}</div>),
        "shortcodes/callout" => %(<span class="cb">{{ body }}</span>),
      }
      shortcode_results = {} of String => String
      content = "{% alert %}outer with {% callout %}inner{% end %}{% end %}"

      processed = builder.test_process_shortcodes_jinja(
        content, templates, {} of String => Crinja::Value, shortcode_results, env
      )
      final = builder.test_replace_shortcode_placeholders(processed, shortcode_results)

      final.should contain(%(<div class="alert">))
      final.should contain(%(<span class="cb">inner</span>))
      final.should_not contain("HWARO-SHORTCODE-PLACEHOLDER")
    end

    it "resolves nesting up to MAX_SHORTCODE_NESTING levels" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {
        "shortcodes/wrap" => %(<x>{{ body }}</x>),
      }
      shortcode_results = {} of String => String
      content = "{% wrap %}1{% wrap %}2{% wrap %}3{% wrap %}4{% end %}{% end %}{% end %}{% end %}"

      processed = builder.test_process_shortcodes_jinja(
        content, templates, {} of String => Crinja::Value, shortcode_results, env
      )
      final = builder.test_replace_shortcode_placeholders(processed, shortcode_results)

      final.should eq("<x>1<x>2<x>3<x>4</x></x></x></x>")
      final.should_not contain("HWARO-SHORTCODE-PLACEHOLDER")
    end
  end

  describe "nested shortcodes" do
    it "processes shortcodes nested inside block body" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new

      templates = {
        "shortcodes/outer" => "<div>{{ body }}</div>",
        "shortcodes/inner" => "<em>{{ text }}</em>",
      }
      context = {} of String => Crinja::Value
      content = "{% outer() %}{{ inner(text=\"nested\") }}{% end %}"

      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<div>")
      result.should contain("<em>nested</em>")
    end
  end

  describe "markdown in shortcode body" do
    it "passes raw body to shortcode template without automatic markdown conversion" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new

      templates = {
        "shortcodes/note" => "<div class=\"note\">{{ body }}</div>",
      }
      context = {} of String => Crinja::Value
      content = "{% note() %}\n**bold** text\n{% end %}"

      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      # Body is passed as-is; markdown conversion is the template's responsibility
      result.should contain("**bold** text")
      result.should contain("note")
    end
  end

  describe "built-in shortcodes" do
    it "renders youtube shortcode without user template" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ youtube(id="dQw4w9WgXcQ") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("youtube.com/embed/dQw4w9WgXcQ")
      result.should_not contain("?start=")
      result.should contain("iframe")
    end

    it "renders youtube shortcode with start parameter" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ youtube(id="dQw4w9WgXcQ", start="30") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("youtube.com/embed/dQw4w9WgXcQ?start=30")
    end

    it "renders vimeo shortcode without user template" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ vimeo(id="123456789") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("player.vimeo.com/video/123456789")
    end

    it "renders gist shortcode without user template" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ gist(user="octocat", id="abc123") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("gist.github.com/octocat/abc123.js")
    end

    it "renders gist shortcode with file parameter" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ gist(user="octocat", id="abc123", file="hello.rb") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("abc123.js?file=hello.rb")
    end

    it "renders alert shortcode as block" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      # The builtin alert pipes `body` through markdownify (parity with the
      # scaffold override), so the bare test env needs the HTML filters.
      Hwaro::Content::Processors::Filters::HtmlFilters.register(env)
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({% alert(type="warning", title="Caution") %}Be careful!{% end %})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("sc-alert--warning")
      result.should contain("Caution")
      result.should contain("Be careful!")
    end

    it "renders callout shortcode as alias for alert" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      Hwaro::Content::Processors::Filters::HtmlFilters.register(env)
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({% callout(type="tip") %}A helpful tip{% end %})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("sc-alert--tip")
      result.should contain("A helpful tip")
    end

    it "renders figure shortcode" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ figure(src="/img/photo.jpg", alt="A photo", caption="My caption") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("sc-figure")
      result.should contain(%(/img/photo.jpg))
      result.should contain("My caption")
    end

    it "renders tweet shortcode" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ tweet(user="jack", id="20") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("twitter.com/jack/status/20")
      result.should contain("twitter-tweet")
    end

    it "renders codepen shortcode" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {} of String => String
      context = {} of String => Crinja::Value

      content = %({{ codepen(user="chriscoyier", id="gfdDu") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("codepen.io/chriscoyier/embed/gfdDu")
    end

    it "user template overrides built-in shortcode" do
      builder = Hwaro::Core::Build::Builder.new
      env = Crinja.new
      templates = {"shortcodes/youtube" => "<custom>{{ id }}</custom>"}
      context = {} of String => Crinja::Value

      content = %({{ youtube(id="test123") }})
      result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
      result.should contain("<custom>test123</custom>")
      result.should_not contain("iframe")
    end
  end

  describe "nested block shortcodes" do
    it "handles nested block shortcodes of the same type" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/box" => "<div class=\"box\">{{ body }}</div>",
      }
      context = {} of String => Crinja::Value

      content = "{% box %}outer {% box %}inner{% end %} after{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context)
      result.should contain("<div class=\"box\">inner</div>")
      result.should contain("outer")
      result.should contain("after")
    end

    it "handles unmatched end tag gracefully" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/note" => "<span>{{ body }}</span>",
      }
      context = {} of String => Crinja::Value

      content = "{% end %} {% note %}hello{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context)
      result.should contain("{% end %}")
      result.should contain("<span>hello</span>")
    end

    it "emits opening tag as literal when no matching end" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/wrap" => "<div>{{ body }}</div>",
      }
      context = {} of String => Crinja::Value

      content = "{% wrap %}no end tag"
      result = builder.test_process_shortcodes_jinja(content, templates, context)
      result.should contain("{% wrap %}")
      result.should contain("no end tag")
    end

    it "stops body recursion at MAX_SHORTCODE_NESTING depth" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/box"  => "<div class=\"box\">{{ body }}</div>",
        "shortcodes/note" => "<span class=\"note\">{{ body }}</span>",
      }
      context = {} of String => Crinja::Value

      # Build 6 nested box levels + inner note + box: total 8 opens.
      # At depth=5, the outermost remaining block (box) is rendered, but its
      # body ({% note %}{% box %}deep{% end %}{% end %}) is NOT recursively
      # processed because depth(5) >= MAX_SHORTCODE_NESTING(5).
      content = "{% box %}{% box %}{% box %}{% box %}{% box %}{% box %}{% note %}{% box %}deep{% end %}{% end %}{% end %}{% end %}{% end %}{% end %}{% end %}{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context)

      # The outer 6 box levels should all be rendered as <div>
      result.scan("<div class=\"box\">").size.should eq(6)
      # The inner shortcodes beyond depth limit remain as raw text
      result.should contain("{% note %}{% box %}deep{% end %}{% end %}")
      # The note template was NOT applied
      result.should_not contain("<span class=\"note\">")
    end

    it "processes nested shortcodes within depth limit" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/box" => "<div class=\"box\">{{ body }}</div>",
      }
      context = {} of String => Crinja::Value

      # 2 levels deep — well within limit
      content = "{% box %}{% box %}hello{% end %}{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context)
      result.should eq("<div class=\"box\"><div class=\"box\">hello</div></div>")
    end

    it "handles multiple unmatched end tags" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/note" => "<span>{{ body }}</span>",
      }
      context = {} of String => Crinja::Value

      content = "{% end %}{% end %}{% note %}text{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context)
      result.should contain("{% end %}")
      result.should contain("<span>text</span>")
    end

    it "renders block shortcode with empty body" do
      builder = Hwaro::Core::Build::Builder.new
      templates = {
        "shortcodes/empty" => "<section>{{ body }}</section>",
      }
      context = {} of String => Crinja::Value

      content = "{% empty %}{% end %}"
      result = builder.test_process_shortcodes_jinja(content, templates, context)
      result.should eq("<section></section>")
    end
  end

  describe "#warn_hugo_shortcode_syntax" do
    # Hugo-style `{{< name >}}` shortcodes silently HTML-escape if left to
    # reach Markdown, so authors migrating from Hugo see `{{&lt; alert &gt;}}`
    # in their rendered pages and have no clue why. The build emits a
    # one-line warning per page that lists distinct shortcode names so the
    # message is actionable in the log.
    it "warns once per page and lists each distinct Hugo shortcode name" do
      builder = Hwaro::Core::Build::Builder.new
      io = IO::Memory.new
      original_io = Hwaro::Logger.io
      Hwaro::Logger.io = io
      begin
        raw = <<-MD
          # Page

          {{< alert type="warning" >}}body{{< /alert >}}
          {{< youtube id="abc" >}}
          {{< alert type="info" >}}other{{< /alert >}}
          MD
        builder.test_warn_hugo_shortcode_syntax(raw, "content/hugo.md")
      ensure
        Hwaro::Logger.io = original_io
      end
      output = io.to_s
      output.should contain("Hugo-style shortcode syntax")
      output.should contain("content/hugo.md")
      # `alert` should appear exactly once even though it's used twice.
      output.scan("alert").size.should eq(1)
      output.should contain("youtube")
      output.should contain("Crinja syntax")
      # The message must show BOTH conversion forms: self-closing shortcodes
      # (youtube/figure/gist) map to `{{ name(...) }}`, paired ones to the
      # block `{% name(...) %}…{% end %}`. Advising the block form for a
      # self-closing shortcode yields an unclosed tag that renders literally.
      output.should contain("{{ name(arg=\"v\") }}")
      output.should contain("{% name(arg=\"v\") %}")
    end

    # Regression: documented Hugo-migration examples live in fenced code
    # blocks and inline code spans; scanning the raw source without fence
    # awareness warned on every such page even though the fenced `{{<` never
    # reaches Markdown as a live shortcode.
    it "does not warn when {{< appears only inside a fenced code block" do
      builder = Hwaro::Core::Build::Builder.new
      io = IO::Memory.new
      original_io = Hwaro::Logger.io
      Hwaro::Logger.io = io
      begin
        raw = <<-MD
          # Migrating from Hugo

          Hugo used this syntax:

          ```
          {{< youtube id="abc" >}}
          {{< alert type="info" >}}body{{< /alert >}}
          ```

          Done.
          MD
        builder.test_warn_hugo_shortcode_syntax(raw, "content/doc.md")
      ensure
        Hwaro::Logger.io = original_io
      end
      io.to_s.should be_empty
    end

    it "does not warn when {{< appears only inside inline code" do
      builder = Hwaro::Core::Build::Builder.new
      io = IO::Memory.new
      original_io = Hwaro::Logger.io
      Hwaro::Logger.io = io
      begin
        builder.test_warn_hugo_shortcode_syntax(
          "Hugo's `{{< youtube id=\"abc\" >}}` form is not supported.",
          "content/doc.md")
      ensure
        Hwaro::Logger.io = original_io
      end
      io.to_s.should be_empty
    end

    it "still warns for a real Hugo shortcode outside fences on a page that also has fenced examples" do
      builder = Hwaro::Core::Build::Builder.new
      io = IO::Memory.new
      original_io = Hwaro::Logger.io
      Hwaro::Logger.io = io
      begin
        raw = <<-MD
          ```
          {{< fencedname id="x" >}}
          ```

          {{< youtube id="abc" >}}
          MD
        builder.test_warn_hugo_shortcode_syntax(raw, "content/mixed.md")
      ensure
        Hwaro::Logger.io = original_io
      end
      output = io.to_s
      output.should contain("Hugo-style shortcode syntax")
      output.should contain("youtube")
      output.should_not contain("fencedname")
    end

    it "stays silent when content has no Hugo-style shortcodes" do
      builder = Hwaro::Core::Build::Builder.new
      io = IO::Memory.new
      original_io = Hwaro::Logger.io
      Hwaro::Logger.io = io
      begin
        # Plain Crinja syntax must not trip the Hugo warner.
        builder.test_warn_hugo_shortcode_syntax("{% alert(type=\"warn\") %}body{% end %}", "content/ok.md")
      ensure
        Hwaro::Logger.io = original_io
      end
      io.to_s.should be_empty
    end
  end
end

describe "Jinja control tags with parenthesized expressions" do
  # `{% if (a and b) or (c) %}` matches BLOCK_OPEN_RE's `name(...)` branch, and
  # the classifier used to take any parenthesized form for a shortcode call.
  # The blog scaffold's post.html carries exactly that condition, so every
  # build of it logged a bogus "Block shortcode '{% if %}' is never closed".
  it "classifies a keyword with a parenthesized condition as a Jinja control tag" do
    builder = Hwaro::Core::Build::Builder.new
    builder.test_control_tag_open?("{% if (page.lower and page.lower.section == page.section) or (page.higher) %}").should be_true
    builder.test_control_tag_open?("{% if (x and (y or z)) %}").should be_true
    builder.test_control_tag_open?("{% elif (a) %}").should be_true
    builder.test_control_tag_open?("{% if(a) or (b) %}").should be_true
    builder.test_control_tag_open?("{% endif %}").should be_true
  end

  it "still classifies a keyword-named shortcode in call syntax as a shortcode" do
    builder = Hwaro::Core::Build::Builder.new
    builder.test_control_tag_open?("{% include(name=\"promo\") %}").should be_false
    builder.test_control_tag_open?("{% include(name=\"promo\", kind=\"(x)\") %}").should be_false
    builder.test_control_tag_open?("{% include(label=\"a) b\") %}").should be_false
    builder.test_control_tag_open?("{% if-banner(type=\"i\") %}").should be_false
    builder.test_control_tag_open?("{% note() %}").should be_false
  end

  it "leaves a parenthesized Jinja if-expression alone and still expands a later block shortcode" do
    builder = Hwaro::Core::Build::Builder.new
    env = Crinja.new
    templates = {"shortcodes/note" => "<div class=\"note\">{{ body }}</div>"}
    context = {} of String => Crinja::Value

    content = "{% if (page.lower and page.lower.section == page.section) or (page.higher) %}nav{% endif %}\n{% note() %}Body{% end %}"
    result = builder.test_process_shortcodes_jinja(content, templates, context, crinja_env_override: env)
    result.should eq("{% if (page.lower and page.lower.section == page.section) or (page.higher) %}nav{% endif %}\n<div class=\"note\">Body</div>")
  end
end
