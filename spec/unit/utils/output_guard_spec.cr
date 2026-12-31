require "../../spec_helper"
require "../../../src/utils/output_guard"

describe Hwaro::Utils::OutputGuard do
  it "checks each target against the captured working directory" do
    root = File.expand_path("project")
    resolve = Hwaro::Utils::OutputGuard.resolver("tmp/../public/", root)
    resolve.call("public/page/index.html").should eq(File.join(root, "public", "page", "index.html"))
    resolve.call("public/../private/index.html").should be_nil
    resolve.call("public-old/index.html").should be_nil
  end

  it "resolves pretty URLs and fallback names like a checked join" do
    cwd = File.expand_path("project")
    {"tmp/../public/", "./public//", File.join(cwd, "output with spaces")}.each do |dir|
      resolve = Hwaro::Utils::OutputGuard.page_resolver(dir, cwd)
      {"/", "/a/", "/A_1/post-2/", "post", "/a//b/", "/a%20b/", "/글/", "/file.html/"}.each do |url|
        relative = Hwaro::Utils::PathUtils.joined_safe_segments(url).not_nil!
        {"index.html", "index.md", "../other.html"}.each do |file|
          expected = Hwaro::Utils::OutputGuard.safe_output_path(File.join(dir, relative, file), dir, cwd)
          resolve.call(url, file).should eq(expected)
        end
      end
      {"/../", "/.git/", "/a/%252e%252e/", "/a%2fb/"}.each do |url|
        resolve.call(url, "index.html").should be_nil
      end
    end
  end

  describe ".safe_output_path" do
    it "returns path when within output directory" do
      result = Hwaro::Utils::OutputGuard.safe_output_path("public/blog/index.html", "public")
      result.should_not be_nil
      result.not_nil!.should end_with("/public/blog/index.html")
    end

    it "returns nil for path traversal attempt" do
      result = Hwaro::Utils::OutputGuard.safe_output_path("public/../etc/passwd", "public")
      result.should be_nil
    end

    it "returns path when it equals the output directory" do
      result = Hwaro::Utils::OutputGuard.safe_output_path("public", "public")
      result.should_not be_nil
    end

    it "returns nil for path outside output directory" do
      result = Hwaro::Utils::OutputGuard.safe_output_path("/tmp/evil", "public")
      result.should be_nil
    end

    it "handles nested subdirectories" do
      result = Hwaro::Utils::OutputGuard.safe_output_path("public/a/b/c/index.html", "public")
      result.should_not be_nil
    end
  end

  describe ".within_output_dir?" do
    it "returns true for path within output directory" do
      Hwaro::Utils::OutputGuard.within_output_dir?("public/blog/index.html", "public").should be_true
    end

    it "returns false for path traversal attempt" do
      Hwaro::Utils::OutputGuard.within_output_dir?("public/../etc/passwd", "public").should be_false
    end

    it "returns true when path equals the output directory" do
      Hwaro::Utils::OutputGuard.within_output_dir?("public", "public").should be_true
    end

    it "returns false for path outside output directory" do
      Hwaro::Utils::OutputGuard.within_output_dir?("/tmp/evil", "public").should be_false
    end

    it "returns false for sibling directory with similar prefix" do
      Hwaro::Utils::OutputGuard.within_output_dir?("public_extra/file.html", "public").should be_false
    end
  end
end
