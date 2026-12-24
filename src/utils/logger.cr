# Logger utility for consistent output formatting
#
# Provides colored console output with different log levels
# and action formatting for build operations.
#
# Color output is automatically disabled when:
#   * `NO_COLOR` is set to a non-empty value (see https://no-color.org), or
#   * `STDOUT` is not a TTY (e.g. piping to a file or `cat`), or
#   * `Logger.color_enabled=` has been explicitly set to false.
#
# Quiet mode (`Logger.quiet=`) suppresses `info`, `action`, `success`, and
# `progress` output while still emitting `warn` and `error`, which are
# additionally routed to STDERR for easy redirection.

require "colorize"
require "./text_utils"

class Fiber
  # Warnings this fiber has printed for the page it renders; see
  # `Logger.dedupe_warnings`.
  property hwaro_warned : Set(String)? = nil

  # While set, `Logger::GuardedIO` collects this fiber's writes here instead
  # of printing them; see `Logger.capturing` / `Logger.replay`.
  property hwaro_log_capture : Array(Tuple(IO, Bytes))? = nil

  # While true, `Logger::GuardedIO` passes this fiber's writes through
  # unneutralised; see `Logger.raw`.
  property hwaro_log_raw : Bool = false
end

module Hwaro
  class Logger
    # Terminal stream that a vanished reader cannot turn into a failure.
    #
    # Crystal ignores SIGPIPE, so once whoever was reading hwaro's stdout goes
    # away (a script that waited for `hwaro serve: ready` and closed the pipe,
    # a closed terminal) every later write raises `IO::Error`. Raised from a
    # log line, that aborted whatever was being logged — under `hwaro serve`
    # every save failed with "Build failed: … Broken pipe" before a single
    # page was rendered, for the rest of the session. Logging is never the
    # point of the work: the first failed write marks the stream gone and
    # every later one is dropped.
    #
    # It is also the one lock on the stream. Render workers run on several
    # threads and warn concurrently; the terminal IO's buffer is not
    # thread-safe, so unlocked writes interleaved, duplicated and dropped
    # warning lines and even emitted NUL bytes. `puts` writes the line and
    # its newline as one locked write so lines never interleave either.
    class GuardedIO < IO
      @gone = false
      @mutex = Mutex.new

      def initialize(@io : IO)
      end

      def read(slice : Bytes) : Int32
        raise IO::Error.new("GuardedIO is write-only")
      end

      # Everything the logger prints funnels through here, so terminal control
      # bytes that arrive inside a message (a content file named
      # `x<ESC>[2J.md`, a front matter value) are neutralised once, for every
      # log method and every caller. Logger's own colours (SGR sequences) pass.
      def write(slice : Bytes) : Nil
        write_raw(Fiber.current.hwaro_log_raw ? slice : Logger.neutralize(slice))
      end

      # Bypasses `neutralize`: only for the status spinner, whose `\r\e[K`
      # redraws are the logger's own and carry no external text.
      def write_raw(slice : Bytes) : Nil
        if capture = Fiber.current.hwaro_log_capture
          capture << {self.as(IO), slice.dup}
          return
        end
        @mutex.synchronize do
          return if @gone
          @io.write(slice)
        rescue IO::Error
          @gone = true
        end
      end

      def puts(string : String) : Nil
        string = Logger.defuse_commands(string) unless Fiber.current.hwaro_log_raw
        string.ends_with?('\n') ? write(string.to_slice) : write("#{string}\n".to_slice)
      end

      def flush : Nil
        @mutex.synchronize do
          return if @gone
          @io.flush
        rescue IO::Error
          @gone = true
        end
      end

      def tty? : Bool
        @io.tty?
      end
    end

    # `slice` with terminal-hostile bytes made visible: C0 controls other than
    # `\n`/`\t` (ESC, BEL, a lone CR, ...), DEL, C1 controls and the Unicode
    # bidi override/isolate marks become `\x1b` / `\u{202e}` text, so a
    # file name or front matter value cannot rewrite the developer's terminal.
    # SGR colour sequences (`ESC [ digits/;/: m`) and CRLF line ends are kept.
    # Returns `slice` itself when it has nothing to change.
    def self.neutralize(slice : Bytes, keep_sgr : Bool = true) : Bytes
      return slice unless slice.any? { |b| (b < 0x20 && b != 0x0a && b != 0x09) || b == 0x7f || b == 0xc2 || b == 0xe2 }
      io = IO::Memory.new(slice.size + 16)
      i = 0
      n = slice.size
      while i < n
        b = slice[i]
        if b == 0x1b && keep_sgr && (len = sgr_length(slice, i))
          io.write(slice[i, len])
          i += len
          next
        end
        if b == 0x0d && i + 1 < n && slice[i + 1] == 0x0a
          i += 1 # CRLF -> LF
          next
        end
        if (b < 0x20 && b != 0x0a && b != 0x09) || b == 0x7f
          io << "\\x" << (b < 0x10 ? "0" : "") << b.to_s(16)
        elsif b == 0xc2 && i + 1 < n && slice[i + 1] >= 0x80 && slice[i + 1] <= 0x9f
          io << "\\u{" << slice[i + 1].to_s(16).rjust(4, '0') << "}"
          i += 1
        elsif b == 0xe2 && i + 2 < n && ((slice[i + 1] == 0x80 && slice[i + 2] >= 0xaa && slice[i + 2] <= 0xae) || (slice[i + 1] == 0x81 && slice[i + 2] >= 0xa6 && slice[i + 2] <= 0xa9))
          io << "\\u{" << (0x2000 + ((slice[i + 1] & 0x3f).to_i << 6) + (slice[i + 2] & 0x3f)).to_s(16) << "}"
          i += 2
        else
          io.write_byte(b)
        end
        i += 1
      end
      io.to_slice
    end

    CONTINUATION_MARK = "  | "

    # The lines Hwaro's own multi-line messages continue with: a template
    # error's position and excerpt, a setting to copy, an option of `--help`,
    # a backtrace. A forged one of these claims nothing.
    OWN_CONTINUATION_RE = /\A(?:template: |\s*(?:(?:\d+|X) )?\||\s+--?\w|[\s^~]+\z|\s+[\w.-]+\s+= |\s+\[\[[\w.]+\]\]\s*\z|\s{4}\S+ in )/

    # `message` with every line after the first set apart. A file name or a
    # front matter value may hold a newline, and what follows it read as a
    # line of its own: a forged `[WARN]`, or a result that never was. Text
    # that is Hwaro's own (usage, a script) goes through `raw`.
    def self.mark_continuations(message : String) : String
      return message if !message.includes?('\n') || Fiber.current.hwaro_log_raw
      first = true
      String.build(message.bytesize + 16) do |io|
        message.each_line(chomp: false) do |line|
          io << CONTINUATION_MARK unless first || line.blank? || (line.valid_encoding? && line.matches?(OWN_CONTINUATION_RE))
          first = false
          io << line
        end
      end
    end

    # `text` without a line GitHub Actions would run as a command: `::name::`
    # behind nothing but spaces, or `##[name]` anywhere.
    def self.defuse_commands(text : String) : String
      return text unless text.includes?("::") || text.includes?("##[")
      String.build(text.bytesize + 16) do |io|
        text.each_line(chomp: false) do |line|
          io << CONTINUATION_MARK if line.lstrip.starts_with?("::")
          io << line.gsub("##[", "##\\x5b")
        end
      end
    end

    # Inside the block this fiber's log lines reach the terminal as they are.
    # For relaying the output of a command the site's own config runs (a
    # build hook, a deploy tool): its progress bars and colours are its own,
    # and the command is trusted in a way a content file name is not.
    def self.raw(&)
      fiber = Fiber.current
      previous = fiber.hwaro_log_raw
      fiber.hwaro_log_raw = true
      begin
        yield
      ensure
        fiber.hwaro_log_raw = previous
      end
    end

    # Length of the SGR sequence (`ESC [ [0-9;:]* m`) starting at `i`, or nil.
    private def self.sgr_length(slice : Bytes, i : Int32) : Int32?
      j = i + 1
      return unless j < slice.size && slice[j] == '['.ord
      j += 1
      while j < slice.size
        c = slice[j]
        if c == 'm'.ord
          return j + 1 - i
        elsif (c >= '0'.ord && c <= '9'.ord) || c == ';'.ord || c == ':'.ord
          j += 1
        else
          return
        end
      end
      nil
    end

    @@io : IO = GuardedIO.new(STDOUT)
    @@err_io : IO = GuardedIO.new(STDERR)

    # Log levels for filtering
    enum Level
      Debug
      Info
      Warn
      Error
    end

    # Semantic color roles for the unified "ember" terminal identity.
    # Each role resolves to a truecolor RGB (when COLORTERM advertises it),
    # a 256-color approximation (when TERM advertises 256 colors), a 16-color
    # named fallback, or raw text when color is disabled. This is the single
    # source of truth for brand color — callers name a role, never a raw
    # colorize symbol, so the palette stays consistent across commands.
    #
    # The palette is the "hearth" set: one warm ember accent plus status
    # colors picked to sit apart from it on the hue wheel — jade for success
    # (never olive, which reads muddy), amber for warnings, a cold crimson
    # for errors (so errors never blur into the ember accent), and a neutral
    # ash gray for recessive text.
    enum Role : UInt8
      Accent  # warm ember (#ec7a66 dark / #b35454 light) — headings, outcomes, URLs
      Success # jade green — a check passed
      Warn    # amber
      Error   # crimson (colder than the ember accent, never confusable)
      Dim     # recessive ash gray — labels, timings, paths, rules
      Heading # ember (alias of Accent, kept distinct for intent)
      Plain   # no color (default foreground)
    end

    @@level : Level = Level::Info
    @@quiet : Bool = false
    @@color_enabled : Bool? = nil

    # Setting `io` also redirects error/warn output to the same IO, which
    # keeps existing test helpers (that capture a single IO) working and
    # makes manual redirection straightforward. Use `err_io=` afterwards to
    # split streams explicitly.
    def self.io=(io : IO)
      @@io = io
      @@err_io = io
    end

    def self.io : IO
      @@io
    end

    def self.err_io=(io : IO)
      @@err_io = io
    end

    def self.err_io : IO
      @@err_io
    end

    def self.level=(level : Level)
      @@level = level
    end

    def self.level : Level
      @@level
    end

    def self.quiet=(value : Bool)
      @@quiet = value
    end

    def self.quiet? : Bool
      @@quiet
    end

    # Explicit override. Pass `nil` to restore auto-detection.
    def self.color_enabled=(value : Bool?)
      @@color_enabled = value
    end

    def self.color_override? : Bool?
      @@color_enabled
    end

    # Auto-detect unless explicitly set. Disabled when `NO_COLOR` env var
    # is set to any non-empty value, or when STDOUT is not a TTY.
    def self.color_enabled? : Bool
      unless (override = @@color_enabled).nil?
        return override
      end
      return false if ENV.has_key?("NO_COLOR") && !ENV["NO_COLOR"].empty?
      STDOUT.tty?
    end

    def self.debug(message : String)
      return if @@level > Level::Debug
      return if @@quiet
      message = mark_continuations(message)
      clear_active_line
      @@io.puts paint("[DEBUG] #{message}", Role::Dim)
    end

    # Output a command exists to produce (a listing, a report, help text), as
    # opposed to status chatter. `--quiet` silences info, not the answer, so
    # every line the block prints survives it, like `hwaro version -q`.
    def self.result(&)
      previous = @@quiet
      @@quiet = false
      begin
        yield
      ensure
        @@quiet = previous
      end
    end

    # Run the block with info output redirected to stderr: the usage text a
    # failing command prints next to its error is a diagnostic, not data, so
    # stdout stays empty for scripts. Nothing prints under `--quiet`/`--json`.
    def self.to_stderr(&)
      return if @@quiet
      previous = @@io
      @@io = @@err_io
      begin
        yield
      ensure
        @@io = previous
      end
    end

    def self.result(message : String)
      result { info message }
    end

    def self.info(message : String)
      return if @@level > Level::Info
      return if @@quiet
      message = mark_continuations(message)
      clear_active_line
      @@io.puts message
    end

    # TTY form leads with the crimson ✗ glyph so errors scan apart from the
    # message body; plain form stays the bare message (no escapes, no glyph)
    # for pipes / CI.
    def self.error(message : String)
      message = mark_continuations(message)
      clear_active_line
      if color_enabled?
        @@err_io.puts "#{glyph(:err)} #{paint(message, Role::Error)}"
      else
        @@err_io.puts message
      end
    end

    # TTY form leads with the amber ⚠ glyph; plain form keeps the historical
    # "[WARN] " prefix so scripts that grep for it keep working.
    def self.warn(message : String)
      return if @@level > Level::Warn
      return if (seen = Fiber.current.hwaro_warned) && !seen.add?(message)
      message = mark_continuations(message)
      clear_active_line
      if color_enabled?
        @@err_io.puts "#{glyph(:warn)} #{paint(message, Role::Warn)}"
      else
        @@err_io.puts "[WARN] #{message}"
      end
    end

    # Lines a fiber printed while `capturing`, in print order.
    alias Captured = Array(Tuple(IO, Bytes))

    # Run the block with this fiber's terminal output held in `into` instead
    # of printed. A parallel fan-out captures each item separately and replays
    # the captures in item order, so warnings read the same at every worker
    # count rather than in completion order.
    #
    # Not under `--verbose` (debug level): that is the live trace read to see
    # where a build stopped, and held-back lines would never print if the
    # build hung or was killed.
    def self.capturing(into : Captured, &)
      return yield if @@level.debug?
      previous = Fiber.current.hwaro_log_capture
      Fiber.current.hwaro_log_capture = into
      begin
        yield
      ensure
        Fiber.current.hwaro_log_capture = previous
      end
    end

    # Run the block with this fiber's terminal output dropped. For a config
    # load made only to read a value early: `Config.load` warns every time,
    # and the load the command is about (the build's, doctor's config check)
    # prints the same lines.
    def self.muted(&)
      previous = Fiber.current.hwaro_log_capture
      Fiber.current.hwaro_log_capture = Captured.new
      begin
        yield
      ensure
        Fiber.current.hwaro_log_capture = previous
      end
    end

    # Print captured lines (from a fiber that is not itself capturing).
    def self.replay(captured : Captured) : Nil
      captured.each do |io, bytes|
        clear_active_line
        io.write(bytes)
      end
    end

    # Inside the block, a warning already in `seen` is dropped. One page's
    # Markdown is rendered by its summary pass and again by its body render;
    # both share the page's set so each diagnostic prints once per page.
    def self.dedupe_warnings(seen : Set(String), &)
      previous = Fiber.current.hwaro_warned
      Fiber.current.hwaro_warned = seen
      begin
        yield
      ensure
        Fiber.current.hwaro_warned = previous
      end
    end

    def self.success(message : String)
      return if @@quiet
      message = mark_continuations(message)
      clear_active_line
      @@io.puts paint(message, Role::Success)
    end

    # Cargo-style verbose action line: a 12-column right-justified label and
    # a message. Callers name a semantic `Role` (never a raw color) so the
    # label picks up the truecolor tier and theme awareness like everything
    # else. The plain form (`"      create  path"`) is unchanged.
    def self.action(label : String | Symbol, message : String, role : Role = Role::Success)
      return if @@quiet
      message = mark_continuations(message)
      clear_active_line
      label_s = label.to_s.rjust(12)
      if color_enabled?
        @@io.puts "#{paint(label_s, role, bold: true)}  #{message}"
      else
        @@io.puts "#{label_s}  #{message}"
      end
    end

    # Progress indicator for long operations.
    # In TTY mode: animated \r-overwriting bar.
    # In non-TTY mode (pipes, CI, agent capture, redirected files):
    # suppress the per-step animation — `\r` doesn't return to column 0
    # there, so every step concatenates into one giant smeared line. Emit
    # only a final "<prefix>done (current/total)" line so logs stay readable.
    def self.progress(current : Int32, total : Int32, prefix : String = "")
      return if total <= 0
      return if @@quiet
      unless @@io.tty?
        @@io.puts "#{prefix}done (#{current}/#{total})" if current >= total
        return
      end
      percent = (current.to_f / total * 100).round(1)
      bar_width = 30
      filled = (current.to_f / total * bar_width).to_i
      bar = "█" * filled + "░" * (bar_width - filled)
      # The `\r` redraw is the logger's own (like Status#write): through
      # GuardedIO#write it was escaped into the visible text `\x0d`.
      if (io = @@io).is_a?(GuardedIO)
        io.write_raw("\r".to_slice)
      else
        io.print '\r'
      end
      @@io.print "#{prefix}[#{bar}] #{percent}% (#{current}/#{total})"
      @@io.puts if current >= total
    end

    # ---------------------------------------------------------------------
    # Ember theme: roles, glyphs, and humanized durations
    # ---------------------------------------------------------------------

    # True only when the terminal advertises 24-bit color *and* color is
    # otherwise enabled. Gates the truecolor tier; everything degrades to the
    # 16-color named fallback below it, then to raw text.
    def self.truecolor? : Bool
      return false unless color_enabled?
      v = ENV["COLORTERM"]?
      v == "truecolor" || v == "24bit"
    end

    # Background brightness for the ember accent. Not auto-detected (terminals
    # don't report it reliably); default to the dark-bg ember and let users
    # override with `HWARO_THEME=light`.
    def self.dark? : Bool
      ENV["HWARO_THEME"]? != "light"
    end

    # True when the terminal advertises at least 256 colors (and color is
    # otherwise enabled) but not truecolor — the common case for macOS
    # Terminal.app, which never sets COLORTERM. Without this tier those
    # terminals would fall all the way down to the raw 16-color ANSI names,
    # which is where the palette used to look dated.
    def self.color256? : Bool
      return false unless color_enabled?
      ENV["TERM"]?.try(&.includes?("256color")) || false
    end

    # Truecolor RGB for a role, honoring `dark?`. `nil` for Plain.
    private def self.role_rgb(role : Role) : Tuple(UInt8, UInt8, UInt8)?
      dark = dark?
      case role
      when .accent?, .heading? then dark ? {236_u8, 122_u8, 102_u8} : {179_u8, 84_u8, 84_u8}
      when .success?           then dark ? {104_u8, 201_u8, 138_u8} : {23_u8, 128_u8, 74_u8}
      when .warn?              then dark ? {245_u8, 184_u8, 74_u8} : {161_u8, 106_u8, 8_u8}
      when .error?             then dark ? {240_u8, 72_u8, 94_u8} : {201_u8, 42_u8, 58_u8}
      when .dim?               then dark ? {150_u8, 141_u8, 132_u8} : {130_u8, 124_u8, 118_u8}
      end
    end

    # Nearest xterm-256 index for a role, honoring `dark?`. `nil` for Plain.
    private def self.role_256(role : Role) : UInt8?
      dark = dark?
      case role
      when .accent?, .heading? then dark ? 209_u8 : 131_u8
      when .success?           then dark ? 78_u8 : 29_u8
      when .warn?              then dark ? 214_u8 : 136_u8
      when .error?             then dark ? 203_u8 : 160_u8
      when .dim?               then dark ? 245_u8 : 243_u8
      end
    end

    # 16-color named fallback for a role. `nil` for Plain.
    private def self.role_named(role : Role) : Symbol?
      case role
      when .accent?, .heading? then :light_red # distinct from Error's :red
      when .success?           then :green
      when .warn?              then :yellow
      when .error?             then :red
      when .dim?               then :light_gray
      end
    end

    # Paint `text` in a semantic role. Returns raw text (no escapes) when
    # color is disabled, so scripts / CI / pipes stay clean. Prefers truecolor,
    # then the 256-color approximation, then the 16-color name, then plain.
    def self.paint(text : String, role : Role, bold : Bool = false) : String
      unless color_enabled?
        return text
      end
      colored =
        if (rgb = role_rgb(role)) && truecolor?
          text.colorize(Colorize::ColorRGB.new(rgb[0], rgb[1], rgb[2]))
        elsif (idx = role_256(role)) && color256?
          text.colorize(Colorize::Color256.new(idx))
        elsif named = role_named(role)
          text.colorize(named)
        else
          text.colorize
        end
      (bold ? colored.bold : colored).to_s
    end

    # Glyph registry: {unicode, ascii-fallback, role}. The ASCII fallback is
    # used whenever color/unicode is disabled — the same gate the rest of the
    # CLI uses — so plain output never emits a stray multibyte glyph.
    GLYPHS = {
      :ok        => {"✓", "[ok]", Role::Success},
      :warn      => {"⚠", "[warn]", Role::Warn},
      :err       => {"✗", "[err]", Role::Error},
      :info      => {"ℹ", "[info]", Role::Dim},
      :result    => {"✦", "*", Role::Accent},
      :prompt    => {"◇", ">", Role::Accent},
      :watch     => {"↻", "~", Role::Accent},
      :bullet    => {"·", "-", Role::Dim},
      :arrow     => {"→", "->", Role::Dim},
      :tree_mid  => {"├─", "|-", Role::Dim},
      :tree_last => {"└─", "`-", Role::Dim},
    }

    # Resolve a glyph by key: colorized unicode when color is on, else the
    # plain ASCII fallback.
    def self.glyph(key : Symbol) : String
      uni, ascii, role = GLYPHS[key]
      color_enabled? ? paint(uni, role) : ascii
    end

    # Humanized duration: ">= 1s" renders as seconds with two decimals
    # ("1.18s"), below a second as whole milliseconds ("842ms"). Replaces the
    # scattered `.round(2)}ms` so timings read consistently everywhere.
    def self.dur(ms : Float64) : String
      return "#{"%.2f" % (ms / 1000.0)}s" if ms >= 1000.0
      "#{ms.round.to_i}ms"
    end

    # A single body line inside a command's report: a glyph and a message on
    # the 2-space grid (4 spaces for continuation detail under an item). The
    # glyph names the item's severity (`:ok`/`:warn`/`:err`/`:info`) or shape
    # (`:bullet` for neutral lists, `:arrow` for from→to detail). This is the
    # one way findings render, so doctor / validate / check-links agree.
    def self.item(message : String, glyph glyph_key : Symbol = :bullet, indent : Int32 = 2) : Nil
      return if @@quiet
      clear_active_line
      @@io.puts "#{" " * indent}#{glyph(glyph_key)} #{mark_continuations(message)}"
    end

    # A dim lowercase label that groups the items below it, with an optional
    # ` · note` suffix (`tags · top 15`). Plain form is "label:" /
    # "label: note" so piped output stays grep-friendly.
    def self.section(label : String, note : String? = nil) : Nil
      return if @@quiet
      label = mark_continuations(label)
      note = note.try { |text| mark_continuations(text) }
      clear_active_line
      if color_enabled?
        line = "  #{paint(label, Role::Dim, bold: true)}"
        line += "#{paint(" · ", Role::Dim)}#{paint(note, Role::Dim)}" if note
        @@io.puts line
      else
        # Same flattening as Receipt/outcome: plain output carries no middots.
        @@io.puts(note ? "#{label}: #{note.gsub(" · ", ", ")}" : "#{label}:")
      end
    end

    # A static proportion bar for report bodies (stats charts). Accent fill on
    # a dim track when color is on; a plain "#" run when color is off, keeping
    # piped output free of multibyte glyphs. Distinct from `progress`, which
    # is the animated \r bar for long-running operations and is frozen.
    def self.bar(value : Number, max : Number, width : Int32 = 20) : String
      filled = max > 0 ? (value.to_f / max.to_f * width).round.to_i.clamp(0, width) : 0
      if color_enabled?
        "#{paint("█" * filled, Role::Accent)}#{paint("░" * (width - filled), Role::Dim)}"
      else
        "#" * filled
      end
    end

    # TTY form of a command heading: "hwaro build title" at column 0 — the
    # ember-bold wordmark, the bold command word, and an optional dim title.
    # No glyph and no trailing rule: the flat layout structures output with
    # whitespace and alignment alone. Used by `heading` and by `Receipt`.
    def self.heading_str(kind : String, title : String? = nil) : String
      head = "#{paint("hwaro", Role::Accent, bold: true)} #{paint(kind, Role::Plain, bold: true)}"
      if t = title
        head = "#{head} #{paint(t, Role::Dim)}"
      end
      head
    end

    # Print a command heading followed by a blank line — the breathing room
    # the flat layout leans on. No-ops in quiet; degrades to a single
    # "hwaro: kind title" line when color is off (no blank line; middots
    # flattened like the other plain forms).
    def self.heading(kind : String, title : String? = nil) : Nil
      return if @@quiet
      title = title.try { |text| mark_continuations(text) }
      clear_active_line
      if color_enabled?
        @@io.puts heading_str(kind, title)
        @@io.puts
      else
        @@io.puts(title ? "hwaro: #{kind} #{title.gsub(" · ", ", ")}" : "hwaro: #{kind}")
      end
    end

    # Build the single outcome line: "✦ verb value · dur" at column 0. Plain
    # form is "verb: value[ in dur]" with the middot separators flattened to
    # commas.
    def self.outcome_str(verb : String, value : String, glyph : Symbol, ms : Float64?, plain : Bool) : String
      if plain
        line = "#{verb}: #{value.gsub(" · ", ", ")}"
        line += " in #{dur(ms)}" if ms
        line
      else
        line = "#{self.glyph(glyph)} #{paint(verb, Role::Accent, bold: true)} #{value}"
        line += "#{paint(" · ", Role::Dim)}#{paint(dur(ms), Role::Dim)}" if ms
        line
      end
    end

    # Print a standalone outcome line — the one warm ember beat a command ends
    # on (`✦ created path`). The glyph signals severity (`:result` spark,
    # `:warn`/`:err` for problems) while the verb is always ember.
    def self.outcome(verb : String, value : String, glyph : Symbol = :result, ms : Float64? = nil) : Nil
      return if @@quiet
      value = mark_continuations(value)
      clear_active_line
      @@io.puts outcome_str(verb, value, glyph, ms, !color_enabled?)
    end

    # A calm, aligned summary block: a heading, key/value rows, and one ember
    # outcome line, separated by blank lines instead of rules. Pure data →
    # string, so it renders identically and testably without a live terminal.
    # `render_tty` is emitted only when color is on; `render_plain` is the
    # escape-free fallback for pipes / CI.
    class Receipt
      private record Row,
        label : String,
        value : String,
        role : Role,
        emphasis : String?,
        emphasis_role : Role,
        detail : String?

      @rows : Array(Row)
      @outcome : NamedTuple(verb: String, value: String, glyph: Symbol, ms: Float64?)?

      def initialize(@kind : String, title : String? = nil)
        @title = title.try { |text| Logger.mark_continuations(text) }.as(String?)
        @rows = [] of Row
        @outcome = nil
      end

      # Append a key/value row. Skipped when empty so the summary never prints
      # noise like "0 drafts". `emphasis` is an optional differently-colored
      # suffix (e.g. a yellow "2 drafts skipped"). `detail` is an optional dim
      # trailing note (e.g. a phase timing) rendered on the TTY only — plain
      # output stays byte-identical for scripts that parse it.
      def row(label : String, value : String, role : Role = Role::Plain, emphasis : String? = nil, emphasis_role : Role = Role::Warn, detail : String? = nil) : self
        value = Logger.mark_continuations(value)
        @rows << Row.new(label, value, role, emphasis, emphasis_role, detail) unless value.empty? && emphasis.nil?
        self
      end

      def outcome(verb : String, value : String, glyph : Symbol = :result, ms : Float64? = nil) : self
        @outcome = {verb: verb, value: Logger.mark_continuations(value), glyph: glyph, ms: ms}
        self
      end

      # Print using the renderer that matches the current terminal.
      def emit(io : IO = Logger.io) : Nil
        return if Logger.quiet?
        io.puts(Logger.color_enabled? ? render_tty : render_plain)
      end

      # Label column width: the longest row label, so row values align.
      private def col : Int32
        @rows.max_of?(&.label.size) || 0
      end

      def render_tty : String
        width = col
        lines = [Logger.heading_str(@kind, @title), ""]
        @rows.each do |r|
          cell = Logger.paint(r.value, r.role)
          if e = r.emphasis
            cell = "#{cell}#{Logger.paint(" · ", Role::Dim)}#{Logger.paint(e, r.emphasis_role)}"
          end
          if d = r.detail
            cell = "#{cell}#{Logger.paint(" · ", Role::Dim)}#{Logger.paint(d, Role::Dim)}"
          end
          lines << "  #{Logger.paint(r.label.ljust(width), Role::Dim)}  #{cell}"
        end
        if o = @outcome
          lines << ""
          lines << Logger.outcome_str(o[:verb], o[:value], o[:glyph], o[:ms], false)
        end
        lines.join("\n")
      end

      def render_plain : String
        lines = [(t = @title) ? "hwaro: #{@kind} #{t.gsub(" · ", ", ")}" : "hwaro: #{@kind}"]
        @rows.each do |r|
          val = r.value.gsub(" · ", ", ")
          val = "#{val}, #{r.emphasis}" if r.emphasis
          lines << "#{r.label}: #{val}"
        end
        if o = @outcome
          lines << Logger.outcome_str(o[:verb], o[:value], o[:glyph], o[:ms], true)
        end
        lines.join("\n")
      end
    end

    # A small aligned table for list-style reports (`hwaro tool list`). Same
    # builder shape as `Receipt`: pure data → string, testable without a live
    # terminal. Columns are left-aligned to the widest cell (min: the header),
    # separated by a two-space gutter, on the 2-space margin grid. The header
    # is dim; per-cell roles let a column paint status words without callers
    # touching raw colors. Plain form is the same geometry minus paint, so
    # piped output columnizes identically.
    class Table
      def initialize(@headers : Array(String))
        @rows = [] of Array(String)
        @roles = [] of Array(Role)?
      end

      def row(cells : Array(String), roles : Array(Role)? = nil) : self
        @rows << cells
        @roles << roles
        self
      end

      def empty? : Bool
        @rows.empty?
      end

      def emit(io : IO = Logger.io) : Nil
        return if Logger.quiet?
        io.puts(Logger.color_enabled? ? render_tty : render_plain)
      end

      # Column widths in terminal COLUMNS, not codepoints. A CJK title renders
      # twice as wide as `String#size` reports, so measuring/padding by size
      # left every row after a non-ASCII cell visibly out of line. ASCII-only
      # tables measure identically to before.
      private def widths : Array(Int32)
        @headers.map_with_index do |header, i|
          cell_max = @rows.max_of? { |cells| Utils::TextUtils.display_width(cells[i]? || "") } || 0
          {Utils::TextUtils.display_width(header), cell_max}.max
        end
      end

      private def render(paint : Bool) : String
        w = widths
        last = @headers.size - 1
        lines = [] of String
        header = @headers.map_with_index { |h, i| i == last ? h : Utils::TextUtils.pad_display(h, w[i]) }.join("  ")
        lines << "  #{paint ? Logger.paint(header, Role::Dim) : header}"
        @rows.each_with_index do |cells, ri|
          roles = @roles[ri]
          painted = cells.map_with_index do |cell, ci|
            # The last column stays unpadded so lines carry no trailing blanks.
            padded = ci == last ? cell : Utils::TextUtils.pad_display(cell, w[ci])
            next padded unless paint
            role = roles.try(&.[ci]?) || Role::Plain
            # Pad first, paint second: escapes would break ljust math.
            role.plain? ? padded : Logger.paint(padded, role)
          end
          lines << "  #{painted.join("  ")}"
        end
        lines.join("\n")
      end

      def render_tty : String
        render(paint: true)
      end

      def render_plain : String
        render(paint: false)
      end
    end

    # ---------------------------------------------------------------------
    # Live status region (TTY only)
    # ---------------------------------------------------------------------
    #
    # A single \r-overwriting line that breathes the current phase while work
    # runs, then erases itself so the calm receipt is all that remains in
    # scrollback. It is the ONLY place that emits `\r` / cursor escapes, and it
    # never activates unless STDOUT is a TTY with color and non-quiet output —
    # so pipes, CI, NO_COLOR, and tests are completely untouched (no fiber, no
    # escapes). Animation is driven by a timer fiber, decoupled from the build's
    # (possibly parallel) work so motion stays smooth regardless of phase.
    class Status
      SPINNER  = %w[⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏]
      INTERVAL = 80.milliseconds

      def initialize(@io : IO)
        @label = ""
        @start = Time.instant
        @frame = 0
        @stopped = Atomic(Int32).new(0)
        # Buffered (capacity 1) so the timer fiber's final send never blocks,
        # even if `stop` is never reached — no parked/leaked fiber.
        @done = Channel(Nil).new(1)
        @active = false
        # Serializes terminal writes and shared-state (@label/@frame) access
        # between the timer fiber and the main fiber under -Dpreview_mt.
        @mutex = Mutex.new
      end

      def start : Nil
        @active = true
        spawn do
          until @stopped.get == 1
            draw
            sleep INTERVAL
          end
        ensure
          # Always erase our line and signal `stop`, even if `draw` raised
          # (e.g. the TTY went away mid-build). Without this, `stop`'s
          # `@done.receive` — reached from the build's `ensure` — would
          # deadlock the whole process.
          erase
          @done.send(nil)
        end
      end

      # Update the label and redraw immediately. The synchronous redraw is what
      # makes phase progression visible even when CPU-bound work starves the
      # timer fiber (Crystal's scheduler only services the sleep timer at yield
      # points); the timer still adds animation whenever the build yields.
      def phase(label : String) : Nil
        return unless @active
        @mutex.synchronize { @label = label }
        draw
      end

      # Stop the timer fiber and wait for it to erase its line, so subsequent
      # output (the receipt) prints on a clean line. Idempotent.
      def stop : Nil
        return unless @active
        @active = false
        @stopped.set(1)
        @done.receive
      end

      # Erase the spinner's current line without stopping it — used by the
      # logging methods so an interleaved warning/info prints cleanly and the
      # spinner simply redraws below it on its next tick.
      def clear_line : Nil
        return unless @active
        erase
      end

      private def erase : Nil
        write "\r\e[K"
      end

      private def draw : Nil
        line = @mutex.synchronize do
          frame = SPINNER[@frame % SPINNER.size]
          @frame += 1
          elapsed = Logger.dur((Time.instant - @start).total_milliseconds)
          body = @label.empty? ? "working" : String.new(Logger.neutralize(@label.to_slice, keep_sgr: false))
          "\r\e[K#{Logger.paint(frame, Role::Accent)} " \
          "#{Logger.paint(body, Role::Dim)} " \
          "#{Logger.paint("· #{elapsed}", Role::Dim)}"
        end
        write line
      end

      # Single guarded terminal writer. If the TTY disappears mid-build
      # (SIGHUP / EPIPE / EIO), stop the spinner instead of raising into the
      # build or spinning uselessly — the receipt still prints afterwards.
      private def write(s : String) : Nil
        @mutex.synchronize do
          if (io = @io).is_a?(GuardedIO)
            io.write_raw(s.to_slice)
          else
            @io.print s
          end
          @io.flush
        end
      rescue IO::Error
        @stopped.set(1)
      end
    end

    @@active_status : Status? = nil

    # Begin a live status region for a unit of work. No-ops (and spawns no
    # fiber) unless output is an interactive, colored, non-quiet TTY. `verbose`
    # disables it too, since verbose mode streams its own per-file lines that
    # would fight the spinner.
    def self.status_start(verbose : Bool = false) : Nil
      return if @@active_status # never nest
      return if verbose || @@quiet
      return unless @@io.tty? && color_enabled?
      status = Status.new(@@io)
      @@active_status = status
      status.start
    end

    # Update the active status label (e.g. "render"). No-op when inactive.
    def self.status_phase(label : String) : Nil
      @@active_status.try(&.phase(label))
    end

    # Stop and tear down the active status region. Idempotent.
    def self.status_finish : Nil
      if status = @@active_status
        @@active_status = nil
        status.stop
      end
    end

    # Erase the active spinner line before other output prints. Called by the
    # logging methods so the live region coexists with normal log lines.
    private def self.clear_active_line : Nil
      @@active_status.try(&.clear_line)
    end
  end
end
