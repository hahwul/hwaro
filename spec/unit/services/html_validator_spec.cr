require "../../spec_helper"

describe Hwaro::Services::HtmlValidator do
  it "uses the first supported role token and treats a non-SVG image tag as img" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "page.html"), <<-HTML)
        <!doctype html><html lang="en"><body>
        <main>
          <h1>Welcome</h1>
          <div role="main button"></div>
          <span role="button link"></span>
          <span role="foo button">Go</span>
          <div role="navigation main"></div>
          <image src="photo.jpg">
          <svg><image href="icon.svg" width="10" height="10"/></svg>
        </main>
        </body></html>
        HTML
      File.write(File.join(dir, "fallback.html"), <<-HTML)
        <!doctype html><html lang="en"><body>
        <div role="unknown main"><h1>Only</h1></div>
        </body></html>
        HTML
      File.write(File.join(dir, "presentation.html"), <<-HTML)
        <!doctype html><html lang="en"><body>
        <div role="presentation main"><h1>Hidden</h1></div>
        <div role="Main"><h1>Case</h1></div>
        </body></html>
        HTML

      issues = Hwaro::Services::HtmlValidator.new(dir).run
      rules = issues.group_by { |issue| File.basename(issue.file.to_s) }
      rules["page.html"]?.try(&.map(&.id).sort!).should eq(%w[
        html-button-name-missing html-img-alt-missing html-main-duplicate
      ])
      rules["fallback.html"]?.should be_nil
      rules["presentation.html"]?.try(&.map(&.id)).should eq(%w[html-main-missing])
    end
  end
end
