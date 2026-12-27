# Render phase — phase entry, priority split and streaming mode.
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  # A cold cached build needs all these tables together. Allocate the
  # contiguous buffers before automatic excerpts fragment the heap. Only
  # storage crosses the transform hooks, never a prior ownership decision.
  class RenderTables
    getter winners : Hash(String, String)
    getter files : Hash(String, String)
    getter folded : Hash(String, String)
    getter links : Hash(String, Models::Page)
    getter relations : Hash(String, String)
    getter derived : Hash(String, Array(String))

    def initialize(count : Int32, outputs : Int32)
      @winners = Hash(String, String).new(initial_capacity: outputs)
      @files = Hash(String, String).new(initial_capacity: outputs)
      @folded = Hash(String, String).new(initial_capacity: outputs)
      @links = Hash(String, Models::Page).new(initial_capacity: count)
      @relations = Hash(String, String).new(initial_capacity: count)
      @derived = Hash(String, Array(String)).new(initial_capacity: outputs)
    end
  end

  private def execute_render_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    site = @site || raise "Site not initialized"
    templates = @templates || raise "Templates not loaded"
    build_cache = @cache || raise "Cache not initialized"
    output_dir = ctx.options.output_dir
    cache_enabled = ctx.options.cache
    parallel = ctx.options.parallel
    minify = ctx.options.minify
    highlight = ctx.options.highlight
    verbose = ctx.options.verbose

    # Reading views need every chapter before the first write pass.
    fast_start = ctx.options.fast_start && site.config.outputs.print_sections.empty?
    # Set once before the workers start. Profiling records rendered byte sizes.
    @discard_page_bodies = @release_unused_content && ctx.options.serve_mode && !profiler.enabled? && !generated_outputs_read_content?(site)
    all_pages = ctx.all_pages

    # Filter pages for caching. Listing pages (homepage, section indexes,
    # archives, taxonomy widgets) render content derived from the global
    # page/section set even when their own source is unchanged, so fold a
    # fingerprint of those sets into the rebuild decision.
    @unpublished_pages.set(0)
    @published_pages.set(0)
    # Claim a deterministic owner for every output URL (slug collisions and
    # alias collisions) — under parallel render the colliding file's bytes
    # used to be whichever worker finished last, flapping run-to-run. First:
    # a loser publishes no bundle files (withheld_bundle_dirs) or asset URLs.
    tables = @reserved_render_tables
    @reserved_render_tables = nil
    @output_url_winners = compute_output_url_winners(all_pages, tables)
    record_markdown_source_aux_directories(site, templates, output_dir)
    validate_pagination_output_directories(site, templates, output_dir)
    validate_format_output_directories(all_pages, site.config, output_dir)
    publish_asset_sources(ctx)
    reclaim_markdown_source_destinations(all_pages, output_dir)
    if markdown_source_copy?
      render_page_summaries(all_pages, site, templates, highlight && site.config.highlight.enabled, images_ready: false,
        cache: ctx.options.serve_mode ? nil : @cache)
      @cache_manager.clear("page_crinja_value", "section_pages_crinja", "section_assets_crinja",
        "series_crinja", "ancestors_crinja", "related_posts_crinja", reset_stats: false)
      aggregate_site_authors(site)
    end

    # What templates read outside the tracked files (see render_inputs.cr):
    # compared BEFORE the filter, so a change re-renders every page.
    render_globals = ""
    render_input_values = {} of String => String
    if cache_enabled
      # Reads from before this render (a serve session's incremental passes)
      # are not this build's.
      Content::Processors::TemplateEngine.take_render_reads
      # Except this build's include reads: the summaries expanded (and
      # memoised, see expanded_raw_content) them before the render started.
      include_sources.each { |path| Content::Processors::TemplateEngine.record_file_read(path) }
      record_clock_variable_reads(templates)
      render_globals = render_globals_digest(site.config, ctx.options.cache_busting)
      build_cache.check_render_inputs(render_inputs_digest(render_globals, build_cache.render_input_keys, render_input_values))
    end
    listing_fields = cache_enabled ? listing_page_fields(templates) : Builder::ListingPageFields.new(false, false)
    # Sections too: a section's page list carries its child sections as
    # entries (Site#pages_for_section), so a sibling list or a parent
    # listing prints a subsection's title, `[extra]` and excerpt — fields
    # the section-set fingerprint does not carry, and readers of `.pages`
    # that are not section-set dependent never consult anyway.
    page_set_fp = cache_enabled ? compute_page_set_fingerprint(site.pages + site.sections, listing_fields) : ""
    section_set_fp = cache_enabled ? compute_section_set_fingerprint(site.sections, !site.config.menus_auto_sections.nil?) : ""
    pages_to_build = if cache_enabled
                       filtered = filter_changed_pages(all_pages, output_dir, build_cache, templates, site, page_set_fp, section_set_fp, tables)
                       # Publish the set-change signal for the Generate phase
                       # BEFORE recording overwrites the stored fingerprints.
                       ctx.page_or_section_set_changed =
                         build_cache.page_set_changed?(page_set_fp) || build_cache.section_set_changed?(section_set_fp)
                       # Don't record under fast-start: deferred listing pages
                       # render in a later pass, so persisting the new fingerprint
                       # now would let the next build skip them while stale.
                       build_cache.record_set_fingerprints(page_set_fp, section_set_fp) unless fast_start
                       # A CLI build can reconstruct the manifest from its
                       # per-output selector cache. A legacy cache needs one
                       # render to seed it. Serve extends the prior manifest.
                       hydrate_stats = if ctx.options.serve_mode
                                         !Utils::HtmlStats.valid_file?(Utils::HtmlStats::FILE)
                                       else
                                         build_cache.html_stats_outputs.nil?
                                       end if @html_stats
                       if hydrate_stats
                         all_pages
                       else
                         filtered
                       end
                     else
                       all_pages
                     end

    # The filter also visits headless content and URL collision losers.
    # They cannot write a page, so a missing entry for them is not a rebuild.
    if reasons = build_cache.rebuild_reasons
      pages_to_build.each do |page|
        if !page.render || page.output_suppressed
          reasons.delete(page.path)
        elsif reasons[page.path]? == "template_changed" && (changed = build_cache.changed_templates) && (deps = @template_deps)
          roots = [determine_template(page, templates, site)]
          roots.concat(page_shortcode_templates(page))
          effective_output_formats(page, site.config).each do |format|
            roots << determine_format_template(page, format, templates, site)
          end
          build_cache.record_page_template_changes(page.path, deps.changed_sources(roots, changed))
        elsif hydrate_stats
          reasons[page.path] ||= "html_stats_missing"
        end
      end
    end

    if cache_enabled && pages_to_build.size < all_pages.size
      # Surfaced as the receipt's "render … · N cached" detail instead of an
      # inline line.
      ctx.stats.cache_hits = all_pages.size - pages_to_build.size
    end
    rendered_every_page = pages_to_build.size == all_pages.size

    # Determine if syntax highlighting should be used
    # Config setting takes precedence, but can be overridden by CLI flag
    use_highlight = highlight && (site.config.highlight.enabled)

    error_overlay = ctx.options.error_overlay

    # Fast-start mode: render only homepage + most recent N pages on this
    # pass and stash the rest on the Builder so a background fiber in
    # `serve` can render them after the server is already accepting
    # connections. Has no effect outside of `hwaro serve --fast-start`.
    #
    # Critically, the priority set is published on `ctx.priority_pages`
    # BEFORE BeforeRender hooks run so OG image generation and image
    # resizing (the dominant cost on large sites) only run for the
    # priority subset on the cold pass. Without this they iterated
    # `ctx.all_pages` and ate the savings the render-phase filter was
    # supposed to deliver — fast-start was indistinguishable from a
    # normal serve cold start. The background pass re-runs those hooks
    # for the rest, then renders the deferred pages.
    if fast_start
      priority, deferred = split_priority_pages(pages_to_build, ctx.options.fast_start_count)
      @deferred_pages = deferred
      # Held for render_deferred only, which never runs with nothing deferred.
      @priority_pages = deferred.empty? ? [] of Models::Page : priority
      if !deferred.empty?
        Logger.info "  Fast-start: rendering #{priority.size} priority page(s) up front, deferring #{deferred.size} for background render."
        # NOTE — both `priority_pages` and `partial_render` are consumed
        # by BeforeRender hooks below (`og_image:generate`,
        # `image:resize`). Don't move these assignments after
        # `run_phase` or those hooks will fall back to the all-pages
        # path and `--fast-start` becomes a no-op again.
        ctx.priority_pages = priority
        ctx.partial_render = true
      else
        ctx.priority_pages = nil
        ctx.partial_render = false
      end
      pages_to_build = priority
    else
      @deferred_pages = nil
      @priority_pages = [] of Models::Page
      ctx.priority_pages = nil
      ctx.partial_render = false
    end

    profiler.start_phase("Render")
    result = @lifecycle.run_phase(Lifecycle::Phase::Render, ctx) do
      Logger.status_phase(pages_to_build.size > 0 ? "render #{pages_to_build.size} pages" : "render")
      global_vars = build_render_globals(site, ctx.options.cache_busting)
      # The BeforeRender image hooks just filled the resize map.
      if rerender_image_summaries(all_pages, site, templates, use_highlight, global_vars)
        global_vars = build_render_globals(site, ctx.options.cache_busting)
      end
      # Stash for the Write phase's 404 page (see @render_global_vars).
      @render_global_vars = global_vars
      @pages_by_path = build_pages_by_path(site, tables.try(&.links))
      if cache_enabled && rendered_every_page
        outputs = pages_to_build.count { |page| page.render && !page.output_suppressed && !page.synthesized? }
        build_cache.reserve_render_entries(outputs) unless tables
        # Even a page with no aliases records an empty array to retire
        # outputs from its previous render. Reserve before worker fan-out.
        @page_derived_mutex.synchronize do
          if @derived_outputs_this_pass.empty? && outputs > 0
            @derived_outputs_this_pass = tables.try(&.derived) || Hash(String, Array(String)).new(initial_capacity: outputs)
          end
        end
        # Kept trees memoize one directory per pretty URL. Size the empty
        # set before workers start so it never has to grow under their lock
        # for the common case. Fresh trees bypass the memo on page writes.
        if !@output_tree_fresh && @created_dirs.empty? && outputs > 0
          @created_dirs = Set(String).new(initial_capacity: outputs)
        end
      end
      # Freeze the Crinja value caches for the fan-out so workers read them
      # lock-free (see @crinja_caches_frozen). Streaming mode is excluded:
      # it clears these caches every Nth batch and relies on lazy refill,
      # which needs the locked read-write path.
      unless ctx.options.streaming?
        prewarm_crinja_caches(site, pages_to_build)
        @crinja_caches_frozen = true
      end
      begin
        count = if ctx.options.streaming?
                  render_streaming(pages_to_build, site, templates, output_dir, minify, build_cache, use_highlight, verbose, global_vars, error_overlay, parallel, ctx.options.batch_size, !generated_outputs_read_content?(site),
                    may_skip_final_gc: !ctx.options.serve_mode && ctx.options.memory_limit.nil?)
                elsif parallel && pages_to_build.size > 1
                  process_files_parallel(pages_to_build, site, templates, output_dir, minify, build_cache, use_highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
                else
                  process_files_sequential(pages_to_build, site, templates, output_dir, minify, build_cache, use_highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
                end
        # A page whose URL no sink could write is not a built page, however
        # far it got through rendering.
        # `count` is already the number of pages that wrote a file (see
        # process_files_*); the refusals are surfaced separately.
        ctx.stats.pages_rendered = count
        clear_filter_relations_hashes(keep: @deferred_pages)
        ctx.stats.pages_unpublished = @unpublished_pages.get
        # Pages the cache skipped still feed the Generate phase (search index,
        # feeds read `page.content`), so give them the content a real render
        # would have produced — unless nothing downstream is going to read it
        # (see `cached_content_needed?`), in which case the work is wasted.
        # Fast-start's deferred pages are excluded: they render for real in
        # the background pass.
        #
        # Streaming is NOT excluded. `--stream --cache` skipped this
        # entirely, so a warm streamed build shipped raw `{% shortcode %}`
        # markup, unresolved `@/` links and un-prefixed subpath URLs into
        # search.json and every feed — exactly the corruption this pass
        # exists to prevent, on the one mode still doing it. The memory
        # argument for skipping doesn't hold either: streaming only releases
        # rendered bodies when NOTHING downstream reads them back
        # (`generated_outputs_read_content?`, see render_streaming's
        # `release_content`), and that is precisely the case where hydration
        # would be pointless — so gate on the same predicate instead of on
        # the mode. A `[links] broken_anchors` check reads them too: anchor
        # links are collected by this content pass.
        if cache_enabled && pages_to_build.size < all_pages.size
          skipped = pages_to_build.empty? ? all_pages : all_pages - pages_to_build
          if deferred = @deferred_pages
            skipped -= deferred unless deferred.empty?
          end
          if (!ctx.options.streaming? || generated_outputs_read_content?(site) || site.config.links.broken_anchors != "ignore") &&
             cached_content_needed?(ctx, site)
            hydrate_cached_page_content(skipped, site, templates, use_highlight, global_vars, parallel)
          end
        end
        render_term_bodies(site.sections, site, templates, use_highlight, global_vars, parallel)
        # A cached `redirect_to = "@/…"` stub is not regenerated, so its
        # unresolved target went unreported after the first warm build, and
        # `[links] broken_internal = "error"` let it pass, while a cold build
        # reports it every time (body `@/` links are reported on every build).
        skipped.try &.each do |page|
          target = page.redirect_to
          resolve_redirect_target(page, site, target) if page.render && target && target.starts_with?("@/")
        end
        # Strict [links] broken_internal = "error": fail the phase with one
        # aggregated error after the whole fan-out so every offender is
        # listed. The lifecycle manager re-raises HwaroError unchanged
        # (exit code 5 for build/CI; serve's watcher surfaces the overlay).
        raise_on_broken_internal_links!(output_dir)
      ensure
        @crinja_caches_frozen = false
      end
    end
    # Persist this build's reads. When every page rendered they ARE the
    # site's reads; otherwise the cached pages still depend on the last
    # build's, so keep those too. Deferred under fast-start, like the set
    # fingerprints: render_deferred records both once its pages are written.
    @render_reads_state = nil
    if cache_enabled
      @deferred_cache_keys = nil
      if fast_start && has_deferred_pages?
        @deferred_cache_keys = {page_set_fp, section_set_fp, render_globals, render_input_values, rendered_every_page}
      else
        build_cache.record_set_fingerprints(page_set_fp, section_set_fp) if fast_start
        record_render_reads(build_cache, render_globals, render_input_values, rendered_every_page)
        @render_reads_state = {render_globals, render_input_values} unless ctx.options.serve_mode
      end
    end
    profiler.end_phase
    result
  end

  private def record_render_reads(build_cache : Cache, render_globals : String, render_input_values : Hash(String, String), rendered_every_page : Bool) : Nil
    reads = Content::Processors::TemplateEngine.take_render_reads
    reads.concat(build_cache.render_input_keys) unless rendered_every_page
    keys = reads.to_a.sort!
    digest = render_inputs_digest(render_globals, keys, render_input_values)
    build_cache.record_render_inputs(digest, stamped_render_input_keys(keys, render_input_values))
  end

  # Pick a "priority" subset of pages for fast-start: the homepage and
  # shallow section indexes (depth ≤ 1) plus the N most recent regular
  # pages by `date` descending. Pages without a date sort last.
  #
  # Earlier iterations included every `is_index` page, but on real sites
  # that pulls in deeply-nested `_index.md` files (e.g.
  # `archive/dev/crystal/_index.md`) plus every `index.md` page-bundle
  # leaf — on a 1k-page site this ballooned the priority set to 200+
  # pages and wiped out the win, since OG image generation and image
  # resize were still running for the whole subset. Section listings
  # for deep archive folders are exactly the pages users don't hit
  # first; live-reload will refresh any tab parked on one once the
  # background pass finishes.
  PRIORITY_MAX_SECTION_DEPTH = 1

  protected def split_priority_pages(
    pages : Array(Models::Page),
    count : Int32,
  ) : {Array(Models::Page), Array(Models::Page)}
    return {pages, [] of Models::Page} if pages.size <= count

    priority = Set(Models::Page).new
    regulars = [] of Models::Page

    pages.each do |page|
      if priority_section_index?(page)
        priority << page
      else
        regulars << page
      end
    end

    # Sort by date descending, nil dates last
    regulars.sort! do |a, b|
      ad = a.date
      bd = b.date
      if ad && bd
        bd <=> ad
      elsif ad
        -1
      elsif bd
        1
      else
        0
      end
    end

    Math.min(count, regulars.size).times { |i| priority << regulars[i] }

    pages.partition { |p| priority.includes?(p) }
  end

  # Treat only the root section index and depth-1 section indexes as
  # always-priority. `Page#is_index` is also true for `index.md`
  # page-bundle leaves (regular posts that live alongside their
  # assets) — those should compete with other regulars for the
  # `fast_start_count` slots, not bypass the limit.
  private def priority_section_index?(page : Models::Page) : Bool
    return false unless page.is_a?(Models::Section)
    section = page.section
    return true if section.empty?
    section.count('/') < PRIORITY_MAX_SECTION_DEPTH
  end

  private def render_streaming(
    pages : Array(Models::Page),
    site : Models::Site,
    templates : Hash(String, String),
    output_dir : String,
    minify : Bool,
    build_cache : Cache,
    use_highlight : Bool,
    verbose : Bool,
    global_vars : Hash(String, Crinja::Value),
    error_overlay : Bool,
    parallel : Bool,
    batch_size : Int32,
    release_content : Bool,
    may_skip_final_gc : Bool = false,
  ) : Int32
    total_count = 0
    batch_num = 0
    remaining = pages.size

    # Create the per-worker Crinja envs and compiled-template caches ONCE
    # for the whole streaming render — every batch used to rebuild
    # worker_count envs and re-parse the shared template ASTs from empty
    # caches (worker_count × batch_count setup cost). Sized for the first
    # batch, which each_slice guarantees is the largest.
    env_pool : Array(Crinja)? = nil
    template_cache_pool : Array(Hash(UInt64, Crinja::Template))? = nil
    if parallel && pages.size > 1
      pool_size = render_worker_count(pages, site, templates, Math.min(batch_size, pages.size))
      env_pool = Array.new(pool_size) { create_fresh_crinja_env }
      template_cache_pool = Array.new(pool_size) { {} of UInt64 => Crinja::Template }
    end

    pages.each_slice(batch_size) do |batch|
      batch_num += 1
      remaining -= batch.size
      Logger.debug "  Streaming batch #{batch_num} (#{batch.size} pages)"

      count = if parallel && batch.size > 1
                process_files_parallel(batch, site, templates, output_dir, minify, build_cache, use_highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler, env_pool: env_pool, template_cache_pool: template_cache_pool)
              else
                process_files_sequential(batch, site, templates, output_dir, minify, build_cache, use_highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
              end
      total_count += count

      # Release the rendered HTML strings for this batch immediately — the
      # primary mechanism for keeping peak memory low. Only safe when no
      # Generate-phase output reads `page.content` back
      # (`generated_outputs_read_content?`): the fallback those generators
      # use is a markdown-only re-render of `raw_content`, so releasing
      # under them shipped raw `{% shortcode %}` markup, unresolved `@/`
      # links and un-prefixed subpath URLs into search.json and every feed.
      batch.each(&.content=("")) if release_content

      # Only do the heavier cache invalidation + full GC on every Nth batch.
      # This significantly reduces overhead compared to doing it on every batch,
      # while still preventing unbounded growth of cached Crinja values on
      # extremely large sites.
      if batch_num % STREAMING_CLEAR_INTERVAL == 0
        # Sequential batches (including singletons with parallel enabled)
        # compile into the builder's cache instead of the worker pool.
        @cache_manager.clear(
          "compiled_templates",
          "page_crinja_value",
          "section_pages_crinja",
          "section_assets_crinja",
          "series_crinja",
          "ancestors_crinja",
          "related_posts_crinja",
          reset_stats: false,
        )
        # Workers can each retain one AST per distinct layout and escape
        # mode, even for templates only used by an earlier batch.
        template_cache_pool.try(&.each(&.clear))
        # Keep intermediate batches, serve and explicit limits on the
        # regular cadence. A full build also checks after Generate.
        collect_streaming_garbage(force: !may_skip_final_gc || remaining > 0)
      end
    end

    total_count
  end

  # A natural collection can fall just before either end-of-build
  # checkpoint. Avoid scanning the live set again after little allocation,
  # but keep the pre-Generate collection when enough garbage has built up
  # that deferring it could force the heap to grow.
  private def collect_streaming_garbage(*, force : Bool) : Nil
    unless force
      stats = GC.stats
      return if stats.bytes_since_gc < stats.heap_size // 16
    end
    GC.collect
  end
end
