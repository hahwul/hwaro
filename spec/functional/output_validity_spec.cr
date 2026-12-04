require "../support/build_helper"
require "../../src/services/scaffolds/blog"

# Generated HTML must satisfy the HTML standard's own requirements, e.g. a
# `<time datetime>` holds a valid date string and a link has a name.
describe "Generated HTML validity" do
  it "blog scaffold: an undated post renders no empty <time datetime>, and a title-less page is a named link in its tag listing" do
    scaffold = Hwaro::Services::Scaffolds::Blog.new
    content = scaffold.content_files.merge({
      "posts/undated.md" => "+++\ntitle = \"Undated\"\n+++\n\nbody\n",
      "untitled.md"      => "+++\ntitle = \"\"\ntags = [\"misc\"]\n+++\n\nbody\n",
    })
    build_site(
      scaffold.minimal_config_content,
      content_files: content,
      template_files: scaffold.template_files,
      static_files: scaffold.static_files,
    ) do
      File.read("public/posts/undated/index.html").should_not contain(%(datetime=""))
      File.read("public/tags/misc/index.html").should contain(%(/untitled/">My Blog</a></li>))
    end
  end
end

describe "Generated output filenames" do
  it "links search, RSS, and robots URLs to their literal filenames under a base path" do
    config = <<-TOML
      title = "Site"
      base_url = "https://example.com/docs"
      [search]
      enabled = true
      ui = true
      filename = "search%20#results.json"
      [feeds]
      enabled = true
      filename = "news%20#posts.xml"
      [sitemap]
      enabled = true
      filename = "map%20#pages.xml"
      [robots]
      enabled = true
      TOML
    build_site(
      config,
      content_files: {"index.md" => "+++\ntitle = \"Home\"\n+++\n\nWelcome\n"},
      template_files: {"page.html" => "{{ search_tags }}{{ content }}"},
    ) do
      File.file?("public/search%20#results.json").should be_true
      attr = File.read("public/index.html").match!(/data-hwaro-search-config="([^"]*)"/)[1]
      JSON.parse(HTML.unescape(attr))["index"].as_s.should eq("/docs/search%2520%23results.json")

      feed = File.read("public/news%20#posts.xml")
      feed.should contain(%(href="https://example.com/docs/news%2520%23posts.xml" rel="self"))

      File.file?("public/map%20#pages.xml").should be_true
      File.read("public/robots.txt").should contain("Sitemap: https://example.com/docs/map%2520%23pages.xml\n")
    end
  end
end
