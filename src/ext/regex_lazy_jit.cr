# Crystal compiles every regex literal during startup, including native
# PCRE2 code for commands we won't run. Keep syntax checks eager, but ask
# the stdlib to JIT a pattern only when the CLI first uses it.
#
# Scoped to the audited Crystal engines. In 1.21/1.22 all reads of the
# compiled pattern go through match_data or pattern_info (including named
# captures). Recheck both entry points before enabling another version.
{% if Regex.has_constant?(:PCRE2) && compare_versions(Crystal::VERSION, "1.21.0") >= 0 && compare_versions(Crystal::VERSION, "1.23.0") < 0 %}
  class Regex
    @@hwaro_jit_lock = Mutex.new
    @hwaro_jit_ready = Atomic(Bool).new(false)

    # PCRE2#initialize calls this without arguments. Keep the stdlib's
    # handling of unsupported JIT and allocation failures on first use.
    private def jit_compile(*, now = false) : Bool
      now ? super() : false
    end

    # JIT mutates the pattern in place. Serialize first use and publish
    # completion (including interpreter fallback) before any reader enters
    # PCRE2. Subsequent matches only need the acquire load.
    private def hwaro_prepare_jit : Nil
      return if @hwaro_jit_ready.get(:acquire)
      @@hwaro_jit_lock.synchronize do
        unless @hwaro_jit_ready.get(:relaxed)
          @jit = jit_compile(now: true)
          @hwaro_jit_ready.set(true, :release)
        end
      end
    end

    private def match_data(str, byte_index, options)
      hwaro_prepare_jit
      super
    end

    private def pattern_info(what, where)
      hwaro_prepare_jit
      super
    end
  end
{% end %}
