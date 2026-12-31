require "../../spec_helper"

# Guards for src/ext/crinja_render_perf.cr — the byte-compat render-path
# patches to the vendored Crinja runtime. These pin the semantics the
# patches must preserve: what may and may not be fragment-cached, that
# cached output is served only for the identical collection object, and
# that iteration-scope reuse cannot leak state between iterations or
# renders.
describe "ext/crinja_render_perf" do
  describe "for-loop fragment cache" do
    it "returns identical output when the same loop re-renders over the same collection object" do
      env = Crinja.new
      pages = Crinja::Value.new([
        Crinja::Value.new({"title" => Crinja::Value.new("A")}),
        Crinja::Value.new({"title" => Crinja::Value.new("B")}),
      ] of Crinja::Value)
      template = env.from_string("{% for p in items %}[{{ p.title }}:{{ loop.index }}/{{ loop.length }}]{% endfor %}")

      first = template.render({"items" => pages})
      second = template.render({"items" => pages})

      first.should eq("[A:1/2][B:2/2]")
      second.should eq(first)
      # The second render must have come from the cache (entry present).
      env.__for_fragment_cache.size.should eq(1)
    end

    it "does not serve a cached fragment for a different collection object" do
      env = Crinja.new
      template = env.from_string("{% for x in items %}{{ x }};{% endfor %}")
      a = Crinja::Value.new([Crinja::Value.new(1), Crinja::Value.new(2)] of Crinja::Value)
      b = Crinja::Value.new([Crinja::Value.new(9)] of Crinja::Value)

      template.render({"items" => a}).should eq("1;2;")
      template.render({"items" => b}).should eq("9;")
      template.render({"items" => a}).should eq("1;2;")
    end

    it "does not cache a body that reads variables outside the loop bindings" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new(1), Crinja::Value.new(2)] of Crinja::Value)
      template = env.from_string("{% for x in items %}{{ outer }}{{ x }}{% endfor %}")

      template.render({"items" => items, "outer" => "p1-"}).should eq("p1-1p1-2")
      # A stale cache would replay p1- here.
      template.render({"items" => items, "outer" => "p2-"}).should eq("p2-1p2-2")
      env.__for_fragment_cache.size.should eq(0)
    end

    it "does not cache bodies with binding tags, filters, or calls" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new("a")] of Crinja::Value)
      {
        "{% for x in items %}{% set y = x %}{{ y }}{% endfor %}",
        "{% for x in items %}{% for y in x %}{{ y }}{% endfor %}{% endfor %}",
        "{% for x in items %}{{ x | upper }}{% endfor %}",
        "{% for x in items %}{{ range(2) }}{% endfor %}",
        "{% for x in items %}{% if x %}{{ x | upper }}{% endif %}{% endfor %}",
        "{% for x in items %}{% if x | length %}{{ x }}{% endif %}{% endfor %}",
      }.each do |source|
        template = env.from_string(source)
        template.render({"items" => items})
        env.__for_fragment_cache.size.should eq(0)
      end
    end

    it "caches a body whose if/elif/else conditions read only loop bindings" do
      env = Crinja.new
      items = Crinja::Value.new((1..5).map { |i| Crinja::Value.new(i) })
      template = env.from_string(
        "{% for x in items %}{% if loop.index <= 2 %}<{{ x }}>{% elif x == 4 %}" \
        "[{{ x }}]{% else %}-{% endif %}{% endfor %}")

      template.render({"items" => items}).should eq("<1><2>-[4]-")
      template.render({"items" => items}).should eq("<1><2>-[4]-")
      env.__for_fragment_cache.size.should eq(1)
    end

    it "caches nested ifs and conditional expressions over loop bindings" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new(1), Crinja::Value.new(2)] of Crinja::Value)
      template = env.from_string(
        "{% for x in items %}{% if x %}{% if loop.last %}{{ \"L\" if x == 2 else \"?\" }}" \
        "{% else %}{{ x }}{% endif %}{% endif %}{% endfor %}")

      template.render({"items" => items}).should eq("1L")
      env.__for_fragment_cache.size.should eq(1)
    end

    it "does not cache an if whose condition or branch reads outer state" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new(0), Crinja::Value.new(2)] of Crinja::Value)
      {
        "{% for x in items %}{% if x == limit %}{{ x }}{% endif %}{% endfor %}",
        "{% for x in items %}{% if x %}{{ x }}{% elif limit %}?{% endif %}{% endfor %}",
        "{% for x in items %}{% if x == 2 %}{{ limit }}{% endif %}{% endfor %}",
      }.each do |source|
        template = env.from_string(source)
        first = template.render({"items" => items, "limit" => 0})
        # A stale cache would replay the first page's output here.
        second = template.render({"items" => items, "limit" => 2})
        first.should_not eq(second)
      end
      env.__for_fragment_cache.size.should eq(0)
    end

    it "keeps a loop with a malformed if in an unreached branch renderable" do
      # The closed-body analysis parses every condition up front; it must not
      # raise for a branch the render never reaches.
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new(1)] of Crinja::Value)
      template = env.from_string("{% for x in items %}{% if false %}{% if %}{% endif %}{% endif %}{{ x }}{% endfor %}")

      template.render({"items" => items}).should eq("1")
      template.render({"items" => items}).should eq("1")
      env.__for_fragment_cache.size.should eq(0)
    end

    it "caches a loop with an if condition over the loop variable" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new(1), Crinja::Value.new(0), Crinja::Value.new(2)] of Crinja::Value)
      template = env.from_string("{% for x in items if x %}{{ x }}{% endfor %}")

      template.render({"items" => items}).should eq("12")
      template.render({"items" => items}).should eq("12")
      env.__for_fragment_cache.size.should eq(1)
    end

    it "renders and caches the empty-collection path" do
      env = Crinja.new
      empty = Crinja::Value.new([] of Crinja::Value)
      template = env.from_string("<{% for x in items %}{{ x }}{% endfor %}>")

      template.render({"items" => empty}).should eq("<>")
      template.render({"items" => empty}).should eq("<>")
    end

    it "keeps else branches on the uncached path" do
      env = Crinja.new
      empty = Crinja::Value.new([] of Crinja::Value)
      template = env.from_string("{% for x in items %}{{ x }}{% else %}none{% endfor %}")

      template.render({"items" => empty}).should eq("none")
      env.__for_fragment_cache.size.should eq(0)
    end

    it "stops inserting past the cache cap but keeps rendering correctly" do
      env = Crinja.new
      template = env.from_string("{% for x in items %}{{ x }}{% endfor %}")
      (Crinja::Tag::For::FRAGMENT_CACHE_MAX + 5).times do |i|
        items = Crinja::Value.new([Crinja::Value.new(i)] of Crinja::Value)
        template.render({"items" => items}).should eq(i.to_s)
      end
      env.__for_fragment_cache.size.should eq(Crinja::Tag::For::FRAGMENT_CACHE_MAX)
    end
  end

  describe "simple dictionary listings" do
    it "omits first, middle and final UTF-8 rows in a packed listing" do
      env = Crinja.new
      template = env.from_string("{% for p in pages %}{{ p.title }}{% endfor %}")
      titles = Array.new(32) { |i| "한글#{i}" }
      source = titles.map { |title| Crinja::Value.new({"title" => title}) }
      [0, 12, 31, 0].each do |omitted|
        items = source.dup
        items.delete_at(omitted)
        env.__section_pages = Crinja::SectionPages.new(items, source, omitted)
        rendered = template.render({"pages" => Crinja::Value.new(items)})
        rendered.should eq(titles.reject(titles[omitted]).join)
      end
    end

    it "preserves trimming, escaping and row order across overlapping page lists" do
      env = Hwaro::Content::Processors::TemplateEngine.new(true).env
      template = env.from_string("{% for p in pages -%}  [{{ p.title }}{# note #}:{{ p.url }}]  {%- endfor %}")
      a = Crinja::Value.new({"title" => "한글 & <A>", "url" => "/?x=1&y=2"})
      b = Crinja::Value.new({"title" => Crinja::Value.new(Crinja::SafeString.new("<b>B</b>")), "url" => Crinja::Value.new("/b")})
      first = {"pages" => Crinja::Value.new([a, b])}

      template.render(first).should eq("[한글 &amp; &lt;A&gt;:/?x=1&amp;y=2][<b>B</b>:/b]")
      template.render({"pages" => Crinja::Value.new([b])}).should eq("[<b>B</b>:/b]")
      template.render(first).should eq("[한글 &amp; &lt;A&gt;:/?x=1&amp;y=2][<b>B</b>:/b]")
      env.__for_fragment_cache.size.should eq(2)
    end

    it "reuses only the matching section, loop and escape mode across omissions" do
      env = Hwaro::Content::Processors::TemplateEngine.new(true).env
      template = env.from_string("{% for p in pages %}[{{ p.title }}]{% endfor %}")
      other = env.from_string("{% for p in pages %}({{ p.title }}){% endfor %}")
      source = ["<A>", "한글 & B", "C"].map { |title| Crinja::Value.new({"title" => title}) }
      bindings = ->(pages : Array(Crinja::Value), omitted : Int32) do
        items = pages.dup
        items.delete_at(omitted)
        env.__section_pages = Crinja::SectionPages.new(items, pages, omitted)
        {"pages" => Crinja::Value.new(items)}
      end

      template.render(bindings.call(source, 0)).should eq("[한글 &amp; B][C]")
      template.render(bindings.call(source, 1)).should eq("[&lt;A&gt;][C]")
      template.render(bindings.call(source, 2)).should eq("[&lt;A&gt;][한글 &amp; B]")
      template.render_entry(bindings.call(source, 2), html: false).should eq("[<A>][한글 & B]")
      template.render(bindings.call(source, 2)).should eq("[&lt;A&gt;][한글 &amp; B]")
      other.render(bindings.call(source, 1)).should eq("(&lt;A&gt;)(C)")
      other.render(bindings.call(source.reverse, 1)).should eq("(C)(&lt;A&gt;)")
      env.__for_fragment_cache.should be_empty

      # A different array rendered in the same context is not section.pages.
      other.render({"pages" => Crinja::Value.new(source)}).should eq("(&lt;A&gt;)(한글 &amp; B)(C)")
    end

    it "keeps partial row caches usable across a fallback" do
      env = Crinja.new
      template = env.from_string("{% for p in pages %}{{ p.title }}{% endfor %}")
      source = [Crinja::Value.new({"title" => "가"}), Crinja::Value.new({"title" => 12}), Crinja::Value.new({"title" => "Z"})]
      { {1, "가Z"}, {2, "가12"}, {0, "12Z"}, {1, "가Z"} }.each do |omitted, expected|
        items = source.dup
        items.delete_at(omitted)
        env.__section_pages = Crinja::SectionPages.new(items, source, omitted)
        template.render({"pages" => Crinja::Value.new(items)}).should eq(expected)
      end
    end

    it "falls back without duplicating earlier rows for missing and non-string fields" do
      template = Crinja.new.from_string("{% for p in pages %}[{{ p.title }}]{% endfor %}")
      a = Crinja::Value.new({"title" => "A"})
      b = Crinja::Value.new({"title" => 42})
      c = Crinja::Value.new({"other" => "C"})
      template.render({"pages" => Crinja::Value.new([a, b, c])}).should eq("[A][42][]")
      template.render({"pages" => Crinja::Value.new([a, c])}).should eq("[A][]")
    end

    it "honours a loop filter even when the body only prints string fields" do
      template = Crinja.new.from_string("{% for p in pages if p.show %}{{ p.title }}{% endfor %}")
      pages = [{"title" => "A", "show" => false}, {"title" => "B", "show" => true}]
      template.render({"pages" => Crinja::Value.new(pages)}).should eq("B")
    end
  end

  describe "iteration scope reuse" do
    it "does not leak item variables into the outer scope" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new("v")] of Crinja::Value)
      template = env.from_string("{% for x in items %}{{ x }}{% endfor %}|{{ x }}")

      template.render({"items" => items}).should eq("v|")
    end

    it "tracks loop metadata correctly across reused iterations" do
      env = Crinja.new
      items = Crinja::Value.new([Crinja::Value.new("a"), Crinja::Value.new("b"), Crinja::Value.new("c")] of Crinja::Value)
      template = env.from_string(
        "{% for x in items %}{{ loop.index }}{{ loop.first }}{{ loop.last }}:{% endfor %}")

      template.render({"items" => items}).should eq("1truefalse:2falsefalse:3falsetrue:")
    end

    it "unpacks multiple item variables per iteration" do
      env = Crinja.new
      pairs = Crinja::Value.new([
        Crinja::Value.new([Crinja::Value.new("k1"), Crinja::Value.new(1)] of Crinja::Value),
        Crinja::Value.new([Crinja::Value.new("k2"), Crinja::Value.new(2)] of Crinja::Value),
      ] of Crinja::Value)
      template = env.from_string("{% for k, v in pairs %}{{ k }}={{ v }};{% endfor %}")

      template.render({"pairs" => pairs}).should eq("k1=1;k2=2;")
    end
  end

  describe "scoped blocks inside loops (must stay uncached and capture per-iteration scope)" do
    it "renders scoped blocks with each iteration's variables" do
      env = Crinja.new
      loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "{% for x in items %}{% block item scoped %}[{{ x }}]{% endblock %}{% endfor %}",
        "child.html" => "{% extends \"base.html\" %}{% block item %}<{{ x }}>{% endblock %}",
      })
      env.loader = loader

      env.get_template("child.html").render({"items" => Crinja::Value.new([
        Crinja::Value.new("a"), Crinja::Value.new("b"),
      ] of Crinja::Value)}).should eq("<a><b>")
      env.__for_fragment_cache.size.should eq(0)
    end
  end

  # Patch 7 keeps the rendered `Output` on a BlockOutput and streams it at
  # join time instead of flattening it into a String immediately. These pin
  # the behaviour that deferral must not disturb: nesting, inheritance
  # chains, `{{ super() }}`, repeated and empty blocks, and blocks whose
  # content is produced under a scope that is gone by the time the page is
  # assembled.
  describe "block placeholder streaming" do
    it "renders a single overridden block" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "<h>{% block body %}base{% endblock %}</h>",
        "child.html" => "{% extends \"base.html\" %}{% block body %}child{% endblock %}",
      })

      env.get_template("child.html").render.should eq("<h>child</h>")
    end

    it "renders a block that was never overridden" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "<h>{% block body %}fallback{% endblock %}</h>",
        "child.html" => "{% extends \"base.html\" %}",
      })

      env.get_template("child.html").render.should eq("<h>fallback</h>")
    end

    it "renders an empty block as empty" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "[{% block body %}{% endblock %}]",
        "child.html" => "{% extends \"base.html\" %}{% block body %}{% endblock %}",
      })

      env.get_template("child.html").render.should eq("[]")
    end

    it "renders blocks nested inside other blocks" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "{% block outer %}O({% block inner %}i{% endblock %}){% endblock %}",
        "child.html" => "{% extends \"base.html\" %}{% block inner %}I{% endblock %}",
      })

      env.get_template("child.html").render.should eq("O(I)")
    end

    it "renders a three-level inheritance chain" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"   => "<{% block body %}base{% endblock %}>",
        "middle.html" => "{% extends \"base.html\" %}{% block body %}m[{% block inner %}m-in{% endblock %}]{% endblock %}",
        "leaf.html"   => "{% extends \"middle.html\" %}{% block inner %}leaf{% endblock %}",
      })

      env.get_template("leaf.html").render.should eq("<m[leaf]>")
    end

    it "renders super() from an overriding block" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "{% block body %}base{% endblock %}",
        "child.html" => "{% extends \"base.html\" %}{% block body %}[{{ super() }}]{% endblock %}",
      })

      env.get_template("child.html").render.should eq("[base]")
    end

    it "renders a block used twice in the parent" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "{% block body %}b{% endblock %}|{% block body %}b{% endblock %}",
        "child.html" => "{% extends \"base.html\" %}{% block body %}X{% endblock %}",
      })

      env.get_template("child.html").render.should eq("X|X")
    end

    it "renders a block whose body loops over template variables" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "<{% block body %}{% endblock %}>",
        "child.html" => "{% extends \"base.html\" %}{% block body %}{% for x in items %}{{ x }};{% endfor %}{% endblock %}",
      })

      env.get_template("child.html").render({"items" => Crinja::Value.new([
        Crinja::Value.new("a"), Crinja::Value.new("b"),
      ] of Crinja::Value)}).should eq("<a;b;>")
    end

    it "renders the same template repeatedly without carrying state over" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "base.html"  => "<{% block body %}{% endblock %}>",
        "child.html" => "{% extends \"base.html\" %}{% block body %}{{ name }}{% endblock %}",
      })
      template = env.get_template("child.html")

      template.render({"name" => Crinja::Value.new("one")}).should eq("<one>")
      template.render({"name" => Crinja::Value.new("two")}).should eq("<two>")
      template.render({"name" => Crinja::Value.new("three")}).should eq("<three>")
    end
  end

  describe "resolved output size" do
    it "matches streaming output for changing page sizes and inherited blocks" do
      env = Crinja.new
      env.loader = Crinja::Loader::HashLoader.new({
        "parent" => "start{% block main %}base{% endblock %}end",
        "child"  => "{% extends 'parent' %}{% block main %}{{ super() }}{{ text }}{% endblock %}",
      })
      template = env.get_template("child")
      ["짧음", "x" * 100_000, ""].each do |text|
        bindings = {"text" => Crinja::Value.new(text)}
        direct = template.render(bindings)
        direct.should eq("startbase#{text}end")
        String.build { |io| template.render(io, bindings) }.should eq(direct)
      end
    end

    it "counts nested blocks in bytes and streams the same text" do
      inner = Crinja::Renderer::OutputList.new
      inner << Crinja::Renderer::RenderedOutput.new("다음")
      block = Crinja::Renderer::BlockOutput.new("body")
      block.resolve(inner)
      outer = Crinja::Renderer::OutputList.new
      outer << block
      outer << Crinja::Renderer::RenderedOutput.new("!")
      outer.rendered_bytesize.should eq("다음!".bytesize)
      outer.value.should eq("다음!")
      String.build { |io| outer.value(io) }.should eq(outer.value)
    end
  end

  describe "page output buffers" do
    it "clears a worker's output between entries and preserves HTML escaping" do
      env = Hwaro::Content::Processors::TemplateEngine.new(true).env
      template = env.from_string("{{ title }}")
      first = env.page_buffer
      template.render_entry({"title" => "한글 & <tag>"}, html: true, output: first)
      first.to_s.should eq("한글 &amp; &lt;tag&gt;")
      second = env.page_buffer
      second.same?(first).should be_true
      template.render_entry({"title" => "B"}, html: true, output: second)
      second.to_s.should eq("B")
      second << ("x" * 1_048_576)
      env.page_buffer.same?(second).should be_false
    end
  end

  describe "render bindings" do
    it "does not write template assignments back into the caller's hash" do
      bindings = {"name" => Crinja::Value.new("one")}
      template = Crinja.new.from_string("{% set name = 'two' %}{% set extra = 1 %}{{ name }}")

      template.render(bindings).should eq("two")
      bindings.keys.should eq(["name"])
      bindings["name"].to_s.should eq("one")
    end

    it "reads a borrowed scope and its parent without copying until the first assignment" do
      env = Crinja.new
      env.context["outer"] = "parent"
      env.context["flag"] = true
      vars = {"flag" => Crinja::Value.new(false)}
      env.with_scope(Crinja::BorrowedBindings.new(vars)) do |ctx|
        ctx.has_key?("outer").should be_true
        ctx["outer"].to_s.should eq("parent")
        ctx["flag"].should eq(Crinja::Value.new(false))
        ctx["missing"].undefined?.should be_true
        ctx.@scope.same?(vars).should be_true

        ctx["flag"] = true
        local = ctx.@scope
        local.same?(vars).should be_false
        ctx["extra"] = "local"
        ctx.@scope.same?(local).should be_true
        ctx["flag"].should eq(Crinja::Value.new(true))
      end
      vars.should eq({"flag" => Crinja::Value.new(false)})
    end

    it "detaches borrowed bindings before exposing or mutating the scope" do
      env = Crinja.new
      vars = {"name" => Crinja::Value.new("page")}
      bindings = Crinja::BorrowedBindings.new(vars)
      env.with_scope(bindings) { |ctx| ctx.session_bindings["name"] = Crinja::Value.new("local") }
      env.with_scope(bindings) { |ctx| ctx.merge!({"extra" => "local"}) }
      env.with_scope(bindings, &.delete("name"))
      env.with_scope(bindings, &.clear)
      vars.should eq({"name" => Crinja::Value.new("page")})
    end

    it "isolates assignments across consecutive owned page scopes" do
      env = Crinja.new
      template = env.from_string("{% if flag %}{% set local = 'first' %}{% endif %}{{ local | default('next') }}")
      [true, false].map do |flag|
        vars = {"flag" => Crinja::Value.new(flag)}
        template.render_entry(Crinja::OwnedBindings.new(vars), html: true)
      end.should eq(["first", "next"])
    end

    it "resolves every binding of a large set" do
      bindings = Hash(String, Crinja::Value).new
      100.times { |i| bindings["v#{i}"] = Crinja::Value.new(i) }
      source = (0...100).map { |i| "{{ v#{i} }}" }.join(",")

      Crinja.new.from_string(source).render(bindings).should eq((0...100).join(","))
    end
  end

  describe "Crinja.dictionary" do
    it "keeps keys, values and insertion order past the presize threshold" do
      [3, 8, 9, 70].each do |size|
        source = Hash(String, Crinja::Value).new
        size.times { |i| source["k#{size - i}"] = Crinja::Value.new(i) }

        dict = Crinja.dictionary(source)

        dict.size.should eq(size)
        dict.keys.map(&.to_s).should eq(source.keys)
        dict.values.map(&.to_s).should eq(source.values.map(&.to_s))
      end
    end

    it "iterates a large object in insertion order from a template" do
      source = Hash(String, Crinja::Value).new
      20.times { |i| source["k#{i}"] = Crinja::Value.new(i) }

      Crinja.new.from_string("{% for k, v in obj %}{{ k }}={{ v }};{% endfor %}")
        .render({"obj" => Crinja::Value.new(source)})
        .should eq((0...20).map { |i| "k#{i}=#{i};" }.join)
    end
  end
end
