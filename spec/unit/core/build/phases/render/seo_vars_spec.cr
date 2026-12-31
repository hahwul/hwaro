require "../../../../../support/build_helper"

class Hwaro::Core::Build::Builder
  def test_shortcode_scope
    site = @site.not_nil!
    render_page_content(site.pages.first, site, @templates.not_nil!, false, false, @render_global_vars)[2].not_nil!
  end

  def test_metadata_scope(template : String)
    site = @site.not_nil!
    build_template_variables(site.pages.first, site, "", "", "", global_vars: @render_global_vars,
      features: @template_var_features[template]?)
  end
end

describe "metadata bindings" do
  it "keeps the metadata read by parents and includes and falls back to the complete scope" do
    build_site(
      %(title = "T"\nbase_url = "https://example.org"),
      content_files: {"a.md" => "+++\ntitle = \"One & Two\"\n+++\nFirst"},
      template_files: {
        "base.html"   => %({% include "head.html" %}{% block body %}{% endblock %}),
        "head.html"   => "{{ og_all_tags }}{{ canonical_tag }}",
        "page.html"   => %({% extends "base.html" %}{% block body %}{{ jsonld }}{% endblock %}),
        "custom.html" => "{{ seo.canonical_url }}|{{ twitter_tags }}|{{ jsonld_breadcrumb }}",
      },
    ) do |_, builder|
      all = builder.test_metadata_scope("unknown")
      scope = builder.test_metadata_scope("page")
      html = File.read("public/a/index.html")
      %w[og_all_tags canonical_tag jsonld].each do |name|
        scope[name].to_s.should eq(all[name].to_s)
        html.should contain(scope[name].to_s)
      end
      %w[og_tags twitter_tags hreflang_tags alternate_output_tags seo jsonld_article jsonld_breadcrumb jsonld_faq jsonld_howto].each do |name|
        all.has_key?(name).should be_true
        scope.has_key?(name).should be_false
      end
      custom = builder.test_metadata_scope("custom")
      %w[seo twitter_tags jsonld_breadcrumb].each { |name| custom[name].should eq(all[name]) }
      custom.has_key?("og_all_tags").should be_false
      custom.has_key?("og_tags").should be_false
    end
  end
end

describe "shortcode page bindings" do
  it "combines layout and shortcode reads and skips unobserved metadata and full page fields" do
    build_site(
      BASIC_CONFIG,
      content_files: {"post.md" => "+++\ntitle = \"Post\"\n+++\n{{ note() }}"},
      template_files: {
        "page.html"            => "{{ page.title }}|{{ canonical_tag }}|{{ content }}",
        "shortcodes/note.html" => %({% include "badge.html" %}),
        "badge.html"           => "<i>{{ page.title }} {{ seo.canonical_url }}</i>",
      },
    ) do |_, builder|
      scope = builder.test_shortcode_scope
      scope.has_key?("jsonld").should be_false
      scope.has_key?("og_tags").should be_false
      scope["page"].raw.as(Crinja::Dictionary).has_key?(Crinja::Value.new("series_pages")).should be_false
      html = File.read("public/post/index.html")
      html.should contain("Post|<link")
      html.should contain("<i>Post http://localhost/post/</i>")
    end
  end

  it "keeps fields and sibling pages used only by a shortcode on a navigation layout" do
    build_site(
      BASIC_CONFIG,
      content_files: {
        "posts/_index.md" => "+++\ntitle = \"Posts\"\n+++",
        "posts/a.md"      => "+++\ntitle = \"A\"\n+++\n{{ note() }}",
        "posts/b.md"      => "+++\ntitle = \"B\"\n+++\n{{ note() }}",
      },
      template_files: {
        "page.html"            => "{{ page.permalink }}|{{ content }}",
        "shortcodes/note.html" => "<i>{{ page.title }}:{{ section.pages | length }}</i>",
      },
      parallel: true,
    ) do
      File.read("public/posts/a/index.html").should contain("http://localhost/posts/a/|<i>A:1</i>")
      File.read("public/posts/b/index.html").should contain("http://localhost/posts/b/|<i>B:1</i>")
    end
  end

  it "retains complete bindings for a dynamic include in a shortcode" do
    build_site(
      BASIC_CONFIG,
      content_files: {"post.md" => %({{ note(partial="details.html") }})},
      template_files: {
        "page.html"            => "{{ content }}",
        "shortcodes/note.html" => "{% include partial %}",
        "details.html"         => "<i>{{ page.permalink }} {{ seo.canonical_url }}</i>",
      },
    ) do |_, builder|
      builder.test_shortcode_scope.has_key?("jsonld").should be_true
      File.read("public/post/index.html").should contain("<i>http://localhost/post/ http://localhost/post/</i>")
    end
  end
end
