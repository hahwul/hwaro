require "../../../support/config_helper"
require "../../../support/build_helper"

private def with_vars(vars : Hash(String, String?), &)
  before = vars.keys.to_h { |name| {name, ENV[name]?} }
  vars.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try &.each { |name, value| ENV[name] = value }
end

private def target_command(toml : String) : String?
  load_config(%([[deployment.targets]]\nname = "a"\nurl = "x"\n#{toml})).deployment.targets.first.command
end

describe "shell commands of config.toml" do
  it "never turns a variable's value into shell source" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_REF" => "$(touch pwned); touch pwned2 \"`touch pwned3`\""}) do
      config = <<-TOML
        title = "T"
        base_url = "http://localhost"
        [build]
        hooks.pre = ["echo \\"$HWARO_SPEC_REF\\" > ref.txt", 'echo ${HWARO_SPEC_REF} > bare.txt']
        hooks.post = "echo ${HWARO_SPEC_REF:-none} >> ref.txt"
        TOML
      build_site(config, {"index.md" => "+++\ntitle = \"H\"\n+++\n"}, {"page.html" => "x"}) do
        Dir.glob("pwned*").should be_empty
        File.read("ref.txt").lines.should eq([ENV["HWARO_SPEC_REF"], ENV["HWARO_SPEC_REF"]])
        File.read("bare.txt").should eq("#{ENV["HWARO_SPEC_REF"]}\n")
      end
    end
  end

  it "leaves the variables of a command written over several lines, whatever its quotes" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_REF" => "x; touch pwned"}) do
      {"'", "'''", %(""")}.each do |quote|
        target_command("command = #{quote}true\necho $HWARO_SPEC_REF#{quote}").should eq("true\necho $HWARO_SPEC_REF")
      end
    end
  end

  it "writes a default into the command as the author wrote it" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_UNSET" => nil, "HWARO_SPEC_EMPTY" => ""}) do
      target_command(%(command = "sed 's|X|${HWARO_SPEC_UNSET:-https://cdn.example}|'")).should eq("sed 's|X|https://cdn.example|'")
      target_command(%(command = '''printf "${HWARO_SPEC_EMPTY:-say 'hi' ok}" x''')).should eq(%(printf "say 'hi' ok" x))
      target_command(%(command = "echo ${HWARO_DEPLOY_TARGET:-none}")).should eq("echo ${HWARO_DEPLOY_TARGET:-none}")
    end
    with_vars({"HWARO_SPEC_UNSET" => "set"}) do
      target_command(%(command = "echo ${HWARO_SPEC_UNSET:-a"b}")).should eq("echo ${HWARO_SPEC_UNSET}")
    end
  end

  it "loads whatever a command's variable holds, but not where the value has to be written in" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_REF" => "Don't\npanic"}) do
      target_command(%(command = 'echo "$HWARO_SPEC_REF"')).should eq(%(echo "$HWARO_SPEC_REF"))
      expect_config_error(%(title = '$HWARO_SPEC_REF'\n[build]\nhooks.pre = ['echo "$HWARO_SPEC_REF"']\n)).message.to_s.should contain("literal TOML string")
    end
  end

  it "refuses a value whose quote would join the ones beside it and end the string" do
    with_vars({"HWARO_SPEC_REF" => "'\n[build]\noutput_dir = 'elsewhere'\n#"}) do
      expect_config_error("title = '''it''$HWARO_SPEC_REF'''\n").message.to_s.should contain("literal TOML string")
    end
  end

  it "keeps the text of hooks and deploy commands, and fills in everything else" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_REF" => "value", "HWARO_SPEC_N" => "7"}) do
      config = load_config(<<-TOML)
        title = "$HWARO_SPEC_REF"
        [pagination]
        per_page = ${HWARO_SPEC_N}
        [build.hooks]
        pre = ["a ${HWARO_SPEC_REF:-\\"x y\\"}"]
        [[deployment.targets]]
        name = "one"
        url = "s3://$HWARO_SPEC_REF"
        command = "sync {source} $HWARO_SPEC_REF"
        [[deployment.targets]]
        name = "two"
        url = "x"
        TOML
      config.title.should eq("value")
      config.pagination.per_page.should eq(7)
      config.build.hooks.pre.should eq(["a ${HWARO_SPEC_REF}"])
      config.deployment.targets.map(&.url).should eq(["s3://value", "x"])
      config.deployment.targets.map(&.command).should eq(["sync {source} $HWARO_SPEC_REF", nil])
    end
  end

  it "keeps them in an environment overlay too" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_REF" => "value"}) do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "config.toml"), %(title = "T"\n[build]\nhooks.pre = ["base"]\n))
        File.write(File.join(dir, "config.ci.toml"), %([build]\nhooks.pre = ["ci $HWARO_SPEC_REF"]\n))
        Hwaro::Models::Config.load(File.join(dir, "config.toml"), env: "ci").build.hooks.pre.should eq(["ci $HWARO_SPEC_REF"])
      end
    end
  end

  it "warns about unset variables, but not about the command's own" do
    with_vars({"HWARO_SPEC_UNSET" => nil, "f" => nil}) do
      with_captured_log { target_command(%(command = "cp $HWARO_SPEC_UNSET x")) }.should contain("'HWARO_SPEC_UNSET' is not set")
      with_captured_log { target_command(%(title = "$HWARO_SPEC_UNSET"\ncommand = "true")) }.should contain("'HWARO_SPEC_UNSET' is not set")
      with_captured_log do
        target_command(%(command = "for f in *; do echo $f; done"))
        target_command(%(command = "f=1; echo $f"))
        target_command(%(command = "echo $HWARO_DEPLOY_TARGET"))
      end.should_not contain("is not set")
    end
  end

  it "warns when a set variable stands in single quotes" do
    posix_only!("sh")
    with_vars({"HWARO_SPEC_REF" => "value"}) do
      with_captured_log { target_command(%(command = "curl -H 'X: $HWARO_SPEC_REF'")) }.should contain("single quotes")
      with_captured_log { target_command(%(command = "curl -H \\"it's $HWARO_SPEC_REF\\"")) }.should_not contain("single quotes")
      with_captured_log { target_command(%(command = "awk '{print $1, $NF}'")) }.should_not contain("single quotes")
      with_captured_log { target_command(%(command = "true # don't\\necho $HWARO_SPEC_REF")) }.should_not contain("single quotes")
    end
  end

  it "refuses a command it cannot tell apart from its variables" do
    with_vars({"HWARO_SPEC_REF" => "hooks"}) do
      expect_config_error(%([build."$HWARO_SPEC_REF"]\npre = ["x"]\n)).message.to_s.should contain("Cannot tell the environment variables")
    end
  end

  it "writes only harmless values into a cmd.exe command" do
    with_vars({"HWARO_SPEC_OK" => "C:\\a b(x86)", "HWARO_SPEC_BAD" => "x & calc", "HWARO_SPEC_UNSET" => nil}) do
      fill = ->(command : String) { Hwaro::Utils::EnvSubstitutor.fill_cmd_command(command, "hook") }
      fill.call("cd ${HWARO_SPEC_UNSET:-%USERPROFILE%\\www}").should eq("cd %USERPROFILE%\\www")
      fill.call("copy $HWARO_SPEC_OK ${HWARO_SPEC_UNSET:-y} $HWARO_SPEC_UNSET").should eq("copy C:\\a b(x86) y $HWARO_SPEC_UNSET")
      with_captured_log { fill.call("echo ${HWARO_SPEC_BAD}").should eq("echo ${HWARO_SPEC_BAD}") }.should contain("HWARO_SPEC_BAD")
    end
  end
end
