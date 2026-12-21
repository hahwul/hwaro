require "../../../../support/build_helper"

class Hwaro::Core::Build::Builder
  def test_layout_sources
    @compiled_templates_cache.values.map(&.source)
  end

  def test_expanded_paths
    @expanded_raw_memo.keys
  end

  def test_replace_wikilink_index
    site = @site.not_nil!
    refresh_wikilink_index((site.pages + site.sections).as(Array(Models::Page)), site)
  end

  def test_shortcode_paths
    @page_shortcodes_memo.keys
  end
end

describe "serve render cache lifetimes" do
  it "keeps only the current layout expansion across repeated content edits" do
    templates = {
      "page.html"             => "<main>{{ stamp() }}</main>\r\n",
      "shortcodes/stamp.html" => "{{ page.title }}",
    }
    build_site(BASIC_CONFIG, {"p.md" => "+++\ntitle = \"Initial\"\n+++\nBody"}, templates) do |_, builder|
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", parallel: true)
      options.serve_mode = true
      12.times do |i|
        File.write("content/p.md", "+++\ntitle = \"Edit #{i}\"\n+++\nBody")
        builder.run_incremental(["content/p.md"], options).should be_true
        File.read("public/p/index.html").should eq("<main>Edit #{i}</main>")
      end
      builder.test_layout_sources.select(&.starts_with?("<main>")).should eq(["<main>Edit 11</main>"])
    end
  end

  it "drops obsolete include expansions and shortcode scans when an edit removes both" do
    templates = {"page.html" => "{{ content }}", "shortcodes/badge.html" => "Badge"}
    pages = {"p.md" => %({{ include_md(path="static/part.md") }}\n\n{{ badge() }})}
    build_site(BASIC_CONFIG, pages, templates, {"part.md" => "Part"}, cache: true) do |_, builder|
      builder.test_expanded_paths.should contain("p.md")
      builder.test_shortcode_paths.should contain("p.md")
      options = Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true)
      options.serve_mode = true
      File.write("content/p.md", "Plain text")
      builder.run_incremental(["content/p.md"], options).should be_true
      File.read("public/p/index.html").should contain("Plain text")
      builder.test_expanded_paths.should be_empty
      builder.test_shortcode_paths.should be_empty
    end
  end

  it "releases unrevisited expansions when the wikilink index is replaced" do
    pages = {"p.md" => "![[note]]", "note.md" => "Note"}
    build_site(BASIC_CONFIG + "\n[markdown]\nwikilinks = true", pages, {"page.html" => "{{ content }}"}) do |_, builder|
      builder.test_expanded_paths.should contain("p.md")
      # Inspect at replacement time. A subsequent page scan can already
      # have repopulated the memo for the new index.
      builder.test_replace_wikilink_index
      builder.test_expanded_paths.should be_empty
    end
  end

  it "forgets scans of removed pages on a full rebuild" do
    pages = {"p.md" => "{{ badge() }}", "other.md" => "Other"}
    templates = {"page.html" => "{{ content }}", "shortcodes/badge.html" => "Badge"}
    build_site(BASIC_CONFIG, pages, templates, cache: true) do |_, builder|
      builder.test_shortcode_paths.should contain("p.md")
      File.delete("content/p.md")
      builder.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public", cache: true)).should be_true
      builder.test_shortcode_paths.should be_empty
    end
  end
end
