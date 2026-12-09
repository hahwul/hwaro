require "../../../spec_helper"
require "../../../../src/services/deployer"

describe "Hwaro::Services::Deployer build and preflight" do
  it "does not mutate options.check when calling Deployer#check" do
    Dir.mktmpdir do |dir|
      dest = File.join(dir, "out")
      config = Hwaro::Models::Config.new
      config.build.output_dir = File.join(dir, "dist")
      target = Hwaro::Models::DeploymentTarget.new
      target.name = "local"
      target.url = dest
      target.build = true
      config.deployment.targets << target

      options = Hwaro::Config::Options::DeployOptions.new(targets: ["local"])
      options.check.should be_false

      names = Hwaro::Services::Deployer.new.check(options, config)
      names.should eq(["local"])
      options.check.should be_false
    end
  end

  it "keeps deploy_structured quiet during dry-run with build = true" do
    Dir.mktmpdir do |dir|
      dest = File.join(dir, "out")
      config = Hwaro::Models::Config.new
      config.build.output_dir = File.join(dir, "dist")
      target = Hwaro::Models::DeploymentTarget.new
      target.name = "local"
      target.url = dest
      target.build = true
      config.deployment.targets << target

      options = Hwaro::Config::Options::DeployOptions.new(targets: ["local"], dry_run: true)
      log = with_captured_log do
        results = Hwaro::Services::Deployer.new.deploy_structured(options, config)
        results.size.should eq(1)
        results.first.status.should eq("ok")
      end
      log.should_not contain("dry run · local")
    end
  end

  it "prints the expanded command before prompting and prompts only once for risky build = true commands" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        Dir.mkdir("templates")
        File.write(File.join("content", "_index.md"), "+++\ntitle = \"Home\"\n+++\nHello\n")
        File.write(File.join("templates", "section.html"), "{{ content }}")
        File.write("config.toml", "title = \"Demo\"\nbase_url = \"https://example.test\"\n")

        marker = File.join(dir, "ran")
        config = Hwaro::Models::Config.load
        config.build.output_dir = File.join(dir, "dist")
        target = Hwaro::Models::DeploymentTarget.new
        target.name = "cmd"
        target.url = "https://example.test"
        target.build = true
        target.command = "echo ok > ran && echo done"
        config.deployment.targets << target

        options = Hwaro::Config::Options::DeployOptions.new(targets: ["cmd"], confirm: true)
        Hwaro::CLI::Prompt.interactive = true
        # Only one "y\n" is supplied; a second prompt would see EOF (false) and cancel the command.
        Hwaro::CLI::Prompt.input = IO::Memory.new("y\n")
        begin
          log = with_captured_log do
            Hwaro::Services::Deployer.new.run(options, config).should be_true
          end
          File.exists?(marker).should be_true
          # Expanded command is logged once, before confirmation, not hidden behind target.url.
          log.scan("Command: echo ok >").size.should eq(1)
          log.scan("Deploy command contains shell metacharacters").size.should eq(1)
          cmd_idx = log.index!("Command: echo ok >")
          prompt_idx = log.index!("Build and run deploy command for 'cmd'?")
          cmd_idx.should be < prompt_idx
        ensure
          Hwaro::CLI::Prompt.interactive = nil
          Hwaro::CLI::Prompt.input = STDIN
        end
      end
    end
  end

  it "rejects an unresolved base_url env var during --check and --dry-run when build = true" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        env_var = "HWARO_TEST_UNSET_DEPLOY_BASE_URL"
        ENV.delete(env_var)
        File.write("config.toml", <<-TOML)
          title = "Demo"
          base_url = "${#{env_var}}"

          [deployment]
          build = true

          [[deployment.targets]]
          name = "local"
          path = "published"
          TOML

        config = Hwaro::Models::Config.load
        options = Hwaro::Config::Options::DeployOptions.new(targets: ["local"])

        err = expect_raises(Hwaro::HwaroError) { Hwaro::Services::Deployer.new.check(options, config) }
        err.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)
        err.message.to_s.should contain(env_var)

        err2 = expect_raises(Hwaro::HwaroError) { Hwaro::Services::Deployer.new.plan(options, config) }
        err2.code.should eq(Hwaro::Errors::HWARO_E_CONFIG)

        # Prebuilt --source skips the build and is unaffected by base_url resolution.
        prebuilt = File.join(dir, "prebuilt")
        Dir.mkdir(prebuilt)
        File.write(File.join(prebuilt, "index.html"), "ok")
        prebuilt_opts = Hwaro::Config::Options::DeployOptions.new(source_dir: prebuilt, targets: ["local"])
        Hwaro::Services::Deployer.new.check(prebuilt_opts, config).should eq(["local"])
      end
    end
  end

  it "reuses a shared build failure across targets in deploy_structured without re-running build hooks" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        Dir.mkdir("templates")
        File.write(File.join("content", "_index.md"), "+++\ntitle = \"Home\"\n+++\nHello\n")
        File.write(File.join("templates", "section.html"), "{{ content }}")
        count = File.join(dir, "hook-count")
        File.write("config.toml", <<-TOML)
          title = "Demo"
          base_url = "https://example.test"

          [build]
          output_dir = "dist"
          hooks.pre = ["echo run >> hook-count && exit 1"]

          [deployment]
          build = true

          [[deployment.targets]]
          name = "one"
          path = "published-one"

          [[deployment.targets]]
          name = "two"
          path = "published-two"
          TOML

        config = Hwaro::Models::Config.load
        options = Hwaro::Config::Options::DeployOptions.new(targets: ["one", "two"])
        results = Hwaro::Services::Deployer.new.deploy_structured(options, config)
        results.size.should eq(2)
        results.map(&.status).should eq(["error", "error"])
        File.read_lines(count).size.should eq(1)
      end
    end
  end

  it "defers the shared build when the first confirmed target is declined and builds on the next approved target" do
    Dir.mktmpdir do |dir|
      Dir.cd(dir) do
        Dir.mkdir("content")
        Dir.mkdir("templates")
        File.write(File.join("content", "_index.md"), "+++\ntitle = \"Home\"\n+++\nHello\n")
        File.write(File.join("templates", "section.html"), "{{ content }}")
        File.write("config.toml", <<-TOML)
          title = "Demo"
          base_url = "https://example.test"

          [build]
          output_dir = "dist"

          [deployment]
          build = true

          [[deployment.targets]]
          name = "one"
          path = "published-one"

          [[deployment.targets]]
          name = "two"
          path = "published-two"
          TOML

        config = Hwaro::Models::Config.load
        options = Hwaro::Config::Options::DeployOptions.new(targets: ["one", "two"], confirm: true)
        Hwaro::CLI::Prompt.interactive = true
        Hwaro::CLI::Prompt.input = IO::Memory.new("n\ny\n")
        begin
          with_captured_log do
            Hwaro::Services::Deployer.new.run(options, config).should be_true
          end
          Dir.exists?(File.join(dir, "published-one")).should be_false
          File.read(File.join(dir, "published-two", "index.html")).should contain("Hello")
        ensure
          Hwaro::CLI::Prompt.interactive = nil
          Hwaro::CLI::Prompt.input = STDIN
        end
      end
    end
  end
end
