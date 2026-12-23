# Publish an exact snapshot to an existing remote Git branch.
module Hwaro
  module Services
    class Deployer
      private def plan_git_branch(
        target : Models::DeploymentTarget,
        pages : Models::GitBranchTarget,
        source_dir : String,
        build_dir : String?,
        effective : EffectiveOptions,
        deployment : Models::DeploymentConfig,
        *,
        check : Bool = false,
      ) : Array(PlannedOp)
        validate_pages_branch!(pages)
        url = pages_push_url(pages)
        warn_pages_matchers(target, pages, deployment)
        if check
          remote_alias, remote_env = pages_remote(url)
          require_remote_branch!(pages, remote_alias, remote_env)
        end
        marker = pages.github_pages? ? ", ensure .nojekyll," : ","
        publish = "Replace branch files#{marker} commit and push if changed"
        return build_publish_plan(target, build_dir, pages.destination, publish) if build_dir

        pages_files(source_dir, pages, effective)
        [PlannedOp.new(target.name, "publish", publish, source_dir, pages.destination)]
      end

      private def deploy_git_branch(
        target : Models::DeploymentTarget,
        pages : Models::GitBranchTarget,
        source_dir : String,
        build_dir : String?,
        effective : EffectiveOptions,
        deployment : Models::DeploymentConfig,
        counts : TargetCounts,
        *,
        structured : Bool = true,
      ) : Nil
        if effective.dry_run
          ops = plan_git_branch(target, pages, source_dir, build_dir, effective, deployment)
          unless structured
            ops.reject! { |op| op.action == "build" && (dest = op.destination) && !effective.planned_builds.add?(dest) }
            log_deploy_plan(target, ops)
          end
          return
        end

        validate_pages_branch!(pages)
        warn_pages_matchers(target, pages, deployment)
        url = pages_push_url(pages)
        if build_dir && (error = effective.build_error)
          raise error
        end
        if effective.confirm
          prompt = build_dir && !effective.built ? "Build and deploy '#{target.name}' to #{pages.destination}?" : "Deploy '#{target.name}' to #{pages.destination}?"
          unless confirm?(prompt)
            Logger.warn "Cancelled."
            return
          end
        end

        files = pages_files(source_dir, pages, effective) unless build_dir
        sign_commit, signing = pages_git(["config", "--bool", "--get", "commit.gpgSign"])
        unless sign_commit.success? || sign_commit.exit_code? == 1
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG, message: "Could not read Git's commit.gpgSign setting.")
        end

        remote_alias, remote_env = pages_remote(url)
        with_pages_checkout do |checkout|
          Logger.info "  Fetching #{pages.destination}"
          fetched, _ = pages_git(
            ["fetch", "--no-tags", "--no-recurse-submodules", "--no-auto-maintenance", "--refmap=", "--", remote_alias, pages.ref],
            chdir: checkout, env: remote_env,
          )
          unless fetched.success?
            require_remote_branch!(pages, remote_alias, remote_env)
            raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "Could not fetch #{pages.destination}.", hint: "Check Git credentials and repository access, then retry.")
          end
          parent = pages_git!(["rev-parse", "--verify", "FETCH_HEAD^{commit}"], "Could not read the fetched commit.", chdir: checkout).strip
          build_deploy_site(source_dir, effective) if build_dir
          files ||= pages_files(source_dir, pages, effective)
          tree = stage_pages_tree(checkout, source_dir, files, nojekyll: pages.github_pages?)
          changes = pages_git!(["diff-tree", "--no-commit-id", "-r", "--no-renames", "--name-status", "-z", parent, tree],
            "Could not compare the publishing trees.", chdir: checkout)

          if changes.empty?
            Logger.outcome("up to date", pages.destination)
            next
          end

          created = updated = deleted = 0
          changes.split('\0', remove_empty: true).each_slice(2) do |entry|
            case entry[0]
            when "A" then created += 1
            when "D" then deleted += 1
            else          updated += 1
            end
          end
          check_max_deletes!(deleted, effective)

          commit_args = ["commit-tree", tree, "-p", parent, "-m", "Deploy to #{pages.label}"]
          commit_args << "-S" if signing.strip == "true"
          commit = pages_git!(commit_args, "Could not create the #{pages.label} commit.",
            hint: "Check Git's author identity and commit signing configuration.", chdir: checkout).strip
          push_pages_commit(checkout, pages, remote_alias, remote_env, parent, commit)
          counts.created = created
          counts.updated = updated
          counts.deleted = deleted
          Logger.outcome("deployed", pages.destination)
        end
      end

      private def require_remote_branch!(pages : Models::GitBranchTarget, remote_alias : String, env : Hash(String, String?)) : Nil
        status, _ = pages_git(["ls-remote", "--exit-code", "--refs", "--", remote_alias, pages.ref], env: env)
        return if status.success?

        if status.exit_code? == 2
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG, message: "Publishing branch #{pages.destination} does not exist.",
            hint: "Create the publishing branch on the configured push remote and select it in #{pages.label}.",
          )
        end
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_NETWORK, message: "Could not reach the push remote for #{pages.destination}.",
          hint: "Check the remote push URL, Git credentials, and network access.",
        )
      end

      private def validate_pages_branch!(pages : Models::GitBranchTarget) : Nil
        branch = pages.branch
        if branch.starts_with?('-') || branch == "HEAD" || branch.includes?('\0') ||
           !pages_git(["check-ref-format", pages.ref])[0].success?
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Invalid #{pages.label} branch name: #{branch.inspect}.",
            hint: "Use the short name of the existing publishing branch, such as gh-pages or pages.",
          )
        end
      end

      private def pages_push_url(pages : Models::GitBranchTarget) : String
        output = pages_git!(["remote", "get-url", "--push", "--all", "--", pages.remote],
          "#{pages.label} remote #{Utils::TextUtils.hide_userinfo(pages.remote).inspect} is unavailable.", Hwaro::Errors::HWARO_E_CONFIG,
          "Run deploy from your site's Git repository and configure this Git remote.")
        urls = output.lines
        url = urls.first?
        if urls.size != 1 || url.nil? || url.blank?
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "#{pages.label} remote #{Utils::TextUtils.hide_userinfo(pages.remote).inspect} must have one non-empty push URL.",
            hint: "Use a dedicated remote for the publishing repository.",
          )
        end

        return url if Utils::PathUtils.absolute?(url) || url.matches?(/\A[^\/]+:/)

        # Relative filesystem remotes are relative to the source repository,
        # even though the fetch and push below run in another worktree.
        root = pages_git!(["rev-parse", "--show-toplevel"], "Could not find the source Git worktree.").chomp
        File.expand_path(url, root)
      end

      private def pages_remote(url : String) : {String, Hash(String, String?)}
        # An exact process-local alias fixes the resolved URL for both
        # directions without applying Git's URL rewrites a second time.
        remote_alias = "hwaro-pages-#{Random::Secure.hex(8)}:"
        count = ENV["GIT_CONFIG_COUNT"]?.try(&.to_i?) || 0
        env = {
          "GIT_CONFIG_COUNT"              => (count + 2).to_s,
          "GIT_CONFIG_KEY_#{count}"       => "url.#{url}.insteadOf",
          "GIT_CONFIG_VALUE_#{count}"     => remote_alias,
          "GIT_CONFIG_KEY_#{count + 1}"   => "url.#{url}.pushInsteadOf",
          "GIT_CONFIG_VALUE_#{count + 1}" => remote_alias,
        } of String => String?
        {remote_alias, env}
      end

      private def with_pages_checkout(&)
        temp = File.join(Dir.tempdir, "hwaro-pages-#{Random::Secure.hex(8)}")
        Dir.mkdir(temp, 0o700)
        begin
          checkout = File.join(temp, "publish")
          # Keep the index and FETCH_HEAD in a separate Git worktree while
          # reusing the repository's Git settings, credentials, and objects.
          # Never materialize files from the remote branch.
          pages_git!(["worktree", "add", "--detach", "--no-checkout", "--", checkout],
            "Could not prepare a temporary Git worktree.",
            hint: "Run deploy from a Git repository with a checked-out commit.")
          begin
            yield checkout
          ensure
            status, _ = pages_git(["worktree", "remove", "--force", "--", checkout])
            Logger.warn "Could not unregister the temporary Git worktree at #{checkout}." unless status.success?
          end
        ensure
          FileUtils.rm_rf(temp)
        end
      end

      private def pages_files(source_dir : String, pages : Models::GitBranchTarget, effective : EffectiveOptions) : Array(String)
        require_source_dir!(source_dir)
        root = File.realpath(source_dir)
        unless Utils::PathUtils.publishable_project_source?(root, Path[root].root.to_s)
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG, message: "Refusing to publish a protected source directory: #{source_dir}")
        end

        files = [] of String
        each_project_file(source_dir, follow_symlinks: false) do |path|
          next if File.symlink?(path) || ignored_file?(path) || !Utils::PathUtils.publishable_project_source?(path, source_dir)
          files << path
        end
        if files.empty? && !effective.force
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONFIG,
            message: "Source directory contains no deployable files: #{source_dir}",
            hint: "Build the site first, or point --source at the built site. Use --force to publish an empty site.",
          )
        end
        if pages.github_pages? && Dir.exists?(File.join(source_dir, ".nojekyll"))
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONFIG, message: "GitHub Pages requires .nojekyll to be a file.")
        end
        files
      end

      private def stage_pages_tree(checkout : String, source_dir : String, files : Array(String), *, nojekyll : Bool) : String
        index = IO::Memory.new
        marker = File.join(source_dir, ".nojekyll")
        if nojekyll && !files.includes?(marker)
          empty = pages_git!(["hash-object", "-w", "--stdin"], "Could not create .nojekyll.", chdir: checkout).strip
          index << "100644 " << empty << "\t.nojekyll\0"
        end

        # An empty worktree index drops all stale paths, including dotfiles.
        # Hash the output directly so Git ignore rules and clean filters
        # cannot omit or rewrite files that the build generated.
        files.each_slice(32) do |batch|
          hashes = pages_git!(["hash-object", "-w", "--no-filters", "--"] + batch, "Could not read files for the publishing branch.", chdir: checkout).lines
          batch.zip(hashes).each do |path, hash|
            mode = File::Info.executable?(path) ? "100755" : "100644"
            relative = Utils::PathUtils.relative_path(path, source_dir) ||
                       raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO, message: "Could not stage a path outside the source directory: #{path}")
            index << mode << ' ' << hash << '\t' << relative << '\0'
          end
        end
        index.rewind
        pages_git!(["update-index", "-z", "--index-info"], "Could not stage files for the publishing branch.", chdir: checkout, input: index)
        pages_git!(["write-tree"], "Could not write the publishing tree.", chdir: checkout).strip
      end

      private def push_pages_commit(checkout : String, pages : Models::GitBranchTarget, remote_alias : String,
                                    remote_env : Hash(String, String?), parent : String, commit : String) : Nil
        # The commit is a direct child of this exact tip. Require the old
        # object ID so deletion or rewind also fails without changing history.
        lease = "--force-with-lease=#{pages.ref}:#{parent}"
        refspec = "#{commit}:#{pages.ref}"
        status, output = pages_git(
          ["push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no", lease, "--", remote_alias, refspec],
          chdir: checkout, env: remote_env,
        )
        return if status.success?

        concurrent = output.each_line.any? do |line|
          line.starts_with?("!\t") && line.ends_with?(/\((stale info|fetch first|non-fast-forward|failed to update ref|incorrect old value provided)\)\z/)
        end
        if concurrent
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "Publishing branch #{pages.destination} changed during deployment.",
            hint: "Run hwaro deploy again to publish on top of the latest branch tip.",
          )
        end
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_NETWORK,
          message: "Could not push to #{pages.destination}.",
          hint: "Check Git credentials and branch permissions. If the branch changed, run hwaro deploy again.",
        )
      end

      private def warn_pages_matchers(target : Models::DeploymentTarget, pages : Models::GitBranchTarget, deployment : Models::DeploymentConfig) : Nil
        return if deployment.matchers.empty?
        Logger.warn "deployment.matchers have no effect on #{pages.label} target '#{target.name}'."
      end

      private def pages_git!(
        args : Array(String), message : String, code : String = Hwaro::Errors::HWARO_E_IO,
        hint : String? = nil, *, chdir : String? = nil, input : Process::Stdio = Process::Redirect::Close,
        env : Hash(String, String?) = {} of String => String?,
      ) : String
        status, output = pages_git(args, chdir: chdir, input: input, env: env)
        raise Hwaro::HwaroError.new(code: code, message: message, hint: hint) unless status.success?
        output
      end

      private def pages_git(
        args : Array(String), *, chdir : String? = nil, input : Process::Stdio = Process::Redirect::Close,
        env : Hash(String, String?) = {} of String => String?,
      ) : {Process::Status, String}
        output = IO::Memory.new
        git_env = {"LC_ALL" => "C", "GIT_TERMINAL_PROMPT" => "0"} of String => String?
        if chdir
          # Git hooks and wrappers can export these for the source checkout.
          # Let Git discover the temporary checkout and its index instead.
          %w[GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX GIT_QUARANTINE_PATH].each do |key|
            git_env[key] = nil
          end
        end
        # Git can include the remote URL (and embedded credentials) in its
        # diagnostics. Report the named remote and branch instead.
        status = Process.run("git", args, chdir: chdir, input: input, output: output, error: Process::Redirect::Close,
          env: git_env.merge(env))
        {status, output.to_s}
      rescue ex : IO::Error
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO, message: "Could not run Git: #{ex.message}", hint: "Install Git and make it available on PATH.")
      end
    end
  end
end
