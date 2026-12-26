require "spec"
require "../../../../src/models/page"
require "../../../../src/content/processors/markdown_extensions"

describe "External link privacy policy" do
  it "merges privacy tokens into unquoted rel instead of adding a duplicate attribute" do
    config = Hwaro::Models::MarkdownConfig.new
    config.external_links_no_referrer = true
    config.external_links_target_blank = true
    html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
      %(<a href="https://example.invalid/" rel=author>x</a>), config)
    html.should eq(%(<a href="https://example.invalid/" rel="author noopener noreferrer" target="_blank">x</a>))
  end

  it "keeps remote links unchanged when the policy is disabled" do
    config = Hwaro::Models::MarkdownConfig.new
    source = %(<a href="https://example.invalid/" rel=author>x</a>)
    Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(source, config).should eq(source)
  end

  it "merges no-referrer without opening a new browsing context" do
    config = Hwaro::Models::MarkdownConfig.new
    config.external_links_no_referrer = true
    html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
      %(<a href="https://example.invalid/" REL=author>x</a>), config)
    html.should eq(%(<a href="https://example.invalid/" rel="author noreferrer">x</a>))
  end

  it "preserves quoted rel values and literal backslashes" do
    config = Hwaro::Models::MarkdownConfig.new
    config.external_links_no_referrer = true
    html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
      %(<a href="https://example.invalid/" rel='author\\1'>x</a>), config)
    html.should eq(%(<a href="https://example.invalid/" rel='author\\1 noreferrer'>x</a>))
  end

  it "ignores attribute names inside quoted values when adding privacy attributes" do
    config = Hwaro::Models::MarkdownConfig.new
    config.external_links_no_referrer = true
    config.external_links_target_blank = true
    html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
      %(<a href="https://example.invalid/" title="target='_self' rel='author'">x</a>), config)
    html.should eq(%(<a href="https://example.invalid/" title="target='_self' rel='author'" target="_blank" rel="noopener noreferrer">x</a>))
  end

  it "does not treat an href in a quoted value as an external destination" do
    config = Hwaro::Models::MarkdownConfig.new
    config.external_links_no_referrer = true
    source = %(<a href="/local/" title="href='https://example.invalid/'">x</a>)
    Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(source, config).should eq(source)
  end

  it "protects an unquoted external href without changing its destination" do
    config = Hwaro::Models::MarkdownConfig.new
    config.external_links_no_referrer = true
    html = Hwaro::Content::Processors::MarkdownExtensions.postprocess_external_links(
      %(<a href=https://example.invalid/ rel=author>x</a>), config)
    html.should eq(%(<a href=https://example.invalid/ rel="author noreferrer">x</a>))
  end
end
