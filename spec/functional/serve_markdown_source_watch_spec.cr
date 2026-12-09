require "../spec_helper"
require "../../src/services/server/server"

# Copy mode writes public/blog/index.md as a file. A later save that needs
# that path as a directory must take the full build, which already reclaims
# the copy. The static-only lane mkdir's through the file and raises.
module Hwaro
  module Services
    class Server
      def markdown_source_watch_builder : Hwaro::Core::Build::Builder
        @builder
      end

      def markdown_source_watch_apply(changeset : ChangeSet, options : Config::Options::BuildOptions)
        apply_changeset(changeset, options)
      end

      def markdown_source_watch_strategy(changeset : ChangeSet, output_dir : String) : Symbol
        effective_strategy(changeset, output_dir)
      end
    end
  end
end

private def markdown_source_watch_options : Hwaro::Config::Options::BuildOptions
  options = Hwaro::Config::Options::BuildOptions.new(
    output_dir: "public",
    parallel: false,
    highlight: false,
  )
  options.serve_mode = true
  options.preserve_output = true
  options
end

private def markdown_source_watch_changeset(static : Array(String) = [] of String, content_files : Array(String) = [] of String) : Hwaro::Services::ChangeSet
  Hwaro::Services::ChangeSet.new(
    modified_content: [] of String,
    modified_templates: [] of String,
    modified_static: static,
    added_files: [] of String,
    removed_files: [] of String,
    config_changed: false,
    modified_content_files: content_files,
  )
end

describe "serve rebuilds when a copied Markdown source is in the way" do
  it "publishes a static file underneath the copied index.md" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        File.write("config.toml", <<-TOML)
          title = "Source"
          base_url = "https://example.com"

          [markdown_source]
          enabled = true
          mode = "copy"
          TOML
        FileUtils.mkdir_p("content/blog")
        FileUtils.mkdir_p("templates")
        File.write("content/blog/_index.md", "+++\ntitle = \"Blog\"\n+++\nBlog\n")
        File.write("templates/section.html", "[{{ page.path }}|{{ page.source_url }}]")
        File.write("templates/page.html", "{{ content }}")

        server = Hwaro::Services::Server.new
        options = markdown_source_watch_options
        server.markdown_source_watch_builder.run(options).should be_true
        File.file?("public/blog/index.md").should be_true

        FileUtils.mkdir_p("static/blog/index.md")
        File.write("static/blog/index.md/note.txt", "note")
        changeset = markdown_source_watch_changeset(static: ["static/blog/index.md/note.txt"])
        server.markdown_source_watch_strategy(changeset, "public").should eq(:full)
        server.markdown_source_watch_apply(changeset, options)

        File.read("public/blog/index.md/note.txt").should eq("note")
        File.read("public/blog/index.html").should contain("[blog/_index.md|]")
        File.read("public/blog/index.html").should_not contain("/blog/index.md")
      end
    end
  end
end
