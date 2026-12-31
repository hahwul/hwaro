require "../../../../../support/build_helper"

describe "Render template masking" do
  it "borrows the shortcode context until a layout assignment needs its own scope" do
    builder = Hwaro::Core::Build::Builder.new
    page = Hwaro::Models::Page.new("post.md")
    site = Hwaro::Models::Site.new(Hwaro::Models::Config.new)
    vars = {"title" => Crinja::Value.new("page")}
    env = Crinja.new
    # The public scope accessor itself forces a copy.
    env.functions["scope_kind"] = Crinja.function { env.context.@scope.same?(vars) ? "shared" : "private" }
    template = "{{ content }}:{{ title }}:{{ scope_kind() }}{% set title = 'layout' %}:{{ title }}:{{ scope_kind() }}"

    result = builder.apply_template(template, "body", page, site, "", "", {} of String => String,
      prebuilt_vars: vars, crinja_env_override: env, output: env.page_buffer)

    String.new(result.as(Bytes)).should eq("body:page:shared:layout:private")
    vars["title"].to_s.should eq("page")
  end

  # Regression: the shortcode pass over the raw template read the recursive
  # loop's `{{ loop(item.children) }}` as a shortcode call, so every nested
  # level became `<!-- hwaro: missing shortcode 'loop' -->`.
  it "keeps a recursive for loop's loop() call" do
    template = <<-HTML
      {% set tree = [{"n": "a", "c": [{"n": "b", "c": []}]}] %}
      <ul>{% for i in tree recursive %}<li>{{ i.n }}{% if i.c %}<ul>{{ loop(i.c) }}</ul>{% endif %}</li>{% endfor %}</ul>
      HTML

    build_site(
      BASIC_CONFIG,
      content_files: {"index.md" => "---\ntitle: Home\n---\nBody"},
      template_files: {"page.html" => template},
    ) do
      html = File.read("public/index.html")
      html.should contain("<ul><li>a<ul><li>b</li></ul></li></ul>")
      html.should_not contain("missing shortcode")
    end
  end
end
