# Phase: Write — 404 page, raw files, assets
#
# Handles writing output files that are not part of the main page
# rendering pipeline: the 404 page, raw files (JSON, XML), and
# co-located page bundle assets.

module Hwaro::Core::Build::Phases::Write
  private def execute_write_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    profiler.start_phase("Write")
    result = @lifecycle.run_phase(Lifecycle::Phase::Write, ctx) do
      Logger.status_phase("write")
      site = @site || raise "Site not initialized"
      templates = @templates || raise "Templates not loaded"
      output_dir = ctx.options.output_dir
      minify = ctx.options.minify
      verbose = ctx.options.verbose

      generate_404_page(site, templates, output_dir, minify, verbose, @render_global_vars)
      render_reading_views(site, templates, output_dir, minify, verbose)

      # Process raw files (JSON, XML). A file inside the bundle of a page
      # the build withholds (draft, future-dated, expired) stays
      # unpublished, exactly as its page-bundle asset copy does.
      withheld = withheld_bundle_dirs
      unless withheld.empty?
        ctx.raw_files.reject! { |raw| withheld_content_file?(raw.relative_path, withheld) }
      end
      written_raw = Set(String).new
      # O(pages): computed only when there is a content copy to check.
      if !ctx.raw_files.empty? || ctx.all_pages.any? { |page| !page.assets.empty? }
        shadowed = content_copy_shadowed_outputs(output_dir)
      end
      raw_count = process_raw_files(ctx.raw_files, output_dir, minify, verbose, written_raw, shadowed || Set(String).new)
      ctx.stats.raw_files_processed = raw_count

      # Process co-located assets (images, etc. in page bundles). A `.json`/
      # `.xml` bundle asset that `[content.files]` also publishes is already
      # written above — as MINIFIED output under `--minify`. Copying the raw
      # source over it here silently undid the minification, so the
      # destinations just written are passed in and skipped.
      process_assets(ctx.all_pages, output_dir, verbose, written_raw, shadowed)
    end
    profiler.end_phase
    result
  end

  # `global_vars` is the render phase's site-wide template vars (or the
  # caller's freshly built set). Passing it avoids an O(site) rebuild of
  # every page/section Crinja value just for this one page; nil falls back
  # to building them (standalone callers).
  private def generate_404_page(site : Models::Site, templates : Hash(String, String), output_dir : String, minify : Bool, verbose : Bool, global_vars : Hash(String, Crinja::Value)? = nil)
    return unless templates.has_key?("404")

    template = templates["404"]
    page = Models::Page.new("404.html")
    page.title = "404 Not Found"
    # Give the 404 page a real URL so `og:url` doesn't render as a bare
    # host (gh#522). The actual file lives at `<output>/404.html`; most
    # static hosts also serve it for any unmatched path, so a stable
    # canonical-style URL is the best we can do.
    page.url = "/404.html"

    content = ""
    section_list = ""
    toc = ""

    # Rendered by every build, so its reads key nothing.
    final_html = Content::Processors::TemplateEngine.without_render_reads do
      apply_template(template, content, page, site, section_list, toc, templates, template_name: "404", global_vars: global_vars)
    end

    final_html = Utils::HtmlMinifier.minify(final_html) if minify
    final_html = privacy_rewrite(final_html)

    output_path = File.join(output_dir, "404.html")
    reclaim_generated_output_directories([output_path], output_dir)
    Hwaro::Utils::FileSafe.mkdir_p(File.dirname(output_path))
    Hwaro::Utils::FileSafe.atomic_write(output_path, final_html)
    record_html_stats(final_html, output_path)
    # 404 is rewritten on every build, so its live claim should not depend on
    # the filesystem's mtime precision when a static 404.html was removed.
    claim_generated_output(output_path)
    Logger.action :create, output_path if verbose
  end

  # Bundle directories (see `@content_index_dirs`) none of whose index
  # pages survived the build's publication filter — a draft without
  # `--drafts`, a future-dated page without `--include-future`, an expired
  # one without `--include-expired`, a parse failure. The page-bundle asset
  # lane withholds their files by construction (only surviving pages copy
  # assets); `[content.files]` and raw JSON/XML copies match paths only, so
  # they consult this set. Empty — the common case — when nothing was
  # filtered out. A page that lost an output-path collision is not
  # published either: its files went into the WINNER's directory, so two
  # bundles sharing a URL served the loser's `cover.jpg` on the winner's page.
  def withheld_bundle_dirs : Set(String)
    return Set(String).new if @content_index_dirs.empty?
    live = Set(String).new
    if site = @site
      site.pages.each { |p| live << File.dirname(p.path) if p.is_index && !p.output_suppressed }
      site.sections.each { |s| live << File.dirname(s.path) if s.is_index && !s.output_suppressed }
    end
    @content_index_dirs - live
  end

  # True when content-relative `relative` sits in a withheld bundle: its
  # NEAREST enclosing bundle directory (the one whose page would own it as
  # an asset) is in `withheld`. A live nested bundle inside a withheld one
  # still publishes its own files.
  def withheld_content_file?(relative : String, withheld : Set(String) = withheld_bundle_dirs) : Bool
    return false if withheld.empty?
    dir = File.dirname(relative)
    until dir == "." || dir == "/" || dir.empty?
      return withheld.includes?(dir) if @content_index_dirs.includes?(dir)
      dir = File.dirname(dir)
    end
    false
  end

  # Output files a page render or a generator writes (the feed, sitemap,
  # robots, 404, taxonomy pages, alias stubs...), absolute. The Write phase
  # copies content files AFTER those, so a `[content.files]` copy or bundle
  # asset at one of these paths silently replaced the rendered page or the
  # generated feed — the opposite of `static/`, which they beat — and serve,
  # re-rendering the page on an edit, disagreed with the build. They lose
  # now, as a static file does (see `copy_changed_static`).
  def content_copy_shadowed_outputs(output_dir : String, *, include_recorded_outputs : Bool = true, current_derived_only : Bool = false) : Set(String)
    cwd = Dir.current
    owned = owned_output_paths(output_dir)
    shadowed = Set(String).new(initial_capacity: owned.size)
    owned.each { |path| shadowed << File.expand_path(path, cwd) }
    copies = @generated_claims_mutex.synchronize do
      @content_copy_claims.each_with_object(Set(String).new(initial_capacity: @content_copy_claims.size)) do |path, paths|
        paths << File.expand_path(path, cwd)
      end
    end
    generated_output_paths(output_dir, include_recorded_outputs: include_recorded_outputs, current_derived_only: current_derived_only).each do |path|
      full = File.expand_path(path, cwd)
      shadowed << full unless copies.includes?(full)
    end
    # A `--cache` hit renders nothing, so its alias stubs and `/page/N/`
    # pages are on record only in its cache entry.
    if include_recorded_outputs && (cache = @cache) && cache.enabled? && (site = @site)
      rendered = @page_derived_mutex.synchronize do
        keys = Set(String).new(initial_capacity: @derived_outputs_this_pass.size)
        @derived_outputs_this_pass.each_key { |key| keys << key }
        keys
      end
      (site.pages + site.sections).each do |page|
        next if rendered.includes?(page.path)
        next if current_derived_only && (!page.render || page.output_suppressed)
        cache.derived_paths_for(cache_source_path(page)).each { |path| shadowed << File.expand_path(path, cwd) }
      end
    end
    shadowed
  end

  # True (after warning) when a content copy of `source` to `dest` would
  # replace a page or generated output — see `content_copy_shadowed_outputs`.
  private def content_copy_shadowed?(source : String, dest : String, absolute : String, shadowed : Set(String)) : Bool
    return false unless shadowed.includes?(absolute)
    Logger.warn "Not publishing #{source}: #{dest} is a page or generated output, which takes precedence."
    true
  end

  # Process raw files (JSON, XML) with minification
  private def process_raw_files(raw_files : Array(Lifecycle::RawFile), output_dir : String, minify : Bool, verbose : Bool, written : Set(String), shadowed : Set(String)) : Int32
    return 0 if raw_files.empty?

    count = 0
    bundle_dirs = bundle_output_directories(output_dir)

    raw_files.each do |raw_file|
      next unless output_path = publish_raw_file(raw_file.source_path, raw_file.relative_path, output_dir, minify, shadowed, bundle_dirs: bundle_dirs)

      written << File.expand_path(output_path)
      # A raw/content file has no cache entry, so nothing else remembers that
      # this build published it — and a `--cache` build never wipes the
      # output directory. Claiming it lets Finalize delete the copy when its
      # source is removed (see Phases::Finalize#stale_generated_outputs).
      claim_generated_output(output_path, content_copy: true)
      Logger.action :create, output_path if verbose
      count += 1
    end

    count
  end

  # Publish one raw / `[content.files]` file to `output_dir/<relative_path>`,
  # minifying JSON / XML when `minify` is on. The destination, or nil when the
  # file was refused. Shared with serve's content-file republish so an edited
  # file gets the bytes a full build would write. `shadowed` defaults to a
  # fresh `content_copy_shadowed_outputs`.
  def publish_raw_file(source_path : String, relative_path : String, output_dir : String, minify : Bool, shadowed : Set(String)? = nil, *, bundle_dirs : {Set(String), Bool}? = nil) : String?
    # NFC, like the page and bundle-asset outputs beside it, whatever form
    # the source name is stored in (Utils::PermalinkResolver).
    output_path = File.join(output_dir, Utils::PathUtils.nfc(relative_path))

    # Validate output path stays within output directory
    unless Utils::OutputGuard.within_output_dir?(output_path, output_dir)
      Logger.warn "Skipping raw file outside output directory: #{relative_path}"
      return
    end
    shadowed ||= content_copy_shadowed_outputs(output_dir)
    key = File.expand_path(output_path, output_cwd)
    return if content_copy_shadowed?(source_path, output_path, key, shadowed)

    # The copy below (and File.read) follows symlinks, so a raw-file symlink
    # whose target escapes the project or names a protected project file
    # would publish bytes that must stay private. Apply the same policy as
    # the bundle-asset and static copy guards.
    source = File.info(source_path, follow_symlinks: false)
    if source.symlink?
      unless Utils::PathUtils.publishable_project_source?(source_path, output_cwd)
        Logger.warn "Skipping raw file symlink with an unsafe target: #{source_path}"
        return
      end
      source = File.info(source_path)
    end
    # The source may have changed kind since discovery, or arrived via
    # the serve watcher. A FIFO with no writer would block the copy.
    unless source.file?
      Logger.warn "Skipping non-regular raw file: #{source_path}"
      return
    end

    # Atomic copy normally accepts a directory destination. A raw file has
    # an exact output path. The bundle lane runs after this one, so its
    # planned directories take precedence even if they do not yet exist.
    directories, folds_case = bundle_dirs || bundle_output_directories(output_dir)
    key = Utils::PathUtils.output_fold_key(key) if folds_case
    dest = File.info?(output_path, follow_symlinks: false)
    directory = dest && (dest.directory? || (dest.symlink? && Dir.exists?(output_path)))
    if directories.includes?(key) || (directory && !reclaim_output_directory(output_path, output_dir, shadowed))
      Logger.warn "Not publishing #{source_path}: #{output_path} is needed as a directory."
      return
    end

    # Only the minifier needs the extension. Existing files already have
    # a parent directory, including files in a kept output tree.
    mkdir_output(File.dirname(output_path)) unless dest
    ext = File.extname(source_path).downcase if minify
    if ext.in?(".json", ".xml", ".html", ".htm")
      content = File.read(source_path)
      error = nil
      begin
        content = minify_raw_json(content) if ext == ".json"
        content = Content::Processors::Xml.minify(content) if ext == ".xml"
      rescue ex : JSON::ParseException
        error = "JSON parsing failed: #{ex.message}"
      rescue ex
        error = "#{ext == ".json" ? "JSON" : "XML"} processing failed: #{ex.message}"
      end
      if error
        Logger.warn "Failed to process #{relative_path}: #{error}"
        Hwaro::Utils::FileSafe.atomic_copy(source_path, output_path, into_directory: false)
      else
        Hwaro::Utils::FileSafe.atomic_write(output_path, content)
      end
    else
      # Raw outputs have no source fingerprint. Compare actual bytes even
      # when stamps match. Keep reporting and claiming an unchanged file.
      if @kept_output_dir && dest && dest.file? && dest.size == source.size &&
         dest.permissions == source.permissions && !dest.same_file?(source) && same_contents?(source_path, output_path, source.size)
        return output_path
      end

      # Copy as-is (binary-safe) when not minifying or no processor exists.
      #
      # Atomic (temp file + rename) for the same reason the processed branch
      # above uses `atomic_write`: `hwaro serve` rebuilds while HTTP fibers
      # stream these very paths, and a plain `FileUtils.cp` truncates the
      # destination and then streams, so a request landing mid-copy is
      # answered with a zero-length or half-written file.
      Hwaro::Utils::FileSafe.atomic_copy(source_path, output_path, into_directory: false)
    end

    output_path
  end

  # JSON::Any rounds decimals through Float64. The pull parser writes
  # the original number tokens, including integers beyond Int64.
  private def minify_raw_json(content : String) : String
    parser = JSON::PullParser.new(content)
    unless parser.kind.begin_array? || parser.kind.begin_object?
      # A scalar has no internal formatting. Validate the whole input
      # so trailing garbage still falls back to a verbatim copy.
      JSON.parse(content)
      return content.strip
    end
    result = parser.read_raw
    parser.raise("Trailing data") unless parser.kind.eof?
    result
  end

  # Parents of planned bundle assets. A raw file can share an asset's own
  # path (the raw writer's bytes win), but it cannot sit on a directory the
  # bundle lane needs later in the same pass.
  private def bundle_output_directories(output_dir : String) : {Set(String), Bool}
    directories = Set(String).new
    paths = bundle_asset_outputs(output_dir)
    return {directories, false} if paths.empty?

    cwd = output_cwd
    root = File.expand_path(output_dir, cwd)
    folds_case = Utils::PathUtils.case_folding_fs?(root)
    paths.each do |path|
      dir = File.dirname(File.expand_path(path, cwd))
      while dir != root && Utils::PathUtils.within?(dir, root)
        key = folds_case ? Utils::PathUtils.output_fold_key(dir) : dir
        break unless directories.add?(key)
        dir = File.dirname(dir)
      end
    end
    {directories, folds_case}
  end

  # A generator can reclaim a directory before publishing a file at its
  # place. Dynamic writers such as search pass their newly planned paths.
  def reclaim_generated_output_directories(paths : Array(String), output_dir : String) : Nil
    return unless @kept_output_dir
    directories = paths.select { |path| Dir.exists?(path) }
    return if directories.empty?

    retired = retired_output_check(output_dir, live_generated_replacement_paths(output_dir))
    directories.each { |path| remove_stale_dir_in_the_way(path, &retired) }
  end

  # Before a generator creates a directory, clear a blocking regular file
  # only when the previous build owned it and the current build has no use
  # for it.
  def reclaim_generated_output_file(path : String, output_dir : String, *, include_recorded_outputs : Bool = true) : Nil
    return unless @kept_output_dir && File.info?(path, follow_symlinks: false).try(&.file?)

    live = live_generated_replacement_paths(output_dir, include_recorded_outputs: include_recorded_outputs)
    remove_stale_file_in_the_way(path, &retired_output_check(output_dir, live))
  end

  # Prepare planned files and their parent directories before a generator
  # writes. A kept tree can still contain the previous build's output at
  # either kind of path.
  def reclaim_generated_output_paths(paths : Array(String), output_dir : String) : Nil
    return unless @kept_output_dir

    reclaim_generated_output_directories(paths, output_dir)
    root = File.expand_path(output_dir)
    paths.each do |path|
      parent = File.dirname(File.expand_path(path))
      while parent != root && !Dir.exists?(parent)
        # A current bundle can reserve an index.md directory before
        # Render has replaced the last pass's Markdown source record.
        name = File.basename(parent)
        copied_source = markdown_source_copy? &&
                        (name == "index.md" || (name.compare("index.md", case_insensitive: true) == 0 && Utils::PathUtils.case_folding_fs?(root)))
        reclaim_generated_output_file(parent, output_dir, include_recorded_outputs: !copied_source)
        parent = File.dirname(parent)
      end
    end
  end

  private def live_generated_replacement_paths(output_dir : String, *, include_recorded_outputs : Bool = true, current_derived_only : Bool = false) : Set(String)
    live = content_copy_shadowed_outputs(output_dir, include_recorded_outputs: include_recorded_outputs, current_derived_only: current_derived_only)
    live.concat(bundle_asset_outputs(output_dir))
    live.concat(planned_raw_output_paths(output_dir))
    live
  end

  # The raw lane runs after the generators, so its files have no claims
  # yet. Keep those the build is still going to publish.
  private def planned_raw_output_paths(output_dir : String) : Array(String)
    return [] of String unless ctx = @context
    withheld = withheld_bundle_dirs
    ctx.raw_files.compact_map do |raw|
      unless withheld_content_file?(raw.relative_path, withheld)
        File.join(output_dir, Utils::PathUtils.nfc(raw.relative_path))
      end
    end
  end

  private def reclaim_output_directory(path : String, output_dir : String, live : Set(String)) : Bool
    return false unless @kept_output_dir
    remove_stale_dir_in_the_way(path, &retired_output_check(output_dir, live))
  end

  # A cache-hit page did not write this pass, so the mtime check in the
  # removal helpers cannot determine ownership by itself.
  private def retired_output_check(output_dir : String, live : Set(String)) : Proc(String, Bool)
    previous = @previous_page_outputs | @previous_generated_claims | @unsettled_page_outputs
    # Uncached serve records aliases and pagination separately from the
    # page files. A retired derived file can also block a new directory.
    @page_derived_mutex.synchronize do
      @rendered_derived_outputs.each_value { |paths| previous.concat(paths) }
    end
    if cache = @cache
      previous.concat(cache.current_output_files(include_replaced: true))
      cache.previous_generated_outputs.each { |relative| previous << File.join(output_dir, relative) }
    end

    cwd = output_cwd
    prior_files = Set(String).new
    prior_folded = {} of String => Array(String)
    live_files = Set(String).new
    live_folded = {} of String => Array(String)
    previous.each { |file| keep_output(file, cwd, prior_files, prior_folded) }
    (live | generated_output_claims).each { |file| keep_output(file, cwd, live_files, live_folded) }
    respell = Set(String).new
    ->(file : String) do
      kept_output?(file, cwd, prior_files, prior_folded, respell) &&
        !kept_output?(file, cwd, live_files, live_folded, respell)
    end
  end

  # `{source, destination}` of each of `page`'s bundle assets. Nil when the
  # page URL is unpublishable (a traversing segment); empty when its
  # directory resolves outside the output directory.
  private def bundle_asset_destinations(page : Models::Page, output_dir : String) : Array({String, String})?
    return unless safe_url_path = url_output_path(page.url.lchop("/"))
    dest_dir = File.join(output_dir, safe_url_path)
    return [] of {String, String} unless Hwaro::Utils::OutputGuard.within_output_dir?(dest_dir, output_dir)
    # Page bundle directory relative to content/
    page_bundle_dir = File.dirname(page.path)
    page.assets.map do |asset_path|
      # asset_path is relative to content/ (e.g. "blog/post/image.jpg");
      # the destination keeps its path inside the bundle (e.g. "image.jpg").
      # ...and, like the page URL it sits under, in NFC whatever form the
      # source name is stored in (Utils::PermalinkResolver).
      relative_to_bundle = Utils::PathUtils.nfc(Utils::PathUtils.relative_file_path(asset_path, page_bundle_dir))
      {File.join("content", asset_path), File.join(dest_dir, relative_to_bundle)}
    end
  end

  # Process co-located assets for pages
  # `changed` are sources (`content/...`) the serve watcher saw change: their
  # stamp match is never trusted, since a same-size save in the tick of the
  # last copy keeps it (#859).
  private def process_assets(pages : Array(Models::Page), output_dir : String, verbose : Bool, already_written : Set(String) = Set(String).new, shadowed : Set(String)? = nil, changed : Set(String)? = nil)
    now = Time.utc.to_unix_ms
    resolve = nil
    pages.each do |page|
      next if page.assets.empty?
      # A collision loser's URL directory belongs to the winner (see
      # `withheld_bundle_dirs`).
      next if page.output_suppressed

      # Destination directory matches the page's URL structure
      # page.url typically starts with / and ends with /, e.g., /blog/post/
      #
      # The URL goes through the same refusal contract as every other sink
      # (`url_output_path`): a traversing segment is unpublishable. The old
      # code `mkdir_p`'d the RAW `output_dir/<url>` before any guard ran, so
      # a bundle page with `path = "../outside"` created a directory NEXT TO
      # the output directory — outside it — on every build, even though the
      # per-file guard below then correctly refused every asset in it.
      # Nothing creates the directory now until an asset is actually copied.
      pairs = bundle_asset_destinations(page, output_dir)
      unless pairs
        Logger.warn "Skipping bundle assets for #{page.path}: its URL #{page.url.inspect} cannot be written inside the output directory."
        next
      end

      pairs.each do |source_path, dest_path|
        # A regular file needs only one stat for its type, size and stamp.
        # Check the link policy before following a symlink for its size.
        next unless src_info = File.info?(source_path, follow_symlinks: false)
        linked = src_info.symlink?
        if linked && !Hwaro::Utils::PathUtils.publishable_project_source?(source_path, Dir.current)
          Logger.warn "Skipping bundle asset symlink with an unsafe target: #{source_path}"
          next
        end
        src_info = File.info?(source_path) if linked
        next unless src_info && src_info.file?

        # Defense in depth: never write outside the output directory even if
        # an asset's relative path somehow climbs out of the bundle.
        # The checked absolute path is also the key for both overlap sets.
        resolve ||= Utils::OutputGuard.resolver(output_dir, output_cwd, warn: false)
        next unless absolute = resolve.call(dest_path)

        # Already emitted by process_raw_files (possibly minified) — a plain
        # copy here would overwrite the processed output with the source.
        next if already_written.includes?(absolute)
        # A bundle's `index.html` sibling is an asset whose destination IS
        # the page's own output.
        shadowed ||= content_copy_shadowed_outputs(output_dir)
        next if content_copy_shadowed?(source_path, dest_path, absolute, shadowed)

        # A bundle asset owns an exact path. Keep live or unrelated files
        # in a directory at that path instead of copying the asset into it.
        dest_info = File.info?(dest_path)
        if dest_info.try(&.directory?) && !reclaim_output_directory(dest_path, output_dir, live_generated_replacement_paths(output_dir))
          Logger.warn "Not publishing #{source_path}: #{dest_path} is needed as a directory."
          next
        end

        # Claimed even when the copy below is skipped as unchanged: the claim
        # list is "what this build publishes", and a file missing from it is
        # deleted by the next `--cache` build (see Phases::Finalize).
        claim_generated_output(dest_path, content_copy: true)

        # Skip unchanged assets. The Write phase runs on every build with a
        # surviving output dir (serve rebuilds, --preserve-output), so
        # image-heavy page bundles otherwise pay full copy I/O each time.
        # The copy below stamps the destination with the SOURCE mtime, so
        # size + exact mtime equality identifies "this exact source version
        # was already copied". A `src <= dest` ordering check instead would
        # skip forever when an asset is replaced by a same-size file with an
        # older preserved mtime (rsync -a / tar -x restoring a revision).
        trusted = copy_stamp_trusted?(dest_path, src_info.modification_time, now, source_linked: linked) &&
                  !changed.try(&.includes?(source_path))
        if dest_info && dest_info.file? && src_info.size == dest_info.size && src_info.modification_time == dest_info.modification_time
          # A static copy with the same size and mtime can still contain
          # different bytes. Verify shared destinations before skipping.
          overlaps_static = @generated_claims_mutex.synchronize { @static_content_overlaps.includes?(dest_path) }
          next if (trusted && !overlaps_static) || same_contents?(source_path, dest_path, src_info.size)
        end

        mkdir_output(File.dirname(dest_path))
        # Atomic copy: bundle assets are re-copied on every serve rebuild while
        # HTTP fibers stream them to the browser, and a truncate-and-stream
        # copy hands out zero-length or partial images that nothing retries.
        # The mtime stamp below still lands on the renamed-in destination, so
        # the skip-unchanged check above keeps working.
        Hwaro::Utils::FileSafe.atomic_copy(source_path, dest_path, into_directory: false)
        begin
          File.utime(Time.utc, src_info.modification_time, dest_path)
        rescue File::Error
          # Stamping is an optimization; a failure just means the next
          # build recopies this asset.
        end
        Logger.action :copy, dest_path, Logger::Role::Dim if verbose
      end
    end
  end

  # `[build] write_stats`: fold one written HTML page into the collector.
  def record_html_stats(html : String, output_path : String? = nil) : Nil
    @html_stats.try(&.add(html, output_path))
  end

  # Finish after pruning, using only current HTML and live cache entries.
  # The serve watch loop still folds in the aggregate from its prior pass.
  def write_html_stats(complete : Bool, cache : Cache? = nil) : Nil
    unless stats = @html_stats
      cache.try(&.record_html_stats_outputs(nil))
      return
    end
    if cache
      previous = cache.html_stats_outputs unless complete
      live = previous ? cache.current_output_files : Set(String).new
      cache.record_html_stats_outputs(stats.finish_outputs(previous, live))
    elsif !complete
      stats.merge_file(Utils::HtmlStats::FILE)
    end
    stats.write(Utils::HtmlStats::FILE)
  end

  private def warn_unpublishable(page : Models::Page) : Nil
    Logger.warn "Not publishing #{page.path}: its URL #{page.url.inspect} cannot be written inside the output directory (a path segment traverses, escapes it or names .git). Rename the file or set an explicit `slug`/`path` in its front matter."
  end

  private def write_output(page : Models::Page, output_dir : String, content : String | Bytes, verbose : Bool)
    # A page that lost an output-path collision renders normally (its content
    # still feeds listings/feeds/search) but must not race the winner on disk.
    return if collision_suppressed?(page, page.url)
    # nil = this page cannot be published where its URL says (a traversing
    # path segment, or a result outside the output directory). Skip it rather
    # than write it over the site root index — but never silently: an authored
    # page vanishing from the output with an exit code of 0 is exactly the
    # failure this warning exists to prevent.
    unless output_path = get_output_path(page, output_dir)
      warn_unpublishable(page)
      note_unpublished_page
      return
    end

    # Byte slices are only borrowed for the duration of this synchronous
    # write. A privacy rewrite or stats collector requires an owned string.
    content = String.new(content) if content.is_a?(Bytes) && (@privacy || @html_stats)
    content = privacy_rewrite(content, page.path) if content.is_a?(String)
    # Each winning page owns one index.html. Its directory is normally
    # unique, so bypass both memo locks on fresh non-serve builds. The
    # mkdir helper still tolerates an existing or concurrently created dir.
    dir = Path[output_path].dirname.to_s
    with_page_write_slot do
      @output_tree_fresh ? mkdir_output(dir) : ensure_dir(dir)
      publish_output(output_path, content)
    end
    record_html_stats(content, output_path) if content.is_a?(String)
    note_published_page
    Logger.action :create, output_path if verbose
  end

  private def with_page_write_slot(&) : Nil
    if limiter = @page_write_limiter
      limiter.synchronize { yield }
    else
      yield
    end
  end

  # Write one per-page output (page, pagination page, output format, alias
  # stub). `atomic_write` costs a temp file and a rename per file — on a cold
  # build of small pages that is a large share of the render phase — and it
  # only protects a reader of the PREVIOUS bytes. A fresh tree has none, so
  # its writes go straight to the target (see `@output_tree_fresh`) — unless
  # something already stands there (a static file copied this build, possibly
  # read-only, or a symlink): replacing it stays a rename, so the result and
  # its permissions are exactly what `atomic_write` produces. Public: the
  # taxonomy generator writes through it too.
  def publish_output(path : String, content : String | Bytes) : Nil
    if @output_tree_fresh
      Hwaro::Utils::FileSafe.write_new(path, content)
    else
      Hwaro::Utils::FileSafe.atomic_write(path, content)
    end
  rescue ex : Hwaro::HwaroError
    raise ex unless (output_dir = @kept_output_dir) && Dir.exists?(path)
    # A cache miss may be a file that was replaced by a directory.
    # Its contents must be retired build outputs before we remove them.
    retired = if @cache.try(&.enabled?)
                live_pages = Set(String).new(@page_output_files.size)
                @page_output_files.each_key { |file| live_pages << File.join(output_dir, file) }
                retired_output_check(output_dir, live_pages)
              end
    raise ex unless remove_stale_dir_in_the_way(path) { |file| retired.nil? || retired.call(file) }
    Hwaro::Utils::FileSafe.atomic_write(path, content)
  end

  # Create directory only if not already created during this build.
  # Avoids redundant mkdir_p syscalls (stat+mkdir) for large sites.
  # Mutex protects the Set during parallel rendering; mkdir_p is
  # itself idempotent, so the worst case without it is duplicate syscalls.
  #
  # The Set is recorded only AFTER mkdir_p returns, so membership truthfully
  # implies the directory already exists on disk. Recording before creation
  # let a second fiber writing into the same directory (two pages resolving
  # to one output path) see it as "already created", skip its own mkdir, and
  # race ahead to File.write on a directory that did not exist yet — a flaky
  # "No such file or directory" under -Dpreview_mt. Two fibers may now both
  # mkdir_p the same new directory, but mkdir_p is idempotent and MT-safe, so
  # the worst case is one duplicate syscall, never a missing directory.
  # The memo is only a hint that `dir` existed when this builder last made
  # it. A serve session outlives that: pruning an orphaned output removes the
  # directory it leaves empty (a slug edit, a removed alias), and the next
  # rebuild writing back into it — the slug reverted — failed with ENOENT
  # because the memo skipped the mkdir. Every rebuild entry point starts over
  # (`forget_created_dirs`), and the builder's own pruning forgets exactly
  # the directories it deletes.
  private def forget_created_dirs(dir : String? = nil) : Nil
    @created_dirs_mutex.synchronize do
      if dir
        @created_dirs.delete(dir)
      else
        @created_dirs.clear
      end
    end
  end

  private def ensure_dir(dir : String)
    return if @created_dirs_mutex.synchronize { @created_dirs.includes?(dir) }
    mkdir_output(dir)
    @created_dirs_mutex.synchronize { @created_dirs << dir }
  end

  # `mkdir_p` for a directory inside the output tree. A kept tree (`--cache`,
  # serve) is pruned only in Finalize, so an output that changed kind since
  # the last build — `static/x` became `static/x/a.css`, the content file
  # `notes.txt` became the page `notes.txt.md` — still finds the old FILE
  # where this build needs a directory. mkdir failed on it, and on every
  # later warm build too, until the output directory was wiped by hand. A
  # cold build starts empty, so the previous build's leftover is removed; a
  # file THIS build wrote is a real collision and still fails, as it does
  # cold.
  #
  # Render workers call this in parallel, unlocked: another worker may have
  # removed the file (and made its own directory) since mkdir failed here,
  # so whether the walk found anything, the retry decides.
  private def mkdir_output(dir : String) : Nil
    Hwaro::Utils::FileSafe.mkdir_p(dir, fresh: @output_tree_fresh)
  rescue ex : File::AlreadyExistsError
    if kept = @kept_output_dir
      remove_stale_file_in_the_way(dir, &retired_output_check(kept, Set(String).new))
    end
    begin
      Hwaro::Utils::FileSafe.mkdir_p(dir)
    rescue File::AlreadyExistsError
    end
    raise ex unless Dir.exists?(dir)
  end

  # Delete the directory standing where the FILE `path` goes, when all it
  # holds is a previous build's output: the counterpart of
  # `remove_stale_file_in_the_way` for an output that turned from a directory
  # into a file (the page `legacy.html/` is gone and the alias stub
  # `legacy.html` now wins its path). Finalize prunes the old files only
  # after the render, so the write failed until the tree was wiped by hand.
  # True when it was removed.
  private def remove_stale_dir_in_the_way(path : String, &block : String -> Bool) : Bool
    return false unless kept = @kept_output_dir
    return false unless retired_output_directory?(path, kept, &block)
    FileUtils.rm_rf(path)
    true
  end

  private def retired_output_directory?(path : String, output_dir : String, & : String -> Bool) : Bool
    return false unless File.info?(path, follow_symlinks: false).try(&.directory?)
    return false unless Utils::OutputGuard.safe_to_delete_directory?(path, output_dir)
    claims = generated_output_claims.map { |claim| File.expand_path(claim) }.to_set
    pending = [path]
    until pending.empty?
      dir = pending.pop
      Dir.each_child(dir) do |name|
        entry = File.join(dir, name)
        info = File.info?(entry, follow_symlinks: false)
        if info.try(&.directory?)
          pending << entry
        else
          return false unless info.try(&.file?)
          return false if written_this_build?(entry) || claims.includes?(File.expand_path(entry))
          return false unless yield entry
        end
      end
    end
    true
  end

  # Delete the regular file standing at `dir` or one of its ancestors, when
  # it is a previous build's output: neither written nor claimed by this
  # build (an unchanged static copy is skipped, not rewritten, but still
  # published). True when one was removed.
  private def remove_stale_file_in_the_way(dir : String, &retired : String -> Bool) : Bool
    return false unless kept = @kept_output_dir
    path = dir
    while Utils::OutputGuard.within_output_dir?(path, kept)
      if File.info?(path, follow_symlinks: false).try(&.file?)
        target = File.expand_path(path)
        return false if written_this_build?(path) || generated_output_claims.any? { |claim| File.expand_path(claim) == target }
        return false unless Utils::OutputGuard.safe_to_delete_file?(path, kept)
        return false unless retired.call(path)
        begin
          File.delete(path)
        rescue ex : File::Error
          # A parallel render worker removed it first — and may already have
          # made its own directory there, which unlink refuses (EPERM or
          # EISDIR, not ENOENT). Either way the caller's retry decides. A
          # file still standing there could not be deleted for a real reason
          # (a read-only parent): that error names the cause, not the mkdir.
          raise ex if File.info?(path, follow_symlinks: false).try { |info| !info.directory? }
        end
        return true
      end
      parent = File.dirname(path)
      break if parent == path
      path = parent
    end
    false
  end
end
