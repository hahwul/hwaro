require "../../../spec_helper"
require "../../../../src/services/scaffolds/blog"
require "../../../../src/services/scaffolds/docs"
require "../../../../src/services/scaffolds/book"
require "../../../../src/services/scaffolds/simple"
require "../../../../src/services/scaffolds/bare"

# Classes a scaffold cannot host are omitted on purpose.
# docs, book, and simple never print a date or a term list, so they have
# no `dt-published` or `p-category`. None of the four print an updated
# time, so none emit `dt-updated`. Taxonomy item links live in generated
# `content`, not in these templates.
describe "scaffold IndieWeb microformats" do
  it "blog, docs, book, and simple emit h-entry, h-feed, and h-card" do
    templates = {
      "blog"   => Hwaro::Services::Scaffolds::Blog.new.template_files,
      "docs"   => Hwaro::Services::Scaffolds::Docs.new.template_files,
      "book"   => Hwaro::Services::Scaffolds::Book.new.template_files,
      "simple" => Hwaro::Services::Scaffolds::Simple.new.template_files,
    }
    templates.each do |name, files|
      html = files.values.join("\n")
      {"h-entry", "h-feed", "h-card", "p-name", "e-content", "u-url"}.each do |cls|
        fail "#{name} template_files missing #{cls}" unless html.includes?(cls)
      end
    end
  end

  it "blog emits dt-published on existing times and p-category on tag links" do
    html = Hwaro::Services::Scaffolds::Blog.new.template_files.values.join("\n")
    html.should contain("dt-published")
    html.should contain("p-category")
  end

  it "bare templates do not contain h-entry" do
    html = Hwaro::Services::Scaffolds::Bare.new.template_files.values.join("\n")
    html.should_not contain("h-entry")
  end
end
