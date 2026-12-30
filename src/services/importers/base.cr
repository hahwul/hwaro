require "file_utils"
require "json"
require "set"
require "../file_action"
require "../../config/options/import_options"
require "../../utils/date_utils"
require "../../utils/file_safe"
require "../../utils/frontmatter_writer"
require "../../utils/logger"
require "../../utils/text_utils"
require "../../utils/path_utils"
require "../../utils/output_guard"

module Hwaro
  module Services
    module Importers
      # Value union for the normalized frontmatter each importer builds before
      # `generate_frontmatter` renders it as TOML.
      alias FieldValue = (String | Bool | Int64 | Array(String))?

      # Every importer computes `success: imported > 0 || errors == 0` —
      # DELIBERATELY more lenient than the exporters' `errors == 0` rule.
      # Imports digest messy third-party dumps where some items are simply
      # unimportable; a best-effort partial migration is the expected
      # outcome, and per-item failures are counted and reported alongside
      # it. Exports and conversions operate on the user's own valid content,
      # where any error means the run must fail.
      struct ImportResult
        property success : Bool
        property message : String
        property imported_count : Int32
        property skipped_count : Int32
        property error_count : Int32

        def initialize(
          @success : Bool = true,
          @message : String = "",
          @imported_count : Int32 = 0,
          @skipped_count : Int32 = 0,
          @error_count : Int32 = 0,
        )
        end
      end

      abstract class Base
        abstract def run(options : Config::Options::ImportOptions) : ImportResult

        # When set, the run resolves and reports every destination (counts,
        # manifest, collision renames) but writes nothing to disk.
        property dry_run : Bool = false

        # Per-file manifest of this run, in write order.
        getter file_actions = [] of FileAction

        # Regex matching YAML frontmatter: opening `---` on the first line and a
        # closing `---` on its own line (multiline mode so ^ matches line starts).
        YAML_FM_REGEX = /\A---[ \t]*\n(.*?\n?)^---[ \t]*$\n?/m

        # Read a content file for import, stripping a UTF-8 BOM and
        # normalizing CRLF line endings. Windows-authored sources (or
        # `core.autocrlf=true` checkouts) would otherwise defeat the
        # `\n`-anchored frontmatter regexes, silently dropping every field and
        # leaking raw YAML into the page body. A leading U+FEFF does the same
        # to the `\A---` / `\A+++` anchors — every other reader hwaro hands
        # file text to already goes through `TextUtils.strip_bom`.
        #
        # `scrub` because sources are third-party exports: a single invalid
        # UTF-8 byte made every downstream regex pass raise ArgumentError,
        # dropping the whole file with a cryptic error. This is the single
        # choke point, so scrubbing here protects every importer.
        protected def read_text(path : String) : String
          text = File.read(path)
          text = text.scrub unless text.valid_encoding?
          text = Utils::TextUtils.strip_bom(text)
          text.includes?('\r') ? text.gsub("\r\n", "\n") : text
        end

        # Split YAML frontmatter from a document body. Returns {frontmatter, body}
        # with both stripped, or {nil, ...} when no frontmatter is present — an
        # empty or whitespace-only block (`---\n---`) counts as absent, since
        # `YAML.parse("")` yields a nil document whose `[]?` raises.
        protected def split_yaml_frontmatter(content : String) : {String?, String}
          if content.starts_with?("---") && (match = YAML_FM_REGEX.match(content))
            fm = match[1].strip
            return {fm.empty? ? nil : fm, content.byte_slice(match.byte_end(0)).strip}
          end
          {nil, content.strip}
        end

        # Recursively collect files under `dir` whose name ends with one of
        # `extensions`. `skip_dir`, when given, receives each subdirectory's
        # basename and skips recursion into it when it returns true.
        #
        # `source_root` is the site the user pointed `tool import` at, not
        # `dir`: importers walk subdirectories (`_posts/`, `content/`), and a
        # post linked in from a sibling directory of the same site
        # (`_posts/x.md -> ../_shared/x.md`) is part of the source. Only file
        # links resolving outside `source_root` are skipped; they are counted
        # in the run's `skipped_count` (see `import_each`). A link to a
        # protected file (`.git/`, a dotenv) is skipped too: a build of the
        # source site would not publish it, and neither may its import.
        # `dir` itself can be such a link (`_posts -> /somewhere/else`).
        #
        # Entries are walked in sorted order. `Dir.each_child` yields in
        # filesystem order, which varies by platform and by directory history
        # — and since destination collisions are resolved in walk order, an
        # unsorted walk made *which* file got the `-1` suffix differ between
        # machines for the same source tree.
        protected def walk_files(dir : String, extensions : Array(String) = [".md", ".markdown"], skip_dir : Proc(String, Bool)? = nil, *, source_root : String) : Array(String)
          files = [] of String
          each_source_file(dir, source_root, extensions, skip_dir) { |file| files << file }
          files
        end

        private def each_source_file(dir : String, source_root : String, extensions : Array(String), skip_dir : Proc(String, Bool)?, &visit : String ->) : Nil
          resolved_root = Utils::PathUtils.resolved_real_path(source_root)
          if !Utils::PathUtils.publishable_project_source?(dir, resolved_root) && (Dir.exists?(dir) rescue false)
            Logger.warn "Skipped directory outside source directory: #{dir}"
            return
          end
          walk_files_into(dir, resolved_root, extensions, skip_dir, visit)
        end

        private def walk_files_into(dir : String, source_root : String, extensions : Array(String), skip_dir : Proc(String, Bool)?, visit : Proc(String, Nil)) : Nil
          # An unreadable subdirectory (permissions, or one removed mid-walk)
          # raised straight out of the recursion and aborted the entire
          # import. Skip it and keep importing everything that is readable.
          entries = begin
            Dir.children(dir).sort!
          rescue ex : File::Error
            Logger.warn "Skipped unreadable directory: #{dir} (#{ex.message})"
            return
          end

          entries.each do |entry|
            full_path = File.join(dir, entry)
            # Classify ordinary files and directories with a single lstat.
            # Only links need a second lookup (which can fail on a cycle).
            begin
              entry_info = File.info?(full_path, follow_symlinks: false)
              next unless entry_info
              if entry_info.symlink? && File.directory?(full_path)
                Logger.warn "Skipped symlinked directory: #{full_path}"
                next
              end
            rescue ex : File::Error
              Logger.warn "Skipped unresolvable entry: #{full_path} (#{ex.message})"
              next
            end
            if entry_info.directory?
              next if Utils::PathUtils.protected_name?(entry)
              next if skip_dir && skip_dir.call(entry)
              next if output_directory?(full_path)
              walk_files_into(full_path, source_root, extensions, skip_dir, visit)
            elsif extensions.any? { |ext| entry.ends_with?(ext) }
              if entry_info.symlink? && !Utils::PathUtils.publishable_project_source?(full_path, source_root)
                Logger.warn "Skipped symlinked file outside source directory or at a protected target: #{full_path}"
                @outside_source_skips += 1
                next
              end
              # A FIFO would block the importer's `File.read` forever.
              visit.call(full_path) if entry_info.file? || (entry_info.symlink? && ContentWalk.readable_file?(full_path))
            end
          end
        end

        # File types a page can embed or link that `tool import` does not carry
        # over unless they sit beside a page bundle.
        ASSET_EXTENSIONS = Set{
          ".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp", ".avif", ".ico",
          ".bmp", ".pdf", ".mp4", ".webm", ".mp3", ".ogg", ".wav", ".zip",
        }

        # Warn once when `dirs` (relative to the source root: Hugo `static/`,
        # Jekyll `assets/`, an Obsidian attachments folder, …) hold images or
        # downloads. Importers write Markdown only, so every `![](/img/a.png)`
        # in the imported pages would 404 with nothing in the output saying why.
        protected def warn_unimported_assets(source_root : String, dirs : Array(String), skip_dir : Proc(String, Bool)? = nil) : Nil
          saved = @outside_source_skips
          count = 0
          dirs.each do |name|
            dir = File.join(source_root, name)
            next if File.symlink?(dir) || !Dir.exists?(dir)
            # Counting does not need a second array of all source paths.
            each_source_file(dir, source_root, [""], skip_dir) do |file|
              base = File.basename(file)
              count += 1 if !base.starts_with?('.') && ASSET_EXTENSIONS.includes?(File.extname(base).downcase)
            end
          end
          @outside_source_skips = saved
          return if count == 0
          where = dirs.map { |d| d.empty? ? "the source" : d }.join(", ")
          Logger.warn "#{count} image/asset file(s) in #{where} were not imported (only Markdown is). Copy them into your hwaro site's static/ directory, or beside the pages that use them, so image and file links keep working."
        end

        # Split a file's path (relative to base_path) into {section, filename},
        # where section is the parent-directory chain joined with "/" (or
        # `default` for a top-level file) and filename is the last path segment.
        protected def section_from_path(file_path : String, base_path : String, default : String) : {String, String}
          relative = file_path.sub(base_path, "").lstrip('/')
          parts = relative.split("/")
          if parts.size > 1
            {parts[0..-2].join("/"), parts.last}
          else
            {default, parts.first}
          end
        end

        # The top-level section (first path segment) for a file relative to
        # base_path, or `default` for a top-level file.
        protected def top_section_from_path(file_path : String, base_path : String, default : String = "posts") : String
          relative = file_path.sub(base_path, "").lstrip('/')
          parts = relative.split("/")
          parts.size > 1 ? parts[0] : default
        end

        # Generate TOML frontmatter string from fields hash. Strings go
        # through the shared TOML escaper — Crystal's `String#inspect` emits
        # escapes TOML rejects (`\a`, `\e`, `\v`, and `\uXXXX` sequences that
        # toml.cr misreads before a hex digit), which made the imported file
        # break the user's own build.
        protected def generate_frontmatter(fields : Hash(String, FieldValue)) : String
          String.build do |io|
            io << "+++\n"
            fields.each do |key, value|
              next if value.nil?
              next if value.responds_to?(:empty?) && value.empty?
              io << Utils::FrontmatterWriter.format_toml_key(key) << " = "
              case value
              when String
                io << '"' << Utils::FrontmatterWriter.escape_toml_string(value) << '"'
              when Array(String)
                io << '['
                value.each_with_index do |item, i|
                  io << ", " unless i.zero?
                  io << '"' << Utils::FrontmatterWriter.escape_toml_string(item) << '"'
                end
                io << ']'
              else
                io << value
              end
              io << '\n'
            end
            io << "+++"
          end
        end

        # hwaro front-matter keys the source generators give no meaning of
        # their own, carried through as-is: a value there came from
        # `tool export` or a theme param with the same intent (`toc`). hwaro
        # keys Hugo uses differently (`menu`, `cascade`, `path`, …) are page
        # params there, so they join every other unrecognised key in `[extra]`.
        CARRIED_KEYS = Set{
          "toc", "template", "page_template", "image", "updated", "expires",
          "render", "in_sitemap", "in_search_index", "insert_anchor_links",
          "transparent", "generate_feeds", "paginate", "paginate_by",
          "pagination_enabled", "paginate_path", "sort_by", "reverse",
          "redirect_to", "series_weight",
        }

        # Append extra keys/tables to a `generate_frontmatter` document.
        # TomlBuilder emits scalars before tables, so appending after the
        # mapped (scalar) lines keeps the document valid TOML.
        protected def append_frontmatter(frontmatter : String, more : Hash(String, YAML::Any)) : String
          return frontmatter if more.empty?
          toml = Hwaro::Utils::FrontmatterWriter::TomlBuilder.new.build(more)
          toml = "\n#{toml}" if toml.starts_with?('[')
          "#{frontmatter.rchop("+++")}#{toml}+++"
        end

        # Front matter keys no importer mapped, in hwaro's shape: keys hwaro
        # understands as-is (CARRIED_KEYS) stay top-level, everything else
        # goes to an `[extra]` table where templates read it as
        # `page.extra.<key>`. `consumed` lists the source keys the importer
        # handled itself; null values are dropped.
        protected def unmapped_fields(yaml : YAML::Any, mapped : Hash(String, FieldValue), consumed : Set(String), carry : Set(String) = CARRIED_KEYS) : Hash(String, YAML::Any)
          carried = {} of String => YAML::Any
          extra = {} of YAML::Any => YAML::Any
          yaml.as_h.each do |key, value|
            name = key.as_s? || ""
            next if value.raw.nil? || consumed.includes?(name)
            if carry.includes?(name) && !mapped.has_key?(name)
              carried[name] = value
            elsif name == "extra" && (table = value.as_h?)
              # An `[extra]` table (what `tool export` writes) is merged, not
              # nested one level deeper as `extra.extra`.
              table.each { |k, v| extra[k] = v }
            else
              extra[key] = value
            end
          end
          carried["extra"] = YAML::Any.new(extra) unless extra.empty?
          carried
        end

        # Track both ownership and the last numbered suffix per scoped slug.
        # A suffix may already be an authored slug, or the dated fallback of
        # a Jekyll post. Keep checking those claims, but never retry a number
        # that was taken earlier in the same walk.
        protected def claim_slug(claims : Hash(String, Int32), slug : String, section : String = "", date : Time? = nil) : String
          key = section.empty? ? slug : "#{section}/#{slug}"
          unless last = claims[key]?
            claims[key] = 0
            return slug
          end

          if date
            stamp = date.to_s("%Y-%m-%d")
            dated = "#{key}-#{stamp}"
            unless claims.has_key?(dated)
              claims[dated] = 0
              return "#{slug}-#{stamp}"
            end
          end

          loop do
            last += 1
            candidate = "#{key}-#{last}"
            next if claims.has_key?(candidate)
            claims[key] = last
            claims[candidate] = 0
            return "#{slug}-#{last}"
          end
        end

        # If the imported body's first non-blank line is an H1 matching the
        # front-matter title, drop it. Hwaro page templates render
        # `<h1>{{ page.title }}</h1>` themselves, so keeping the body H1
        # produces two H1 elements on the same page — same problem that
        # gh#525 fixed for `hwaro new`. Importers from Hugo/Jekyll/Obsidian
        # all hit this because those engines typically render the title from
        # the body H1 rather than from front matter.
        protected def strip_redundant_title_h1(body : String, title : String?) : String
          return body if title.nil? || title.empty?
          # Match `# Title`, ATX-style only — setext H1 (`=====` underline)
          # is rare in imported content and ambiguous to detect without a
          # second-line peek. Authors using setext can clean up by hand.
          # Only the first nonblank line and its successor matter. Keep
          # byte offsets so the leading blanks and untouched tail survive
          # verbatim, without splitting and joining the entire document.
          start = 0
          finish = nil
          body.each_line(chomp: false) do |line|
            if finish
              finish += line.bytesize if line.strip.empty?
              break
            end
            if line.strip.empty?
              start += line.bytesize
              next
            end
            return body unless line.matches?(/\A#\s/)
            return body unless line.lchop('#').strip.rstrip('#').rstrip == title.strip
            finish = start + line.bytesize
          end
          return body unless finish
          tail = body.byte_slice(finish)
          start == 0 ? tail : body.byte_slice(0, start) + tail
        end

        # Destinations already claimed by this importer instance. Two source
        # files can normalize to one destination (a stripped `YYYY-MM-DD-`
        # prefix, a duplicate `slug`, two same-titled notes, two collection
        # subfolders flattened into one section) — without this the second
        # one was silently dropped, or silently CLOBBERED under `--force`
        # while still being counted as imported.
        @claimed_paths = Set(String).new

        # Last suffix handed out per colliding stem, so claiming is O(1)
        # instead of rescanning `-1`, `-2`, … from the start for every
        # collision (quadratic once a section has thousands of them).
        @claim_suffixes = Hash(String, Int32).new

        # Number of destinations disambiguated this run. Reported once in the
        # summary rather than as one warning line per file — a large import
        # with many collisions otherwise buries every other diagnostic.
        @collision_count = 0

        # Source files `walk_files` dropped because they are symlinks
        # resolving outside the import source; folded into `skipped_count`.
        getter outside_source_skips = 0

        # Importers write one page at a time. Reuse the staging buffer
        # for small pages, but never retain a large document in it.
        PAGE_BUFFER_LIMIT = 64 * 1024
        @page_buffer : IO::Memory?
        @nested_output : String? = nil

        protected def output_directory?(path : String) : Bool
          output = @nested_output
          !output.nil? && File.expand_path(path) == output
        end

        # Reset per-run state. Importers call this at the top of `run` so a
        # reused importer instance doesn't disambiguate against a previous
        # run's destinations.
        protected def reset_written_paths(options : Config::Options::ImportOptions) : Nil
          @nested_output = Utils::PathUtils.nested_output_dir(options.path, options.output_dir)
          @claimed_paths.clear
          @claim_suffixes.clear
          @collision_count = 0
          @outside_source_skips = 0
          @page_buffer = nil
          @file_actions.clear
        end

        # The per-item import loop every importer runs: yield each item,
        # tally the outcome it returns (:imported / :imported_wrapped /
        # :skipped), turn a raised exception into a counted error (see
        # `import_error_message`), then warn once about files that kept
        # engine-specific syntax verbatim (`wrapped_note`, the sentence after
        # "N file(s)"), report path collisions and build the ImportResult
        # (`summary_message`). Both messages have per-engine overrides.
        protected def import_each(items : Array(T), engine : String, wrapped_note : String? = nil, & : T -> Symbol) : ImportResult forall T
          imported = 0
          skipped = @outside_source_skips
          errors = 0
          wrapped = 0

          items.each do |item|
            result = yield item
            case result
            when :imported
              imported += 1
            when :imported_wrapped
              imported += 1
              wrapped += 1
            when :skipped
              skipped += 1
            end
          rescue ex
            errors += 1
            Logger.warn import_error_message(item, ex)
          end

          if wrapped > 0 && wrapped_note
            Logger.warn "#{wrapped} file(s) #{wrapped_note}"
          end

          report_collisions

          ImportResult.new(
            success: imported > 0 || errors == 0,
            message: summary_message(engine, imported, skipped, errors),
            imported_count: imported,
            skipped_count: skipped,
            error_count: errors,
          )
        end

        protected def import_error_message(item : String, ex : Exception) : String
          "Error importing #{item}: #{ex.message}"
        end

        protected def import_error_message(item : NamedTuple, ex : Exception) : String
          "Error importing #{item[:path]}: #{ex.message}"
        end

        protected def summary_message(engine : String, imported : Int32, skipped : Int32, errors : Int32) : String
          "#{engine} import complete: #{imported} imported, #{skipped} skipped, #{errors} errors"
        end

        # Emit the single end-of-run collision summary, if any. Importers call
        # this from `run` alongside their other summary warnings.
        protected def report_collisions : Nil
          return if @collision_count == 0
          Logger.warn "#{@collision_count} destination(s) renamed because an earlier source in this run claimed the same filename (re-run with --verbose to see each one)."
        end

        # Resolve the on-disk destination for a section/slug pair, or nil when
        # the components sanitize to something unsafe.
        #
        # Importers consume third-party exports, so `section` and `slug` are
        # UNTRUSTED. A malicious WordPress `<wp:post_name>` or Hugo front
        # matter `slug` of "../../../etc/x" would otherwise let `File.write`
        # escape `output_dir` and plant or overwrite files anywhere the
        # running user can write. Neutralise traversal at this single sink so
        # every current and future importer is protected.
        protected def resolve_content_path(output_dir : String, section : String, slug : String, quiet : Bool = false) : String?
          safe_section = Utils::PathUtils.sanitize_path(section)
          safe_slug = safe_filename_component(slug)
          if safe_slug.empty?
            Logger.warn "Skipped (unusable slug #{slug.inspect}; it is empty or only path separators/dots)" unless quiet
            return
          end

          dir = safe_section.empty? ? output_dir : File.join(output_dir, safe_section)
          filename = safe_slug.ends_with?(".md") ? safe_slug : "#{safe_slug}.md"
          path = File.join(dir, filename)

          # Belt-and-suspenders: refuse to write outside output_dir even if a
          # component slipped past the sanitisers above.
          unless Utils::OutputGuard.within_output_dir?(path, output_dir)
            Logger.warn "Skipped (escapes output directory): #{path}" unless quiet
            return
          end

          path
        end

        # Claim `path` for this run, appending `-1`, `-2`, … when an earlier
        # source already took it. Importers that disambiguate their own slugs
        # (Jekyll's date re-attachment, Notion, Eleventy) hand over paths that
        # are already unique, so this never fires for them — it's the backstop
        # for the importers that don't.
        #
        # Claims are resolved in walk order, which `walk_files` sorts so a run
        # is reproducible. Note the suffix namespace is shared with real
        # slugs: sources `x`, `x`, `x-1` yield `x`, `x-1`, `x-1-1`, so the
        # genuine `x-1` is the one that moves. Nothing is lost or overwritten
        # either way, and resolving it properly would mean computing every
        # destination before writing any — a two-pass restructure of all eight
        # importers for a cosmetic difference.
        # True when an earlier item of this run already wrote to `path`.
        protected def destination_claimed?(path : String) : Bool
          @claimed_paths.includes?(path)
        end

        private def claim_path(path : String) : String
          claim_path_in(@claimed_paths, @claim_suffixes, path)
        end

        # `claim_path` over caller-owned state, so a pre-pass can predict the
        # destinations the real run will settle on (links between notes need
        # them before any note is written).
        protected def claim_path_in(claimed : Set(String), suffixes : Hash(String, Int32), path : String) : String
          return path if claimed.add?(path)

          ext = File.extname(path)
          stem = path.chomp(ext)
          n = suffixes[stem]? || 0
          loop do
            n += 1
            break if claimed.add?("#{stem}-#{n}#{ext}")
          end
          suffixes[stem] = n
          "#{stem}-#{n}#{ext}"
        end

        # Write a content file. Skips if it already exists unless `force`
        # is true, in which case the existing file is overwritten. Returns
        # true when a file was written, false when it was skipped.
        #
        # `force` means "overwrite a file that was already on disk before this
        # import" — never "clobber a file this same run just wrote", which is
        # why the destination is claimed before the existence check. Claiming
        # first also keeps re-imports idempotent: on a second run every source
        # resolves to the same destination it did the first time and is
        # skipped, rather than piling up `-1` copies.
        protected def write_content_file(
          output_dir : String,
          section : String,
          slug : String,
          frontmatter : String,
          body : String,
          verbose : Bool = false,
          force : Bool = false,
        ) : Bool
          write_content_file_to(output_dir, section, slug, frontmatter, body, verbose, force)[0]
        end

        # Same as `write_content_file`, but also reports the destination it
        # settled on — including when the write was skipped. Callers that
        # manage sibling files (page-bundle assets) need the directory that
        # was actually chosen, which `claim_path` and the slug sanitisers can
        # move away from the naive `output_dir/section` guess.
        protected def write_content_file_to(
          output_dir : String,
          section : String,
          slug : String,
          frontmatter : String,
          body : String,
          verbose : Bool = false,
          force : Bool = false,
        ) : {Bool, String?}
          resolved = resolve_content_path(output_dir, section, slug)
          return {false, nil} unless resolved

          path = claim_path(resolved)
          dir = File.dirname(path)

          # Existing directories only need the final realpath check.
          # Before mkdir_p (or simulating it), check the deepest existing
          # ancestor too, so an external link cannot receive new children.
          exists = Dir.exists?(dir)
          unless exists
            unless Utils::PathUtils.destination_within?(dir, output_dir)
              Logger.warn "Skipped (destination directory resolves outside the output directory): #{dir}"
              return {false, nil}
            end
            Hwaro::Utils::FileSafe.mkdir_p(dir) unless @dry_run
          end
          if (exists || !@dry_run) && !Utils::PathUtils.resolves_within?(dir, output_dir)
            Logger.warn "Skipped (destination directory resolves outside the output directory): #{dir}"
            return {false, nil}
          end

          # `--force` overwrites a file, never what a symlink points at:
          # `File.write` follows the link out of `output_dir`.
          existing = File.info?(path, follow_symlinks: false)
          if existing.try(&.symlink?)
            Logger.warn "Skipped (destination is a symlink): #{path}"
            @file_actions << FileAction.new(path, "skipped")
            return {false, path}
          end

          if existing && !force
            Logger.warn "Skipped (already exists): #{path}" if verbose
            @file_actions << FileAction.new(path, "skipped")
            return {false, path}
          end

          action = existing ? "overwritten" : "imported"

          unless @dry_run
            if body.bytesize.to_i64 + frontmatter.bytesize + 3 > PAGE_BUFFER_LIMIT
              Utils::FileSafe.atomic_write(path) { |file| file << frontmatter << "\n\n" << body << '\n' }
            else
              buffer = @page_buffer ||= IO::Memory.new
              buffer.clear
              buffer << frontmatter << "\n\n" << body << '\n'
              Utils::FileSafe.atomic_write(path, buffer.to_slice)
            end
          end

          # Only now is the rename real. Counting/announcing it at claim time
          # asserted a write that never happened when the disambiguated
          # destination also already existed on disk.
          if path != resolved
            @collision_count += 1
            Logger.debug "Renamed: #{File.basename(resolved)} → #{File.basename(path)} (claimed by an earlier source in this run)" if verbose
          end

          @file_actions << FileAction.new(path, action)
          if verbose
            label = @dry_run ? "Would import" : (action == "overwritten" ? "Overwrote" : "Imported")
            Logger.debug "#{label}: #{path}"
          end
          {true, path}
        end

        # Copy a page bundle's co-located assets — every non-Markdown sibling
        # of the bundle's `index.md` — into the bundle's destination
        # directory. Hwaro serves those files straight out of the bundle, so
        # an import that carries only the `.md` leaves every
        # `![](cover.png)` in the post 404ing. Symlinks are skipped for the
        # same reason `walk_files_into` skips them, and every destination is
        # re-checked against `output_dir` (see BundleAssets.copy).
        protected def copy_bundle_assets(
          source_dir : String,
          dest_dir : String,
          output_dir : String,
          verbose : Bool = false,
          force : Bool = false,
          recursive : Bool = false,
          markdown_extensions = BundleAssets::MARKDOWN_EXTENSIONS,
        ) : Int32
          BundleAssets.copy(source_dir, dest_dir, output_dir, @dry_run, "copy", recursive, markdown_extensions) do |src, dest|
            if File.symlink?(dest)
              Logger.warn "Skipped (destination is a symlink): #{dest}"
              @file_actions << FileAction.new(dest, "skipped")
              next false
            end
            if File.exists?(dest) && !force
              @file_actions << FileAction.new(dest, "skipped")
              next false
            end

            action = File.exists?(dest) ? "overwritten" : "imported"
            unless @dry_run
              Hwaro::Utils::FileSafe.mkdir_p(File.dirname(dest))
              Hwaro::Utils::FileSafe.atomic_copy(src, dest)
            end
            @file_actions << FileAction.new(dest, action)
            Logger.debug "#{@dry_run ? "Would copy" : "Copied"} bundle asset: #{dest}" if verbose
            true
          end
        end

        # Collapse an untrusted slug to a single safe filename component so it
        # can never traverse out of the section directory. Drops null bytes,
        # splits on both `/` and `\` separators, removes "."/".."/empty
        # segments, and keeps the last remaining segment (which may legitimately
        # carry a trailing ".md"). Unicode is preserved. We intentionally do NOT
        # URL-decode: the filesystem treats `%2f` as a literal, so decoding
        # would only manufacture separators that aren't really there.
        # `scrub` first: URI-decoded slugs (`a%ffb`) can carry invalid UTF-8,
        # and the split regex raises ArgumentError on an invalid byte
        # sequence — scrubbing here protects every caller.
        protected def safe_filename_component(value : String) : String
          value = value.scrub
          unless value.includes?('/') || value.includes?('\\') || value.includes?(Char::ZERO)
            return value.in?(".", "..") ? "" : value
          end
          value.delete(Char::ZERO)
            .split(/[\/\\]/)
            .reject { |seg| seg.empty? || seg == "." || seg == ".." }
            .last? || ""
        end

        # Parse a date string in common formats, returns nil on failure.
        # Map a source page's literal URL (Hugo `url`, Jekyll `permalink`) onto
        # hwaro's `path` front matter so the page keeps its published address.
        # hwaro publishes `path = "a/b"` at `/a/b/`, so:
        #
        # - a query or fragment is dropped (it is not part of the page path);
        # - a trailing `index.html` names the directory itself
        #   (`/docs/index.html` is served at `/docs/`), so it maps to that
        #   directory with no alias;
        # - any other `.html` URL becomes the extensionless path plus an alias
        #   at the old address (its redirect stub keeps inbound links working);
        # - a URL naming another kind of file (`/feed.xml`) cannot be a page
        #   path, so it is left unmapped with a warning, as before.
        #
        # Patterns (`:title`), external URLs and the site root are left alone.
        protected def apply_source_url(fields : Hash(String, FieldValue), url : String?, source : String = "") : Nil
          return unless url
          url = url.strip.split(/[?#]/, 2).first
          return if url.empty? || url.includes?(':') || url.starts_with?("//")
          trimmed = url.strip('/')
          return if trimmed.empty?
          segments = trimmed.split('/')
          last = segments.last
          if last =~ /\Aindex\.html?\z/i
            dir = segments[0...-1].join('/')
            fields["path"] = dir unless dir.empty?
          elsif last =~ /\.html?\z/i
            fields["path"] = trimmed.sub(/\.html?\z/i, "")
            aliases = (fields["aliases"]?.as?(Array(String)) || [] of String).dup
            original = "/#{trimmed}"
            aliases << original unless aliases.includes?(original)
            fields["aliases"] = aliases
          elsif last.includes?('.')
            Logger.warn "#{source.empty? ? "" : "#{source}: "}URL #{url.inspect} names a file, not a page; it is not kept as the imported page's path."
          else
            fields["path"] = trimmed
          end
        end

        # Format a Time to the standard frontmatter date format, keeping the
        # source's zone offset — the previous zone-less `%Y-%m-%d %H:%M:%S`
        # dropped the offset, so a `+09:00` post re-parsed as UTC shifted by
        # nine hours in feeds and sort order.
        protected def format_date(time : Time) : String
          Hwaro::Utils::FrontmatterWriter.serialize_time(time)
        end

        # YAML::Any scalar → String: string scalars pass through, anything
        # else falls back to its raw representation. An unquoted date
        # (`title: 2024-05-01`) arrives as a Time; `Time#to_s` would add a
        # midnight time and the importing machine's zone offset, so it goes
        # through the front matter date writer (a bare date stays a bare date).
        protected def yaml_string(value : YAML::Any) : String
          raw = value.raw
          raw.is_a?(Time) ? Utils::FrontmatterWriter.serialize_time(raw) : (value.as_s? || raw.to_s)
        end

        # A front matter `title:` as text, or nil when it is blank or null (the
        # Obsidian Properties template writes a bare `title:`), so callers can
        # fall back to a filename or heading title instead of storing "".
        protected def yaml_title(value : YAML::Any) : String?
          # `title: {{title}}` (an unfilled template placeholder) parses as a
          # nested mapping; its inspect form is not a title.
          return if value.as_h? || value.as_a?
          title = yaml_string(value)
          title.blank? ? nil : title
        end

        # Words of a file stem as a display title (`my-great_post` → "My Great
        # Post"), for sources that fall back to the filename.
        protected def title_from_stem(stem : String) : String
          stem.gsub(/[-_]/, " ").split.map(&.capitalize).join(" ")
        end

        # Slug for an output filename. Emoji- or symbol-only names slugify to
        # "", which `resolve_content_path` rejects, silently dropping the note;
        # those get `safe_slugify`'s deterministic token instead. Blank text
        # stays "" so callers keep their own fallback.
        protected def file_slug(text : String) : String
          slug = Utils::TextUtils.slugify(text)
          slug.empty? && !text.blank? ? Utils::TextUtils.safe_slugify(text) : slug
        end

        # Assign a date-valued frontmatter field that may be a YAML timestamp
        # (already a Time) or a string in any of the lenient `parse_date`
        # formats. An unparseable string leaves `fields[key]` unset.
        protected def assign_date_field(fields : Hash(String, FieldValue), key : String, value : YAML::Any) : Nil
          case raw = value.raw
          when Time
            fields[key] = format_date(raw)
          when String
            parsed = Utils::DateUtils.parse_import(raw)
            fields[key] = format_date(parsed) if parsed
          end
        end

        # Append entries from a list-valued frontmatter field that may be an
        # array of scalars or a comma/space-separated string.
        protected def collect_string_list(value : YAML::Any, into list : Array(String)) : Nil
          case value.raw
          when Array
            # Filter blank items like the string branch below does — an
            # empty array element otherwise became an empty taxonomy term.
            value.as_a.each do |v|
              s = yaml_string(v)
              list << s unless s.blank?
            end
          when String
            value.as_s.split(/[\s,]+/).each { |v| list << v.strip unless v.strip.empty? }
          end
        end

        # First value among `keys` that is present AND non-null. The naive
        # `yaml["a"]? || yaml["b"]?` chain can't express this: YAML::Any is a
        # struct, so a present-but-null key (`pubDate:` with no value) is
        # truthy and silently discards every fallback after it.
        protected def first_present(yaml : YAML::Any, *keys : String) : YAML::Any?
          keys.each do |key|
            value = yaml[key]?
            return value if value && !value.raw.nil?
          end
          nil
        end

        # :ditto:
        protected def first_present(yaml : Hash(YAML::Any, YAML::Any), *keys : String) : YAML::Any?
          keys.each do |key|
            value = yaml[key]?
            return value if value && !value.raw.nil?
          end
          nil
        end
      end
    end
  end
end
