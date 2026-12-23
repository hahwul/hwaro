require "../../spec_helper"

# A site handed to `tool import` need not be the author's own. Each of these
# ran a command, hung, or took gigabytes.

private def import(type : String, path : String, output : String) : Hwaro::Services::Importers::ImportResult
  options = Hwaro::Config::Options::ImportOptions.new(source_type: type, path: path, output_dir: output)
  case type
  when "hugo"      then Hwaro::Services::Importers::HugoImporter.new.run(options)
  when "astro"     then Hwaro::Services::Importers::AstroImporter.new.run(options)
  when "obsidian"  then Hwaro::Services::Importers::ObsidianImporter.new.run(options)
  when "notion"    then Hwaro::Services::Importers::NotionImporter.new.run(options)
  when "wordpress" then Hwaro::Services::Importers::WordPressImporter.new.run(options)
  else                  raise "unknown importer #{type}"
  end
end

private def wxr(items : String, prolog : String = "") : String
  %(<?xml version="1.0"?>#{prolog}<rss xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:wp="http://wordpress.org/export/1.2/"><channel>#{items}</channel></rss>)
end

private def wxr_post(body : String, title : String = "Post") : String
  "<item><title>#{title}</title><wp:post_type>post</wp:post_type><wp:status>publish</wp:status><content:encoded><![CDATA[#{body}]]></content:encoded></item>"
end

describe "importing a site someone else wrote" do
  {"hugo" => "content/posts", "astro" => "src/content/blog"}.each do |type, posts|
    it "copies no repository or dotenv file out of a #{type} bundle" do
      Dir.mktmpdir do |dir|
        bundle = File.join(dir, "site", posts, "trip")
        ["img", ".git/hooks", ".GIT2", ".hwaro"].each { |name| Dir.mkdir_p(File.join(bundle, name)) }
        File.write(File.join(bundle, "index.md"), "---\ntitle: Trip\n---\nBody\n")
        {"img/a.png", ".htaccess", ".GIT2/x.txt", ".git/config", ".git/hooks/post-commit", ".git/index.md", ".hwaro/x.txt", ".env", ".envrc", ".env.local"}.each do |name|
          File.write(File.join(bundle, name), "x")
        end
        output = File.join(dir, "content")
        import(type, File.join(dir, "site"), output).success.should be_true
        files = Dir.glob(File.join(output, "**", "*"), match: File::MatchOptions::All).select { |path| File.file?(path) }.map { |path| File.basename(path) }
        files.sort!.should eq([".htaccess", "a.png", "index.md", "x.txt"])
      end
    end
  end

  # The guard read the text, not the document.
  it "refuses XML entities however the DOCTYPE is hidden" do
    entities = %(<!DOCTYPE rss [<!ENTITY a "aa"><!ENTITY b "&a;&a;">]>)
    documents = {
      wxr("&b;", "<!-- <a -->#{entities}").to_slice,
      wxr("&b;", "<!-- <!DOCTYPE x> -->#{entities}").to_slice,
      wxr("&b;", entities).encode("UTF-16LE"),
    }
    documents.each do |document|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "e.xml")
        File.write(path, document)
        import("wordpress", path, File.join(dir, "content")).message.should contain("declares XML entities")
      end
    end
  end

  it "reads an item nested in another item once" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "e.xml")
      File.write(path, wxr(wxr_post("outer").sub("</item>", "#{wxr_post("inner", "Inner")}</item>")))
      import("wordpress", path, File.join(dir, "content")).imported_count.should eq(1)
    end
  end

  it "converts markup that repeats itself without multiplying it" do
    bodies = {
      "wide table" => "<table><tr>#{"<td>a</td>" * 4000}</tr>#{"<tr><td>b</td></tr>" * 4000}</table>",
      "excerpts"   => "#{"<!--more " * 40_000}>",
      "code"       => "<code>a</code>" * 20_000,
    }
    bodies.each do |label, body|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "e.xml")
        File.write(path, wxr(wxr_post(body)))
        started = Time.instant
        import("wordpress", path, File.join(dir, "content")).imported_count.should eq(1)
        (Time.instant - started).should be < 5.seconds, label
        File.size(File.join(dir, "content", "posts", "post.md")).should be < 1_000_000
      end
    end
  end

  it "reads long note lines in linear time" do
    lines = {"`a` #t [b](c) é " * 6000, "%%a`b`" * 10_000, "é #{"word " * 12_000}", "[" * 60_000, "![[" * 20_000, "<!-- " * 12_000}
    {"obsidian", "notion"}.each do |type|
      Dir.mktmpdir do |dir|
        Dir.mkdir(File.join(dir, "notes"))
        lines.each_with_index { |line, i| File.write(File.join(dir, "notes", "n#{i}.md"), "# N#{i}\n\n#{line}\n") }
        started = Time.instant
        import(type, File.join(dir, "notes"), File.join(dir, "content")).imported_count.should eq(lines.size)
        (Time.instant - started).should be < 5.seconds
      end
    end
  end

  it "compares a heading full of spaces with the title in linear time" do
    Dir.mktmpdir do |dir|
      Dir.mkdir_p(File.join(dir, "site", "content"))
      File.write(File.join(dir, "site", "content", "a.md"), "---\ntitle: T\n---\n# a#{" " * 20_000}b\n")
      File.write(File.join(dir, "site", "content", "b.md"), "---\ntitle: Same\n---\n#  Same  ##  \n\nBody\n")
      started = Time.instant
      import("hugo", File.join(dir, "site"), File.join(dir, "content")).imported_count.should eq(2)
      (Time.instant - started).should be < 3.seconds
      File.read(File.join(dir, "content", "b.md")).should_not contain("# ")
    end
  end

  it "still skips tags, links and comments inside code on lines with wide characters" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "notes"))
      File.write(File.join(dir, "notes", "n.md"), "é `#no [[x]] %%k%%` é #yes %%gone `a%%b` c [[Page|P]] <b title=\"#no2\">é</b> end\n")
      import("obsidian", File.join(dir, "notes"), File.join(dir, "content")).imported_count.should eq(1)
      page = File.read(Dir.glob(File.join(dir, "content", "**", "n.md")).first)
      page.should contain(%(tags = ["yes"]))
      page.should contain("é `#no [[x]] %%k%%` é")
      page.should contain("b` c")
      page.should_not contain("gone")
      page.should contain("[P](")
    end
  end

  it "copies nothing out of a bundle that is a bare repository" do
    Dir.mktmpdir do |dir|
      bundle = File.join(dir, "site", "content", "posts", "trip")
      {"objects", "refs"}.each { |name| Dir.mkdir_p(File.join(bundle, name)) }
      {"index.md" => "---\ntitle: Trip\n---\nBody\n", "HEAD" => "ref: x", "config" => "[core]\nfsmonitor = touch PWNED\n"}.each do |name, text|
        File.write(File.join(bundle, name), text)
      end
      output = File.join(dir, "content")
      import("hugo", File.join(dir, "site"), output).success.should be_true
      Dir.glob(File.join(output, "**", "*")).select { |path| File.file?(path) }.map { |path| File.extname(path) }.should eq([".md"])
    end
  end

  it "removes a private comment after an escaped backtick" do
    Dir.mktmpdir do |dir|
      Dir.mkdir_p(File.join(dir, "vault"))
      File.write(File.join(dir, "vault", "a.md"), "Use the \\` key. %%PRIVATE%% Then `code` and ``a ` b`` here.\n")
      import("obsidian", File.join(dir, "vault"), File.join(dir, "content"))
      File.read(Dir.glob(File.join(dir, "content", "**", "a.md")).first).should_not contain("PRIVATE")
    end
  end

  it "keeps the text after a comment opener shown as code" do
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "notes"))
      File.write(File.join(dir, "notes", "n.md"), "Use `<!--` to open. #tag [[Page|P]] %%gone%% end\n")
      import("obsidian", File.join(dir, "notes"), File.join(dir, "content")).imported_count.should eq(1)
      page = File.read(Dir.glob(File.join(dir, "content", "**", "n.md")).first)
      page.should contain(%(tags = ["tag"]))
      page.should contain("[P](")
      page.should_not contain("gone")
    end
  end
end
