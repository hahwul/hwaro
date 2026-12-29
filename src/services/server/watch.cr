# Dev server — file watcher (mtime/digest scanning, debouncing, change classification).
#
# Split out of server.cr, which keeps the require order, the Server ivars
# and the boot sequence. Parts only define or reopen types: no requires, no
# load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    class Server
      # Snapshot the watcher baseline. Called by run_with_options BEFORE the
      # initial build so files edited while it runs still diff as changed.
      private def capture_watch_baseline
        @watch_baseline = scan_mtimes
      end

      # The mtime snapshot the watch loop starts from: the pre-build baseline
      # when one was captured (consumed here — it is only valid once), a
      # fresh scan otherwise.
      private def initial_watch_mtimes : Hash(String, FileStamp)
        baseline = @watch_baseline
        @watch_baseline = nil
        baseline || scan_mtimes
      end

      private def watch_for_changes(build_options : Config::Options::BuildOptions, *, wake_on_save : Bool = false)
        # Watched roots are shown in the serve receipt's "watch" row.
        last_mtimes = initial_watch_mtimes
        spare = nil
        signal = WatchSignal.open?(last_mtimes.each_key, POLL_INTERVAL) if wake_on_save

        loop do
          # A directory notification is just a hint to scan earlier. Even
          # if a watch goes stale or the event queue overflows, the timeout
          # still runs the same full scan, diff and debounce as polling.
          if signal
            begin
              # Coalesce wakeups from bursts of writes to ignored files.
              sleep 25.milliseconds if signal.wait
            rescue IO::Error
              signal.close
              signal = nil
            end
          else
            sleep POLL_INTERVAL
          end

          # The scan/diff/debounce steps run outside the build rescue below;
          # an exception there (filesystem churn, permission flips, …) would
          # otherwise kill this fiber and silently stop rebuilds for the rest
          # of the serve session while the HTTP server keeps running.
          begin
            current_mtimes = scan_mtimes(last_mtimes, spare)
            next if current_mtimes.same?(last_mtimes)
            if current_mtimes == last_mtimes
              # A directory can change order without changing any stamps.
              # Follow its new order so the next poll can reuse this hash.
              spare, last_mtimes = last_mtimes, current_mtimes
              next
            end

            changeset = detect_changes(last_mtimes, current_mtimes)
            unless changeset.empty?
              changeset, current_mtimes = debounce_changes(changeset, last_mtimes, current_mtimes, signal.try(&.saved_path))
            end

            # Keep the baseline intact through the last debounce scan. Only
            # after a successful diff can the next poll reuse its buffers.
            # A failed scan retries from the same baseline.
            spare, last_mtimes = last_mtimes, current_mtimes
            next if changeset.empty?

            if wake_on_save && (!changeset.added_files.empty? || !changeset.removed_files.empty?)
              signal.try(&.close)
              signal = WatchSignal.open?(last_mtimes.each_key, POLL_INTERVAL)
            end

            begin
              # apply_changeset updates @rebuild_failed after successful
              # rebuilds and rebuilds that report failure via false.
              apply_changeset(changeset, build_options)
              build_options.preserve_output = true unless @rebuild_failed
            rescue ex
              # Surface the failure in both the terminal and the browser.
              @rebuild_failed = true
              Logger.error "[Watch] Build failed: #{truncate_build_error(ex.message || "")}"
              Logger.debug "[Watch] Backtrace: #{ex.backtrace?.try(&.first(5).join("\n    ")) || "unavailable"}"
              push_build_error(ex.message || "Build failed")
            end
          rescue ex
            Logger.error "[Watch] Watcher iteration failed: #{ex.message} (retrying)"
            Logger.debug "[Watch] Backtrace: #{ex.backtrace?.try(&.first(5).join("\n    ")) || "unavailable"}"
          end
        end
      ensure
        signal.try(&.close)
      end

      # Diff the settled scan against the pre-batch snapshot so temporary
      # files cancel out and a tracked file's final removal is preserved.
      private def debounce_changes(
        initial : ChangeSet,
        previous_mtimes : Hash(String, FileStamp),
        current_mtimes : Hash(String, FileStamp),
        saved_path : String? = nil,
      ) : {ChangeSet, Hash(String, FileStamp)}
        removed = initial.removed_files.to_set
        interval = first_debounce_interval(initial, current_mtimes, saved_path)
        settled_mtimes = debounce_mtimes(current_mtimes, removed, interval)
        return {initial, settled_mtimes} if settled_mtimes.same?(current_mtimes)

        # A file removed and re-created during the batch is an addition even
        # when the replacement preserves the old size and mtime.
        revived = removed.select { |path| previous_mtimes.has_key?(path) && settled_mtimes.has_key?(path) }
        unless revived.empty?
          previous_mtimes = previous_mtimes.dup
          revived.each { |path| previous_mtimes.delete(path) }
        end

        {detect_changes(previous_mtimes, settled_mtimes), settled_mtimes}
      end

      # Only shorten the first wait when the close/rename notification
      # agrees with the snapshot. A truncated file, another changed path
      # or a failed digest still gets the full quiet period.
      private def first_debounce_interval(changes : ChangeSet, stamps : Hash(String, FileStamp), saved_path : String?) : Time::Span
        return DEBOUNCE_INTERVAL unless saved_path && changes.content_incremental?
        return DEBOUNCE_INTERVAL unless changes.modified_content.size == 1 && changes.modified_content.first == saved_path
        return DEBOUNCE_INTERVAL unless changes.modified_static.empty? && changes.modified_content_files.empty?
        stamp = stamps[saved_path]?
        stamp && stamp.size > 0 && stamp.digest ? PAGE_SAVE_INTERVAL : DEBOUNCE_INTERVAL
      end

      # Always rescan the entire tree. Any further edit restores the
      # ordinary delay for the remainder of this batch.
      private def debounce_mtimes(current_mtimes : Hash(String, FileStamp), removed : Set(String), first_interval : Time::Span) : Hash(String, FileStamp)
        MAX_DEBOUNCE_ITERATIONS.times do |iteration|
          sleep(iteration == 0 ? first_interval : DEBOUNCE_INTERVAL)
          new_mtimes = scan_mtimes(current_mtimes)
          return current_mtimes if new_mtimes.same?(current_mtimes) || new_mtimes == current_mtimes
          current_mtimes.each_key { |path| removed << path unless new_mtimes.has_key?(path) }
          current_mtimes = new_mtimes
        end

        Logger.debug "[Watch] Debounce cap reached (#{MAX_DEBOUNCE_ITERATIONS} iterations). Checking final snapshot."
        current_mtimes
      end

      # Diff two mtime snapshots and return a categorised ChangeSet.
      private def detect_changes(
        old_mtimes : Hash(String, FileStamp),
        new_mtimes : Hash(String, FileStamp),
      ) : ChangeSet
        modified_content = [] of String
        modified_content_files = [] of String
        modified_templates = [] of String
        modified_static = [] of String
        modified_data = [] of String
        added_files = [] of String
        removed_files = [] of String
        config_changed = false
        config_files = [] of String
        # Explicit read sources, listed once per diff and only when an ignored
        # path shows up (see content_ignored?).
        read_sources = [] of Set(String)
        data_sources = @builder.load_data_sources
        og_sources = @builder.og_image_assets unless @extra_watch_roots.empty?
        hidden = ->(path : String) do
          if content_ignored?(path) && !colocated_asset_source?(path) && !lexers_path?(path)
            sources = read_sources.first? || explicit_read_sources.tap { |found| read_sources << found }
            !sources.includes?(path)
          else
            false
          end
        end

        # --- Files that exist in both snapshots but with different stamps ---
        new_mtimes.each do |path, new_stamp|
          old_stamp = old_mtimes[path]?
          next if old_stamp == new_stamp # unchanged (cheapest test first)
          next if hidden.call(path)
          if old_stamp
            render_dependency = new_stamp.explicit_only || linked_asset_watch_path?(path) || data_sources.includes?(path) ||
                                (!!og_sources.try(&.includes?(path)) && extra_watch_root?(path))
            if watched_config_file?(path)
              # A config stamp that moved only because OUR OWN last build
              # rewrote it byte-identically is the #760 config loop:
              # config_changed forces a full rebuild, the full rebuild
              # re-runs build.hooks.pre, the hook rewrites config.toml again,
              # forever. Drop it — but only when the stamp is exactly the one
              # that build left behind, so a developer's `touch config.toml`
              # (the documented force-a-full-rebuild escape hatch) still
              # rebuilds.
              next if built_config_rewrite?(path, new_stamp)
              config_changed = true
              config_files << path
            elsif identical_rewrite?(path, old_stamp, new_stamp, render_dependency)
              # A stamp that moved without a byte changing — the
              # #755 hook loop: reporting it would force a full rebuild,
              # which re-runs build.hooks.pre, which rewrites the file
              # again. Dropping it lets the changeset settle to empty.
              next
            elsif render_dependency
              # Rendered pages need new data or a regenerated OG image.
              modified_data << path
            else
              classify_modified(path, modified_content, modified_content_files, modified_templates, modified_static, modified_data)
            end
          elsif !new_stamp.explicit_only && (watched_root_path?(path) || watched_config_file?(path))
            # New file (exists now, didn't before)
            added_files << path
          elsif @builder.include_source_stale?(path, new_stamp.digest) ||
                Content::Processors::TemplateEngine.load_data_source_stale?(path, new_stamp.digest) ||
                @builder.sass_import_stale?(path, new_stamp.digest)
            # A newly learned source only counts as changed if it moved
            # after the build read it and before this first scan.
            modified_data << path
          end
        end

        # --- Files that existed before but are now gone ---
        old_mtimes.each do |path, old_stamp|
          # Forget explicit sources that the build stopped reading. A missing
          # source it still reads keeps a stamp and is handled above.
          next if new_mtimes.has_key?(path) || old_stamp.explicit_only || hidden.call(path)
          if linked_asset_watch_path?(path)
            # The fixed-root walk never published these inputs verbatim.
            # Rebuild their bundles without pruning a guessed static URL.
            modified_data << path
            next
          end
          removed_files << path if watched_root_path?(path) || watched_config_file?(path)
        end

        ChangeSet.new(
          modified_content: modified_content,
          modified_content_files: modified_content_files,
          modified_templates: modified_templates,
          modified_static: modified_static,
          modified_data: modified_data,
          added_files: added_files,
          removed_files: removed_files,
          config_changed: config_changed,
          config_files: config_files,
        )
      end

      # A `content/` path the last build's `[content] ignore` hides. The build
      # never discovers it, so editing, adding or removing it is no change —
      # unless another build input can read it. This covers `include_md`,
      # `include_code`, a literal `load_data()`, bundle entries, Sass
      # partials and custom lexer grammars. Transclusion resolves discovered
      # pages, so it cannot read an ignored file. The snapshots keep stamping
      # every path, so editing the patterns does not look like a burst of
      # additions or removals.
      private def content_ignored?(path : String) : Bool
        return false unless path.starts_with?("content/")
        !!@builder.config.try(&.content_files.ignored?(path.lchop("content/")))
      end

      # Project-relative files the last build read by name.
      private def explicit_read_sources : Set(String)
        sources = @builder.load_data_sources
        @builder.include_sources.each { |path| sources << Path.posix(path).normalize.to_s }
        sources
      end

      private def colocated_asset_source?(path : String) : Bool
        return false unless path.starts_with?("content/") || path.starts_with?("templates/")
        # Sass imports can reach these paths even when they were not
        # listed as bundle entries or were ignored by content discovery.
        @builder.config.try(&.sass_source?(path)) || @builder.asset_bundle_source?(path)
      end

      # Put a modified path into the right bucket.
      #
      # Non-Markdown files under `content/` (images, PDFs, anything copied via
      # `[content.files] allow_extensions`) used to land in `content` and then
      # get silently dropped by `run_incremental` because they have no `Page`
      # entry. They now go into their own bucket and are republished verbatim.
      #
      # "Markdown" is decided by `Phases::ReadContent::PAGE_EXTENSIONS` — the
      # build's own definition of a page source — rather than a local `.md`
      # test. A `.markdown` page used to fail that test and land in the
      # content-asset bucket, whose republish path then dropped it (a page
      # extension is never in `[content.files] allow_extensions`), so editing
      # one during serve rebuilt nothing at all: the watcher printed "changed
      # content/post.markdown" and the served HTML stayed at the pre-edit
      # bytes for the rest of the session.
      private def markdown_source?(path : String) : Bool
        Core::Build::Phases::ReadContent::PAGE_EXTENSIONS.includes?(Path[path].extension.downcase)
      end

      private def classify_modified(
        path : String,
        content : Array(String),
        content_files : Array(String),
        templates : Array(String),
        static : Array(String),
        data : Array(String),
      )
        if lexers_path?(path)
          data << path
        elsif content_ignored?(path)
          # An ignored file gets here only when the build reads it by name.
          # Like an include source outside the roots, it takes a full rebuild.
          data << path
        elsif path.starts_with?("content/")
          if markdown_source?(path)
            content << path
          else
            content_files << path
          end
        elsif path.starts_with?("templates/")
          templates << path
        elsif path.starts_with?("static/")
          static << path
        elsif path.starts_with?("data/") || path.starts_with?("i18n/")
          data << path
        elsif !watched_root_path?(path)
          # A file outside every root that an include call or a transclusion
          # read (see scan_mtimes). The data bucket's full rebuild re-renders
          # the pages that include it.
          data << path
        elsif extra_watch_root?(path)
          # An `[assets] source_dir` outside static/. The static bucket is the
          # right home: its strategy is the one that reruns the Sass and
          # asset-bundle pipelines, which is the only way these files reach the
          # output. `copy_static` keeps the verbatim copy scoped to `static/`,
          # so nothing here is published 1:1.
          static << path
        end
      end

      # A directory component named index.md is where copy mode would have
      # written a page's Markdown. Publishing a file underneath it has to
      # replace that file with a directory.
      private def copied_markdown_source_directory?(path : String) : Bool
        parts = Path[path].parts
        return false if parts.size < 2
        parts[0..-2].any? { |part| part.compare("index.md", case_insensitive: true) == 0 }
      end

      # The strategy the watcher will actually run: the changeset's own choice,
      # escalated to a full rebuild when the cheap paths can't be trusted.
      #
      # - Missing output root: `rm -rf public` (or a stray `hwaro build -o …`)
      #   mid-session used to poison the next save — the incremental
      #   strategies only rewrite the pages that changed and never recreate
      #   the directory tree around them, so every page raised "No such file
      #   or directory" on its temp file and only the @rebuild_failed-forced
      #   rebuild on the save AFTER that recovered.
      # - Previous failure: the pages a failed rebuild left stale are not
      #   re-selected when the next event touches an unrelated file.
      # - A `[[content.generate]]` body template, or a partial it or an inline
      #   template spec includes: bodies render when the pages are generated, which only a full build
      #   does — the re-render strategies left generated pages on the old body.
      private def effective_strategy(changeset : ChangeSet, output_dir : String) : Symbol
        strategy = changeset.rebuild_strategy
        return strategy if strategy == :full

        # A reading view joins bodies from multiple pages in the Write phase.
        return :full if @builder.config.try { |config| !config.outputs.print_sections.empty? }

        # Routes, pagination and bundle outputs can claim copied source paths.
        # A new file published under that copy (static/blog/index.md/note.txt
        # while public/blog/index.md is still the copied source) has to take
        # the full build too: the cheap copy mkdirs through the file and fails.
        if (source = @builder.config.try(&.markdown_source)) && source.enabled && !source.repository_mode?
          return :full unless changeset.modified_content.empty? && changeset.modified_templates.empty?
          asset_changes = changeset.modified_static + changeset.modified_content_files
          return :full if asset_changes.any? { |path| copied_markdown_source_directory?(path) || @builder.asset_bundle_source?(path, output_component: "index.md") }
        end

        unless Dir.exists?(output_dir)
          Logger.info "  Output directory was missing — running a full rebuild to recover."
          return :full
        end

        if @rebuild_failed
          Logger.info "  Previous rebuild failed — running a full rebuild to recover."
          return :full
        end

        # A file an include call or a transclusion read, wherever it lives:
        # the cheap strategies re-render only the saved page itself, never
        # the pages that include it.
        changed_files = changeset.all_changed_files
        if @builder.include_source_changed?(changed_files)
          Logger.info "  An included file changed — running a full rebuild to re-render the pages that include it."
          return :full
        end

        # The template and content rebuilds do not run the Sass or bundle
        # hooks. Rebuild these assets alongside any pages affected by the edit.
        if changed_files.any? { |path| colocated_asset_source?(path) }
          Logger.info "  A Sass or bundle input under content/ or templates/ changed — running a full rebuild."
          return :full
        end

        if !changeset.modified_templates.empty? &&
           @builder.generate_body_template_changed?(changeset.modified_templates)
          Logger.info "  A template a [[content.generate]] rule renders changed — running a full rebuild to regenerate the pages."
          return :full
        end

        strategy
      end

      # Only these directories can be pruned. A directory named e.g.
      # posts.tmp can still contain publishable files.
      WATCHER_STATE_DIRS = {".git", ".obsidian", ".idea", ".vscode"}

      # Match editor backups, swaps and atomic-save probes on the raw name
      # from Dir.each_child. Byte comparisons work even for non-UTF-8 names.
      WATCHER_TEMP_SUFFIXES = {
        ".bak", "~", ".swp", ".swo", ".swx", ".DS_Store",
        ".tmp", ".crswap", "___jb_tmp___", "___jb_old___",
      }

      private def self.watcher_temp_file?(name : String) : Bool
        name == "4913" ||
          (name.starts_with?(".#") && name.bytesize > 2) ||
          (name.starts_with?('#') && name.ends_with?('#') && name.bytesize > 2) ||
          (name.starts_with?(".goutputstream-") && name.bytesize > ".goutputstream-".bytesize) ||
          WATCHER_TEMP_SUFFIXES.any? { |suffix| name.ends_with?(suffix) }
      end

      protected def self.watcher_ignored?(path : String, *, scanned_name : String? = nil, explicit : Bool = false) : Bool
        # `[build] write_stats` rewrites the project-root stats file on every
        # build; a Tailwind hook reads it. Watching it would make each
        # rebuild schedule the next one. Matched by full path only: a
        # same-named file under data/ or static/ is a real source.
        return true if path == Utils::HtmlStats::FILE || path == "./#{Utils::HtmlStats::FILE}"
        # The build already read this dependency by name. Its suffix does
        # not make it disposable, even when the recursive scan skips it.
        return false if explicit
        # The walk has already filtered the parent directories.
        return watcher_temp_file?(scanned_name) if scanned_name
        watcher_temp_file?(File.basename(path)) || watcher_state_dir?(File.dirname(path))
      end

      protected def self.watcher_state_dir?(dir : String) : Bool
        Path[dir].parts.any? { |part| WATCHER_STATE_DIRS.includes?(part) }
      end

      # The config as the initial build will read it, or nil when it cannot be
      # loaded. Serve deliberately starts on a broken site, so every caller
      # here treats "no config" as "nothing extra to watch" rather than an
      # error — the Builder reports the real failure on the initial build.
      private def load_config_or_nil(env : String?) : Models::Config?
        Logger.muted { Hwaro::Models::Config.load(env: env) }
      rescue Hwaro::HwaroError
        nil
      end

      # Watch roots the fixed WATCH_ROOTS don't already cover. Today that is
      # `[assets] source_dir` when a project keeps its bundle sources outside
      # `static/` (see @extra_watch_roots).
      #
      # Deliberately narrow — every rejection below leaves the pre-fix
      # behaviour (that directory simply isn't watched), never something
      # worse:
      # - the project root (`.`, ""): scanning it would sweep the build
      #   output, `.git` and every dependency directory every 500ms;
      # - an absolute path outside the project: `source_dir = "/"` would
      #   put a full-filesystem scan on the poll loop;
      # - a path escaping the project, for the same reason;
      # - the build output directory, in either direction: the watcher would
      #   re-stat the whole generated tree every poll and re-classify the
      #   build's own writes as source changes;
      # - anything a fixed root already covers, which would stamp the same
      #   files twice per scan.
      #
      # `[highlight] lexers_dir` is resolved the same way: grammar files feed
      # every highlighted page, so their edits take the data bucket's full
      # rebuild (see lexers_path?).
      private def resolve_extra_watch_roots(config : Models::Config?, output_dir : String) : Array(String)
        roots = [] of String
        @linked_asset_watch_root = nil
        return roots unless config
        output = Path[output_dir].normalize.to_s
        add_asset_watch_root(roots, config.assets.source_dir, output) if config.assets.enabled
        config.highlight.lexers_dir.try { |dir| add_watch_root(roots, dir, output) }
        roots
      end

      private def add_asset_watch_root(roots : Array(String), source_dir : String, output : String) : Nil
        project = Dir.current
        absolute_output = File.expand_path(output, project)
        asset_output = Utils::PathUtils.relative_path(absolute_output, project) || output
        return if asset_output.empty?

        absolute_source = Path[source_dir].absolute?
        if absolute_source
          relative = Utils::PathUtils.relative_path(File.expand_path(source_dir, project), project).try(&.presence)
          return unless relative
          source_dir = relative
        end
        dir = Path[source_dir].normalize.to_s
        if separate_asset_watch_root?(dir)
          # Keep the configured path on rebuilds while the link or directory
          # is missing. The scan validates the target before reading it.
          @linked_asset_watch_root = {path: dir, output: absolute_output}
          roots << dir
        elsif !absolute_source || absolute_asset_watch_root(dir, project, absolute_output)
          add_watch_root(roots, dir, asset_output)
        end
      end

      private def separate_asset_watch_root?(dir : String) : Bool
        return false unless Server::WATCH_ROOTS.any? { |root| dir.starts_with?("#{root}/") }
        !watchable_root?(dir) || covered_through_directory_link?(dir)
      end

      # A fixed root can be opened by name, but its recursive walk never
      # descends through a directory link below it.
      private def covered_through_directory_link?(dir : String) : Bool
        return false unless root = Server::WATCH_ROOTS.find { |r| dir.starts_with?("#{r}/") }
        until dir == root
          return true if File.symlink?(dir)
          dir = File.dirname(dir)
        end
        false
      end

      private def linked_asset_watch_root(dir : String, output : String) : String?
        project = Dir.current
        return unless Utils::PathUtils.publishable_project_source?(dir, project)
        absolute_asset_watch_root(dir, project, output)
      end

      private def linked_asset_watch_path?(path : String) : Bool
        !!@linked_asset_watch_root.try { |root| path.starts_with?("#{root[:path]}/") }
      end

      private def absolute_asset_watch_root(source : String, project : String, output : String) : String?
        absolute_source = File.expand_path(source, project)
        return unless relative = Utils::PathUtils.relative_path(absolute_source, project).try(&.presence)

        # Validate the directories reached through any symlinks, then keep
        # the configured spelling so the watcher can match the bundle inputs.
        real_source = File.realpath(absolute_source)
        real_project = File.realpath(project)
        return unless Utils::PathUtils.relative_path(real_source, real_project).try(&.presence)
        real_output = Utils::PathUtils.resolved_real_path(output)
        return if Utils::PathUtils.within?(real_source, real_output) || Utils::PathUtils.within?(real_output, real_source)
        relative
      rescue File::Error | IO::Error
        nil
      end

      private def add_watch_root(roots : Array(String), dir : String, output : String) : Nil
        dir = Path[dir].normalize.to_s
        return if dir.empty? || dir == "." || Utils::PathUtils.escapes_parent?(dir)
        return if Utils::PathUtils.absolute?(dir)
        return if dir == output || dir.starts_with?("#{output}/") || output.starts_with?("#{dir}/")
        return if Server::WATCH_ROOTS.any? { |r| dir == r || dir.starts_with?("#{r}/") }
        roots << dir unless roots.includes?(dir)
      end

      # Is `path` a grammar file under `[highlight] lexers_dir`? Checked
      # before every other bucket, since the directory may sit under a fixed
      # root (`data/lexers`) or share an extra root with the assets sources.
      private def lexers_path?(path : String) : Bool
        return false unless path.ends_with?(".xml")
        return false unless highlight = (@builder.config || @startup_config).try(&.highlight)
        return false unless highlight.enabled && highlight.server? && (dir = highlight.lexers_dir)
        dir = Path[dir].normalize.to_s
        dir != "." && !File.basename(path).starts_with?('.') && File.dirname(path) == dir
      end

      # Is `path` under a fixed or config-resolved watch root?
      private def watched_root_path?(path : String) : Bool
        Server::WATCH_ROOTS.any? { |root| path.starts_with?("#{root}/") } || extra_watch_root?(path)
      end

      # Is `path` under one of the config-resolved extra roots?
      private def extra_watch_root?(path : String) : Bool
        @extra_watch_roots.any? { |root| path.starts_with?("#{root}/") }
      end

      # Is this watch root a directory we can actually walk?
      #
      # `Dir.exists?` answers `false` only for ENOENT/ENOTDIR — every other
      # stat failure raises. A root that is itself an unresolvable symlink
      # (a cycle, or a link whose target sits behind a directory we may not
      # traverse) therefore threw out of scan_mtimes and wedged the watcher
      # exactly as the per-file case below did. A root we cannot stat has
      # nothing watchable under it, so treat it like a missing one.
      private def watchable_root?(dir : String) : Bool
        Dir.exists?(dir)
      rescue ex : File::Error
        raise ex if Server.out_of_descriptors?(ex)
        Logger.debug "Skipping unwatchable directory #{dir}: #{ex.message}"
        false
      end

      # With no descriptor left every directory fails to open. Read as "nothing
      # there", that deleted the whole site from the snapshot and rebuilt it
      # empty; raised, the watch loop keeps the previous snapshot and retries.
      def self.out_of_descriptors?(ex : Exception) : Bool
        {% if flag?(:unix) %}
          ex.is_a?(SystemError) && ex.os_error.in?(Errno::EMFILE, Errno::ENFILE)
        {% else %}
          false
        {% end %}
      end

      # Keep just one directory open, even in deeply nested projects. Like
      # the build, follow a named watch root but never descend through a
      # directory symlink below it. Explicit dependencies are scanned separately.
      private def each_watch_file(root : String, linked_asset_root : Bool, snapshot : WatchSnapshot, & : String, File::Info, String? ->) : Nil
        return if Server.watcher_state_dir?(root)
        # A root (or an ancestor of a configured root) can be a link. Resolve
        # it once per poll so switching trees invalidates even identical stamps.
        resolved = File.realpath(root)
        root_target = resolved unless resolved == File.expand_path(root)
        pending = [root]
        while dir = pending.pop?
          begin
            # A queued directory could have been replaced by a link.
            next if dir != root && !File.info?(dir, follow_symlinks: false).try(&.directory?)
            snapshot.each_child(dir) do |name|
              file = snapshot.child_path(dir, name)
              begin
                info = File.info?(file, follow_symlinks: false)
                next unless info
                if info.directory?
                  pending << file unless WATCHER_STATE_DIRS.includes?(name)
                  next
                end
                next if Server.watcher_ignored?(file, scanned_name: name)
                if info.symlink?
                  # The build reads no file through a link that leaves the
                  # project or enters `.hwaro/`. Watching one that led to the
                  # serve output rebuilt the site without end. Templates and
                  # grammars are the site owner's own and are read through any.
                  next if root != "templates" && !lexers_path?(file) && !Utils::PathUtils.publishable_project_source?(file, Dir.current) &&
                          (linked_asset_root || !Utils::PathUtils.publishable_project_source?(file, resolved))
                  info = File.info?(file)
                  next unless info && info.file?
                  target = File.realpath(file)
                else
                  next unless info.file?
                  target = root_target.try { |base| base + file.byte_slice(root.bytesize..) }
                end
                yield file, info, target
              rescue ex : File::Error
                raise ex if Server.out_of_descriptors?(ex)
                # A dangling or cyclic link must not stop sibling scans.
                Logger.debug "Failed to read file info for #{file}: #{ex.message}"
              end
            end
          rescue ex : File::Error
            raise ex if Server.out_of_descriptors?(ex)
            Logger.debug "Skipping unwatchable directory #{dir}: #{ex.message}"
          end
        end
      rescue ex : File::Error
        raise ex if Server.out_of_descriptors?(ex)
        Logger.debug "Skipping unwatchable root #{root}: #{ex.message}"
      end

      # `prev` is the previous snapshot, used only to carry file digests
      # forward without re-reading files whose stamps are unchanged (see
      # watch_digest). Passing nil — the baseline scan, or a caller without a
      # previous snapshot — computes them fresh.
      MISSING_DEPENDENCY = FileStamp.new(Time::UNIX_EPOCH, -1_i64, nil, nil, explicit_only: true)

      private def scan_mtimes(prev : Hash(String, FileStamp)? = nil, spare : Hash(String, FileStamp)? = nil) : Hash(String, FileStamp)
        snapshot = WatchSnapshot.new(prev, spare)
        # Read before any stat, as Cache.stable_mtime? requires.
        now_ms = Time.utc.to_unix_ms
        dirs_to_watch = Server::WATCH_ROOTS + @extra_watch_roots
        data_sources = @builder.load_data_sources
        og_sources = @builder.og_image_assets

        dirs_to_watch.each do |dir|
          next unless watchable_root?(dir)
          linked_asset_root = @linked_asset_watch_root.try { |root| root if root[:path] == dir }
          if linked_asset_root
            next unless covered_through_directory_link?(dir) && linked_asset_watch_root(dir, linked_asset_root[:output])
          end
          each_watch_file(dir, !linked_asset_root.nil?, snapshot) do |file, info, target|
            render_dependency = linked_asset_watch_path?(file) || data_sources.includes?(file) ||
                                (og_sources.includes?(file) && extra_watch_root?(file))
            digest = watch_digest(file, info, snapshot.previous_stamp(file), now_ms, snapshot, target, render_dependency)
            snapshot[file] = FileStamp.new(info.modification_time, info.size.to_i64, digest, target)
          end
        end

        # A dependency can be absent from the walk even inside a watch
        # root, since the recursive walk skips directory symlinks.
        dependencies = data_sources.concat(og_sources).concat(@builder.include_sources).concat(@builder.sass_import_sources)
        project_root = File.realpath(Dir.current) unless dependencies.empty?
        output_dir : String? = nil
        dependencies.each do |path|
          # Only the current walk can say whether a dependency was covered.
          mtimes = snapshot.materialize
          next if mtimes.has_key?(path) || Server.watcher_ignored?(path, explicit: true)
          next if Utils::PathUtils.absolute?(path) || Utils::PathUtils.escapes_parent?(path)
          begin
            info = File.info?(path)
            target = File.realpath(path) if info && info.file?
            output_dir ||= @builder.context.try { |ctx| Utils::PathUtils.resolved_real_path(File.expand_path(ctx.options.output_dir)) }
            if info && target && project_root && Utils::PathUtils.publishable_project_path?(target, project_root) &&
               !(output_dir && Utils::PathUtils.within?(target, output_dir))
              digest = watch_digest(path, info, prev.try(&.[path]?), now_ms, snapshot, target, render_dependency: true)
              mtimes[path] = FileStamp.new(info.modification_time, info.size.to_i64, digest, target, explicit_only: true)
            elsif !watched_root_path?(path) || prev.try(&.[path]?).try(&.explicit_only)
              # Keep a missing dependency available for recovery. A path
              # previously found by the walk still reports a regular removal.
              mtimes[path] = MISSING_DEPENDENCY
            end
          rescue ex
            raise ex if Server.out_of_descriptors?(ex)
            Logger.debug "Failed to read file info for #{path}: #{ex.message}"
          end
        end

        # There are at most two config files. Hash their bytes each poll so
        # same-size edits with identical mtimes still force a rebuild.
        config_stamps.each { |path, stamp| snapshot[path] = stamp }

        mtimes = snapshot.finish
        @last_watch_scan_ms = now_ms
        mtimes
      end

      # config.toml plus the env overlay (`config.<env>.toml` under
      # --env / HWARO_ENV): the files whose edits force a full rebuild.
      private def watched_config_files : Array(String)
        files = ["config.toml"]
        @env_config_file.try { |ec| files << ec }
        files
      end

      private def watched_config_file?(path : String) : Bool
        path == "config.toml" || path == @env_config_file
      end

      # Stamp + content digest of the base config and active env overlay,
      # used by both the watcher and the hook-rewrite comparison.
      private def config_stamps : Hash(String, FileStamp)
        stamps = {} of String => FileStamp
        watched_config_files.each do |cfg|
          info = File.info?(cfg)
          next if info.nil? || !info.type.file?
          stamps[cfg] = FileStamp.new(info.modification_time, info.size.to_i64, file_digest(cfg), nil)
        rescue ex
          raise ex if Server.out_of_descriptors?(ex)
          Logger.debug "Failed to stamp #{cfg}: #{ex.message}"
        end
        stamps
      end

      private def note_config_rewrites(before : Hash(String, FileStamp))
        rewritten = {} of String => FileStamp
        config_stamps.each do |path, stamp|
          old = before[path]?
          next if old.nil? || old == stamp
          # Same size and same non-nil digest means the bytes the build read
          # are still the bytes on disk. A hook that genuinely changed the
          # config — or one whose file could not be hashed (nil digest) — is
          # NOT recorded, so the next poll reports it and the site rebuilds
          # with the new values.
          next unless old.size == stamp.size
          old_digest = old.digest
          next if old_digest.nil? || old_digest != stamp.digest
          rewritten[path] = stamp
        end
        @config_rewritten_by_build = rewritten
      end

      # True when `new_stamp` is precisely the stamp the last hook-running
      # build left on a config file it rewrote byte-identically — which makes
      # it a stamp whose BYTES that build already read (it loads the config
      # before running a single hook, and the entry exists only because the
      # bytes never moved after that). Nothing is owed a rebuild, so the
      # event is dropped even if the developer edited the config in between:
      # the build that followed the edit read it.
      #
      # Comparing the whole stamp preserves `touch config.toml` after the
      # build and detects changed bytes even when mtime and size match.
      private def built_config_rewrite?(path : String, new_stamp : FileStamp) : Bool
        @config_rewritten_by_build[path]? == new_stamp
      end

      # Keep digests for inputs that force a full rebuild when edited. That
      # rebuild re-runs build.hooks.pre, so a hook rewriting the same bytes
      # must not trigger another rebuild (#755). Ordinary content, templates
      # and static files usually have hook-free rebuild paths and stay
      # stamp-only outside their timestamp tick.
      private def digest_watched?(path : String) : Bool
        path.starts_with?("data/") || path.starts_with?("i18n/") ||
          colocated_asset_source?(path) || lexers_path?(path) ||
          # An include source outside the roots: it rides the data bucket's
          # full rebuild, so it needs the same byte-identical-rewrite guard.
          !(watched_root_path?(path) || watched_config_file?(path))
      end

      # The digest slot for a scanned file: nil for stamp-only buckets. The
      # previous scan's digest is carried forward when mtime, size, and
      # symlink target are unchanged, so steady-state polls never re-read
      # content. A read happens only on the poll that first sees a path or
      # sees its stamp move. That includes
      # size-only changes (the change decision doesn't need the digest then,
      # but the next byte-identical hook rewrite does need a fresh baseline
      # to compare against, and the read is amortized against the full
      # rebuild the size change is about to trigger anyway).
      #
      # Racy-git (#859): that assumption fails while the mtime is still
      # inside its timestamp tick — two same-size saves in one tick share a
      # stamp. Such a file is hashed on every scan, in every watched root, and once
      # more on the first scan after it settles, so the
      # second save shows up as a digest change. Afterwards the digest is
      # carried like any other, so a settled file is never read again.
      private def watch_digest(file : String, info : File::Info, old : FileStamp?, now_ms : Int64, snapshot : WatchSnapshot, target : String? = nil, render_dependency : Bool = false) : String?
        mtime_ms = info.modification_time.to_unix_ms
        racy_now = !Core::Build::Cache.stable_mtime?(mtime_ms, now_ms)
        same = old && old.mtime == info.modification_time && old.size == info.size.to_i64 && old.target == target
        last_scan = @last_watch_scan_ms
        if same && !racy_now && last_scan && Core::Build::Cache.stable_mtime?(mtime_ms, last_scan)
          digest = old.try(&.digest)
          return digest if digest || !render_dependency
        end
        return unless racy_now || same || render_dependency || digest_watched?(file)

        return if target && !Utils::PathUtils.publishable_project_path?(target, File.realpath(Dir.current))
        file_digest(target || file, snapshot)
      end

      # Streamed digest of a file's bytes, nil when it can't be read
      # (unreadable mid-rewrite, or vanished since the stat). Callers treat
      # nil as "no proof of identity", so an error always falls back to the
      # pre-digest behavior — rebuild — and never silently drops a change.
      private def file_digest(path : String, snapshot : WatchSnapshot? = nil) : String?
        Utils::FileSafe.digest_file(path, snapshot.try(&.checksum.start) || Digest::MD5.new)
      rescue ex
        raise ex if Server.out_of_descriptors?(ex)
        Logger.debug "Failed to hash #{path}: #{ex.message}"
        nil
      end

      # True only when a digest-watched stamp difference is provably
      # byte-identical: equal sizes (a size change is always a real change —
      # no digest consulted) and equal non-nil digests. A nil digest — a
      # hash-read failure — never matches, so the event is reported and the
      # full rebuild runs, exactly as before the digests existed.
      private def identical_rewrite?(path : String, old_stamp : FileStamp, new_stamp : FileStamp, render_dependency : Bool) : Bool
        return false unless render_dependency || digest_watched?(path)
        return false unless old_stamp.size == new_stamp.size && old_stamp.target == new_stamp.target &&
                            old_stamp.explicit_only == new_stamp.explicit_only

        old_digest = old_stamp.digest
        # A scan can start hashing an already watched file after the build
        # discovers that a template or OG image reads it. Learning its digest
        # alone leaves the file's modification time, size and target intact.
        if render_dependency && old_digest.nil? && new_stamp.digest
          return old_stamp.mtime == new_stamp.mtime
        end
        !old_digest.nil? && old_digest == new_stamp.digest
      end
    end
  end
end
