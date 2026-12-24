# Deployer — target/source resolution, refusals, warnings and confirmation.
#
# Reopens `Services::Deployer`; deployer.cr keeps the result records, the
# three entry points (plan / run / deploy_structured) and per-target
# dispatch. Parts only reopen the class: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    class Deployer
      # Resolve the deploy source directory from options/config (expanded).
      private def resolve_source_dir(source : String) : String
        # A blank path expands to the working directory: an unset
        # `${DEPLOY_SRC:-}` would publish the project itself.
        if source.blank?
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "The deploy source directory is empty.",
            hint: "Set [deployment] source_dir (or pass '--source DIR') to the built site; use \".\" to deploy the project directory itself.",
          )
        end
        expand_local_path(source)
      end

      # Expand a user-supplied local path. `home: true` matters: `path =
      # "~/public"` is the shape Hugo/Jekyll users reach for first, and
      # plain `File.expand_path` left the tilde literal, quietly creating a
      # directory named `~` inside the project instead of deploying home.
      private def expand_local_path(path : String) : String
        File.expand_path(path, home: true)
      end

      # Resolve which deploy target names to act on: explicit CLI targets, then
      # the configured default target, then the first configured target.
      # Duplicate CLI names are collapsed so `hwaro deploy prod prod` doesn't
      # deploy (and report) the same target twice.
      private def resolve_target_names(options, deployment) : Array(String)
        if options.targets.present?
          options.targets.uniq
        elsif default_target = deployment.target
          [default_target]
        elsif deployment.targets.size > 0
          [deployment.targets.first.name]
        else
          [] of String
        end
      end

      # Map target names to configured targets; unknown names raise
      # HWARO_E_USAGE with the configured-target list in the hint. Shared by
      # `#run` and `#plan` so dry-run and real deploys fail identically.
      private def resolve_targets!(
        target_names : Array(String),
        deployment : Models::DeploymentConfig,
      ) : Array(Models::DeploymentTarget)
        target_names.map do |name|
          target = deployment.target_named(name)
          unless target
            available = deployment.targets.map(&.name).join(", ")
            hint = if available.empty?
                     "No targets are configured. Add '[[deployment.targets]]' to config.toml."
                   else
                     "Configured targets: #{available}."
                   end
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_USAGE,
              message: "Unknown deploy target: #{name}",
              hint: hint,
            )
          end
          target
        end
      end

      private def raise_missing_url!(target : Models::DeploymentTarget) : NoReturn
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: "Target '#{target.name}' is missing 'url' (or 'path' / 'command').",
          hint: "Set one of:\n" \
                "  path    = \"/abs/local/dir\"   # copy to a local directory\n" \
                "  url     = \"file:///abs/dir\"  # same, file:// scheme\n" \
                "  url     = \"s3://bucket\"      # auto-runs `aws s3 sync …`\n" \
                "  url     = \"gs://bucket\"      # auto-runs `gsutil rsync …`\n" \
                "  url     = \"az://container\"   # auto-runs `az storage blob sync …`\n" \
                "  command = \"rsync … {source} user@host:/var/www/\"  # arbitrary shell command",
        )
      end

      private def raise_unsupported_scheme!(target : Models::DeploymentTarget, url : String) : NoReturn
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: "Unsupported deploy target URL scheme for '#{target.name}': #{Utils::TextUtils.hide_userinfo(url)}",
          hint: "Set 'command' for this target to use external tools (rsync/aws/gsutil/etc). " \
                "Example: command = \"aws s3 sync {source}/ {url} --delete\"",
        )
      end

      # Refuse overlapping source/destination. Symlinks are resolved first so
      # a destination that is a symlink back into the source tree still trips
      # the refusal (a lexical-only comparison would let a strip_index_html
      # target mutate or delete the source).
      private def check_overlap!(source_dir : String, dest_dir : String)
        src = Hwaro::Utils::PathUtils.resolved_real_path(source_dir)
        dst = Hwaro::Utils::PathUtils.resolved_real_path(dest_dir)
        if nested_path?(src, dst) || nested_path?(dst, src)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Refusing to deploy: source and destination overlap.",
            hint: "source: #{source_dir} / dest: #{dest_dir}",
          )
        end
      end

      # Enforce the delete safety cap. Any negative value disables the cap —
      # previously only exactly -1 did, so `--max-deletes -3` refused every
      # deploy with "Refusing to delete 0 files".
      private def check_max_deletes!(count : Int32, effective : EffectiveOptions)
        return if effective.max_deletes < 0
        return if count <= effective.max_deletes
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_USAGE,
          message: "Refusing to delete #{count} files (max_deletes: #{effective.max_deletes}).",
          hint: "Set deployment.max_deletes = -1 (or pass --max-deletes -1) to disable the limit.",
        )
      end

      # `include` / `exclude` / `strip_index_html` are applied by the built-in
      # file sync (`#build_desired_map`), which only runs for local `file://`
      # and `path` destinations. Command-driven targets — an explicit
      # `command`, or the auto-generated `aws s3 sync` / `gsutil rsync` /
      # `az storage blob sync` for `s3://`, `gs://`, `az://` — hand the whole
      # source tree to an external tool, so those keys have no effect there.
      # Silently dropping them uploaded files the author had explicitly
      # excluded; warn instead (same contract as `#warn_unapplied_matchers`).
      private def warn_unapplied_target_options(target : Models::DeploymentTarget)
        unapplied = [] of String
        unapplied << "include" if target.include
        unapplied << "exclude" if target.exclude
        unapplied << "strip_index_html" if target.strip_index_html
        return if unapplied.empty?

        Logger.warn "deployment target '#{target.name}': #{unapplied.join("/")} #{unapplied.size == 1 ? "is" : "are"} not applied to command-based targets (s3/gs/az/command) — express the filtering in the deploy command itself."
      end

      # Raise HWARO_E_CONFIG when the deploy source directory doesn't exist,
      # or when it is dev-server output (issue #756). The single choke point
      # for all three deploy paths (run / plan / deploy_structured), so
      # `--dry-run` and `--json` refuse exactly like a real deploy.
      private def require_source_dir!(source_dir : String)
        unless Dir.exists?(source_dir)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Source directory not found: #{source_dir}",
            hint: "Run 'hwaro build' first, or pass '--source DIR'.",
          )
        end

        # No override flag on purpose: pages under a dev marker carry the dev
        # server's base_url in every link, so deploying them is never what the
        # user wants. Deleting the marker by hand is the deliberate-enough
        # escape hatch.
        if Utils::DevMarker.present?(source_dir)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Refusing to deploy #{source_dir}: it is `hwaro serve` output (#{Utils::DevMarker::FILENAME} marker present), with dev URLs baked into its pages.",
            hint: "Run 'hwaro build' and deploy its output instead. If you are certain, delete #{File.join(source_dir, Utils::DevMarker::FILENAME)} to proceed.",
          )
        end
      end

      # An empty source is "the site was never built" (or was cleaned), and
      # every delete-capable backend would wipe the destination from it: the
      # built-in sync deletes every stale file, and the auto-generated
      # `aws s3 sync --delete` / `gsutil rsync -d` empty the bucket.
      #
      # Applied per target rather than once per run: a hand-written `command`
      # that never interpolates `{source}` (`netlify deploy --dir=dist`)
      # doesn't read the source at all, and failing it here would block a
      # perfectly valid deploy. `--force` is the documented way to clear a
      # destination deliberately.
      private def require_non_empty_source!(source_dir : String, effective : EffectiveOptions, *, command_target : Bool = false)
        return if effective.force
        empty = Dir.empty?(source_dir)
        unless empty
          # External sync tools can delete objects even when the source
          # contains directories, if there are no site files under them.
          # A local sync already checks its selected files before deleting.
          return unless command_target
          return if any_project_file?(source_dir, skipped: [] of String) { |file| !ignored_file?(relative_to(file, source_dir)) }
        end
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: "Source directory #{empty ? "is empty" : "contains no deployable files"}: #{source_dir}",
          hint: "Run 'hwaro build' first, or pass '--source DIR' pointing at the built site. " \
                "Pass --force to deploy from it anyway.",
        )
      end

      # Clear any symlink standing between `dest_dir` and `dest_rel` — the
      # leaf itself and every intermediate directory segment. Copying through
      # a destination symlink writes *outside* the deploy root (a link at
      # `out/index.html` silently overwrote whatever it pointed at). Removing
      # the link and materialising a real file/directory in its place is what
      # `rsync` does by default, and keeps every write inside the destination.
      private def unlink_destination_symlinks!(dest_dir : String, dest_rel : String) : Nil
        parts = dest_rel.split('/')
        current = dest_dir
        parts.each do |part|
          next if part.empty?
          current = File.join(current, part)
          next unless symlink?(current)
          begin
            File.delete(current)
          rescue ex : File::Error | IO::Error
            # Swallowing this would hand the path straight to `FileUtils.cp`,
            # which follows the surviving link and writes outside the deploy
            # root — the exact failure this method exists to prevent. Fail
            # loudly instead.
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_IO,
              message: "Cannot replace symlink at destination: #{current} (#{ex.message})",
              hint: "Remove #{current} manually; deploying through it would write outside #{dest_dir}.",
            )
          end
        end
      end

      # Refuse a sync that would delete everything at the destination because
      # the source selected nothing. This is almost always `hwaro deploy`
      # before `hwaro build`, or an `include`/`exclude` typo — and the delete
      # cap (256 by default) is high enough to lose a small site silently.
      # `--force` is the documented escape hatch for deliberately clearing a
      # destination.
      private def check_empty_selection!(
        desired : Hash(String, String),
        to_delete : Array(String),
        target : Models::DeploymentTarget,
        effective : EffectiveOptions,
      )
        return unless desired.empty?
        return if to_delete.empty?
        return if effective.force

        filtered = target.include || target.exclude
        hint = if filtered
                 "Check 'include'/'exclude' for target '#{target.name}' — they matched no files. " \
                 "Pass --force to clear the destination anyway."
               else
                 "Run 'hwaro build' first, or pass '--source DIR'. " \
                 "Pass --force to clear the destination anyway."
               end

        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_USAGE,
          message: "Refusing to delete #{to_delete.size} files: target '#{target.name}' selected no files to deploy.",
          hint: hint,
        )
      end

      # Duplicate `name =` entries are a copy/paste slip: `target_named`
      # returns the first match, so every later definition is dead config
      # that looks live in `--list-targets`.
      private def warn_duplicate_targets(deployment : Models::DeploymentConfig)
        duplicates = deployment.targets.map(&.name).tally.select { |_, count| count > 1 }.keys
        return if duplicates.empty?
        Logger.warn "deployment.targets: duplicate target name(s) #{duplicates.sort!.join(", ")} — only the first definition of each is used."
      end

      # `deployment.workers` is parsed for forward compatibility but the
      # built-in sync copies serially and command targets manage their own
      # concurrency, so the value has no effect. Say so instead of letting a
      # tuned number look applied.
      private def warn_unapplied_workers(deployment : Models::DeploymentConfig)
        return if deployment.workers == Models::DeploymentConfig::DEFAULT_WORKERS
        Logger.warn "deployment.workers = #{deployment.workers} is not applied — hwaro's built-in sync copies serially, and command targets (s3/gs/az/command) manage their own concurrency."
      end

      # Raise HWARO_E_CONFIG when no deployment targets are configured.
      private def require_target_names!(target_names : Array(String))
        return unless target_names.empty?
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: "No deployment targets configured.",
          hint: "Add a target to config.toml (see 'hwaro deploy --help' for the destination types), for example:\n\n" \
                "  [[deployment.targets]]\n  name = \"pages\"\n  type = \"github-pages\"\n  build = true",
        )
      end

      private def validate_target_globs!(target : Models::DeploymentTarget) : Nil
        filters = { {"include", target.include}, {"exclude", target.exclude} }
        filters.each do |key, pattern|
          next unless pattern
          if reason = Utils::PathUtils.glob_syntax_error(pattern)
            raise_invalid_target_glob!(target, key, pattern, reason)
          end
        end
      end

      private def raise_invalid_target_glob!(target : Models::DeploymentTarget, key : String, pattern : String, reason : String) : NoReturn
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: "Invalid #{key} glob for deploy target '#{target.name}': #{pattern.inspect} (#{reason}).",
          hint: "Correct '#{key}' before deploying to this target.",
        )
      end

      private def validate_strip_index_html_for_filesystem(target : Models::DeploymentTarget, dest_paths : Array(String)) : Nil
        return unless target.strip_index_html
        # A conflict is a path that is BOTH a file and a directory prefix of
        # another path. The previous `dest_paths.any?(&.starts_with?)` made this
        # O(n^2) (millions of comparisons on a large site). Instead, for each
        # path walk its ancestor prefixes and check membership in a Set — the
        # same O(n) technique validate_destination_paths uses.
        dest_set = dest_paths.to_set
        dest_paths.each do |path|
          next if path.empty?
          parts = path.split('/')
          next if parts.size <= 1
          prefix = ""
          parts[0...-1].each do |part|
            prefix = prefix.empty? ? part : "#{prefix}/#{part}"
            if dest_set.includes?(prefix)
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_CONFIG,
                message: "stripIndexHTML cannot be used with file:// deployments when both '#{prefix}' and '#{prefix}/...' exist.",
                hint: "Disable stripIndexHTML for target '#{target.name}', or deploy via an object store.",
              )
            end
          end
        end
      end

      # Check that every desired path can be written under `dest_dir`, and
      # return the stale destination entries that have to be removed before
      # the copy pass can write it. A real directory where a file belongs, or
      # a real file where a directory belongs, is only an obstacle when the
      # sync would delete it anyway — the shape toggling `strip_index_html`
      # leaves behind (`foo/index.html` ↔ `foo`). Anything else the sync must
      # not touch (a path outside include/exclude, a dot-directory, a `.git`
      # entry) still refuses the deploy before a single byte is written.
      private def validate_destination_paths(dest_dir : String, dest_paths : Array(String), delete_set : Set(String)) : Array(String)
        dest_set = dest_paths.to_set
        clear_first = Set(String).new

        dest_paths.each do |rel|
          next if rel.empty?
          parts = rel.split('/')
          if parts.size > 1
            prefix = ""
            parts[0...-1].each do |part|
              prefix = prefix.empty? ? part : "#{prefix}/#{part}"
              if dest_set.includes?(prefix)
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_IO,
                  message: "Filesystem deploy conflict: both file '#{prefix}' and path '#{rel}' exist.",
                  hint: "Remove one or the other before deploying.",
                )
              end
            end
          end

          # Parents first, with lstat: a symlink standing where a directory
          # belongs is replaced by the copy pass (`unlink_destination_symlinks!`),
          # so it is no conflict — and nothing behind it may be inspected or
          # cleared, or the deploy would delete through the link.
          current = dest_dir
          current_rel = ""
          behind_link = false
          blocked_by_file = false
          parts[0...-1].each do |part|
            current = File.join(current, part)
            current_rel = current_rel.empty? ? part : "#{current_rel}/#{part}"
            info = begin
              File.info?(current, follow_symlinks: false)
            rescue File::Error | IO::Error
              nil
            end
            break unless info
            if info.symlink?
              behind_link = true
              break
            end
            if info.file?
              unless delete_set.includes?(current_rel)
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_IO,
                  message: "Destination path is a file but needs a directory: #{current}",
                  hint: "Remove the existing file at #{current} or rename the source.",
                )
              end
              clear_first << current_rel
              blocked_by_file = true
              # Nothing exists below a file, so the deeper components cannot
              # conflict.
              break
            end
          end
          next if behind_link || blocked_by_file

          full_path = File.join(dest_dir, rel)
          # A *symlink* to a directory is replaced with a real file by the
          # copy pass, so only a real directory can be a conflict here.
          leaf = begin
            File.info?(full_path, follow_symlinks: false)
          rescue File::Error | IO::Error
            nil
          end
          if leaf && leaf.directory?
            unless stale_tree?(full_path, rel, delete_set)
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_IO,
                message: "Destination path is a directory but needs a file: #{rel}",
                hint: "Remove the existing directory at #{full_path} or rename the source file.",
              )
            end
            clear_first << rel
          end
        end

        clear_first.to_a.sort!
      end

      # True when everything under the real directory `dir` is something the
      # sync deletes anyway (or Finder litter it ignores), so the directory
      # can be removed to make room for a file of the same name. lstat
      # throughout: a link inside is judged as the link, never followed.
      private def stale_tree?(dir : String, rel : String, delete_set : Set(String)) : Bool
        Dir.children(dir).all? do |entry|
          full = File.join(dir, entry)
          child_rel = "#{rel}/#{entry}"
          info = File.info?(full, follow_symlinks: false)
          next false unless info
          if info.directory?
            # Dot-directories are never walked (or pruned) by the sync, so
            # nothing under one is known to be stale — keep them, and refuse.
            !entry.starts_with?(".") && stale_tree?(full, child_rel, delete_set)
          else
            entry == ".DS_Store" || delete_set.includes?(child_rel)
          end
        end
      end

      # A missing destination is valid only if mkdir_p can create its path.
      # Check each missing component so the dry-run and write paths agree.
      private def require_directory_destination!(target : Models::DeploymentTarget, dest_dir : String) : Nil
        current = Path[dest_dir]
        until Dir.exists?(current)
          # lstat identifies dangling links as blockers too. A symlink to a
          # working directory has already passed Dir.exists?.
          if File.info?(current, follow_symlinks: false)
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_IO,
              message: "Deploy destination component for target '#{target.name}' is not a directory: #{current}",
              hint: "Choose a different destination or remove the entry at #{current}.",
            )
          end
          parent = current.parent
          break if parent == current
          current = parent
        end
      end

      # Filesystem failures during a local-directory sync (an unreadable
      # directory, a read-only destination file, a full disk) are I/O
      # problems, not defects: classify them so the plain CLI prints a coded
      # error and `deploy --json` stops reporting them as HWARO_E_INTERNAL.
      private def classify_io_errors(target : Models::DeploymentTarget, &)
        yield
      rescue ex : File::Error | IO::Error
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Deploy to target '#{target.name}' failed: #{ex.message}",
          hint: "Check that the source is readable and the destination is writable.",
        )
      end

      private def confirm?(prompt : String) : Bool
        # `--json` promises a single machine-readable document on stdout;
        # a prompt written there corrupts it even on a TTY, so JSON mode is
        # treated as non-interactive and fails loudly instead.
        if !CLI::Prompt.interactive? || CLI::Runner.json_mode?
          # Note: `--force` does NOT bypass an explicit `--confirm` — it only
          # skips the automatic confirmation added for dangerous shell
          # commands. The old hint claimed otherwise and sent script authors
          # down a dead end.
          reason = CLI::Runner.json_mode? ? "--json output must stay machine-readable" : "stdin is not a TTY"
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Cannot prompt for confirmation: #{reason}.",
            hint: "Drop --confirm (or confirm = true in config.toml) for non-interactive deploys. " \
                  "If this prompt came from a deploy command with shell metacharacters, --force skips that check.",
          )
        end
        CLI::Prompt.confirm?(prompt, default: false) == true
      end
    end
  end
end
