require "../../../spec_helper"
require "../../../../src/services/deployer"

class Hwaro::Services::Deployer
  def test_stripped_page?(path : String) : Bool
    stripped_page?(path)
  end
end

describe "Deployer#stripped_page?" do
  it "does not raise when an extended file is not valid UTF-8" do
    Dir.mktmpdir do |dir|
      # `<` plus an illegal byte. The HTML sniff runs a regex, which raises
      # ArgumentError on invalid UTF-8 unless that error is rescued.
      path = File.join(dir, "logo.svg")
      File.write(path, Bytes[0x3c, 0xff, 0xfe])
      stripped_page_deployer.test_stripped_page?(path).should be_false
    end
  end

  it "still sniffs an HTML document that is not named .html" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "page.xml")
      File.write(path, "<html><title>Hi</title></html>")
      stripped_page_deployer.test_stripped_page?(path).should be_true
    end
  end

  it "still recognizes an extensionless HTML page" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "about")
      File.write(path, "<!doctype html><title>About</title>")
      stripped_page_deployer.test_stripped_page?(path).should be_true
    end
  end
end

private def stripped_page_deployer : Hwaro::Services::Deployer
  Hwaro::Services::Deployer.new
end
