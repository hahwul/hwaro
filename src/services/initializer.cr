# Initializer module for creating new Hwaro projects
#
# Creates the initial project structure with sample content,
# templates, and configuration based on the selected scaffold.

require "file_utils"
require "toml"
require "../config/options/init_options"
require "../utils/env_substitutor"
require "../utils/errors"
require "../utils/file_safe"
require "../utils/frontmatter_writer"
require "../utils/logger"
require "../utils/path_utils"
require "../services/scaffolds/registry"
require "../services/scaffolds/remote"
require "./defaults/agents_md"
require "./doctor"
require "./config_snippets"

module Hwaro
  module Services
    class Initializer
      # One scaffold write, remembered instead of streamed: TTY output renders
      # the collected entries as a grouped tree at the end (24 near-identical
      # "create" lines collapse into one line per top-level entry), while
      # plain/piped output replays them as the historical per-file
      # "      create  path" lines, byte-for-byte.
      private record ScaffoldEntry, action : Symbol, path : String, dir : Bool

      # Counts files/directories actually created so the closing receipt can
      # report "N files" (existing entries left in place are not counted).
      # Exposed so `hwaro init --json` can report the same number the human
      # receipt prints instead of maintaining a second tally.
      getter created_count = 0

      @entries = [] of ScaffoldEntry
      @target_path : String? = nil

      # One planned scaffold write (`content` nil for a directory). Every
      # `create_file`/`create_directory` call is queued here and only
      # performed by `commit_scaffold!` once all destinations have been
      # checked, so a refused destination leaves the target untouched instead
      # of half-scaffolded.
      private record PlannedWrite, path : String, content : String?

      @planned = [] of PlannedWrite

      # Directories the plan will create (and their ancestors), so
      # `write_files` skips re-planning a parent exactly as it skipped
      # `create_directory` when the parent already existed on disk.
      @planned_dirs = Set(String).new

      TEMPLATES_TOML = <<-TOML

        [templates]
        # HTML-escape every value a template prints unless it is marked `| safe`
        # (the default since 1.0). `false` renders exactly as hwaro 0.x did.
        autoescape = true

        TOML

      # Returns the path where the scaffold was written.
      def run(options : Config::Options::InitOptions) : String
        scaffold = if remote = options.scaffold_remote
                     preflight_remote_target!(options)
                     fetch_remote_scaffold(remote)
                   else
                     Scaffolds::Registry.get(options.scaffold)
                   end

        run_with_scaffold(
          options.path,
          options.force,
          options.skip_agents_md,
          options.skip_sample_content,
          options.skip_taxonomies,
          options.multilingual_languages,
          scaffold,
          options.agents_mode,
          options.minimal_config,
          options.full_config,
          options.clean,
          options.site_title,
          options.from_wizard
        )
      end

      private def fetch_remote_scaffold(source : String) : Scaffolds::Base
        Scaffolds::Remote.new(source)
      end

      private def preflight_remote_target!(options : Config::Options::InitOptions) : Nil
        path = options.path
        if options.clean
          clean_target(path, remove: false)
        elsif !options.force
          require_empty_target!(path)
        end

        # Check the same path components mkdir_p would create, without
        # resolving away symlinks or writing anything before the download.
        current = Path[path]
        until Dir.exists?(current)
          if File.info?(current, follow_symlinks: false)
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_IO,
              message: "Cannot create project directory '#{path}': '#{current}' is not a directory.",
              hint: "Choose a directory path without files or broken symlinks in its way.",
            )
          end
          parent = current.parent
          break if parent == current
          current = parent
        end
      end

      private def run_with_scaffold(
        target_path : String,
        force : Bool,
        skip_agents_md : Bool,
        skip_sample_content : Bool,
        skip_taxonomies : Bool,
        multilingual_languages : Array(String),
        scaffold : Scaffolds::Base,
        agents_mode : Config::Options::AgentsMode = Config::Options::AgentsMode::Remote,
        minimal_config : Bool = false,
        full_config : Bool = false,
        clean : Bool = false,
        site_title : String? = nil,
        from_wizard : Bool = false,
      ) : String
        @planned.clear
        @planned_dirs.clear
        # Per-run state: `config_created` below reads @entries, so a reused
        # instance must not see the previous run's `:create` entries.
        @entries.clear
        @created_count = 0

        target_path = clean_target(target_path) if clean
        @target_path = target_path

        unless Dir.exists?(target_path)
          begin
            Hwaro::Utils::FileSafe.mkdir_p(target_path)
          rescue ex : File::Error
            # A target that is an existing file, or a parent the process
            # cannot write to, is a filesystem failure — classify it so
            # callers get HWARO_E_IO (6) instead of the generic exit 1.
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_IO,
              message: "Cannot create project directory '#{target_path}': #{ex.os_error.try(&.message) || ex.message}",
              hint: "Pick a path that is not an existing file and whose parent directory is writable.",
            )
          end
        end

        # --clean wipes the dir up front; --force allows non-empty target but
        # keeps any existing files in place (only adds missing scaffold files).
        # Neither blindly overwrites user content.
        require_empty_target!(target_path) unless force || clean

        # The wizard already rendered the heading and a scaffold/title receipt;
        # printing them again here would double the header beat. The TTY form
        # sits on the 2-space grid with the tree below it; the plain form
        # keeps its historical 2-space indent.
        unless from_wizard
          Logger.heading("init", target_path == "." ? nil : target_path)
          if Logger.color_enabled?
            Logger.info "  #{Logger.paint("scaffold", Logger::Role::Dim)}  #{Logger.paint(scaffold.description, Logger::Role::Dim)}"
          else
            Logger.info "  scaffold  #{scaffold.description}"
          end
        end

        is_multilingual = multilingual_languages.size > 1

        if multilingual_languages.size == 1
          Logger.warn "  --include-multilingual needs 2+ languages; '#{multilingual_languages.first}' alone is treated as non-multilingual."
        end

        # Create content structure
        create_directory(File.join(target_path, "content"))

        if skip_sample_content
          # Still write the pages the scaffold's menus and templates link to
          # (front matter only), or the homepage and every nav link 404.
          languages = is_multilingual ? multilingual_languages : [] of String
          write_files(File.join(target_path, "content"), scaffold.skeleton_content_files(languages, skip_taxonomies))
        elsif is_multilingual
          create_multilingual_content(target_path, multilingual_languages, skip_taxonomies, scaffold)
        else
          create_scaffold_content(target_path, scaffold, skip_taxonomies)
        end

        # Create templates
        create_scaffold_templates(target_path, scaffold, skip_taxonomies)

        # Create static directory
        create_directory(File.join(target_path, "static"))

        # Create static files
        create_scaffold_static_files(target_path, scaffold)

        # Create archetype files so `hwaro new` has templates to match
        # against and the archetype convention is discoverable.
        create_scaffold_archetypes(target_path, scaffold)

        # Root-relative extras (a remote scaffold's data/ and i18n/).
        write_files(target_path, scaffold.extra_files)

        # Create config.toml
        # Hybrid philosophy (C):
        # - minimal_config : bare essentials, no comments
        # - full_config    : maximum discoverability (current verbose behavior + doctor injection)
        # - default        : balanced (core + commonly useful sections with light comments)
        verbatim_remote = false
        if scaffold.is_a?(Scaffolds::Remote)
          remote_config = scaffold.config_content(skip_taxonomies, multilingual_languages)
          if remote_config.strip.empty?
            # Remote scaffold had no config.toml (allowed for content/templates-only remotes).
            # Fall back to normal generation logic so we don't write an empty config.toml.
            Logger.warn "Remote scaffold did not include a config.toml; generating a default one."
            # --full-config without an upstream config also gets the balanced
            # default (a "full" config can't be reconstructed for a remote).
            config_content = if minimal_config
                               scaffold.minimal_config_content(skip_taxonomies, multilingual_languages)
                             else
                               build_balanced_default_config(scaffold, skip_taxonomies, multilingual_languages)
                             end
          else
            # Use the remote's config as-is (respecting its custom settings), ignore --min/--full.
            config_content = remote_config
            verbatim_remote = true
            Logger.warn "  Remote scaffold includes config.toml. --include-multilingual leaves its translation files as supplied." if is_multilingual
          end
        elsif minimal_config
          config_content = scaffold.minimal_config_content(skip_taxonomies, multilingual_languages)
        elsif full_config
          config_content = scaffold.config_content(skip_taxonomies, multilingual_languages)
        else
          config_content = build_balanced_default_config(scaffold, skip_taxonomies, multilingual_languages)
        end

        # Wizard-collected site title: substitute the first `title = "…"` line
        # of the generated config. Built-in scaffolds only — a remote
        # scaffold's config is used verbatim.
        if (title = site_title) && !title.empty? && !scaffold.is_a?(Scaffolds::Remote)
          # Block form: a String replacement is itself parsed for back-references
          # (`\0`, `\\`), which collapsed the escaped `C:\\Users` back into the
          # invalid TOML escape `C:\Users`.
          # TOML decodes these dollar signs after the config's environment
          # substitution pass, so the title stays as entered in the wizard.
          escaped = Hwaro::Utils::FrontmatterWriter.escape_toml_string(title).gsub('$', "\\u0024")
          config_content = config_content.sub(/^title\s*=\s*"[^"\n]*"/m) { "title = \"#{escaped}\"" }
        end

        # A new site states its escaping choice instead of inheriting a
        # default (a remote scaffold's own config is left as written).
        config_content += TEMPLATES_TOML unless verbatim_remote

        config_path = File.join(target_path, "config.toml")
        create_file(config_path, config_content)

        # Keep generated artifacts out of version control from the first
        # commit: `git init && hwaro init .` is the canonical first-site
        # workflow (see occupied_entries), so the ignore list ships with the
        # scaffold instead of living only in the docs. A .gitignore that
        # already exists is kept by the scaffold writer.
        create_file(File.join(target_path, ".gitignore"), gitignore_content(config_path, config_content))

        # Create AGENTS.md unless skipped
        unless skip_agents_md
          agents_content = case agents_mode
                           when Config::Options::AgentsMode::Local
                             Defaults::AgentsMd.content
                           when Config::Options::AgentsMode::Remote
                             Defaults::AgentsMd.remote_content
                           else
                             Defaults::AgentsMd.remote_content
                           end
          create_file(File.join(target_path, "AGENTS.md"), agents_content)
        end

        commit_scaffold!

        # Auto-add missing optional config sections (commented out).
        # Only for built-in scaffolds + full_config (remote provides its own config).
        # Only into a config.toml this run created: `--force` keeps an
        # existing one as-is, and appending ~300 lines to it (or failing on
        # it when it does not parse) broke that promise.
        config_created = @entries.any? { |entry| entry.action == :create && entry.path == config_path }
        if full_config && config_created && !scaffold.is_a?(Scaffolds::Remote)
          doctor = Services::Doctor.new(
            content_dir: File.join(target_path, "content"),
            config_path: config_path
          )
          summary = doctor.fix_config(approve_sections: true)
          unless summary.sections_added.empty?
            Logger.debug "Added #{summary.sections_added.size} optional config section(s) (commented out)."
          end
        end

        display_target = target_path == "." ? "." : "#{target_path}/"
        emit_scaffold_log(target_path)
        in_project_directory = File.expand_path(target_path) == Dir.current
        if Logger.color_enabled?
          # Close the block like a Receipt: a blank line, the ember spark
          # outcome, then hint rows aligned with each other on the 2-space grid.
          Logger.info ""
          Logger.outcome("created", "#{@created_count} files · #{display_target}")
          hint_col = "deploy".size
          next_step = in_project_directory ? "hwaro build · hwaro serve to preview" : "enter the project directory · hwaro build · hwaro serve to preview"
          Logger.info "  #{Logger.paint("next".ljust(hint_col), Logger::Role::Dim)}  #{next_step}"
          Logger.info "  #{Logger.paint("deploy".ljust(hint_col), Logger::Role::Dim)}  set base_url in config.toml first (defaults to http://localhost:3000)"
        else
          Logger.outcome("created", "#{@created_count} files · #{display_target}")
          run_hint = in_project_directory ? "Run" : "In the project directory, run"
          Logger.info "#{run_hint} `hwaro build` to generate the site, then `hwaro serve` to preview."
          Logger.info "Set `base_url` in config.toml before deploying (defaults to http://localhost:3000)."
        end
        target_path
      rescue ex : File::Error
        # Every write after the target directory itself — content/, templates/,
        # static/, archetypes/, config.toml, AGENTS.md — can fail the same way
        # (disk full, read-only mount, a directory made unwritable mid-run).
        # Classifying only the first `mkdir_p` left those on the unclassified
        # `Error:` / exit 1 path, which is the exact inconsistency this was
        # meant to close. `HwaroError` is not a `File::Error`, so the usage
        # errors raised above pass through untouched.
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Failed to scaffold '#{target_path}': #{ex.os_error.try(&.message) || ex.message}",
          hint: "Check free space and that every path under the target directory is writable, then re-run (existing files are kept).",
        )
      end

      # Emit the collected scaffold writes. Plain output replays the exact
      # per-file action lines the CLI has always printed (scripts and specs
      # match on them); a colored TTY gets the grouped tree instead.
      private def emit_scaffold_log(target_path : String)
        return if Logger.quiet?
        if Logger.color_enabled?
          emit_scaffold_tree(target_path)
        else
          @entries.each do |entry|
            role = entry.action == :exist ? Logger::Role::Dim : Logger::Role::Success
            Logger.action entry.action, entry.path, role
          end
        end
      end

      # Grouped tree summary of the scaffold: one row per top-level entry in
      # creation order, with a dim per-group note (file count, notable
      # subdirectories, kept-existing count). Dirs get a trailing slash.
      private def emit_scaffold_tree(target_path : String)
        group_order = [] of String
        group_dir = {} of String => Bool
        created = Hash(String, Int32).new(0)
        kept = Hash(String, Int32).new(0)
        subdirs = {} of String => Array(String)

        @entries.each do |entry|
          rel = Path[entry.path].relative_to(target_path).to_s
          next if rel == "." || rel.empty?
          parts = rel.split('/')
          top = parts.first
          unless group_dir.has_key?(top)
            group_order << top
            group_dir[top] = entry.dir || parts.size > 1
          end
          if parts.size == 1
            kept[top] += 1 if entry.action == :exist && !entry.dir
          elsif entry.dir
            (subdirs[top] ||= [] of String) << parts[1] if parts.size == 2
          else
            entry.action == :exist ? (kept[top] += 1) : (created[top] += 1)
          end
        end
        return if group_order.empty?

        width = group_order.max_of { |name| name.size + (group_dir[name] ? 1 : 0) }
        group_order.each_with_index do |name, i|
          connector = Logger.glyph(i == group_order.size - 1 ? :tree_last : :tree_mid)
          display = group_dir[name] ? "#{name}/" : name
          notes = [] of String
          if group_dir[name]
            n = created[name]
            notes << "#{n} #{n == 1 ? "file" : "files"}" if n > 0
            subdirs[name]?.try(&.uniq.each { |d| notes << "#{d}/" })
          end
          notes << "#{kept[name]} kept" if kept[name] > 0
          # Pad only when a note follows, so bare rows carry no trailing blanks.
          line = "  #{connector} "
          if notes.empty?
            line += display
          else
            line += "#{display.ljust(width)}  #{Logger.paint(notes.join(" · "), Logger::Role::Dim)}"
          end
          Logger.info line
        end
      end

      # Write each {relative_path => content} entry under base_dir, creating
      # parent directories on demand. Hash iteration order is preserved, so the
      # @created_count tally and the recorded entry sequence are unchanged.
      private def write_files(base_dir : String, files : Hash(String, String))
        files.each do |relative_path, content|
          full_path = File.join(base_dir, relative_path)
          dir_path = File.dirname(full_path)
          create_directory(dir_path) unless Dir.exists?(dir_path) || @planned_dirs.includes?(dir_path)
          create_file(full_path, content)
        end
      end

      private def create_scaffold_content(target_path : String, scaffold : Scaffolds::Base, skip_taxonomies : Bool)
        content_files = scaffold.content_files(skip_taxonomies)
        write_files(File.join(target_path, "content"), content_files)
      end

      private def create_scaffold_templates(target_path : String, scaffold : Scaffolds::Base, skip_taxonomies : Bool)
        templates_dir = File.join(target_path, "templates")
        create_directory(templates_dir)

        # Create template files. Some scaffolds emit nested paths
        # (e.g. `partials/nav.html`) so the parent directory is
        # created on demand instead of relying on a flat layout.
        template_files = scaffold.template_files(skip_taxonomies)
        write_files(templates_dir, template_files)

        # Create shortcodes directory and files only if the scaffold ships any.
        # (Bare scaffold returns empty to stay truly minimal.)
        shortcode_files = scaffold.shortcode_files
        unless shortcode_files.empty?
          shortcodes_dir = File.join(templates_dir, "shortcodes")
          create_directory(shortcodes_dir)
          write_files(templates_dir, shortcode_files)
        end
      end

      # Writes the scaffold's archetype files under `archetypes/` so
      # `hwaro new` can match them via `Services::Creator#find_archetype`.
      # Creating the directory — even for scaffolds that ship no archetype
      # files (e.g. remote) — would leave a confusing empty folder, so we
      # skip both directory creation and file writes when the scaffold
      # returns no archetypes.
      private def create_scaffold_archetypes(target_path : String, scaffold : Scaffolds::Base)
        archetype_files = scaffold.archetype_files
        return if archetype_files.empty?

        archetypes_dir = File.join(target_path, "archetypes")
        create_directory(archetypes_dir)

        write_files(archetypes_dir, archetype_files)
      end

      private def create_scaffold_static_files(target_path : String, scaffold : Scaffolds::Base)
        static_dir = File.join(target_path, "static")
        write_files(static_dir, scaffold.static_files)
      end

      private def create_multilingual_content(
        target_path : String,
        languages : Array(String),
        skip_taxonomies : Bool,
        scaffold : Scaffolds::Base,
      )
        content_dir = File.join(target_path, "content")
        write_files(content_dir, scaffold.multilingual_content_files(languages, skip_taxonomies))
      end

      # Entries that do NOT make a target directory count as "not empty". VCS
      # and OS metadata are ignored: `git init && hwaro init .` is the
      # canonical first-site workflow, and a stray `.DS_Store` (created by
      # merely opening a folder in Finder) should not force `--force` on a
      # directory that is otherwise pristine.
      #
      # Deliberately the same set the build already refuses to publish, rather
      # than a second hand-maintained list: a shorter local copy meant a
      # submodule-only checkout holding just `.gitmodules` was refused while
      # `.gitkeep` alone was accepted, with no rationale for the difference,
      # and the two lists would have drifted. Broadening it is safe because
      # `create_file`/`create_directory` never overwrite — an ignored entry is
      # left untouched and the scaffold is written alongside it.
      private def occupied_entries(target_path : String) : Array(String)
        return [] of String unless Dir.exists?(target_path)
        Dir.children(target_path).reject do |entry|
          Models::StaticConfig::DEFAULT_EXCLUDE_NAMES.includes?(entry)
        end
      end

      private def require_empty_target!(target_path : String) : Nil
        return if occupied_entries(target_path).empty?

        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_USAGE,
          message: "Directory '#{target_path}' is not empty.",
          hint: "Use --force to proceed (keeps existing files, adds missing scaffold files), or --clean to remove existing files first.",
        )
      end

      private def clean_target(requested_path : String, *, remove : Bool = true) : String
        existing = Dir.exists?(requested_path)
        expanded_path = File.expand_path(requested_path)
        real_path = existing ? File.realpath(requested_path) : Hwaro::Utils::PathUtils.resolved_real_path(requested_path)

        # Check both spellings: a link may point into a .git directory, or
        # .git itself may link to metadata stored elsewhere.
        if git_metadata_path?(expanded_path) || git_metadata_path?(real_path)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Refusing to --clean '#{requested_path}': target is inside Git metadata.",
            hint: "Choose a project directory outside .git.",
          )
        end
        return requested_path unless existing

        if protected_clean_root?(real_path)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Refusing to --clean '#{requested_path}': it is the filesystem root or your home directory.",
            hint: "Point hwaro init at a dedicated project directory, e.g. hwaro init my-site --clean.",
          )
        end

        # A symlink or a component before '..' may be one of the entries
        # being removed. Keep scaffolding at the directory we cleaned.
        target_path = if Path[expanded_path] != Path[real_path] || Path[requested_path].parts.includes?("..")
                        real_path
                      else
                        requested_path
                      end
        entries = Dir.children(real_path)
        return target_path if entries.empty?

        if git_entry = find_git_entry(real_path)
          relative_entry = Path[git_entry].relative_to(real_path).to_s
          reported_entry = File.join(requested_path, relative_entry)
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Refusing to --clean '#{requested_path}': target contains a .git entry at '#{reported_entry}'.",
            hint: "Choose a project directory that does not contain a repository, worktree or submodule.",
          )
        end

        return target_path unless remove

        Logger.info "Cleaning #{entries.size} existing entr#{entries.size == 1 ? "y" : "ies"} from '#{target_path}'..."
        entries.each_with_index do |entry, removed|
          reported_path = File.join(target_path, entry)
          begin
            FileUtils.rm_r(File.join(real_path, entry))
          rescue ex : File::Error
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_IO,
              message: "Failed to clean '#{requested_path}' after removing #{removed} of #{entries.size} top-level entries. Could not finish removing '#{reported_path}': #{ex.message}",
              hint: "The last entry may be partially removed. Fix the reported filesystem error, then rerun with --clean to finish.",
            )
          end
          Logger.action :remove, reported_path, Logger::Role::Warn
        end
        target_path
      rescue ex : File::Error
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Failed to clean '#{requested_path}': #{ex.message}",
          hint: "Check that you have permission to read the directory and remove its contents.",
        )
      end

      private def git_metadata_path?(path : String) : Bool
        Path[path].each_part.any? { |part| part.compare(".git", case_insensitive: true) == 0 }
      end

      # Check the whole subtree before removing an entry. Git worktrees and
      # submodules use a .git file, and rm_r removes symlinks as leaves.
      private def find_git_entry(dir : String) : String?
        git_entry = File.join(dir, ".git")
        return git_entry if File.info?(git_entry, follow_symlinks: false)

        Dir.each_child(dir) do |entry|
          path = File.join(dir, entry)
          next unless File.info?(path, follow_symlinks: false).try(&.type.directory?)
          if nested = find_git_entry(path)
            return nested
          end
        end
        nil
      end

      # `/` and `$HOME` are never a project directory; `hwaro init --clean`
      # typed in the wrong terminal tab would otherwise empty them.
      private def protected_clean_root?(real_path : String) : Bool
        path = Path[real_path]
        # `anchor`, not `root`: on Windows the root of `C:/` is `/`.
        return true if path.anchor == path
        home = ENV[{{ flag?(:windows) ? "USERPROFILE" : "HOME" }}]?
        !!(home && !home.empty? && Dir.exists?(home) && Path[File.realpath(home)] == path)
      end

      private def create_directory(path : String)
        @planned << PlannedWrite.new(path, nil)
        dir = path
        while @planned_dirs.add?(dir)
          parent = File.dirname(dir)
          break if parent == dir
          dir = parent
        end
      end

      private def create_file(path : String, content : String)
        @planned << PlannedWrite.new(path, content)
      end

      # Check every planned destination, then perform the writes. Something
      # already present is kept as-is (never overwritten), so it needs no
      # boundary check: `init --force` on a project whose `templates/` links
      # to a shared theme elsewhere must still succeed when nothing new would
      # be written through that link. Only destinations that would be created
      # must resolve within the target.
      private def commit_scaffold! : Nil
        @planned.each do |write|
          if File.exists?(write.path)
            compatible = write.content ? File.file?(write.path) : Dir.exists?(write.path)
            unless compatible
              raise_scaffold_type_conflict!(write.path, write.content ? "regular file" : "directory")
            end
            next
          end

          # mkdir_p can also create intermediate directories that have no
          # explicit write in the plan. Check those for collisions too.
          parent = File.dirname(write.path)
          until Dir.exists?(parent)
            raise_scaffold_type_conflict!(parent, "directory") if File.info?(parent, follow_symlinks: false)
            ancestor = File.dirname(parent)
            break if ancestor == parent
            parent = ancestor
          end
          ensure_scaffold_path_within_target!(write.path)
        end

        @planned.each do |write|
          if content = write.content
            if File.exists?(write.path)
              @entries << ScaffoldEntry.new(:exist, write.path, dir: false)
            else
              Hwaro::Utils::FileSafe.atomic_write(write.path, content)
              @created_count += 1
              @entries << ScaffoldEntry.new(:create, write.path, dir: false)
            end
          elsif Dir.exists?(write.path)
            @entries << ScaffoldEntry.new(:exist, write.path, dir: true)
          else
            Hwaro::Utils::FileSafe.mkdir_p(write.path)
            @created_count += 1
            @entries << ScaffoldEntry.new(:create, write.path, dir: true)
          end
        end
        @planned.clear
      end

      private def raise_scaffold_type_conflict!(path : String, expected : String) : NoReturn
        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Cannot scaffold '#{path}': expected a #{expected}.",
          hint: "Rename the existing entry or choose a different project directory.",
        )
      end

      private def ensure_scaffold_path_within_target!(path : String) : Nil
        target_path = @target_path
        return unless target_path

        target_root = Hwaro::Utils::PathUtils.resolved_real_path(target_path)
        resolved_path = Hwaro::Utils::PathUtils.resolved_real_path(path)
        within_target = Hwaro::Utils::PathUtils.within?(resolved_path, target_root)
        dangling_link = File.symlink?(path) && !File.exists?(path)
        return if within_target && !dangling_link

        raise Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Cannot scaffold #{path}: destination cannot be safely resolved within the project.",
          hint: "Remove the symlink or choose a project directory without paths that resolve outside it.",
        )
      end

      # The scaffolded .gitignore: the build output tree, hwaro's `.hwaro/`
      # workspace (serve output and remote-data cache — also self-ignoring
      # via Utils::HwaroDir, so pre-existing repos are covered too), and the
      # incremental-build cache, which lives at the root NEXT TO `.hwaro/`.
      #
      # Every pattern is root-anchored (leading `/`): git matches a
      # slash-free pattern at ANY depth, so a bare `public/` also ignored a
      # `content/public/` section and `.hwaro_cache.json` any nested file of
      # that name.
      private def gitignore_content(config_path : String, generated_config : String) : String
        config_content = begin
          File.file?(config_path) ? File.read(config_path) : generated_config
        rescue File::Error
          generated_config
        end

        String.build do |io|
          if output_dir = scaffold_output_dir(config_content, File.dirname(config_path))
            io << "# Build output (`hwaro build`)\n"
            io << '/'
            output_dir.each_char do |char|
              io << '\\' if char.in?('\\', '*', '?', '[', ']')
              io << char
            end
            io << "/\n\n"
          end
          io << "# Hwaro workspace (`hwaro serve` output, remote-data cache) and build cache\n"
          io << "/.hwaro/\n"
          io << "/.hwaro_cache.json\n"
        end
      end

      # The project-relative build output directory from the installed config.
      # Git ignore patterns use forward slashes and don't normalize dot
      # segments. Omit paths outside the project or unrepresentable on one
      # line, and follow the build's public/ fallback for invalid relative paths.
      private def scaffold_output_dir(config_content : String, project_dir : String) : String?
        substituted, _ = Hwaro::Utils::EnvSubstitutor.substitute_toml(config_content)
        dir = TOML.parse(substituted)["build"]?
          .try(&.as_h?)
          .try(&.["output_dir"]?)
          .try(&.as_s?) || "public"
        dir = dir.strip
        return "public" if dir.empty?
        return if dir.each_char.any?(&.in?('\0', '\r', '\n'))
        path = Path[dir].normalize
        if path.anchor
          return unless path.absolute?
          path = path.relative_to?(File.expand_path(project_dir)) || return
          return if path.parts.first? == ".."
        elsif path.parts.first? == ".."
          return "public"
        end

        return if path.to_s == "."
        path.to_posix(mappings: false).to_s
      rescue
        # Leave config diagnostics to the build when a remote or existing
        # config cannot be parsed.
        "public"
      end

      # Builds a balanced default config for Hybrid C.
      # Starts from the minimal base and adds the most commonly useful sections
      # with relatively light comments (not the full verbose monster).
      private def build_balanced_default_config(
        scaffold : Scaffolds::Base,
        skip_taxonomies : Bool,
        multilingual_languages : Array(String),
      ) : String
        # Start with the clean minimal content (which now includes multilingual
        # block when languages.size > 1, plus sitemap/feeds/search etc.)
        base = scaffold.minimal_config_content(skip_taxonomies, multilingual_languages)

        str = String.build do |io|
          io << base

          # Add a few high-value sections with light comments (not full examples).
          # Note: sitemap/feeds are already provided by minimal_config_content
          # (avoiding the previous duplicate-key TOML errors).
          io << "\n# =============================================================================\n"
          io << "# OpenGraph & Twitter Cards (recommended for social sharing)\n"
          io << "# =============================================================================\n\n"
          io << "[og]\n"
          io << "type = \"article\"\n"
          io << "twitter_card = \"summary_large_image\"\n\n"

          io << "# =============================================================================\n"
          io << "# Markdown (commonly customized)\n"
          io << "# =============================================================================\n\n"
          io << "[markdown]\n"
          io << "emoji = true\n"
          io << "task_lists = true\n"
          io << "definition_lists = true\n"
          io << "footnotes = true\n"
          io << "mermaid = false        # Render ```mermaid code blocks as diagrams (loads mermaid.js)\n"
          io << "math = false           # Inline ($...$) and block ($$...$$) math (loads math_engine)\n"
          io << "math_engine = \"katex\"  # \"katex\" or \"mathjax\"\n\n"
        end

        str
      end
    end
  end
end
