# Builder — the URL plan behind `hwaro tool urls`.
#
# Reopens `Builder`; required from ../builder.cr. Parts only reopen the
# class: no requires, no load-time statements, no ivar declarations
# (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Core
    module Build
      class Builder
        # One URL a build publishes. `kind` is "page", "section", "alias",
        # "pagination", "taxonomy", "term", "feed", "reading", or "source"
        # (the copied `index.md` from `[markdown_source]` mode `copy`).
        # `source` is the content file behind it, nil for a URL no authored
        # file owns (taxonomy pages, feeds, `[[content.generate]]` pages).
        # Repository mode adds no file and no row.
        record PlannedUrl, url : String, kind : String, source : String?, redirect_target : String? = nil do
          def output_file_key : String?
            return unless key = Utils::PathUtils.output_file_key(url)
            if url.ends_with?('/') || kind.in?("page", "section", "taxonomy", "term", "pagination")
              Path.posix(key, "index.html").to_s
            else
              key
            end
          end
        end

        # The URLs `run(options)` would publish, in write order, with no
        # template rendered, nothing written and no network request.
        #
        # Runs the build's own ReadContent, ParseContent and Transform phases
        # (publish filters, cascade, permalinks, languages, versions,
        # `[[content.generate]]`), then asks the writers' own planners what
        # they would write: `compute_output_url_winners` (collisions),
        # `each_alias_output`, `section_pagination`,
        # `Taxonomies.planned_urls` and `Feeds.published_outputs`. A second
        # copy of any of those rules would be a preview that drifts from the
        # site.
        #
        # Not run: `[build] hooks`, `[[data.remote]]` fetches (a tool never
        # touches the network; a `[[content.generate]]` rule over a remote
        # key is skipped with a warning, as `tool list` skips it), the lifecycle hooks (none touches the
        # page set before Render) and everything from Render on. Not listed:
        # files that are not routes of their own — static and bundle files,
        # sitemap/robots/llms/search index, `[outputs]` formats, AMP mirrors.
        # `[markdown_source]` mode `copy` is listed as kind `source` (the
        # same path the render would write). Repository mode adds no row.
        def plan_urls(options : Config::Options::BuildOptions, *, cascade_sections : Array(Models::Section)? = nil, resolve_redirects : Bool = false) : Array(PlannedUrl)
          Utils::SourceRoot.guard_project!
          config = Models::Config.load(env: options.env)
          @config = config
          options.apply_build_config!(config.build)
          output_dir = options.output_dir

          ctx = Lifecycle::BuildContext.new(options)
          ctx.builder = self
          @context = ctx
          profiler = Profiler.new(enabled: false)

          # The side-effect-free part of the Initialize phase: no output
          # directory, no static copy, no cache file.
          @cache = Cache.new(enabled: false, cache_path: Cache.path_for(false))
          @output_cwd = Dir.current
          site = Models::Site.new(config)
          @site = site
          # `[[content.generate]]` plans pages from the data tree (the
          # disk half of `load_data_files`), and `[git] use_date` dates feed
          # `[permalinks]` tokens.
          DataDisk.load_tree.children.each { |key, child| site.data[key] = DataDisk.tree_to_crinja(child) }
          remote_keys = config.data_remote.map(&.key.downcase)
          config.content_generate.reject! do |rule|
            root_key = rule.source.split('.').first
            next false unless remote_keys.includes?(root_key.downcase)
            Logger.warn "[[content.generate]] \"#{rule.source}\": remote source — its pages are not listed (a build fetches site.data.#{root_key}; `tool urls` does not)."
            true
          end
          collect_git_info(config)
          ctx.site = site
          ctx.config = config

          phases = [
            -> do
              result = execute_read_content_phase(ctx, profiler)
              # Parse mutates the section objects, but later filters the
              # array. Keep their references only when diagnostics need them.
              cascade_sections.try &.concat(ctx.sections).concat(ctx.excluded_cascade_sections)
              result
            end,
            -> { execute_parse_content_phase(ctx, profiler) },
            -> { execute_transform_phase(ctx, profiler) },
          ]
          phases.each do |phase|
            next if phase.call == Lifecycle::HookResult::Continue
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_INTERNAL,
              message: "Could not plan the site's URLs — see the log above for the failing phase.",
            )
          end

          # Loaded only now: with templates in hand the parse phase renders
          # every page summary. The pagination gate below needs their names.
          templates = load_templates
          ctx.templates = templates

          all_pages = ctx.all_pages
          if markdown_source_copy? || !config.outputs.print_sections.empty?
            collect_static_files("static", output_dir, config.static, incremental: false, claim_outputs: false)
          end
          @output_url_winners = compute_output_url_winners(all_pages)
          record_markdown_source_aux_directories(site, templates, output_dir, plan_only: true)
          validate_pagination_output_directories(site, templates, output_dir)

          @pages_by_path = build_pages_by_path(site) if resolve_redirects
          planned = [] of PlannedUrl
          output_writers(all_pages).each do |page|
            source = page.synthesized? ? nil : File.join("content", page.path)
            plan_page(page, site, templates, output_dir, source, planned, resolve_redirects)
            each_alias_output(page, output_dir) do |url, dest|
              planned << PlannedUrl.new(alias_stub_url(url, dest, output_dir), "alias", source, page.url)
            end
          end

          taxonomy = Content::Taxonomies.planned_urls(site, output_dir)
          taxonomy.each { |entry| planned << PlannedUrl.new(entry.url, entry.kind, nil) }
          plan_term_aliases(site, taxonomy, output_dir, planned)

          Content::Seo::Feeds.published_outputs(all_pages, config, output_dir).each do |path|
            next unless file = Utils::PathUtils.relative_path(path, output_dir)
            planned << PlannedUrl.new(output_file_url(file), "feed", nil)
          end

          unless config.outputs.print_sections.empty?
            occupied = planned.compact_map do |entry|
              next unless key = entry.output_file_key
              File.expand_path(File.join(output_dir, key), output_cwd)
            end.to_set
            occupied.concat(owned_output_paths(output_dir))
            occupied.concat(bundle_asset_outputs(output_dir))
            occupied.concat(planned_raw_output_paths(output_dir))
            probe_dir = Dir.exists?(output_dir) ? output_dir : output_cwd
            fold_case = Utils::PathUtils.case_folding_fs?(probe_dir)
            occupied.concat(planned_auxiliary_outputs(config, output_dir, plan_assets: true) do |relative|
              key = fold_case ? Utils::PathUtils.output_fold_key(relative) : relative
              key.split('/').includes?(Content::ReadingView::FILENAME)
            end)
            each_reading_view(site, output_dir, occupied) do |section, _|
              planned << PlannedUrl.new(Content::ReadingView.url(section), "reading", File.join("content", section.path))
            end
          end

          # A later writer replaces an earlier one's file (a taxonomy page
          # over the content page at its URL): one row per URL, the last
          # writer's.
          by_url = {} of String => PlannedUrl
          planned.each do |entry|
            by_url.delete(entry.url)
            by_url[entry.url] = entry
          end
          by_url.values
        end

        # Files a redirect can target, including the later generators
        # whose files can replace a planned redirect at the same path.
        def redirect_file_targets(output_dir : String) : NamedTuple(destinations: Set(String), replacements: Set(String))
          config = @config || raise "Config not initialized"
          later = planned_auxiliary_outputs(config, output_dir, plan_assets: false) { true }
          later.concat(Content::Seo::Pwa.published_outputs(config, output_dir))
          if config.search.enabled && config.search.sharded?
            later << Content::Search.manifest_path(output_dir)
          end
          later << File.join(output_dir, "404.html") if @context.try(&.templates.has_key?("404"))

          paths = owned_output_paths(output_dir)
          paths.concat(bundle_asset_outputs(output_dir))
          paths.concat(planned_raw_output_paths(output_dir))
          paths.concat(sass_entry_outputs(output_dir))
          if Dir.exists?("static")
            collect_static_files("static", output_dir, config.static, incremental: false, claim_outputs: false).each do |_, destination, _|
              paths << destination
            end
          end
          root = File.expand_path(output_dir, output_cwd)
          relative = ->(path : String) { Utils::PathUtils.relative_path(File.expand_path(path, output_cwd), root) }
          replacements = later.compact_map(&relative).to_set
          {destinations: paths.compact_map(&relative).to_set | replacements, replacements: replacements}
        end

        # `page`'s own URL and, for a paginated section, its pager pages —
        # the gates of `write_output` and `write_paginated_output`.
        private def plan_page(page : Models::Page, site : Models::Site, templates : Hash(String, String), output_dir : String, source : String?, planned : Array(PlannedUrl), resolve_redirects : Bool) : Nil
          return if collision_suppressed?(page, page.url)
          unless get_output_path(page, output_dir)
            warn_unpublishable(page)
            return
          end
          url = page.url.starts_with?('/') ? page.url : "/#{page.url}"
          redirect_target = if resolve_redirects && (target = page.redirect_to)
                              site.config.with_base_path(resolve_redirect_target(page, site, target, warn: false))
                            end
          planned << PlannedUrl.new(url, page.is_a?(Models::Section) ? "section" : "page", source, redirect_target)
          source_plan = markdown_source_for(page, output_dir, plan_only: true)
          planned << PlannedUrl.new(source_plan[:url], "source", source) if source_plan[:dest]

          return unless page.is_a?(Models::Section) && paginated_section?(page, determine_template(page, templates, site))
          section_pagination(page, site).paginated_pages.each do |paginated|
            number = paginated.page_number
            next if number == 1 || paginated_output_path(page, number, output_dir, page.paginate_path).nil?
            planned << PlannedUrl.new("#{url.rstrip('/')}/#{page.paginate_url_path}/#{number}/", "pagination", source)
          end
        end

        # The redirect stubs of the term `_index.md` files whose term page is
        # written (`Taxonomies.render_taxonomy_term` → `write_term_aliases`).
        private def plan_term_aliases(site : Models::Site, taxonomy : Array(Content::Taxonomies::PlannedUrl), output_dir : String, planned : Array(PlannedUrl)) : Nil
          term_meta = site.sections.select(&.term_metadata).index_by(&.url)
          return if term_meta.empty?
          term_urls = taxonomy.select { |entry| entry.kind == "term" }.map(&.url).to_set
          taxonomy_urls = taxonomy.select(&.kind.in?("taxonomy", "term")).map(&.url).to_set
          term_meta.each do |url, meta|
            next unless term_urls.includes?(url)
            each_alias_output(meta, output_dir, term_alias_refusals(meta, taxonomy_urls)) do |alias_url, dest|
              planned << PlannedUrl.new(alias_stub_url(alias_url, dest, output_dir), "alias", File.join("content", meta.path), meta.url)
            end
          end
        end

        # The URL a redirect stub answers at. `url` (`normalize_alias_url`)
        # is the alias as a collision key, which spells `/x/index.htm` and
        # `/o.html/` as directories; the stubs written for them are the files
        # `x/index.htm` and `o.html`, and a host serves those names.
        private def alias_stub_url(url : String, dest : String, output_dir : String) : String
          return url unless url.ends_with?('/') && (file = Utils::PathUtils.relative_path(dest, output_dir))
          natural = Utils::PathUtils.output_file_key(url).try { |dir| Path.posix(dir, "index.html").to_s }
          file == natural ? url : output_file_url(file)
        end

        # The URL that serves an output file given relative to the output
        # directory: `posts/a/index.html` is `/posts/a/`, `old.html` and
        # `rss.xml` are themselves. The characters of a file name that a URL
        # cannot hold raw are escaped as `Page#url=` escapes them.
        private def output_file_url(file : String) : String
          url = "/#{Models::Page.escape_url_chars(file.gsub('\\', '/').gsub('%', "%25"))}"
          url.ends_with?("/index.html") ? url.rchop("index.html") : url
        end
      end
    end
  end
end
