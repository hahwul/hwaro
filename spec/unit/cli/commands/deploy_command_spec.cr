require "../../../spec_helper"
require "../../../../src/cli/commands/deploy_command"

describe Hwaro::CLI::Commands::DeployCommand do
  describe "#parse_options" do
    it "treats an empty HWARO_ENV as unset" do
      ENV["HWARO_ENV"] = ""
      begin
        options, _, _ = Hwaro::CLI::Commands::DeployCommand.new.parse_options([] of String)
        options.env.should be_nil
      ensure
        ENV.delete("HWARO_ENV")
      end
    end

    it "returns default options" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      options, list_targets, json_output = cmd.parse_options([] of String)

      options.source_dir.should be_nil
      options.dry_run.should be_nil
      options.confirm.should be_nil
      options.force.should be_nil
      options.max_deletes.should be_nil
      options.targets.should be_empty
      list_targets.should be_false
      json_output.should be_false
    end

    it "parses source directory" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      options, _, _ = cmd.parse_options(["--source", "dist"])
      options.source_dir.should eq("dist")

      options, _, _ = cmd.parse_options(["-s", "public"])
      options.source_dir.should eq("public")
    end

    it "accepts targets via --target as well as positionally" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new

      options, _, _ = cmd.parse_options(["--target", "prod"])
      options.targets.should eq(["prod"])

      options, _, _ = cmd.parse_options(["-t", "prod", "-t", "staging"])
      options.targets.should eq(["prod", "staging"])

      # Flag- and positional-supplied names compose.
      options, _, _ = cmd.parse_options(["--target", "prod", "staging"])
      options.targets.should eq(["prod", "staging"])
    end

    it "parses boolean flags" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      options, _, _ = cmd.parse_options(["--dry-run", "--confirm", "--force", "--check"])

      options.dry_run.should be_true
      options.confirm.should be_true
      options.force.should be_true
      options.check.should be_true
    end

    it "parses max deletes" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      options, _, _ = cmd.parse_options(["--max-deletes", "10"])
      options.max_deletes.should eq(10)

      options, _, _ = cmd.parse_options(["--max-deletes", "-1"])
      options.max_deletes.should eq(-1)
    end

    it "raises HwaroError(HWARO_E_USAGE) when --max-deletes is not an integer" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new

      ["abc", "", "1.5", "10x"].each do |bad|
        err = expect_raises(Hwaro::HwaroError) do
          cmd.parse_options(["--max-deletes", bad])
        end
        err.code.should eq(Hwaro::Errors::HWARO_E_USAGE)
        err.message.to_s.should contain("Invalid --max-deletes")
      end
    end

    it "parses list targets" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      _, list_targets, _ = cmd.parse_options(["--list-targets"])
      list_targets.should be_true
    end

    it "parses json flag" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      _, _, json_output = cmd.parse_options(["--list-targets", "--json"])
      json_output.should be_true
    end

    it "parses positional arguments as targets" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      options, _, _ = cmd.parse_options(["production", "staging"])
      options.targets.should eq(["production", "staging"])
    end

    it "parses mixed flags and arguments" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      options, _, _ = cmd.parse_options(["--dry-run", "production", "-s", "dist"])

      options.dry_run.should be_true
      options.source_dir.should eq("dist")
      options.targets.should eq(["production"])
    end
  end

  describe "#configured_targets_hint" do
    it "returns empty string when config.toml is missing" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      Dir.mktmpdir do |dir|
        missing = File.join(dir, "missing.toml")
        cmd.configured_targets_hint(nil, missing).should eq("")
      end
    end

    it "reports no targets when config has none" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      Dir.mktmpdir do |dir|
        path = File.join(dir, "config.toml")
        File.write(path, "title = \"Empty\"\n")
        hint = cmd.configured_targets_hint(nil, path)
        hint.should contain("Configured targets")
        hint.should contain("(none defined in")
      end
    end

    it "lists configured deployment targets" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      Dir.mktmpdir do |dir|
        path = File.join(dir, "config.toml")
        File.write(path, <<-TOML)
          title = "Demo"

          [[deployment.targets]]
          name = "production"
          url = "s3://my-bucket"

          [[deployment.targets]]
          name = "staging"
          url = "netlify:site-id"
          TOML

        hint = cmd.configured_targets_hint(nil, path)
        hint.should contain("Configured targets (from")
        hint.should contain("production")
        hint.should contain("s3://my-bucket")
        hint.should contain("staging")
        hint.should contain("netlify:site-id")
      end
    end

    it "returns a friendly note when config.toml cannot be parsed" do
      cmd = Hwaro::CLI::Commands::DeployCommand.new
      Dir.mktmpdir do |dir|
        path = File.join(dir, "config.toml")
        File.write(path, "this is = = invalid toml [[\n")
        hint = cmd.configured_targets_hint(nil, path)
        hint.should contain("could not read")
      end
    end
  end
end
