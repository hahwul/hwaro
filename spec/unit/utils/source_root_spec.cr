require "../../support/build_helper"
require "../../../src/services/doctor"
require "../../../src/services/unused_assets"

private def in_linked_project(link : String, target : String, &)
  Dir.mktmpdir do |sandbox|
    outside = File.join(sandbox, "outside")
    FileUtils.mkdir_p(outside)
    File.write(File.join(outside, "private.md"), "+++\ntitle = \"Private\"\n+++\nSECRET")
    File.write(File.join(outside, "private.png"), "SECRET")
    project = File.join(sandbox, "site")
    FileUtils.mkdir_p(File.join(project, "templates"))
    FileUtils.mkdir_p(File.join(project, "public"))
    File.write(File.join(project, "public", "kept.html"), "last build")
    File.write(File.join(project, "config.toml"), "title = \"T\"\nbase_url = \"https://example.com\"\n")
    File.write(File.join(project, "templates", "page.html"), "{{ content }}")
    {"content", "static"}.each { |dir| FileUtils.mkdir_p(File.join(project, dir)) unless dir == link }
    Dir.cd(project) do
      File.symlink(target, link)
      yield outside
    end
  end
end

describe Hwaro::Utils::SourceRoot do
  {"content", "static"}.each do |dir|
    it "stops a build whose #{dir}/ leads outside the project, before clearing the output" do
      posix_only!("symlinks")
      in_linked_project(dir, "../outside") do
        error = expect_raises(Hwaro::HwaroError, /#{dir} is a link/) do
          with_captured_log { Hwaro::Core::Build::Builder.new.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public")) }
        end
        error.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
        Dir.children("public").should eq(["kept.html"])
      end
    end

    it "builds when #{dir}/ links to another directory of the project" do
      posix_only!("symlinks")
      in_linked_project(dir, "sources") do
        FileUtils.mkdir_p("sources")
        File.write("sources/a.md", "+++\ntitle = \"A\"\n+++\nbody")
        with_captured_log do
          Hwaro::Core::Build::Builder.new.run(Hwaro::Config::Options::BuildOptions.new(output_dir: "public")).should be_true
        end
        File.exists?(dir == "content" ? "public/a/index.html" : "public/a.md").should be_true
      end
    end

    it "deletes nothing through a linked #{dir}/" do
      posix_only!("symlinks")
      in_linked_project(dir, "../outside") do |outside|
        expect_raises(Hwaro::HwaroError, /#{dir} is a link/) { Hwaro::Services::UnusedAssets.new.run }
        File.exists?(File.join(outside, "private.png")).should be_true
      end
    end

    it "is reported by doctor for #{dir}/" do
      posix_only!("symlinks")
      in_linked_project(dir, "../outside") do
        issues = with_quiet_doctor
        issues.select { |i| i.id == "source-dir-outside-project" }.map(&.file).should eq([dir])
      end
    end
  end

  it "refuses a link into .git or .hwaro" do
    posix_only!("symlinks")
    {".git", ".hwaro"}.each do |name|
      in_linked_project("static", "#{name}/x") do
        FileUtils.mkdir_p("#{name}/x")
        Hwaro::Utils::SourceRoot.leads_out?("static").should be_true
      end
    end
  end

  it "leaves a directory the user names alone and checks a link found there" do
    posix_only!("symlinks")
    in_linked_project("content", "../outside") do |outside|
      Hwaro::Utils::SourceRoot.leads_out?("../outside").should be_false
      Hwaro::Utils::SourceRoot.leads_out?(outside).should be_false
      Hwaro::Utils::SourceRoot.leads_out?("missing").should be_false
      Hwaro::Utils::SourceRoot.leads_out?("content/").should be_true
      Hwaro::Utils::SourceRoot.leads_out?("content/new/dir").should be_true
      Hwaro::Utils::SourceRoot.leads_out?("static/new/dir").should be_false
      Hwaro::Utils::SourceRoot.leads_out?(File.expand_path("content")).should be_true
      Dir.cd("templates") do
        Hwaro::Utils::SourceRoot.leads_out?("../content").should be_true
        {"..", "../", "../..", "../static/.."}.each { |dir| Hwaro::Utils::SourceRoot.leads_out?(dir).should be_false }
      end
    end
  end
end

private def with_quiet_doctor : Array(Hwaro::Services::Issue)
  issues = [] of Hwaro::Services::Issue
  with_captured_log { issues = Hwaro::Services::Doctor.new.run }
  issues
end
