# Builder — serve-mode incremental strategies (re-parse, re-render, deferred fast-start pages).
#
# Reopens `Core::Build::Builder`; builder.cr keeps the require order, the
# phase includes, every ivar and the cold-build `run`. Parts only reopen the
# class: no requires, no load-time statements
# (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Core
    module Build
      class Builder
        # Drop unresolved-link records from the previous pass so a fixed
        # link doesn't keep failing (and a new one is attributed to the
        # right build). Called at every build entry point.
        private def clear_broken_internal_links
          @broken_links_mutex.synchronize do
            @broken_internal_links.clear
            @anchor_links.clear
          end
        end

        # Record every fragment link in `html` (content HTML BEFORE `@/`
        # resolution, so the target page is still known by its source path)
        # for check_broken_anchors. An `@/` link whose page doesn't exist is
        # skipped: [links] broken_internal already reports it.
        private def collect_anchor_links(page : Models::Page, html : String, pages_by_path : Hash(String, Models::Page)) : Nil
          return unless html.to_slice.index('#'.ord.to_u8)
          found = [] of {String, String, Models::Page, String}
          html.scan(Content::Processors::InternalLinkResolver::FRAGMENT_LINK_REGEX) do |m|
            fragment = m[2]
            next if fragment.empty?
            if link_path = m[1]?
              next unless target = Content::Processors::InternalLinkResolver.page_for(pages_by_path, link_path.lchop("@/").partition('?')[0])
            else
              target = page
            end
            found << {page.path, "#{link_path}##{fragment}", target, fragment}
          end
          @broken_links_mutex.synchronize { @anchor_links.concat(found) } unless found.empty?
        end

        # Check the collected fragment links against the `id`/`name`
        # attributes in each target's output file ON DISK, so a target the
        # pass didn't re-render (`--cache`, serve partial rebuilds) is read as
        # last written instead of producing a false positive. A target with no
        # output file (render: false, a refused URL) is skipped — unless it is
        # a fast-start deferred page not written yet: that link goes back in
        # the queue for render_deferred to check. Consumes the rest, so the
        # deferred pass doesn't re-report the priority pass's links. "warn"
        # logs each; "error" raises one aggregated HWARO_E_CONTENT error.
        private def check_broken_anchors(output_dir : String) : Nil
          links = @broken_links_mutex.synchronize { @anchor_links.dup.tap { @anchor_links.clear } }
          return if links.empty?
          return unless site = @site

          ids_by_file = {} of String => Set(String)?
          broken = [] of String
          pending = [] of {String, String, Models::Page, String}
          deferred = @deferred_pages
          links.each do |entry|
            source, link, target, fragment = entry
            next unless file = get_output_path(target, output_dir)
            ids = ids_by_file.put_if_absent(file) do
              File.file?(file) ? Content::Processors::InternalLinkResolver.anchor_ids(File.read(file)) : nil
            end
            unless ids
              pending << entry if deferred && deferred.includes?(target)
              next
            end
            next if Content::Processors::InternalLinkResolver.anchor_exists?(fragment, ids)
            broken << "#{source} → #{link} → missing id \"#{URI.decode(HTML.unescape(fragment))}\""
          end
          @broken_links_mutex.synchronize { @anchor_links.concat(pending) } unless pending.empty?
          broken.sort!.uniq!
          return if broken.empty?

          if site.config.links.broken_anchors == "error"
            label = broken.size == 1 ? "1 broken anchor" : "#{broken.size} broken anchors"
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_CONTENT,
              message: "#{label}:\n  #{broken.join("\n  ")}",
              hint: "Fix the #fragment links above, or set [links] broken_anchors = \"warn\" to demote them to warnings.",
            )
          end
          broken.each { |entry| Logger.warn "Broken anchor: #{entry}" }
        end

        # Fail the build with ONE aggregated error listing every unresolved
        # `@/` internal link collected during the render fan-out. Only
        # populated when `[links] broken_internal = "error"` — the default
        # "warn" mode never appends, making this a no-op there. Raising
        # HwaroError(HWARO_E_CONTENT) maps to exit code 5 for CI; under
        # `serve` the watcher rescue surfaces it in the error overlay.
        private def raise_on_broken_internal_links!(output_dir : String)
          # Dedupe: the same broken @/target repeated within one page (or a
          # page rendered twice in a pass) must produce one line, not N.
          entries = @broken_links_mutex.synchronize { @broken_internal_links.sort.uniq! }
          unless entries.empty?
            label = entries.size == 1 ? "1 broken internal link" : "#{entries.size} broken internal links"
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_CONTENT,
              message: "#{label}:\n  #{entries.join("\n  ")}",
              hint: "Fix the @/ links above, or set [links] broken_internal = \"warn\" to demote them to warnings.",
            )
          end
          check_broken_anchors(output_dir)
        end

        # Incremental build: only re-parse and re-render pages whose source
        # files have been modified.  Falls back to a full build when the
        # necessary state from a previous build is not available.
        #
        # Optimizations over a full build:
        # - Only re-parses changed files (not all pages)
        # - Diff-based taxonomy update (not full rebuild)
        # - Re-links navigation only for affected sections
        # - Recomputes series/related posts only for affected pages
        # - Selectively invalidates Crinja caches
        def run_incremental(changed_content_files : Array(String), options : Config::Options::BuildOptions) : Bool
          @render_workers = options.workers
          config = @config
          site = @site
          templates = @templates

          # First build hasn't happened yet – fall back to full build
          unless config && site && templates
            return run(options)
          end

          base_options = options
          options.apply_build_config!(config.build)
          Logger.info "Incremental build for #{changed_content_files.size} changed file(s)..." if options.verbose
          start_time = Time.instant
          begin_serve_pass
          clear_broken_internal_links

          output_dir = options.output_dir
          minify = options.minify
          highlight = options.highlight && site.config.highlight.enabled
          verbose = options.verbose

          # --- 1. Identify changed pages and snapshot their state before re-parse ---
          # Digest every page-set projection the templates read, BEFORE the
          # re-parse, so the fan-out below can tell which of them this edit
          # actually moved. See listing_fanout_pages.
          pages_map = @pages_by_path || build_pages_by_path(site)
          touched = changed_content_files.compact_map { |file| pages_map[path_relative_to(file, "content")]? }.uniq!(&.path)
          listing_sets = snapshot_listing_sets(site, templates, touched)
          backlink_digests = snapshot_backlinks(site, templates)
          term_state = term_metadata_state(site)

          reparsed = reparse_changed_pages(changed_content_files, site, config, output_dir, pages_map)
          return run(base_options) unless reparsed
          restore_term_metadata(reparsed.changed_pages, term_state)
          changed_pages = reparsed.changed_pages
          affected_sections = reparsed.affected_sections
          old_taxonomies_snapshot = reparsed.old_taxonomies_snapshot
          old_series_names = reparsed.old_series_names
          old_output_paths = reparsed.old_output_paths

          if changed_pages.empty?
            Logger.info "  No matching pages found – skipping."
            return true
          end

          # Re-claim output URLs: the edit may have introduced or resolved a
          # slug/alias collision, and a stale winner map would keep
          # suppressing (or racing) writes for the rest of the serve session.
          all_pages = (site.pages + site.sections).as(Array(Models::Page))
          previously_suppressed = all_pages.select(&.output_suppressed)
          refresh_output_claims(all_pages)

          # --- 2. Incrementally update relationships ---
          # Identify pages that should be excluded (draft/expired/future)
          # BEFORE the taxonomy update, so their re-parsed terms don't get
          # re-added to site.taxonomies — pages rendered in this same pass
          # would otherwise still show the drafted page in tag clouds and
          # term counts until the next full build.
          excluded_pages = apply_publication_exclusions!(changed_pages, options)
          return run(base_options) if excluded_section?(excluded_pages) || bundle_variants_move?(changed_pages, excluded_pages, reparsed.old_urls)
          unless refresh_term_metadata(site, config, changed_pages, excluded_pages, term_state)
            Logger.info "  Taxonomy term _index files changed role — running full rebuild."
            return run(base_options)
          end
          excluded_paths = excluded_pages.to_set(&.path)

          # Date-token permalink errors deferred by the lenient parse (see
          # ParseContent#calculate_page_url): now that cascades and the
          # exclusion pass ran, a surviving renderable page must fail the
          # rebuild — same contract as the full parse phase. The serve
          # watcher surfaces this via the overlay and escalates the next
          # rebuild through @rebuild_failed.
          raise_on_permalink_errors!(changed_pages)

          # The excluded pages leave site.pages only at
          # drop_excluded_and_orphaned_outputs below; keep them out of the
          # index now, or the summaries and renders here still link to them.
          targets = all_pages
          if site.config.markdown.wikilinks && !excluded_paths.empty?
            targets = all_pages.reject { |p| excluded_paths.includes?(p.path) }
          end
          refresh_wikilink_index(targets, site)

          # Run taxonomy update on ALL re-parsed pages (including the excluded
          # ones — their OLD entries must be removed; excluded_paths keeps
          # their new terms from being re-added).
          update_taxonomies_incremental(site, changed_pages + excluded_pages, old_taxonomies_snapshot, excluded_paths)

          # From here this pass rewrites the output (Cache#invalidate_on_disk):
          # the `cache.save` below vouches for the tree again.
          @cache.try(&.invalidate_on_disk)
          drop_excluded_and_orphaned_outputs(site, changed_pages, excluded_pages, old_output_paths, output_dir)
          relinked_counterparts = relink_counterparts(site, claims_current: excluded_pages.empty?)

          all_pages = (site.pages + site.sections).as(Array(Models::Page)) unless excluded_pages.empty?

          # The winner map above was claimed before the exclusion pass and the
          # relink: a page just drafted still owned its URL, and an alias the
          # relink added (the versioned parent stub a drafted `docs/_index.md`
          # hands to the latest root) lost to it and was never written. Re-claim
          # from the page set that will actually render — as run_rerender does.
          unless excluded_pages.empty? && relinked_counterparts.empty?
            @output_url_winners = compute_output_url_winners(all_pages)
          end
          regained = regained_output_pages(previously_suppressed.reject { |p| excluded_paths.includes?(p.path) }, all_pages, output_dir)

          excluded_pages.empty? ? site.refresh_listings : site.build_lookup_index

          # Pages linking to a page this edit moved. Their `<!-- more -->`
          # summary prints the link too, in every listing and feed.
          linkers = linkers_of_moved_pages(site, reparsed.old_urls, changed_pages, excluded_pages)

          # Re-link the global reading order; `renav_pages` is every page whose
          # prev/next pointer actually changed (a section weight/sort/reverse edit
          # reorders a whole block, not just the edited page's neighbors).
          # The claims above already cover the final page set. Only aliases
          # can change during counterpart linking, never page ownership.
          losers = Set(String).new
          all_pages.each { |page| losers << page.path if page.output_suppressed }
          renav_pages = if reparsed.order_changed || !excluded_pages.empty? || !losers.empty? || !previously_suppressed.empty?
                          relink_navigation_for_sections(site, affected_sections, losers)
                        else
                          Set(Models::Page).new
                        end
          related_changed = changed_pages + publish_flips(site, previously_suppressed, losers)

          # Recompute series for affected series (if enabled), including old memberships
          affected_series = if site.config.series.enabled
                              recompute_series_for_pages(site, related_changed, old_series_names, losers)
                            else
                              Set(String).new
                            end

          # Recompute related posts selectively (if enabled). Pass the excluded
          # pages' paths so pages that listed a now-removed page as related drop it.
          related_pages_updated = recompute_related_posts_for_pages(site, related_changed, excluded_paths, losers)
          compute_backlinks(site, losers) if site.config.backlinks

          # Invalidate Crinja caches for affected pages/sections
          invalidate_caches_for_pages(changed_pages, affected_sections)
          invalidate_caches_for_pages(relinked_counterparts, Set(String).new) unless relinked_counterparts.empty?
          @crinja_cache_mutex.synchronize do
            @series_crinja_cache.reject! { |key, _| affected_series.includes?(key[0]) } unless affected_series.empty?
            related_pages_updated.each { |path| @related_posts_crinja_cache.delete(path) }

            # A changed SECTION's title/url is embedded in every descendant's
            # breadcrumb, which is served from @ancestors_crinja_cache keyed
            # {section, language}. affected_sections only covers the section
            # itself and its UPWARD ancestors, so drop the whole DESCENDANT
            # subtree ("sec" and "sec/...") too, or re-rendered descendants
            # would read a cached ancestors array still carrying the old
            # title/url.
            changed_pages.each do |page|
              next unless page.is_a?(Models::Section)
              sec = page.section
              prefix = "#{sec}/"
              @ancestors_crinja_cache.reject! { |k, _| k[0] == sec || k[0].starts_with?(prefix) }
            end
          end

          # Re-render <!-- more --> summaries for the re-parsed pages
          # (parse_single_page reset summary_html to nil) and the linkers with
          # the body pipeline; the listing pages re-rendered below read them.
          # Runs AFTER the exclusion pass so a page just flipped to draft
          # can't feed its summary's broken @/ links into the strict-mode
          # accumulator (the full build renders summaries post-filter too),
          # and after the relinks above, which a summary shortcode printing
          # `page.translations` or `page.lower` reads.
          # A page whose relationship moved re-renders its summary too when
          # a shortcode in it can print the relationship.
          moved = relationship_moved_pages(site, pages_map, reparsed, changed_pages,
            relinked_counterparts, renav_pages, affected_series, related_pages_updated, excluded_paths)
          summary_pages = changed_pages + linkers
          summarized = Set(String).new(summary_pages.size)
          summary_pages.each { |page| summarized << page.path }
          moved.each { |p| summary_pages << p if summary_shortcodes?(p) && summarized.add?(p.path) }
          render_page_summaries(summary_pages, site, templates, highlight, link_targets: all_pages)
          # `site.authors` embeds each page's title and summary (Transform
          # builds it once per full build).
          aggregate_site_authors(site)

          # --- 3. Determine the full set of pages that need re-rendering ---
          pages_to_render = relationship_render_set(site, reparsed, changed_pages, moved, excluded_paths)
          backlinks_moved_pages(site, templates, backlink_digests).each { |p| pages_to_render << p }
          linkers.each { |p| pages_to_render << p }

          # Pages that render a listing derived from the GLOBAL page/section
          # set — the homepage's "latest posts", a paginated archive, a nav
          # built from `site.menus`, a sidebar reading `get_section(X).pages`.
          # None of them own the edited page, so none of the selections above
          # reach them, and their on-disk HTML kept showing the pre-edit title
          # (or kept listing a page just flipped to draft) until something
          # unrelated happened to re-render them.
          fanout = listing_fanout_pages(site, templates, all_pages, listing_sets, changed_pages)
          fanout.each { |p| pages_to_render << p }
          regained.each { |p| pages_to_render << p }

          # A fan-out page's summary prints what its shortcodes read (a
          # `get_page` title), and only the pages above got theirs
          # recomputed. Redo the fan-out pages whose summary source can hold
          # a shortcode — before the globals below embed the summaries — and
          # the author lists that embed them too. Not every page of the
          # render set: a section edit re-renders its whole subtree, whose
          # summaries it moved nothing in.
          resummarize = fanout.select { |p| summary_shortcodes?(p) && summarized.add?(p.path) }
          unless resummarize.empty?
            render_page_summaries(resummarize, site, templates, highlight, link_targets: all_pages)
            aggregate_site_authors(site)
          end

          render_list = pages_to_render.to_a

          # --- 4. Re-render the affected pages ---
          global_vars = build_render_globals(site, options.cache_busting)
          # Refresh the stash render_global_vars_or_build serves — taxonomy
          # pages regenerated below (and any later 404 rebuild) would
          # otherwise render against the site snapshot of the last FULL
          # build: old titles, old term sets, old menus.
          @render_global_vars = global_vars
          # Reparse preserves source paths and language suffixes. Only an
          # exclusion can remove a path or uncover a default-language alias.
          @pages_by_path = excluded_pages.empty? ? pages_map : build_pages_by_path(site)
          cache = @cache || Cache.new(enabled: false)

          # Render in parallel like run_rerender/the cold build — a section
          # `_index` edit re-renders its whole subtree, and doing that one
          # page at a time made large-section edits the slowest watch path.
          # process_files_sequential mirrors the old per-page loop exactly
          # (render_page + record_page_cache_entry).
          error_overlay = options.error_overlay
          renderable_list = render_list.select(&.render)
          restore_feed_bodies(site, templates, highlight, global_vars, options.parallel, renderable_list)
          if options.parallel && renderable_list.size > 1
            process_files_parallel(renderable_list, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
          else
            process_files_sequential(renderable_list, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
          end
          # Only the bodies this edit can have changed: an edited term file,
          # one linking to a page the edit moved, or one whose shortcodes read
          # a projection the edit moved (listing_fanout_pages keeps those).
          render_term_bodies(render_list.compact_map(&.as?(Models::Section)), site, templates, highlight, global_vars, options.parallel)
          raise_on_broken_internal_links!(output_dir)
          regenerate_amp_mirrors(renderable_list, site, output_dir, verbose)

          sweep_stale_derived_outputs(output_dir, by_path: @pages_by_path)
          record_serve_cache_keys(site, all_pages, templates, cache, options)

          # The 404 page renders site-wide listings too (a docs sidebar, the
          # nav) and is never in the render set above — regenerate it so it
          # doesn't keep printing the pre-edit titles. One page; always cheap.
          generate_404_page(site, templates, output_dir, minify, verbose, global_vars)

          # --- 5. Regenerate taxonomy index/term pages ---
          # Merge the generated taxonomy pages into the page set the SEO
          # generators read so taxonomy.sitemap/feed take effect on incremental
          # rebuilds too (mirrors the lifecycle taxonomy hook). `all_pages` is
          # left intact for the rebuild summary below.
          taxonomy_sections = Content::Taxonomies.generate(site, output_dir, templates, verbose, builder: self)
          seo_pages = taxonomy_sections.empty? ? all_pages : all_pages + taxonomy_sections

          # --- 6. Regenerate lightweight SEO / search files in parallel ---
          regenerate_seo_surfaces(seo_pages, site, output_dir, verbose, options.parallel, include_robots: true, options: options)
          write_html_stats(complete: false)
          cache.save if options.cache

          elapsed = Time.instant - start_time
          Logger.outcome("rebuilt", "#{render_list.size}/#{all_pages.size} pages", :result, elapsed.total_milliseconds)
          report_cache_stats(options.verbose)
          true
        end

        # Incremental parse of changed content + full re-render with reloaded templates.
        # Used when both content and templates changed simultaneously.
        def run_incremental_then_rerender(changed_content_files : Array(String), options : Config::Options::BuildOptions) : Bool
          @render_workers = options.workers
          config = @config
          site = @site

          unless config && site
            return run(options)
          end

          Logger.info "Re-parsing #{changed_content_files.size} changed file(s) before full re-render..."
          begin_serve_pass

          build_options = options
          build_options.apply_build_config!(config.build)
          output_dir = build_options.output_dir
          pages_map = @pages_by_path || build_pages_by_path(site)

          # Projection digests taken before the re-parse, exactly as in
          # run_incremental — the re-render below is selective too, so a
          # listing page the template edit doesn't touch needs the same
          # fan-out. Snapshotted against the CURRENT templates: run_rerender
          # reloads them, but both sides of the comparison then use the same
          # `needs_*` answer, and a template edit that changes which
          # projections exist re-renders on its own account anyway.
          listing_sets = snapshot_listing_sets(site, @templates)
          backlink_digests = snapshot_backlinks(site, @templates)
          term_state = term_metadata_state(site)

          reparsed = reparse_changed_pages(changed_content_files, site, config, output_dir, pages_map)
          return run(options) unless reparsed
          restore_term_metadata(reparsed.changed_pages, term_state)
          changed_pages = reparsed.changed_pages
          affected_sections = reparsed.affected_sections
          old_output_paths = reparsed.old_output_paths

          # Exclusion pass, mirroring run_incremental: a save that flips a
          # page to draft (or into the expired/future window) alongside a
          # template edit used to leave it published — still in listings,
          # feeds, and on disk — because only the content-only strategy
          # applied the filters.
          excluded_pages = apply_publication_exclusions!(changed_pages, build_options)
          return run(options) if excluded_section?(excluded_pages) || bundle_variants_move?(changed_pages, excluded_pages, reparsed.old_urls)
          unless refresh_term_metadata(site, config, changed_pages, excluded_pages, term_state)
            Logger.info "  Taxonomy term _index files changed role — running full rebuild."
            return run(options)
          end
          excluded_paths = excluded_pages.to_set(&.path)

          # Deferred permalink errors — mirrors run_incremental.
          raise_on_permalink_errors!(changed_pages)

          # Update all derived relationships before full re-render (removal
          # runs for every re-parsed page; excluded pages' new terms are not
          # re-added — see update_taxonomies_incremental).
          update_taxonomies_incremental(site, changed_pages + excluded_pages, reparsed.old_taxonomies_snapshot, excluded_paths)

          # Template reload can fail after pruning and before run_rerender
          # reaches its own write-ahead invalidation.
          @cache.try(&.invalidate_on_disk)
          drop_excluded_and_orphaned_outputs(site, changed_pages, excluded_pages, old_output_paths, output_dir)
          relinked_counterparts = relink_counterparts(site)
          invalidate_caches_for_pages(relinked_counterparts, Set(String).new) unless relinked_counterparts.empty?

          excluded_pages.empty? ? site.refresh_listings : site.build_lookup_index
          # run_rerender claims the URLs; the flags are still the last pass's.
          losers = site_output_losers(site)
          renav_pages = relink_navigation_for_sections(site, affected_sections, losers)
          related_changed = changed_pages + publish_flips(site, site.pages.select(&.output_suppressed), losers)
          affected_series = if site.config.series.enabled
                              recompute_series_for_pages(site, related_changed, reparsed.old_series_names, losers)
                            else
                              Set(String).new
                            end
          related_pages_updated = recompute_related_posts_for_pages(site, related_changed, excluded_paths, losers)
          refresh_wikilink_index((site.pages + site.sections).as(Array(Models::Page)), site)
          compute_backlinks(site, losers) if site.config.backlinks

          # Re-render with reloaded templates. The selective path inside
          # run_rerender only covers template-affected pages, so the content
          # pages re-parsed above — and every page whose neighbours, series
          # or related posts they moved, exactly as run_incremental selects
          # them — must be forced into the render set.
          #
          # membership_changed: a page whose draft/expired/future status just
          # flipped it OUT of the built set leaves changed_pages (so
          # force_pages can't carry the signal), yet sitemap/feeds/search and
          # taxonomy pages still list it — run_rerender must refresh those
          # surfaces even when the template edit itself was layout-only (or a
          # bare mtime touch). Flips INTO the set escalate to a full rebuild
          # via the pages_map miss above, so exclusions are the only
          # membership change this path can see.
          moved = relationship_moved_pages(site, pages_map, reparsed, changed_pages,
            relinked_counterparts, renav_pages, affected_series, related_pages_updated, excluded_paths)
          force_pages = relationship_render_set(site, reparsed, changed_pages, moved, excluded_paths)
          backlinks_moved_pages(site, @templates, backlink_digests).each { |p| force_pages << p }
          linkers_of_moved_pages(site, reparsed.old_urls, changed_pages, excluded_pages).each { |p| force_pages << p }
          run_rerender(options, force_pages: force_pages.to_a, membership_changed: !excluded_pages.empty?,
            listing_sets: listing_sets)
        end

        # The pages a content re-parse must re-render because a relationship
        # moved: the changed pages, their translations/versions, the section
        # indexes that list them (a changed `_index` takes its whole subtree),
        # their old and new reading-order neighbours, every member of a series
        # they joined or left, and every page whose related posts were
        # recomputed. Shared by both content strategies — the content+template
        # path used to force only the changed pages through its re-render, so
        # a neighbour kept linking the old title and URL (a deleted file after
        # a slug edit) for the rest of the session.
        private def relationship_render_set(
          site : Models::Site,
          reparsed : ReparsedPages,
          changed_pages : Array(Models::Page),
          moved : Set(Models::Page),
          excluded_paths : Set(String),
        ) : Set(Models::Page)
          pages_to_render = Set(Models::Page).new(changed_pages)

          # Section index pages whose content lists include the changed pages.
          # Include every language variant of the section (multilingual sites
          # have one `_index.<lang>.md` per language under the same path).
          reparsed.affected_sections.each do |section_name|
            site.sections.each do |section|
              pages_to_render << section if section.section == section_name
            end
          end

          # When a SECTION `_index` itself changed, its own title/url can appear
          # in every descendant page's breadcrumb (page.ancestors) and its sort
          # settings reorder the section's listings — so re-render the whole
          # subtree. Cover BOTH descendant content pages (site.pages) AND nested
          # section index pages (site.sections — `_index.md` files never live in
          # site.pages), or a nested subsection's breadcrumb stays stale. Bounded
          # by the edited section's size, and only triggered by the rarer section
          # edits.
          changed_pages.each do |page|
            next unless page.is_a?(Models::Section)
            sec = page.section
            prefix = "#{sec}/"
            site.pages.each do |p|
              pages_to_render << p if p.section == sec || p.section.starts_with?(prefix)
            end
            site.sections.each do |s|
              pages_to_render << s if s.section == sec || s.section.starts_with?(prefix)
              # Its parent lists it, or its pages once `transparent`. The
              # parents are its ancestors (`affected_sections`) — except the
              # root index, which is no page's ancestor.
              pages_to_render << s if s.section.empty?
            end
          end

          moved.each { |p| pages_to_render << p }
          # A page this pass just drafted / expired / future-dated is already
          # pruned and out of site.pages, but the OLD neighbours captured
          # before the re-parse still reference it — rendering it would write
          # the file straight back.
          pages_to_render.reject! { |p| excluded_paths.includes?(p.path) } unless excluded_paths.empty?
          pages_to_render
        end

        # The pages other than the changed ones whose relationship to them
        # moved: their translations/versions, their old and new reading-order
        # neighbours, the pages of a language whose homepage flipped, every
        # member of a series they joined or left, and every page whose related
        # posts were recomputed. These are also the pages whose summary
        # shortcodes (`page.translations`, `page.lower`, …) can print
        # something new.
        private def relationship_moved_pages(
          site : Models::Site,
          pages_map : Hash(String, Models::Page),
          reparsed : ReparsedPages,
          changed_pages : Array(Models::Page),
          relinked_counterparts : Array(Models::Page),
          renav_pages : Enumerable(Models::Page),
          affected_series : Set(String),
          related_pages_updated : Enumerable(String),
          excluded_paths : Set(String),
        ) : Set(Models::Page)
          # Translations / other versions whose switcher (or canonical) moved.
          pages_to_render = Set(Models::Page).new(relinked_counterparts)

          # Previous / next pages. `renav_pages` is every page whose lower/higher
          # pointer changed in the global re-link (covers block reorders from a
          # section weight/sort/reverse edit); the explicit old/new neighbors of
          # each changed page are a subset but kept for clarity.
          renav_pages.each { |p| pages_to_render << p }
          changed_pages.each do |page|
            # New neighbors (after re-link)
            page.lower.try { |l| pages_to_render << l }
            page.higher.try { |h| pages_to_render << h }

            # Old neighbors (before re-link, may have shifted)
            if old = reparsed.old_neighbors[page.path]?
              old[0].try { |l| pages_to_render << l }
              old[1].try { |h| pages_to_render << h }
            end
          end

          # A language whose homepage started or stopped being written
          # (`render = false`, a drafted `index.ko.md`): every page of that
          # language moves its JSON-LD Home crumb between `/<lang>/` and the
          # site root.
          flipped = reparsed.old_home_languages ^ home_languages(site)
          unless flipped.empty?
            (site.pages + site.sections).each do |p|
              pages_to_render << p if p.language.try { |l| flipped.includes?(l) }
            end
          end

          # Pages in affected series (their series_index may have changed)
          unless affected_series.empty?
            site.pages.each do |p|
              pages_to_render << p if p.series && affected_series.includes?(p.series)
            end
          end

          # Pages whose related_posts were recomputed
          related_pages_updated.each do |path|
            if p = pages_map[path]?
              pages_to_render << p
            end
          end
          # A page this pass just drafted / expired / future-dated is already
          # pruned and out of site.pages, but the OLD neighbours captured
          # before the re-parse still reference it — rendering it would write
          # the file straight back.
          pages_to_render.reject! { |p| excluded_paths.includes?(p.path) } unless excluded_paths.empty?
          pages_to_render
        end

        # The non-default languages whose homepage is written now.
        private def home_languages(site : Models::Site) : Set(String)
          site.config.languages.keys.select { |code| site.home_language?(code) }.to_set
        end

        # Re-run the counterpart linkers — `Multilingual.link_translations!`
        # and `Versions.link!` — over the live page set, exactly as the full
        # parse does, and return every page whose links moved. A page's
        # language switcher, hreflang alternates, version switcher and (for
        # an old version) canonical are all derived from its COUNTERPARTS: a
        # counterpart that was re-slugged, retitled, drafted or turned
        # `render = false` changes pages the edit never touched, which kept
        # linking to (and canonicalizing on) a URL that no longer existed
        # until the next full rebuild.
        private def relink_counterparts(site : Models::Site, *, claims_current : Bool = false) : Array(Models::Page)
          config = site.config
          return [] of Models::Page unless config.multilingual? || config.versions.enabled?
          pages = (site.pages + site.sections).as(Array(Models::Page))
          # Every field the two linkers write: `link_translations!` sets
          # `translations`; `Versions.link!` sets `version_links` and, with
          # `latest_at_root = false`, adds the parent-URL alias to the latest
          # version's root — which appears when an authored parent index
          # (`docs/_index.md`) is drafted, and must re-render the root or the
          # stub a cold build writes is missing until a full rebuild.
          # `page.version.url` too: it reads the version roots `link!`
          # re-derives, so a translated root turning `render = false` moves it
          # to the default language's root on every page of that language.
          version_url = ->(page : Models::Page) do
            page.version.try { |v| Content::Versions.root_url(config, v, Content::Versions.lang_prefix(page, config)) }
          end
          before = pages.map { |page| {page.translations.dup, page.version_links.dup, page.aliases.dup, version_url.call(page)} }
          unwritten = if claims_current
                        pages.each_with_object(Set(String).new) { |p, paths| paths << p.path if p.output_suppressed }
                      else
                        output_losers(pages)
                      end
          warn_translation_key_collisions(Content::Multilingual.link_translations!(pages, config, unwritten))
          Content::Versions.link!(pages, config, unwritten)
          moved = [] of Models::Page
          pages.each_with_index do |page, i|
            moved << page if {page.translations, page.version_links, page.aliases, version_url.call(page)} != before[i]
          end
          moved
        end

        # Pages whose `[[wikilink]]`, `@/` link or root-relative link names a
        # page this re-parse moved: a URL change, a page that left the
        # published set (draft, expired) or one that joined it. Their own
        # source did not change, but the link they render did — to the new URL,
        # to the missing span, or to the page that now answers the name.
        # Empty for the usual body edit, which moves nothing.
        private def linkers_of_moved_pages(
          site : Models::Site, before : Hash(String, String),
          changed : Array(Models::Page), excluded : Array(Models::Page),
        ) : Array(Models::Page)
          # Reparse mutates existing pages in place. A new source, a cascade
          # edit or a change of term role already escalated to a full build.
          moved = changed.reject { |page| before[page.path] == page.url }
          return moved if moved.empty? && excluded.empty?
          urls = Set(String).new
          moved.each { |page| urls << page.url }
          moved.concat(excluded)
          moved.each { |page| urls << before[page.path] }
          all = (site.pages + site.sections).as(Array(Models::Page))

          names = Set(String).new
          paths = Set(String).new
          default_language = site.config.default_language
          moved.each do |page|
            paths << page.path
            Content::Processors::Wikilinks::Index.keys_for(page, default_language).try { |keys| names << keys[0] << keys[1] }
          end
          base_path = site.config.base_path
          urls = urls.compact_map { |url| link_url_key(url, base_path) }.to_set

          all.select do |page|
            next false if paths.includes?(page.path)
            # `redirect_to = "@/…"` resolves like a body link
            # (generate_redirect_page), so the stub names the target too.
            next true if (target = page.redirect_to) && link_names_moved_page?(target, names, paths, urls, base_path)
            hit = false
            page_scan_texts(page).each do |text|
              Content::Processors::Wikilinks.each_link(text, math: site_math?) do |link|
                hit ||= link_names_moved_page?(link, names, paths, urls, base_path)
              end
              break if hit
            end
            hit
          end
        end

        private def link_names_moved_page?(link : Content::Processors::Wikilinks::Link | String, names : Set(String),
                                           paths : Set(String), urls : Set(String), base_path : String) : Bool
          case link
          in Content::Processors::Wikilinks::Link
            key = Content::Processors::Wikilinks.key(link.target.strip.lchop('/').rchop('/')).rchop(".markdown").rchop(".md")
            !key.empty? && names.includes?(key)
          in String
            url = link.partition('#')[0].partition('?')[0]
            if url.starts_with?("@/")
              path = url.lchop("@/")
              paths.includes?(path) || paths.includes?(URI.decode(path)) rescue false
            else
              key = link_url_key(url, base_path)
              !key.nil? && urls.includes?(key)
            end
          end
        end

        # A root-relative link or page URL without the base path or a
        # trailing slash; nil for anything else (relative, absolute), which
        # never matches.
        private def link_url_key(url : String, base_path : String) : String?
          url = url.lchop(base_path) if !base_path.empty? && url.starts_with?("#{base_path}/")
          url.starts_with?('/') ? (url.rstrip('/').presence || "/") : nil
        end

        # Each backlink-reading page's backlinks digest (fp_backlinks), taken
        # before a re-parse so backlinks_moved_pages can diff it afterwards.
        # Empty unless `[content] backlinks`.
        private def snapshot_backlinks(site : Models::Site, templates : Hash(String, String)?) : Hash(String, String)
          digests = {} of String => String
          return digests unless templates && site.config.backlinks
          (site.pages + site.sections).each do |page|
            digest = backlinks_digest(page, site, templates)
            digests[page.path] = digest if digest
          end
          digests
        end

        # Pages whose rendered backlinks this re-parse moved: A adding or
        # dropping a link to B, or A's listed fields changing, re-renders B.
        private def backlinks_moved_pages(site : Models::Site, templates : Hash(String, String)?, before : Hash(String, String)) : Array(Models::Page)
          return [] of Models::Page unless templates && site.config.backlinks
          (site.pages + site.sections).select do |page|
            digest = backlinks_digest(page, site, templates)
            digest && digest != before[page.path]?
          end
        end

        private def backlinks_digest(page : Models::Page, site : Models::Site, templates : Hash(String, String)) : String?
          rel = page_template_scan(page, templates, site).relations
          return unless rel.backlinks
          digest = Digest::MD5.new
          fp_backlinks(digest, page, rel.fields)
          digest.final.hexstring
        end

        # Digests of every page-set projection the site's templates read,
        # taken before a re-parse so the fan-out can diff them afterwards.
        # `needs_*` records which ones any template actually reads; the rest
        # are left empty and never computed — the page-set digest is O(pages)
        # and must not be paid by a site with no listing at all.
        private record ListingSetSnapshot,
          needs_page : Bool,
          needs_section : Bool,
          needs_menu : Bool,
          needs_taxonomy : Bool,
          page : String,
          section : String,
          menu : String,
          taxonomy : String,
          lookup_targets : Array(String) = [] of String,
          lookup_fields : ListingPageFields = ListingPageFields.new(false, false),
          lookup : String = "",
          asset_urls : Hash(String, String)? = nil,
          scoped : Bool = false do
          def self.inert : ListingSetSnapshot
            new(false, false, false, false, "", "", "", "")
          end
        end

        # Snapshot the projections before a re-parse. `templates` is nil only
        # before the first build, where there is nothing to fan out to —
        # returning `inert` also keeps a throwaway Hash out of
        # `listing_source_union`, which memoizes on the hash's object_id.
        private def snapshot_listing_sets(site : Models::Site, templates : Hash(String, String)?, touched : Array(Models::Page)? = nil) : ListingSetSnapshot
          return ListingSetSnapshot.inert unless templates

          blob = templates.values.join("\n")
          needs_page = Phases::Render::LISTING_PAGE_MARKERS.any? do |marker|
            marker == "get_taxonomy" ? Phases::Render::GET_TAXONOMY_RE.matches?(blob) : blob.includes?(marker)
          end || dynamic_get_page?(blob)
          # A section index renders its own page list with no marker to scan
          # for (`{{ section.list }}`), so any site with sections can need the
          # page digest.
          needs_page ||= !site.sections.empty?
          needs_section = Phases::Render::LISTING_SECTION_MARKERS.any? { |marker| blob.includes?(marker) }
          needs_menu = Phases::Render::MENU_SET_MARKERS.any? { |marker| blob.includes?(marker) }
          needs_taxonomy = blob.includes?(Phases::Render::TAXONOMY_URL_MARKER)
          # The pages literal `get_page(path=...)` calls fetch: their own
          # projection, so a footer printing the about page's title refreshes
          # when the about page moves and not on every other edit.
          lookup_targets = get_page_targets(blob)
          lookup_fields = relation_page_fields(blob)
          needs_asset_urls = Phases::Render::ASSET_URL_MARKERS.any? { |marker| blob.includes?(marker) }

          # On content-only edits, only touched pages can change their
          # own metadata. Counterpart links and summaries can also change
          # on untouched pages, so retain the full comparison for those.
          fields = listing_page_fields(templates) if needs_page
          scoped = !touched.nil? && !site.config.multilingual? && !site.config.versions.enabled? && !fields.try(&.content_derived)
          ListingSetSnapshot.new(
            scoped: scoped,
            needs_page: needs_page,
            needs_section: needs_section,
            needs_menu: needs_menu,
            needs_taxonomy: needs_taxonomy,
            # Sections too, as the `--cache` page-set fingerprint does: a
            # section's page list carries its child sections as entries.
            page: fields ? compute_page_set_fingerprint(scoped && touched ? touched : site.pages + site.sections, fields) : "",
            section: needs_section ? compute_section_set_fingerprint(site.sections, !site.config.menus_auto_sections.nil?) : "",
            menu: needs_menu ? compute_menu_set_fingerprint(site) : "",
            taxonomy: needs_taxonomy ? compute_taxonomy_slug_fingerprint(site) : "",
            lookup_targets: lookup_targets,
            lookup_fields: lookup_fields,
            lookup: compute_get_page_lookup_fingerprint(site, lookup_targets, lookup_fields),
            asset_urls: needs_asset_urls ? bundle_asset_urls(site) : nil,
          )
        end

        # Pages that render a projection of the global page/section set which
        # THIS rebuild actually moved.
        #
        # `hwaro build --cache` solves the same problem in
        # `filter_changed_pages` and serve had no equivalent, so a retitled
        # post left the homepage showing the old title for the rest of the
        # session. The difference is granularity, and it is not cosmetic: the
        # cached build gates every marker on one broad page-set digest, which
        # for a site whose base layout carries a nav (`get_menu`) and whose
        # posts carry tag pills (`get_taxonomy_url`) selects EVERY page on any
        # metadata edit. A full build re-renders the union anyway; a dev server
        # turning each keystroke-save into a whole-site render does not.
        #
        # So each marker class is gated on a digest of what it actually reads
        # (see the marker constants in phases/render/fingerprints.cr). A nav
        # re-renders when a menu entry moves, a tag pill when the term set
        # does, and a `site.pages` listing when the page set does — which is
        # also the edit where re-rendering it is the whole point.
        private def listing_fanout_pages(
          site : Models::Site,
          templates : Hash(String, String),
          all_pages : Array(Models::Page),
          before : ListingSetSnapshot,
          surviving_edits : Array(Models::Page)? = nil,
        ) : Array(Models::Page)
          # An excluded page drops out of surviving_edits and changes the
          # projection even if all remaining entries are identical.
          page_changed = before.needs_page &&
                         compute_page_set_fingerprint(before.scoped && surviving_edits ? surviving_edits : all_pages, listing_page_fields(templates)) != before.page
          section_changed = before.needs_section &&
                            compute_section_set_fingerprint(site.sections, !site.config.menus_auto_sections.nil?) != before.section
          menu_changed = before.needs_menu &&
                         compute_menu_set_fingerprint(site) != before.menu
          taxonomy_changed = before.needs_taxonomy &&
                             compute_taxonomy_slug_fingerprint(site) != before.taxonomy
          lookup_changed = !before.lookup_targets.empty? &&
                           compute_get_page_lookup_fingerprint(site, before.lookup_targets, before.lookup_fields) != before.lookup

          # A moved bundle asset re-renders every `get_url` reader. Most
          # layouts call it.
          asset_urls_changed = (old_asset_urls = before.asset_urls) && bundle_asset_urls(site) != old_asset_urls

          return [] of Models::Page unless page_changed || section_changed || menu_changed || taxonomy_changed || lookup_changed || asset_urls_changed

          all_pages.select do |page|
            # A headless term `_index.md` renders only its body (the term
            # page's `term_content`, see render_term_bodies), whose shortcodes
            # read listings like any page's content does — so it is selected
            # here too, and callers hand it to render_term_bodies.
            next false unless page.render || page.term_metadata
            # The page's whole render closure: entry template, the shortcodes
            # its content calls (`{{ recent() }}` looping a section's pages
            # is a listing too, and its output lives in the page CONTENT,
            # which a re-render rebuilds) and its output-format templates.
            # A term body renders only its content, so only its shortcodes
            # count: its entry template (`section.html`) never renders it.
            deps = if page.render
                     page_template_scan(page, templates, site).listing
                   else
                     shortcodes = page_shortcode_templates(page)
                     next false if shortcodes.empty? && @template_deps
                     listing_set_deps_for(closure_blob(shortcodes, templates))
                   end
            # Mirrors filter_changed_pages: a section index renders its
            # section's page list even via `{{ section.list }}`, which leaves
            # no marker in the template source to scan for. A term body
            # renders no page list of its own.
            page_dep = deps.page || (page.is_a?(Models::Section) && page.render)
            (page_dep && page_changed) ||
              (deps.section && section_changed) ||
              (deps.menu && menu_changed) ||
              (deps.taxonomy_slug && taxonomy_changed) ||
              (deps.lookup && lookup_changed) ||
              (deps.asset_url && asset_urls_changed)
          end
        end

        # Everything the incremental strategies need to know about the pages a
        # save touched, captured BEFORE they were re-parsed (old taxonomy terms
        # to retract, old series, old reading-order neighbours, old output
        # files to delete on relocation).
        private record ReparsedPages,
          changed_pages : Array(Models::Page),
          affected_sections : Set(String),
          old_taxonomies_snapshot : Hash(String, Hash(String, Array(String))),
          old_series_names : Hash(String, String?),
          old_output_paths : Hash(String, Array(String)),
          order_changed : Bool,
          old_urls : Hash(String, String),
          old_neighbors : Hash(String, {Models::Page?, Models::Page?}),
          old_home_languages : Set(String)

        # Source path, language, section and version are fixed by discovery.
        # Compare every editable SortUtils key and the membership flags.
        private def navigation_keys(page : Models::Page)
          {page.title, page.weight, page.date, page.updated, page.render, page.has_redirect?, page.unlisted}
        end

        # Re-parse the changed content files in place (front matter, URL,
        # cascade defaults) and snapshot their pre-edit state. Shared by the
        # content-only and content+template incremental strategies.
        #
        # Returns nil when the edit is beyond incremental bookkeeping — a file
        # that is not in the site model (an excluded page that may have just
        # become publishable, or a filtered section _index whose [cascade]
        # still reaches descendants) or a changed section [cascade] — and the
        # caller must run a full build. nil is a sentinel distinct from "no
        # matching pages": that is a normal, empty result.
        private def reparse_changed_pages(
          changed_content_files : Array(String),
          site : Models::Site,
          config : Models::Config,
          output_dir : String,
          pages_map : Hash(String, Models::Page),
        ) : ReparsedPages?
          changed_pages = [] of Models::Page
          affected_sections = Set(String).new
          old_taxonomies_snapshot = {} of String => Hash(String, Array(String))
          old_series_names = {} of String => String?
          # Output files each changed page occupied BEFORE re-parse — a slug/
          # custom_path edit relocates the page, and the original file would
          # otherwise keep serving 200 for the rest of the session (and ship
          # if `public/` is deployed from it).
          old_output_paths = {} of String => Array(String)

          # Snapshot old neighbors before re-linking (for render set)
          order_changed = false
          old_urls = {} of String => String
          old_neighbors = {} of String => {Models::Page?, Models::Page?}
          # The languages whose homepage is written: a non-default page's
          # JSON-LD Home crumb links it only while it is (see
          # relationship_render_set).
          old_home_languages = home_languages(site)

          # Cascade context for re-applying section defaults to re-parsed pages
          # (parse_single_page resets fields from front matter only). Prefer
          # the cold build's pre-filter map: it still contains cascades from
          # draft/expired _index sections that site.sections no longer holds.
          cascade_map = @cascade_map || build_cascade_map(site.sections)

          changed_content_files.each do |file|
            relative_path = path_relative_to(file, "content")

            page = pages_map[relative_path]?
            unless page
              # Not in the site model: an excluded page (draft / future /
              # expired / parse-failed at startup) whose edit may have just
              # made it publishable, or a filtered section _index whose
              # [cascade] still reaches descendants. Incremental bookkeeping
              # can't see either — un-drafting a post used to be silently
              # skipped here until serve restart. A full rebuild re-admits
              # whatever this save changed. Files gone from disk are the
              # watcher's removed-file path; still skip those.
              if File.exists?(file)
                Logger.info "  Changed #{relative_path} is not in the site model — running full rebuild."
                return
              end
              next
            end

            # Editors can deliver the same source more than once in a batch.
            # Preserve the original state for taxonomy and output cleanup.
            next if old_urls.has_key?(page.path)

            # Snapshot before re-parse (includes property-backed taxonomies
            # like authors — see snapshot_page_taxonomies)
            old_taxonomies_snapshot[page.path] = snapshot_page_taxonomies(page, site)
            old_series_names[page.path] = page.series
            old_order = navigation_keys(page)
            old_urls[page.path] = page.url
            old_neighbors[page.path] = {page.lower, page.higher}
            old_cascade = page.is_a?(Models::Section) ? page.cascade : nil
            # Bundle assets publish under the page URL too, so a slug edit or
            # a draft must move / drop them with the page's own files.
            old_output_paths[page.path] = collect_page_output_paths(page, output_dir) + page_asset_outputs(page, output_dir)
            @unsettled_page_outputs.concat(old_output_paths[page.path])

            # Re-read, re-parse front-matter and recalculate URL
            parse_single_page(page)
            # A file may vanish after the watcher reports a modification.
            # Re-discover membership instead of publishing the old page.
            return if page.parse_failed
            page.generate_permalink(config.base_url)
            # A page that lost its last include or shortcode skips the
            # corresponding scan, so a cache miss won't replace its old body.
            @include_sources_mutex.synchronize { @expanded_raw_memo.delete(page.path) }
            @page_template_hash_mutex.synchronize do
              @page_template_hash_memo.delete(page.path)
              @page_shortcodes_memo.delete(page.path)
            end

            # A changed [cascade] affects descendant pages that are NOT in the
            # changed set — incremental bookkeeping can't reach them, so
            # escalate to a full rebuild (rare event, correctness first).
            if (previous_cascade = old_cascade) && page.is_a?(Models::Section) && page.cascade != previous_cascade
              Logger.info "  Section cascade changed in #{page.path} — running full rebuild."
              return
            end

            apply_cascade_to(page, cascade_map)
            # A schema violation fails the build: let the full build report
            # it (every page, sorted) and set the overlay.
            unless apply_content_schema(page, config, cascade_map).empty?
              Logger.info "  #{page.path} violates its [[content.schema]] — running full rebuild."
              return
            end

            # A page leaving the reading order is absent from the relink pass.
            if page.unlisted
              page.lower = nil
              page.higher = nil
            end
            order_changed ||= page.is_a?(Models::Section) || old_order != navigation_keys(page)
            changed_pages << page
            affected_sections << page.section
            # Also include ancestor sections that may list this page
            page.ancestors.each { |ancestor| affected_sections << ancestor.section }
          end

          ReparsedPages.new(changed_pages, affected_sections, old_taxonomies_snapshot, old_series_names, old_output_paths, order_changed, old_urls, old_neighbors, old_home_languages)
        end

        # A section leaving the build (drafted, expired) is still its
        # parent's subsection and every descendant's ancestor; incremental
        # bookkeeping only re-renders changed pages, so escalate to a full
        # rebuild, as a changed [cascade] does.
        private def excluded_section?(excluded_pages : Array(Models::Page)) : Bool
          return false unless section = excluded_pages.find(&.is_a?(Models::Section))
          Logger.info "  Section #{section.path} left the build — running full rebuild."
          true
        end

        # A bundle whose images have resized variants (`[image_processing]`)
        # moved to a new URL or left the build. The variants sit under the
        # old URL and only the full build's image hooks cut, map and prune
        # them, so escalate — rare, and correctness first.
        private def bundle_variants_move?(
          changed_pages : Array(Models::Page),
          excluded_pages : Array(Models::Page),
          before : Hash(String, String),
        ) : Bool
          variants = Content::Hooks::ImageHooks.resize_map_readonly
          return false if variants.empty?
          moved = changed_pages.select { |page| before[page.path]? != page.url } + excluded_pages
          moved.each do |page|
            next unless old_url = before[page.path]?
            bundle = File.dirname(page.path)
            next unless page.assets.any? { |asset| variants.has_key?(File.join(old_url, Utils::PathUtils.nfc(Utils::PathUtils.relative_file_path(asset, bundle)))) }
            Logger.info "  Image bundle #{page.path} moved or left the build — running full rebuild."
            return true
          end
          false
        end

        # Drop the re-parsed pages that the build options exclude (draft /
        # expired / future) from `changed_pages`, returning them. Same
        # contract as the full parse phase: the publication window is
        # re-stamped first so pages kept via --include-future /
        # --include-expired stay out of public artifacts and listings.
        # Which sections describe a term page (ParseContent#mark_term_metadata),
        # as {section path => {term page URL, winner?}}.
        private def term_metadata_state(site : Models::Site) : Hash(String, {String, Bool})
          state = {} of String => {String, Bool}
          site.sections.each do |section|
            url = section.term_page_url
            state[section.path] = {url, section.term_metadata} if url
          end
          state
        end

        # A re-parse reset the term-metadata flags of the files it read. Put
        # them back as they stood before it (`before`, term_metadata_state),
        # so this pass's first URL claims still see those files headless;
        # refresh_term_metadata then checks the edit left them true.
        private def restore_term_metadata(changed_pages : Array(Models::Page), before : Hash(String, {String, Bool})) : Nil
          return if before.empty?
          changed_pages.each do |page|
            next unless page.is_a?(Models::Section) && (state = before[page.path]?)
            page.render = false
            page.term_page_url = state[0]
            page.term_metadata = state[1]
          end
        end

        # Re-derive which files describe a term page from the edited page set
        # (minus the pages this edit excluded). False when the edit changed
        # that — a term appeared or vanished, a page lost its URL, a file
        # moved: a section then starts or stops publishing, which only a full
        # build gets right.
        private def refresh_term_metadata(site : Models::Site, config : Models::Config, changed_pages : Array(Models::Page), excluded_pages : Array(Models::Page), before : Hash(String, {String, Bool})) : Bool
          excluded = excluded_pages.to_set(&.path)
          pages = excluded.empty? ? site.pages : site.pages.reject { |p| excluded.includes?(p.path) }
          matches = match_term_files(pages, site.sections, config)
          after = {} of String => {String, Bool}
          matches.each { |path, file| after[path] = {file.url, file.shadowed_by.nil?} }
          return false unless after == before

          changed_pages.each do |page|
            next unless page.is_a?(Models::Section) && (file = matches[page.path]?) && file.shadowed_by.nil?
            next if page.url == file.url
            page.url = file.url
            page.permalink = nil
          end
          true
        end

        private def apply_publication_exclusions!(
          changed_pages : Array(Models::Page),
          options : Config::Options::BuildOptions,
        ) : Array(Models::Page)
          excluded_pages = [] of Models::Page
          now = options.publication_time
          changed_pages.each(&.refresh_unpublished!(now))
          unless options.drafts
            excluded_pages.concat(changed_pages.select(&.draft))
            changed_pages.reject!(&.draft)
          end
          unless options.include_expired
            excluded_pages.concat(changed_pages.select { |p| p.expires.try { |e| e <= now } || false })
            changed_pages.reject! { |p| p.expires.try { |e| e <= now } || false }
          end
          unless options.include_future
            excluded_pages.concat(changed_pages.select { |p| p.date.try { |d| d > now } || false })
            changed_pages.reject! { |p| p.date.try { |d| d > now } || false }
          end
          excluded_pages
        end

        # Remove excluded pages from the site indices and delete every output
        # file the edit orphaned: the excluded pages' files, and for the
        # surviving pages the set difference between their old and new output
        # paths — a relocation (slug/custom_path change) moves EVERY output,
        # but a front-matter edit can also drop just a sibling format
        # (`outputs = ["json"]` removed) while the primary path stays put.
        private def drop_excluded_and_orphaned_outputs(
          site : Models::Site,
          changed_pages : Array(Models::Page),
          excluded_pages : Array(Models::Page),
          old_output_paths : Hash(String, Array(String)),
          output_dir : String,
        ) : Nil
          unless excluded_pages.empty?
            excluded_paths = excluded_pages.to_set(&.path)
            site.pages.reject! { |p| excluded_paths.includes?(p.path) }
            site.sections.reject! { |p| excluded_paths.includes?(p.path) }
            excluded_pages.each do |p|
              stale = (old_output_paths[p.path]? || [get_output_path(p, output_dir)].compact).dup
              # Alias stubs, pagination and a copied Markdown source are not
              # in that list. A warm serve start never rendered the page, so
              # the cache entry is the only record of them.
              stale.concat(take_recorded_derived_outputs(p, output_dir))
              prune_unclaimed_outputs(stale, output_dir)
            end
            prune_unclaimed_outputs(withheld_raw_outputs(output_dir), output_dir)
          end

          relocated = [] of String
          changed_pages.each do |page|
            next unless olds = old_output_paths[page.path]?
            current = collect_page_output_paths(page, output_dir) + page_asset_outputs(page, output_dir)
            relocated.concat(olds - current)
            # The primary file moved or the page stopped publishing
            # (`render = false`). Derived files sit beside it.
            if (primary = olds.first?) && !current.includes?(primary)
              relocated.concat(take_recorded_derived_outputs(page, output_dir))
            end
          end
          # A relocated bundle's assets are published at its new URL (unchanged
          # copies are skipped by size + mtime).
          process_assets(changed_pages, output_dir, false) unless relocated.empty?
          prune_unclaimed_outputs(relocated, output_dir) unless relocated.empty?
          settle_page_outputs(output_dir, except: old_output_paths.values.flatten)
        end

        # Derived outputs recorded for `page`: the in-session map when this
        # process rendered it, otherwise the cache entry a warm `serve
        # --cache` start left untouched. Removes the map entry so
        # `prune_unclaimed_outputs` does not keep the file.
        private def take_recorded_derived_outputs(page : Models::Page, output_dir : String) : Array(String)
          recorded = @page_derived_mutex.synchronize { @rendered_derived_outputs.delete(page.path) }
          return recorded unless recorded.nil?
          return [] of String unless cache = @cache
          source, _ = cache_paths_for(page, output_dir)
          cache.derived_paths_for(source)
        end

        # The pages whose output-URL verdict this pass flips against
        # `previously_suppressed` (the last pass's losers): they join or leave
        # the series and related posts a loser is kept out of, which only
        # recompute around the pages they are told changed.
        private def publish_flips(site : Models::Site, previously_suppressed : Array(Models::Page), losers : Set(String)) : Array(Models::Page)
          return [] of Models::Page unless site.config.series.enabled || site.config.related.enabled
          return [] of Models::Page if previously_suppressed.empty? && losers.empty?
          was = previously_suppressed.map(&.path).to_set
          site.pages.select { |p| losers.includes?(p.path) != was.includes?(p.path) }
        end

        # Pages that lost an output-path collision before this pass and own
        # their URL again. The edit that freed the URL was to the OTHER page,
        # so nothing selects them: their HTML and bundle files stayed the old
        # winner's. Copies the bundle files; the caller re-renders the pages.
        # Pages of `all_pages` that just LOST their URL go the other way: the
        # full build publishes none of their bundle files, so they are pruned.
        private def regained_output_pages(previously_suppressed : Array(Models::Page), all_pages : Array(Models::Page), output_dir : String) : Array(Models::Page)
          regained = previously_suppressed.reject(&.output_suppressed)
          process_assets(regained, output_dir, false) unless regained.empty?
          lost = all_pages.select(&.output_suppressed) - previously_suppressed
          unless lost.empty?
            stale = lost.flat_map { |p| page_asset_outputs(p, output_dir) } + withheld_raw_outputs(output_dir)
            prune_unclaimed_outputs(stale, output_dir)
          end
          regained
        end

        # Prune what an earlier pass that raised after its re-parse left
        # unsettled (see `@unsettled_page_outputs`) — less `except`, the
        # paths the caller has just settled itself — and empty the set.
        private def settle_page_outputs(output_dir : String, except : Array(String) = [] of String) : Nil
          return if @unsettled_page_outputs.empty?
          leftover = @unsettled_page_outputs.to_a - except
          @unsettled_page_outputs.clear
          prune_unclaimed_outputs(leftover.sort!, output_dir) unless leftover.empty?
        end

        # Re-render pages using reloaded templates without re-parsing content.
        # Useful when only template files have been modified. With template
        # dependency tracking active, only the pages whose template closure
        # includes an edited template are re-rendered; otherwise (tracking
        # off, a dynamic include in the graph, or templates added/removed)
        # every page re-renders as before.
        #
        # `force_pages` are rendered regardless of template impact — callers
        # that re-parsed content (run_incremental_then_rerender) pass them so
        # the selective path can't skip a content-changed page. Their taxonomy
        # membership may have changed too, so taxonomy pages regenerate
        # whenever force_pages are present.
        #
        # `membership_changed` signals that pages left the built set in this
        # pass (a draft/expired/future flip): the SEO surfaces and taxonomy
        # pages must refresh even when no template content changed, and the
        # identical-templates early return must not skip that work.
        #
        # `listing_sets` is the caller's pre-re-parse snapshot of the page-set
        # projections (see snapshot_listing_sets): the selective render set
        # must also take in the listing pages that print a projection the
        # content re-parse moved. Nil for a pure template edit, which changes
        # no page metadata.
        def run_rerender(
          options : Config::Options::BuildOptions,
          force_pages : Array(Models::Page)? = nil,
          membership_changed : Bool = false,
          listing_sets : ListingSetSnapshot? = nil,
        ) : Bool
          @render_workers = options.workers
          config = @config
          site = @site

          unless config && site
            return run(options)
          end

          options.apply_build_config!(config.build)
          start_time = Time.instant
          begin_serve_pass
          clear_broken_internal_links

          # Reload templates from disk & reset all runtime caches.
          # Keep the old sources so the dependency graph can diff them.
          old_templates = @templates
          old_shadowed = @shadowed_template_hashes
          @templates = nil
          @render_global_vars = nil
          @page_collections = PageCollections::Indexed
          @cache_manager.clear_runtime
          templates = load_templates
          @templates = templates

          # Refresh invalidation mode for the reloaded template set. Mirror
          # phases/initialize.cr: snapshot-escaping refs (./-prefixed,
          # non-template extensions, shadowed exact-ext variants) are read
          # from disk at render time, so their contents must be folded into
          # the global hash here too — otherwise serve rerenders and
          # `build --cache` disagree on every page's cache entry.
          deps = @template_deps
          @global_templates_hash = Cache.compute_templates_hash(templates)
          if (graph = deps) && !graph.snapshot_escaping_refs.empty?
            @global_templates_hash = fold_snapshot_escaping_refs(@global_templates_hash, graph.snapshot_escaping_refs)
          end
          @per_page_template_hash = config.build.template_deps &&
                                    (deps.try { |d| !d.dynamic? } || false)

          output_dir = options.output_dir
          minify = options.minify
          highlight = options.highlight && site.config.highlight.enabled
          verbose = options.verbose

          all_pages = (site.pages + site.sections).as(Array(Models::Page))
          renderable_pages = all_pages.select(&.render)

          # Re-claim output URLs (see run_incremental): forced content edits
          # may have introduced or resolved a slug/alias collision. Before
          # the listing fan-out and the globals, which both read the verdicts.
          previously_suppressed = all_pages.select(&.output_suppressed)
          @output_url_winners = compute_output_url_winners(all_pages)

          # Selective re-render: same template set, fully static graph.
          # `old_shadowed` guards extension-shadowed variants (foo.j2 next to
          # foo.html): they aren't in the snapshot hash, but an explicit
          # `{% include "foo.j2" %}` reads them from disk — an edit there
          # used to hit the "contents are identical" early return forever.
          affected_templates : Set(String)? = nil
          changed_template_names : Set(String)? = nil
          # True when the change can alter page CONTENT and summaries
          # (shortcode/hook templates in the affected closure), not just the
          # layout — drives the summary recompute and SEO-surface refresh.
          content_semantics_changed = false
          if @per_page_template_hash && deps && old_templates &&
             old_templates.keys.sort! == templates.keys.sort! &&
             old_shadowed == @shadowed_template_hashes
            changed = Set(String).new
            templates.each do |name, source|
              changed << name if old_templates[name]? != source
            end
            changed_template_names = changed
            if changed.empty? && (force_pages.nil? || force_pages.empty?) && !membership_changed
              Logger.info "Template change detected, but contents are identical — nothing to re-render."
              return true
            end
            affected = deps.dependents_closure(changed)
            if affected.any? { |n| n.starts_with?("hooks/") || n.starts_with?("shortcodes/") }
              # Hook templates aren't in the {% include %}/{% extends %}
              # dependency graph (they're invoked from Markdown rendering,
              # not template rendering), and shortcode output is embedded in
              # page content AND summaries that listing pages and feeds
              # re-print — the per-page graph can't scope either, so fall
              # back to a full re-render. Checking the CLOSURE (not just the
              # changed set) also catches a partial included by a
              # shortcode/hook template.
              affected_templates = nil
              content_semantics_changed = true
            else
              affected_templates = affected
            end
            Logger.info "Template change detected (#{changed.join(", ")}). Re-rendering affected pages..." if options.verbose && !changed.empty?
          else
            Logger.info "Template change detected. Re-rendering all pages..." if options.verbose
          end

          # From here this pass rewrites the output (Cache#invalidate_on_disk).
          @cache.try(&.invalidate_on_disk)

          # Term bodies (headless) the listing fan-out selected — rendered by
          # render_term_bodies below, never by the page pass.
          fanout_term_bodies = [] of Models::Page
          pages_to_render = if affected_templates && deps
                              selected = renderable_pages.select do |page|
                                entry = determine_template(page, templates, site)
                                affected_templates.includes?(entry) ||
                                  page_scan_texts(page).any? { |text| deps.shortcodes_used_in(text).any? { |sc| affected_templates.includes?(sc) } } ||
                                  format_templates_affected?(page, templates, site, affected_templates)
                              end
                              if force_pages || listing_sets
                                seen = Set(String).new(selected.size)
                                selected.each { |page| seen << page.path }
                                if forced = force_pages
                                  forced.each do |page|
                                    selected << page if page.render && seen.add?(page.path)
                                  end
                                end
                                if sets = listing_sets
                                  listing_fanout_pages(site, templates, all_pages, sets).each do |page|
                                    next unless seen.add?(page.path)
                                    page.render ? (selected << page) : (fanout_term_bodies << page)
                                  end
                                end
                              end
                              selected
                            else
                              renderable_pages
                            end

          if options.verbose && affected_templates && pages_to_render.size < renderable_pages.size
            Logger.info "  #{pages_to_render.size} of #{renderable_pages.size} pages affected."
          end

          global_vars = build_render_globals(site, options.cache_busting)
          # Refresh the stash render_global_vars_or_build serves — the 404
          # page and taxonomy regeneration below would otherwise render
          # against the site snapshot of the last FULL build.
          @render_global_vars = global_vars
          @pages_by_path = build_pages_by_path(site)
          cache = @cache || Cache.new(enabled: false)

          # Recompute <!-- more --> summaries with the reloaded templates —
          # but only when they can actually change: a shortcode/hook template
          # anywhere in the affected closure (content_semantics_changed), an
          # unclassifiable template change (changed_template_names nil), or
          # force_pages arriving from run_incremental_then_rerender with
          # summary_html reset to nil by parse_single_page. A layout-only
          # edit skips the recompute entirely (it can't affect summaries and
          # would re-run per-page Crinja work on every keystroke).
          forced = force_pages || [] of Models::Page
          summaries_affected = !forced.empty? ||
                               changed_template_names.nil? ||
                               content_semantics_changed ||
                               # A layout edit that adds (or drops) the first
                               # excerpt reader: render_page_summaries redoes
                               # every page's excerpt.
                               auto_summary_read?(site, all_pages) != @auto_summary_read
          if summaries_affected
            # force_pages with render:true are already in pages_to_render;
            # render:false ones are excluded from the render set but their
            # summaries still feed listings and feeds.
            summary_pages = pages_to_render + forced.reject(&.render)
            render_page_summaries(summary_pages, site, templates, highlight,
              link_targets: all_pages, global_vars: global_vars)

            # The Crinja value caches and `global_vars` above were built
            # BEFORE the recompute, so they still embed the OLD summary_html
            # — a listing page printing `{{ p.summary }}` would re-render
            # with the stale output (page body new, its summary everywhere
            # else old). Drop the page-value caches and rebuild the globals
            # from the fresh summaries.
            @crinja_cache_mutex.synchronize do
              @page_crinja_value_cache.clear
              @section_pages_crinja_cache.clear
              @section_pages_url_index_cache.clear
            end
            aggregate_site_authors(site)
            global_vars = build_render_globals(site, options.cache_busting)
            @render_global_vars = global_vars
          end

          regained_output_pages(previously_suppressed, all_pages, output_dir).each do |page|
            pages_to_render << page if page.render && !pages_to_render.includes?(page)
          end

          # User feed templates (rss.xml/atom.xml overrides) are not entry
          # templates for any page, so an edit to one — or to a partial they
          # include (dependents_closure above already folded includes) —
          # selects ZERO pages to re-render. The feed output still changed:
          # force the SEO-surface refresh and per-term taxonomy feed
          # regeneration below. Nil affected_templates means "anything may
          # have changed", which both conditions already treat as affected.
          feed_templates_affected = affected_templates.nil? ||
                                    Content::Seo::Feeds::FEED_TEMPLATE_KEYS.values.any? { |key| affected_templates.includes?(key) }

          error_overlay = options.error_overlay
          restore_feed_bodies(site, templates, highlight, global_vars, options.parallel, pages_to_render)
          count = if pages_to_render.empty?
                    0
                  elsif options.parallel && pages_to_render.size > 1
                    process_files_parallel(pages_to_render, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
                  else
                    process_files_sequential(pages_to_render, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, error_overlay: error_overlay, profiler: active_profiler)
                  end
          # Term bodies change only with content semantics: a template set the
          # selective path can't scope (shortcode/hook edits land here), or a
          # forced page (run_incremental_then_rerender: the re-parsed term file,
          # or one linking to a page the edit moved), or a body whose
          # shortcodes read a projection the forced edit moved (the fan-out).
          # A layout edit leaves them — and their link checks — alone. Every
          # case that renders one also regenerates the taxonomy pages below.
          render_term_bodies(affected_templates.nil? ? site.sections : (forced | fanout_term_bodies).compact_map(&.as?(Models::Section)), site, templates, highlight, global_vars, options.parallel)
          raise_on_broken_internal_links!(output_dir)
          regenerate_amp_mirrors(pages_to_render, site, output_dir, verbose)

          # Re-generate the 404 page with the new template — and whenever
          # content moved: it renders the same site-wide listings (a docs
          # sidebar, the nav) as every other page, so a retitled page or
          # section left it printing the old names.
          if affected_templates.nil? || affected_templates.includes?("404") ||
             (force_pages && !force_pages.empty?) || membership_changed
            generate_404_page(site, templates, output_dir, minify, verbose, global_vars)
          end

          # Re-generate taxonomy pages with new templates. Their template
          # resolution falls back taxonomy_term -> taxonomy -> page, so any
          # of those being affected triggers the regeneration. Forced content
          # pages may have changed taxonomy membership — regenerate then too.
          taxonomy_sections = if affected_templates.nil? ||
                                 (force_pages && !force_pages.empty?) ||
                                 membership_changed ||
                                 feed_templates_affected ||
                                 ["taxonomy", "taxonomy_term", "page"].any? { |name| affected_templates.includes?(name) }
                                Content::Taxonomies.generate(site, output_dir, templates, verbose, builder: self)
                              else
                                [] of Models::Section
                              end

          # Content semantics changed in this pass — either re-parsed content
          # (run_incremental_then_rerender) or shortcode/hook template edits
          # that rewrote the page.content / summary_html that sitemap, feeds,
          # search, and llms embed. Refresh those surfaces. A pure layout
          # edit still skips this — template output doesn't feed them —
          # UNLESS the edit touched a user feed template, whose output IS a
          # generated surface (see feed_templates_affected above) — or pages
          # LEFT the built set this pass (membership_changed): sitemap,
          # feeds, search and llms would keep listing them otherwise.
          if summaries_affected || feed_templates_affected || membership_changed
            seo_pages = (site.pages + site.sections).as(Array(Models::Page))
            seo_pages += taxonomy_sections unless taxonomy_sections.empty?
            regenerate_seo_surfaces(seo_pages, site, output_dir, verbose, options.parallel, include_robots: true, options: options)
          elsif site.config.pwa.enabled
            # A layout-only template edit rightly skips the SEO surfaces
            # (their inputs didn't change) — but it DID rewrite page HTML,
            # and sw.js content-hashes the precached pages' bytes, so the
            # service worker must still be refreshed. Warn-and-continue,
            # matching regenerate_seo_surfaces: a transient failure here
            # must not skip cache.save below.
            regenerate_service_worker(site, output_dir, verbose)
          end

          sweep_stale_derived_outputs(output_dir, by_path: @pages_by_path)
          record_serve_cache_keys(site, all_pages, templates, cache, options)
          write_html_stats(complete: false)
          cache.save if options.cache

          elapsed = Time.instant - start_time
          Logger.outcome("rebuilt", "#{count} #{count == 1 ? "page" : "pages"} · re-render", :result, elapsed.total_milliseconds)
          report_cache_stats(verbose)
          true
        end

        # True when a modified template feeds a `[[content.generate]]`
        # `body_template` — the body template itself, or a partial it
        # (transitively) includes. Bodies are rendered while the content is
        # GENERATED (Read phase), so only a full build re-runs them: the
        # re-render strategies re-render pages from the bodies they already
        # hold, and the body file (often `.md`) is not even in the template
        # snapshot, so the edit read as "contents are identical".
        # Inline template specs (`body = "{% include 'partials/x.html' %}"`,
        # a templated `description`, …) render at that same point, so a
        # partial THEY include counts too.
        # `changed_paths` are watcher paths (`templates/gen/product.md`).
        def generate_body_template_changed?(changed_paths : Array(String)) : Bool
          config = @config
          return false unless config
          body_names = config.content_generate.compact_map(&.body_template)
          inline_specs = config.content_generate.flat_map do |rule|
            ([rule.slug, rule.title, rule.body, rule.date, rule.description] + rule.taxonomies.values)
              .compact.select { |spec| ContentGenerate.template_spec?(spec) }
          end
          return false if (body_names.empty? && inline_specs.empty?) || changed_paths.empty?

          changed_files = changed_paths.map { |path| Path[path].normalize.to_s }.to_set
          changed_names = changed_paths.compact_map do |path|
            next unless path.starts_with?("templates/")
            path_relative_to(path, "templates").sub(TEMPLATE_EXTENSION_REGEX, "")
          end.to_set
          snapshot = @templates || {} of String => String

          body_changed = body_names.any? do |name|
            # The body loads through the filesystem fallback, i.e. the
            # literal file under templates/.
            body_file = Path["templates", name].normalize.to_s
            next true if changed_files.includes?(body_file)
            next false unless File.file?(body_file)
            key = name.sub(TEMPLATE_EXTENSION_REGEX, "")
            graph = TemplateDeps.new(snapshot.merge({key => File.read(body_file)}))
            reaches?(graph, key, changed_names)
          end
          return true if body_changed
          return false if inline_specs.empty?

          # One synthetic graph node holding every inline spec; the NUL key
          # can never name a real template.
          key = "\0content.generate"
          graph = TemplateDeps.new(snapshot.merge({key => inline_specs.join('\n')}))
          reaches?(graph, key, changed_names)
        end

        # A computed include (`{% include 'partials/' ~ name %}`) in `key`'s
        # closure leaves what it reaches unknown, so any template edit counts
        # (TemplateDeps#reaches_dynamic?).
        private def reaches?(graph : TemplateDeps, key : String, changed_names : Set(String)) : Bool
          return false if changed_names.empty?
          graph.reaches_dynamic?(key) || !(graph.closure(key) & changed_names).empty?
        end

        # Leave the `--cache` keys describing the tree this serve pass wrote,
        # as the cold build does for its own. Left at the session's first
        # build, an edit made in serve and reverted offline matched them on
        # the next start, which then kept every listing this session had
        # re-rendered with the edit. The pass re-rendered every listing the
        # edit moved, so the current page/section-set fingerprints describe
        # the tree (an auto OG `image` is left out of both, see fp_image).
        # The render inputs (`env()`, `load_data()`, image sources,
        # asset names) are not what serve decides re-renders by, so when they
        # moved during the session the stored digest is spoiled instead: the
        # next start then renders every page. Skipped while a fast-start
        # background pass is pending — render_deferred records then.
        private def record_serve_cache_keys(site : Models::Site, all_pages : Array(Models::Page), templates : Hash(String, String), cache : Cache, options : Config::Options::BuildOptions) : Nil
          return unless options.cache && @deferred_cache_keys.nil?
          cache.record_set_fingerprints(
            compute_page_set_fingerprint(all_pages, listing_page_fields(templates)),
            compute_section_set_fingerprint(site.sections, !site.config.menus_auto_sections.nil?))

          stored = cache.render_inputs_hash
          return if stored.empty?
          known = cache.render_input_keys
          reads = Content::Processors::TemplateEngine.take_render_reads
          values = {} of String => String
          return if reads.all? { |key| known.includes?(key) } &&
                    render_inputs_digest(render_globals_digest(site.config, options.cache_busting), known, values) == stored
          cache.record_render_inputs("moved during serve", (known + reads.to_a).uniq.sort!)
        end

        # A section can enable the first feed through front matter without
        # reloading config. Rebuild the bodies of unselected pages once, using
        # the same shortcode and link pipeline as a warm cache hit. Keep them
        # until the next full build, even if the feed is toggled off again.
        private def restore_feed_bodies(site : Models::Site, templates : Hash(String, String), highlight : Bool,
                                        global_vars : Hash(String, Crinja::Value), parallel : Bool, rendering : Array(Models::Page)) : Nil
          return unless @discard_page_bodies && site.sections.any?(&.generate_feeds)
          @discard_page_bodies = false
          hydrate_cached_page_content(site.pages - rendering, site, templates, highlight, global_vars, parallel)
        end

        # Are there any pages stashed by `--fast-start` waiting to render?
        # Server checks this to decide whether to spawn the background fiber.
        def has_deferred_pages? : Bool
          if pages = @deferred_pages
            !pages.empty?
          else
            false
          end
        end

        # Render pages that were skipped on the initial `--fast-start` build.
        # Runs after the dev server is already serving the priority subset,
        # so user-visible "ready" time stays bounded on large sites.
        # Regenerates SEO/search files at the end since feeds and the search
        # index pull from `page.content`, which was empty for deferred pages
        # during the initial Generate phase.
        #
        # Also runs the BeforeRender hooks for the remaining work the
        # cold pass deferred — OG image generation for non-priority pages
        # and image resizing for static/content_file globs + non-priority
        # page assets. Without this step those images never get produced
        # in a fast-start serve session until the user saves a file.
        def render_deferred(options : Config::Options::BuildOptions, *, run_post_hooks : Bool = true) : Int32
          @render_workers = options.workers
          pages = @deferred_pages
          return 0 if pages.nil? || pages.empty?

          site = @site
          templates = @templates
          unless site && templates
            Logger.warn "render_deferred called before initial build completed; skipping."
            return 0
          end

          options.apply_build_config!(site.config.build)
          Logger.info "Fast-start: background-rendering #{pages.size} deferred page(s)..."
          start_time = Time.instant
          begin_serve_pass

          output_dir = options.output_dir
          minify = options.minify
          highlight = options.highlight && site.config.highlight.enabled
          verbose = options.verbose
          cache = @cache || Cache.new(enabled: false)
          # This pass writes most of the site (Cache#invalidate_on_disk).
          cache.invalidate_on_disk

          # Re-run the BeforeRender hooks against the full page set. The
          # ctx carries no priority_pages this time, so OG image
          # generation and image resizing process whatever the cold pass
          # left undone. We construct a fresh context rather than reusing
          # the original — the original's priority_pages would short-
          # circuit the very hooks we want to fully execute here.
          deferred_ctx = Lifecycle::BuildContext.new(options)
          # The hooks record what they publish through the builder: without
          # it, every `resize_image(op=…)` variant the deferred pages printed
          # went unrecorded and the sweep below deleted the priority pages'.
          deferred_ctx.builder = self
          deferred_ctx.site = site
          deferred_ctx.config = site.config
          deferred_ctx.pages = site.pages
          deferred_ctx.sections = site.sections
          deferred_ctx.templates = templates
          deferred_ctx.output_dir = output_dir
          deferred_ctx.priority_pages = nil
          deferred_ctx.profiler = @profiler if @profiler.try(&.enabled?)
          # Still a partial pass — the priority pass just wrote OG
          # manifest entries we must not truncate. Without this flag the
          # deferred pass would overwrite `.og_manifest.json` with only
          # its own slugs and the next cold start would re-render every
          # priority page's OG image from scratch.
          deferred_ctx.partial_render = true

          # Trigger BeforeRender hooks directly — we're not re-running the
          # Render phase, just the prep work it would have done. A hook
          # that fails here (an I/O error is raised, not returned as Abort)
          # must not cost the deferred pages: warn and render them anyway.
          begin
            @lifecycle.trigger(Lifecycle::HookPoint::BeforeRender, deferred_ctx)
          rescue ex : Hwaro::HwaroError
            Logger.warn "Fast-start: #{ex.message}"
          end
          # The page values the cold pass cached predate the fields those
          # hooks just filled for the deferred pages (`image`, summaries).
          @cache_manager.clear("page_crinja_value", "section_pages_crinja", "section_assets_crinja",
            "series_crinja", "ancestors_crinja", "related_posts_crinja", reset_stats: false)

          global_vars = build_render_globals(site, options.cache_busting)
          if rerender_image_summaries((site.pages + site.sections).as(Array(Models::Page)), site, templates, highlight, global_vars)
            global_vars = build_render_globals(site, options.cache_busting)
          end
          # Keep the 404/taxonomy stash in sync (see run_incremental).
          @render_global_vars = global_vars
          @pages_by_path = build_pages_by_path(site)
          # The priority pages too: they listed the deferred pages without
          # those fields. A small set (homepage, top sections, N recent).
          renderable = (@priority_pages + pages).select(&.render)

          # Most of the site renders here, so `--stream` batches it like the
          # cold pass's Render phase.
          count = if options.streaming?
                    render_streaming(renderable, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, options.error_overlay, options.parallel, options.batch_size, !generated_outputs_read_content?(site))
                  elsif options.parallel && renderable.size > 1
                    process_files_parallel(renderable, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, error_overlay: options.error_overlay, profiler: active_profiler)
                  else
                    process_files_sequential(renderable, site, templates, output_dir, minify, cache, highlight, verbose, global_vars, error_overlay: options.error_overlay, profiler: active_profiler)
                  end
          # Strict [links] broken_internal = "error": this pass continues the
          # initial fast-start build, so don't clear here. If the priority
          # fan-out already raised, its entries are still in the accumulator
          # (raising never clears) and get re-reported alongside whatever the
          # deferred pages collected — acceptable: those links are still
          # broken, and @rebuild_failed escalates the next watch rebuild to a
          # full build, which clears at entry. The server's fast-start fiber
          # rescues this and routes it into the error overlay via
          # notify_build_error; the server keeps running.
          raise_on_broken_internal_links!(output_dir)
          regenerate_amp_mirrors(renderable, site, output_dir, verbose)
          # The cold pass wrote the 404 page from the same pre-hook values.
          generate_404_page(site, templates, output_dir, minify, verbose, global_vars)

          # Refresh feeds / sitemap / search now that every page has rendered
          # content. Without this, feed descriptions and the search index
          # only cover the priority subset. Per-taxonomy RSS feeds and tag
          # listing pages pull from `page.content` too, so they have to be
          # regenerated for the same reason — matches `run_rerender`.
          # Regenerate taxonomy pages BEFORE the SEO surfaces and merge them
          # into the page set. Previously taxonomy generation ran after the
          # sitemap, so its pages never appeared in it (taxonomy.sitemap/feed
          # had no effect on this deferred pass).
          taxonomy_sections = Content::Taxonomies.generate(site, output_dir, templates, verbose, builder: self)
          all_pages = (site.pages + site.sections + taxonomy_sections).as(Array(Models::Page))
          regenerate_seo_surfaces(all_pages, site, output_dir, verbose, options.parallel, options: options)

          sweep_stale_derived_outputs(output_dir)
          # Only now does the output match the keys the cold pass computed;
          # left unrecorded, a later `--cache` start compared against an
          # older session's and skipped pages this session had changed.
          if options.cache && (keys = @deferred_cache_keys)
            page_set_fp, section_set_fp, render_globals, render_input_values, rendered_every_page = keys
            cache.record_set_fingerprints(page_set_fp, section_set_fp)
            record_render_reads(cache, render_globals, render_input_values, rendered_every_page)
          end
          write_html_stats(complete: false)
          cache.save if options.cache
          @deferred_cache_keys = nil

          # Clear the stash so a second call is a no-op and subsequent
          # watch-triggered full rebuilds start clean.
          @deferred_pages = nil

          elapsed = Time.instant - start_time
          Logger.outcome("rendered", "#{count} #{count == 1 ? "page" : "pages"} (#{pages.size} deferred)", :result, elapsed.total_milliseconds)
          run_post_build_hooks(site.config) if run_post_hooks
          count
        ensure
          # Also when the pass raises: nothing renders them again.
          @priority_pages = [] of Models::Page
          clear_filter_relations_hashes
        end
      end
    end
  end
end
