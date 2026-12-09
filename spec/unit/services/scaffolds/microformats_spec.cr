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
# `content`, not in these templates, so a taxonomy page is an `h-entry`
# and not an `h-feed`.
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
      files.each do |filename, source|
        assert_microformat_shape(name, filename, source)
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
    html.should_not contain("h-feed")
    html.should_not contain("h-card")
    html.should_not contain("e-content")
  end
end

# One open element while walking a scaffold template.
private class MicroformatFrame
  getter name : String
  getter? entry : Bool
  property? url : Bool

  def initialize(@name : String, @entry : Bool, @url : Bool = false)
  end
end

# `e-content` has to be a child of `h-entry` (a class on the root is
# dropped), and `h-feed` has to be its own item (a feed inside an entry
# is not a top-level feed). `u-url` is read only from a child.
private def assert_microformat_shape(scaffold : String, filename : String, html : String)
  source = html.gsub(/<style\b[^>]*>.*?<\/style>/mi, "").gsub(/<script\b[^>]*>.*?<\/script>/mi, "")
  stack = [] of MicroformatFrame
  where = "#{scaffold} #{filename}"
  source.scan(/\{%.*?%\}|\{\{.*?\}\}|\{#.*?#\}|<!--.*?-->|<\/?[A-Za-z][^>]*>/m) do |match|
    token = match[0]
    next if token.starts_with?('{') || token.starts_with?("<!--")
    closing = token.starts_with?("</")
    body = token.lchop("</").lchop('<').chomp('>').chomp('/').strip
    parts = body.split(/\s+/, 2)
    name = parts[0].downcase
    attrs = parts.size > 1 ? parts[1] : ""
    if closing
      idx = stack.rindex { |frame| frame.name == name }
      next unless idx
      idx.upto(stack.size - 1) do |n|
        frame = stack[n]
        fail "#{where}: h-entry <#{frame.name}> has no child u-url" if frame.entry? && !frame.url?
      end
      stack.pop(stack.size - idx)
      next
    end
    classes = microformat_classes(attrs)
    entry = classes.includes?("h-entry")
    feed = classes.includes?("h-feed")
    content = classes.includes?("e-content")
    url = classes.includes?("u-url")
    inside_entry = stack.any?(&.entry?)
    fail "#{where}: h-entry and e-content on the same <#{name}>" if entry && content
    fail "#{where}: h-entry and h-feed on the same <#{name}>" if entry && feed
    fail "#{where}: u-url is on the h-entry <#{name}>" if entry && url
    fail "#{where}: e-content is outside h-entry" if content && !inside_entry
    fail "#{where}: h-feed is nested inside h-entry" if feed && inside_entry
    if url
      stack.reverse_each do |frame|
        if frame.entry?
          frame.url = true
          break
        end
      end
    end
    next if token.ends_with?("/>") || MICROFORMAT_VOID.includes?(name)
    stack << MicroformatFrame.new(name, entry)
  end
  stack.each do |frame|
    fail "#{where}: h-entry <#{frame.name}> is not closed" if frame.entry?
  end
end

private def microformat_classes(attrs : String) : Array(String)
  if found = attrs.match(/class="([^"]*)"/)
    found[1].split
  else
    [] of String
  end
end

private MICROFORMAT_VOID = Set(String).new([
  "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
])
