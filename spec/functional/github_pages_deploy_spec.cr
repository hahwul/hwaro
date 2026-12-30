require "../spec_helper"

private PAGES_BIN = hwaro_binary
private PAGES_REF = "refs/heads/site/releases"
private PAGES_ENV = {"GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => File::NULL}

private def pages_spec_git(dir : String, *args)
  output = IO::Memory.new
  err = IO::Memory.new
  status = Process.run("git", args, chdir: dir, env: PAGES_ENV, output: output, error: err)
  raise "git #{args.join(' ')} failed: #{err}" unless status.success?
  output.to_s
end

private def pages_spec_deploy(site : String, *args, env = PAGES_ENV)
  output = IO::Memory.new
  err = IO::Memory.new
  {% if flag?(:windows) %}
    # These short-lived deploy children run many sequential Git commands.
    # Bound their worker pool after intermittent 0xC0000409 exits on Windows.
    # Keep the parent suite and the native build smoke test at their defaults.
    env = env.merge({"CRYSTAL_WORKERS" => "1"})
  {% end %}
  status = Process.run(PAGES_BIN, ["deploy"] + args.to_a, chdir: site, env: env, output: output, error: err)
  # An abnormal status has no exit code. Keep the Windows exception
  # name (or signal) and the child's diagnostics instead of masking it.
  unless code = status.exit_code?
    raise "hwaro deploy terminated abnormally (#{status}, #{status.exit_reason}): #{err}"
  end
  {code, output.to_s, err.to_s}
end

private def with_pages_repo(&)
  Dir.mktmpdir do |dir|
    remote = File.join(dir, "publish remote.git")
    site = File.join(dir, "site")
    seed = File.join(dir, "initial")
    pages_spec_git(dir, "init", "--bare", remote)
    [site, seed].each do |repo|
      pages_spec_git(dir, "init", "-b", "main", repo)
      pages_spec_git(repo, "config", "user.name", "Pages Test")
      pages_spec_git(repo, "config", "user.email", "pages@example.test")
    end
    File.write(File.join(seed, "stale.html"), "old")
    Dir.mkdir(File.join(seed, ".hidden"))
    File.write(File.join(seed, ".hidden", "stale"), "old hidden")
    pages_spec_git(seed, "add", "--all")
    pages_spec_git(seed, "commit", "-m", "Initial published site")
    pages_spec_git(seed, "push", remote, "HEAD:#{PAGES_REF}")

    %w[content templates static static/.well-known].each { |path| Dir.mkdir(File.join(site, path)) }
    File.write(File.join(site, "content", "_index.md"), "+++\ntitle = \"Pages deployment\"\n+++\nHello from main.\n")
    File.write(File.join(site, "templates", "section.html"), "{{ content }}")
    File.write(File.join(site, "static", "CNAME"), "example.test\n")
    File.write(File.join(site, "static", ".well-known", "verification"), "challenge\n")
    File.write(File.join(site, "config.toml"), <<-TOML)
      title = "Pages Test"
      base_url = "https://example.test"

      [deployment]
      target = "pages"
      source_dir = "prebuilt"

      [[deployment.targets]]
      name = "other"
      path = "unused"

      [[deployment.targets]]
      name = "pages"
      type = "github-pages"
      remote = "web"
      branch = "site/releases"
      build = true
      TOML
    File.write(File.join(site, "config.production.toml"), "[build]\noutput_dir = \"production output\"\n")
    pages_spec_git(site, "add", "--all")
    pages_spec_git(site, "commit", "-m", "Source")
    pages_spec_git(site, "remote", "add", "web", "../unused fetch.git")
    pages_spec_git(site, "remote", "set-url", "--push", "web", "../publish remote.git")

    yield site, remote, seed
  end
end

describe "hwaro deploy with a GitHub Pages branch target" do
  it "builds from the selected environment, fast-forwards the configured push remote, and skips identical publishes" do
    with_pages_repo do |site, remote, _|
      parent = pages_spec_git(remote, "rev-parse", PAGES_REF).strip
      head = pages_spec_git(site, "rev-parse", "HEAD")
      index_path = File.join(site, ".git", "index")
      git_index = File.read(index_path)
      env = PAGES_ENV.merge({"GIT_INDEX_FILE" => index_path})
      wrong_remote = File.join(File.dirname(remote), "unselected push.git")
      pages_spec_git(site, "config", "url.#{wrong_remote}.pushInsteadOf", remote)

      code, output, _ = pages_spec_deploy(site, "--list-targets", "--json")
      code.should eq(0)
      targets = JSON.parse(output).as_a
      targets.first["url"].as_s.should eq("unused")
      targets.first["build"].as_bool.should be_false
      targets.last["branch"].as_s.should eq("site/releases")
      targets.last["build"].as_bool.should be_true

      code, output, _ = pages_spec_deploy(site, "--dry-run", "--env", "production")
      code.should eq(0)
      output.should contain("web:#{PAGES_REF}")
      output.should contain("production output")
      output.should contain(".nojekyll")

      code, output, _ = pages_spec_deploy(site, "--dry-run", "--json", "--env", "production")
      code.should eq(0)
      plan = JSON.parse(output).as_a
      plan.map(&.["action"].as_s).should eq(["build", "publish"])
      plan.last["destination"].as_s.should eq("web:#{PAGES_REF}")
      Dir.exists?(File.join(site, "production output")).should be_false
      pages_spec_git(remote, "rev-parse", PAGES_REF).strip.should eq(parent)

      code, output, err = pages_spec_deploy(site, "--json", "--env", "production", env: env)
      {code, err}.should eq({0, ""})
      result = JSON.parse(output)["targets"][0]
      result["status"].as_s.should eq("ok")
      result["created"].as_i.should be >= 4
      result["deleted"].as_i.should eq(2)

      tip = pages_spec_git(remote, "rev-parse", PAGES_REF)
      pages_spec_git(remote, "rev-parse", "#{PAGES_REF}^").strip.should eq(parent)
      pages_spec_git(remote, "show", "#{PAGES_REF}:index.html").should contain("Hello from main.")
      pages_spec_git(remote, "show", "#{PAGES_REF}:.nojekyll").should eq("")
      pages_spec_git(remote, "show", "#{PAGES_REF}:CNAME").should eq("example.test\n")
      pages_spec_git(remote, "show", "#{PAGES_REF}:.well-known/verification").should eq("challenge\n")
      pages_spec_git(remote, "ls-tree", "-r", "--name-only", PAGES_REF).should_not contain("stale")
      pages_spec_git(site, "rev-parse", "HEAD").should eq(head)
      pages_spec_git(site, "branch", "--show-current").strip.should eq("main")
      File.read(index_path).should eq(git_index)
      pages_spec_git(site, "worktree", "list", "--porcelain").scan(/^worktree /).size.should eq(1)
      File.exists?(File.join(site, ".git", "FETCH_HEAD")).should be_false

      code, output, _ = pages_spec_deploy(site, "--json", "--env", "production")
      code.should eq(0)
      JSON.parse(output)["targets"][0]["created"].as_i.should eq(0)
      pages_spec_git(remote, "rev-parse", PAGES_REF).should eq(tip)
    end
  end

  it "publishes explicit prebuilt output with raw file bytes and honors confirmation and deletion limits" do
    with_pages_repo do |site, remote, _|
      source = File.join(site, "build ready")
      Dir.mkdir(source)
      File.write(File.join(source, "index.html"), "prebuilt\r\n")
      File.write(File.join(source, ".gitattributes"), "*.html text eol=lf\n")
      File.write(File.join(source, ".gitignore"), "*.html\n")
      File.write(File.join(source, ".env"), "not site output")
      File.write(File.join(source, ".nojekyll"), "provided\n")
      parent = pages_spec_git(remote, "rev-parse", PAGES_REF)
      args = {"--source", source, "--json"}

      code, output, _ = pages_spec_deploy(site, *args, "--confirm", "--force")
      code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(output)["targets"][0]["error"]["message"].as_s.should contain("Cannot prompt")
      code, output, _ = pages_spec_deploy(site, *args, "--max-deletes", "1")
      code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(output)["targets"][0]["error"]["message"].as_s.should contain("Refusing to delete 2 files")
      pages_spec_git(remote, "rev-parse", PAGES_REF).should eq(parent)

      code, output, _ = pages_spec_deploy(site, *args)
      code.should eq(0)
      JSON.parse(output)["status"].as_s.should eq("ok")
      Dir.exists?(File.join(site, "public")).should be_false
      pages_spec_git(remote, "show", "#{PAGES_REF}:index.html").should eq("prebuilt\r\n")
      pages_spec_git(remote, "show", "#{PAGES_REF}:.nojekyll").should eq("provided\n")
      pages_spec_git(remote, "ls-tree", "-r", "--name-only", PAGES_REF).should_not contain(".env")

      code, output, _ = pages_spec_deploy(site, "--json", "--source", File.join(site, ".git"))
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      JSON.parse(output)["targets"][0]["error"]["message"].as_s.should contain("protected source directory")

      config = File.join(site, "config.toml")
      File.write(config, File.read(config).sub("build = true", "build = false").sub("prebuilt", "build ready"))
      tip = pages_spec_git(remote, "rev-parse", PAGES_REF)
      pages_spec_deploy(site)[0].should eq(0)
      pages_spec_git(remote, "rev-parse", PAGES_REF).should eq(tip)
    end
  end

  it "requires an existing publishing branch" do
    with_pages_repo do |site, remote, _|
      config = File.join(site, "config.toml")
      File.write(config, File.read(config).sub("site/releases", "missing-pages"))
      code, _, err = pages_spec_deploy(site)
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("missing-pages")
      err.should contain("does not exist")
      Dir.exists?(File.join(site, "public")).should be_false
      pages_spec_git(remote, "for-each-ref", "--format=%(refname)", "refs/heads/").lines.should eq([PAGES_REF])
    end
  end

  it "checks the remote branch without building or publishing and supports Codeberg's pages default" do
    with_pages_repo do |site, remote, seed|
      config = File.join(site, "config.toml")
      File.write(config, File.read(config).sub("github-pages", "codeberg-pages").sub("branch = \"site/releases\"\n", ""))
      pages_spec_git(seed, "push", remote, "HEAD:refs/heads/pages")
      parent = pages_spec_git(remote, "rev-parse", "pages")
      code, output, _ = pages_spec_deploy(site, "--check", "--json")
      code.should eq(0)
      JSON.parse(output)["targets"].as_a.map(&.as_s).should eq(["pages"])
      Dir.exists?(File.join(site, "public")).should be_false
      pages_spec_git(remote, "rev-parse", "pages").should eq(parent)
      File.exists?(File.join(site, ".git", "FETCH_HEAD")).should be_false

      pages_spec_deploy(site)[0].should eq(0)
      pages_spec_git(remote, "rev-parse", "pages^").should eq(parent)
      pages_spec_git(remote, "show", "pages:.well-known/verification").should eq("challenge\n")
      pages_spec_git(remote, "ls-tree", "-r", "--name-only", "pages").lines.should_not contain(".nojekyll")
    end
  end

  it "identifies missing configuration before looking for build output" do
    with_pages_repo do |site, _, _|
      code, _, err = pages_spec_deploy(site, "typo", "--dry-run")
      code.should eq(Hwaro::Errors::EXIT_USAGE)
      err.should contain("Unknown deploy target: typo")

      pages_spec_git(site, "remote", "remove", "web")
      code, _, err = pages_spec_deploy(site, "--dry-run")
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("remote \"web\" is unavailable")

      File.write(File.join(site, "config.toml"), "title = \"Fresh project\"\n")
      code, _, err = pages_spec_deploy(site, "--dry-run")
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("[[deployment.targets]]")
      err.should contain("type = \"github-pages\"")
    end
  end

  it "builds once for several local targets and honors the prebuilt override" do
    with_pages_repo do |site, _, _|
      File.write(File.join(site, "config.toml"), <<-TOML)
        title = "Deploy"
        base_url = "https://example.test"

        [build]
        output_dir = "dist"
        hooks.pre = ["echo build >> build-count"]

        [deployment]
        build = true
        source_dir = "prebuilt"

        [[deployment.targets]]
        name = "one"
        path = "published-one"

        [[deployment.targets]]
        name = "two"
        path = "published-two"
        build = true

        [[deployment.targets]]
        name = "old"
        path = "published-old"
        build = false
        TOML
      count = File.join(site, "build-count")
      code, output, _ = pages_spec_deploy(site, "one", "two", "--dry-run", "--json")
      code.should eq(0)
      JSON.parse(output).as_a.map(&.["action"].as_s).should eq(["build", "publish", "publish"])
      File.exists?(count).should be_false

      code, output, _ = pages_spec_deploy(site, "one", "--confirm", "--json")
      code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(output)["targets"][0]["error"]["message"].as_s.should contain("Cannot prompt")
      File.exists?(count).should be_false
      Dir.exists?(File.join(site, "dist")).should be_false

      code, output, _ = pages_spec_deploy(site, "old", "--json")
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      JSON.parse(output)["error"]["message"].as_s.should contain("Source directory not found")

      code, output, _ = pages_spec_deploy(site, "one", "two", "--json")
      code.should eq(0)
      JSON.parse(output)["targets"].as_a.size.should eq(2)
      File.read_lines(count).size.should eq(1)
      %w[published-one published-two].each do |dir|
        File.read(File.join(site, dir, "index.html")).should contain("Hello from main.")
      end

      prebuilt = File.join(site, "prebuilt")
      Dir.mkdir(prebuilt)
      File.write(File.join(prebuilt, "index.html"), "old build")
      pages_spec_deploy(site, "old")[0].should eq(0)
      File.read(File.join(site, "published-old", "index.html")).should eq("old build")
      pages_spec_deploy(site, "one", "--source", prebuilt)[0].should eq(0)
      File.read(File.join(site, "published-one", "index.html")).should eq("old build")
      File.read_lines(count).size.should eq(1)
    end
  end

  it "checks the cloud CLI before building and keeps dry-run usable offline" do
    with_pages_repo do |site, _, _|
      File.write(File.join(site, "config.toml"), <<-TOML)
        title = "Deploy"
        base_url = "https://example.test"

        [[deployment.targets]]
        name = "cloud"
        url = "az://bucket/site"
        build = true
        TOML
      env = PAGES_ENV.merge({"PATH" => File.join(site, "missing-bin")})
      pages_spec_deploy(site, "--dry-run", env: env)[0].should eq(0)
      code, _, err = pages_spec_deploy(site, "--check", env: env)
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("requires 'az' on PATH")
      pages_spec_deploy(site, env: env)[0].should eq(Hwaro::Errors::EXIT_CONFIG)
      Dir.exists?(File.join(site, "public")).should be_false
    end
  end

  it "validates local globs and risky command confirmations before building and exposes commands in dry-run" do
    with_pages_repo do |site, _, _|
      File.write(File.join(site, "config.toml"), <<-TOML)
        title = "Deploy"
        base_url = "https://example.test"

        [build]
        output_dir = "dist"
        hooks.pre = ["echo build >> build-count"]

        [deployment]
        build = true

        [[deployment.targets]]
        name = "bad-glob"
        path = "published-bad"
        include = "[unclosed"

        [[deployment.targets]]
        name = "risky"
        url = "https://example.test"
        command = "echo {source} | cat"
        TOML
      count = File.join(site, "build-count")

      code, _, err = pages_spec_deploy(site, "bad-glob", "--check")
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("Invalid include glob")

      code, _, err = pages_spec_deploy(site, "bad-glob", "--dry-run")
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("Invalid include glob")

      code, _, err = pages_spec_deploy(site, "bad-glob")
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      err.should contain("Invalid include glob")
      File.exists?(count).should be_false
      Dir.exists?(File.join(site, "dist")).should be_false

      code, output, _ = pages_spec_deploy(site, "risky", "--dry-run", "--json")
      code.should eq(0)
      plan = JSON.parse(output).as_a
      plan.map(&.["action"].as_s).should eq(["build", "publish"])
      plan.last["path"].as_s.should contain("Run command: echo ")
      plan.last["path"].as_s.should contain("| cat")

      code, output, _ = pages_spec_deploy(site, "risky", "--json")
      code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(output)["targets"][0]["error"]["message"].as_s.should contain("Cannot prompt")
      File.exists?(count).should be_false
      Dir.exists?(File.join(site, "dist")).should be_false
    end
  end

  it "preserves per-target dry-run formatting when mixing build and prebuilt targets" do
    with_pages_repo do |site, _, _|
      prebuilt = File.join(site, "prebuilt")
      dest_old = File.join(site, "published-old")
      Dir.mkdir(prebuilt)
      Dir.mkdir(dest_old)
      File.write(File.join(prebuilt, "index.html"), "prebuilt")
      File.write(File.join(dest_old, "stale.html"), "stale")

      File.write(File.join(site, "config.toml"), <<-TOML)
        title = "Deploy"
        base_url = "https://example.test"

        [build]
        output_dir = "dist"

        [deployment]
        build = true
        source_dir = "prebuilt"

        [[deployment.targets]]
        name = "one"
        path = "published-one"

        [[deployment.targets]]
        name = "two"
        path = "published-two"

        [[deployment.targets]]
        name = "old"
        path = "published-old"
        build = false
        TOML

      code, output, _ = pages_spec_deploy(site, "one", "two", "old", "--dry-run")
      code.should eq(0)
      output.scan("Build site").size.should eq(1)
      output.should contain("dry run · one")
      output.should contain("dry run · two")
      output.should contain("copy 1, delete 1, skip 0")
      output.should contain("+ index.html")
      output.should contain("- stale.html")
      output.should_not contain("stale.html →")

      # Up-to-date prebuilt target still renders its receipt in a mixed dry-run.
      File.delete(File.join(dest_old, "stale.html"))
      File.write(File.join(dest_old, "index.html"), "prebuilt")
      code, output, _ = pages_spec_deploy(site, "one", "old", "--dry-run")
      code.should eq(0)
      output.should contain("copy 0, delete 0, skip 1")
    end
  end

  {% unless flag?(:windows) %}
    it "reports a concurrent publish and retries on top of it with a fast-forward" do
      with_pages_repo do |site, remote, seed|
        pages_spec_git(seed, "commit", "--allow-empty", "-m", "Concurrent deployment")
        competing = pages_spec_git(seed, "rev-parse", "HEAD").strip
        pages_spec_git(seed, "push", remote, "HEAD:refs/heads/concurrent")
        hook = File.join(remote, "hooks", "pre-receive")
        File.write(hook, "#!/bin/sh\nunset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES\nexec git update-ref #{PAGES_REF} #{competing}\n")
        File.chmod(hook, 0o755)

        code, output, _ = pages_spec_deploy(site, "--force", "--json")
        code.should eq(Hwaro::Errors::EXIT_NETWORK)
        result = JSON.parse(output)["targets"][0]
        result["error"]["message"].as_s.should contain("changed during deployment")
        result["created"].as_i.should eq(0)
        pages_spec_git(remote, "rev-parse", PAGES_REF).strip.should eq(competing)
        pages_spec_git(site, "worktree", "list", "--porcelain").scan(/^worktree /).size.should eq(1)

        File.delete(hook)
        pages_spec_deploy(site)[0].should eq(0)
        pages_spec_git(remote, "rev-parse", "#{PAGES_REF}^").strip.should eq(competing)
      end
    end
  {% end %}
  it "publishes prebuilt targets when a build target fails base URL validation" do
    with_pages_repo do |site, _, _|
      Dir.mkdir(File.join(site, "prebuilt"))
      File.write(File.join(site, "prebuilt/index.html"), "prebuilt")
      File.write(File.join(site, "config.toml"), <<-TOML)
        title = "Deploy"
        base_url = "https://${HWARO_TEST_DEPLOY_MISSING_HOST}"

        [build]
        hooks.pre = ["echo build >> build-count"]

        [deployment]
        build = true
        source_dir = "prebuilt"

        [[deployment.targets]]
        name = "building"
        path = "built"

        [[deployment.targets]]
        name = "prebuilt"
        path = "published"
        build = false
        TOML

      code, output, _ = pages_spec_deploy(site, "building", "prebuilt", "--json",
        env: PAGES_ENV.merge({"HWARO_TEST_DEPLOY_MISSING_HOST" => nil}))
      code.should eq(Hwaro::Errors::EXIT_CONFIG)
      results = JSON.parse(output)["targets"].as_a
      results.map { |result| {result["name"].as_s, result["status"].as_s} }.should eq([
        {"building", "error"}, {"prebuilt", "ok"},
      ])
      results.first["error"]["message"].as_s.should contain("base_url")
      File.exists?(File.join(site, "build-count")).should be_false
      File.read(File.join(site, "published/index.html")).should eq("prebuilt")
    end
  end
end
