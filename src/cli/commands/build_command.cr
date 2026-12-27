require "json"
require "option_parser"
require "../metadata"
require "../../config/options/build_options"
require "../../core/build/builder"
require "../../content/hooks"
require "../../utils/errors"
require "../../utils/logger"

module Hwaro
  module CLI
    module Commands
      class BuildCommand
        # Single source of truth for command metadata
        NAME               = "build"
        DESCRIPTION        = "Build the project"
        POSITIONAL_ARGS    = [] of String
        POSITIONAL_CHOICES = [] of String

        # Flags defined here are used both for OptionParser and completion generation
        FLAGS = [
          # Path & URL
          INPUT_DIR_FLAG,
          FlagInfo.new(short: "-o", long: "--output", description: "Output directory (default: public)", takes_value: true, value_hint: "DIR"),
          BASE_URL_FLAG,
          ENV_FLAG,

          # Content filtering
          DRAFTS_FLAG,
          INCLUDE_EXPIRED_FLAG,
          INCLUDE_FUTURE_FLAG,
          PUBLICATION_AT_FLAG,

          # Build behavior
          MINIFY_FLAG,
          FlagInfo.new(short: nil, long: "--no-parallel", description: "Disable parallel file processing"),
          JOBS_FLAG,
          FlagInfo.new(short: nil, long: "--explain-cache", description: "Show why cached builds re-render pages"),
          FlagInfo.new(short: nil, long: "--cache", description: "Enable build caching (skip unchanged files)"),
          FlagInfo.new(short: nil, long: "--full", description: "Force a complete rebuild (ignore cache)"),
          FlagInfo.new(short: nil, long: "--stream", description: "Enable streaming build to reduce memory usage"),
          FlagInfo.new(short: nil, long: "--memory-limit", description: "Memory limit for streaming build (e.g. 2G, 512M)", takes_value: true, value_hint: "SIZE"),

          # Skip options
          FlagInfo.new(short: nil, long: "--skip-highlighting", description: "Disable syntax highlighting"),
          SKIP_OG_IMAGE_FLAG,
          SKIP_IMAGE_PROCESSING_FLAG,
          SKIP_CACHE_BUSTING_FLAG,

          # Debug & output
          VERBOSE_FLAG,
          QUIET_FLAG,
          PROFILE_FLAG,
          DEBUG_FLAG,
          JSON_FLAG,
          HELP_FLAG,
        ]

        def self.metadata : CommandInfo
          CommandInfo.new(
            name: NAME,
            description: DESCRIPTION,
            flags: FLAGS,
            positional_args: POSITIONAL_ARGS,
            positional_choices: POSITIONAL_CHOICES
          )
        end

        def run(args : Array(String))
          options, input_dir, json_output = parse_options(args)

          # --json implies quiet so only the final JSON document reaches stdout.
          Runner.enable_json_mode! if json_output

          if dir = input_dir
            unless Dir.exists?(dir)
              err = Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_IO,
                message: "Input directory does not exist: #{dir}",
              )
              Runner.exit_with_error_payload(err) if json_output
              Logger.error "Error [#{err.code}]: #{err.message}"
              exit(err.exit_code)
            end

            # Only resolve output_dir to absolute path when -o was explicitly
            # specified, so it stays relative to the original CWD.
            # The default "public" should remain relative to the input directory.
            if options.output_dir_explicit && !Path[options.output_dir].absolute?
              options.output_dir = File.expand_path(options.output_dir)
            end

            Dir.cd(dir)
          end

          builder = Core::Build::Builder.new(release_unused_content: true)
          Core::Build::ParallelHelper.wake_idle_threads = true

          # Set logger level based on verbose option
          if options.verbose
            Logger.level = Logger::Level::Debug
          end

          # Register content hooks with lifecycle
          Content::Hooks.all.each do |hookable|
            builder.register(hookable)
          end

          publication_timestamp = options.publication_timestamp
          Logger.info "Publication preview at #{publication_timestamp}" if publication_timestamp

          start = Time.instant
          begin
            unless builder.run(options)
              # The build aborted without raising (pre-hook failure or a
              # phase abort from a non-classified exception). It used to
              # slip through as exit 0 / `"status": "ok"` — fail loud with
              # the same envelope classified errors get.
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_INTERNAL,
                message: "Build failed — see the log above for the failing phase or hook.",
              )
            end
          rescue ex : Hwaro::HwaroError
            # Classified errors (config, template, content, …) are raised at
            # their source sites now, so we just forward the payload / rethrow.
            if json_output
              Runner.exit_with_error_payload(ex)
            else
              raise ex
            end
          rescue ex
            # Unclassified failures keep the legacy `Error: <message>` text
            # form and exit 1. JSON mode still emits a minimal error envelope.
            if json_output
              puts({"status" => "error", "error" => {"message" => ex.message || "build failed"}}.to_json)
              exit(1)
            else
              raise ex
            end
          end

          if (cache = builder.cache) && (reasons = cache.rebuild_reasons)
            changes = cache.page_template_changes
            pages = reasons.to_a.sort_by!(&.first).map do |path, reason|
              page = {path: path, reason: reason}
              files = changes.try(&.[path]?)
              files ? page.merge({changed_templates: files}) : page
            end
            counts = pages.tally_by { |page| page[:reason] }
            explanation = {global_reason: cache.invalidation_reason, counts: counts, pages: pages}
            if cache.invalidation_reason == "templates_changed" && (changed = cache.changed_templates)
              global_files = changed.values.uniq!.sort!
              explanation = explanation.merge({changed_templates: global_files})
            end
            unless json_output
              Logger.section("cache", "#{pages.size} selected for rebuild")
              if global = explanation[:global_reason]
                Logger.item("Global invalidation · #{global}")
                global_files.try &.each { |file| Logger.item(Utils::TextUtils.strip_control(file), indent: 4) }
              end
              counts.each { |reason, count| Logger.item("#{reason} · #{count}") }
              pages.each do |page|
                path = page[:path].gsub { |c| c.control? ? "" : c }
                Logger.item("#{path} · #{page[:reason]}", glyph: :arrow)
                page[:changed_templates]?.try &.each { |file| Logger.item(Utils::TextUtils.strip_control(file), indent: 4) }
              end
            end
          end

          if json_output
            ctx = builder.context
            stats = ctx.try(&.stats)
            duration_ms = if stats && stats.elapsed > 0
                            stats.elapsed.round(2)
                          else
                            (Time.instant - start).total_milliseconds.round(2)
                          end
            # `pages_not_published` is ADDED, never a repurposing: every
            # pre-existing key keeps its name, position and meaning.
            payload = {
              "status"              => "ok",
              "pages_generated"     => stats.try(&.pages_rendered) || 0,
              "duration_ms"         => duration_ms,
              "cache_hits"          => stats.try(&.cache_hits) || 0,
              "raw_files_processed" => stats.try(&.raw_files_processed) || 0,
              "pages_not_published" => stats.try(&.pages_unpublished) || 0,
            }
            payload["publication_at"] = publication_timestamp if publication_timestamp
            puts(explanation ? payload.merge({"cache_explanation" => explanation}).to_json : payload.to_json)
          end
        end

        def parse_options(args : Array(String)) : {Config::Options::BuildOptions, String?, Bool}
          # Path & URL
          input_dir = nil.as(String?)
          output_dir = "public"
          output_dir_explicit = false
          base_url = nil.as(String?)
          env_name = ENV["HWARO_ENV"]?.presence

          # Content filtering
          drafts = false
          include_expired = false
          include_future = false
          publication_at : Time? = nil

          # Build behavior
          minify = false
          parallel = true
          workers = 0
          cache = false
          explain_cache = false
          full = false
          stream = false
          memory_limit = ENV["HWARO_MEMORYLIMIT"]?.presence

          # Skip options
          highlight = true
          skip_og_image = false
          skip_image_processing = false
          cache_busting = true

          # Debug & output
          verbose = false
          profile = false
          debug = false
          json_output = false

          OptionParser.parse(args) do |parser|
            parser.banner = "Usage: hwaro build [options]"

            # Path & URL
            CLI.register_flag(parser, INPUT_DIR_FLAG) { |v| input_dir = v }
            parser.on("-o DIR", "--output DIR", "Output directory (default: public)") { |dir| output_dir = dir; output_dir_explicit = true }
            CLI.register_base_url(parser) { |v| base_url = v }
            CLI.register_flag(parser, ENV_FLAG) { |v| env_name = v }

            # Content filtering
            CLI.register_flag(parser, DRAFTS_FLAG) { |_| drafts = true }
            CLI.register_flag(parser, INCLUDE_EXPIRED_FLAG) { |_| include_expired = true }
            CLI.register_flag(parser, INCLUDE_FUTURE_FLAG) { |_| include_future = true }
            CLI.register_flag(parser, PUBLICATION_AT_FLAG) { |value| publication_at = CLI.publication_at_flag!(value) }

            # Build behavior
            CLI.register_flag(parser, MINIFY_FLAG) { |_| minify = true }
            parser.on("--no-parallel", "Disable parallel file processing") { parallel = false }
            CLI.register_jobs(parser) { |n| workers = n }
            parser.on("--explain-cache", "Show why cached builds re-render pages") { explain_cache = true }
            parser.on("--cache", "Enable build caching (skip unchanged files)") { cache = true }
            parser.on("--full", "Force a complete rebuild (ignore cache)") { full = true }
            parser.on("--stream", "Enable streaming build to reduce memory usage") { stream = true }
            parser.on("--memory-limit SIZE", "Memory limit for streaming build (e.g. 2G, 512M)") { |size| memory_limit = CLI.utf8_flag!("--memory-limit", size) }

            # Skip options
            parser.on("--skip-highlighting", "Disable syntax highlighting") { highlight = false }
            CLI.register_flag(parser, SKIP_OG_IMAGE_FLAG) { |_| skip_og_image = true }
            CLI.register_flag(parser, SKIP_IMAGE_PROCESSING_FLAG) { |_| skip_image_processing = true }
            CLI.register_flag(parser, SKIP_CACHE_BUSTING_FLAG) { |_| cache_busting = false }

            # Debug & output
            CLI.register_flag(parser, VERBOSE_FLAG) { |_| verbose = true }
            CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
            CLI.register_flag(parser, PROFILE_FLAG) { |_| profile = true }
            CLI.register_flag(parser, DEBUG_FLAG) { |_| debug = true }
            CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
            CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
            # `hwaro build` takes no positional arguments. Without this the
            # parser dropped them silently, so `hwaro build mysite` (the shape
            # other generators accept) and `hwaro build content/post.md` both
            # built the current directory and exited 0 — the user's argument
            # having no effect and no diagnostic. Mirrors the `hwaro tool *`
            # subcommands.
            parser.unknown_args do |before_dash, after_dash|
              CLI.reject_unknown_flag!(before_dash)
              unknown = before_dash + after_dash
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: "unexpected extra argument(s): '#{unknown.join("', '")}'",
                hint: "hwaro build accepts options only; use -i/--input DIR to build another directory.",
              ) unless unknown.empty?
            end
          end

          # `--no-parallel` renders on a single fiber, so a worker count has
          # nothing to size — surface the conflict instead of silently
          # ignoring `--jobs` (the flags aren't contradictory enough to make
          # this a usage error; the build proceeds single-threaded).
          if !parallel && workers > 0
            Logger.warn "--jobs #{workers} is ignored because --no-parallel disables parallel rendering."
          end

          build_options = Config::Options::BuildOptions.new(
            output_dir: output_dir,
            base_url: base_url,
            drafts: drafts,
            include_expired: include_expired,
            include_future: include_future,
            publication_at: publication_at,
            minify: minify,
            parallel: parallel,
            workers: workers,
            cache: cache,
            explain_cache: explain_cache,
            full: full,
            highlight: highlight,
            verbose: verbose,
            profile: profile,
            debug: debug,
            cache_busting: cache_busting,
            stream: stream,
            memory_limit: memory_limit,
            env: env_name,
            skip_og_image: skip_og_image,
            skip_image_processing: skip_image_processing,
          )
          # Carried on the struct rather than alongside it: the Builder needs it
          # to decide whether `[build] output_dir` may override the flag.
          build_options.output_dir_explicit = output_dir_explicit
          {build_options, input_dir, json_output}
        end
      end
    end
  end
end
