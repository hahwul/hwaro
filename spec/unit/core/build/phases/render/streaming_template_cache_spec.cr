require "../../../../../spec_helper"
require "../../../../../support/build_helper"

class Hwaro::Core::Build::Builder
  def test_compiled_template_count
    @compiled_templates_cache.size
  end
end

describe "streaming template cache" do
  it "drops per-page layouts across sequential batches without changing the output" do
    pages = {} of String => String
    # Distinct layouts exercise batch eviction independently of the
    # one-expansion-per-layout cache.
    templates = {} of String => String
    9.times do |i|
      pages["p#{i}.md"] = "+++\ntemplate = \"layout#{i}\"\n+++\nBody"
      templates["layout#{i}.html"] = "<main>Post #{i}</main>"
    end

    # One page per batch takes the sequential path even with workers enabled.
    build_site(BASIC_CONFIG, pages, templates, parallel: true, memory_limit: "50K") do |_, builder|
      9.times do |i|
        File.read("public/p#{i}/index.html").should contain("<main>Post #{i}</main>")
      end
      builder.test_compiled_template_count.should be < pages.size
    end
  end
end
