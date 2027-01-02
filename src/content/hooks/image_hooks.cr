# Image processing hooks for build lifecycle
#
# Processes images during the Write phase, generating resized variants
# for configured widths. The resized image map is exposed to the
# `resize_image()` template function.
#
# Performance:
# - Each source image is decoded only once (resize_and_lqip)
# - Images are processed in parallel using fibers

require "../../core/lifecycle"
require "../processors/image_processor"
require "./image_variant_stamps"
require "../../utils/digest_utils"

module Hwaro
  module Content
    module Hooks
      class ImageHooks
        include Core::Lifecycle::Hookable

        # Class-level map: original_url => { width => resized_url }
        @@resize_map = {} of String => Hash(Int32, String)
        @@resize_map_mutex = Mutex.new

        # Class-level map: original_url => { "lqip" => data_uri, "dominant_color" => hex }
        @@lqip_map = {} of String => Hash(String, String)
        @@lqip_map_mutex = Mutex.new

        # Class-level map: original_url => source image file the variants are
        # cut from. Guarded by @@resize_map_mutex and replaced with it. Lets
        # `resize_image()` report which file a page's output depends on, so a
        # `--cache` build notices when that image is replaced (see
        # `TemplateEngine.record_render_read`).
        @@source_map = {} of String => String
        # Extra output formats (`[image_processing] formats`): format =>
        # original_url => { width => variant_url }. Guarded by
        # @@resize_map_mutex and replaced with @@resize_map.
        @@format_maps = {} of String => Hash(String, Hash(Int32, String))
        # Whether the last `image:resize` run processed images at all. When it
        # did not (`enabled = false`, no widths, `--skip-image-processing`),
        # `resize_image()` returns the URL it was given whatever the bytes,
        # so the source is not a render input. Guarded by @@resize_map_mutex.
        @@processing_active = false

        # Render-time image lookups, reset by every `image:resize` run whether
        # or not resizing is enabled: intrinsic sizes for content `<img>`
        # (`[image_processing] dimensions`) and the `fill`/`crop` variants
        # `resize_image(op=…)` writes while pages render. One lock for all of
        # it, held across a fill/crop decode. Render is fiber-parallel.
        @@lookup_mutex = Mutex.new
        @@lookup_pages = [] of Models::Page
        @@lookup_config : Models::Config? = nil
        @@bundle_sources : Hash(String, String)? = nil
        # Draft / future / expired bundle directories: their files publish
        # nothing, so they back no size and no variant either.
        @@withheld_dirs = Set(String).new
        # Source path => {mtime, byte size, intrinsic size}; a stale stamp is
        # re-read, so a serve pass that re-renders after an image swap prints
        # the new size.
        @@intrinsic_sizes = {} of String => {Time, Int64, {Int32, Int32}?}
        # Original URL => {`authored_variant_paths`, the render-reads
        # generation they were last handed out in}, for this build.
        @@authored_variant_paths = {} of String => {Array(String), UInt64}
        # Every image whose size or bytes a render printed, for the serve
        # watcher: a copy-only change to one of them must re-render (see
        # `render_image_source_changed?`). Kept for the whole process — a
        # cached page that skipped this build's render still prints them.
        @@render_image_sources = Set(String).new
        # Variant output path => {source mtime, written size} (nil = failed).
        @@op_variants = {} of String => {Time, {Int32, Int32}?}
        # nil under `--skip-image-processing` or outside a build: resize_image
        # then hands back the original URL for every op.
        @@op_output_dir : String? = nil
        @@op_quality = 85
        @@op_builder : Core::Build::Builder? = nil

        # Max number of concurrent image processing fibers
        CONCURRENCY = 8

        def register_hooks(manager : Core::Lifecycle::Manager)
          # Run before Render so the resize map is populated when templates
          # call resize_image(). Source images live in content/ and static/
          # which are available at this point.
          manager.on(Core::Lifecycle::HookPoint::BeforeRender, priority: 20, name: "image:resize") do |ctx|
            self.class.reset_render_lookups(ctx)
            # Serve already keeps its own live map across partial passes.
            cache = ctx.builder.try(&.cache) if ctx.options.cache && !ctx.options.serve_mode
            placeholders = PlaceholderCache.new(cache.image_placeholders) if cache && ctx.config.try(&.image_processing.lqip_enabled)
            process_images(ctx, placeholders)
            entries = placeholders.try(&.entries)
            cache.try &.record_image_placeholders(entries && !entries.empty? ? entries : nil)
            Core::Lifecycle::HookResult::Continue
          end
        end

        # Read-only access to the resize map for the render phase. The map is
        # populated once by the BeforeRender `image:resize` hook and is never
        # mutated during rendering, so render workers can read it directly
        # instead of paying a full `.dup` of the (potentially large, site-wide)
        # map per image-bearing page and serializing on the mutex. Concurrent
        # reads of the unmutated Hash under -Dpreview_mt are safe.
        def self.resize_map_readonly : Hash(String, Hash(Int32, String))
          @@resize_map_mutex.synchronize { @@resize_map }
        end

        # The `format` variants by original URL, read-only like
        # `resize_map_readonly`; nil when none were generated.
        def self.format_map_readonly(format : String) : Hash(String, Hash(Int32, String))?
          @@resize_map_mutex.synchronize { @@format_maps[format]? }
        end

        # Source file behind `url` as of the last `image:resize` run, or nil
        # when no image job covered it.
        def self.processing_active? : Bool
          @@resize_map_mutex.synchronize { @@processing_active }
        end

        def self.source_path_for(url : String) : String?
          @@resize_map_mutex.synchronize { @@source_map[url]? }
        end

        def self.find_lqip(url : String) : Hash(String, String)?
          @@lqip_map_mutex.synchronize { @@lqip_map[url]?.try(&.dup) }
        end

        # The chosen variant as `{actual_width, url}`.
        #
        # The width matters to the caller, not just the URL: no variant is
        # ever upscaled, so a 900px source asked for 1024 resolves to the
        # 900px file. `resize_image()` reported the REQUESTED width, which is
        # what a template writes into `<img width=…>` — a number the browser
        # then uses to lay out an image that is a different size.
        def self.find_closest_variant(url : String, width : Int32, format : String? = nil) : {Int32, String}?
          @@resize_map_mutex.synchronize do
            widths_map = format ? @@format_maps[format]?.try(&.[url]?) : @@resize_map[url]?
            return unless widths_map
            if exact = widths_map[width]?
              return {width, exact}
            end

            # The smallest width >= requested, else the largest available
            best_key = widths_map.keys.select { |w| w >= width }.min? || widths_map.keys.max?
            best_key ? {best_key, widths_map[best_key]} : nil
          end
        end

        # A serve pass that skips the BeforeRender hooks (a template-only
        # re-render) is still a new build for the op-variant memo: the sweep
        # that ended the previous pass may have deleted a variant it names,
        # and a memo hit never writes the file again.
        def self.forget_op_variants : Nil
          @@lookup_mutex.synchronize { @@op_variants.clear }
        end

        def self.reset_render_lookups(ctx : Core::Lifecycle::BuildContext) : Nil
          @@lookup_mutex.synchronize do
            @@lookup_pages = ctx.all_pages
            @@lookup_config = ctx.config
            @@bundle_sources = nil
            @@intrinsic_sizes.clear
            @@authored_variant_paths.clear
            @@op_variants.clear
            config = ctx.config
            @@op_output_dir = ctx.options.skip_image_processing || config.nil? ? nil : ctx.output_dir
            @@op_quality = config.try(&.image_processing.quality) || 85
            @@op_builder = ctx.builder
            @@withheld_dirs = ctx.builder.try(&.withheld_bundle_dirs) || Set(String).new
          end
        end

        # Did any of `paths` (project-relative) back a size or a variant a
        # render printed? The serve watcher escalates such a change to a
        # rebuild, like a `load_data()` source.
        def self.render_image_source_changed?(paths : Array(String)) : Bool
          @@lookup_mutex.synchronize do
            return false if @@render_image_sources.empty?
            paths.any? { |path| @@render_image_sources.includes?(Path.posix(path).normalize.to_s) }
          end
        end

        # The file behind a site-absolute `url` that a render just printed
        # image-derived data from (a srcset, an LQIP, a dominant colour): the
        # resize job's source, else the `static/` location an image that does
        # not exist yet would appear at. Also registers it with the serve
        # watcher (see `render_image_source_changed?`). Yields every path the
        # caller records as a `--cache` render input: the source, then the
        # files that would publish under one of its variant names
        # (`authored_variant_paths`).
        def self.watch_render_source(url : String, & : String ->) : Nil
          return if url.includes?('\0')
          job_source = source_path_for(url)
          source = job_source || File.join("static", url)
          @@lookup_mutex.synchronize { @@render_image_sources << Path.posix(source).normalize.to_s }
          yield source
          return unless job_source
          authored_variant_paths(url, job_source).try &.each { |path| yield path }
        end

        # Where a file the site publishes itself under one of `url`'s variant
        # names (`hero_200w.webp`) would live: beside the source and under
        # static/. Such a file suppresses that variant (see `authored_for` in
        # process_images), so its appearing or vanishing changes the printed
        # srcset: recorded as reads, an absent path digests as "<absent>".
        #
        # The render reads are one set for the whole build, so the list is
        # handed out once per record (`TemplateEngine.render_reads_generation`)
        # and nil after that: re-recording it for every page that prints the
        # image (the summary pass runs on every build, cached or not) cost a
        # warm build that rendered nothing ~200ms on 3000 pages.
        private def self.authored_variant_paths(url : String, source : String) : Array(String)?
          generation = Processors::TemplateEngine.render_reads_generation
          config = @@lookup_mutex.synchronize do
            if memo = @@authored_variant_paths[url]?
              return if memo[1] == generation
              @@authored_variant_paths[url] = {memo[0], generation}
              return memo[0]
            end
            @@lookup_config
          end
          return unless config
          ip = config.image_processing
          widths = ip.widths.dup
          # A width over the source's (its displayed width, EXIF-aware) is
          # clamped to it.
          if (widest = widths.max?) && (source_width = intrinsic_size(source).try(&.[0])) && source_width < widest
            widths << source_width
          end
          ext = File.extname(source)
          stem = File.basename(source, ext)
          exts = [ext.downcase] + ip.formats.map { |format| ".#{format}" }
          dirs = [File.dirname(source), File.join("static", File.dirname(url))].uniq!
          paths = widths.uniq!.flat_map do |width|
            exts.flat_map { |variant_ext| dirs.map { |dir| File.join(dir, "#{stem}_#{width}w#{variant_ext}") } }
          end
          @@lookup_mutex.synchronize do
            # Another fiber computed and handed it out meanwhile.
            return if @@authored_variant_paths[url]?.try(&.[1]) == generation
            @@authored_variant_paths[url] = {paths, generation}
          end
          paths
        end

        # Source file published at the site-absolute, decoded `url` (no
        # base_path), or nil: a page-bundle asset, a `[content.files]` copy,
        # then a `static/` file — the order the resize jobs claim URLs in.
        # `config` defaults to the running build's.
        def self.resolve_source(url : String, config : Models::Config? = nil) : String?
          return if url.includes?('\0') # a `%00` in a decoded src: no such file
          url = Path.posix(url).normalize.to_s
          if source = source_path_for(url) || bundle_source_for(url)
            return source
          end
          config ||= @@lookup_mutex.synchronize { @@lookup_config }
          return unless config
          relative = url.lchop('/')
          return if relative.empty?
          content = File.join("content", relative)
          if config.content_files.enabled? && config.content_files.publish?(relative) &&
             File.file?(content) && safe_source_path?(content, "content") && !withheld_content?(relative)
            return content
          end
          static = File.join("static", relative)
          static if File.file?(static) && !config.static.excluded?(relative) && safe_source_path?(static, "static")
        rescue File::Error
          # `File.file?` raises for a path it cannot stat (a symlink loop,
          # an unreadable directory). The static copy skips such a file with
          # a warning; it is not a source either, so no page fails on it.
          nil
        end

        private def self.bundle_source_for(url : String) : String?
          @@lookup_mutex.synchronize do
            map = @@bundle_sources ||= begin
              sources = {} of String => String
              # Same URL derivation as collect_page_asset_jobs.
              @@lookup_pages.each do |page|
                next if page.assets.empty?
                bundle_dir = File.dirname(page.path)
                page.assets.each do |asset|
                  relative = Utils::PathUtils.nfc(Utils::PathUtils.relative_file_path(asset, bundle_dir))
                  sources[("/" + page.url.lchop("/") + relative)] ||= File.join("content", asset)
                end
              end
              sources
            end
            source = map[url]?
            source if source && File.file?(source) && safe_source_path?(source, "content")
          end
        end

        private def self.withheld_content?(relative : String) : Bool
          builder, withheld = @@lookup_mutex.synchronize { {@@op_builder, @@withheld_dirs} }
          !!builder.try(&.withheld_content_file?(relative, withheld))
        end

        # Intrinsic {width, height} of `source`, read from its header once
        # per version of the file.
        def self.intrinsic_size(source : String) : {Int32, Int32}?
          info = File.info?(source)
          return unless info
          @@lookup_mutex.synchronize do
            @@render_image_sources << Path.posix(source).normalize.to_s
            if (memo = @@intrinsic_sizes[source]?) && memo[0] == info.modification_time && memo[1] == info.size
              return memo[2]
            end
            size = Processors::ImageProcessor.dimensions(source)
            @@intrinsic_sizes[source] = {info.modification_time, info.size, size}
            size
          end
        end

        # The `fill`/`crop` variant of `url` (backed by `source`) as
        # `{variant_url, width, height}`, written into the output directory
        # on first use and reused while it is newer than the source. The name
        # carries size, op and anchor (`photo_400x300_fill_center.jpg`), so no
        # two requests share a file. The file is claimed for the build and,
        # when `page_path` names the rendering page, recorded as that page's
        # derived output so a warm `--cache` build that skips the page keeps
        # it. nil when ops are off for this build or the variant can't be made.
        def self.op_variant(url : String, source : String, width : Int32, height : Int32,
                            op : String, anchor : String, page_path : String?, format : String? = nil) : {String, Int32, Int32}?
          return unless Processors::ImageProcessor.image?(source)
          ext = File.extname(url)
          name = "#{File.basename(url, ext)}_#{width}x#{height}_#{op}_#{anchor}#{format ? ".#{format}" : ext}"
          dir = File.dirname(url)
          variant_url = dir == "/" ? "/#{name}" : "#{dir}/#{name}"
          source_mtime = File.info(source).modification_time

          # Memo hit: this build already wrote (or reused) the variant.
          dest = @@lookup_mutex.synchronize do
            @@render_image_sources << Path.posix(source).normalize.to_s
            output_dir = @@op_output_dir
            return unless output_dir
            path = File.join(output_dir, variant_url.lchop('/'))
            return unless safe_dest_path?(path, File.expand_path(output_dir))
            memo = @@op_variants[path]?
            return claim_op_variant(path, variant_url, memo[1], page_path) if memo && memo[0] == source_mtime
            path
          end

          # An authored file publishing at the variant's own URL (a static
          # copy) is not this build's output: never reuse it as the variant.
          # Resolved outside the lock — resolve_source takes it itself.
          authored = !resolve_source(variant_url).nil?

          @@lookup_mutex.synchronize do
            memo = @@op_variants[dest]?
            size = if memo && memo[0] == source_mtime
                     memo[1]
                   else
                     dest_info = File.info?(dest)
                     # Cut from this very source (exact mtime + size) with
                     # these encode settings — see ImageVariantStamps — and
                     # written safely after the source's timestamp tick
                     # (racy-git, Cache.stable_mtime?): a same-tick rewrite of
                     # the source keeps `dest >= source`.
                     stamp = ImageVariantStamps.fingerprint(source, "q#{@@op_quality}")
                     fresh = !authored && stamp && dest_info && dest_info.file? && dest_info.size > 0 &&
                             ImageVariantStamps.fresh?(dest, stamp) &&
                             Core::Build::Cache.stable_mtime?(source_mtime.to_unix_ms, dest_info.modification_time.to_unix_ms)
                     made = (Processors::ImageProcessor.dimensions(dest) if fresh) ||
                            Processors::ImageProcessor.transform(source, dest, width, height, op, anchor, @@op_quality)
                     ImageVariantStamps.record(dest, stamp) if made && stamp
                     @@op_variants[dest] = {source_mtime, made}
                     made
                   end
            claim_op_variant(dest, variant_url, size, page_path)
          end
        rescue ex : File::Error | IO::Error
          Logger.debug "resize_image variant failed for #{source}: #{ex.message}"
          nil
        end

        # Claim a made variant for this build and the rendering page, and
        # shape the result. Caller holds @@lookup_mutex.
        private def self.claim_op_variant(dest : String, variant_url : String, size : {Int32, Int32}?, page_path : String?) : {String, Int32, Int32}?
          return unless size
          if builder = @@op_builder
            builder.claim_generated_output(dest)
            builder.record_page_derived_output(page_path, dest) if page_path
          end
          {variant_url, size[0], size[1]}
        end

        # Describes a single image to be resized
        private record ImageJob,
          source_path : String,
          dest_dir : String,
          original_url : String,
          url_prefix : String

        # A run that processes nothing must not leave the previous run's
        # variants behind: in a long-lived process (`serve`) `resize_image()`
        # kept returning URLs, LQIPs and colours for files no longer written
        # after processing was switched off or the last image was removed.
        private def clear_resize_maps : Nil
          @@resize_map_mutex.synchronize do
            @@resize_map = {} of String => Hash(Int32, String)
            @@source_map = {} of String => String
            @@format_maps = {} of String => Hash(String, Hash(Int32, String))
          end
          @@lqip_map_mutex.synchronize { @@lqip_map = {} of String => Hash(String, String) }
        end

        # A new CLI process has no in-memory LQIPs. Decoding an existing
        # JPEG variant would give different pixels from the ones used to
        # make its placeholder. Keep the original result in the build cache
        # and verify the source, the full variant set and the result together.
        private class PlaceholderCache
          alias Entry = Core::Build::ImagePlaceholder

          getter entries = {} of String => Entry
          @sources = {} of String => String

          def initialize(@previous : Hash(String, Entry)?)
          end

          # Capture before decoding so a source edited during the resize
          # cannot associate the old pixels with the new file's digest.
          def capture(job : ImageJob, settings : String) : Nil
            if hash = Utils::DigestUtils.sri_file(job.source_path)
              @sources[job.original_url] = "#{settings}:r#{ImageVariantStamps::ENCODER_REVISION}:#{hash}"
            end
          end

          def restore(job : ImageJob, widths, formats) : Hash(String, String)?
            return unless entry = @previous.try(&.[job.original_url]?)
            return unless entry.uri.matches?(/\Adata:image\/jpeg;base64,[A-Za-z0-9+\/]++={0,2}\z/)
            return unless entry.color.matches?(/\A#[0-9a-f]{6}\z/)
            return unless entry.digest == digest(job, widths, formats, entry.uri, entry.color)
            @entries[job.original_url] = entry
            {"lqip" => entry.uri, "dominant_color" => entry.color}
          end

          def record(job : ImageJob, widths, formats, data : Hash(String, String)) : Nil
            uri = data["lqip"]
            color = data["dominant_color"]
            # Keep unusually tall thumbnails from bloating the build cache.
            return if widths.empty? || uri.bytesize > 16 * 1024
            if hash = digest(job, widths, formats, uri, color)
              @entries[job.original_url] = Entry.new(uri, color, hash)
            end
          end

          # reusable_widths already checked the encoder settings, stamps and
          # mtimes. Hash the bytes as well: without a live placeholder map a
          # build used to rewrite even a non-empty but damaged variant.
          private def digest(job : ImageJob, widths, formats, uri : String, color : String) : String?
            return unless source = @sources[job.original_url]?
            digest = OpenSSL::Digest.new("SHA256")
            Utils::DigestUtils.update_length_prefixed(digest, source)
            Utils::DigestUtils.update_length_prefixed(digest, uri)
            Utils::DigestUtils.update_length_prefixed(digest, color)
            names = widths.values + formats.values.flat_map(&.values)
            names.map! { |name| File.basename(name) }.sort!.each do |name|
              path = File.join(job.dest_dir, name)
              return if File.symlink?(path)
              return unless hash = Utils::DigestUtils.sri_file(path)
              Utils::DigestUtils.update_length_prefixed(digest, name)
              Utils::DigestUtils.update_length_prefixed(digest, hash)
            end
            digest.hexfinal
          end
        end

        private def process_images(ctx : Core::Lifecycle::BuildContext, placeholders : PlaceholderCache?)
          @@resize_map_mutex.synchronize { @@processing_active = false }
          config = ctx.config
          return unless config
          if ctx.options.skip_image_processing
            Logger.debug "  Skipping image processing (--skip-image-processing)"
            return clear_resize_maps
          end
          return clear_resize_maps unless config.image_processing.enabled
          return clear_resize_maps if config.image_processing.widths.empty?
          @@resize_map_mutex.synchronize { @@processing_active = true }

          start = ctx.profiler ? Time.instant : nil

          widths = config.image_processing.widths
          quality = config.image_processing.quality
          lqip_enabled = config.image_processing.lqip_enabled
          lqip_width = lqip_enabled ? config.image_processing.lqip_width : 0
          lqip_quality = config.image_processing.lqip_quality
          formats = config.image_processing.formats
          output_dir = ctx.output_dir
          resolved_output = File.expand_path(output_dir)

          # Phase 1: Collect all image jobs (fast, single-threaded)
          #
          # Under `--fast-start`, only collect page-asset jobs for the
          # priority subset and skip the (potentially thousands of) static
          # and content-file globs entirely on the cold pass. The deferred
          # render pass re-invokes this hook with priority_pages cleared so
          # the full job set runs in the background. The `resize_image()`
          # template helper falls back to the original URL on a cache miss,
          # so priority pages render correctly even if their non-asset
          # image references haven't been resized yet.
          fast_start_priority = ctx.priority_pages
          jobs = [] of ImageJob
          seen = Set(String).new
          collect_page_asset_jobs(ctx, output_dir, resolved_output, jobs, seen, fast_start_priority)
          if fast_start_priority.nil?
            collect_content_file_jobs(config, output_dir, resolved_output, jobs, seen, ctx.builder) if config.content_files.enabled?
            collect_static_jobs(config, output_dir, resolved_output, jobs, seen)
          end

          if jobs.empty?
            # Nothing to resize (the last image was deleted): the previous
            # run's variants are pruned, so their URLs must stop resolving.
            # A `--fast-start` priority pass is partial by design — it keeps
            # what the full pass will fill in.
            clear_resize_maps if fast_start_priority.nil?
            return
          end

          # Phase 2: Split jobs into "already fresh" (reuse from previous
          # rebuild's maps) and "needs work". Snapshot previous maps first
          # so watch-triggered rebuilds don't re-decode unchanged images.
          # Without this, adding one image to a serve session re-processes
          # every image in the project (see issue #389).
          previous_lqip_map = @@lqip_map_mutex.synchronize { @@lqip_map.dup }

          new_map = {} of String => Hash(Int32, String)
          new_lqip_map = {} of String => Hash(String, String)
          new_format_maps = formats.to_h { |format| {format, {} of String => Hash(Int32, String)} }
          job_formats = formats_by_job(jobs, formats)
          jobs_to_process = [] of ImageJob
          reused_count = 0

          # Files the site publishes itself: a generated `<name>_<w>w.<ext>`
          # must never replace one (exports from other tools often ship such
          # names). Keyed by URL directory, then file name.
          authored_names = {} of String => Set(String)
          jobs.each { |job| (authored_names[job.url_prefix] ||= Set(String).new) << File.basename(job.original_url) }
          # Names of another format (`<name>_<w>w.webp`) are not in that set:
          # those are looked up where the site would publish them.
          site_config = config
          authored_for = ->(job : ImageJob) do
            names = authored_names[job.url_prefix]
            ->(name : String) do
              names.includes?(name) ||
              (!Processors::ImageProcessor.image?(name) && !ImageHooks.resolve_source(job.url_prefix + name, site_config).nil?)
            end
          end

          variant_index = VariantIndex.new
          encode_settings = ImageHooks.encode_settings(quality, lqip_width, lqip_quality)
          jobs.each do |job|
            job_fmts = job_formats[job.original_url]
            authored = authored_for.call(job)
            reused_widths = self.class.reusable_widths(job.source_path, job.dest_dir, widths, authored, encode_settings, index: variant_index)
            reused_formats = {} of String => Hash(Int32, String)
            formats_fresh = job_fmts.all? do |format|
              files = self.class.reusable_widths(job.source_path, job.dest_dir, widths, authored, encode_settings, ".#{format}", variant_index) if reused_widths
              reused_formats[format] = files if files
            end
            placeholders.try &.capture(job, encode_settings)
            lqip = if lqip_enabled && reused_widths && formats_fresh
                     if placeholders
                       placeholders.restore(job, reused_widths, reused_formats)
                     else
                       previous_lqip_map[job.original_url]?
                     end
                   end
            if reused_widths && formats_fresh && (!lqip_enabled || lqip)
              width_urls = {} of Int32 => String
              reused_widths.each do |width, filename|
                width_urls[width] = job.url_prefix + filename
              end
              new_map[job.original_url] = width_urls
              reused_formats.each do |format, files|
                new_format_maps[format][job.original_url] = files.transform_values { |filename| job.url_prefix + filename }
              end
              new_lqip_map[job.original_url] = lqip if lqip
              reused_count += 1
            else
              jobs_to_process << job
            end
          end

          source_map = jobs.to_h { |job| {job.original_url, job.source_path} }

          if jobs_to_process.empty?
            @@resize_map_mutex.synchronize do
              @@resize_map = new_map
              @@source_map = source_map
              @@format_maps = new_format_maps
            end
            @@lqip_map_mutex.synchronize { @@lqip_map = new_lqip_map }
            claim_variants(ctx, jobs, new_map, new_format_maps)
            Logger.info "  Reused #{reused_count} cached image result(s)." if reused_count > 0
            return
          end

          # Phase 3: Process the work set in parallel with bounded concurrency.
          # Results (and failures) come back in job order, so the maps and
          # the warnings are the same on every build. resize_one does file
          # I/O (cp, mkdir_p, image writes) that can raise on
          # permissions/disk-full/vanished files: that job is reported and
          # the rest carry on.
          config = Core::Build::ParallelConfig.new(max_workers: CONCURRENCY, wake_idle: ctx.options.parallel)
          results = Core::Build::Parallel(ImageJob, {Hash(Int32, String), Hash(String, String)?, Hash(String, Hash(Int32, String))}).new(config).process(jobs_to_process) do |job, _idx|
            resize_one(job, widths, quality, lqip_width, lqip_quality, authored_for.call(job), job_formats[job.original_url])
          end
          results.each do |result|
            job = jobs_to_process[result.index]
            if (value = result.value) && result.success
              width_map, lqip_data, format_urls = value
              new_map[job.original_url] = width_map unless width_map.empty?
              if lqip_data
                new_lqip_map[job.original_url] = lqip_data
                placeholders.try &.record(job, width_map, format_urls, lqip_data)
              end
              format_urls.each { |format, urls| new_format_maps[format][job.original_url] = urls unless urls.empty? }
            else
              Logger.warn "  Image resize failed for #{job.source_path}: #{result.error}"
            end
          end

          @@resize_map_mutex.synchronize do
            @@resize_map = new_map
            @@source_map = source_map
            @@format_maps = new_format_maps
          end
          @@lqip_map_mutex.synchronize { @@lqip_map = new_lqip_map }
          claim_variants(ctx, jobs, new_map, new_format_maps)
          # Count variants (widths × successful jobs), matching the pre-#389
          # meaning. Counting source images instead would silently halve/third
          # the number users see and make the "Generated N" line less useful
          # for verifying that configured widths actually produced output.
          resized_count = jobs_to_process.sum do |j|
            (new_map[j.original_url]?.try(&.size) || 0) + new_format_maps.sum { |_, map| map[j.original_url]?.try(&.size) || 0 }
          end
          Logger.success "  Generated #{resized_count} resized image(s)." if resized_count > 0
          Logger.info "  Reused #{reused_count} cached image result(s)." if reused_count > 0
          Logger.success "  Generated #{new_lqip_map.size} LQIP placeholder(s)." if new_lqip_map.size > 0

          if (p = ctx.profiler) && start
            elapsed = (Time.instant - start).total_milliseconds
            p.record_asset_generation("image:resize", resized_count, reused_count, elapsed)
          end
        end

        # Claim every `<name>_<width>w.<ext>` variant this build publishes,
        # reused or freshly written (an unclaimed file is pruned on the next
        # build). No cache entry covers them, so without the claim a warm
        # `--cache` build kept them published after image processing was
        # switched off (or `--skip-image-processing` passed), after a width
        # left `widths`, after the source image was deleted, and after a
        # bigger source image changed the width set (`hero_900w.png` stayed
        # beside the new `hero_1024w.png`).
        private def claim_variants(ctx : Core::Lifecycle::BuildContext, jobs : Array(ImageJob), map : Hash(String, Hash(Int32, String)),
                                   format_maps : Hash(String, Hash(String, Hash(Int32, String)))) : Nil
          builder = ctx.builder
          return unless builder
          all_maps = [map] + format_maps.values
          jobs.each do |job|
            all_maps.each do |variants|
              variants[job.original_url]?.try &.each_value do |url|
                builder.claim_generated_output(File.join(job.dest_dir, File.basename(url)))
              end
            end
          end
        end

        # The extra formats each job writes, by original URL. Two sources
        # that differ only in extension (`hero.jpg`, `hero.png`) would write
        # the same `hero_640w.webp` (so would `Hero.jpg` on a case-insensitive
        # filesystem): the source that sorts first keeps the
        # names (whatever order the directory listing came in) and the other
        # gets none, with a warning — never one overwriting the other.
        private def formats_by_job(jobs : Array(ImageJob), formats : Array(String)) : Hash(String, Array(String))
          # Downcased: `Hero.jpg` and `hero.png` write one file on a
          # case-insensitive filesystem, and every platform must agree.
          stem = ->(job : ImageJob) { File.join(job.dest_dir, File.basename(job.source_path, File.extname(job.source_path))).downcase }
          owners = {} of String => ImageJob
          jobs.each do |job|
            current = owners[stem.call(job)]?
            owners[stem.call(job)] = job if current.nil? || job.source_path < current.source_path
          end
          jobs.to_h do |job|
            next {job.original_url, formats} if formats.empty?
            owner = owners[stem.call(job)]
            if owner == job
              {job.original_url, formats}
            else
              Logger.warn "  #{job.source_path}: no #{formats.join("/")} variants, #{owner.source_path} already writes those names"
              {job.original_url, [] of String}
            end
          end
        end

        # All freshness probes run before the parallel writers start. Index
        # each output directory once for that pass, instead of scanning all
        # its siblings for every source and again for each extra format.
        private class VariantIndex
          @dirs = {} of String => Hash({String, String}, Array({Int32, String}))

          def lookup(dir : String, basename : String, ext : String) : Array({Int32, String})?
            files = @dirs[dir] ||= scan(dir)
            files[{basename, ext}]?
          end

          private def scan(dir : String)
            files = {} of {String, String} => Array({Int32, String})
            Dir.each_child(dir) do |name|
              next unless match = /\A(.*)_(\d+)w(\.[^.]+)\z/m.match(name)
              # Ignore stray widths outside Int32, and preserve directory
              # order when two spellings represent the same width.
              next unless width = match[2].to_i?
              (files[{match[1], match[3]}] ||= [] of {Int32, String}) << {width, name}
            end
            files
          end
        end

        # Returns a `width => filename` map when every expected destination
        # file already exists on disk with an mtime at least as new as the
        # source (i.e. decoding/resizing would produce bit-identical output).
        # Returns nil when any destination is missing, stale, or empty —
        # caller then processes the image normally. Empty is checked so a
        # killed serve mid-write doesn't leave a zero-byte file that would
        # pass an mtime check and get served as a broken image.
        #
        # Caller must also verify LQIP cache separately; LQIP can't be
        # reconstructed from disk bytes.
        def self.reusable_widths(
          source_path : String,
          dest_dir : String,
          widths : Array(Int32),
          authored : Proc(String, Bool)? = nil,
          encode_settings : String? = nil,
          variant_ext : String? = nil,
          index : VariantIndex = VariantIndex.new,
        ) : Hash(Int32, String)?
          return unless File.exists?(source_path)
          return unless Dir.exists?(dest_dir)
          source_mtime = File.info(source_path).modification_time

          # Variants are written with a lowercased extension
          # (ImageProcessor), so `B.JPG` must look for `B_320w.jpg`.
          # `variant_ext` checks another format's set (`.webp`) instead.
          ext = File.extname(source_path)
          basename = Utils::PathUtils.nfc(File.basename(source_path, ext))
          ext = variant_ext || ext.downcase

          # resize_and_lqip clamps any requested width larger than the source to
          # the source's true width (writing a single `_<src_w>w` variant), so a
          # `_<width>w` file does NOT exist for every configured width. Read the
          # variants that ARE on disk, then require the set to match exactly
          # what the CURRENT config would produce — otherwise the config
          # changed and we reprocess.
          return unless candidates = index.lookup(dest_dir, basename, ext)
          on_disk = {} of Int32 => String
          candidates.each do |width, name|
            # A file the site publishes itself is never a generated variant.
            on_disk[width] = name unless authored.try(&.call(name))
          end
          return if on_disk.empty?

          # The clamp ceiling must come from the SOURCE image's intrinsic
          # width. Inferring it from the largest on-disk variant silently
          # ignored a newly configured larger width: variants from the old
          # config "satisfied" the new one after clamping to the stale
          # inferred ceiling, so e.g. adding 1024 to `widths = [320]` never
          # generated the 1024 variant on warm builds. The old inference
          # stays as the fallback for headers we can't read.
          size = Processors::ImageProcessor.dimensions(source_path)
          src_w = size.try(&.[0]) || on_disk.keys.max
          expected = widths.map { |w| Math.min(w, src_w) }.uniq!
          expected.reject! { |w| authored.try(&.call("#{basename}_#{w}w#{ext}")) }
          # A WebP canvas tops out at 16383px: wider or taller variants are
          # never written, so they are not missing either.
          if ext == ".webp" && size
            expected.reject! { |w| w > Processors::WebpEncoder::MAX_DIMENSION || size[1] * w / size[0] > Processors::WebpEncoder::MAX_DIMENSION }
          end
          return unless expected.sort == on_disk.keys.sort!

          # With `encode_settings`, a variant is only reusable when it was
          # cut from this exact source version with these settings.
          stamp = encode_settings && ImageVariantStamps.fingerprint(source_path, encode_settings)
          return if encode_settings && !stamp

          result = {} of Int32 => String
          expected.each do |w|
            filename = on_disk[w]?
            return unless filename
            return if stamp && !ImageVariantStamps.fresh?(File.join(dest_dir, filename), stamp)
            dest_info = File.info(File.join(dest_dir, filename))
            # Written safely after the source's timestamp tick, not merely
            # at or after it (racy-git, see Cache.stable_mtime?).
            return unless Core::Build::Cache.stable_mtime?(source_mtime.to_unix_ms, dest_info.modification_time.to_unix_ms)
            return if dest_info.size == 0
            result[w] = filename
          end
          result
        end

        # The encode settings a width variant set depends on (besides the
        # source): the JPEG quality and the LQIP knobs. Each stamp is per
        # file, so the output format is already in the name it is kept under.
        def self.encode_settings(quality : Int32, lqip_width : Int32, lqip_quality : Int32) : String
          "q#{quality}:l#{lqip_width}:#{lqip_quality}"
        end

        # Resize a single image to all widths + generate LQIP (one decode pass)
        private def resize_one(job : ImageJob, widths : Array(Int32), quality : Int32,
                               lqip_width : Int32, lqip_quality : Int32,
                               authored : Proc(String, Bool)?,
                               formats : Array(String)) : {Hash(Int32, String), Hash(String, String)?, Hash(String, Hash(Int32, String))}
          # Fingerprinted BEFORE the decode: a source rewritten mid-run then
          # mismatches on the next build and is regenerated.
          stamp = ImageVariantStamps.fingerprint(job.source_path, ImageHooks.encode_settings(quality, lqip_width, lqip_quality))
          extra = formats.to_h { |format| {format, {} of Int32 => String} }
          path_map, lqip_uri, dom_color = Processors::ImageProcessor.resize_and_lqip(
            job.source_path, job.dest_dir, widths, quality, lqip_width, lqip_quality, authored, extra
          )
          if stamp
            path_map.each_value { |dest| ImageVariantStamps.record(dest, stamp) }
            extra.each_value &.each_value { |dest| ImageVariantStamps.record(dest, stamp) }
          end

          width_url_map = {} of Int32 => String
          path_map.each do |width, dest_path|
            resized_name = File.basename(dest_path)
            width_url_map[width] = job.url_prefix + resized_name
          end

          lqip_data = if lqip_uri
                        {"lqip" => lqip_uri, "dominant_color" => dom_color}
                      end

          {width_url_map, lqip_data, extra.transform_values(&.transform_values { |dest| job.url_prefix + File.basename(dest) })}
        end

        # --- Job collection helpers ---

        private def collect_page_asset_jobs(
          ctx : Core::Lifecycle::BuildContext,
          output_dir : String,
          resolved_output : String,
          jobs : Array(ImageJob),
          seen : Set(String),
          priority_pages : Array(Models::Page)? = nil,
        )
          source = priority_pages || ctx.all_pages
          source.each do |page|
            next if page.assets.empty?
            # A collision loser's URL directory is the winner's: its variants
            # would replace the winner's (see Phases::Write#process_assets).
            next if page.output_suppressed

            page_bundle_dir = File.dirname(page.path)
            url_path = page.url.lchop("/")
            dest_dir = File.join(output_dir, url_path)

            page.assets.each do |asset_path|
              next unless Processors::ImageProcessor.image?(asset_path)

              source_path = File.join("content", asset_path)
              next unless File.exists?(source_path)
              next unless safe_path?(source_path, "content")

              relative_to_bundle = Utils::PathUtils.nfc(Utils::PathUtils.relative_file_path(asset_path, page_bundle_dir))
              original_url = "/" + url_path + relative_to_bundle
              next if seen.includes?(original_url)
              asset_dest_dir = File.join(dest_dir, File.dirname(relative_to_bundle))
              next unless safe_path_dest?(asset_dest_dir, resolved_output)

              url_prefix = "/" + url_path + File.dirname(relative_to_bundle).rstrip(".") + "/"
              url_prefix = url_prefix.gsub("//", "/")

              seen.add(original_url)
              jobs << ImageJob.new(source_path, asset_dest_dir, original_url, url_prefix)
            end
          end
        end

        private def collect_content_file_jobs(
          config : Models::Config,
          output_dir : String,
          resolved_output : String,
          jobs : Array(ImageJob),
          seen : Set(String),
          builder : Core::Build::Builder? = nil,
        )
          # Images of a withheld (draft / future / expired) bundle get no
          # variants: the raw copy itself is withheld (Phases::Write).
          withheld = builder.try(&.withheld_bundle_dirs) || Set(String).new
          Dir.glob(File.join("content", "**", "*")).each do |file|
            next unless Hwaro::Utils::PathUtils.file?(file)
            next unless Processors::ImageProcessor.image?(file)
            next unless safe_path?(file, "content")
            relative = Path[file].relative_to("content").to_s
            next unless config.content_files.publish?(relative)
            next if builder && builder.withheld_content_file?(relative, withheld)

            original_url = "/" + relative
            next if seen.includes?(original_url)
            dest_dir = File.join(output_dir, File.dirname(relative))
            next unless safe_path_dest?(dest_dir, resolved_output)

            dir_part = File.dirname(relative)
            url_prefix = dir_part == "." ? "/" : "/#{dir_part}/"

            seen.add(original_url)
            jobs << ImageJob.new(file, dest_dir, original_url, url_prefix)
          end
        end

        private def collect_static_jobs(
          config : Models::Config,
          output_dir : String,
          resolved_output : String,
          jobs : Array(ImageJob),
          seen : Set(String),
        )
          return unless Dir.exists?("static")

          # Match the static copy path: include hidden entries so images under
          # published dot-dirs (e.g. `static/.well-known/`) get resize variants
          # too. Excluded cruft is filtered out just below.
          glob_match = File::MatchOptions.glob_default | File::MatchOptions::DotFiles
          Dir.glob(File.join("static", "**", "*"), match: glob_match).each do |file|
            next unless Hwaro::Utils::PathUtils.file?(file)
            next unless Processors::ImageProcessor.image?(file)
            next unless safe_path?(file, "static")

            relative = Path[file].relative_to("static").to_s
            # Don't emit resized variants for files the static copy filters out
            # (`[static] exclude`), otherwise excluded images would leak into
            # the output even though their originals are never published.
            next if config.static.excluded?(relative)

            original_url = "/" + relative
            next if seen.includes?(original_url)
            dest_dir = File.join(output_dir, File.dirname(relative))
            next unless safe_path_dest?(dest_dir, resolved_output)

            dir_part = File.dirname(relative)
            url_prefix = dir_part == "." ? "/" : "/#{dir_part}/"

            seen.add(original_url)
            jobs << ImageJob.new(file, dest_dir, original_url, url_prefix)
          end
        end

        # --- Serve-time targeted reprocessing (A12) ---

        # The `image:resize` hook only runs on full builds, so modified image
        # BYTES under serve's :static / :content_files change paths left the
        # resized variants (and LQIP data) stale — the watcher only re-copied
        # the original. Re-runs the resize pipeline for exactly the changed
        # images and folds the results into the class-level maps.
        #
        # `pages` (when given) also covers page-bundle assets: an image
        # inside a page bundle publishes its variants under the owning
        # page's URL, not its content-relative path.
        #
        # Returns the number of variant sets regenerated.
        def self.reprocess_changed_images(
          changed_paths : Array(String),
          config : Models::Config,
          output_dir : String,
          pages : Array(Models::Page)? = nil,
        ) : Int32
          ip = config.image_processing
          return 0 unless ip.enabled
          return 0 if ip.widths.empty?

          resolved_output = File.expand_path(output_dir)
          count = 0
          changed_paths.each do |src_path|
            next unless Processors::ImageProcessor.image?(src_path)
            next unless Hwaro::Utils::PathUtils.file?(src_path)

            if src_path.starts_with?("static/")
              next unless safe_source_path?(src_path, "static")
              relative = Path[src_path].relative_to("static").to_s
              next if config.static.excluded?(relative)
              count += reprocess_published(src_path, relative, config, output_dir, resolved_output)
            elsif src_path.starts_with?("content/")
              next unless safe_source_path?(src_path, "content")
              relative = Path[src_path].relative_to("content").to_s
              if config.content_files.enabled? && config.content_files.publish?(relative)
                count += reprocess_published(src_path, relative, config, output_dir, resolved_output)
              end
              if bundle_pages = pages
                count += reprocess_bundle_asset(src_path, relative, config, output_dir, resolved_output, bundle_pages)
              end
            end
          end
          Logger.outcome("resized", "#{count} image variant set#{count == 1 ? "" : "s"}") if count > 0
          count
        end

        # Variants published at the file's own relative path (static/ and
        # [content.files] images) — mirrors collect_static_jobs /
        # collect_content_file_jobs URL derivation.
        private def self.reprocess_published(src_path : String, relative : String, config : Models::Config, output_dir : String, resolved_output : String) : Int32
          dest_dir = File.join(output_dir, File.dirname(relative))
          return 0 unless safe_dest_path?(dest_dir, resolved_output)

          dir_part = File.dirname(relative)
          url_prefix = dir_part == "." ? "/" : "/#{dir_part}/"
          run_targeted_resize(src_path, dest_dir, "/" + relative, url_prefix, config)
        end

        # Variants published under the owning page's URL (page-bundle
        # assets) — mirrors collect_page_asset_jobs.
        private def self.reprocess_bundle_asset(src_path : String, relative : String, config : Models::Config, output_dir : String, resolved_output : String, pages : Array(Models::Page)) : Int32
          count = 0
          pages.each do |page|
            next if page.assets.empty?
            next unless page.assets.includes?(relative)

            page_bundle_dir = File.dirname(page.path)
            url_path = page.url.lchop("/")
            relative_to_bundle = begin
              Utils::PathUtils.nfc(Utils::PathUtils.relative_file_path(relative, page_bundle_dir))
            rescue ArgumentError
              next
            end
            original_url = "/" + url_path + relative_to_bundle
            asset_dest_dir = File.join(output_dir, url_path, File.dirname(relative_to_bundle))
            next unless safe_dest_path?(asset_dest_dir, resolved_output)

            url_prefix = "/" + url_path + File.dirname(relative_to_bundle).rstrip(".") + "/"
            url_prefix = url_prefix.gsub("//", "/")

            count += run_targeted_resize(src_path, asset_dest_dir, original_url, url_prefix, config)
          end
          count
        end

        # One resize_and_lqip pass for a single image, updating the
        # class-level maps in place (unlike process_images, which rebuilds
        # them wholesale — a targeted pass must not drop other entries).
        private def self.run_targeted_resize(src_path : String, dest_dir : String, original_url : String, url_prefix : String, config : Models::Config) : Int32
          ip = config.image_processing
          lqip_width = ip.lqip_enabled ? ip.lqip_width : 0
          authored = ->(name : String) { !resolve_source(url_prefix + name, config).nil? }
          stem = File.basename(src_path, File.extname(src_path))
          formats = ip.formats.reject { |format| format_owned_elsewhere?(format, original_url, url_prefix, stem) }
          stamp = ImageVariantStamps.fingerprint(src_path, encode_settings(ip.quality, lqip_width, ip.lqip_quality))
          extra = formats.to_h { |format| {format, {} of Int32 => String} }
          path_map, lqip_uri, dom_color = Processors::ImageProcessor.resize_and_lqip(
            src_path, dest_dir, ip.widths, ip.quality, lqip_width, ip.lqip_quality, authored, extra
          )
          if stamp
            path_map.each_value { |dest| ImageVariantStamps.record(dest, stamp) }
            extra.each_value &.each_value { |dest| ImageVariantStamps.record(dest, stamp) }
          end
          return 0 if path_map.empty? && extra.values.all?(&.empty?)

          width_urls = {} of Int32 => String
          path_map.each { |width, dest| width_urls[width] = url_prefix + File.basename(dest) }
          previous = @@resize_map_mutex.synchronize do
            urls = @@resize_map[original_url]?.try(&.values) || [] of String
            extra.each_key { |format| @@format_maps[format]?.try(&.[original_url]?).try { |map| urls.concat(map.values) } }
            urls
          end
          @@resize_map_mutex.synchronize do
            @@resize_map[original_url] = width_urls
            extra.each do |format, map|
              (@@format_maps[format] ||= {} of String => Hash(Int32, String))[original_url] = map.transform_values { |dest| url_prefix + File.basename(dest) }
            end
          end
          if lqip_uri
            @@lqip_map_mutex.synchronize { @@lqip_map[original_url] = {"lqip" => lqip_uri, "dominant_color" => dom_color} }
          end
          # A smaller replacement image has fewer widths (a width over the
          # source's is clamped to it): the previous image's wider variants
          # are not cut again, and a cold build does not publish them.
          current = (path_map.values + extra.values.flat_map(&.values)).map { |dest| File.basename(dest) }.to_set
          previous.each do |url|
            name = File.basename(url)
            File.delete?(File.join(dest_dir, name)) unless current.includes?(name)
          end
          1
        rescue ex
          Logger.warn "  Image reprocess failed for #{src_path}: #{ex.message}"
          0
        end

        # Whether another image already publishes `format` variants under
        # `<url_prefix><stem>_<w>w.<format>` (the owner the last full build
        # chose, see `formats_by_job`).
        private def self.format_owned_elsewhere?(format : String, original_url : String, url_prefix : String, stem : String) : Bool
          name_re = /\A#{Regex.escape(url_prefix + stem)}_\d+w\.#{Regex.escape(format)}\z/i
          @@resize_map_mutex.synchronize do
            @@format_maps[format]?.try(&.any? { |url, map| url != original_url && map.each_value.any?(&.matches?(name_re)) }) || false
          end
        end

        # --- Security helpers ---

        # Verify that a source path resolves within the expected base directory.
        # Uses File.realpath to resolve symlinks before the boundary check.
        def self.safe_source_path?(path : String, base : String) : Bool
          resolved = begin
            File.realpath(path)
          rescue File::Error
            return false
          end
          resolved_base = begin
            File.realpath(base)
          rescue File::Error
            File.expand_path(base)
          end
          Hwaro::Utils::PathUtils.within?(resolved, resolved_base)
        end

        # Verify destination directory is within output (dest may not exist yet)
        def self.safe_dest_path?(path : String, resolved_output : String) : Bool
          resolved = File.expand_path(path)
          Hwaro::Utils::PathUtils.within?(resolved, resolved_output)
        end

        private def safe_path?(path : String, base : String) : Bool
          ImageHooks.safe_source_path?(path, base)
        end

        private def safe_path_dest?(path : String, resolved_output : String) : Bool
          ImageHooks.safe_dest_path?(path, resolved_output)
        end
      end
    end
  end
end
