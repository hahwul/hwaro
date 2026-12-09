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
        target.command = "echo ok > #{marker} && true"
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
end
