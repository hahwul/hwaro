require "uri"
require "../../../utils/dev_marker"
require "../../../utils/hwaro_dir"
require "../../../utils/output_ownership"
require "../../../utils/source_root"

# Phase: Initialize — output dir setup, cache init, config loading, template loading
#
# Handles the first phase of the build lifecycle:
# - Cache initialization
# - Output directory setup and static file copying
# - Config and site model creation
# - i18n translation loading
# - Template loading and Crinja environment setup

module Hwaro::Core::Build::Phases::Initialize
  private def execute_initialize_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    profiler.start_phase("Initialize")
    result = @lifecycle.run_phase(Lifecycle::Phase::Initialize, ctx) do
      # After the pre hooks, which may create a link, and before the output
      # directory is cleared.
      Utils::SourceRoot.guard_project!
      output_dir = ctx.options.output_dir
      verbose = ctx.options.verbose
      cache_enabled = ctx.options.cache

      build_cache = Cache.new(enabled: cache_enabled, cache_path: Cache.path_for(ctx.options.serve_mode), explain: ctx.options.explain_cache)
      if ctx.options.preserve_output && (previous_cache = @cache)
        build_cache.inherit_copy_checks(previous_cache)
      end
      @cache = build_cache
      # Before `--full` clears the metadata it reads.
      cache_tracks_output = build_cache.tracks_output_dir?(output_dir)
      # Source-less generated outputs are re-claimed from scratch every build;
      # the Finalize phase diffs this build's claims against the last one's.
      reset_generated_output_claims
      @verify_legacy_static_copies = false
      if cache_tracks_output
        if overlaps = build_cache.static_content_overlaps
          overlaps.each { |path| @previous_static_content_overlaps << File.join(output_dir, path) }
        else
          @verify_legacy_static_copies = true
        end
      end
      reset_static_copied_outputs
      # Before ANY write into the output directory (the static copy below is
      # the first), so the Finalize prune can tell what this build produced.
      mark_build_output_epoch

      # A cache can account for obsolete files only in the tree it describes.
      # Serve also preserves its output across rebuilds.
      keep_output = (cache_enabled && cache_tracks_output) || ctx.options.preserve_output
      cwd = Dir.current
      @output_cwd = cwd
      @output_resolver = {output_dir, cwd, Utils::OutputGuard.page_resolver(output_dir, cwd)}
      if cache_enabled && keep_output && !ctx.options.serve_mode && Dir.exists?(output_dir)
        guard_output_dir!(output_dir)
        files_to_copy = static_files_to_copy(output_dir, incremental: true)
        # Report static path conflicts before withdrawing the cache. A
        # retry should still recognize the previous build and keep its tree.
        prepare_static_replacements(files_to_copy, output_dir)
        validate_sass_output_paths(output_dir)
        validate_asset_bundle_output_paths(output_dir)
      end

      if cache_enabled
        if ctx.options.full
          build_cache.clear
          Logger.info "  Cache: full rebuild requested — cleared all entries."
        elsif !Logger.quiet? && Logger.level <= Logger::Level::Info
          # Counting valid entries probes every source on disk.
          stats = build_cache.stats
          Logger.info "  Cache enabled (#{stats[:valid]} valid entries)"
        end
      elsif ctx.options.full
        # `--full` only means anything to the cache, and without `--cache`
        # there is none to force past — a plain build already rebuilds
        # everything. Silently accepting it let people believe they had
        # cleared a `.hwaro_cache.json` that a later `--cache` build still
        # reads.
        Logger.warn "--full has no effect without --cache (a plain build already rebuilds everything); pass --cache --full to discard the existing cache."
      end
      # Before the wipe below: this build is about to replace what the cache
      # file describes, and it will not update it.
      Cache.discard_if_tracking(output_dir, Cache.path_for(ctx.options.serve_mode)) unless cache_enabled

      # Read before setup_output_dir — the cold-build wipe would erase the
      # evidence that a serve session (an older hwaro shared the output dir)
      # had written here. `present?` matches the marker's content, so a user's
      # own `static/.hwaro-dev` (published by copy_static_files below like any
      # hidden static file) is not mistaken for one.
      dev_marker_found = !ctx.options.serve_mode && Utils::DevMarker.present?(output_dir)
      fresh = setup_output_dir(output_dir, keep_output, ctx.options.parallel, write_ahead: build_cache)
      # A kept tree survives a killed process (a cold or `--cache` build
      # wipes it, and a killed `--cache` build also drops its cache), so a
      # serve/`--preserve-output` run clears the dead processes' leftovers
      # of its predecessor once, on its first build.
      Utils::FileSafe.sweep_dead_temps(output_dir) if keep_output && @kept_output_dir.nil? && (ctx.options.serve_mode || ctx.options.preserve_output)
      @kept_output_dir = keep_output ? output_dir : nil
      # A symlinked output directory is a publish-through-the-link setup: a
      # web server may be serving the tree behind it while this build runs.
      @output_tree_fresh = fresh && !ctx.options.serve_mode && !File.symlink?(output_dir.rstrip(File::SEPARATOR))
      copy_static_files(output_dir, verbose, keep_output, files_to_copy: files_to_copy)

      if ctx.options.serve_mode
        # Serve output is never deployable (dev base_url baked into every
        # page) — stamp the directory so `hwaro deploy` can refuse it.
        Utils::DevMarker.write(output_dir)
        # And keep the `.hwaro/` workspace holding it out of `git status` —
        # the basename guard makes this a no-op for any other output dir.
        Utils::HwaroDir.ensure_self_ignore(File.dirname(output_dir))
      elsif dev_marker_found
        # A `--cache`/preserved build keeps existing files, so the stale
        # marker must go explicitly; on a cold build the wipe already took
        # it. Warn either way — the user should know dev output sat in the
        # deployable tree until now. `remove` re-checks the content, so a
        # user's `static/.hwaro-dev` just published over the leftover stays.
        Utils::DevMarker.remove(output_dir)
        Logger.warn "  A previous `hwaro serve` session had written dev output into #{output_dir} — this build replaces it with deployable output."
      end

      config = @config || raise "Config not loaded"
      if url = ctx.options.base_url
        override = url.strip
        config.base_url = override unless override.empty?
      end
      site = Models::Site.new(config)
      @site = site
      load_data_files(site, config, ctx.options.serve_mode)
      @privacy = config.privacy.enabled ? Privacy.new(config, output_dir, config.assets.sri ? output_dir : nil) : nil
      collect_git_info(config)

      # Load i18n translations
      i18n_dir = File.join("i18n")
      @i18n_translations = Content::I18n.load_translations(i18n_dir, config)

      @config = config
      ctx.site = @site
      ctx.config = config

      # Before Render: `search_tags` hashes these files under `[assets] sri`.
      Content::SearchUi.write_assets(config, output_dir, verbose).each { |path| claim_generated_output(path) }

      # Propagate the highlighting mode to the markdown renderer once per
      # build — read-only afterwards, including by parallel render fibers.
      Content::Processors::SyntaxHighlighter.server_mode = config.highlight.server?
      Content::Processors::SyntaxHighlighter.default_line_numbers = config.highlight.line_numbers
      Content::Processors::SyntaxHighlighter.default_copy = config.highlight.copy
      # `[highlight] lexers_dir` grammars, registered before anything renders.
      lexers_digest = Content::Processors::CustomLexers.apply(config)
      # Same pattern for the markdown options template filters consult
      # (markdownify honors the site's safe/smart_punctuation settings).
      Processor::Markdown.filter_markdown_config = config.markdown

      ctx.templates = load_templates
      @templates = ctx.templates

      # Per-page template closure hashes replace the invalidate-everything
      # template checksum when dependency tracking is on AND every template
      # reference resolved statically (no variable includes).
      @global_templates_hash = Cache.compute_templates_hash(ctx.templates)
      if (graph = @template_deps) && !graph.snapshot_escaping_refs.empty?
        @global_templates_hash = fold_snapshot_escaping_refs(@global_templates_hash, graph.snapshot_escaping_refs)
      end
      @per_page_template_hash = config.build.template_deps &&
                                (@template_deps.try { |deps| !deps.dynamic? } || false)
      if (deps = @template_deps) && deps.dynamic? && config.build.template_deps
        Logger.debug "Template deps: dynamic include/extends found — falling back to whole-site template invalidation."
      end

      # Compute global checksums for invalidation graph
      if cache_enabled
        # Hash the effective merged config (+ env + base_url override), not the
        # raw config.toml bytes, so env-override files and ${ENV_VAR} changes
        # correctly invalidate the per-page cache.
        #
        # Fold in a digest of the `data/` tree so editing a data file (which
        # feeds `site.data` into any page) invalidates the cache the same way a
        # config edit does. Without this, `build --cache` keeps serving stale
        # `site.data` values and diverges from `--full` (see I-cache-data).
        config_hash = Cache.compute_config_hash(config, ctx.options.env)
        config_hash = "#{config_hash}-#{compute_data_hash}-#{Cache.compute_options_hash(ctx.options)}"
        # A grammar edit re-highlights every page; no grammars, no change.
        config_hash = "#{config_hash}-lexers:#{lexers_digest}" unless lexers_digest.empty?
        # Rebuild once so the recorded render inputs include the taxonomy
        # templates' reads (Builder#record_taxonomy_render_reads) before a
        # warm build may keep the term pages they render.
        config_hash = "#{config_hash}-taxonomy-reads:1"
        # Refresh reference definitions, internal tabs and angle destinations.
        config_hash = "#{config_hash}-markdown:13"
        # Refresh cached glossary heading IDs, popover markup, and calls
        # restored inside author-written HTML attributes.
        config_hash = "#{config_hash}-glossary-render:3"
        # Rebuild sites using schemas once to publish their taxonomy defaults.
        config_hash = "#{config_hash}-schema-taxonomy-defaults:1" unless config.content_schema.empty?
        # Privacy-enabled sites rebuild once so a warm page does not keep a
        # download that embedded an internal address in a transition prefix.
        # Sites with privacy off keep the previous checksum.
        config_hash = "#{config_hash}-privacy-tunnels:1" if config.privacy.enabled
        # Rebuild once when the protected-source policy changes, even when
        # the source and Hwaro::VERSION have not moved.
        config_hash = "#{config_hash}-security-policy:4"
        # Refresh cached feed self links and sitemap indexes when the output
        # filename needs URL encoding. Other sites keep their warm cache.
        filenames = [config.feeds.filename, config.sitemap.filename]
        if filenames.any? { |name| !name.empty? && (basename = File.basename(name)) != URI.encode_path_segment(basename) }
          config_hash = "#{config_hash}-seo-filenames:1"
        end
        build_cache.set_global_checksums(@global_templates_hash, config_hash,
          invalidate_on_template_change: !@per_page_template_hash,
          output_dir: output_dir)
        if deps = @template_deps
          build_cache.record_template_sources(@template_paths) { deps.source_snapshot(@template_paths) }
        end
      end
    end
    profiler.end_phase
    result
  end

  # True when the directory is empty now because this call created or
  # cleared it (never for a kept tree).
  private def setup_output_dir(output_dir : String, incremental : Bool = false, parallel : Bool = true, *, write_ahead : Cache? = nil) : Bool
    # Sanity-check the destination on EVERY path, not just the one that wipes
    # it. `--cache`, `--preserve-output` and `hwaro serve` all take the
    # incremental branch, and `build --cache -o content` used to exit 0 after
    # scattering `index.html` files through the source tree.
    guard_output_dir!(output_dir)
    # Initialize can change the tree before Render (directory cleanup,
    # static copies, search UI assets). Keep the loaded entries in memory
    # for this build, and withdraw the on-disk record before the first write.
    write_ahead.try(&.invalidate_on_disk)
    existed_before = Dir.exists?(output_dir)
    # In incremental mode (--cache), keep existing output to avoid
    # re-generating unchanged pages and re-copying unchanged static files.
    if !incremental && existed_before
      # The guard above only refuses the catastrophic targets. Any OTHER
      # pre-existing directory — `-o ~/Documents/site`, a `dist/` shared
      # with a bundler — was emptied silently, exit 0. Only clear what hwaro
      # can vouch for (see Utils::OutputOwnership); keep the rest and say so.
      resolved = Hwaro::Utils::PathUtils.resolved_real_path(File.expand_path(output_dir))
      project_root = Hwaro::Utils::PathUtils.resolved_real_path(File.expand_path(Dir.current))
      existing = begin
        Dir.children(output_dir)
      rescue File::Error
        [] of String
      end
      if !existing.empty? && !Hwaro::Utils::OutputOwnership.clearable?(output_dir, resolved, project_root)
        Logger.warn "Output directory #{output_dir} already holds #{existing.size} entr#{existing.size == 1 ? "y" : "ies"} hwaro did not write — keeping them. hwaro only clears the conventional public/ directory and directories it created or found empty, so files from an earlier build there may be stale; empty the directory once for a clean build."
        ensure_output_dir(output_dir)
        return false
      end

      # Trailing separators are stripped for the symlink test only: `-o public/`
      # is what shell completion types, and lstat on a path ending in `/`
      # follows the final link, so `public/` would report as a plain directory.
      if File.symlink?(output_dir.rstrip(File::SEPARATOR))
        # A symlinked output directory (`ln -s /var/www/site public`) is a
        # deliberate publish-through-the-link setup, but `rm_rf` deletes the
        # LINK, not the tree behind it: Crystal's `rm_r` only recurses when
        # the path is a directory AND not a symlink, otherwise it unlinks.
        # The cold build therefore replaced `public` with a real directory —
        # silently, exit 0 — and every later build published somewhere nobody
        # deploys. Clear the contents behind the link instead: same clean
        # slate for the build, link (and deploy target) intact.
        entries = begin
          Dir.children(output_dir)
        rescue File::Error
          # Unreadable output directory: nothing we can clear here. The write
          # phase reports the real permission failure with a classified error.
          [] of String
        end
        # Say WHERE, once, before deleting anything. Publishing through a link
        # is the intended setup, but it also means a mis-aimed link makes the
        # cold build delete a tree the previous behavior never touched — and
        # the deletion is otherwise completely silent (build output is
        # identical either way, exit 0). Naming the resolved destination is
        # what lets an author notice the link points somewhere unexpected.
        unless entries.empty?
          Logger.info "Output directory #{output_dir} -> #{Hwaro::Utils::PathUtils.resolved_real_path(output_dir)} (clearing #{entries.size} entries behind the symlink)"
        end
        remove_output_trees(entries.map { |entry| File.join(output_dir, entry) }, parallel)
      else
        remove_output_trees([output_dir], parallel)
      end
    end
    ensure_output_dir(output_dir)
    # Created, found empty, or cleared: from here on the directory is hwaro's
    # to clear on the next cold build. The incremental paths (`--cache`,
    # `serve`) never clear anything and must not hand a PRE-EXISTING
    # directory over — but one that did not exist a moment ago is hwaro's
    # own creation, whatever mode created it. Without that, `build --cache -o
    # dist` on a fresh checkout left `dist/` unrecorded, and every later cold
    # build warned "entries hwaro did not write" about hwaro's own files and
    # kept the stale ones forever. The conventional `public/` needs no record
    # (`clearable?` accepts it by name), so plain builds leave no `.hwaro/`.
    if (!incremental || !existed_before) && !Hwaro::Utils::OutputOwnership.conventional?(output_dir)
      Hwaro::Utils::OutputOwnership.record(
        Hwaro::Utils::PathUtils.resolved_real_path(File.expand_path(output_dir)),
        Hwaro::Utils::PathUtils.resolved_real_path(File.expand_path(Dir.current)),
      )
    end
    # Verified, not assumed: `rm_rf` gives up silently on entries it cannot
    # delete (a read-only tree), and those files are still there.
    (!incremental || !existed_before) && output_dir_empty?(output_dir)
  end

  # Fewer deletable units than this and the serial sweep is already instant.
  OUTPUT_DELETE_FANOUT_MIN = 64
  # Deleting is kernel-bound: measured on APFS, 4 threads take ~45% off the
  # wall time and 8 or 14 take no more, only extra system time spent on the
  # filesystem's own locks.
  OUTPUT_DELETE_WORKERS = 4

  # `FileUtils.rm_rf(paths)`, with the bulk of the unlinking spread over
  # worker threads. Removing the previous build's tree is one unlink or
  # rmdir per entry, serially — on a 5000-page site that was the single
  # slowest step of a rebuild (longer than rendering the pages; APFS takes
  # ~100µs per entry). The tree is cut into units two levels down (the
  # usual shape is a few sections, each holding one directory per page),
  # the units are deleted concurrently, and the serial `rm_rf` that follows
  # removes the now-empty parents and retries anything the workers could
  # not. A symlink is unlinked, never followed, and failures are skipped
  # silently, as before — but per unit: the serial sweep stopped at the
  # first entry of a directory it could not delete and kept that entry's
  # later siblings, while each worker unit is attempted on its own, so a
  # tree holding a read-only directory now loses everything else around it.
  # `setup_output_dir` still sees what is left and reports the tree as not
  # fresh. `--no-parallel` keeps it serial.
  private def remove_output_trees(paths : Array(String), parallel : Bool = true) : Nil
    if parallel && (units = output_delete_units(paths)).size >= OUTPUT_DELETE_FANOUT_MIN
      config = ParallelConfig.new(max_workers: OUTPUT_DELETE_WORKERS, wake_idle: true)
      Parallel(String, Nil).new(config).process(units) { |unit, _| FileUtils.rm_rf(unit) }
    end
    FileUtils.rm_rf(paths)
  end

  # The units `paths` is cut into: every entry two levels down (a leaf
  # stays a unit of its own). Always both levels — many root entries next
  # to one big section would otherwise leave that section a single unit,
  # deleted by one worker as slowly as the serial sweep.
  private def output_delete_units(paths : Array(String)) : Array(String)
    units = paths
    2.times { units = units.flat_map { |path| directory_children(path) || [path] } }
    units
  end

  # The entries of `path` when it is a real directory (a symlink to one is
  # a leaf: `rm_rf` unlinks it), nil for anything else or when unreadable.
  private def directory_children(path : String) : Array(String)?
    return unless File.info?(path, follow_symlinks: false).try(&.directory?)
    Dir.children(path).map { |entry| File.join(path, entry) }
  rescue File::Error
    nil
  end

  private def output_dir_empty?(output_dir : String) : Bool
    Dir.empty?(output_dir)
  rescue File::Error
    false
  end

  private def ensure_output_dir(output_dir : String)
    Hwaro::Utils::FileSafe.mkdir_p(output_dir)
  rescue ex : File::Error
    # `-o` pointing at an existing plain file (or /dev/null), a read-only
    # parent, a name the filesystem rejects: ordinary misconfiguration the
    # user can fix. Unclassified it reached the CLI as HWARO_E_INTERNAL /
    # exit 70 — the code reserved for hwaro bugs — so CI that alerts on
    # internal faults fired on a typo. Name the path and say what to do.
    raise Hwaro::HwaroError.new(
      code: Hwaro::Errors::HWARO_E_IO,
      message: "Cannot create output directory #{output_dir.inspect}: #{ex.message}",
      hint: "Remove or rename whatever occupies that path, or build into a different directory with -o/--output.",
      cause: ex,
    )
  end

  # Directories a build READS. `output_dir` is wiped before a cold build, so
  # aiming it at one of these (`hwaro build -o content`) deleted the site's
  # own sources — silently, and with exit 0. Matching is on the RESOLVED
  # path, so an output directory that merely shares a prefix with one of
  # these names (`-o contents`, `-o static-site`) is unaffected.
  PROTECTED_INPUT_DIRS = %w[content templates static data i18n themes archetypes .git]

  # Reject an output directory that isn't a safe place to publish into. A cold
  # `hwaro build` clears `output_dir` before writing, and EVERY mode writes
  # files into it, so this runs on the incremental path too. A mistyped or
  # hostile value ("", ".", "/", an absolute path, an ancestor of the project,
  # or one of the project's own input directories) would otherwise turn the
  # cold `rm_rf` into a wipe of the filesystem root, the home directory or the
  # project source — and on `--cache`/`serve`, which never delete, still
  # scatter generated files through the source tree.
  private def guard_output_dir!(output_dir : String)
    expanded = File.expand_path(output_dir)
    # expand_path keeps a trailing separator, and `content/` must be
    # recognized as the same directory as `content`.
    expanded = Hwaro::Utils::PathUtils.chomp_separator(expanded)
    # expand_path is also purely LEXICAL — it never follows symlinks — so a
    # single symlinked component hid the real destination from every rule
    # below: `ln -s content pub && hwaro build -o pub/archive` passed the
    # guard and let the cold `rm_rf` delete `content/archive`, and
    # `ln -s templates public && hwaro build --cache` overwrote the site's
    # own templates with rendered HTML. Judge the RESOLVED destination.
    expanded = Hwaro::Utils::PathUtils.resolved_real_path(expanded)
    cwd = Hwaro::Utils::PathUtils.resolved_real_path(File.expand_path(Dir.current))

    reason =
      if expanded == "/" || Path[expanded].parent.to_s == expanded
        "the filesystem root"
      elsif expanded == Hwaro::Utils::PathUtils.resolved_real_path(Path.home.to_s)
        # Resolved on both sides: `$HOME` is itself a symlink on plenty of
        # setups (/home/u -> /data/u), and comparing a resolved destination
        # against the unresolved `Path.home` would let `-o $HOME` through.
        "the home directory"
      elsif Hwaro::Utils::PathUtils.within?(cwd, expanded)
        "the project directory (or a parent of it)"
      elsif input_dir = protected_input_dir(expanded, cwd)
        "the project's #{input_dir.inspect} directory (hwaro reads it as build input)"
      elsif File.basename(expanded) == ".git"
        "a git directory"
      elsif Dir.exists?(File.join(expanded, ".git"))
        "a repository root"
      end

    if reason
      raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_CONFIG,
        message: "Refusing to use #{reason} as the output directory: output_dir resolves to #{expanded.inspect}.",
        hint: "Point output_dir at a dedicated build directory such as \"public\" (hwaro build -o public)."
      )
    end
  end

  # The project input directory `expanded` is, or lives inside, if any.
  # `expanded` arrives symlink-resolved, so the roots must be resolved too:
  # a project whose `content/` is itself a symlink (a shared content tree)
  # would otherwise never match the lexical `<cwd>/content`.
  private def protected_input_dir(expanded : String, cwd : String) : String?
    PROTECTED_INPUT_DIRS.find do |dir|
      root = Hwaro::Utils::PathUtils.resolved_real_path(File.join(cwd, dir))
      Hwaro::Utils::PathUtils.within?(expanded, root)
    end
  end

  private def static_files_to_copy(output_dir : String, incremental : Bool) : Array({String, String, Time})
    return [] of {String, String, Time} unless Dir.exists?("static")
    # Single source of truth for both cold and incremental builds: walk
    # `static/` once (including hidden entries like `.well-known/`), drop
    # excluded cruft, then copy the survivors in parallel. Keeping both modes
    # on the same path guarantees `--cache` and cold builds publish exactly
    # the same files (see issues #610/#611).
    collect_static_files("static", output_dir, static_publish_config, incremental)
  end

  private def copy_static_files(output_dir : String, verbose : Bool, incremental : Bool = false, *, files_to_copy : Array({String, String, Time})? = nil)
    files_to_copy ||= static_files_to_copy(output_dir, incremental)
    return if files_to_copy.empty?

    if kept = @kept_output_dir
      prepare_static_replacements(files_to_copy, kept, remove: true)
    end
    warn_credential_files(files_to_copy.map(&.first))
    copy_static_pairs(files_to_copy)

    label = incremental ? "static files (#{files_to_copy.size} updated)" : "static files"
    Logger.action :copy, label, Logger::Role::Dim if verbose
  end

  # `static/` publishes what it holds, so a file named like a credential store
  # is copied too. Say so: it may be there by mistake.
  private def warn_credential_files(sources : Array(String)) : Nil
    named = sources.select { |source| Utils::PathUtils.credential_name?(File.basename(source)) }
    return if named.empty?
    Logger.warn "Publishing #{named.map { |source| Path[source].to_posix.to_s }.sort!.join(", ")}: files with such names usually hold credentials. List them in [static] exclude if they are not meant to be public."
  end

  # The effective `[static]` publishing config, falling back to defaults (which
  # keep the built-in cruft denylist on) when config hasn't loaded yet — e.g.
  # in unit tests that exercise the copy directly. Shared by both the full
  # build and the serve-watch copy so they filter identically.
  private def static_publish_config : Models::StaticConfig
    @config.try(&.static) || Models::StaticConfig.new
  end

  # `File.info?` on a symlink target, with an unresolvable link reported the
  # same way as a dangling one (nil) instead of raising.
  #
  # `File.info?` only swallows ENOENT/ENOTDIR; a symlink cycle
  # (`ln -s loop static/loop`) fails with ELOOP, which raises `File::Error`.
  # Nothing between here and the phase runner caught it, so a single bad link
  # aborted the entire build as `HWARO_E_INTERNAL` with an EMPTY output
  # directory, and under `serve` it wedged the watcher into an endless
  # "Watcher iteration failed" retry from which no rebuild could recover.
  # A link we cannot resolve is simply not publishable — skip it and say so.
  private def static_target_info(src_path : String) : File::Info?
    File.info?(src_path, follow_symlinks: true)
  rescue ex : File::Error
    Logger.warn "Skipping unresolvable static symlink: #{src_path}"
    Logger.debug "Static symlink stat failed: #{ex.message}"
    nil
  end

  # Walk `static/` and return the `{src, dest}` pairs that need copying.
  #
  # Hidden files/dirs are matched explicitly via `DotFiles` — Crystal's glob
  # skips them by default, which previously dropped `.well-known/` from cached
  # builds (#610). Excluded paths (`StaticConfig#excluded?`) are filtered out
  # for both modes (#611). In incremental mode, files whose destination is
  # newer-or-equal are skipped.
  # Widest timestamp granularity a destination filesystem is likely to have
  # (FAT/exFAT store 2-second resolution).
  MTIME_SKIP_TOLERANCE = 2.seconds

  # The `File::Info` of a publishable file under `static/`, or nil (after
  # warning where a warning is due) when `src_path` must be skipped. One
  # rule for the cold build and the serve watcher — the two used to carry
  # separate copies of it.
  #
  # lstat first: for the common regular-file case one syscall covers the
  # directory check AND proves it isn't a symlink. Only actual symlinks pay
  # the follow-up target stat and realpath cost:
  #
  # - dangling links (`info?` nil), directories and unresolvable links
  #   (symlink cycles — see `static_target_info`) are skipped silently;
  # - a symlinked file whose target escapes the project would publish
  #   content from outside the site (e.g. `static/leak -> ~/.ssh/id_rsa`),
  #   so it is skipped with a warning; in-repo symlinks resolve back within
  #   the project root and are still copied;
  # - only regular files are publishable. `static/` can also hold a FIFO, a
  #   unix socket or a device node (a stray `mkfifo`, an editor/daemon socket
  #   left in the tree): `FileUtils.cp` opens the source for reading and
  #   `open(2)` on a FIFO with no writer BLOCKS FOREVER, so one such entry
  #   hung the whole build with no output at all. Anything that isn't a file
  #   is unpublishable and worth saying out loud.
  private def publishable_static_info(src_path : String) : {File::Info, Bool}?
    lstat = File.info?(src_path, follow_symlinks: false)
    return if lstat.nil?

    linked = lstat.symlink?
    if linked
      info = static_target_info(src_path)
      return if info.nil?
      # The walk does not descend into a linked directory; say so instead of
      # dropping every file under it without a trace.
      if info.directory?
        Logger.warn "Skipping static directory symlink (directory symlinks are not followed): #{src_path}"
        return
      end

      unless Hwaro::Utils::PathUtils.publishable_project_source?(src_path, Dir.current)
        Logger.warn "Skipping static symlink pointing outside the project or at a protected target: #{src_path}"
        return
      end
    else
      return if lstat.directory?
      info = lstat
    end

    unless info.type.file?
      Logger.warn "Skipping non-regular static file: #{src_path}"
      return
    end

    {info, linked}
  end

  private def collect_static_files(
    src_dir : String,
    output_dir : String,
    static_config : Models::StaticConfig,
    incremental : Bool,
    *,
    claim_outputs : Bool = true,
  ) : Array({String, String, Time})
    files_to_copy = [] of {String, String, Time}
    glob_match = File::MatchOptions.glob_default | File::MatchOptions::DotFiles
    now = Time.utc.to_unix_ms
    project_root = Dir.current
    sass_on = @config.try(&.sass.enabled)
    @static_dirs.clear

    Dir.glob(File.join(src_dir, "**", "*"), match: glob_match) do |src_path|
      # lstat first: for the common regular-file case one syscall covers
      # the directory check AND proves it isn't a symlink (previously every
      # file paid a stat plus an lstat). Only actual symlinks pay the
      # follow-up target stat and realpath cost.
      source = publishable_static_info(src_path)
      next unless source
      info, linked = source

      next if Utils::FileSafe.temp_name?(File.basename(src_path))
      relative = Utils::PathUtils.relative_file_path(src_path, src_dir)
      next if static_config.excluded?(relative)
      # SCSS sources compile via the sass:compile hook instead of
      # publishing raw.
      next if @config.try(&.sass_source?(relative))

      # POSIX separators, to compare with output file keys.
      @static_dirs << Path[relative].parent.to_posix.to_s
      # Leave the previous compiled CSS in place if Sass compilation fails.
      next if sass_on && Assets::SassCompiler.shadows_static_css?(relative, static_config, project_root)

      dest_path = File.join(output_dir, relative)
      # Claimed BEFORE the unchanged-skip below: the claim list records what
      # this build PUBLISHES, not what it copied. A `--cache` build never
      # wipes the output directory and no cache entry covers a static file,
      # so without the claim a file deleted from `static/` kept being served
      # (and deployed) forever; with it, Finalize deletes exactly the copies
      # whose source is gone (see Phases::Finalize#stale_generated_outputs).
      claim_generated_output(dest_path, static_copy: true) if claim_outputs
      # `info` from above already carries the source mtime — re-statting
      # src_path here tripled the stat count over static/ on watch rebuilds.
      #
      # Skip on SIZE equality plus mtime equality, the same shape the Write
      # phase uses for bundle assets. It is not an ordering test:
      # `source <= destination` skipped any source whose mtime moved
      # BACKWARDS — what `git checkout`, `git stash pop` and `rsync --times`
      # do — serving the previous revision's asset forever.
      #
      # The copy stamps the destination with the SOURCE mtime, so an EXACT
      # match proves the destination already holds this exact source version
      # and nothing is read. A near-match does not prove that: it is equally
      # a DESTINATION filesystem storing coarser timestamps than the source
      # (exFAT/FAT32 2s, HFS+ 1s, some SMB/NFS and Docker bind mounts,
      # where exact equality never holds) and a real edit made within
      # `MTIME_SKIP_TOLERANCE` of the previous build. Treating the whole
      # window as "unchanged" silently dropped the second case whenever the
      # edit kept the byte size — `#fff` → `#eee` in a stylesheet saved a
      # second after the last build was never published, and stayed
      # unpublished until some later edit moved the mtime clear of the
      # window. Compare the bytes in that narrow window instead: coarse
      # destinations still skip the copy, real edits still land.
      # Linked and racy sources need a byte check even for an exact match.
      trusted = copy_stamp_trusted?(dest_path, info.modification_time, now, source_linked: linked)
      if incremental && (dest_info = File.info?(dest_path)) && dest_info.file? &&
         info.size == dest_info.size
        delta = (info.modification_time - dest_info.modification_time).abs
        if delta.zero? && trusted && !@verify_legacy_static_copies && !@previous_static_content_overlaps.includes?(dest_path)
          next
        end
        next if delta <= MTIME_SKIP_TOLERANCE && same_contents?(src_path, dest_path, info.size)
      end

      files_to_copy << {src_path, dest_path, info.modification_time}
    end
    Utils::DeniedDirs.warn(src_dir)

    files_to_copy
  end

  # Cache#copy_stamp_trusted?, or the bare racy-git rule before a cache exists.
  private def copy_stamp_trusted?(dest : String, src_mtime : Time, now_ms : Int64, *, source_linked : Bool = false) : Bool
    mtime_ms = src_mtime.to_unix_ms
    if cache = @cache
      cache.copy_stamp_trusted?(dest, mtime_ms, now_ms, source_linked: source_linked)
    else
      !source_linked && Cache.stable_mtime?(mtime_ms, now_ms)
    end
  end

  # Callers have already checked both sizes. IO.same_content? compares
  # through EOF, including when a file changes after that check.
  private def same_contents?(src_path : String, dest_path : String, size : Int64) : Bool
    File.open(src_path, "rb") do |source|
      File.open(dest_path, "rb") do |dest|
        # A single comparison chunk needs no extra read-ahead buffers.
        if size <= 1024
          source.read_buffering = false
          dest.read_buffering = false
        end
        IO.same_content?(source, dest)
      end
    end
  rescue ex : File::Error | IO::Error
    Logger.debug "Failed to compare #{src_path} with #{dest_path}: #{ex.message}"
    false
  end

  # Static copies run before page rendering. Validate both kinds of path
  # conflict before touching the cache. During the copy, mkdir_output
  # reclaims a retired parent file as it creates the directory.
  private def prepare_static_replacements(files_to_copy : Array({String, String, Time}), output_dir : String, *, remove : Bool = false) : Nil
    cwd = output_cwd
    root = File.expand_path(output_dir, cwd)
    retired : Proc(String, Bool)? = nil
    files_to_copy.each do |src, dest, _|
      path = File.expand_path(dest, cwd)
      next unless blocker = output_path_blocker(path, root)

      retired ||= retired_output_check(output_dir, Set(String).new)
      if replaceable_output_blocker?(blocker, path, output_dir, &retired)
        FileUtils.rm_rf(dest) if remove && blocker == path
        next
      end

      reason = blocker == path ? "a directory already exists" : "#{blocker.inspect} is already in use"
      raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_IO,
        message: "Cannot publish static file #{src.inspect} to #{dest.inspect}: #{reason}.",
        hint: "Move the blocking file or directory, or choose another path for the static file.",
      )
    end
  end

  private def validate_sass_output_paths(output_dir : String) : Nil
    validate_early_output_paths(sass_entry_outputs(output_dir), output_dir, "Sass output",
      "Move the file or directory that blocks the stylesheet, or rename the Sass entry.")
  end

  private def validate_asset_bundle_output_paths(output_dir : String) : Nil
    return unless (config = @config) && config.assets.enabled
    root = File.expand_path(output_dir)
    pipeline = Assets::Pipeline.new(config.assets, config.sass.enabled)
    paths = pipeline.outputs_needing_validation(output_dir) do |path|
      !output_path_blocker(path, root).nil?
    end
    validate_early_output_paths(paths, output_dir, "asset bundle",
      "Move the file or directory that blocks the bundle, or rename the bundle.")
  end

  # A failed build withdraws its cache before writing. Check blocking output
  # paths first so a retry still recognizes the kept tree.
  private def validate_early_output_paths(paths : Array(String), output_dir : String, label : String, hint : String) : Nil
    root = File.expand_path(output_dir)
    retired : Proc(String, Bool)? = nil
    paths.each do |path|
      next unless blocker = output_path_blocker(path, root)

      retired ||= retired_output_check(output_dir, Set(String).new)
      next if replaceable_output_blocker?(blocker, path, output_dir, &retired)

      relative_path = Utils::PathUtils.relative_path(path, output_cwd) || path
      relative_blocker = Utils::PathUtils.relative_path(blocker, output_cwd) || blocker
      raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_IO,
        message: "Cannot publish #{label} #{relative_path.inspect}: #{relative_blocker.inspect} is already in use.",
        hint: hint,
      )
    end
  end

  private def replaceable_output_blocker?(blocker : String, path : String, output_dir : String, &retired : String -> Bool) : Bool
    return retired_output_directory?(path, output_dir, &retired) if blocker == path

    File.info?(blocker, follow_symlinks: false).try(&.file?) == true &&
      Utils::OutputGuard.safe_to_delete_file?(blocker, output_dir) && retired.call(blocker)
  end

  private def output_path_blocker(path : String, root : String) : String?
    return path if Dir.exists?(path)
    parent = File.dirname(path)
    while parent != root && !Dir.exists?(parent)
      return parent if File.info?(parent, follow_symlinks: false)
      parent = File.dirname(parent)
    end
  end

  # Copy the given `{src, dest}` pairs using a parallel worker pool. Directory
  # creation stays sequential to avoid the check-then-create race that fires
  # under the multi-threaded runtime.
  private def copy_static_pairs(files_to_copy : Array({String, String, Time}))
    # A run of siblings needs one mkdir. On a fresh tree each redundant
    # attempt would raise and handle AlreadyExistsError.
    previous_dir = nil
    files_to_copy.each do |_, dest, _|
      dir = File.dirname(dest)
      next if previous_dir == dir
      mkdir_output(dir)
      previous_dir = dir
    end

    # One `getcwd` for the whole copy rather than one per file: the canonical
    # form recorded below is only needed so filter_changed_pages can compare
    # against `get_output_path` without expanding per page.
    cwd = Dir.current
    atomic = !@kept_output_dir.nil?

    config = ParallelConfig.new(enabled: true)
    worker_count = config.calculate_workers(files_to_copy.size)

    # The first copy failure, re-raised once every copy has drained: only
    # logging it let the build exit 0 and deploy a site missing the file,
    # where an unreadable page-bundle asset fails the build.
    failure : Exception? = nil
    failure_idx = Int32::MAX
    failure_mutex = Mutex.new

    ParallelHelper.each_concurrently(files_to_copy, worker_count) do |(src, dest, src_mtime), _worker_id|
      # A kept tree may be serving this file while we copy. Replace it only
      # after the new bytes are ready, at the claimed path itself.
      if atomic
        Hwaro::Utils::FileSafe.atomic_copy(src, dest, into_directory: false)
      else
        File.copy(src, dest)
      end
      # A page can render to this very path; the render runs after this
      # copy and must win, which it only does if it is not skipped as a
      # cache hit (see Builder#note_static_copy). Canonical form, so the
      # comparison against `get_output_path` in filter_changed_pages
      # needs no per-page expansion.
      note_static_copy(File.expand_path(dest, cwd))
      # Stamp the source mtime onto the copy so the incremental skip in
      # collect_static_files can compare timestamps at all — that is what
      # makes a source whose mtime moved BACKWARDS (git checkout, stash
      # pop, rsync --times) still count as changed. `src_mtime` comes
      # from the stat collect_static_files already did; re-stating here
      # tripled the stat count over static/ on watch rebuilds. Always the
      # true source mtime: sync tools (rsync, `aws s3 sync`) decide on it.
      begin
        File.utime(Time.utc, src_mtime, dest)
      rescue ex : File::Error
        # Stamping is an optimization; a failure just means the next
        # build recopies this file. It must NOT be reported as a copy
        # failure — the copy above already succeeded — but it should be
        # discoverable when someone is asking why nothing is cached.
        Logger.debug "Could not stamp mtime on #{dest}: #{ex.message}"
      end
    rescue ex
      # A source deleted since the scan (an editor's swap file under serve)
      # is simply gone; only a file that is still there must not be lost.
      if ex.is_a?(File::NotFoundError) && !File.exists?(src)
        Logger.warn "Static file vanished before it was copied: #{src}"
        next
      end
      Logger.error "Copy failed #{src} -> #{dest}: #{ex.message}"
      # The failing file that comes first in copy order, not the first to
      # fail, so the error that ends the build does not depend on scheduling.
      idx = files_to_copy.index { |entry| entry[0] == src } || Int32::MAX
      failure_mutex.synchronize do
        if idx < failure_idx
          failure_idx = idx
          failure = ex
        end
      end
    end
    failure.try { |ex| raise ex }
  end

  private def load_templates : Hash(String, String)
    if cached = @templates
      return cached
    end

    templates = {} of String => String
    # Built fresh and swapped in (never mutated in place) so a loader
    # holding the previous snapshot keeps a consistent pair of hashes.
    template_paths = {} of String => String
    # Extension-shadowed variants (foo.j2 while foo.html won the slot).
    # They never enter `templates`, but an explicit `{% include "foo.j2" %}`
    # still reads them from disk via the loader fallback — so run_rerender's
    # "did anything change?" diff must see their edits too (path → MD5).
    shadowed_hashes = {} of String => String
    if Dir.exists?("templates")
      # Single glob for all supported template extensions.
      # Priority: html > j2 > jinja2 > jinja > ecr (first loaded wins via ||=)
      extension_priority = {"html" => 0, "j2" => 1, "jinja2" => 2, "jinja" => 3, "ecr" => 4}
      all_template_files = Dir.glob("templates/**/*.{html,j2,jinja2,jinja,ecr}")
      Utils::DeniedDirs.fail_if_any("templates")
      # Sort by extension priority so higher-priority extensions are loaded
      # first. `[]?` matters: `Hash#[]` raises on a miss, so the intended
      # `|| 99` fallback was unreachable if the glob ever admits a new
      # extension not present in the priority map.
      all_template_files.sort_by! { |path| extension_priority[Path[path].extension.lchop('.')]? || 99 }
      all_template_files.each do |path|
        relative = Path[path].relative_to("templates")
        name = relative.to_s.gsub(Builder::TEMPLATE_EXTENSION_REGEX, "")
        # Don't overwrite if already loaded (higher priority extensions loaded first)
        if templates.has_key?(name)
          if source = read_template_source(path)
            shadowed_hashes[path] = Digest::MD5.hexdigest(source)
          end
        else
          if source = read_template_source(path)
            templates[name] = source
            template_paths[name] = path
          end
        end
      end
    end

    unless templates.has_key?("page")
      if templates.has_key?("default")
        templates["page"] = templates["default"]
        if default_path = template_paths["default"]?
          template_paths["page"] = default_path
        end
      end
    end
    @template_paths = template_paths
    @shadowed_template_hashes = shadowed_hashes

    # (Re)build the template dependency graph for selective invalidation.
    # `template_paths` lets the graph detect literal refs the snapshot
    # loader cannot serve (shadowed extension variants etc.) — see
    # TemplateDeps#snapshot_escaping_refs.
    @template_deps = TemplateDeps.new(templates, template_paths)
    @page_template_hash_mutex.synchronize { @page_shortcodes_memo.clear }

    # (Re)build the render-hook registry — nil when no templates/hooks/render-*
    # template exists, which is the zero-cost gate the render path checks
    # before doing any hook-related work.
    Content::Processors::RenderHooks.configure(templates, @template_paths)

    # Precompute, per template source, whether the shortcode processor could
    # rewrite it — apply_template consults this to skip its per-page scan.
    # Rebuilt together with the templates hash so serve-mode template edits
    # can't read a stale decision.
    @template_shortcode_scan.clear
    @template_source_hashes.clear
    templates.each_value do |source|
      source_hash = source.hash
      @template_source_hashes[source.object_id] = {source, source_hash}
      @template_shortcode_scan[source_hash] = template_shortcode_scan_needed?(source, templates)
    end

    # Precompute the Crinja-owned regions masked out of each template that the
    # shortcode pass will actually touch. Two reasons this belongs here rather
    # than in apply_template:
    #
    #   * cost — masking is a pure function of the source but ran once per
    #     rendered PAGE, which is a fixed per-page overhead on the layout every
    #     page in a section shares;
    #   * correctness — a macro declared in a base layout and called from the
    #     template that `{% extends %}` it is invisible to a single-source
    #     scan, and the whole template set is only in hand here.
    #
    # Rebuilt alongside the templates hash so a serve-mode edit can't read a
    # stale mask, and written single-threaded before any render worker spawns.
    @template_literal_masks.clear
    callable_memo = {} of String => Set(String)
    chain = [] of String
    templates.each do |name, source|
      next if @template_shortcode_scan[source.hash]? == false
      callables = inherited_template_callables(name, templates, callable_memo, chain)
      @template_literal_masks[source.hash] = mask_template_literals(source, callables)
    end

    compute_template_var_features(templates)
    @page_collections = template_page_collections(templates)
    # Keep a concrete dictionary for templates that can observe the hidden
    # map itself (iteration, serialization), and for unresolved sources.
    known_templates = !templates.empty? &&
                      @template_var_features.size == templates.size &&
                      @template_deps.try(&.snapshot_escaping_refs.empty?) == true &&
                      @template_shortcode_scan.each_value.none?
    @shortcode_var_features.clear
    compute_shortcode_var_features if known_templates
    @compact_page_index = known_templates && @page_collections.indexed? &&
                          templates.each_value.none?(&.includes?("__pages_by_path__"))
    @lookup_only_targets = @compact_page_index ? lookup_only_targets(templates) : nil
    @page_collections = Builder::PageCollections::Local if @lookup_only_targets
    # Local layouts cannot alias the site object. Keep full term lists for
    # site.taxonomies, __taxonomies__, get_taxonomy and unresolved sources.
    # Reading page.tags alone needs no dictionaries for the other tagged pages.
    @templates_read_taxonomy_pages = !known_templates || templates.each_value.any? do |source|
      source.includes?("taxonomies") || source.includes?("get_taxonomy")
    end
    @empty_page_terms = if known_templates && templates.each_value.none?(&.includes?("sameas"))
                          {
                            Crinja::Value.new("tags")    => Crinja::Value.new([] of Crinja::Value),
                            Crinja::Value.new("authors") => Crinja::Value.new([] of Crinja::Value),
                          }
                        end
    # og:/twitter:description fall back to the excerpt; a template without a
    # features entry is ungated (see compute_template_var_features).
    @templates_read_summary = templates.empty? || Core::Build::SummaryReaders.read?(templates) ||
                              templates.each_key.any? { |name| @template_var_features[name]?.try(&.needs_seo) != false }

    # Publish the snapshot BEFORE (re)building the Crinja environment so its
    # snapshot-backed loader captures this load's template set.
    @templates = templates

    # Initialize Crinja environment with the snapshot-backed loader
    @crinja_env = setup_crinja_env

    templates
  end

  # Templates referenced by literal name that the snapshot loader cannot
  # serve (./-prefixed, non-template extensions, shadowed extension
  # variants — see TemplateDeps#snapshot_escaping_refs) are read from DISK
  # at render time: their bytes reach the output but live in no snapshot
  # hash. Fold their current disk contents into the global templates
  # checksum so editing one invalidates the `--cache` entries. The graph is
  # dynamic whenever such refs exist, so this folded hash is exactly the
  # one every page's cache entry stores and compares.
  private def fold_snapshot_escaping_refs(base : String, refs : Set(String)) : String
    digest = Digest::MD5.new
    Utils::DigestUtils.update_length_prefixed(digest, base)
    refs.to_a.sort!.each do |ref|
      path = File.join("templates", ref)
      content_hash = begin
        File.exists?(path) ? Digest::MD5.hexdigest(File.read(path)) : "<absent>"
      rescue
        # Unreadable mid-save: treat as absent; the next build re-hashes.
        "<absent>"
      end
      Utils::DigestUtils.update_length_prefixed(digest, ref)
      Utils::DigestUtils.update_length_prefixed(digest, content_hash)
    end
    digest.final.hexstring
  end

  # How long `read_template_source` rides out a template file that a glob
  # just found but a read can't open — the delete-then-recreate window of
  # editors using "safe write" saves (vim without backupcopy, some IDEs).
  TEMPLATE_READ_RETRIES        = 4
  TEMPLATE_READ_RETRY_INTERVAL = 25.milliseconds

  # Read a template's source, retrying briefly when the file is momentarily
  # unreadable mid-save. A file that stays unreadable is treated as deleted
  # (skipped with a warning) rather than aborting the whole build — during
  # serve, the watcher's removed-file detection follows up with a full
  # rebuild once the filesystem settles.
  private def read_template_source(path : String) : String?
    # A FIFO (or a directory named `x.html`) matching the glob would block
    # or fail `File.read`; it is not a template. A path that is missing
    # right now falls through to the retry loop below (mid-save window).
    return if (info = (File.info?(path) rescue nil)) && !info.file?
    attempts = 0
    loop do
      source = Utils::TextUtils.strip_bom(File.read(path))
      # `File.read` does not validate UTF-8, so a single stray byte (0xff from
      # a latin-1 paste, a truncated multi-byte sequence) used to travel into
      # the templates hash intact — and the first PCRE2 pass over it
      # (TemplateDeps' reference scan) aborted the whole Initialize phase with
      # "Regex match error: UTF-8 error: illegal byte", reported as an
      # internal error naming no file. Content, data files and SCSS all
      # degrade per-file here, so templates must too: scrub the offending
      # bytes and name the template so the user can find it.
      unless source.valid_encoding?
        Logger.warn "Template #{path} contains invalid UTF-8; the offending bytes were replaced."
        source = source.scrub
      end
      # Windows editors prepend a BOM; a BOM'd partial or shortcode template
      # would inject an invisible U+FEFF wherever it is expanded.
      return Utils::TextUtils.strip_bom(source)
    rescue ex : IO::Error
      attempts += 1
      if attempts >= TEMPLATE_READ_RETRIES
        # Kept as a stub that fails the build when a page needs it: skipped,
        # the pages that used it rendered without it and the build said ok.
        Logger.warn "Could not read template #{path} (#{ex.message}); the build fails if anything uses it."
        reason = ex.is_a?(File::Error) && (os_error = ex.os_error) ? os_error.message : ex.message
        return Utils::DeniedDirs.unreadable_template(path, reason || "unreadable")
      end
      sleep TEMPLATE_READ_RETRY_INTERVAL
    end
  end

  # For worker sizing only. Recognize a narrow subset of the loops
  # Crinja can cache: literal markup and direct fields of the loop item.
  # Filters, nested tags and references to the current page stay expensive.
  private SIMPLE_LISTING_LOOP = /\{%-?\s*for\s+([a-zA-Z_]\w*)\s+in\s+(?:site|section)\.pages\s*-?%\}(?:[^{]++|\{\{-?\s*\1\.\w+\s*-?\}\})*+\{%-?\s*endfor\s*-?%\}/

  # Decide, per entry template, which expensive per-page variables its static
  # closure can reach (see Builder::TemplateVarFeatures). A template is gated
  # only when every closure member resolves to a loaded source (an unknown
  # include leaves the closure incomplete) and no member can carry shortcodes.
  private def compute_template_var_features(templates : Hash(String, String))
    @template_var_features.clear
    deps = @template_deps
    return unless deps
    # A dynamic include (`{% include var %}`) makes every closure incomplete.
    return if deps.dynamic?

    templates.each_key do |name|
      closure = deps.closure(name)
      sources = closure.compact_map { |dep| templates[dep]? }
      next unless sources.size == closure.size
      # A template that may hold shortcodes keeps every SEO/JSON-LD variable:
      # shortcodes render with the same vars. The closure already holds each
      # user shortcode it invokes (names are always literal; the built-ins
      # never read `section`), so the lexed `section` check below holds.
      shortcode_free = deps.snapshot_escaping_refs.empty? &&
                       sources.all? { |src| @template_shortcode_scan[src.hash]? == false }

      union = sources.join('\n')
      # Only direct attribute reads can use the shared page value. A
      # permalink or a neighbor belongs to this render, never to a listing
      # or get_page result. Remember the observed fields for that case.
      fields = Set(String).new
      reuse_page_value = shortcode_free && !union.includes?("sameas") &&
                         sources.none? { |src| template_reads_object?(src, "page", SHARED_PAGE_FIELDS + NAVIGATION_FIELDS, fields) }
      navigation = reuse_page_value && NAVIGATION_FIELDS.any? { |key| fields.includes?(key) }
      # Top-level metadata names, including those used in parents and
      # includes. Keep every binding if a shortcode can supply more source.
      if shortcode_free
        seo = SEO_KEYS.select { |key| union.includes?(key) }
        jsonld = JSONLD_KEYS.select { |key| union.includes?(key) }
      end
      site_listing = union.includes?("site.pages")
      section_listing = union.includes?("section.pages")
      simple_rows = shortcode_free && (site_listing || section_listing) &&
                    !union.gsub(SIMPLE_LISTING_LOOP, "").matches?(/(?:site|section)\.pages/)
      @template_var_features[name] = Builder::TemplateVarFeatures.new(
        needs_seo: !seo || !seo.empty?,
        needs_jsonld: !jsonld || !jsonld.empty?,
        metadata_keys: (seo + jsonld if seo && jsonld),
        # A user shortcode's output is compiled into the template that calls
        # it, so any `section` text it prints (raw, quoted) is a read too.
        needs_section_pages: closure.any? { |dep|
          src = templates[dep]
          dep.starts_with?("shortcodes/") ? src.includes?("section") : template_reads_section_pages?(src)
        },
        # Targeted on purpose — see the record's doc comment. These feed the
        # render worker heuristic, where a false positive costs parallelism.
        listing_fanout_site: site_listing,
        listing_fanout_section: section_listing,
        simple_listing_rows: simple_rows,
        reuse_page_value: reuse_page_value,
        navigation_fields: navigation ? fields.to_a : nil,
        neighbor_links_only: navigation && sources.all? { |src| neighbor_links_only?(src) },
      )
    end
  end

  # A body can call any user shortcode, including from another shortcode's
  # body. Combine their static closures once per snapshot with each layout.
  # Built-ins use no metadata or section lists, and the glossary's page.path
  # is present on the shared listing value. Never project a layout's subset
  # of navigation fields onto a shortcode (or vice versa).
  private def compute_shortcode_var_features
    keys = [] of String
    reuse_page = true
    needs_section = false
    @template_var_features.each do |name, features|
      next unless name.starts_with?("shortcodes/")
      keys.concat(features.metadata_keys || return)
      reuse_page &&= features.reuse_page_value && features.navigation_fields.nil?
      needs_section ||= features.needs_section_pages
    end
    keys.uniq!
    needs_seo = keys.any? { |key| SEO_KEYS.includes?(key) }
    needs_jsonld = keys.any? { |key| JSONLD_KEYS.includes?(key) }
    @template_var_features.each do |name, layout|
      metadata = layout.metadata_keys || next
      @shortcode_var_features[name] = layout.copy_with(
        metadata_keys: metadata | keys,
        needs_seo: layout.needs_seo || needs_seo,
        needs_jsonld: layout.needs_jsonld || needs_jsonld,
        needs_section_pages: layout.needs_section_pages || needs_section,
        reuse_page_value: reuse_page && layout.reuse_page_value && layout.navigation_fields.nil?,
      )
    end
  end

  # "og_all_tags" and "og_tags" are separate reads. A "jsonld_…"
  # read conservatively includes the combined "jsonld" binding too.
  SEO_KEYS    = %w[og_tags twitter_tags og_all_tags canonical_tag hreflang_tags alternate_output_tags seo]
  JSONLD_KEYS = %w[jsonld jsonld_article jsonld_breadcrumb jsonld_faq jsonld_howto]

  # Keep only known fields on the fast path. Aliases, subscripts and
  # newly added keys use the complete value until explicitly classified.
  LOCAL_SITE_FIELDS = {"title", "description", "base_url", "data", "authors", "taxonomies"}
  NAVIGATION_FIELDS = {"lower", "higher", "permalink"}
  LOCAL_PAGE_FIELDS = {
    "title", "description", "url", "path", "date", "content", "summary",
    "extra", "tags", "section", "language",
  }
  SHARED_PAGE_FIELDS = LOCAL_PAGE_FIELDS + {
    "assets", "authors", "translations", "updated", "image", "draft", "toc",
    "render", "is_index", "is_section", "generated", "synthesized", "in_sitemap",
    "taxonomies", "summary_truncated", "word_count", "reading_time", "weight",
    "git", "source_url", "in_search_index", "series", "translation_key", "unlisted",
  }

  # A plain {% if page.lower %} tests presence. Only that exact condition
  # and direct title/URL reads can use a small link instead of converting
  # the entire neighbor. In particular an alias, filter, subscript or
  # argument might expose every field of the neighboring page.
  private def neighbor_links_only?(source : String) : Bool
    return true unless source.includes?("lower") || source.includes?("higher")
    lexer = Crinja::Parser::TemplateLexer.new(Content::Processors::Template.engine.env.config, source)
    tag_start = conditional = false
    loop do
      token = lexer.next_token
      return true if token.kind.eof?
      if token.kind.identifier? && token.value == "page"
        return false unless lexer.next_token.kind.point?
        field = lexer.next_token.value
        if field == "lower" || field == "higher"
          usage = lexer.next_token.kind
          unless conditional && usage.tag_end?
            return false unless usage.point?
            attr = lexer.next_token
            return false unless attr.kind.identifier? && {"title", "url"}.includes?(attr.value)
          end
        end
      end
      conditional = tag_start && token.kind.identifier? && token.value == "if"
      tag_start = token.kind.tag_start?
    end
  rescue
    false
  end

  # The shortcode pre-scan also matches direct Crinja calls such as
  # {{ get_page(...) }}. These pass through verbatim unless shadowed. Decide
  # once per snapshot so the render pass and all variable gates agree. Only
  # the scan sees the stripped source. Crinja gets the original template.
  private def template_shortcode_scan_needed?(source : String, templates : Hash(String, String)) : Bool
    return false unless shortcode_scan_needed?(source)
    stripped = source.gsub(/\{\{\s*([a-zA-Z_][\w-]*)\s*\(/) do |call|
      name = $1
      key = "shortcodes/#{name}"
      if !templates.has_key?(key) && !BuiltinShortcodes.templates.has_key?(key) && Content::Processors::Template.engine.env.functions.has_key?(name)
        "{{ ("
      else
        call
      end
    end
    shortcode_scan_needed?(stripped)
  end

  PAGE_INDEX_READ = /\b(?:get_page|get_menu|__pages_by_path__|__menus__|__menus_v__)\b/
  PAGE_LIST_READ  = /\b(?:get_section|__all_pages__|__all_sections__|__sections_by_key__|__sections_by_key_by_lang__|subsections|paginator)\b/

  # A layout can use get_page without iterating any listing. Only a
  # direct count may read site.pages. Literal paths are prewarming hints,
  # never a restriction on which targets the template can resolve.
  private def lookup_only_targets(templates : Hash(String, String)) : Array(String)?
    targets = Set(String).new
    lookup = false
    templates.each do |name, source|
      features = @template_var_features[name]
      return if name.starts_with?("shortcodes/") || !features.reuse_page_value || features.needs_section_pages
      return if source.matches?(PAGE_LIST_READ) || source.matches?(/\b(?:get_menu|__menus__|__menus_v__)\b/)
      if source.includes?("get_page")
        lookup = true
        targets.concat(get_page_targets(source))
      end
      next unless source.includes?("site")
      lexer = Crinja::Parser::TemplateLexer.new(Content::Processors::Template.engine.env.config, source)
      loop do
        token = lexer.next_token
        break if token.kind.eof?
        next unless token.kind.identifier? && token.value == "site"
        return unless lexer.next_token.kind.point?
        field = lexer.next_token
        return unless field.kind.identifier?
        next if LOCAL_SITE_FIELDS.includes?(field.value)
        return unless field.value == "pages" && lexer.next_token.kind.pipe?
        filter = lexer.next_token
        return unless filter.kind.identifier? && filter.value == "length"
      end
    end
    targets.to_a if lookup
  rescue
    nil
  end

  # Global values are shared by all render workers, so this proof has to
  # hold for the entire snapshot, including layouts, includes and the 404.
  # Unknown dependencies and shortcode-generated expressions keep the full
  # context. Direct page attributes, including neighbors, need no lists.
  private def template_page_collections(templates : Hash(String, String)) : Builder::PageCollections
    return Builder::PageCollections::Indexed if templates.empty? || @template_var_features.size != templates.size
    return Builder::PageCollections::Indexed unless @template_deps.try(&.snapshot_escaping_refs.empty?)
    lists = false
    templates.each do |name, source|
      return Builder::PageCollections::Indexed if name.starts_with?("shortcodes/") || @template_shortcode_scan[source.hash]? != false
      return Builder::PageCollections::Indexed if source.matches?(PAGE_INDEX_READ)
      # A bare site value (including subscripts and aliases) can expose
      # site.menus, whose entries resolve their page through the path map.
      return Builder::PageCollections::Indexed if template_reads_object?(source, "site", LOCAL_SITE_FIELDS + {"sections", "pages"})

      # Even a subsection can expose its full list through its parent.
      features = @template_var_features[name]
      lists ||= features.needs_section_pages ||
                source.matches?(PAGE_LIST_READ) ||
                template_reads_object?(source, "site", LOCAL_SITE_FIELDS) ||
                (!features.reuse_page_value && template_reads_object?(source, "page", LOCAL_PAGE_FIELDS))
    end
    lists ? Builder::PageCollections::Lists : Builder::PageCollections::Local
  end

  # `section.<name>` reads that cannot observe `section.pages` or
  # `section.pages_count` — every other key of the object
  # build_template_variables assembles.
  SECTION_ATTRIBUTES_WITHOUT_PAGES = {
    "title", "description", "list", "subsections", "assets",
    "page_template", "paginate_path", "redirect_to",
  }

  # Whether `source` can observe the per-page `section.pages` array (or its
  # count). A substring test also hit `page.section`, `<section>` and
  # comments, so nearly every template paid the O(section size) per-page
  # copy — quadratic on a large section. Lexed instead: only an identifier
  # token `section` that is not itself an attribute (`x.section`) counts, and
  # not when it is immediately read as one of the attributes above — a
  # breadcrumb's `{{ section.title }}` cost every page of a 32k-page section
  # the same copy. Over-approximates: `section` alone (assigned, passed,
  # filtered, subscripted), `section.pages`, any attribute not listed, and a
  # lexer error all count as a read.
  private def template_reads_section_pages?(source : String) : Bool
    template_reads_object?(source, "section", SECTION_ATTRIBUTES_WITHOUT_PAGES)
  end

  private def template_reads_object?(source : String, name : String, safe_attributes, fields : Set(String)? = nil) : Bool
    return false unless source.includes?(name)
    lexer = Crinja::Parser::TemplateLexer.new(Content::Processors::Template.engine.env.config, source)
    after_point = false
    # :none, :object (just lexed the name) or :attribute (also saw the dot).
    pending = :none
    # Each token consumes input; the cap only guards against a lexer stall.
    (source.bytesize + 2).times do
      token = lexer.next_token
      case pending
      when :object
        return true unless token.kind.point?
        pending = :attribute
        next
      when :attribute
        return true unless token.kind.identifier? && safe_attributes.includes?(token.value)
        fields.try(&.add(token.value))
        pending = :none
        after_point = false
        next
      end
      return false if token.kind.eof?
      if token.kind.identifier? && token.value == name && !after_point
        pending = :object
      else
        after_point = token.kind.point?
      end
    end
    true
  rescue
    true
  end

  # Setup Crinja environment with custom filters, tests, and functions
  private def setup_crinja_env : Crinja
    env = Content::Processors::Template.engine.env

    # The engine is a process-lifetime singleton and Crinja's InMemory
    # template cache keys entries by (env, name, file, SOURCE) — every
    # serve-mode template reload would add a fresh generation of compiled
    # templates without ever evicting the previous one. Start each snapshot
    # with a fresh cache so long serve sessions don't accumulate every
    # historical template source in memory.
    env.cache = Crinja::TemplateCache::InMemory.new
    # Per build: a serve-mode config reload may flip `[templates] autoescape`.
    Content::Processors::TemplateEngine.configure_autoescape(env, template_autoescape?)

    # Set up template loader for template inheritance and includes
    if loader = build_template_loader
      env.loader = loader
    end

    env
  end

  # Get or create Crinja environment
  private def crinja_env : Crinja
    @crinja_env ||= setup_crinja_env
  end

  # Create a fresh, independent Crinja environment for parallel workers.
  # Each worker fiber gets its own env to avoid shared mutable state in
  # Crinja's `with_scope` (which mutates @context on the environment).
  private def create_fresh_crinja_env : Crinja
    engine = Content::Processors::TemplateEngine.new(template_autoescape?)
    env = engine.env
    if loader = build_template_loader
      env.loader = loader
    end
    env
  end

  # `[templates] autoescape` of the config this build runs with.
  private def template_autoescape? : Bool
    if config = @config
      config.templates.autoescape
    else
      Models::TemplatesConfig.new.autoescape
    end
  end

  # Whether a shortcode block `body` is trusted HTML (safe). True unless
  # `[markdown] safe = true`, where author HTML is stripped and the body must
  # stay plain text so autoescape escapes it. Defaults to true when no config
  # is loaded (spec paths), matching the common non-safe-mode default.
  private def shortcode_body_safe? : Bool
    !@config.try(&.markdown.safe)
  end

  # Loader for `{% include %}`/`{% extends %}` resolution. Once templates
  # are loaded, references resolve against the in-memory snapshot (see
  # SnapshotTemplateLoader) so a rebuild can't observe half-written files
  # an editor is rewriting mid-render; before that (or for names outside
  # the snapshot) the filesystem loader answers, exactly as before.
  private def build_template_loader : Crinja::Loader?
    return unless Dir.exists?("templates")
    disk = Crinja::Loader::FileSystemLoader.new("templates/")
    if (templates = @templates) && !templates.empty?
      SnapshotTemplateLoader.new(templates, @template_paths, disk)
    else
      disk
    end
  end

  # Tree node type used while assembling `site.data` — the disk walk and
  # its precedence rules live in Core::Build::DataDisk (shared with
  # non-build callers); the remote/serve/digest halves stay here.
  private alias DataTreeNode = DataDisk::Node

  # Content digest of everything that feeds `site.data`, for cache
  # invalidation: the `data/` directory (and i18n/) plus any fetched
  # `[[data.remote]]` payloads.
  private def compute_data_hash : String
    disk = compute_disk_data_hash
    # Remote payloads feed `site.data` exactly like `data/` files, so their
    # bytes (captured by load_remote_data earlier in this phase) must feed
    # the cache invalidation digest the same way — a changed payload has to
    # invalidate cached pages. Empty (the "" no-remote-sources case) keeps
    # the hash byte-identical to what it was before this feature existed.
    remote = @remote_data_digest
    return disk if remote.empty?
    "#{disk}-remote:#{remote}"
  end

  # Extensions the digest below covers. WIDER than `DataDisk.load_tree`'s
  # glob on purpose: `site.data` never reads CSV, but `load_data()` does
  # (see the template function's `data_format`), and a template
  # calling `load_data(path="data/team.csv")` renders from a file that the
  # digest has to see. Missing it meant editing a `data/*.csv` moved nothing
  # in the cache key, so `build --cache` re-published every page with the
  # previous CSV's values — forever, until an unrelated edit.
  # Compared lowercased: the loaders read `Team.JSON` too.
  DATA_DIGEST_EXTENSIONS = {".yml", ".yaml", ".json", ".toml", ".csv"}

  # Compute a content digest of the `data/` directory for cache invalidation.
  #
  # Globs every supported data file, sorts the paths for determinism, and folds
  # both the path and the raw bytes of each file into an MD5. It is deliberately
  # mtime-independent (content-only) so a touch-without-edit doesn't churn the
  # cache, while any real edit, add, or rename changes the digest and triggers
  # the existing "config change invalidates all entries" path. Returns "" when
  # there is no `data/` directory.
  private def compute_disk_data_hash : String
    return "" unless Dir.exists?("data") || Dir.exists?("i18n")

    paths = [] of {String, String}
    project = Dir.current
    # i18n translations feed every localized string the same way data files
    # feed templates — an i18n edit must invalidate cached pages too, or
    # `build --cache` ships stale translations while `serve` (which watches
    # i18n/) rebuilds correctly.
    Dir.glob("data/**/*", "i18n/**/*") do |path|
      next unless DATA_DIGEST_EXTENSIONS.includes?(File.extname(path).downcase)
      # Regular files only: a FIFO would block `File.read` below forever.
      # `readable_file?` is not used because the loaders warn about the same
      # dangling links, and this digest runs only under `--cache`.
      next unless (File.info?(path).try(&.file?) rescue false)
      if resolved = Utils::PathUtils.publishable_project_source(path, project)
        paths << {path, resolved}
      end
    end
    return "" if paths.empty?

    digest = Digest::MD5.new
    paths.sort!.each do |path, resolved|
      # Length-prefixed (see DigestUtils) so adjacent path/content pairs
      # can't collide across boundaries.
      # An unreadable file is skipped with a warning by the data and i18n
      # loaders; leave it out of the digest the same way instead of aborting
      # `build --cache`. It re-enters the digest once it becomes readable.
      content = begin
        File.read(resolved)
      rescue IO::Error
        next
      end
      Utils::DigestUtils.update_length_prefixed(digest, path)
      Utils::DigestUtils.update_length_prefixed(digest, content)
    end
    digest.final.hexstring
  end

  # Load data files from `data/`, preserving directory structure.
  #
  # A file at `data/users/alice.yml` is exposed as `site.data.users.alice`,
  # and the parent map `site.data.users` is iterable in templates
  # (`{% for name, user in site.data.users %}`). When a directory and a
  # sibling file share the same stem (e.g. `data/users.yml` alongside
  # `data/users/`), the directory wins and a warning is emitted for the
  # shadowed file.
  private def load_data_files(site : Models::Site, config : Models::Config, serve_mode : Bool = false)
    site.data.clear
    @remote_data_digest = ""

    # Disk walk + precedence rules live in DataDisk (shared with tool
    # callers); everything remote/serve/digest-shaped stays below.
    root = DataDisk.load_tree

    root.children.each do |key, child|
      site.data[key] = DataDisk.tree_to_crinja(child)
    end

    load_remote_data(site, config, root, serve_mode)
  end

  # `[git]`: one `git log` over content/ per full build. Reset first so a
  # serve session whose config toggled the feature off never keeps serving
  # the previous map.
  private def collect_git_info(config : Models::Config)
    @git_info = nil
    return unless config.git.enabled
    @git_info = GitInfo.collect
  end

  # `[[data.remote]]` sources, fetched once per build AFTER the disk tree is
  # assembled so a key collision can name the exact disk source it clashes
  # with. A collision is a hard config error rather than a precedence rule —
  # silently preferring either side would make `site.data.<key>` depend on
  # network state. Collisions are checked for every entry before the first
  # fetch so the error never costs a network round-trip.
  private def load_remote_data(site : Models::Site, config : Models::Config, root : DataTreeNode,
                               serve_mode : Bool = false)
    entries = config.data_remote
    return if entries.empty?

    entries.each do |entry|
      next unless node = root.children[entry.key]?
      disk_source = node.source_path || "data/#{entry.key}/"
      raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_CONFIG,
        message: "site.data.#{entry.key} has two sources: '#{disk_source}' on disk and [[data.remote]] \"#{entry.key}\" (#{RemoteData.sanitized_url(entry.url)}).",
        hint: "Rename the [[data.remote]] key or the data/ file — each site.data key must have exactly one source.",
      )
    end

    live_memo_keys = Set({String, String}).new if serve_mode
    digest = Digest::MD5.new
    entries.each do |entry|
      memo_key = {entry.key, RemoteData.request_digest(entry)}
      live_memo_keys.try(&.add(memo_key))
      result = serve_mode ? load_remote_entry_for_serve(entry, memo_key) : RemoteData.load(entry)
      Utils::DigestUtils.update_length_prefixed(digest, entry.key)
      if result
        site.data[entry.key] = result.value
        Utils::DigestUtils.update_length_prefixed(digest, result.body)
      else
        # warn-and-skip left the key unset: fold the absence too, so a
        # payload that disappears invalidates cached pages the same way an
        # edit does.
        Utils::DigestUtils.update_length_prefixed(digest, "<skipped>")
      end
    end
    # Drop payloads for entries the user has since edited or deleted — a long
    # serve session must not accumulate every url it ever pointed at.
    live_memo_keys.try { |live| @remote_data_memo.select! { |k, _| live.includes?(k) } }
    @remote_data_digest = digest.final.hexstring
  end

  # Serve-only wrapper around `RemoteData.load`, tuned for the dev loop
  # rather than for a deployable build:
  #
  # - An entry with no TTL is fetched ONCE per session. Without a `cache`
  #   duration `hwaro build` refetches every time, which is right for a
  #   one-shot build and wrong for a server that rebuilds on every save.
  # - An entry with a TTL reuses the memo while the TTL is fresh, so the
  #   session honors the configured freshness without re-reading the disk
  #   cache each rebuild.
  # - A refetch FAILURE with a memo in hand warns and reuses it, whatever
  #   `on_error` says. `on_error` is a policy for a build that has to be
  #   correct or fail; a serve session that already has the payload should
  #   keep the editor working when the wifi drops, not stop rebuilding.
  private def load_remote_entry_for_serve(entry : Models::RemoteDataConfig,
                                          memo_key : {String, String}) : RemoteData::Result?
    # Before the memo is even consulted: an unresolved `${VAR}` is a config
    # error, and no cached payload makes it not one.
    RemoteData.require_resolved_env_vars!(entry)

    memoed = @remote_data_memo[memo_key]?
    if memoed
      ttl = entry.cache_ttl
      if ttl.nil? || (Time.utc - memoed[1]) < ttl
        Logger.debug "Remote data site.data.#{entry.key}: reusing this serve session's payload; skipping fetch"
        return memoed[0]
      end
    end

    result = begin
      RemoteData.load(entry)
    rescue ex : Hwaro::HwaroError
      # Only a fetch/parse failure is softened. A config error (a disk/remote
      # key collision, an unresolved variable) still fails the rebuild.
      raise ex unless memoed && ex.code == Hwaro::Errors::HWARO_E_NETWORK
      Logger.warn "Remote data site.data.#{entry.key} (#{RemoteData.sanitized_url(entry.url)}): #{ex.message} — reusing this serve session's last payload so the rebuild can finish."
      return memoed[0]
    end

    # nil means the fetch failed under on_error = "warn-and-skip", which has
    # already warned; the memo is still the better answer for a dev loop.
    return memoed.try(&.[0]) unless result

    @remote_data_memo[memo_key] = {result, Time.utc}
    result
  end
end
