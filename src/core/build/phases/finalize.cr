# Phase: Finalize — stale-output pruning, cache save
#
# Handles the final phase of the build lifecycle:
# removing output a page no longer claims, then persisting the build cache
# to disk for future incremental builds.

module Hwaro::Core::Build::Phases::Finalize
  private def execute_finalize_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    profiler.start_phase("Finalize")
    result = @lifecycle.run_phase(Lifecycle::Phase::Finalize, ctx) do
      build_cache = @cache || raise "Cache not initialized"
      # Claimed before the prune so a `--cache` build keeps the headers file.
      claim_csp_headers_file(ctx)
      # `sw.js` and `manifest.json` are written AFTER this phase (see
      # PwaHooks), so they are claimed here: unclaimed, nothing removed
      # them once `[pwa]` was switched off, and the stale service worker
      # kept being published.
      @config.try do |config|
        Content::Seo::Pwa.published_outputs(config, ctx.options.output_dir).each { |path| claim_generated_output(path) }
      end
      # Serve rebuilds keep their output directory; see
      # `sweep_stale_derived_outputs` (a no-op on the first build).
      sweep_stale_derived_outputs(ctx.options.output_dir)
      if ctx.options.cache
        prune_orphaned_cached_outputs(ctx, build_cache)
        overlaps = @generated_claims_mutex.synchronize do
          @static_content_overlaps.map { |path| Utils::PathUtils.relative_file_path(path, ctx.options.output_dir) }.sort!
        end
        build_cache.record_static_content_overlaps(overlaps)
      end
      # With `--cache` too: the cache file knows nothing of what a serve
      # rebuild wrote before it failed (it saved none), the builder does.
      # A no-op on a process's first build.
      prune_unclaimed_generated_outputs(ctx)
      @prune_baselines_pending = false
      # Files a failed serve pass relocated away from (a no-op otherwise).
      settle_page_outputs(ctx.options.output_dir)
      # After the prune, so only live pages are hashed; after every writer,
      # so the hashes cover the final bytes.
      apply_csp(ctx)
      # Cache hits and fast-start's deferred pages were not rendered here.
      stats_cache = build_cache if ctx.options.cache && !ctx.options.serve_mode
      write_html_stats(complete: ctx.stats.cache_hits == 0 && @deferred_pages.try(&.empty?) != false, cache: stats_cache)
    end
    # AfterFinalize also writes output (for example, the service worker).
    # Publish the cache only after those hooks succeed.
    # Fast start still has pages to write. The deferred pass saves the cache.
    @cache.try(&.save) if ctx.options.cache && result == Lifecycle::HookResult::Continue && !has_deferred_pages?
    profiler.end_phase
    result
  end

  # Delete the output of pages that vanished since the last `--cache` build.
  #
  # A cold build starts from an empty output directory, so a removed page's
  # HTML goes with it. `--cache` keeps the directory (that is the point), and
  # the render phase only ever walks pages that still exist — so the file of a
  # page that was deleted, renamed, flipped to `draft`, passed its `expires`
  # date, or turned `render = false` stayed in `public/`, kept answering 200
  # and shipped with the next `hwaro deploy`. `hwaro serve` already prunes
  # exactly this (see `stale_outputs_for_removed`); the cold `--cache` path
  # never did.
  #
  # The cache is the only record of the previous build, and it holds one entry
  # per source file with the primary output it wrote plus its `[outputs]`
  # siblings — so the entries no live page claims name the files to remove.
  # Two guards before anything is deleted:
  #
  #   * outputs the CURRENT site claims are filtered out, so a source moved
  #     onto the same URL (`foo.md` -> `foo/index.md`) can't delete the file
  #     this build just rewrote;
  #   * `delete_orphaned_outputs` refuses any path outside the output dir, so
  #     an entry left over from a build with a different `-o` is skipped
  #     rather than followed.
  #
  # Beyond the entries themselves, the files this build claimed
  # (`Builder#claim_generated_output`) are diffed against what the previous
  # build claimed. Those are every output no cache ENTRY covers: the taxonomy
  # index/term pages, their pagination pages and their feeds, every AMP
  # mirror, the `static/` copies, the `[content.files]`/raw copies, page
  # bundle assets, and the fingerprinted asset bundles — none of which any
  # page's entry records, so before this a deleted `static/` file and every
  # historical `main.<hash>.css` stayed published forever on a `--cache`
  # build. Auto-generated OG images prune a removed page's image against their
  # own manifest, in the generator that writes them; they and the responsive
  # image variants are also claimed, so switching either feature off (or
  # skipping it by flag) removes what it published.
  private def prune_orphaned_cached_outputs(ctx : Lifecycle::BuildContext, build_cache : Cache) : Nil
    return unless build_cache.enabled?
    output_dir = ctx.options.output_dir

    # A page still writing output keeps its cache entry and protects the
    # files it owns. Keep the eligible pages so we only resolve their full
    # output sets if there is something to respell or delete.
    cwd = output_cwd
    pages = ctx.all_pages
    live = Set(String).new(initial_capacity: pages.size)
    live_pages = Array(Models::Page).new(pages.size)
    pages.each do |page|
      # A synthesized page has no source file and therefore no cache entry —
      # claim its outputs like any other source-less output instead, so the
      # page of a record that later disappears from the data is pruned by the
      # claims diff below rather than published forever.
      # `render = false` and a URL that escapes the output dir write nothing,
      # so the file they wrote on an earlier build is stale now.
      if page.synthesized?
        # Claims are diffed relative to the output directory (see
        # `stale_generated_outputs`), while page output paths are absolute.
        root = File.expand_path(output_dir, cwd)
        each_page_output_path(page, output_dir) do |path|
          relative = Path[File.expand_path(path, cwd)].relative_to(root).to_s
          claim_generated_output(File.join(output_dir, relative)) unless Utils::PathUtils.escapes_parent?(relative)
        end
        next
      end
      next unless page.render
      # A collision loser writes nothing either (the winner owns its URL), so
      # the file its entry recorded before it moved onto that URL is stale.
      next if page.output_suppressed
      source, output = cache_paths_for(page, output_dir)
      next unless output
      live << source
      live_pages << page
    end

    owned : Set(String)? = nil
    respell_folded_output_dirs(output_dir) do
      owned = cached_prune_owned_outputs(live_pages, output_dir, cwd)
    end

    # Entries that survived but moved (a `slug`/`path`/permalink edit) leave
    # their previous file behind too; #update collected those as it went.
    stale = build_cache.prune_entries_not_in(live)
    stale.concat(build_cache.take_orphaned_outputs)
    stale.concat(stale_generated_outputs(build_cache, output_dir))
    return if stale.empty?

    # Everything this build still claims survives: the pages' own outputs, and
    # every file the surviving cache entries record. That second set is what
    # keeps a whole-cache invalidation — a config edit, `--full` — from
    # deleting files it only discarded the bookkeeping for.
    owned ||= cached_prune_owned_outputs(live_pages, output_dir, cwd)
    current_files = build_cache.current_output_files
    still_written = Set(String).new(initial_capacity: current_files.size)
    current_files.each { |path| still_written << protected_output_key(path, cwd) }
    # Filtered AFTER the source-less list is added, not before. A claimed path
    # and a page output can name the same file — `static/posts/x/index.html`
    # publishes exactly where the page `posts/x.md` renders — and a file this
    # build WROTE must never be deleted because some other bookkeeping stopped
    # claiming it.
    stale.reject! do |path|
      key = protected_output_key(path, cwd)
      next true if owned.includes?(key) || still_written.includes?(key)
      # Last line of defence: a file THIS build wrote is live, whatever the
      # bookkeeping says. `static/robots.txt` and the generated `robots.txt`
      # are one file, and only the static side is claimed — so deleting the
      # source would have taken the generated output with it. Same for
      # `static/404.html`, `static/manifest.json` and every other shadowed
      # generator surface.
      #
      # A generator that SKIPPED writing on this warm build (sitemap, llms and
      # the search index skip when the file is already there) leaves the
      # shadowing copy looking unwritten, so it is pruned — and the same
      # generator, now finding the file missing, writes it again on the next
      # build. One build without it, never a permanent loss.
      written_this_build?(path)
    end
    stale.uniq!
    return if stale.empty?

    # Nor a file this build CLAIMS. Static and bundle-asset copies keep their
    # source mtime, so `written_this_build?` reads them as unwritten: an
    # alias stub that stopped shadowing `static/legacy/index.html` was pruned
    # together with the static copy now at its path. And on a case-folding
    # filesystem a section renamed by case only (`docs/` -> `Docs/`) leaves
    # stale entries and claims spelled the old way that name the SAME files
    # this build publishes; deleting the old spelling deleted the live copy.
    # Same keep (exact, or the same file under another case) as the serve
    # prune.
    exact = Set(String).new
    folded = {} of String => Array(String)
    (owned | still_written | generated_output_claims).each { |path| keep_output(path, cwd, exact, folded) }
    respell = Set(String).new
    stale.reject! { |path| kept_output?(path, cwd, exact, folded, respell) }
    respell_folded_output_dirs(output_dir, leaves: true) { respell } unless respell.empty?
    return if stale.empty?

    delete_orphaned_outputs(stale, output_dir)
  end

  private def cached_prune_owned_outputs(pages : Array(Models::Page), output_dir : String, cwd : String) : Set(String)
    owned = Set(String).new
    pages.each do |page|
      each_page_output_path(page, output_dir) { |path| owned << protected_output_key(path, cwd) }
    end
    owned
  end

  # On a case-insensitive filesystem (macOS, Windows) a `--cache` build that
  # writes a case-renamed page (`Foo.md` -> `foo.md`) lands in the EXISTING
  # `public/posts/Foo/` directory, which keeps its old spelling: the tree no
  # longer matches the page URL (`/posts/foo/`) and 404s once it is deployed
  # to a case-sensitive host, while a cold build spells it correctly. Rename
  # each directory on the way to a file this build owns to the spelling the
  # page URL asks for. Runs after the render, so no worker is writing into the
  # directory; only directories are touched, since a file replaced by rename
  # already takes the new name. `leaves` respells the files themselves too:
  # a static or bundle-asset copy is skipped when unchanged or rewritten in
  # place, never renamed, so a case-renamed source (`Logo.png` -> `logo.png`)
  # kept the old spelling. Callers pass it only for the case-folded keeps,
  # never for every page output. A no-op everywhere the probe says the
  # filesystem is case-sensitive.
  private def respell_folded_output_dirs(output_dir : String, leaves : Bool = false, & : -> Set(String)) : Nil
    # expand_path keeps the trailing separator of `-o public/`.
    root = Utils::PathUtils.chomp_separator(File.expand_path(output_dir))
    return unless Dir.exists?(root) && Utils::PathUtils.case_folding_fs?(root)

    dirs = Set(String).new
    yield.each do |file|
      dir = leaves ? file : File.dirname(file)
      while dir.starts_with?("#{root}/")
        break unless dirs.add?(dir)
        dir = File.dirname(dir)
      end
    end

    # A Set per parent: the usual answer is "spelled as asked", and one
    # section holds a directory per page — an Array made that membership
    # test a scan of the whole section for every page (20k pages: 200M
    # string compares, a third of a warm build).
    listing = {} of String => Set(String)
    dirs.to_a.sort_by!(&.size).each do |dir|
      parent = File.dirname(dir)
      name = File.basename(dir)
      children = listing[parent] ||= Dir.children(parent).to_set
      next if children.includes?(name)
      key = Utils::PathUtils.output_fold_key(name)
      next unless actual = children.find { |child| Utils::PathUtils.output_fold_key(child) == key }
      tmp = File.join(parent, "hwaro-respell-#{Process.pid}.tmp")
      File.rename(File.join(parent, actual), tmp)
      File.rename(tmp, dir)
      children.delete(actual)
      children << name
    end
  rescue ex : File::Error
    Logger.debug "Could not respell output directories: #{ex.message}"
  end

  # The cacheless counterpart of the `stale_generated_outputs` half of the
  # prune above, for a builder that runs more than one build into the same
  # output directory — the `hwaro serve` session, whose rebuilds keep the
  # directory. Diffs this build's claims against the ones the builder held
  # when this build started (`@previous_generated_claims`), through the keep
  # set of `prune_unclaimed_outputs`. A one-shot cold build has no previous
  # claims and prunes nothing.
  #
  # The previous site's page outputs (`@previous_page_outputs`) go through the
  # same filter: a page this build moved, drafted or stopped rendering left
  # its old file behind otherwise.
  private def prune_unclaimed_generated_outputs(ctx : Lifecycle::BuildContext) : Nil
    previous = @generated_claims_mutex.synchronize { @previous_generated_claims } | @previous_page_outputs
    return if previous.empty?
    # Page outputs, stubs, this build's claims, this build's writes and live
    # source copies are all kept by the shared choke point.
    prune_unclaimed_outputs(previous.to_a.sort!, ctx.options.output_dir)
  end

  # Comparison key for "is this file still written by this build?".
  #
  # The two sides reach this filter in different spellings: cache entries and
  # `get_output_path` store the ABSOLUTE path `OutputGuard.safe_output_path`
  # canonicalizes to, while the generated-output claims are rebuilt from paths
  # stored relative to the output directory. Comparing them verbatim silently
  # matched nothing, so a static copy and the page that publishes the same URL
  # could not protect each other. A path with no canonical form (an embedded
  # NUL — `expand_path` raises) falls back to itself: it matches nothing,
  # which leaves it in the stale list where `delete_orphaned_outputs`'s own
  # containment guard is the decider.
  private def protected_output_key(path : String, cwd : String) : String
    File.expand_path(path, cwd)
  rescue ArgumentError
    path
  end

  # The source-less generated outputs the previous build produced and this one
  # no longer claims — a taxonomy term whose last post was deleted, and its
  # feed and pagination pages. Records this build's claims on the way out, so
  # the next build can do the same.
  #
  # Only a path a previous build actually claimed can appear here: a generator
  # that reports nothing keeps today's behaviour (its output lingers) instead
  # of having files deleted out from under it. Paths are stored relative to
  # the output directory, so a workspace that moved — or an `-o` spelled
  # absolutely one day and relatively the next — still matches.
  private def stale_generated_outputs(build_cache : Cache, output_dir : String) : Array(String)
    # Project directly into the sorted cache list without copying the
    # entire set of claims first. All producers have joined at this point.
    claimed = @generated_claims_mutex.synchronize do
      @generated_output_claims.compact_map do |path|
        Utils::PathUtils.relative_file_path(path, output_dir) rescue nil
      end
    end.sort!
    previous = build_cache.record_generated_outputs(claimed)
    return [] of String unless previous && !previous.empty?
    current = claimed.to_set
    previous.compact_map { |relative| File.join(output_dir, relative) unless current.includes?(relative) }
  end

  # `[csp]` is on for this build: enabled, and never under `hwaro serve`,
  # whose live-reload client and error overlay are inline.
  private def csp_config(ctx : Lifecycle::BuildContext) : Models::CspConfig?
    return if ctx.options.serve_mode
    @config.try(&.csp).try { |csp| csp if csp.enabled }
  end

  private def claim_csp_headers_file(ctx : Lifecycle::BuildContext) : Nil
    csp = csp_config(ctx)
    return if csp.nil? || csp.meta?
    claim_generated_output(File.join(ctx.options.output_dir, csp.headers_file))
  end

  private def apply_csp(ctx : Lifecycle::BuildContext) : Nil
    @csp_result = nil
    return unless csp_config(ctx) && (config = @config)
    output_dir = ctx.options.output_dir
    # `[content.files]` HTML is published verbatim, like `static/`.
    raw = Set(String).new(initial_capacity: ctx.raw_files.size)
    ctx.raw_files.each { |file| raw << File.expand_path(File.join(output_dir, Utils::PathUtils.nfc(file.relative_path))) }
    # So are a page bundle's assets, copied from `content/<bundle>/`.
    ctx.all_pages.each do |page|
      next if page.assets.empty?
      bundle_asset_destinations(page, output_dir).try &.each { |_, dest| raw << File.expand_path(dest) }
    end
    @csp_result = Csp.apply(config, output_dir, raw, ctx.options.parallel)
  end
end
