require "../../utils/date_utils"
require "../../utils/errors"

module Hwaro
  module Config
    module Options
      struct BuildOptions
        property output_dir : String
        property base_url : String?
        property drafts : Bool
        property include_expired : Bool
        property include_future : Bool
        property publication_at : Time?
        property minify : Bool
        property parallel : Bool
        # Number of concurrent render workers (fibers) for the parallel render
        # phase. 0 = auto (the default), which derives the count from the
        # site's per-page listing fan-out rather than the CPU count — see
        # Phases::Render#auto_render_workers for the measurements behind it.
        # An explicit value overrides that heuristic outright, which is what
        # benchmarking wants. Never changes output — only render concurrency.
        property workers : Int32
        property cache : Bool
        property explain_cache : Bool
        property full : Bool
        property highlight : Bool
        property verbose : Bool
        property profile : Bool
        property debug : Bool
        property error_overlay : Bool
        property cache_busting : Bool
        property stream : Bool
        property memory_limit : String?
        property env : String?
        property skip_og_image : Bool
        property skip_image_processing : Bool
        # Keep existing output files between rebuilds. Used by `hwaro serve`'s
        # watch-triggered rebuilds so repeated full rebuilds don't wipe the
        # already-processed resized images (see `ImageHooks#process_images`
        # mtime-skip logic, which only works when destinations survive).
        property preserve_output : Bool
        # When set (dev-server only), render only the homepage + the N most
        # recent pages on the initial pass; the remaining pages are stashed
        # on the Builder and rendered by a background fiber after the server
        # is already serving. Drops "ready" time on large sites from O(all)
        # to O(N). Always paired with `fast_start_count`.
        property fast_start : Bool
        property fast_start_count : Int32

        # True when this build is being run as part of `hwaro serve` (dev server).
        # Hooks can use this to change behavior (e.g. lazy OG generation).
        property serve_mode : Bool = false

        # True when `-o/--output` appeared on the command line. Without it a
        # default `output_dir` is indistinguishable from an explicit
        # `-o public`, and `[build] output_dir` would override the flag the
        # user actually typed. Also decides whether the path is resolved
        # against the original CWD under `-i` (see BuildCommand#run).
        # `hwaro serve` sets it too: its dedicated dev output dir
        # (ServeOptions::DEV_OUTPUT_DIR) is pinned against the same override
        # so a serve session can never build into the deployable tree.
        property output_dir_explicit : Bool = false

        # Fill the config-backed fields from `[build]` in config.toml, leaving
        # anything the command line set explicitly alone. Precedence is
        # CLI flag > config.toml > the built-in defaults in `initialize`.
        #
        # The three booleans need no explicit-flag tracking because each has
        # exactly one flag and that flag only ever moves the value away from
        # its default (`--drafts`/`--cache` set true, `--no-parallel` sets
        # false). So "still holds the default" and "the flag was absent" are
        # the same condition. `output_dir` is a string with no such property,
        # which is what `output_dir_explicit` above exists for.
        #
        # Start from the original options when applying a new config. Merged
        # defaults otherwise look like explicit flags on the next pass.
        def apply_build_config!(build : Hwaro::Models::BuildConfig) : Nil
          # Nil checks rather than truthiness: `parallel = false` is a real
          # value to apply, and `if (v = build.parallel)` would skip it.
          if (dir = build.output_dir) && !@output_dir_explicit
            @output_dir = dir
          end
          unless (drafts = build.drafts).nil?
            @drafts = drafts if @drafts == false
          end
          unless (parallel = build.parallel).nil?
            @parallel = parallel if @parallel == true
          end
          unless (cache = build.cache).nil?
            @cache = cache if @cache == false
          end
        end

        def initialize(
          @output_dir : String = "public",
          @base_url : String? = nil,
          @drafts : Bool = false,
          @include_expired : Bool = false,
          @include_future : Bool = false,
          @minify : Bool = false,
          @parallel : Bool = true,
          @workers : Int32 = 0,
          @cache : Bool = false,
          @full : Bool = false,
          @highlight : Bool = true,
          @verbose : Bool = false,
          @profile : Bool = false,
          @debug : Bool = false,
          @error_overlay : Bool = false,
          @cache_busting : Bool = true,
          @stream : Bool = false,
          @memory_limit : String? = nil,
          @env : String? = nil,
          @skip_og_image : Bool = false,
          @skip_image_processing : Bool = false,
          @preserve_output : Bool = false,
          @fast_start : Bool = false,
          @fast_start_count : Int32 = 20,
          @serve_mode : Bool = false,
          @publication_at : Time? = nil,
          @explain_cache : Bool = false,
        )
          # Validate NOW, not lazily from `batch_size`. That was first reached
          # in the render phase — after `setup_output_dir` had already wiped
          # `public/` — so `hwaro build --memory-limit bogus` destroyed the
          # previous output and THEN exited 2.
          if limit = @memory_limit
            parse_memory_limit(limit)
          end
        end

        def publication_time : Time
          @publication_at || Time.utc
        end

        def publication_timestamp : String?
          @publication_at.try { |time| Utils::DateUtils.format_zoned_timestamp(time) }
        end

        def streaming? : Bool
          @stream || !@memory_limit.nil?
        end

        def batch_size : Int32
          if limit = @memory_limit
            bytes = parse_memory_limit(limit)
            # Heuristic: ~50KB per page
            size = bytes // (50_i64 * 1024)
            size = size.clamp(1, Int32::MAX.to_i64).to_i32
            size
          else
            # Default batch size: 500 pages.  The previous default of 50 caused
            # excessive GC.collect + cache clear cycles on large sites (e.g.
            # 5000 pages → 100 batches → 100 GC cycles).  500 reduces this to
            # 10 cycles while still bounding peak memory for very large sites.
            500
          end
        end

        private def parse_memory_limit(value : String) : Int64
          bytes =
            case value.strip
            when /^(\d+(?:\.\d+)?)\s*[Gg]$/
              $1.to_f * 1024 * 1024 * 1024
            when /^(\d+(?:\.\d+)?)\s*[Mm]$/
              $1.to_f * 1024 * 1024
            when /^(\d+(?:\.\d+)?)\s*[Kk]$/
              $1.to_f * 1024
            when /^(\d+)$/
              $1.to_f
            else
              raise memory_limit_error("Invalid memory limit format: #{value}")
            end

          # Validate the resolved size before narrowing to Int64 so callers get a
          # clear message instead of a degenerate batch size (0 -> batch of 1) or
          # a raw "Arithmetic overflow" from `.to_i64` on an enormous value.
          if bytes < 1
            raise memory_limit_error("Invalid memory limit: #{value}. Must be a positive size")
          elsif bytes >= Int64::MAX.to_f
            raise memory_limit_error("Memory limit too large: #{value}. Maximum is #{Int64::MAX} bytes (~8 EiB)")
          end

          bytes.to_i64
        end

        # Classified so a bad `--memory-limit` exits like every other usage
        # error (HWARO_E_USAGE / exit 2, JSON envelope under --json) instead
        # of surfacing as a bare `Error: …` with exit 1. Mirrors the handling
        # `CLI.register_jobs` gives `--jobs`.
        private def memory_limit_error(message : String) : Hwaro::HwaroError
          Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: message,
            hint: "Pass a positive size such as --memory-limit 2G, 512M, or 256K. Omit it to build without a memory cap.",
          )
        end
      end
    end
  end
end
