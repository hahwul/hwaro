require "../../spec_helper"

describe Hwaro::Utils::EnvSubstitutor do
  describe ".substitute" do
    it "substitutes ${VAR} with environment variable value" do
      ENV["HWARO_TEST_URL"] = "https://example.com"
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("base_url = \"${HWARO_TEST_URL}\"")
      result.should eq("base_url = \"https://example.com\"")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_TEST_URL")
    end

    it "substitutes bare $VAR with environment variable value" do
      ENV["HWARO_TEST_TITLE"] = "My Site"
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("title = \"$HWARO_TEST_TITLE\"")
      result.should eq("title = \"My Site\"")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_TEST_TITLE")
    end

    it "uses default value when env var is not set" do
      ENV.delete("HWARO_UNSET_VAR")
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("url = \"${HWARO_UNSET_VAR:-https://default.com}\"")
      result.should eq("url = \"https://default.com\"")
      missing.should be_empty
    end

    it "uses default value when env var is empty" do
      ENV["HWARO_EMPTY_VAR"] = ""
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("url = \"${HWARO_EMPTY_VAR:-fallback}\"")
      result.should eq("url = \"fallback\"")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_EMPTY_VAR")
    end

    it "supports empty default value" do
      ENV.delete("HWARO_UNSET_VAR2")
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("key = \"${HWARO_UNSET_VAR2:-}\"")
      result.should eq("key = \"\"")
      missing.should be_empty
    end

    it "reports missing variables without defaults" do
      ENV.delete("HWARO_MISSING_VAR")
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("key = \"${HWARO_MISSING_VAR}\"")
      result.should eq("key = \"${HWARO_MISSING_VAR}\"")
      missing.should eq(["HWARO_MISSING_VAR"])
    end

    it "reports missing bare $VAR" do
      ENV.delete("HWARO_MISSING_BARE")
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("key = \"$HWARO_MISSING_BARE\"")
      result.should eq("key = \"$HWARO_MISSING_BARE\"")
      missing.should eq(["HWARO_MISSING_BARE"])
    end

    it "handles multiple substitutions in one string" do
      ENV["HWARO_A"] = "hello"
      ENV["HWARO_B"] = "world"
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("${HWARO_A} ${HWARO_B}")
      result.should eq("hello world")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_A")
      ENV.delete("HWARO_B")
    end

    it "does not substitute when no env var patterns present" do
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("plain text without vars")
      result.should eq("plain text without vars")
      missing.should be_empty
    end

    it "prefers env var value over default when var is set" do
      ENV["HWARO_WITH_DEFAULT"] = "actual"
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("${HWARO_WITH_DEFAULT:-fallback}")
      result.should eq("actual")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_WITH_DEFAULT")
    end

    it "deduplicates missing variable names" do
      ENV.delete("HWARO_DUP")
      _, missing = Hwaro::Utils::EnvSubstitutor.substitute("${HWARO_DUP} and ${HWARO_DUP}")
      missing.size.should eq(1)
      missing.should eq(["HWARO_DUP"])
    end

    it "does not double-substitute values containing dollar signs" do
      ENV["HWARO_PRICE"] = "costs $USD100"
      ENV.delete("USD100")
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("item ${HWARO_PRICE}")
      result.should eq("item costs $USD100")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_PRICE")
    end

    it "substitutes ${VAR} with empty string when var is set to empty" do
      ENV["HWARO_EMPTY_SET"] = ""
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("val = \"${HWARO_EMPTY_SET}\"")
      result.should eq("val = \"\"")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_EMPTY_SET")
    end

    it "substitutes bare $VAR with empty string when var is set to empty" do
      ENV["HWARO_EMPTY_BARE"] = ""
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("val = \"$HWARO_EMPTY_BARE\"")
      result.should eq("val = \"\"")
      missing.should be_empty
    ensure
      ENV.delete("HWARO_EMPTY_BARE")
    end

    it "allows balanced braces in default value" do
      result, missing = Hwaro::Utils::EnvSubstitutor.substitute("${HWARO_UNSET_JSON:-{\"key\": 1}}")
      result.should eq("{\"key\": 1}")
      missing.should be_empty
    end
  end

  describe ".substitute_with_warnings" do
    it "returns the substituted string" do
      ENV["HWARO_WARN_OK"] = "value"
      Hwaro::Utils::EnvSubstitutor.substitute_with_warnings("k = ${HWARO_WARN_OK}").should eq("k = value")
    ensure
      ENV.delete("HWARO_WARN_OK")
    end

    it "leaves unresolved vars as-is and logs a warning per missing var" do
      ENV.delete("HWARO_WARN_MISSING")
      prev_io = Hwaro::Logger.io
      buffer = IO::Memory.new
      Hwaro::Logger.io = buffer
      begin
        result = Hwaro::Utils::EnvSubstitutor.substitute_with_warnings(
          "a=${HWARO_WARN_MISSING} b=${HWARO_WARN_MISSING}",
          source: "test-source",
        )
        result.should eq("a=${HWARO_WARN_MISSING} b=${HWARO_WARN_MISSING}")
        log_text = buffer.to_s
        log_text.should contain("HWARO_WARN_MISSING")
        log_text.should contain("test-source")
        # deduplicated to one warning
        log_text.scan("HWARO_WARN_MISSING").size.should eq(1)
      ensure
        Hwaro::Logger.io = prev_io
      end
    end

    it "emits no warnings when every variable resolves" do
      ENV["HWARO_WARN_SET"] = "x"
      prev_io = Hwaro::Logger.io
      buffer = IO::Memory.new
      Hwaro::Logger.io = buffer
      begin
        Hwaro::Utils::EnvSubstitutor.substitute_with_warnings("${HWARO_WARN_SET}").should eq("x")
        buffer.to_s.should be_empty
      ensure
        Hwaro::Logger.io = prev_io
        ENV.delete("HWARO_WARN_SET")
      end
    end
  end

  # Config substitution runs on the raw TOML text, so a value used to be
  # spliced in as TOML syntax: a `"` broke the load, a `\` was re-read as an
  # escape (`C:\new` became a newline), and `$VAR` in a comment warned.
  describe ".substitute_toml" do
    it "escapes a value placed inside a basic string" do
      ENV["HWARO_SPEC_TOML_V"] = %(He said "hi" at C:\new\temp)
      toml_out, missing = Hwaro::Utils::EnvSubstitutor.substitute_toml(%(title = "${HWARO_SPEC_TOML_V}"\n))
      missing.should be_empty
      TOML.parse(toml_out)["title"].as_s.should eq(%(He said "hi" at C:\new\temp))
    ensure
      ENV.delete("HWARO_SPEC_TOML_V")
    end

    it "escapes inside a multi-line basic string, but not an authored default" do
      ENV["HWARO_SPEC_TOML_V"] = %(a\\b "q")
      toml = %(d = """x ${HWARO_SPEC_TOML_V} y"""\ne = "${HWARO_SPEC_TOML_UNSET_X:-C:\\\\tmp}"\n)
      toml_out, _ = Hwaro::Utils::EnvSubstitutor.substitute_toml(toml)
      doc = TOML.parse(toml_out)
      doc["d"].as_s.should eq(%(x a\\b "q" y))
      # The default is TOML source the author already escaped.
      doc["e"].as_s.should eq("C:\\tmp")
    ensure
      ENV.delete("HWARO_SPEC_TOML_V")
    end

    it "inserts a bare value raw so numbers and booleans still work" do
      ENV["HWARO_SPEC_TOML_N"] = "7"
      toml_out, _ = Hwaro::Utils::EnvSubstitutor.substitute_toml("paginate = ${HWARO_SPEC_TOML_N}\n")
      TOML.parse(toml_out)["paginate"].as_i.should eq(7)
    ensure
      ENV.delete("HWARO_SPEC_TOML_N")
    end

    it "leaves comments alone" do
      toml_out, missing = Hwaro::Utils::EnvSubstitutor.substitute_toml("# deploy with $HWARO_SPEC_TOML_UNSET_Y\ntitle = \"x\" # $HWARO_SPEC_TOML_UNSET_Z\n")
      missing.should be_empty
      toml_out.should contain("$HWARO_SPEC_TOML_UNSET_Y")
    end

    it "refuses a literal value that would end the string" do
      ENV["HWARO_SPEC_TOML_V"] = "a' # injected"
      expect_raises(Hwaro::HwaroError, "literal TOML") do
        Hwaro::Utils::EnvSubstitutor.substitute_toml(%(title = '${HWARO_SPEC_TOML_V}'\n))
      end
    ensure
      ENV.delete("HWARO_SPEC_TOML_V")
    end

    it "keeps a literal value that does not end the string" do
      ENV["HWARO_SPEC_TOML_V"] = "plain"
      toml_out, _ = Hwaro::Utils::EnvSubstitutor.substitute_toml(%(title = '${HWARO_SPEC_TOML_V}'\n))
      TOML.parse(toml_out)["title"].as_s.should eq("plain")
      ENV["HWARO_SPEC_TOML_V"] = "it's fine"
      toml_out, _ = Hwaro::Utils::EnvSubstitutor.substitute_toml(%(title = '''${HWARO_SPEC_TOML_V}'''\n))
      TOML.parse(toml_out)["title"].as_s.should eq("it's fine")
    ensure
      ENV.delete("HWARO_SPEC_TOML_V")
    end

    it "does not treat a # inside a string as a comment" do
      ENV["HWARO_SPEC_TOML_V"] = "v"
      toml_out, _ = Hwaro::Utils::EnvSubstitutor.substitute_toml(%(a = "#${HWARO_SPEC_TOML_V}"\nb = '#${HWARO_SPEC_TOML_V}'\n))
      doc = TOML.parse(toml_out)
      doc["a"].as_s.should eq("#v")
      doc["b"].as_s.should eq("#v")
    ensure
      ENV.delete("HWARO_SPEC_TOML_V")
    end
  end
end
