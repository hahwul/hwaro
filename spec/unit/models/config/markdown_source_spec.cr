require "../../../spec_helper"

describe "[markdown_source] config" do
  it "defaults to off, copy mode, and an empty repository" do
    source = load_config(%(title = "T")).markdown_source
    source.enabled.should be_false
    source.mode.should eq(Hwaro::Models::MarkdownSourceConfig::Mode::Copy)
    source.repository.should eq("")
    source.repository_mode?.should be_false
  end

  it "parses copy mode and keeps a repository string without checking it" do
    source = load_config(<<-TOML).markdown_source
      [markdown_source]
      enabled = true
      mode = "copy"
      repository = "not a url"
      TOML
    source.enabled.should be_true
    source.mode.should eq(Hwaro::Models::MarkdownSourceConfig::Mode::Copy)
    source.repository.should eq("not a url")
  end

  it "parses repository mode and strips surrounding whitespace" do
    source = load_config(<<-TOML).markdown_source
      [markdown_source]
      enabled = true
      mode = "repository"
      repository = "  https://github.com/user/repo/blob/main/content/  "
      TOML
    source.repository_mode?.should be_true
    source.repository.should eq("https://github.com/user/repo/blob/main/content/")
  end

  it "accepts an http URL with a host and no userinfo" do
    source = load_config(<<-TOML).markdown_source
      [markdown_source]
      mode = "repository"
      repository = "http://127.0.0.1/content"
      TOML
    source.repository.should eq("http://127.0.0.1/content")
  end

  it "rejects an unknown mode, including a different case" do
    expect_config_error(%([markdown_source]\nmode = "Copy")).message.to_s.should contain("unknown mode")
    expect_config_error(%([markdown_source]\nmode = 1)).message.to_s.should contain("unknown mode")
  end

  it "requires a repository URL in repository mode" do
    expect_config_error(%([markdown_source]\nmode = "repository")).message.to_s.should contain("repository is required")
    expect_config_error(%([markdown_source]\nmode = "repository"\nrepository = "   ")).message.to_s.should contain("repository is required")
    expect_config_error(%([markdown_source]\nmode = "repository"\nrepository = 1)).message.to_s.should contain("repository must be a string")
  end

  it "rejects a repository that is not an http or https URL" do
    [
      "javascript:alert(1)",
      "file:///tmp/secret.md",
      "//github.com/user/repo",
      "https://user:pass@github.com/user/repo",
      "https://user@github.com/user/repo",
      "https://example.com/content?ref=main",
      "https://example.com/content#file",
    ].each do |repository|
      err = expect_config_error(<<-TOML)
        [markdown_source]
        mode = "repository"
        repository = "#{repository}"
        TOML
      err.message.to_s.should contain("http or https"), repository
    end
  end

  it "warns on an unknown key and on a non-string repository in copy mode" do
    log = with_captured_log { load_config(%([markdown_source]\nextra = true\nrepository = 1)) }
    log.should contain("[markdown_source]: unknown key 'extra'")
    log.should contain("ignoring non-string repository")
    load_config(%([markdown_source]\nrepository = 1)).markdown_source.repository.should eq("")
  end

  it "builds the copy URL and the repository URL from the page path" do
    source = Hwaro::Models::MarkdownSourceConfig.new
    source.copy_url("/").should eq("/index.md")
    source.copy_url("/blog/hello/").should eq("/blog/hello/index.md")

    source.repository = "https://github.com/user/repo/blob/main/content/"
    source.repository_url("blog/hello.md").should eq("https://github.com/user/repo/blob/main/content/blog/hello.md")
    source.repository = "https://github.com/user/repo/blob/main/content//"
    source.repository_url("blog/hello world.md").should eq("https://github.com/user/repo/blob/main/content//blog/hello%20world.md")
    source.repository_url("../secret.md").should eq("")
  end

  it "refuses a symlink that resolves outside the content directory" do
    Dir.mktmpdir do |root|
      project = File.join(root, "site")
      FileUtils.mkdir_p(File.join(project, "content"))
      secret = File.join(root, "secret.md")
      File.write(secret, "SECRET")
      leak = File.join(project, "content", "leak.md")
      File.symlink(secret, leak)
      owned = File.join(project, "content", "ok.md")
      File.write(owned, "OK")

      source = Hwaro::Models::MarkdownSourceConfig.new
      unsafe = source.authored_source("leak.md", project).not_nil!
      unsafe[:unsafe].should be_true
      unsafe[:file].should eq(leak)
      Hwaro::Utils::PathUtils.publishable_project_source?(leak, project).should be_false

      safe = source.authored_source("ok.md", project).not_nil!
      safe[:unsafe].should be_false
      safe[:file].should eq(owned)
      source.authored_source("missing.md", project).should be_nil
      source.authored_source("../secret.md", project).should be_nil
    end
  end

  it "ships a commented snippet that leaves the feature off" do
    snippet = Hwaro::Services::ConfigSnippets.markdown_source
    snippet.should contain("# [markdown_source]")
    snippet.should contain("# enabled = false")
    snippet.should_not contain("\n[markdown_source]")
  end
end
