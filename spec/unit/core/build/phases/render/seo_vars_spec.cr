require "../../../../../support/build_helper"

class Hwaro::Core::Build::Builder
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
