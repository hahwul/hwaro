# Build cache for tracking file changes and avoiding unnecessary rebuilds
#
# Uses file modification times, content checksums, and dependency checksums
# (templates, config) to detect changes. The cache is stored in a JSON file
# for persistence across builds.

require "digest/md5"
require "digest/sha256"
require "json"
require "../../utils/digest_utils"
require "../../utils/file_safe"
require "../../utils/html_stats"
require "../../utils/logger"
require "../../models/config"
require "../../config/options/build_options"

module Hwaro
  module Core
    module Build
      # Represents a cached entry for a file
      struct CacheEntry
        include JSON::Serializable

        property path : String
        property mtime : Int64
        # Source size alongside the mtime: a tool that restores mtimes
        # (`rsync -t`, tar) can bring back the old mtime with new bytes, and
        # a size change then still re-hashes the file. -1 (unknown) for
        # entries written before this field: only their mtime is compared.
        @[JSON::Field(key: "size", emit_null: false)]
        property size : Int64
        property hash : String
        property output_path : String

        # Primary output, alternate formats, then derived files in path-list
        # order. Sizes travel with the entry when its paths are reanchored.
        property output_sizes : Array(Int64)
        @[JSON::Field(key: "template_hash", emit_null: false)]
        property template_hash : String

        @[JSON::Field(key: "config_hash", emit_null: false)]
        property config_hash : String

        # Fingerprint of the merged section [cascade] values that applied to
        # this page when it was built. A parent _index.md cascade edit changes
        # the fingerprint and invalidates the page even though its own source
        # file is untouched.
        @[JSON::Field(key: "cascade_hash", emit_null: false)]
        property cascade_hash : String

        # Fingerprint of the page bundle's colocated asset names (sorted,
        # length-prefixed) as of the build that wrote this entry. Adding or
        # removing a bundle asset changes what `page.assets` renders without
        # touching the page's own source, so it must be part of the cache
        # key. "" for pages with no assets AND for entries written before
        # this field existed — asset-carrying pages rebuild once when
        # upgrading from a legacy cache, asset-less pages don't.
        @[JSON::Field(key: "assets_hash", emit_null: false)]
        property assets_hash : String

        # Fingerprint of the page's git metadata (latest commit hash, lastmod,
        # first_commit — see Render#page_git_hash) as of the build that wrote
        # this entry. With `[git] enabled` a new commit to an unedited file
        # changes `page.updated`/`page.git` and therefore the rendered output
        # even though the source bytes are unchanged, so it must be part of
        # the cache key. "" when the feature is off or the file has no
        # history, AND for legacy entries — so a disabled site never rebuilds
        # because of this field.
        @[JSON::Field(key: "git_hash", emit_null: false)]
        property git_hash : String

        # Fingerprint of what this page renders from OTHER pages, one by one:
        # its prev/next neighbours, series, related posts, translations and
        # ancestors (when its templates read them), the pages it fetches with
        # a literal `get_page(path=...)`, and the URLs its `@/` links resolve
        # to. None of those move this page's own source, and none of them are
        # a listing the global page-set fingerprint gates, so retitling a post
        # left its neighbours' "next: …" link — and every `@/` link to a
        # renamed page — stale on warm builds. "" when the page reads none of
        # them, and for legacy entries: a page that reads none never rebuilds
        # because of this field, while every page that does re-renders once
        # on the first warm build after upgrading (its legacy "" no longer
        # matches).
        @[JSON::Field(key: "relations_hash", emit_null: false)]
        property relations_hash : String

        # Secondary sibling output files this page emitted beyond
        # `output_path` (e.g. `index.json`, `index.xml` — see `[outputs]`).
        # Empty for pages with no extra formats and for every entry written
        # before this feature existed (legacy cache JSON loads with `[]`).
        @[JSON::Field(key: "output_paths", emit_null: false)]
        property output_paths : Array(String)

        # Files this page produced that are NOT its own output: its `aliases`
        # redirect stubs and, for a section, its `/page/N/` pagination pages.
        # Kept apart from `output_paths` on purpose — that list also feeds
        # `changed?` ("a manually deleted sibling forces a rebuild"), and the
        # page count a section paginates into is only known AFTER rendering,
        # so it cannot take part in the decision to render. These paths exist
        # solely so a page that goes away, or stops producing one of them,
        # takes the file with it. Empty for entries written before this field.
        @[JSON::Field(key: "derived_paths", emit_null: false)]
        property derived_paths : Array(String)

        def initialize(
          @path : String,
          @mtime : Int64,
          @hash : String,
          @output_path : String,
          @size : Int64 = -1_i64,
          @template_hash : String = "",
          @config_hash : String = "",
          @cascade_hash : String = "",
          @output_paths : Array(String) = [] of String,
          @assets_hash : String = "",
          @git_hash : String = "",
          @derived_paths : Array(String) = [] of String,
          @relations_hash : String = "",
          @output_sizes : Array(Int64) = [] of Int64,
        )
        end

        # Configuration is shared across thousands of pages. Reuse its JSON
        # spelling only for exact matches. Paths still pass through the JSON
        # escaper, including the relative slices of workspace-local outputs.
        def write_cache_json(buffer : IO::Memory, json : JSON::Builder, root : String, config : String, encoded_config : String) : Nil
          {% for field, index in @type.instance_vars %}
            {% ann = field.annotation(JSON::Field) %}
            {% key = ((ann && ann[:key]) || field).id.stringify %}
            buffer << {{ (index == 0 ? "{" : ",") + "\"" + key + "\":" }}
            {% if key == "config_hash" %}
              if @config_hash == config
                buffer << encoded_config
              else
                json.document { @config_hash.to_json(json) }
              end
            {% elsif key == "output_path" %}
              json.document { write_output_path(json, @output_path, root) }
            {% elsif key == "output_paths" || key == "derived_paths" %}
              paths = @{{ field.name }}
              if paths.empty?
                buffer << "[]"
              else
                json.document { json.array { paths.each { |path| write_output_path(json, path, root) } } }
              end
            {% elsif key == "output_sizes" %}
              if @output_sizes.size == 1
                buffer << '[' << @output_sizes.first << ']'
              else
                json.document { @output_sizes.to_json(json) }
              end
            {% elsif field.type == String %}
              # Optional fingerprints are often empty on every page.
              if @{{ field.name }}.empty?
                buffer << %("")
              else
                json.document { @{{ field.name }}.to_json(json) }
              end
            {% elsif field.type == Int64 %}
              buffer << @{{ field.name }}
            {% else %}
              json.document { @{{ field.name }}.to_json(json) }
            {% end %}
          {% end %}
          buffer << '}'
        end

        private def write_output_path(json : JSON::Builder, path : String, root : String) : Nil
          relative = Utils::PathUtils.relative_path(path, root) { |normalized, offset| normalized.to_slice[offset..] }
          json.string { |io| io.write(relative && !relative.empty? ? relative : path.to_slice) }
        end

        # Allow missing fields when deserializing legacy entries
        def self.new(pull : JSON::PullParser)
          path = ""
          mtime = 0_i64
          size = -1_i64
          hash = ""
          output_path = ""
          # Most entries have only their primary HTML file.
          output_sizes = Array(Int64).new(1)
          template_hash = ""
          config_hash = ""
          cascade_hash = ""
          assets_hash = ""
          git_hash = ""
          relations_hash = ""
          output_paths = [] of String
          derived_paths = [] of String

          pull.read_object do |key|
            case key
            when "path"           then path = pull.read_string
            when "mtime"          then mtime = pull.read_int.to_i64
            when "size"           then size = pull.read_int.to_i64
            when "hash"           then hash = pull.read_string
            when "output_path"    then output_path = pull.read_string
            when "template_hash"  then template_hash = pull.read_string
            when "config_hash"    then config_hash = pull.read_string
            when "cascade_hash"   then cascade_hash = pull.read_string
            when "assets_hash"    then assets_hash = pull.read_string
            when "git_hash"       then git_hash = pull.read_string
            when "relations_hash" then relations_hash = pull.read_string
            when "output_sizes"
              pull.read_array { output_sizes << pull.read_int }
            when "output_paths"
              output_paths.clear
              pull.read_array { output_paths << pull.read_string }
            when "derived_paths"
              derived_paths.clear
              pull.read_array { derived_paths << pull.read_string }
            else pull.skip
            end
          end

          # -1 is the legacy unknown-size sentinel.
          pull.raise("Invalid cache byte count") if size < -1 || output_sizes.any? { |bytes| bytes < -1 }
          # The first slot is always reserved for the primary output.
          # Older entries without sizes remain readable and miss once.
          unless output_sizes.empty? || output_sizes.size == 1 + output_paths.size + derived_paths.size
            pull.raise("Inconsistent cache output sizes")
          end
          # A JSON string can contain NUL, but File and Path reject it.
          # Reject the snapshot before any record reaches the filesystem.
          if path.includes?('\0') || output_path.includes?('\0') ||
             output_paths.any? { |p| p.empty? || p.includes?('\0') } ||
             derived_paths.any? { |p| p.empty? || p.includes?('\0') }
            pull.raise("Invalid cache file name")
          end
          new(path: path, mtime: mtime, hash: hash, output_path: output_path, size: size,
            template_hash: template_hash, config_hash: config_hash, cascade_hash: cascade_hash,
            output_paths: output_paths, assets_hash: assets_hash, git_hash: git_hash,
            derived_paths: derived_paths, relations_hash: relations_hash, output_sizes: output_sizes)
        end
      end

      record ImagePlaceholder, uri : String, color : String, digest : String do
        include JSON::Serializable
      end

      # The automatic excerpt is plain text and a truncation flag. Only keep
      # entries used in this build, including hits shared by identical bodies.
      class ExcerptCache
        alias Entries = Hash(String, Tuple(String, Bool))

        getter entries : Entries
        @checksum = Utils::DigestUtils::Reusable(Digest::SHA256).new

        def initialize(@previous : Entries?, count : Int32? = nil)
          # A warm snapshot knows how many distinct bodies were cacheable.
          # Large repeated bodies and long excerpts can make this much
          # smaller than the number of sources.
          previous = @previous
          capacity = previous && count ? Math.min(previous.size, count) : count
          @entries = Entries.new(initial_capacity: capacity)
        end

        def fetch(markdown : String, & : -> Tuple(String, Bool)) : Tuple(String, Bool)
          key = @checksum.start.update(markdown).hexfinal
          value = @entries[key]? || @previous.try(&.[key]?) || yield
          # A site can configure an arbitrarily long summary. Avoid copying
          # whole articles into the cache.
          @entries[key] = value if value[0].bytesize <= 1024
          value
        end
      end

      # Persistent build metadata stored alongside per-file entries
      struct CacheMetadata
        include JSON::Serializable

        property template_hash : String
        property config_hash : String

        # One site-wide snapshot for explanations, independent of the page
        # cache keys. Older caches only know the aggregate template hash.
        property template_sources : Hash(String, Tuple(String, String))?

        # Fingerprints of the global page/section sets. Listing pages (homepage,
        # section indexes, archives, taxonomy widgets) render content derived
        # from these sets even when their own source is unchanged, so a change
        # here forces those pages to re-render on an incremental build. Default
        # "" so older cache files (without these keys) load and rebuild once.
        @[JSON::Field(key: "page_set_hash", emit_null: false)]
        property page_set_hash : String = ""
        @[JSON::Field(key: "section_set_hash", emit_null: false)]
        property section_set_hash : String = ""

        # hwaro version that wrote this cache. Every hash above fingerprints
        # the *inputs* (sources, templates, config, cascade) — none of them
        # move when only the renderer changes, so a build that fixes how
        # markdown becomes HTML would otherwise never reach a `--cache` site:
        # its pages are unedited, so they stay skipped indefinitely. Treating
        # a version change as a full invalidation costs one cold build per
        # upgrade and makes every future rendering fix actually land.
        #
        # Written by Cache#save (which always stamps the running version, so
        # the in-memory rebuilds in set_global_checksums/set_set_fingerprints
        # cannot drop it) and compared by Cache#load. Default "" so caches
        # written before this field existed invalidate once on upgrade.
        @[JSON::Field(key: "generator_version", emit_null: false)]
        property generator_version : String = ""

        # Output directory this cache was built for, RELATIVE to the project
        # root when it lives inside it. Alternating `-o dist` and `-o preview`
        # from one checkout must invalidate (each tree holds pre-edit files the
        # source hashes would otherwise mark up to date), but merely moving the
        # workspace must NOT — hence relative, not absolute.
        @[JSON::Field(key: "output_dir", emit_null: false)]
        property output_dir : String = ""

        # Resolved directory for a symlinked output. Entry paths still use the
        # configured spelling, which the renderer uses for publishing.
        # An older cache knows only that spelling and must rebuild through a
        # symlink once to establish which target it describes.
        @[JSON::Field(key: "output_target", emit_null: false)]
        property output_target : String? = nil

        # True once a hwaro that spells page URLs in NFC (PermalinkResolver)
        # wrote this cache; stamped by Cache#save like generator_version, and
        # false for older caches. See `Cache#pre_nfc_tree?`.
        @[JSON::Field(key: "nfc_output_names", emit_null: false)]
        property nfc_output_names : Bool = false

        # Output files the last build produced that no cache ENTRY covers: the
        # taxonomy index/term pages, their pagination pages and their feeds.
        # Those have no content file, so nothing else remembers them, and a
        # `--cache` build (which keeps the output directory) left the term page
        # of a tag whose last post was deleted published forever. Stored
        # relative to the output directory so moving the workspace, or
        # switching between an absolute and a relative `-o`, does not strand
        # them. Empty for caches written before this field existed: the first
        # build after an upgrade records the set and prunes from the next one.
        @[JSON::Field(key: "generated_outputs", emit_null: false)]
        property generated_outputs : Array(String) = [] of String

        # Relative paths where content copies took precedence over static
        # files. Nil marks a cache written before overlaps were tracked.
        @[JSON::Field(emit_null: false)]
        property static_content_overlaps : Array(String)? = nil

        # Relative HTML output paths and their selector contributions for
        # [build] write_stats. Nil means the cache predates the index.
        @[JSON::Field(emit_null: false)]
        property html_stats_outputs : Hash(String, Utils::HtmlStats::OutputSelectors)? = nil

        @[JSON::Field(emit_null: false)]
        property excerpts : ExcerptCache::Entries? = nil

        # Published image URL => the LQIP made from the uncompressed
        # resized pixels. Older caches regenerate it once.
        @[JSON::Field(emit_null: false)]
        property image_placeholders : Hash(String, ImagePlaceholder)? = nil

        # Digest of what templates read OUTSIDE the tracked files: the
        # build-derived globals (asset-bundle manifest, auto-include tags and
        # their `?v=`) plus the current value of every recorded render read
        # (`env()` names, `load_data()` files, `resize_image()` sources —
        # see `TemplateEngine.record_render_read`). Only the digest and the
        # read KEYS are stored: an env value may be a secret. "" (a cache
        # written before this existed) compares as unknown, not as a change.
        @[JSON::Field(key: "render_inputs_hash", emit_null: false)]
        property render_inputs_hash : String = ""
        @[JSON::Field(key: "render_input_keys", emit_null: false)]
        property render_input_keys : Array(String) = [] of String

        # Static and bundle copies whose source was linked or had a racy
        # mtime (#859). The next build checks the bytes even if a regular
        # file has taken over the source path with the same stamp.
        @[JSON::Field(key: "racy_copies", emit_null: false)]
        property racy_copies : Array(String) = [] of String

        def initialize(@template_hash : String = "", @config_hash : String = "",
                       @page_set_hash : String = "", @section_set_hash : String = "")
        end
      end

      # Top-level cache JSON structure
      struct CacheData
        include JSON::Serializable

        property metadata : CacheMetadata
        property entries : Array(CacheEntry)

        def initialize(@metadata : CacheMetadata, @entries : Array(CacheEntry))
        end
      end

      # Build cache manager for tracking file changes
      class Cache
        # Default cache filename - uses dot prefix to hide from directory listings
        # and 'hwaro_' prefix to identify it as project-specific cache
        CACHE_FILE = ".hwaro_cache.json"

        # `hwaro serve --cache` keeps its own cache, inside the `.hwaro/`
        # workspace next to the `.hwaro/serve` tree it describes. A cache
        # remembers ONE output directory, and a `--cache` build whose cache
        # names another one takes the cold path — so a shared file made every
        # `hwaro build --cache` after a serve session wipe `public/` and
        # regenerate every OG image and resized image variant.
        SERVE_CACHE_FILE = ".hwaro/serve_cache.json"

        # Racy-git: an mtime only stands in for a file's bytes once it is
        # safely older than the moment the stamp was taken. Filesystems stamp
        # with a coarse clock (ext4 uses the kernel tick, 1-10ms; HFS+ 1s,
        # FAT 2s), so a same-size rewrite inside the tick a stamp was taken
        # in keeps the stamped mtime, and the next warm build served the old
        # output (#857: two builds in one tick, as specs, `serve` and scripts
        # run them). A stamp that is not `stable_mtime?` is not kept; the
        # next build re-hashes the file instead.
        RACY_WINDOW_MS = 2_000_i64

        # Stored in place of an mtime that was not stable when recorded.
        # Never a real mtime, so the next check re-hashes the file.
        UNSTABLE_MTIME = Int64::MIN

        # `now_ms` must be read BEFORE the file is stat'ed and hashed.
        def self.stable_mtime?(mtime_ms : Int64, now_ms : Int64) : Bool
          now_ms - mtime_ms >= RACY_WINDOW_MS
        end

        # The cache file a build with these settings reads and writes.
        def self.path_for(serve_mode : Bool) : String
          serve_mode ? SERVE_CACHE_FILE : CACHE_FILE
        end

        @entries : Hash(String, CacheEntry)
        @rendered_paths = Set(String).new
        @enabled : Bool
        @cache_path : String
        @metadata : CacheMetadata
        @mutex : Mutex

        # Current build's global checksums — set via set_global_checksums
        @current_template_hash : String = ""
        @current_config_hash : String = ""

        # True when this build's template set differs from the one the cache
        # recorded (an edit, an addition or a deletion). Read by outputs that
        # no page's dependency closure covers, such as a deleted feed override.
        getter? templates_changed : Bool = false

        # True when this build discarded every entry for a global reason (a
        # config, output-directory, template-set or render-input change). The
        # Generate phase reads it: "no page re-rendered" stands in for "nothing
        # changed" only when there were pages to re-render.
        getter? globals_invalidated : Bool = false

        # Diagnostic state lives only for this build. The sequential page
        # filter records the first gate that selected each page for rendering.
        getter invalidation_reason : String?
        getter rebuild_reasons : Hash(String, String)?
        getter changed_templates : Hash(String, String)?
        getter page_template_changes : Hash(String, Array(String))?

        # True when in-memory state diverges from what's on disk, so #save
        # can skip rewriting the whole JSON on no-op warm builds. Set under
        # @mutex wherever entries or metadata actually change.
        @dirty : Bool = false

        # True once #load read a metadata-format cache file (see
        # #tracks_output_dir?). A missing, empty, corrupt or legacy-array file
        # leaves it false.
        @loaded : Bool = false

        # Output files an entry recorded on the LAST build and no longer
        # records after this one — a page whose `slug`/`path`/permalink moved
        # keeps its source file (so it keeps its entry) but writes somewhere
        # else, leaving the old file behind on a `--cache` build that never
        # wipes the output directory. Collected under @mutex by #update and
        # drained once by the Finalize phase.
        @orphaned_outputs = [] of String

        # Copies still needing a byte check (see CacheMetadata#racy_copies).
        @copies_to_verify = Set(String).new

        # The workspace an entry's output paths are anchored to. They are
        # absolute in memory (what `OutputGuard.safe_output_path` hands the
        # render) and RELATIVE to this root on disk whenever they lie inside
        # it, like `CacheMetadata#output_dir`: stored absolute, a cache that
        # moved with its workspace (CI restoring it under another checkout
        # path, Docker vs native, a renamed project directory) kept naming
        # the old tree, the Finalize prune refused every path outside the
        # current output directory, and a deleted, drafted or re-slugged
        # page stayed published on every later `--cache` build.
        @root : String

        def initialize(@enabled : Bool = true, @cache_path : String = CACHE_FILE, *, explain : Bool = false)
          @rebuild_reasons = {} of String => String if explain
          @entries = {} of String => CacheEntry
          @metadata = CacheMetadata.new
          @mutex = Mutex.new
          @root = @enabled ? File.expand_path(Dir.current) : ""
          load if @enabled
        end

        # In-memory form of an output path a caller passed to #update: the
        # render's own output is absolute already, alias stubs and `/page/N/`
        # files arrive spelled relative to the working directory.
        private def anchored(path : String) : String
          path.empty? || Utils::PathUtils.absolute?(path) ? path : File.expand_path(path, @root)
        end

        # `entry` (a struct copy) with every output path it records mapped.
        private def map_output_paths(entry : CacheEntry, & : String -> String) : CacheEntry
          entry.output_path = yield entry.output_path
          entry.output_paths = entry.output_paths.map { |path| yield path } unless entry.output_paths.empty?
          entry.derived_paths = entry.derived_paths.map { |path| yield path } unless entry.derived_paths.empty?
          entry
        end

        # Back to the in-memory form, anchored to where the workspace is NOW.
        # A plain join on POSIX: the writer strips the root off an
        # already-canonical path, so there is nothing to normalize, and this
        # runs for every entry of every warm build. (Windows expands, to get
        # its own separators back.) Absolute paths — an output directory
        # outside the workspace, or a cache written before paths were stored
        # relative — pass through.
        private def reanchored(entry : CacheEntry) : CacheEntry
          map_output_paths(entry) do |path|
            # A persisted parent component must be resolved before
            # foreign_outputs? compares the path to its recorded root.
            next File.expand_path(path, @root) if path.includes?("..")
            next path if path.empty? || Utils::PathUtils.absolute?(path)
            {% if flag?(:windows) %}
              File.expand_path(path, @root)
            {% else %}
              File.join(@root, path)
            {% end %}
          end
        end

        # True when an entry names an output outside the directory the cache
        # says it was built for: a cache written with absolute paths whose
        # workspace has since moved. Nothing it records can be pruned (or
        # trusted to exist), so #load treats it like a missing cache.
        private def foreign_outputs? : Bool
          return false if @metadata.output_dir.empty?
          output_root = File.expand_path(@metadata.output_dir, @root)
          @entries.each_value.any? do |entry|
            (!entry.output_path.empty? && !Utils::PathUtils.within?(entry.output_path, output_root)) ||
              entry.output_paths.any? { |file| !Utils::PathUtils.within?(file, output_root) } ||
              entry.derived_paths.any? { |file| !Utils::PathUtils.within?(file, output_root) }
          end
        end

        # Set the current build's template and config checksums.
        # A config change always invalidates all entries. A template change
        # invalidates all entries only when `invalidate_on_template_change`
        # is true — with template dependency tracking active, the builder
        # passes false and per-page closure hashes (see `changed?`) decide
        # which pages a template edit actually affects.
        def set_global_checksums(template_hash : String, config_hash : String, invalidate_on_template_change : Bool = true, output_dir : String = "")
          @current_template_hash = template_hash
          @current_config_hash = config_hash

          return unless @enabled

          invalidated = false
          output_key, output_target = Cache.output_dir_identity(output_dir)
          @templates_changed = !@metadata.template_hash.empty? && @metadata.template_hash != template_hash

          output_dir_changed = false
          if !@metadata.output_dir.empty? && !output_key.empty? &&
             {@metadata.output_dir, @metadata.output_target} != {output_key, output_target}
            Logger.info "  Cache: output directory changed — invalidating all entries."
            @invalidation_reason ||= "output_directory_changed"
            invalidated = true
            output_dir_changed = true
          end

          if invalidate_on_template_change && !@metadata.template_hash.empty? && @metadata.template_hash != template_hash
            Logger.info "  Cache: templates changed — invalidating all entries."
            @invalidation_reason ||= "templates_changed"
            invalidated = true
          end

          if !@metadata.config_hash.empty? && @metadata.config_hash != config_hash
            Logger.info "  Cache: config changed — invalidating all entries."
            @invalidation_reason ||= "config_changed"
            invalidated = true
          end

          if output_dir_changed
            # Neither page paths nor relative generated claims from the old
            # tree can prove ownership in the new one. Even an absolute page
            # path could appear to belong to the new tree if the roots nest.
            @mutex.synchronize do
              @entries.clear
              @orphaned_outputs.clear
              @metadata.generated_outputs = [] of String
              @metadata.html_stats_outputs = nil
              @metadata.image_placeholders = nil
            end
          elsif invalidated
            @mutex.synchronize { discard_entries_recording_outputs }
          end
          @globals_invalidated = invalidated

          if invalidated || @metadata.template_hash != template_hash || @metadata.config_hash != config_hash
            @dirty = true
          end
          # Update the two hashes IN PLACE rather than rebuilding the struct.
          # A rebuild resets every field the constructor doesn't take, so each
          # new piece of metadata had to be hand-carried across this line (the
          # page/section-set fingerprints the render phase compares against,
          # the output dir, and now the generated-output list the Finalize
          # phase prunes from) — and the next one added would silently be
          # dropped instead.
          @metadata.template_hash = template_hash
          @metadata.config_hash = config_hash
          unless output_key.empty?
            @metadata.output_dir = output_key
            @metadata.output_target = output_target
          end
        end

        # Called after set_global_checksums, before the sequential page filter.
        # Do not hash files again or reconstruct the snapshot on warm hits.
        def record_template_sources(paths : Hash(String, String), & : -> Hash(String, Tuple(String, String))) : Nil
          previous = @metadata.template_sources
          # The renderer hashes logical names and contents. An extension
          # change alone must refresh the diagnostic paths without invalidating pages.
          if previous && !@templates_changed && previous.size == paths.size
            same_paths = paths.all? do |name, path|
              stored = previous[name]?.try(&.[0])
              stored == path || (path.includes?('\\') && stored == Path[path].to_posix.to_s)
            end
            return if same_paths
          end
          current = yield
          if previous && @rebuild_reasons
            changed = {} of String => String
            previous.each { |name, pair| changed[name] = pair[0] unless current.has_key?(name) }
            current.each do |name, (path, digest)|
              changed[name] = path unless previous[name]?.try(&.[1]) == digest
            end
            @changed_templates = changed unless changed.empty?
          end
          @metadata.template_sources = current
          @dirty = true
        end

        def record_page_template_changes(path : String, files : Array(String)) : Nil
          return if files.empty?
          (@page_template_changes ||= {} of String => Array(String))[path] = files
        end

        # The render reads the last build recorded (see
        # `CacheMetadata#render_input_keys`).
        def render_input_keys : Array(String)
          @mutex.synchronize { @metadata.render_input_keys.dup }
        end

        # The render-inputs digest the last build recorded.
        def render_inputs_hash : String
          @mutex.synchronize { @metadata.render_inputs_hash }
        end

        # Compare the current render-inputs digest (computed over
        # `render_input_keys`) with the last build's. A change invalidates
        # every entry, like a config edit: the reads are global, and a cached
        # page cannot say which of them it made. Returns true when it did.
        def check_render_inputs(digest : String) : Bool
          return false unless @enabled
          @mutex.synchronize do
            stored = @metadata.render_inputs_hash
            next false if stored.empty? || stored == digest
            Logger.info "  Cache: template inputs (env, load_data, images, assets) changed — invalidating all entries."
            @invalidation_reason ||= "render_inputs_changed"
            discard_entries_recording_outputs
            @globals_invalidated = true
            @dirty = true
            true
          end
        end

        # Persist this build's render-inputs digest and the read keys it
        # covers; marks the cache dirty only when either moved.
        def record_render_inputs(digest : String, keys : Array(String)) : Nil
          return unless @enabled
          @mutex.synchronize do
            next if @metadata.render_inputs_hash == digest && @metadata.render_input_keys == keys
            @metadata.render_inputs_hash = digest
            @metadata.render_input_keys = keys
            @dirty = true
          end
        end

        # Does this cache describe what is sitting in `output_dir` right now?
        #
        # A `--cache` build keeps the output directory and prunes only what
        # the cache remembers writing there, so it is only as good as that
        # memory. With no usable record — no cache file, a corrupt one (whose
        # warning promises a rebuild from scratch), a legacy one, or one last
        # written for a DIFFERENT output directory — a page deleted since the
        # tree was written stayed published, with its alias stubs and tag
        # pages, on every later warm build. The Initialize phase takes the
        # cold path instead when this is false. Asked before
        # `set_global_checksums`, which re-stamps `output_dir`.
        def tracks_output_dir?(output_dir : String) : Bool
          return false unless @enabled && @loaded
          key, target = Cache.output_dir_identity(output_dir)
          !key.empty? && {@metadata.output_dir, @metadata.output_target} == {key, target}
        end

        # The tree was written by a hwaro that spelled page URLs the way the
        # file system stored the source name, and some of them were not NFC.
        # Rebuilding into it cannot converge on APFS, which matches names
        # normalization-insensitively but keeps the spelling it has: the NFC
        # page lands in the old NFD directory, and pruning the old spelling
        # deletes the new file. So `load` drops such a cache, and the build
        # rebuilds the tree from empty, once.
        private def pre_nfc_tree? : Bool
          return false if @metadata.nfc_output_names
          @entries.each_value.any? { |entry| !entry.output_path.ascii_only? && !entry.output_path.unicode_normalized?(:nfc) }
        end

        # Write-ahead invalidation: the file on disk stops describing the
        # output directory the moment a build starts rewriting it, and only a
        # successful Finalize `save` (forced by the dirty flag) vouches for it
        # again. A build that dies mid-render otherwise leaves the previous
        # build's hashes next to half-rewritten pages, and reverting the edit
        # that broke it makes every hash match again — a warm build then
        # trusts output it never produced.
        def invalidate_on_disk : Nil
          return unless @enabled
          File.delete?(@cache_path)
          @dirty = true
        rescue File::Error
          @dirty = true
        end

        # JSON::PullParser reads one character at a time. Walk ASCII runs in
        # File's existing buffer, then let File decode and validate non-ASCII
        # characters, including ones split across buffer refills. The parser
        # has exclusive use of the file until the enclosing block closes it.
        private class CacheInput < IO
          @bytes = Bytes.empty
          @offset = 0

          def initialize(@file : File)
          end

          def read_char : Char?
            if @offset == @bytes.size
              sync_cursor
              @bytes = @file.peek
              return if @bytes.empty?
            end

            byte = @bytes[@offset]
            if byte < 0x80
              @offset += 1
              byte.chr
            else
              sync_cursor
              @file.read_char
            end
          end

          def read(slice : Bytes) : Int32
            sync_cursor
            @file.read(slice)
          end

          def write(slice : Bytes) : Nil
            raise IO::Error.new("Cache input is read-only")
          end

          private def sync_cursor : Nil
            @file.skip(@offset)
            @bytes = Bytes.empty
            @offset = 0
          end
        end

        # A build WITHOUT `--cache` rewrites `output_dir` and never touches the
        # cache file, which keeps describing the tree as it was: the next
        # `--cache` build then keeps the new output (drafts, minified or
        # other-base-url pages) and skips every page whose hashes still match.
        # Drop the file when it describes this output directory; a cache for
        # another one is none of this build's business.
        def self.discard_if_tracking(output_dir : String, cache_path : String = CACHE_FILE) : Nil
          return unless File.file?(cache_path)
          key, target = output_dir_identity(output_dir)
          return if key.empty?
          metadata = File.open(cache_path) do |file|
            read_cache_object(JSON::PullParser.new(CacheInput.new(file)), TrackedOutput) { |pull| pull.skip }
          end
          stored = metadata[:output_dir]
          if stored == key || (metadata[:output_target] || stored) == (target || key)
            File.delete(cache_path)
          end
        rescue JSON::ParseException | JSON::SerializableError | InvalidByteSequenceError | IO::Error
          # Unreadable or legacy: tracks_output_dir? is already false for it.
        end

        private alias TrackedOutput = NamedTuple(template_hash: String, config_hash: String, output_dir: String, output_target: String?)

        # Both a full load and the output ownership check need the same
        # envelope. Let the latter skip the entries and large metadata tables.
        protected def self.read_cache_object(pull : JSON::PullParser, metadata_type : T.class, & : JSON::PullParser ->) : T forall T
          metadata = nil
          has_entries = false
          pull.read_object do |field|
            case field
            when "metadata"
              pull.raise("Duplicate cache metadata") if metadata
              metadata = metadata_type.new(pull)
            when "entries"
              pull.raise("Duplicate cache entries array") if has_entries
              pull.raise("Expected an entries array") unless pull.kind.begin_array?
              has_entries = true
              yield pull
            else
              pull.skip
            end
          end
          pull.raise("Missing cache entries") unless has_entries
          metadata || pull.raise("Missing cache metadata")
        end

        # Has the global page set (content page metadata that listings render —
        # path/url/title/date/weight/draft/section) changed since last build?
        def page_set_changed?(fingerprint : String) : Bool
          @metadata.page_set_hash != fingerprint
        end

        # Has the section set (section metadata that nav/menus render) changed?
        def section_set_changed?(fingerprint : String) : Bool
          @metadata.section_set_hash != fingerprint
        end

        # Record the current page/section-set fingerprints so the next build can
        # detect a change; marks the cache dirty when either value moves.
        def record_set_fingerprints(page_set : String, section_set : String) : Nil
          return unless @enabled
          if @metadata.page_set_hash != page_set || @metadata.section_set_hash != section_set
            @dirty = true
          end
          @metadata.page_set_hash = page_set
          @metadata.section_set_hash = section_set
        end

        private def output_change(path : String, size : Int64?) : String?
          info = File.info?(path)
          return "output_missing" unless info && info.file?
          "output_size_changed" if size && info.size != size
        end

        # Size the two cold indexes before parallel writers start. Growing
        # the entry table copies every CacheEntry while holding @mutex.
        # Never replace a populated index or lose pending size checks.
        def reserve_render_entries(count : Int32) : Nil
          return unless @enabled && count > 0
          @mutex.synchronize do
            return unless @entries.empty? && @rendered_paths.empty?
            @entries = Hash(String, CacheEntry).new(initial_capacity: count)
            @rendered_paths = Set(String).new(initial_capacity: count)
          end
        end

        # The sequential filter runs before render workers start recording
        # entries. An empty snapshot misses every source with the same reason.
        def empty_rebuild_reason : String?
          @mutex.synchronize { missing_entry_reason if @entries.empty? }
        end

        private def missing_entry_reason : String
          @invalidation_reason || "no_entry"
        end

        # Return the filter decision so each successful gate can exit immediately.
        def select_for_rebuild(path : String, reason : String) : Bool
          @rebuild_reasons.try { |reasons| reasons[path] = reason }
          true
        end

        def changed?(*args, **options) : Bool
          !change_reason(*args, **options).nil?
        end

        # Check if a file has changed since last build.
        # `template_hash` is the page's template closure fingerprint; nil
        # skips the comparison (non-page entries, or dependency tracking off).
        # `extra_outputs` are secondary sibling output files (see `[outputs]`)
        # that must also still exist on disk — a manually deleted `index.json`
        # forces a rebuild just like a deleted `index.html` does.
        def change_reason(file_path : String, output_path : String = "", cascade_hash : String = "", template_hash : String? = nil, extra_outputs : Array(String) = [] of String, assets_hash : String = "", git_hash : String = "", relations_hash : String = "", *, source_digest : String? = nil) : String?
          return "disabled" unless @enabled

          entry, pending = @mutex.synchronize { {@entries[file_path]?, @rendered_paths.includes?(file_path)} }
          return missing_entry_reason unless entry

          # A parent section's [cascade] changed what this page inherits —
          # the source file is unchanged but the rendered output isn't.
          return "cascade_changed" if entry.cascade_hash != cascade_hash

          # The bundle's colocated asset set changed (file added/removed) —
          # `page.assets` renders differently though the source is untouched.
          # Legacy entries store "" here, so an asset-carrying page rebuilds
          # once after upgrading (same handling as cascade_hash).
          return "assets_changed" if entry.assets_hash != assets_hash

          # The file's git history moved (a new commit touched it) — with
          # `[git]` enabled the page's lastmod/commit fields render differently
          # though the source bytes are byte-for-byte the same.
          return "git_changed" if entry.git_hash != git_hash

          # A page this one renders something of (a neighbour's title, a
          # translation, an `@/` link target's URL) changed — see
          # CacheEntry#relations_hash.
          return "relations_changed" if entry.relations_hash != relations_hash

          # A template in this page's dependency closure changed.
          if template_hash && entry.template_hash != template_hash
            return "template_changed"
          end

          # Use the same stat that detects missing files to catch truncation.
          # Legacy entries have no sizes and re-render once. Compare against
          # this checkout's paths, since the cache can move with the project.
          sizes = entry.output_sizes
          # Source-only lookups have no output to verify, even for a
          # legacy entry with no size metadata.
          unless pending || (output_path.empty? && extra_outputs.empty? && entry.derived_paths.empty?)
            return "output_metadata_missing" if sizes.size != 1 + entry.output_paths.size + entry.derived_paths.size
          end
          unless output_path.empty?
            output_change(output_path, sizes[0]?).try { |reason| return reason }
          end
          extra_outputs.each_with_index do |path, i|
            output_change(path, sizes[i + 1]?).try { |reason| return reason }
          end
          entry.derived_paths.each_with_index do |path, i|
            output_change(path, sizes[1 + entry.output_paths.size + i]?).try { |reason| return reason }
          end

          # Size alone cannot distinguish a relocated page or a different
          # sibling format from an unrelated file already at that path.
          unless output_path.empty? && extra_outputs.empty?
            return "output_path_changed" unless output_path.empty? || anchored(output_path) == entry.output_path
            return "output_path_changed" unless extra_outputs.size == entry.output_paths.size
            extra_outputs.each_with_index do |path, i|
              return "output_path_changed" unless anchored(path) == entry.output_paths[i]
            end
          end

          # Fast path: check modification time first
          begin
            now = Time.utc.to_unix_ms
            # The same stat detects a deleted source or dangling link.
            return "source_missing" unless info = File.info?(file_path)
            current_mtime = info.modification_time.to_unix_ms
            if source_digest || current_mtime != entry.mtime || (entry.size >= 0 && info.size != entry.size)
              current_hash = source_digest || compute_file_hash(file_path)
              return "source_changed" if current_hash != entry.hash

              # An identical touch can restore the fast path. An observed
              # digest marks a racy or linked read, so check again next time
              # even if a regular file takes over the source path.
              mtime = !source_digest && Cache.stable_mtime?(current_mtime, now) ? current_mtime : UNSTABLE_MTIME
              return if entry.mtime == mtime && entry.size == info.size

              entry.mtime = mtime
              entry.size = info.size.to_i64
              @mutex.synchronize do
                @entries[file_path] = entry
                @dirty = true
              end
              return
            end
          rescue ex
            Logger.debug "Cache: failed to read mtime for #{file_path}: #{ex.message}"
            return "source_unreadable"
          end

          nil
        end

        # Secondary output files (beyond the primary HTML output) recorded for
        # `file_path` on the last build, or `[]` when the entry has none (or
        # doesn't exist). Used to detect a manually deleted sibling format
        # file and to locate stale files when a page's source is removed
        # (see `Builder#stale_outputs_for_removed`).
        def output_paths_for(file_path : String) : Array(String)
          @mutex.synchronize { @entries[file_path]?.try(&.output_paths) || [] of String }
        end

        # Files this page wrote BESIDES its own output on the last build — its
        # `aliases` redirect stubs and a section's `/page/N/` pagination pages
        # (see `CacheEntry#derived_paths`). They are produced only by a render,
        # so a caller that needs to know whether something else has since
        # overwritten one has to ask for them by name.
        def derived_paths_for(file_path : String) : Array(String)
          @mutex.synchronize { @entries[file_path]?.try(&.derived_paths) || [] of String }
        end

        # The source-less generated outputs the LAST build recorded, and the
        # setter the current build's Finalize phase persists through. Paths are
        # stored relative to the output directory; callers rejoin them.
        def previous_generated_outputs : Array(String)
          @mutex.synchronize { @metadata.generated_outputs.dup }
        end

        # Hand the displaced list to Finalize for pruning. On an unchanged
        # build there is no list to copy or membership index to construct.
        def record_generated_outputs(paths : Array(String)) : Array(String)?
          return unless @enabled
          @mutex.synchronize do
            previous = @metadata.generated_outputs
            next if previous == paths
            @metadata.generated_outputs = paths
            @dirty = true
            previous
          end
        end

        def static_content_overlaps : Array(String)?
          @mutex.synchronize { @metadata.static_content_overlaps }
        end

        def record_static_content_overlaps(paths : Array(String)) : Nil
          @mutex.synchronize do
            next if @metadata.static_content_overlaps == paths
            @metadata.static_content_overlaps = paths
            @dirty = true
          end
        end

        def image_placeholders : Hash(String, ImagePlaceholder)?
          @mutex.synchronize { @metadata.image_placeholders }
        end

        def record_image_placeholders(entries : Hash(String, ImagePlaceholder)?) : Nil
          return unless @enabled
          @mutex.synchronize do
            next if @metadata.image_placeholders == entries
            @metadata.image_placeholders = entries
            @dirty = true
          end
        end

        # Only a full CLI build owns a complete pass. The global config
        # checksum covers Markdown settings, summary length and ellipsis.
        def excerpt_cache(count : Int32? = nil) : ExcerptCache?
          return if !@enabled || @current_config_hash.empty?
          ExcerptCache.new(@globals_invalidated ? nil : @metadata.excerpts, count)
        end

        def record_excerpts(excerpts : ExcerptCache) : Nil
          entries = excerpts.entries unless excerpts.entries.empty?
          @mutex.synchronize do
            next if @metadata.excerpts == entries
            @metadata.excerpts = entries
            @dirty = true
          end
        end

        def html_stats_outputs : Hash(String, Utils::HtmlStats::OutputSelectors)?
          @mutex.synchronize { @metadata.html_stats_outputs }
        end

        def record_html_stats_outputs(outputs : Hash(String, Utils::HtmlStats::OutputSelectors)?) : Nil
          return unless @enabled
          @mutex.synchronize do
            next if @metadata.html_stats_outputs == outputs
            @metadata.html_stats_outputs = outputs
            @dirty = true
          end
        end

        # Output files recorded by an entry this build then replaced — see
        # `@orphaned_outputs`. Drained: a second call returns nothing.
        def take_orphaned_outputs : Array(String)
          @mutex.synchronize do
            taken = @orphaned_outputs
            @orphaned_outputs = [] of String
            taken
          end
        end

        # Drop every entry whose source path is NOT in `live_paths` and return
        # the output files those entries recorded.
        #
        # A `--cache` build keeps the output directory between runs (a cold
        # build wipes it), and nothing else notices that a page went away: the
        # render phase only walks pages that still exist. So `rm
        # content/posts/old.md && hwaro build --cache` left /posts/old/ in
        # `public/` — still served, still deployed — and the same held for a
        # renamed source, a post flipped to `draft`, one that passed its
        # `expires` date, and `render = false`. Each entry knows the primary
        # file it wrote plus its `[outputs]` siblings, so the entries no live
        # page claims name exactly the files to remove.
        #
        # Callers filter the result against the outputs the CURRENT site
        # claims before deleting: a source renamed onto the same output URL
        # (foo.md -> foo/index.md) leaves an orphan entry pointing at a file
        # this very build rewrote.
        def prune_entries_not_in(live_paths : Set(String)) : Array(String)
          stale = [] of String
          return stale unless @enabled
          @mutex.synchronize do
            @entries.reject! do |path, entry|
              next false if live_paths.includes?(path)
              stale << entry.output_path unless entry.output_path.empty?
              stale.concat(entry.output_paths)
              stale.concat(entry.derived_paths)
              @dirty = true
              true
            end
          end
          stale
        end

        # Update cache entry for a file.
        # `template_hash` is the page's template closure fingerprint; nil
        # stores the global templates checksum (non-page entries).
        # `output_paths` are the secondary sibling output files this page
        # emitted (see `[outputs]`); empty when the feature isn't in use.
        # `source_read` is the page's Page#source_read: the entry then
        # describes the bytes the render read, not whatever the file holds by
        # now (#859). A racy read stores its own digest; a file whose stamp
        # moved since the read stores a hash that never matches, so the next
        # build re-renders it.
        #
        # Every call follows a render that just wrote this page's output, so
        # it ALWAYS replaces the entry: one page has one writer per build,
        # and the previous entry describes a render that is no longer on
        # disk. Kept — because the source's mtime went backwards (`rsync -a`,
        # `tar`, `cp -p`), or because the source was briefly gone or
        # unreadable — it matched again as soon as the old inputs came back,
        # and the page stayed on the other render's output for good. A
        # source that cannot be described is recorded with a hash that never
        # matches: the next build re-renders it, or, when it never comes
        # back, still finds the files to remove.
        # Thread-safe: protected by mutex for concurrent parallel builds.
        def update(file_path : String, output_path : String = "", cascade_hash : String = "", template_hash : String? = nil, output_paths : Array(String) = [] of String, assets_hash : String = "", git_hash : String = "", derived_paths : Array(String) = [] of String, relations_hash : String = "", source_read : {Int64, Int64, String?}? = nil, *, cold_source_digest : String? = nil)
          return unless @enabled

          output_path = anchored(output_path)
          output_paths = output_paths.map { |path| anchored(path) }
          derived_paths = derived_paths.map { |path| anchored(path) }
          effective_template_hash = template_hash || @current_template_hash

          mtime = UNSTABLE_MTIME
          size = -1_i64
          content_hash = ""
          stable = false
          begin
            now = Time.utc.to_unix_ms
            info = File.info(file_path)
            mtime = info.modification_time.to_unix_ms
            size = info.size.to_i64
            read_digest = source_read.try(&.[2])
            edited_since_read = source_read && read_digest.nil? && {source_read[0], source_read[1]} != {mtime, size}

            # A racy or edited source always needs a new entry. A parser
            # digest from an empty cache also makes the locked reuse
            # probe unnecessary. The stamp check above still applies.
            unless read_digest || edited_since_read || (source_read && cold_source_digest)
              @mutex.synchronize do
                existing = @entries[file_path]?
                if existing && existing.mtime == mtime && existing.size == size && existing.output_path == output_path &&
                   existing.cascade_hash == cascade_hash && existing.template_hash == effective_template_hash &&
                   existing.output_paths == output_paths && existing.assets_hash == assets_hash &&
                   existing.git_hash == git_hash && existing.derived_paths == derived_paths &&
                   existing.relations_hash == relations_hash
                  @rendered_paths << file_path
                  return
                end
              end
            end

            # Compute hash outside the lock to minimize contention
            unless edited_since_read
              # Only reuse the cold parser's digest behind the same stamp
              # check as a stable read. Linked/racy reads keep their own
              # digest and must never acquire a trusted mtime here.
              content_hash = read_digest || (source_read ? cold_source_digest : nil) || compute_file_hash(file_path)
              stable = Cache.stable_mtime?(mtime, now) && read_digest.nil?
            end
          rescue ex
            Logger.debug "Cache: failed to describe #{file_path}, it re-renders next build: #{ex.message}"
            content_hash = ""
            stable = false
          end

          entry = CacheEntry.new(
            path: file_path,
            mtime: stable ? mtime : UNSTABLE_MTIME,
            size: size,
            hash: content_hash,
            output_path: output_path,
            template_hash: effective_template_hash,
            config_hash: @current_config_hash,
            cascade_hash: cascade_hash,
            output_paths: output_paths,
            assets_hash: assets_hash,
            git_hash: git_hash,
            derived_paths: derived_paths,
            relations_hash: relations_hash,
          )

          @mutex.synchronize do
            if previous = @entries.put(file_path, entry) { nil }
              # Most pages only own their primary output. Avoid copying
              # both sets of paths while the other workers wait.
              {previous.output_paths, previous.derived_paths}.each do |paths|
                paths.each { |old| retire_output(old, output_path, output_paths, derived_paths) }
              end
              retire_output(previous.output_path, output_path, output_paths, derived_paths)
            end
            @rendered_paths << file_path
            @dirty = true
          end
        end

        # Caller holds @mutex. A file can change roles between renders.
        private def retire_output(old : String, primary : String, outputs : Array(String), derived : Array(String)) : Nil
          return if old.empty? || old == primary || outputs.includes?(old) || derived.includes?(old)
          @orphaned_outputs << old
        end

        # Remove entry from cache
        def invalidate(file_path : String)
          @mutex.synchronize do
            @dirty = true if @entries.delete(file_path)
          end
        end

        # Clear all cache entries
        def clear
          @mutex.synchronize do
            @invalidation_reason = "full_rebuild"
            produced = @metadata.generated_outputs
            output_dir = @metadata.output_dir
            output_target = @metadata.output_target
            discard_entries_recording_outputs
            @metadata = CacheMetadata.new
            # Keep the cleanup records and the directory they belong to.
            # A full rebuild may still prune retired outputs from this tree.
            @metadata.output_dir = output_dir
            @metadata.output_target = output_target
            @metadata.generated_outputs = produced
            @dirty = true
          end
          File.delete(@cache_path) if File.exists?(@cache_path)
        end

        # Drop every entry, remembering the files they recorded so the Finalize
        # phase can still tell what the last build produced.
        #
        # A config/template/output-dir change (and `--full`) invalidates the
        # whole cache, and with the entries went the only record of what was
        # written last time: after `per_page = 2` became `3`, the `/page/N/`
        # file the section no longer fills stayed published. The build re-adds
        # an entry for everything it still produces, and Finalize filters this
        # list against those, so only the genuinely-gone files are deleted.
        # Caller holds @mutex.
        private def discard_entries_recording_outputs : Nil
          @entries.each_value do |entry|
            @orphaned_outputs << entry.output_path unless entry.output_path.empty?
            @orphaned_outputs.concat(entry.output_paths)
            @orphaned_outputs.concat(entry.derived_paths)
          end
          @entries.clear
          @rendered_paths.clear
        end

        # Output files recorded by the remaining entries. Before Finalize,
        # include_replaced also counts files from entries already replaced
        # during this build, so a writer can recognize them as build output.
        def current_output_files(*, include_replaced : Bool = false) : Set(String)
          files = Set(String).new
          @mutex.synchronize do
            @entries.each_value do |entry|
              files << entry.output_path unless entry.output_path.empty?
              entry.output_paths.each { |path| files << path }
              entry.derived_paths.each { |path| files << path }
            end
            files.concat(@orphaned_outputs) if include_replaced
          end
          files
        end

        # AMP, CSP and the 404 template can rewrite a page or alias after
        # render. Measure only freshly rendered entries, after all writers
        # finish, so a cache hit never legitimizes a damaged file.
        private def record_output_sizes : Nil
          @rendered_paths.each do |path|
            next unless entry = @entries[path]?
            sizes = Array(Int64).new(1 + entry.output_paths.size + entry.derived_paths.size)
            sizes << (entry.output_path.empty? ? -1_i64 : (File.info?(entry.output_path).try(&.size) || -1_i64))
            entry.output_paths.each { |file| sizes << (File.info?(file).try(&.size) || -1_i64) }
            entry.derived_paths.each { |file| sizes << (File.info?(file).try(&.size) || -1_i64) }
            next if entry.output_sizes == sizes
            entry.output_sizes = sizes
            @entries[path] = entry
            @dirty = true
          end
          @rendered_paths.clear
        end

        # Save cache to disk using atomic write (temp file + rename)
        # to prevent corruption from partial writes (e.g. disk full, crash).
        # No-op when nothing changed since load — a warm all-hits build
        # otherwise re-serializes every entry just to write identical bytes.
        def save
          return unless @enabled
          @mutex.synchronize do
            record_output_sizes
            racy_copies = @copies_to_verify.to_a.sort!
            if racy_copies != @metadata.racy_copies
              @metadata.racy_copies = racy_copies
              @dirty = true
            end
            return unless @dirty
            # Stream the on-disk CacheData shape directly. A preview edit
            # changes very few entries, but an Array(CacheEntry) snapshot
            # copied every struct on the site. Keep the lock through rename
            # so an update cannot race iteration or lose its dirty flag.
            begin
              parent = File.dirname(@cache_path)
              Utils::FileSafe.mkdir_p(parent) unless Dir.exists?(parent)
              Utils::FileSafe.atomic_write(@cache_path) { |io| write_cache(io) }
              @dirty = false
            rescue ex
              Logger.warn "Cache: failed to save cache file: #{ex.message}"
            end
          end
        end

        private def write_cache(io : IO) : Nil
          # Stamp only the persisted copy (CacheMetadata is a struct).
          stamped = @metadata
          stamped.generator_version = Hwaro::VERSION
          stamped.nfc_output_names = true
          io << %({"metadata":)
          stamped.to_json(io)
          io << %(,"entries":[)
          # JSON::Builder#document flushes its sink. Batch the fields in
          # memory so the file sees a write per chunk, not per field.
          buffer = IO::Memory.new(IO::DEFAULT_BUFFER_SIZE)
          json = JSON::Builder.new(buffer)
          encoded_config = stamped.config_hash.to_json
          first = true
          @entries.each_value do |entry|
            buffer << ',' unless first
            first = false
            entry.write_cache_json(buffer, json, @root, stamped.config_hash, encoded_config)
            if buffer.size >= IO::DEFAULT_BUFFER_SIZE
              io.write(buffer.to_slice)
              buffer.clear
            end
          end
          io.write(buffer.to_slice)
          io << "]}"
        end

        # A new build in a serve session may keep output even with caching
        # disabled. Carry the pending byte checks with the preserved files.
        def inherit_copy_checks(previous : Cache) : Nil
          previous.@mutex.synchronize { @copies_to_verify.concat(previous.@copies_to_verify) }
        end

        # A link can resolve to different bytes under the same stamp, just
        # like a same-size rewrite within a timestamp tick. Verify linked and
        # racy copies now and once more after the source becomes regular and
        # settled. The caller compares the bytes or copies again.
        def copy_stamp_trusted?(dest : String, src_mtime_ms : Int64, now_ms : Int64, *, source_linked : Bool = false) : Bool
          verify = source_linked || !Cache.stable_mtime?(src_mtime_ms, now_ms)
          @mutex.synchronize do
            if verify
              @copies_to_verify << dest
              false
            else
              !@copies_to_verify.delete(dest)
            end
          end
        end

        # Build the index directly from the stream. Keep it local until the
        # document has parsed so a truncated file cannot publish partial paths.
        # StringBased can slice unescaped values directly. Bound the
        # extra live buffer independently of site size, even if a writer
        # grows the file during the read. Keep streaming larger caches.
        private SNAPSHOT_BUFFER_LIMIT = 4 * 1024 * 1024

        private def snapshot_parser(file : File, size : Int64) : JSON::PullParser
          if size <= SNAPSHOT_BUFFER_LIMIT
            text = file.read_string(size.to_i)
            return JSON::PullParser.new(text) if text.valid_encoding? && file.read_byte.nil?
            file.rewind
          end
          JSON::PullParser.new(CacheInput.new(file))
        end

        private def read_snapshot(pull : JSON::PullParser, size : Int64)
          # A resize copies every CacheEntry struct. Round the typical
          # 500–600 bytes per entry up to allow for metadata and long
          # paths. Bound the hint even for a huge or truncated snapshot.
          capacity = Math.min(size // 768, 4096).to_i
          entries = Hash(String, CacheEntry).new(initial_capacity: capacity)
          if pull.kind.begin_array?
            # Legacy arrays stored absolute paths and carry no metadata.
            pull.read_array do
              entry = CacheEntry.new(pull)
              pull.raise("Missing cache source path") if entry.path.empty?
              entries[entry.path] = entry
            end
            return {nil, entries}
          end

          metadata = Cache.read_cache_object(pull, CacheMetadata) do |array|
            # A build repeats its configuration on every page, and adjacent
            # pages often share a template. Share equal immutable strings
            # without retaining a separate table of all distinct hashes.
            previous = nil
            array.read_array do
              entry = CacheEntry.new(array)
              array.raise("Missing cache source path") if entry.path.empty?
              if last = previous
                entry.config_hash = last.config_hash if entry.config_hash == last.config_hash
                entry.template_hash = last.template_hash if entry.template_hash == last.template_hash
              end
              previous = entry
              # The writer emits one record per source. Replacing it would
              # silently discard the first record's output claims.
              if entries.put(entry.path, reanchored(entry)) { nil }
                array.raise("Duplicate cache source")
              end
            end
          end
          if metadata.output_dir.includes?('\0') || metadata.output_target.try(&.includes?('\0')) ||
             metadata.generated_outputs.any?(&.includes?('\0')) ||
             metadata.static_content_overlaps.try(&.any?(&.includes?('\0')))
            pull.raise("Invalid cache output metadata")
          end
          {metadata, entries}
        end

        # Load cache from disk
        def load
          return unless @enabled
          # A pipe at this path would block the open for good.
          return unless File.file?(@cache_path)

          begin
            metadata, entries = File.open(@cache_path) do |file|
              size = file.size
              read_snapshot(snapshot_parser(file, size), size)
            end
          rescue ex : JSON::ParseException | JSON::SerializableError | InvalidByteSequenceError
            Logger.warn "Cache: corrupt cache file, rebuilding from scratch: #{ex.message}"
            @invalidation_reason ||= "corrupt_cache"
            @entries.clear
            @metadata = CacheMetadata.new
            @loaded = false
            @dirty = true
            delete_corrupt_cache
            return
          rescue ex : IO::Error
            Logger.warn "Cache: failed to read cache file: #{ex.message}"
            @invalidation_reason ||= "unreadable_cache"
            delete_corrupt_cache
            return
          end

          @entries = @entries.empty? ? entries : @entries.merge!(entries)
          if metadata
            @metadata = metadata
            @copies_to_verify = @metadata.racy_copies.to_set
            @loaded = true
            reason = if foreign_outputs?
                       "written for another workspace path"
                     elsif pre_nfc_tree?
                       "written before page URLs were spelled in NFC"
                     end
            if reason
              Logger.info "  Cache: #{reason} — rebuilding from scratch."
              @invalidation_reason ||= "incompatible_cache"
              @entries.clear
              @metadata = CacheMetadata.new
              @loaded = false
              @dirty = true
            end
          else
            # Upgrade legacy arrays on the next save, even on a no-op build.
            @metadata = CacheMetadata.new
            @dirty = true
          end

          # A different hwaro wrote this cache: its entries were rendered by a
          # different renderer, and no input hash can detect that. Drop them so
          # renderer fixes reach incrementally-built sites (see
          # CacheMetadata#generator_version).
          if @metadata.generator_version != Hwaro::VERSION
            @mutex.synchronize do
              unless @entries.empty?
                Logger.info "  Cache: hwaro version changed — invalidating all entries."
                @invalidation_reason ||= "generator_changed"
              end
              # Invalidate the render fingerprints, but keep the previous
              # output claims so Finalize can remove files that this build no
              # longer produces. Keep the full output identity too: the next
              # `set_global_checksums` compares it with the requested target
              # and drops relative claims when the build switches directories.
              previous_generated_outputs = @metadata.generated_outputs
              previous_output_dir = @metadata.output_dir
              previous_output_target = @metadata.output_target
              discard_entries_recording_outputs
              @metadata = CacheMetadata.new
              @metadata.generated_outputs = previous_generated_outputs
              @metadata.output_dir = previous_output_dir
              @metadata.output_target = previous_output_target
              @dirty = true
            end
          end
        end

        # Remove corrupt cache file so the next build starts clean
        private def delete_corrupt_cache
          File.delete(@cache_path) if File.exists?(@cache_path)
        rescue ex : File::Error | IO::Error
          # Cache will be overwritten on save; log at debug for diagnostics
          Logger.debug "Cache: failed to delete corrupt cache file: #{ex.message}"
        end

        # Get cache statistics
        def stats : {total: Int32, valid: Int32}
          total = @entries.size
          valid = @entries.count { |_, e| File.exists?(e.path) }
          {total: total, valid: valid}
        end

        # Check if caching is enabled
        def enabled? : Bool
          @enabled
        end

        # MD5 checksum of a file's content (streamed by Digest#file)
        def compute_file_hash(file_path : String) : String
          Digest::MD5.new.file(file_path).final.hexstring
        end

        # Compute a combined checksum for a set of template files.
        # Fields are length-prefixed (see DigestUtils) so adjacent
        # name/content pairs can't produce the same byte stream across
        # boundaries, which would have failed to invalidate.
        def self.compute_templates_hash(templates : Hash(String, String)) : String
          digest = Digest::MD5.new
          templates.keys.sort!.each do |name|
            Utils::DigestUtils.update_length_prefixed(digest, name)
            Utils::DigestUtils.update_length_prefixed(digest, templates[name])
          end
          digest.final.hexstring
        end

        # Workspace-independent identity for an output directory: relative to
        # the project root when it lives inside it, absolute otherwise. Makes
        # `-o dist` vs `-o preview` distinguishable while `/ci/a/dist` and
        # `/ci/b/dist` compare equal.
        def self.output_dir_key(output_dir : String) : String
          return "" if output_dir.empty?
          output_key_relative_to(File.expand_path(output_dir), File.expand_path(Dir.current))
        end

        # Keep both the configured spelling (used by entry paths) and the
        # physical tree. Resolving ancestors also covers `-o links/public`
        # where `links` is a symlink. In-project targets stay portable.
        def self.output_dir_identity(output_dir : String) : {String, String?}
          return {"", nil} if output_dir.empty?
          path = File.expand_path(output_dir)
          root = File.expand_path(Dir.current)
          key = output_key_relative_to(path, root)
          real_key = output_key_relative_to(Utils::PathUtils.resolved_real_path(path), Utils::PathUtils.resolved_real_path(root))
          {key, real_key == key ? nil : real_key}
        end

        private def self.output_key_relative_to(expanded : String, root : String) : String
          # expand_path preserves a trailing separator; `public/` and `public`
          # are the same directory and must produce the same key.
          expanded = Utils::PathUtils.chomp_separator(expanded)
          relative = Utils::PathUtils.relative_path(expanded, root)
          relative && !relative.empty? ? relative : expanded
        end

        # Fingerprint the CLI options that change what a page RENDERS TO.
        #
        # Every other cache hash covers files (sources, templates, config,
        # data). None of them move when the same sources are built with a
        # different flag, so `build --cache --minify` after a plain
        # `build --cache` kept serving the unminified HTML it had already
        # rendered — for as long as the pages stayed untouched. Flags that
        # only affect *which* pages are built (`--drafts`, `--include-future`)
        # or how fast the build runs (`--jobs`, `--stream`, `--no-parallel`)
        # are deliberately excluded: they never change a rendered page's
        # bytes, and folding them in would force needless cold rebuilds.
        def self.compute_options_hash(options : Config::Options::BuildOptions) : String
          digest = Digest::MD5.new
          {
            "minify"                => options.minify,
            "highlight"             => options.highlight,
            "cache_busting"         => options.cache_busting,
            "skip_og_image"         => options.skip_og_image,
            "skip_image_processing" => options.skip_image_processing,
          }.each do |name, value|
            Utils::DigestUtils.update_length_prefixed(digest, name)
            Utils::DigestUtils.update_length_prefixed(digest, value.to_s)
          end
          # A dated preview can change the discovery artifacts and the
          # listings embedded in cached HTML. Same instant, same cache key.
          if at = options.publication_at
            Utils::DigestUtils.update_length_prefixed(digest, "publication_at")
            Utils::DigestUtils.update_length_prefixed(digest, at.to_unix.to_s)
            Utils::DigestUtils.update_length_prefixed(digest, at.nanosecond.to_s)
          end
          digest.final.hexstring
        end

        # Compute a checksum for the *effective* (env-merged, env-substituted)
        # config plus the active env name and resolved base_url. Hashing the
        # parsed `config.raw` rather than the raw config.toml bytes means an
        # env override file (config.<env>.toml), changed ${ENV_VAR}
        # substitutions, or a --base-url override all invalidate the per-page
        # cache — none of which the file-bytes hash above can detect — while a
        # formatting-only edit to config.toml no longer forces a full rebuild.
        def self.compute_config_hash(config : Models::Config, env : String? = nil) : String
          digest = Digest::MD5.new
          # Length-prefixed for the same boundary-ambiguity reason as
          # compute_templates_hash.
          Utils::DigestUtils.update_length_prefixed(digest, env || "")
          Utils::DigestUtils.update_length_prefixed(digest, config.base_url)
          config.raw.keys.sort!.each do |key|
            Utils::DigestUtils.update_length_prefixed(digest, key)
            Utils::DigestUtils.update_length_prefixed(digest, config.raw[key].to_s)
          end
          digest.final.hexstring
        end
      end
    end
  end
end
