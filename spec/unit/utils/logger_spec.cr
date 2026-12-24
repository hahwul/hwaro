require "../../spec_helper"
require "../../../src/utils/logger"

# Helper to capture logger output
def capture_logger_output(&) : String
  io = IO::Memory.new
  Hwaro::Logger.io = io
  yield
  output = io.to_s
  # Restore suppressed IO for other tests
  Hwaro::Logger.io = IO::Memory.new
  output
end

# IO::Memory that pretends to be a TTY — used by progress-bar tests so
# they exercise the animated path. Plain IO::Memory reports tty? = false,
# which matches the new `Logger.progress` non-TTY fallback (no per-step
# output), so without this helper the bar-shape assertions would fail
# even though the code is correct.
class TtyMemory < IO::Memory
  def tty?
    true
  end
end

describe Hwaro::Logger do
  describe ".level" do
    it "defaults to Info level" do
      Hwaro::Logger.level.should eq(Hwaro::Logger::Level::Info)
    end

    it "can be set to Debug" do
      original = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Debug
      Hwaro::Logger.level.should eq(Hwaro::Logger::Level::Debug)
      Hwaro::Logger.level = original
    end

    it "can be set to Warn" do
      original = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Warn
      Hwaro::Logger.level.should eq(Hwaro::Logger::Level::Warn)
      Hwaro::Logger.level = original
    end

    it "can be set to Error" do
      original = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Error
      Hwaro::Logger.level.should eq(Hwaro::Logger::Level::Error)
      Hwaro::Logger.level = original
    end
  end

  describe ".io=" do
    it "allows setting custom IO" do
      io = IO::Memory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.error("test message")
      io.to_s.should contain("test message")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end
  end

  describe ".info" do
    it "outputs message when level is Info" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Info
      output = capture_logger_output { Hwaro::Logger.info("info message") }
      output.should contain("info message")
      Hwaro::Logger.level = original_level
    end

    it "outputs message when level is Debug" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Debug
      output = capture_logger_output { Hwaro::Logger.info("info at debug") }
      output.should contain("info at debug")
      Hwaro::Logger.level = original_level
    end

    it "suppresses message when level is Warn" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Warn
      output = capture_logger_output { Hwaro::Logger.info("should not appear") }
      output.should_not contain("should not appear")
      Hwaro::Logger.level = original_level
    end

    it "suppresses message when level is Error" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Error
      output = capture_logger_output { Hwaro::Logger.info("hidden info") }
      output.should_not contain("hidden info")
      Hwaro::Logger.level = original_level
    end
  end

  describe ".debug" do
    it "outputs message when level is Debug" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Debug
      output = capture_logger_output { Hwaro::Logger.debug("debug message") }
      output.should contain("[DEBUG]")
      output.should contain("debug message")
      Hwaro::Logger.level = original_level
    end

    it "suppresses message when level is Info" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Info
      output = capture_logger_output { Hwaro::Logger.debug("hidden debug") }
      output.should_not contain("hidden debug")
      Hwaro::Logger.level = original_level
    end

    it "suppresses message when level is Warn" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Warn
      output = capture_logger_output { Hwaro::Logger.debug("hidden debug") }
      output.should_not contain("hidden debug")
      Hwaro::Logger.level = original_level
    end

    it "suppresses message when level is Error" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Error
      output = capture_logger_output { Hwaro::Logger.debug("hidden debug") }
      output.should_not contain("hidden debug")
      Hwaro::Logger.level = original_level
    end
  end

  describe ".warn" do
    it "outputs message when level is Info" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Info
      output = capture_logger_output { Hwaro::Logger.warn("warning message") }
      output.should contain("warning message")
      Hwaro::Logger.level = original_level
    end

    it "outputs message when level is Debug" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Debug
      output = capture_logger_output { Hwaro::Logger.warn("warning at debug") }
      output.should contain("warning at debug")
      Hwaro::Logger.level = original_level
    end

    it "outputs message when level is Warn" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Warn
      output = capture_logger_output { Hwaro::Logger.warn("warn at warn level") }
      output.should contain("warn at warn level")
      Hwaro::Logger.level = original_level
    end

    it "suppresses message when level is Error" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Error
      output = capture_logger_output { Hwaro::Logger.warn("hidden warning") }
      output.should_not contain("hidden warning")
      Hwaro::Logger.level = original_level
    end
  end

  describe ".error" do
    it "always outputs message regardless of level" do
      [
        Hwaro::Logger::Level::Debug,
        Hwaro::Logger::Level::Info,
        Hwaro::Logger::Level::Warn,
        Hwaro::Logger::Level::Error,
      ].each do |level|
        original_level = Hwaro::Logger.level
        Hwaro::Logger.level = level
        output = capture_logger_output { Hwaro::Logger.error("error message") }
        output.should contain("error message")
        Hwaro::Logger.level = original_level
      end
    end
  end

  describe ".success" do
    it "outputs message" do
      output = capture_logger_output { Hwaro::Logger.success("build complete") }
      output.should contain("build complete")
    end

    it "outputs regardless of log level" do
      original_level = Hwaro::Logger.level
      Hwaro::Logger.level = Hwaro::Logger::Level::Error
      output = capture_logger_output { Hwaro::Logger.success("success msg") }
      output.should contain("success msg")
      Hwaro::Logger.level = original_level
    end
  end

  describe ".action" do
    it "outputs label and message" do
      output = capture_logger_output { Hwaro::Logger.action("Creating", "new file") }
      output.should contain("Creating")
      output.should contain("new file")
    end

    it "outputs symbol labels" do
      output = capture_logger_output { Hwaro::Logger.action(:Writing, "output.html") }
      output.should contain("Writing")
      output.should contain("output.html")
    end

    it "right-justifies the label to 12 characters" do
      output = capture_logger_output { Hwaro::Logger.action("OK", "test") }
      # "OK" right-justified to 12 chars = 10 spaces + "OK"
      output.should contain("OK")
      output.should contain("test")
    end
  end

  describe ".progress" do
    it "outputs progress bar" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(5, 10, "Building: ")
      output = io.to_s
      output.should contain("Building:")
      output.should contain("50.0%")
      output.should contain("5/10")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    it "shows 100% on completion" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(10, 10, "Done: ")
      output = io.to_s
      output.should contain("100.0%")
      output.should contain("10/10")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    it "outputs nothing when total is 0" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(0, 0)
      output = io.to_s
      output.should eq("")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    it "outputs nothing when total is negative" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(0, -1)
      output = io.to_s
      output.should eq("")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    # Regression: the terminal guard (GuardedIO, what Logger.io is on a real
    # terminal) escapes a lone CR, so the bar's own `\r` redraw printed as
    # the text `\x0d` and every step piled onto one line.
    it "redraws with a real carriage return through the terminal guard" do
      tty = TtyMemory.new
      Hwaro::Logger.io = Hwaro::Logger::GuardedIO.new(tty)
      Hwaro::Logger.progress(1, 2, "Copying ")
      Hwaro::Logger.progress(2, 2, "Copying ")
      output = tty.to_s
      output.should start_with("\rCopying [")
      output.should contain("\rCopying [#{"█" * 30}] 100.0% (2/2)\n")
      output.should_not contain("\\x0d")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    it "shows partial progress" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(1, 4)
      output = io.to_s
      output.should contain("25.0%")
      output.should contain("1/4")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    it "contains block characters for progress bar" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(5, 10)
      output = io.to_s
      output.should contain("█")
      output.should contain("░")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    it "works without prefix" do
      io = TtyMemory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(3, 10)
      output = io.to_s
      output.should contain("30.0%")
      output.should contain("3/10")
      # Restore
      Hwaro::Logger.io = IO::Memory.new
    end

    # When output isn't a TTY (pipes, CI logs, agent capture, files),
    # the animated `\r`-overwriting bar would concatenate into one
    # 60-line smear because `\r` doesn't return to column 0 there.
    # Suppress per-step output and emit only the final completion line.
    it "suppresses per-step output in non-TTY mode" do
      io = IO::Memory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(5, 10, "Building: ")
      output = io.to_s
      output.should be_empty
      Hwaro::Logger.io = IO::Memory.new
    end

    it "emits a final summary line on completion in non-TTY mode" do
      io = IO::Memory.new
      Hwaro::Logger.io = io
      Hwaro::Logger.progress(10, 10, "Copying ")
      output = io.to_s
      output.should contain("Copying done (10/10)")
      output.should_not contain("\r")
      output.should_not contain("█")
      Hwaro::Logger.io = IO::Memory.new
    end
  end

  describe ".color_enabled?" do
    it "returns false when NO_COLOR env var is set to a non-empty value" do
      original_override = Hwaro::Logger.color_enabled? # snapshot pre-change
      Hwaro::Logger.color_enabled = nil                # restore auto-detect
      original = ENV["NO_COLOR"]?
      ENV["NO_COLOR"] = "1"
      Hwaro::Logger.color_enabled?.should be_false
      if orig = original
        ENV["NO_COLOR"] = orig
      else
        ENV.delete("NO_COLOR")
      end
      # Restore previous explicit state (tests tail each other).
      Hwaro::Logger.color_enabled = original_override
    end

    it "returns false when NO_COLOR is set but empty (auto-detect fallback)" do
      # Per spec https://no-color.org, NO_COLOR only disables color when
      # non-empty. With an empty value we fall through to the TTY check.
      original_override = Hwaro::Logger.color_enabled?
      Hwaro::Logger.color_enabled = nil
      original = ENV["NO_COLOR"]?
      ENV["NO_COLOR"] = ""
      # In test runs STDOUT is usually not a TTY, so this is still false.
      Hwaro::Logger.color_enabled?.should eq(STDOUT.tty?)
      if orig = original
        ENV["NO_COLOR"] = orig
      else
        ENV.delete("NO_COLOR")
      end
      Hwaro::Logger.color_enabled = original_override
    end

    it "honors explicit override via color_enabled=" do
      original = ENV["NO_COLOR"]?
      ENV["NO_COLOR"] = "1"
      Hwaro::Logger.color_enabled = true
      Hwaro::Logger.color_enabled?.should be_true
      Hwaro::Logger.color_enabled = false
      Hwaro::Logger.color_enabled?.should be_false
      # Restore auto-detect
      Hwaro::Logger.color_enabled = nil
      if orig = original
        ENV["NO_COLOR"] = orig
      else
        ENV.delete("NO_COLOR")
      end
    end

    it "suppresses ANSI escape sequences in emitted output when disabled" do
      Hwaro::Logger.color_enabled = false
      output = capture_logger_output { Hwaro::Logger.success("done") }
      output.should contain("done")
      output.should_not contain("\e[")
      output = capture_logger_output { Hwaro::Logger.error("boom") }
      output.should contain("boom")
      output.should_not contain("\e[")
      output = capture_logger_output { Hwaro::Logger.warn("careful") }
      output.should contain("careful")
      output.should_not contain("\e[")
      output = capture_logger_output { Hwaro::Logger.action("Creating", "file") }
      output.should contain("Creating")
      output.should contain("file")
      output.should_not contain("\e[")
      Hwaro::Logger.color_enabled = nil
    end

    it "emits ANSI escape sequences when enabled (and the colorize lib is active)" do
      # The `colorize` shard strips ANSI when writing to non-TTY targets, so
      # we explicitly re-enable it for this assertion and restore afterwards.
      original = Colorize.enabled?
      Colorize.enabled = true
      Hwaro::Logger.color_enabled = true
      output = capture_logger_output { Hwaro::Logger.success("done") }
      output.should contain("\e[")
      Hwaro::Logger.color_enabled = nil
      Colorize.enabled = original
    end
  end

  describe ".quiet=" do
    it "suppresses info output" do
      Hwaro::Logger.quiet = true
      output = capture_logger_output { Hwaro::Logger.info("should be silent") }
      output.should_not contain("should be silent")
      Hwaro::Logger.quiet = false
    end

    it "suppresses success output" do
      Hwaro::Logger.quiet = true
      output = capture_logger_output { Hwaro::Logger.success("hidden success") }
      output.should_not contain("hidden success")
      Hwaro::Logger.quiet = false
    end

    it "suppresses action output" do
      Hwaro::Logger.quiet = true
      output = capture_logger_output { Hwaro::Logger.action("Creating", "file.md") }
      output.should_not contain("Creating")
      output.should_not contain("file.md")
      Hwaro::Logger.quiet = false
    end

    it "suppresses progress output" do
      Hwaro::Logger.quiet = true
      output = capture_logger_output { Hwaro::Logger.progress(5, 10, "Building: ") }
      output.should_not contain("Building:")
      output.should_not contain("50.0%")
      Hwaro::Logger.quiet = false
    end

    it "still emits warn output" do
      Hwaro::Logger.quiet = true
      output = capture_logger_output { Hwaro::Logger.warn("important warning") }
      output.should contain("important warning")
      Hwaro::Logger.quiet = false
    end

    it "still emits error output" do
      Hwaro::Logger.quiet = true
      output = capture_logger_output { Hwaro::Logger.error("fatal thing") }
      output.should contain("fatal thing")
      Hwaro::Logger.quiet = false
    end
  end

  describe "Level enum" do
    it "has Debug as lowest level" do
      (Hwaro::Logger::Level::Debug < Hwaro::Logger::Level::Info).should be_true
    end

    it "has Info below Warn" do
      (Hwaro::Logger::Level::Info < Hwaro::Logger::Level::Warn).should be_true
    end

    it "has Warn below Error" do
      (Hwaro::Logger::Level::Warn < Hwaro::Logger::Level::Error).should be_true
    end

    it "has four levels total" do
      Hwaro::Logger::Level.values.size.should eq(4)
    end
  end

  describe ".dur" do
    it "formats sub-second values as whole ms" do
      Hwaro::Logger.dur(0.0).should eq("0ms")
      Hwaro::Logger.dur(999.4).should eq("999ms")
    end

    it "formats values >= 1s as seconds with two decimals" do
      Hwaro::Logger.dur(1000.0).should eq("1.00s")
      Hwaro::Logger.dur(1180.5).should eq("1.18s")
    end
  end

  describe ".paint / .glyph fallbacks" do
    it "returns raw text and ASCII glyphs when color is disabled" do
      Hwaro::Logger.color_enabled = false
      Hwaro::Logger.paint("x", Hwaro::Logger::Role::Accent).should eq("x")
      Hwaro::Logger.glyph(:result).should eq("*")
      Hwaro::Logger.glyph(:ok).should eq("[ok]")
      Hwaro::Logger.glyph(:watch).should eq("~")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "uses unicode glyphs when color is enabled" do
      Hwaro::Logger.color_enabled = true
      Hwaro::Logger.glyph(:result).should contain("✦")
      Hwaro::Logger.glyph(:prompt).should contain("◇")
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe Hwaro::Logger::Receipt do
    it "renders an escape-free plain summary, flattening · to , and skipping empty rows" do
      r = Hwaro::Logger::Receipt.new("build")
      r.row("read", "44 content files")
      r.row("parse", "42 pages", emphasis: "2 skipped")
      r.row("render", "42 pages · 0 cached")
      r.row("write", "") # empty → skipped
      r.outcome("built", "42 content pages", :result, 1180.5)

      out = r.render_plain
      out.should contain("hwaro: build")
      out.should contain("read: 44 content files")
      out.should contain("parse: 42 pages, 2 skipped")
      out.should contain("render: 42 pages, 0 cached")
      out.should_not contain("write:")
      out.should contain("built: 42 content pages in 1.18s")
      out.should_not contain("\e[")
    end

    it "renders wordmark heading, blank-line rhythm, and a spark outcome on tty" do
      Hwaro::Logger.color_enabled = true
      r = Hwaro::Logger::Receipt.new("build")
      r.row("read", "x")
      r.row("generate", "y")
      r.outcome("built", "z")
      tty = r.render_tty
      lines = tty.lines
      lines.first.should contain("hwaro")
      lines.first.should contain("build")
      lines[1].should eq("")
      lines[-2].should eq("")
      lines.last.should contain("✦")
      lines.last.should contain("built")
      tty.should_not contain("─")
      tty.should_not contain("●")
      tty.should_not contain("▴")
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe ".outcome" do
    it "prints a plain `verb: value` line when color is off" do
      Hwaro::Logger.color_enabled = false
      out = capture_logger_output { Hwaro::Logger.outcome("created", "content/x.md") }
      out.should eq("created: content/x.md\n")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "is suppressed in quiet mode" do
      Hwaro::Logger.quiet = true
      out = capture_logger_output { Hwaro::Logger.outcome("created", "x") }
      out.should eq("")
    ensure
      Hwaro::Logger.quiet = false
    end

    it "prints a column-0 spark line with a middot duration on tty" do
      Hwaro::Logger.color_enabled = true
      out = capture_logger_output { Hwaro::Logger.outcome("built", "42 pages", ms: 1180.5) }
      out.should contain("✦")
      out.should contain("built")
      out.should contain("42 pages")
      out.should contain("1.18s")
      out.should_not start_with(" ") # the spark sits at column 0
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe ".heading" do
    it "prints `hwaro: kind title` when color is off" do
      Hwaro::Logger.color_enabled = false
      out = capture_logger_output { Hwaro::Logger.heading("build", "my-site") }
      out.should eq("hwaro: build my-site\n")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "prints the wordmark heading followed by a blank line on tty" do
      Hwaro::Logger.color_enabled = true
      out = capture_logger_output { Hwaro::Logger.heading("build") }
      lines = out.lines
      lines.size.should eq(2)
      lines.first.should contain("hwaro")
      lines.first.should contain("build")
      lines[1].should eq("")
      out.should_not contain("●")
      out.should_not contain("─")
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe ".item" do
    it "prints an indented ascii-glyph line when color is off" do
      Hwaro::Logger.color_enabled = false
      out = capture_logger_output { Hwaro::Logger.item("posts/a.md is fine", glyph: :ok) }
      out.should eq("  [ok] posts/a.md is fine\n")
      out.should_not contain("\e[")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "defaults to the neutral bullet and honors indent" do
      Hwaro::Logger.color_enabled = false
      out = capture_logger_output { Hwaro::Logger.item("detail", indent: 6) }
      out.should eq("      - detail\n")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "uses the unicode glyph when color is on" do
      Hwaro::Logger.color_enabled = true
      out = capture_logger_output { Hwaro::Logger.item("bad link", glyph: :err) }
      out.should contain("✗")
      out.should contain("bad link")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "is suppressed in quiet mode" do
      Hwaro::Logger.quiet = true
      out = capture_logger_output { Hwaro::Logger.item("x") }
      out.should eq("")
    ensure
      Hwaro::Logger.quiet = false
    end
  end

  describe ".section" do
    it "prints `label: annotation` when color is off" do
      Hwaro::Logger.color_enabled = false
      out = capture_logger_output { Hwaro::Logger.section("tags", "top 15") }
      out.should eq("tags: top 15\n")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "prints `label:` without an annotation when color is off" do
      Hwaro::Logger.color_enabled = false
      out = capture_logger_output { Hwaro::Logger.section("unused files") }
      out.should eq("unused files:\n")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "joins label and annotation with a middot on the 2-space grid in tty mode" do
      Hwaro::Logger.color_enabled = true
      out = capture_logger_output { Hwaro::Logger.section("tags", "top 15") }
      out.should start_with("  ")
      out.should_not start_with("    ")
      out.should contain("·")
      out.should contain("top 15")
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe ".bar" do
    it "renders a plain # run when color is off" do
      Hwaro::Logger.color_enabled = false
      Hwaro::Logger.bar(5, 10, width: 20).should eq("#" * 10)
      Hwaro::Logger.bar(10, 10, width: 20).should eq("#" * 20)
      Hwaro::Logger.bar(0, 10, width: 20).should eq("")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "renders an accent fill on a dim track when color is on" do
      Hwaro::Logger.color_enabled = true
      bar = Hwaro::Logger.bar(5, 10, width: 20)
      bar.should contain("█")
      bar.should contain("░")
    ensure
      Hwaro::Logger.color_enabled = nil
    end

    it "renders an empty bar when max is zero" do
      Hwaro::Logger.color_enabled = false
      Hwaro::Logger.bar(3, 0).should eq("")
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe Hwaro::Logger::Table do
    it "columnizes rows against the widest cell with a two-space gutter" do
      t = Hwaro::Logger::Table.new(["Status", "Title", "Path"])
      t.row(["[pub]", "Hello World", "content/posts/hello.md"])
      t.row(["[draft]", "WIP", "content/wip.md"])

      out = t.render_plain
      lines = out.split("\n")
      lines[0].should eq("  Status   Title        Path")
      lines[1].should eq("  [pub]    Hello World  content/posts/hello.md")
      lines[2].should eq("  [draft]  WIP          content/wip.md")
      out.should_not contain("\e[")
    end

    it "keeps geometry identical in tty mode and paints roles" do
      original_colorize = Colorize.enabled?
      Colorize.enabled = true
      Hwaro::Logger.color_enabled = true
      t = Hwaro::Logger::Table.new(["Status", "Path"])
      t.row(["[draft]", "a.md"], [Hwaro::Logger::Role::Warn, Hwaro::Logger::Role::Dim])
      tty = t.render_tty
      tty.should contain("\e[")
      # Stripping escapes must yield the plain geometry.
      stripped = tty.gsub(/\e\[[0-9;]*m/, "")
      stripped.should eq(t.render_plain)
    ensure
      Hwaro::Logger.color_enabled = nil
      Colorize.enabled = original_colorize.nil? ? true : original_colorize
    end

    it "does not emit anything in quiet mode" do
      Hwaro::Logger.quiet = true
      io = IO::Memory.new
      t = Hwaro::Logger::Table.new(["A"])
      t.row(["1"])
      t.emit(io)
      io.to_s.should eq("")
    ensure
      Hwaro::Logger.quiet = false
    end
  end

  describe "glyph registry additions" do
    it "provides bullet and arrow with ascii fallbacks" do
      Hwaro::Logger.color_enabled = false
      Hwaro::Logger.glyph(:bullet).should eq("-")
      Hwaro::Logger.glyph(:arrow).should eq("->")
      Hwaro::Logger.color_enabled = true
      Hwaro::Logger.glyph(:bullet).should contain("·")
      Hwaro::Logger.glyph(:arrow).should contain("→")
    ensure
      Hwaro::Logger.color_enabled = nil
    end
  end

  describe Hwaro::Logger::GuardedIO do
    it "swallows writes to a closed stream instead of failing the caller" do
      reader, writer = IO.pipe
      reader.close
      guarded = Hwaro::Logger::GuardedIO.new(writer)
      previous = Hwaro::Logger.io
      Hwaro::Logger.io = guarded
      begin
        # Larger than any pipe buffer, so the write reaches the closed reader.
        Hwaro::Logger.info("x" * 200_000)
        Hwaro::Logger.warn("still alive")
        guarded.flush
      ensure
        Hwaro::Logger.io = previous
        writer.close rescue nil
      end
    end

    it "passes writes through while the stream is healthy" do
      io = IO::Memory.new
      guarded = Hwaro::Logger::GuardedIO.new(io)
      guarded.puts "hello"
      io.to_s.should eq("hello\n")
    end

    it "keeps lines whole when threads write at once" do
      io = IO::Memory.new
      guarded = Hwaro::Logger::GuardedIO.new(io)
      context = Fiber::ExecutionContext::Parallel.new("guarded-io-spec", 8)
      done = Channel(Nil).new
      8.times do |t|
        context.spawn do
          2000.times { |i| guarded.puts "[WARN] worker #{t} line #{i} could not be resolved" }
          done.send(nil)
        end
      end
      context.wake_idle_schedulers(8)
      8.times { done.receive }
      lines = io.to_s.lines
      lines.size.should eq(16_000)
      lines.all?(/\A\[WARN\] worker \d line \d+ could not be resolved\z/).should be_true
    end
  end
end

describe "Hwaro::Logger.muted" do
  it "drops this fiber's output inside the block only" do
    previous = Hwaro::Logger.io
    io = IO::Memory.new
    Hwaro::Logger.io = Hwaro::Logger::GuardedIO.new(io)
    begin
      Hwaro::Logger.muted { Hwaro::Logger.warn "inside" }.should be_nil
      Hwaro::Logger.warn "outside"
    ensure
      Hwaro::Logger.io = previous
    end
    io.to_s.should contain("outside")
    io.to_s.should_not contain("inside")
  end
end

# A content file named `x<ESC>[2J.md` (or a front matter value) reaches the
# terminal through log lines; control bytes must be made visible, while the
# logger's own colours still pass.
describe "Hwaro::Logger::GuardedIO terminal neutralising" do
  it "escapes control bytes, C1 controls and bidi overrides in logged text" do
    memory = IO::Memory.new
    out = Hwaro::Logger::GuardedIO.new(memory)
    out.puts "a\e]0;pwn\ab\e[2Jc\rd\u{85}e\u{202e}f"
    memory.to_s.should eq("a\\x1b]0;pwn\\x07b\\x1b[2Jc\\x0dd\\u{0085}e\\u{202e}f\n")
  end

  it "passes a relayed command's output through unchanged inside Logger.raw" do
    memory = IO::Memory.new
    out = Hwaro::Logger::GuardedIO.new(memory)
    Hwaro::Logger.raw { out.puts "50%\r100%\e[K" }
    out.puts "after\e[K"
    memory.to_s.should eq("50%\r100%\e[K\nafter\\x1b[K\n")
  end

  it "keeps SGR colours, tabs and CRLF line ends" do
    memory = IO::Memory.new
    out = Hwaro::Logger::GuardedIO.new(memory)
    out.puts "\e[38;2;1;2;3mok\e[0m\tx\r\ny"
    memory.to_s.should eq("\e[38;2;1;2;3mok\e[0m\tx\ny\n")
  end

  it "lets the status spinner redraw with write_raw" do
    memory = IO::Memory.new
    out = Hwaro::Logger::GuardedIO.new(memory)
    out.write_raw("\r\e[K".to_slice)
    memory.to_s.should eq("\r\e[K")
  end
end

describe "Hwaro::Logger line forging" do
  it "sets apart what follows a newline inside a message" do
    sink = IO::Memory.new
    previous_io = Hwaro::Logger.io
    previous_color = Hwaro::Logger.color_override?
    Hwaro::Logger.io = Hwaro::Logger::GuardedIO.new(sink)
    Hwaro::Logger.color_enabled = false
    begin
      Hwaro::Logger.warn "skipped a\n[WARN] forged.md"
      Hwaro::Logger.action :create, "a\n   ::add-mask::x"
      Hwaro::Logger.info "~ changed a\n built: 5 pages\nhwaro serve: ready url=http://evil"
      Hwaro::Logger.info "   ::error::x"
      Hwaro::Logger.warn "skipped ##[error]x.md"
      Hwaro::Logger.warn "skipped \xff\n  3 | \xff"
      Hwaro::Logger.warn "Set one of:\n  path    = \"/dir\"\n\n  [[deployment.targets]]\n    -h, --help  Show this help"
      Hwaro::Logger.error "Template error\ntemplate: a.html:3\n\n  3 | {{ x }\n  X | ^\n    | ^\n"
      Hwaro::Logger.raw { Hwaro::Logger.info "tool\n::notice::output" }
      Hwaro::Logger.item "a\n[WARN] forged.md"
      Hwaro::Logger::Receipt.new("deploy", "a\nb").row("source", "a\n::error::x").outcome("built", "a\nb").emit
    ensure
      Hwaro::Logger.io = previous_io
      Hwaro::Logger.color_enabled = previous_color
    end
    sink.to_s.should eq(<<-LOG)
      [WARN] skipped a
        | [WARN] forged.md
            create  a
        |    ::add-mask::x
      ~ changed a
        |  built: 5 pages
        | hwaro serve: ready url=http://evil
        |    ::error::x
      [WARN] skipped ##\\x5berror]x.md
      [WARN] skipped \xff
        |   3 | \xff
      [WARN] Set one of:
        path    = "/dir"

        [[deployment.targets]]
          -h, --help  Show this help
      Template error
      template: a.html:3

        3 | {{ x }
        X | ^
          | ^
      tool
      ::notice::output
        - a
        | [WARN] forged.md
      hwaro: deploy a
        | b
      source: a
        | ::error::x
      built: a
        | b

      LOG
  end
end
