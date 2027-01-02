# Builder — serve-mode output sync (static/content-file copies, Sass recompiles, orphaned output cleanup).
#
# Reopens `Core::Build::Builder`; builder.cr keeps the require order, the
# phase includes, every ivar and the cold-build `run`. Parts only reopen the
# class: no requires, no load-time statements
# (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Core
    module Build
      class Builder
        # Copy only the specified static files to the output directory.
        # Used by serve mode when only static files have changed.
        #
        # Returns true when a source is no longer publishable and its old
        # output needs pruning, or when a copy would land on a file a page owns
        # (`static/about/index.html` beside a page whose url is `/about/`) or
        # a generator writes (`static/robots.txt`, `static/404.html`, a
        # taxonomy page, an alias stub — see `generated_output_paths`). The
        # static-only rebuild strategy re-renders nothing, so the static
        # bytes would sit on that URL for the rest of the session; the caller
        # escalates to a full rebuild, where the render and the generators
        # run after the copy and win — exactly the cold-build outcome. Such a
        # file is not copied here; the full rebuild's static copy publishes it.
        def copy_changed_static(changed_files : Array(String), output_dir : String, verbose : Bool = false) : Bool
          static_config = static_publish_config
          config = @config
          sass_on = config.try(&.sass.enabled) || false
          copied = 0
          cwd = Dir.current
          build_outputs = owned_output_paths(output_dir).map { |path| File.expand_path(path, cwd) }.to_set
          generated_output_paths(output_dir).each { |path| build_outputs << File.expand_path(path, cwd) }
          needs_rebuild = false
          changed_files.each do |src_path|
            # Same eligibility rule as the full build's collect_static_files
            # (phases/initialize.cr): a symlinked file whose target escapes
            # the project must not be published into the output during
            # serve either, and an unresolvable link must be a skip rather
            # than a raise — raising here escaped into the watcher loop,
            # which then failed every single iteration and could never
            # rebuild again.
            unless publishable_static_info(src_path)
              # The source can still exist at the same path but stop
              # publishing, for example after a symlink is retargeted.
              # Reuse the output claims so a full build can prune its old
              # files, including the compiled CSS of an SCSS source.
              candidates = stale_outputs_for_removed([src_path], output_dir)
              # A generator owns a collision with a regular static copy.
              # Compiled Sass can itself be the generated output to prune.
              unless config.try(&.sass_source?(src_path))
                candidates.reject! { |path| build_outputs.includes?(File.expand_path(path, cwd)) }
              end
              needs_rebuild ||= @generated_claims_mutex.synchronize do
                candidates.any? { |path| @generated_output_claims.includes?(path) }
              end
              next
            end

            relative = path_relative_to(src_path, "static")
            next if static_config.excluded?(relative)
            next if config.try(&.sass_source?(relative))
            # When Sass is on, a hand-written sibling of an SCSS entry must not
            # overwrite the compiled CSS during serve (full build ends with
            # SCSS winning). Skip the copy and leave the compiled output.
            if sass_on && Assets::SassCompiler.shadows_static_css?(relative, static_config, cwd)
              scss_sibling = relative.chomp(".css") + ".scss"
              Logger.warn "  Sass: skipping static copy of #{relative} — sibling #{scss_sibling} compiles to the same path."
              next
            end
            dest_path = File.join(output_dir, relative)
            # Parity with copy_changed_content_files: a watcher path outside
            # static/ yields a `../`-relative destination that must never be
            # written outside the output directory.
            unless Utils::OutputGuard.within_output_dir?(dest_path, output_dir)
              Logger.warn "Skipping static file outside output directory: #{relative}"
              next
            end

            canonical_dest = File.expand_path(dest_path, cwd)
            # Left to the full rebuild the caller escalates to: copying here
            # made that build's own static copy see an up-to-date destination
            # and skip it, so it never recorded the copy (note_static_copy is
            # reset per build) and a generator with its own cache — the auto
            # OG images' manifest — kept the static bytes as a cache hit.
            if build_outputs.includes?(canonical_dest)
              needs_rebuild = true
              next
            end

            warn_credential_files([src_path])
            Hwaro::Utils::FileSafe.mkdir_p(File.dirname(dest_path))
            Hwaro::Utils::FileSafe.atomic_copy(src_path, dest_path)
            # Recorded for the same reason the full build records its copies
            # (see Builder#note_static_copy): a later `--cache`-filtered
            # render must not skip the page whose output this just replaced.
            note_static_copy(canonical_dest)
            claim_generated_output(dest_path, static_copy: true)
            copied += 1
          end
          Logger.outcome("copied", "#{copied} static #{copied == 1 ? "file" : "files"}") if copied > 0
          needs_rebuild
        end

        # Every output file something other than a page's own render or the
        # static copy writes: the generators' claims (404.html, feeds,
        # sitemap, robots, llms, the search index, taxonomy pages, raw content
        # files, bundles), the current feed, taxonomy, sitemap and search
        # files, the PWA files, and the alias stubs / `/page/N/` pages page
        # renders derived. A cold build writes all of them after copying
        # `static/`, so a static file at one of these paths never wins there.
        private def generated_output_paths(output_dir : String, *, include_sass : Bool = true, include_recorded_outputs : Bool = true,
                                           current_derived_only : Bool = false) : Array(String)
          paths = [] of String
          @generated_claims_mutex.synchronize do
            paths.concat(@generator_output_claims)
            paths.concat(@sass_output_claims) if include_sass
            if include_recorded_outputs
              @last_feed_outputs.try { |feeds| paths.concat(feeds) }
              @last_taxonomy_outputs.try(&.each { |relative| paths << File.join(output_dir, relative) })
            end
          end
          if include_recorded_outputs
            live_pages = if current_derived_only && (site = @site)
                           (site.pages + site.sections).select { |page| page.render && !page.output_suppressed }.map(&.path).to_set
                         end
            @page_derived_mutex.synchronize do
              # After Render, a page's new record takes precedence, even
              # when it is empty. Only untouched live pages still use the
              # last pass's derived files.
              @rendered_derived_outputs.each do |page_path, derived|
                next if live_pages && (!live_pages.includes?(page_path) || @derived_outputs_this_pass.has_key?(page_path))
                paths.concat(derived)
              end
              {@derived_outputs_this_pass, @page_derived_outputs}.each do |recorded|
                recorded.each_value { |derived| paths.concat(derived) }
              end
            end
          end
          if config = @config
            paths.concat(Content::Seo::Pwa.published_outputs(config, output_dir))
            # An incremental content edit can create a search index, a shard
            # or a sitemap part that the last full build did not claim. In a
            # full build, only an emitted classic index can shadow a raw copy.
            paths.concat(Content::Search.published_outputs(config, output_dir, include_classic: !@generated_claims_current))
            paths.concat(Content::Seo::Sitemap.published_outputs(config, output_dir))
          end
          paths
        end

        # The static-only Sass pass does not run all the generators that
        # normally write after Sass, so escalate when one owns the same path.
        def sass_overlaps_generated_output?(output_dir : String) : Bool
          cwd = Dir.current
          generated_css = generated_output_paths(output_dir, include_sass: false).compact_map do |path|
            File.expand_path(path, cwd) if path.ends_with?(".css")
          end.to_set
          !generated_css.empty? && sass_entry_outputs(output_dir).any?(&.in?(generated_css))
        end

        # Recompile all SCSS entries into the output directory. Used by
        # serve mode when a `.scss` source changes — such files publish as
        # compiled `.css`, never verbatim. No-ops unless [sass] is enabled.
        #
        # Returns true when reprocessing the asset bundles changed the
        # manifest (a fingerprinted filename moved) — see
        # reprocess_asset_bundles for what callers must do then.
        def recompile_sass(output_dir : String) : Bool
          config = @config
          return false unless config && config.sass.enabled

          compiler = Assets::SassCompiler.new(config.sass, config.static)
          count = compiler.compile_all(output_dir, sass_import_observer)
          compiler.written_paths.each { |path| claim_sass_output(path) }
          Logger.outcome("compiled", "#{count} sass #{count == 1 ? "file" : "files"}") if count > 0

          # Bundle entries with `.scss` sources only recompile inside the asset
          # pipeline (AfterInitialize on a full build). Static-only serve
          # reloads would otherwise leave fingerprinted bundles stale.
          config.assets.enabled ? reprocess_asset_bundles(output_dir) : false
        end

        # True when a watcher-relative path (e.g. "static/js/app.js") is a
        # source file of a configured [assets] bundle. The serve watcher uses
        # this to know a plain (non-Sass) static save must re-run the bundle
        # pipeline — bundle inputs are `source_dir`-joined `bundle.files`,
        # exactly how Assets::Pipeline reads them.
        def asset_bundle_source?(path : String, *, output_component : String? = nil) : Bool
          config = @config
          return false unless config && config.assets.enabled

          source_dir = Path[config.assets.source_dir]
          source = Path[path]
          # An absolute source dir can still sit under a watched root.
          normalized = source_dir.absolute? ? source.expand : source.normalize
          config.assets.bundles.any? do |bundle|
            if output_component
              output = Path.posix(config.assets.output_dir, bundle.name).normalize
              next false unless output.parts.any? { |part| part.compare(output_component, case_insensitive: true) == 0 }
            end
            bundle.files.any? do |file|
              source_dir.join(file).normalize == normalized
            end
          end
        end

        # Re-run the asset pipeline so SCSS (or plain CSS/JS) bundle sources
        # refresh under serve. Updates the AssetHooks class-level manifest so
        # subsequent renders see new fingerprint paths.
        #
        # Returns true when the manifest changed — with fingerprinting on,
        # every already-rendered page still references the OLD hashed
        # filename, so callers must follow up with a page re-render.
        def reprocess_asset_bundles(output_dir : String) : Bool
          config = @config
          return false unless config && config.assets.enabled

          old_manifest = Content::Hooks::AssetHooks.manifest
          pipeline = Assets::Pipeline.new(config.assets, config.sass.enabled, sass_import_observer)
          pipeline.process(output_dir)
          Content::Hooks::AssetHooks.replace_manifest(pipeline.manifest)
          if pipeline.manifest.size > 0
            Logger.outcome("bundled", "#{pipeline.manifest.size} asset #{pipeline.manifest.size == 1 ? "bundle" : "bundles"}")
          end
          pipeline.manifest != old_manifest
        end

        # Republish non-Markdown content assets (images, etc.) the way the full
        # build's Write phase does, but only the files the watcher flagged:
        #
        #   * `[content.files]` copies go to their path relative to `content/`
        #     (minified like `process_raw_files` when `minify`), skipping
        #     extensions the config doesn't permit so the watcher can't
        #     smuggle a `.md` or a disallowed type into output;
        #   * page-bundle assets go to the owning page's URL, whether or not
        #     `[content.files]` is on and wherever a slug / path / permalink
        #     moved the page (`process_assets`).
        #
        # `@config` is nil only before the initial build, which
        # `Server#run_with_options` already performs before spawning the
        # watcher, so the watcher always sees a loaded config.
        def copy_changed_content_files(changed_files : Array(String), output_dir : String, verbose : Bool = false, minify : Bool = false)
          return unless config = @config

          copied = Set(String).new
          written = Set(String).new
          withheld = withheld_bundle_dirs
          sources = changed_files.select { |src_path| File.exists?(src_path) && !File.directory?(src_path) }
          # Once per batch, not per file: these plans walk the site's pages.
          shadowed : Set(String)? = nil
          bundle_dirs : {Set(String), Bool}? = nil
          sources.each do |src_path|
            relative = path_relative_to(src_path, "content")

            next unless publishes_content_file?(config, relative)
            # Same rule as the full build's raw lane: an edited asset of a
            # draft / future / expired bundle stays unpublished.
            next if withheld_content_file?(relative, withheld)

            shadowed ||= content_copy_shadowed_outputs(output_dir)
            bundle_dirs ||= bundle_output_directories(output_dir)
            next unless dest_path = publish_raw_file(src_path, relative, output_dir, minify, shadowed, bundle_dirs: bundle_dirs)
            written << File.expand_path(dest_path)
            Logger.action :copy, dest_path, Logger::Role::Dim if verbose
            copied << src_path
          end

          # Page-bundle assets. A withheld bundle's page is not in the site, so
          # it has no owner here. `written` keeps process_assets from copying
          # raw bytes over a file the raw lane just minified.
          if site = @site
            changed = sources.map { |src_path| path_relative_to(src_path, "content") }.to_set
            owners = (site.pages + site.sections).select { |page| !page.output_suppressed && page.assets.any? { |asset| changed.includes?(asset) } }
            unless owners.empty?
              process_assets(owners, output_dir, verbose, written, shadowed, changed.map { |asset| File.join("content", asset) }.to_set)
              owners.each { |page| page.assets.each { |asset| copied << File.join("content", asset) if changed.includes?(asset) } }
            end
          end
          Logger.outcome("copied", "#{copied.size} content #{copied.size == 1 ? "file" : "files"}") unless copied.empty?
        end

        # `content/` source paths minus the files of withheld (draft / future /
        # expired) bundles — see Phases::Write#withheld_content_file?.
        def reject_withheld_content_sources(paths : Array(String)) : Array(String)
          withheld = withheld_bundle_dirs
          return paths if withheld.empty?
          paths.reject { |path| withheld_content_file?(path_relative_to(path, "content"), withheld) }
        end

        # `load_data(path="static/prices.json")` / `load_data("…")` with a
        # literal path — detectable before the template is rendered.
        LOAD_DATA_LITERAL_RE = /\bload_data\s*\(\s*(?:path\s*=\s*)?(?:"([^"]+)"|'([^']+)')/

        # True when a template reads one of `paths` (watcher paths such as
        # `static/prices.json`) through `load_data()`.
        def load_data_source_changed?(paths : Array(String)) : Bool
          return false if paths.empty?
          sources = load_data_sources
          paths.any? { |path| sources.includes?(Path[path].normalize.to_s) }
        end

        # Paths seen by load_data(), including runtime expressions. Cached
        # pages may not render at startup, so recover their data paths from
        # the cache's file dependencies. Literal paths cover deferred pages.
        def load_data_sources : Set(String)
          engine = Content::Processors::TemplateEngine
          sources = engine.load_data_sources
          @cache.try &.render_input_keys.each do |key|
            if (path = key.lchop?(Content::Processors::TemplateEngine::FILE_READ_PREFIX)) && engine.data_format(path)
              sources << path
            end
          end
          @templates.try &.each_value do |source|
            next unless source.includes?("load_data")
            source.scan(LOAD_DATA_LITERAL_RE) do |match|
              literal = match[1]? || match[2]? || ""
              sources << Path[literal].normalize.to_s unless literal.empty?
            end
          end
          sources
        end

        def sass_import_observer : Assets::Sass::Importer::Observer?
          return unless @context.try(&.options.serve_mode)
          ->(path : String, digest : String?) do
            @sass_imports[path] = digest
            nil
          end
        end

        def sass_import_sources : Array(String)
          @sass_imports.keys
        end

        def sass_import_stale?(path : String, digest : String?) : Bool
          @sass_imports.has_key?(path) && @sass_imports[path] != digest
        end

        # Project-relative paths every include call and transclusion has read
        # since the last full build (see Builder@include_sources).
        def include_sources : Array(String)
          @include_sources_mutex.synchronize { @include_sources.keys }
        end

        # True when the include source `path` no longer holds the bytes the
        # last build read (`digest` is the watcher's MD5, nil when missing).
        def include_source_stale?(path : String, digest : String?) : Bool
          @include_sources_mutex.synchronize { @include_sources.has_key?(path) && @include_sources[path] != digest }
        end

        # True when one of `paths` (watcher paths) was read by an include call
        # or a transclusion: the pages that include it must re-render.
        def include_source_changed?(paths : Array(String)) : Bool
          return false if paths.empty?
          @include_sources_mutex.synchronize do
            paths.any? { |path| @include_sources.has_key?(Path[path].normalize.to_posix.to_s) }
          end
        end

        # Map source paths that were removed from disk to the output files
        # they produced in the last build. A rebuild rewrites surviving pages
        # but never deletes what's gone, so the serve watcher captures this
        # BEFORE rebuilding (while @site still knows the page's URL/slug) and
        # removes the orphans after — otherwise a deleted page keeps serving
        # 200 and ships with the next deploy of `public/`.
        def stale_outputs_for_removed(removed_paths : Array(String), output_dir : String) : Array(String)
          outputs = [] of String
          site = @site
          config = site.try(&.config) || @config
          removed_paths.each do |path|
            if path.starts_with?("static/")
              relative = path.lchop("static/")
              # SCSS sources publish as compiled `.css`, never verbatim — the
              # stale artifact of a removed entry is the compiled sibling.
              if config.try(&.sass_source?(relative))
                relative = relative.sub(/\.scss\z/, ".css")
              end
              dest = File.join(output_dir, relative)
              outputs << dest if Utils::OutputGuard.within_output_dir?(dest, output_dir)
            elsif path.starts_with?("content/")
              # Same definition of "page source" the ReadContent phase and the
              # serve watcher's classify_modified use, so the three cannot
              # drift over which extensions are pages.
              if Phases::ReadContent::PAGE_EXTENSIONS.includes?(Path[path].extension.downcase)
                next unless site
                rel = path.lchop("content/")
                # Section _index pages live in site.sections, not site.pages —
                # deleting one used to leave its index.html served forever.
                if page = site.pages.find { |p| p.path == rel } || site.sections.find { |s| s.path == rel }
                  if primary = get_output_path(page, output_dir)
                    outputs << primary
                  end

                  # Sibling output-format files (see `[outputs]`): prefer what
                  # the cache actually recorded for this source (the ground
                  # truth of what was last written); fall back to recomputing
                  # from the page's effective formats when the cache has
                  # nothing (cache disabled, or never built with caching on).
                  cached_fmt_paths = @cache.try(&.output_paths_for(path)) || [] of String
                  if !cached_fmt_paths.empty?
                    outputs.concat(cached_fmt_paths)
                  elsif cfg = config
                    outputs.concat(format_output_paths(page, output_dir, effective_output_formats(page, cfg)))
                  end
                  # Its `[amp]` mirror goes with it.
                  if (cfg = config) && (mirror = Content::Seo::Amp.mirror_output_for(page, cfg, output_dir))
                    outputs << mirror
                  end
                end
              else
                # NFC, as `publish_raw_file` wrote it.
                dest = File.join(output_dir, Utils::PathUtils.nfc(path.lchop("content/")))
                outputs << dest if Utils::OutputGuard.within_output_dir?(dest, output_dir)
              end
            end
          end
          outputs
        end

        # Every output file the CURRENT site claims — primary page outputs
        # plus output-format siblings, computed exactly like
        # collect_page_output_paths so the two can never drift. The serve
        # watcher filters its pre-rebuild stale list through this AFTER the
        # rebuild: a source deleted and re-created under a different path in
        # one changeset (foo.md → foo/index.md) maps to the same output file,
        # which the rebuild just rewrote and must not be deleted.
        def owned_output_paths(output_dir : String) : Set(String)
          return Set(String).new unless site = @site
          owned = Set(String).new(initial_capacity: site.pages.size + site.sections.size)
          {site.pages, site.sections}.each do |group|
            group.each do |page|
              each_page_output_path(page, output_dir, site.config) { |path| owned << path }
            end
          end
          owned
        end

        # Primary output file plus output-format siblings for a page — used
        # to prune the old files when an edit relocates the page's URL or
        # excludes the page from the site.
        private def collect_page_output_paths(page : Models::Page, output_dir : String, config : Models::Config? = @config) : Array(String)
          paths = [] of String
          each_page_output_path(page, output_dir, config) { |path| paths << path }
          paths
        end

        private def each_page_output_path(page : Models::Page, output_dir : String, config : Models::Config? = @config, & : String ->) : Nil
          # A page with rendering disabled must orphan its former output.
          return unless page.render
          get_output_path(page, output_dir).try { |path| yield path }
          if cfg = config
            formats = effective_output_formats(page, cfg)
            unless formats.empty?
              format_output_paths(page, output_dir, formats).each { |path| yield path }
            end
            Content::Seo::Amp.mirror_output_for(page, cfg, output_dir).try { |path| yield path }
          end
        end

        # Delete output files, pruning directories the deletion leaves empty.
        # Guarded so a corrupt path can never delete outside the output
        # directory, including through a symlinked parent. Serve prunes reach
        # this only through `prune_unclaimed_outputs`, which decides WHAT is
        # stale; this only does the deleting.
        private def delete_orphaned_outputs(paths : Array(String), output_dir : String)
          # Page outputs arrive absolute, generated claims relative: print
          # both relative to the working directory.
          cwd = Dir.current
          paths.each do |path|
            next unless Utils::OutputGuard.safe_to_delete_file?(path, output_dir)
            next unless File.exists?(path)
            File.delete(path)
            Logger.info "  Removed stale output: #{Utils::PathUtils.relative_path(path, cwd) || path}"

            dir = File.dirname(path)
            while Utils::OutputGuard.safe_to_delete_directory?(dir, output_dir) && Dir.exists?(dir) && Dir.empty?(dir)
              Dir.delete(dir)
              forget_created_dirs(dir)
              dir = File.dirname(dir)
            end
          rescue ex
            Logger.debug "  Could not remove stale output #{path}: #{ex.message}"
          end
        end

        # Run one taxonomy generation pass, then delete the files the previous
        # pass on this builder wrote and this one did not: a term whose last
        # post was deleted, re-tagged or drafted, with its feed and pagination
        # pages, or a whole taxonomy dropped from config.toml.
        #
        # Paths are compared relative to `output_dir`, so a pass into a
        # different output directory matches nothing and deletes nothing. A
        # file the current site renders a page to is never deleted, and
        # neither is anything when the pass raised (the previous set is kept
        # and widened, so the next complete pass still sees it).
        def track_taxonomy_outputs(output_dir : String, & : -> Array(Models::Section)) : Array(Models::Section)
          @generated_claims_mutex.synchronize { @taxonomy_pass_outputs = Set(String).new }
          begin
            sections = yield
          rescue ex
            finish_taxonomy_pass(output_dir, completed: false)
            raise ex
          end
          finish_taxonomy_pass(output_dir, completed: true)
          sections
        end

        private def finish_taxonomy_pass(output_dir : String, completed : Bool) : Nil
          written = @generated_claims_mutex.synchronize do
            current = @taxonomy_pass_outputs || Set(String).new
            @taxonomy_pass_outputs = nil
            current
          end
          relative = written.compact_map { |path| Path[path].relative_to(output_dir).to_s rescue nil }.to_set
          previous = @last_taxonomy_outputs
          unless completed
            @last_taxonomy_outputs = previous ? previous | relative : relative
            return
          end
          @last_taxonomy_outputs = relative
          return unless previous
          prune_stale_taxonomy_outputs(previous - relative, output_dir)
          # A serve pass: put what it wrote on the `--cache` record of
          # generated outputs, so the next start prunes a term the session
          # added and an offline edit removed (Finalize's stale list). The
          # Finalize of the next full build rewrites the record.
          @cache.try do |cache|
            recorded = cache.previous_generated_outputs
            added = relative - recorded.to_set
            cache.record_generated_outputs((recorded + added.to_a).sort!) unless added.empty?
          end
        end

        private def prune_stale_taxonomy_outputs(stale : Set(String), output_dir : String) : Nil
          return if stale.empty?
          prune_unclaimed_outputs(stale.map { |relative| File.join(output_dir, relative) }, output_dir)
        end

        # Delete the alias stubs and `/page/N/` files a page's previous render
        # wrote and its render in the pass that just finished did not, plus
        # every derived file of a page that is no longer in the site
        # (deleted, drafted, `render = false`). Called once a render pass is
        # complete, never per page: a stub one page dropped may be exactly
        # the file another page claims in the same pass, so nothing a live
        # page or any current stub still claims is deleted.
        def sweep_stale_derived_outputs(output_dir : String, *, by_path : Hash(String, Models::Page)? = nil) : Nil
          site = @site
          return unless site
          # Incremental passes have just refreshed the path index. Use it
          # only when it has exactly one key per source. A language alias
          # must not keep a removed source's files alive, and with duplicate
          # paths any renderable owner counts.
          live = by_path
          if !live || site.config.multilingual? || live.size != site.pages.size + site.sections.size
            live = {} of String => Models::Page
            site.pages.each { |page| live[page.path] = page if page.render }
            site.sections.each { |page| live[page.path] = page if page.render }
          end

          stale = [] of String
          @page_derived_mutex.synchronize do
            pass = @derived_outputs_this_pass
            @derived_outputs_this_pass = {} of String => Array(String)
            # On a cold start the finished pass already is the entire
            # index. A warm start may have seeded it with cached aliases.
            if @rendered_derived_outputs.empty?
              @rendered_derived_outputs = pass
            else
              pass.each do |page_path, derived|
                if previous = @rendered_derived_outputs[page_path]?
                  stale.concat(previous - derived)
                end
                @rendered_derived_outputs[page_path] = derived
              end
            end
            @rendered_derived_outputs.reject! do |page_path, derived|
              next false if live[page_path]?.try(&.render)
              stale.concat(derived)
              true
            end
          end
          prune_unclaimed_outputs(stale, output_dir)
        end

        # The one choke point every serve prune deletes through. `candidates`
        # are files an earlier pass wrote that the bookkeeping of THIS pass no
        # longer names; each is deleted only when nothing in the current
        # output still stands on it:
        #
        #   * a page output of the current site (`owned_output_paths`);
        #   * an alias stub / pagination page any page's render recorded;
        #   * a generated-output claim — only while the claim set is this
        #     build's own (`@generated_claims_current`): an incremental pass
        #     re-claims nothing, so there the set still names the very files
        #     being pruned;
        #   * a file this pass wrote (`written_this_build?` — every serve pass
        #     re-stamps the epoch, see `begin_serve_pass`);
        #   * a live `content/` or `static/` file that publishes at that path.
        #     An incremental pass restores the bytes a cold build would
        #     publish, with the content copy taking precedence over static.
        #
        # Paths are compared through `kept_output?`, which also treats a spelling
        # that differs only by case as kept when it is the same file on disk
        # (a case-folding filesystem: APFS, NTFS).
        def prune_unclaimed_outputs(candidates : Enumerable(String), output_dir : String) : Nil
          return if candidates.empty?
          cwd = Dir.current
          exact = Set(String).new
          folded = {} of String => Array(String)
          kept = owned_output_paths(output_dir).to_a
          kept.concat(bundle_asset_outputs(output_dir))
          @page_derived_mutex.synchronize do
            {@rendered_derived_outputs, @derived_outputs_this_pass, @page_derived_outputs}.each do |recorded|
              recorded.each_value { |paths| kept.concat(paths) }
            end
          end
          kept.concat(generated_output_claims.to_a) if @generated_claims_current
          # `[privacy]` files a taxonomy or 404 page alone may use: an
          # incremental pass re-claims nothing, so ask the localizer.
          @privacy.try { |privacy| kept.concat(privacy.published_files) }
          kept.each { |path| keep_output(path, cwd, exact, folded) }

          stale = [] of String
          respell = Set(String).new
          # Full builds publish raw files in Write and record their claims.
          # Serve's incremental passes use the last full build's discovery
          # snapshot to find the original source, including Unicode names.
          raw_context = @context unless @generated_claims_current
          raw_sources = nil.as(Hash(String, Lifecycle::RawFile)?)
          withheld = nil.as(Set(String)?)
          bundle_dirs = nil.as({Set(String), Bool}?)
          candidates.to_a.uniq.each do |path|
            next if kept_output?(path, cwd, exact, folded, respell) || written_this_build?(path)
            relative = output_relative(path, output_dir, cwd)
            if relative && (ctx = raw_context) && !ctx.raw_files.empty?
              raw_sources ||= ctx.raw_files.to_h { |raw| {Utils::PathUtils.nfc(raw.relative_path), raw} }
              withheld ||= withheld_bundle_dirs
              if (raw = raw_sources[relative]?) && File.file?(raw.source_path) &&
                 !withheld_content_file?(raw.relative_path, withheld)
                bundle_dirs ||= bundle_output_directories(output_dir)
                # Use the live output set above. The general raw-copy plan
                # also knows last build's generators, including the one
                # whose output is being retired here.
                if restored = publish_raw_file(raw.source_path, raw.relative_path, output_dir, ctx.options.minify, exact, bundle_dirs: bundle_dirs)
                  claim_generated_output(restored, content_copy: true)
                  next
                end
              end
            end
            if relative && (source = static_source_for(relative))
              # The stale file was sitting on top of a static copy — a cold
              # build publishes the static bytes there, so put them back.
              Hwaro::Utils::FileSafe.mkdir_p(File.dirname(path))
              Hwaro::Utils::FileSafe.atomic_copy(source, path)
            else
              stale << path
            end
          end
          delete_orphaned_outputs(stale, output_dir) unless stale.empty?
          # A kept file still spelled the old way (`posts/Foo/` for a page now
          # at `/posts/foo/`) sits in a directory the write landed in: rename
          # it to the URL's case, as a cold build would spell it. The dev
          # server 404s case-mismatched paths, so the new URL answered 404.
          respell_folded_output_dirs(output_dir, leaves: true) { respell } unless respell.empty?
        end

        # Add `path` to the keep-set of `prune_unclaimed_outputs`: exact
        # expanded paths, plus an index by case-folded key.
        private def keep_output(path : String, cwd : String, exact : Set(String), folded : Hash(String, Array(String))) : Nil
          expanded = expand_output_path(path, cwd)
          return unless exact.add?(expanded)
          (folded[expanded.downcase] ||= [] of String) << expanded
        end

        # A candidate is kept when it names a kept path exactly, or — the
        # filesystem may fold case (APFS, NTFS) — when it differs only by case
        # AND is the very same file on disk. The second test keeps both
        # filesystem kinds right: on a folding one `posts/Foo/` and
        # `posts/foo/` are one file, so deleting the old spelling would remove
        # the new page; on a case-sensitive one they are two files, and the
        # old spelling is stale. A case-folded keep adds the kept spelling to
        # `respell`.
        private def kept_output?(path : String, cwd : String, exact : Set(String), folded : Hash(String, Array(String)), respell : Set(String)) : Bool
          expanded = expand_output_path(path, cwd)
          return true if exact.includes?(expanded)
          return false unless kept = folded[expanded.downcase]?
          same = kept.find do |other|
            File.same?(expanded, other)
          rescue File::Error
            false
          end
          respell << same if same
          !same.nil?
        end

        private def expand_output_path(path : String, cwd : String) : String
          File.expand_path(path, cwd)
        rescue ArgumentError
          path
        end

        # Where the current site publishes its page-bundle assets — the same
        # destination `process_assets` computes. A bundle page that moved or
        # was drafted leaves its assets at the old URL; only these are live.
        private def bundle_asset_outputs(output_dir : String) : Array(String)
          outputs = [] of String
          site = @site
          return outputs unless site
          # A collision loser's files are not published (`process_assets`).
          {site.pages, site.sections}.each do |pages|
            pages.each do |page|
              next if page.output_suppressed || page.assets.empty?
              outputs.concat(page_asset_outputs(page, output_dir))
            end
          end
          outputs
        end

        # The raw-lane copies (`[content.files]`, JSON/XML) the last full
        # build published from bundles the build now withholds — a drafted
        # page, a collision loser. They sit at their source path, not under
        # the page URL, so pruning the page's own outputs misses them.
        private def withheld_raw_outputs(output_dir : String) : Array(String)
          return [] of String unless ctx = @context
          withheld = withheld_bundle_dirs
          return [] of String if withheld.empty?
          ctx.raw_files.compact_map { |raw| File.join(output_dir, Utils::PathUtils.nfc(raw.relative_path)) if withheld_content_file?(raw.relative_path, withheld) }
        end

        # One page's share of `bundle_asset_outputs`. Not gated on `render`:
        # `process_assets` publishes a headless bundle's files too.
        private def page_asset_outputs(page : Models::Page, output_dir : String) : Array(String)
          return [] of String if page.assets.empty?
          return [] of String unless url_path = url_output_path(page.url.lchop("/"))
          bundle_dir = File.dirname(page.path)
          dest_dir = File.join(output_dir, url_path)
          page.assets.map { |asset| File.join(dest_dir, Utils::PathUtils.nfc(Utils::PathUtils.relative_file_path(asset, bundle_dir))) }
        end

        # Start an incremental serve pass: stamp the epoch `written_this_build?`
        # reads, mark the claim set as a previous build's, and drop the mkdir
        # memo (see `forget_created_dirs`).
        private def begin_serve_pass : Nil
          # A source can keep its path while its URL or aliases move.
          @page_template_hash_mutex.synchronize do
            @get_page_index = nil
            @link_routes = nil
          end
          # A serve pass is a new build for `asset_integrity()` and the SRI
          # tags: re-hash, and re-map the copied sources.
          Utils::SriCache.clear
          # ...and for the date filter's unknown-locale warning, which a
          # still-wrong `locale=` must repeat on every rebuild.
          Content::Processors::Filters::DateFilters.clear_locale_warnings
          # ...and for `resize_image(op=…)` variants (see forget_op_variants).
          Content::Hooks::ImageHooks.forget_op_variants
          @context.try { |ctx| publish_asset_sources(ctx) }
          forget_created_dirs
          # The tree now holds the previous build's files, served live — and
          # a leftover of the other kind where this pass writes (see
          # `mkdir_output`), even when the session's first build was cold.
          @output_tree_fresh = false
          @context.try { |ctx| @kept_output_dir = ctx.options.output_dir }
          @output_cwd = Dir.current
          mark_build_output_epoch
          @generated_claims_current = false
        end

        # `path` relative to the output directory, or nil when it is outside.
        private def output_relative(path : String, output_dir : String, cwd : String) : String?
          relative = Path[File.expand_path(path, cwd)].relative_to(File.expand_path(output_dir, cwd)).to_s
          return if Utils::PathUtils.escapes_parent?(relative) || relative == "."
          relative
        rescue ArgumentError
          nil
        end

        # The live `static/` file that publishes verbatim at `relative`, if
        # any — same eligibility as the static copy (not excluded, not a Sass
        # source). Checked on disk, so the filesystem's own case rule applies.
        private def static_source_for(relative : String) : String?
          source = File.join("static", relative)
          return unless File.file?(source) && publishable_static_info(source)
          return if static_publish_config.excluded?(relative)
          return if @config.try(&.sass_source?(relative))
          source
        end

        # Rewrite the `[amp]` mirrors of pages an incremental strategy just
        # re-rendered. The mirror is converted from the canonical HTML, and
        # the conversion also injects `<link rel="amphtml">` into that HTML —
        # only the full build's AfterRender hook ran it, so every incremental
        # re-render dropped the link from the canonical page and left the
        # mirror serving the pre-edit content.
        private def regenerate_amp_mirrors(pages : Enumerable(Models::Page), site : Models::Site, output_dir : String, verbose : Bool) : Nil
          return unless site.config.amp.enabled
          Content::Seo::Amp.generate(pages.to_a, site.config, output_dir, verbose, builder: self)
        end

        # Resolve `path` relative to `root`, falling back to a plain prefix
        # strip when it can't be made relative (e.g. an absolute path).
        private def path_relative_to(path : String, root : String) : String
          Path[path].relative_to(root).to_s
        rescue ArgumentError
          path.lchop("#{root}/")
        end
      end
    end
  end
end
