# Content Lister Service
#
# This service provides functionality to list content files
# based on their publication status (all, drafts, published).

require "json"
require "yaml"
require "toml"
require "../models/config"
require "../utils/date_utils"
require "../utils/frontmatter_scanner"
require "../utils/logger"
require "../utils/text_utils"

module Hwaro
  module Services
    # Filesystem guard shared by the content-walking tool services (`tool
    # list` / `tool stats` here, plus `tool convert`, `tool validate` and
    # `tool unused-assets`). It lives beside the lister because that is the
    # walker the other services already build on.
    #
    # `Dir.glob` reports a symlink as an ordinary path, so a self-referential
    # link (`ln -s loop.md content/loop.md`), a mutually-pointing pair, or a
    # dangling link all come back looking like a normal file. Resolving one
    # fails with ELOOP/ENOENT, and `File.info?` — hence `File.directory?` —
    # RAISES `File::Error` on ELOOP, because it only swallows ENOENT/ENOTDIR.
    # `hwaro build` adopted an lstat-first guard for exactly this tree (see
    # `core/build/phases/read_content.cr`), but the tool commands still walked
    # it blind: `tool unused-assets` died with a raw filesystem error, and the
    # others turned every bad link into a read failure they reported as the
    # author's problem. Skip such entries the way the build does.
    #
    # Unlike the build this guard judges READABILITY only, never containment:
    # the build refuses a link resolving outside the project because it would
    # publish the target, whereas these commands merely read, and they take an
    # arbitrary `--content-dir` that need not sit under `Dir.current` — testing
    # containment against that root would skip every file the user asked about.
    module ContentWalk
      extend self

      MARKDOWN_EXTENSIONS = {".md", ".markdown"}

      # True when `path` is a regular file that can actually be opened.
      #
      # Anything that simply is not a file (a directory, or a FIFO/socket
      # whose `File.read` would block forever) is skipped without comment — it
      # was never content. A symlink we cannot follow is named in a single
      # warning instead, matching `Phases::Initialize#static_target_info`, so
      # a file missing from a listing or a validate summary is never silent.
      # Every Markdown file under `content_dir`, sorted. Unfollowable
      # symlinks are dropped here (see `readable_file?`) so one bad link
      # cannot turn a listing, a validate summary or a convert run into a
      # wall of "Failed to read content file" warnings — or a non-zero exit —
      # for files the build itself skips. `tool list`, `tool stats`,
      # `tool validate` and `tool convert` all walk through here, so they
      # stay consistent with each other.
      #
      # Files `[content] ignore` hides are left out, so no tool lists,
      # validates, converts or link-checks what the build never reads.
      def find_content_files(content_dir : String, ignore : Ignore = ignore_rules(content_dir)) : Array(String)
        find_content_files(content_dir, ignore) { }
      end

      # Directory diagnostics consider matching names even if the entry
      # cannot be read. The returned list still contains regular files only.
      def find_content_files(content_dir : String, ignore : Ignore, & : String ->) : Array(String)
        files = [] of String

        # Match ReadContent's case-insensitive extension check. Lowercase-only
        # glob patterns omitted `post.MD` and `post.MARKDOWN`, even though the
        # build publishes them; every content tool using this walker then
        # silently disagreed with the build.
        Dir.glob(File.join(Utils::PathUtils.glob_escape(content_dir), "**", "*")) do |file|
          next unless markdown?(file)
          next if ignore.ignored?(file)
          yield file
          files << file if readable_file?(file)
        end

        files.sort!
      end

      # `[content] ignore` rules bound to the content root they are written
      # against (`content/` beside the config that holds them), answering for
      # paths under one walked directory. A walk of a subdirectory
      # (`-c content/blog`) still matches `blog/b.md`, and a directory outside
      # that root is matched by none of its rules.
      #
      # Paths spelled under the walked directory (what its glob yields) take
      # a string prefix instead of `expand_path`, which costs a getcwd per
      # call — on a walk of thousands of files that was most of the time.
      struct Ignore
        getter rules : Models::ContentFilesConfig

        def self.none : Ignore
          new(Models::ContentFilesConfig.new, ".", ".")
        end

        def initialize(@rules : Models::ContentFilesConfig, root : String, @dir : String)
          @root = File.expand_path(root)
          @dir_prefix = @dir.ends_with?('/') ? @dir : "#{@dir}/"
          base = Path[File.expand_path(@dir)].relative_to(@root).to_posix.to_s
          @base = if base == "."
                    ""
                  elsif base != ".." && !base.starts_with?("../")
                    "#{base}/"
                  end
        end

        def empty? : Bool
          @rules.ignore.empty?
        end

        # The same root and walked directory, other rules.
        def with_rules(rules : Models::ContentFilesConfig) : Ignore
          Ignore.new(rules, @root, @dir)
        end

        # True when `path` (as the tools spell it) is hidden.
        def ignored?(path : String) : Bool
          return false if empty?
          if path.starts_with?(@dir_prefix)
            rest = path.byte_slice(@dir_prefix.bytesize)
            if plain?(rest)
              base = @base || return false
              return @rules.ignored?(base.empty? ? rest : base + rest)
            end
          end
          relative = Path[File.expand_path(path)].relative_to(@root).to_posix.to_s
          @rules.ignored?(relative)
        end

        # True when the rules alone settle that the build leaves `path` (a
        # non-Markdown file under content/) out: a deny rule, or an
        # `allow_extensions` list that does not name its extension — bundle
        # files go through the same list (`Page#collect_assets`). The source
        # being there is not the build publishing it, so such a file is no
        # link target. Raw JSON/XML needs no allow-list entry
        # (`Phases::ReadContent#publishes_content_file?`).
        def unpublished?(path : String) : Bool
          relative = Path[File.expand_path(path)].relative_to(@root).to_posix.to_s
          return true if @rules.denied?(relative)
          return false if File.extname(relative).downcase.in?(".json", ".xml")
          @rules.enabled? && !@rules.publish?(relative)
        end

        # No `.`/`..` segment for the prefix shortcut to get wrong.
        private def plain?(rest : String) : Bool
          !(rest.starts_with?('.') || rest.includes?("/.") || rest.includes?("//"))
        end
      end

      # Where the project config of `content_dir` lives: `config.toml`
      # beside it, else the working directory's (ContentLister's language
      # lookup). Nil when there is none.
      def project_config_path(content_dir : String) : String?
        parent = File.dirname(content_dir.rstrip(File::SEPARATOR))
        {File.join(parent, "config.toml"), "config.toml"}.find { |candidate| File.exists?(candidate) }
      end

      # The project config a content-walking tool reads (see
      # `project_config_path`). Loaded quietly — the build owns config
      # diagnostics, here they would only repeat. Nil when there is none or
      # it won't load.
      def project_config(content_dir : String) : Models::Config?
        path = project_config_path(content_dir) || return
        load_quietly(path)
      end

      private def load_quietly(path : String) : Models::Config?
        Logger.muted { Models::Config.load(path) }
      rescue Exception
        nil
      end

      # The `[content] ignore` rules of `content_dir`'s project (see
      # `project_config_path`) for a walk of `content_dir`; none when there
      # is no loadable config. Base config only: an `--env` overlay's ignore
      # list is not read. Doctor passes its own rules.
      def ignore_rules(content_dir : String) : Ignore
        path = project_config_path(content_dir) || return Ignore.none
        config = load_quietly(path) || return Ignore.none
        ignore_rules(content_dir, config, path)
      end

      # The rules of an already loaded `config` (read from `config_path`).
      def ignore_rules(content_dir : String, config : Models::Config, config_path : String) : Ignore
        Ignore.new(config.content_files, File.join(File.dirname(config_path), "content"), content_dir)
      end

      # True when `path` carries a Markdown page extension, compared
      # case-insensitively like ReadContent's PAGE_EXTENSIONS check.
      def markdown?(path : String) : Bool
        MARKDOWN_EXTENSIONS.includes?(File.extname(path).downcase)
      end

      def readable_file?(path : String) : Bool
        # lstat never follows, so a cycle is an ordinary symlink entry here
        # instead of an ELOOP failure. For the common (non-symlink) case it is
        # also the only stat the walk needs.
        lstat = File.info?(path, follow_symlinks: false)
        return false if lstat.nil?
        return lstat.file? unless lstat.symlink?

        target = begin
          File.info?(path, follow_symlinks: true)
        rescue ex : File::Error
          Logger.warn "Skipping unresolvable symlink: #{path}"
          Logger.debug "Symlink stat failed: #{ex.message}"
          return false
        end

        if target.nil?
          Logger.warn "Skipping dangling symlink: #{path}"
          return false
        end

        target.file?
      end
    end

    # Filter type for listing content
    enum ContentFilter
      All
      Drafts
      Published
    end

    # Sort key for listing content. `Date` is the historical default
    # (newest first, path as tie-breaker); `Title` and `Path` sort
    # ascending. `--reverse` flips whichever order the key produced.
    #
    # `Title` matches the template engine's `sort_by="title"` ordering
    # (`Utils::SortUtils.compare_by_title`): a plain case-sensitive
    # comparison with path as tie-breaker — the CLI listing and a rendered
    # section index must not order the same titles differently.
    enum ContentSort
      Date
      Title
      Path
    end

    # Publication state a file will have in a DEFAULT `hwaro build`.
    #
    # `draft` alone never described that: the build also drops future-dated
    # pages (`date` in the future) and expired ones (`expires` in the past),
    # and it honours a `draft` cascaded from an ancestor section. Reporting
    # all three as "published" made `tool list published` and `tool stats`
    # disagree with the site the very next build shipped.
    enum PublishState
      Published
      Draft
      Future
      Expired

      def label : String
        case self
        in Published then "published"
        in Draft     then "draft"
        in Future    then "future"
        in Expired   then "expired"
        end
      end
    end

    # Information about a content file
    struct ContentInfo
      include JSON::Serializable

      property path : String
      property title : String
      # Kept for compatibility with existing `--json` consumers: true when the
      # file is a draft (its own flag or one cascaded from a parent section).
      property draft : Bool

      @[JSON::Field(converter: Hwaro::Services::ContentInfo::TimeConverter, emit_null: true)]
      property date : Time?

      # `published` | `draft` | `future` | `expired` — what a default build
      # does with this file. Only `published` files are actually shipped.
      property status : String

      @[JSON::Field(converter: Hwaro::Services::ContentInfo::TimeConverter, emit_null: true)]
      property expires : Time?

      # Provenance of a `[[content.generate]]` page ("data.products"); nil
      # for authored files. Omitted from JSON when nil, so existing `--json`
      # consumers see no new key on authored entries.
      property generated_from : String?

      # The planned source document (front matter, plus the body only for a
      # plain `body` field spec) of a `[[content.generate]]` page, which has no file at
      # `path` for `tool stats` to read its taxonomies from. Never emitted.
      @[JSON::Field(ignore: true)]
      property generated_source : String? = nil

      def initialize(
        @path : String,
        @title : String,
        @draft : Bool,
        @date : Time?,
        state : PublishState,
        @expires : Time? = nil,
        @generated_from : String? = nil,
        @generated_source : String? = nil,
      )
        @status = state.label
      end

      # Will a default `hwaro build` publish this file?
      def published? : Bool
        @status == PublishState::Published.label
      end

      module TimeConverter
        def self.to_json(value : Time?, json : JSON::Builder)
          if value
            json.string(Utils::DateUtils.format_local_timestamp(value) + value.to_s("%:z"))
          else
            json.null
          end
        end
      end
    end

    # Content Lister lists content files based on their status
    class ContentLister
      YAML_DELIMITER = "---"
      TOML_DELIMITER = "+++"

      # Column header labels — also used as the minimum column width so the
      # header row never glues two adjacent labels together when the data
      # values are shorter than the label itself (see column-width clamp in
      # `#display`). Keep these and the header `String.build` block in sync.
      HEADER_STATUS = "Status"
      HEADER_DATE   = "Date"
      HEADER_TITLE  = "Title"
      HEADER_PATH   = "Path"

      # Content directory path
      @content_dir : String
      @language_setup : LanguageSetup? = nil
      # Pre-planned `[[content.generate]]` entries (no files on disk for the
      # walker to find, but part of what a build publishes) — the list
      # command computes these; see ListCommand#generated_content_infos.
      @generated : Array(ContentInfo)

      # `[content] ignore` rules for the walk; the project's when nil.
      @ignore : ContentWalk::Ignore?

      def initialize(@content_dir : String = "content", @generated : Array(ContentInfo) = [] of ContentInfo, @ignore : ContentWalk::Ignore? = nil, *, config : Models::Config? = nil)
        if config
          @language_setup = LanguageSetup.new(config.default_language, config.languages.keys.to_set, config.multilingual?)
        end
      end

      # List all content files
      def list_all : Array(ContentInfo)
        list_content(ContentFilter::All)
      end

      # List content files based on filter. `sort` picks the ordering key,
      # `reverse` flips it, and `limit` caps the result AFTER sorting — so
      # `--sort date --limit 5` means "the 5 newest", not 5 arbitrary files.
      def list_content(
        filter : ContentFilter,
        sort : ContentSort = ContentSort::Date,
        reverse : Bool = false,
        limit : Int32? = nil,
        *,
        files : Array(String)? = nil,
      ) : Array(ContentInfo)
        unless Dir.exists?(@content_dir)
          Logger.error "Content directory '#{@content_dir}' not found"
          return [] of ContentInfo
        end

        files ||= find_content_files
        contents = [] of ContentInfo
        cascade = collect_cascade_drafts(files)
        now = Time.utc

        files.each do |file_path|
          info = parse_content_info(file_path, cascade, now)
          next unless info

          case filter
          when ContentFilter::All
            contents << info
          when ContentFilter::Drafts
            contents << info if info.draft
          when ContentFilter::Published
            # "Published" now means what the build ships, not merely
            # "not flagged draft": future and expired files are excluded.
            contents << info if info.published?
          end
        end

        # `[[content.generate]]` entries join under the same filter rules.
        # They carry no draft front matter of their own, but a parent
        # section's `[cascade] draft = true` applies to them in the build
        # (their synthetic path sits under the section like any authored
        # file), so it must apply here too — publish-state parity with the
        # build is this lister's contract.
        @generated.each do |info|
          if cascaded_draft?(File.join(@content_dir, info.path), cascade)
            info = info.dup
            info.draft = true
            info.status = PublishState::Draft.label
          end
          case filter
          when ContentFilter::All
            contents << info
          when ContentFilter::Drafts
            contents << info if info.draft
          when ContentFilter::Published
            contents << info if info.published?
          end
        end

        case sort
        in ContentSort::Date
          # Sort by date (newest first), then by path. Undated entries used
          # to key as epoch 0 — "older than everything post-1970" — so
          # `--reverse` (oldest first) ranked them ABOVE every dated post and
          # polluted `--reverse --limit` results. Undated means "date
          # unknown": the leading field pins those AFTER every dated entry in
          # both directions, which requires folding `reverse` into the key
          # here (the blanket `reverse!` below would flip the pin too); the
          # path tie-breaker keeps equal keys deterministic.
          contents.sort_by! do |info|
            if date = info.date
              {0, reverse ? date.to_unix : -date.to_unix, reverse ? date.nanosecond : -date.nanosecond, info.path}
            else
              {1, 0_i64, 0, info.path}
            end
          end
        in ContentSort::Title
          # Case-sensitive, matching SortUtils.compare_by_title — see the
          # enum comment. Path keeps equal titles deterministic.
          contents.sort_by! { |info| {info.title, info.path} }
        in ContentSort::Path
          contents.sort_by!(&.path)
        end
        # Date sort already applied `reverse` inside its key (see above).
        contents.reverse! if reverse && sort != ContentSort::Date
        contents = contents.first(limit) if limit

        contents
      end

      # Display content list in a formatted table
      def display(
        filter : ContentFilter,
        sort : ContentSort = ContentSort::Date,
        reverse : Bool = false,
        limit : Int32? = nil,
      )
        contents = list_content(filter, sort, reverse, limit)

        filter_name = case filter
                      when ContentFilter::Drafts    then "drafts"
                      when ContentFilter::Published then "published"
                      else                               "all"
                      end

        Logger.heading("list", "#{filter_name} · #{@content_dir}")

        if contents.empty?
          Logger.outcome("listed", "no content found", :info)
          return
        end

        Logger.info ""

        # Titles come from semi-trusted front matter, so strip control bytes
        # before they reach the terminal (a raw ANSI escape could repaint the
        # console, and it throws the column widths off either way).
        cells = contents.map do |info|
          # Generated entries carry their provenance in the path cell —
          # there is no file at that path to open, and "where does this row
          # come from" is the first question the marker answers.
          path_cell = (origin = info.generated_from) ? "#{info.path} ← #{origin}" : info.path
          {Utils::TextUtils.strip_control(info.title), Utils::TextUtils.strip_control(path_cell)}
        end

        # Cap long cells so the table stays scannable; the header labels are
        # the minimum column widths (Logger::Table aligns to the widest cell).
        # Measured in terminal columns to match both `truncate` below and the
        # table's own padding.
        max_title_width = [[cells.max_of { |title, _| Utils::TextUtils.display_width(title) }, 30].min, HEADER_TITLE.size].max
        max_path_width = [[cells.max_of { |_, path| Utils::TextUtils.display_width(path) }, 40].min, HEADER_PATH.size].max

        table = Logger::Table.new([HEADER_STATUS, HEADER_DATE, HEADER_TITLE, HEADER_PATH])
        contents.each_with_index do |info, index|
          # `[future]` / `[expired]` are as unpublished as `[draft]` — a
          # default build ships none of them — so they get the same warn
          # colour rather than reading as published.
          status, status_role = case info.status
                                when "draft"   then {"[draft]", Logger::Role::Warn}
                                when "future"  then {"[future]", Logger::Role::Warn}
                                when "expired" then {"[expired]", Logger::Role::Warn}
                                else                {"[pub]", Logger::Role::Dim}
                                end
          title, path = cells[index]
          table.row(
            [
              status,
              info.date.try(&.to_s("%Y-%m-%d")) || "-",
              truncate(title, max_title_width),
              truncate(path, max_path_width),
            ],
            [status_role, Logger::Role::Dim, Logger::Role::Plain, Logger::Role::Dim]
          )
        end
        Logger.result { table.emit }

        Logger.info ""
        Logger.outcome("listed", "#{contents.size} #{contents.size == 1 ? "file" : "files"}")
      end

      # Expanded paths of every authored file a build treats as a draft —
      # its own `draft` flag or one cascaded from an ancestor section —
      # without the listing's log output. `tool export` reads this so a
      # cascaded draft is skipped exactly as `build`/`list` skip it.
      def draft_paths(files : Array(String) = find_content_files) : Set(String)
        cascade = collect_cascade_drafts(files)
        files.each_with_object(Set(String).new) do |file, set|
          set << File.expand_path(file) if parse_content_info(file, cascade).try(&.draft)
        end
      end

      private def find_content_files : Array(String)
        ContentWalk.find_content_files(@content_dir, @ignore || ContentWalk.ignore_rules(@content_dir))
      end

      private def parse_content_info(
        file_path : String,
        cascade : Hash(Tuple(String, String), Bool) = {} of Tuple(String, String) => Bool,
        now : Time = Time.utc,
      ) : ContentInfo?
        # Match the build's frontmatter reader: a BOM'd file would otherwise
        # list as "Untitled" with no date while it builds correctly.
        content = Utils::TextUtils.strip_bom(File.read(file_path))

        title = "Untitled"
        draft = false
        # The build resolves a cascade against the DECLARED keys
        # (`front_matter_keys`), not against the parsed value: a page that
        # spells `draft = "true"` still shadows an ancestor's cascade even
        # though the value is not a boolean. Track presence separately so the
        # two agree.
        draft_declared = false
        date : Time? = nil
        expires : Time? = nil

        # Front matter, in the build's dialect order (TOML → YAML → JSON).
        if fm = Utils::FrontmatterScanner.detect(content)
          dialect, source = fm
          case dialect
          when :toml
            begin
              toml_fm = TOML.parse(source)
              title = toml_fm["title"]?.try(&.as_s?) || title
              if declared = toml_fm["draft"]?
                draft_declared = true
                draft = declared.as_bool? || false
              end
              date = toml_date(toml_fm["date"]?)
              expires = toml_date(toml_fm["expires"]?)
            rescue ex
              Logger.debug "TOML front matter parsing failed for #{file_path}: #{ex.message}"
            end
          when :yaml
            begin
              yaml_fm = YAML.parse(source)
              if yaml_fm.as_h?
                title = yaml_fm["title"]?.try(&.as_s?) || title
                if declared = yaml_fm["draft"]?
                  draft_declared = true
                  draft = declared.as_bool? || false
                end
                date = yaml_date(yaml_fm["date"]?)
                expires = yaml_date(yaml_fm["expires"]?)
              end
            rescue ex
              Logger.debug "YAML front matter parsing failed for #{file_path}: #{ex.message}"
            end
          when :json
            begin
              json_fm = JSON.parse(source)
              if json_fm.as_h?
                title = json_fm["title"]?.try(&.as_s?) || title
                if declared = json_fm["draft"]?
                  draft_declared = true
                  draft = declared.as_bool? || false
                end
                date = Utils::DateUtils.parse_content_date(json_fm["date"]?.try(&.as_s?))
                expires = Utils::DateUtils.parse_content_date(json_fm["expires"]?.try(&.as_s?))
              end
            rescue ex
              Logger.debug "JSON front matter parsing failed for #{file_path}: #{ex.message}"
            end
          end
        end

        is_draft = draft_declared ? draft : cascaded_draft?(file_path, cascade)
        state = publish_state(is_draft, date, expires, now)

        ContentInfo.new(
          path: file_path,
          title: title,
          draft: is_draft,
          date: date,
          state: state,
          expires: expires
        )
      rescue ex
        Logger.warn "Failed to read content file #{file_path}: #{ex.message}"
        nil
      end

      # Mirrors the build's filter ORDER (draft → expired → future) so the
      # reported reason matches the one `hwaro build` would report.
      private def publish_state(draft : Bool, date : Time?, expires : Time?, now : Time) : PublishState
        return PublishState::Draft if draft
        return PublishState::Expired if expires && expires <= now
        return PublishState::Future if date && date > now
        PublishState::Published
      end

      # String dates go through the build's own front-matter date parser
      # (zone-less values in the local zone, the same accepted shapes), so a
      # status and a `date` in the JSON payload agree with what `hwaro build`
      # does. The lenient importer parser accepted shapes the build rejects —
      # `"2099-01-01 10:00"` listed as `future` while the build treated it as
      # undated and published it — and read zone-less values as UTC.
      private def toml_date(value : TOML::Any?) : Time?
        return unless value
        raw = value.raw
        case raw
        when Time   then raw
        when String then Utils::DateUtils.parse_content_date(raw)
        end
      end

      private def yaml_date(value : YAML::Any?) : Time?
        return unless value
        if time_val = value.as_time?
          time_val
        elsif str_val = value.as_s?
          Utils::DateUtils.parse_content_date(str_val)
        end
      end

      # `[cascade] draft = true` on a section `_index` file marks every
      # descendant a draft, and the build drops them all. Collect those
      # declarations once per run, keyed by `{relative dir, language}` the
      # way `Phases::ParseContent#build_cascade_map` does.
      private def collect_cascade_drafts(files : Array(String)) : Hash(Tuple(String, String), Bool)
        map = {} of Tuple(String, String) => Bool

        files.each do |file_path|
          basename = File.basename(file_path)
          next unless section_index?(basename)
          value = cascade_draft_value(file_path)
          next if value.nil?
          map[{relative_dir(file_path), language_token(basename)}] = value
        end

        map
      end

      # The `draft` entry of a section's `[cascade]` table, or nil when the
      # file declares no cascade (or no `draft` inside it).
      private def cascade_draft_value(file_path : String) : Bool?
        content = Utils::TextUtils.strip_bom(File.read(file_path))
        return unless fm = Utils::FrontmatterScanner.detect(content)
        dialect, source = fm

        case dialect
        when :toml
          TOML.parse(source)["cascade"]?.try(&.as_h?).try(&.["draft"]?).try(&.as_bool?)
        when :yaml
          YAML.parse(source).as_h?.try(&.[YAML::Any.new("cascade")]?).try(&.as_h?)
            .try(&.[YAML::Any.new("draft")]?).try(&.as_bool?)
        when :json
          JSON.parse(source).as_h?.try(&.["cascade"]?).try(&.as_h?)
            .try(&.["draft"]?).try(&.as_bool?)
        end
      rescue ex
        Logger.debug "Cascade parsing failed for #{file_path}: #{ex.message}"
        nil
      end

      # Walk the ancestor chain shallowest-first so the nearest section wins.
      # A section's own `_index` is NOT subject to its own cascade, and the
      # language must match exactly — `merged_cascade_for` keys strictly on
      # `{dir, language}`, so a `ko` page never inherits a default-language
      # section's cascade.
      private def cascaded_draft?(file_path : String, cascade : Hash(Tuple(String, String), Bool)) : Bool
        return false if cascade.empty?

        basename = File.basename(file_path)
        language = language_token(basename)
        dir = relative_dir(file_path)

        chain = [""] of String
        unless dir.empty?
          acc = ""
          dir.split('/').each do |part|
            acc = acc.empty? ? part : "#{acc}/#{part}"
            chain << acc
          end
        end
        # Cascade applies to descendants only.
        chain.pop if section_index?(basename)

        result = false
        chain.each do |ancestor|
          # `if value = cascade[...]?` would drop a cascaded `draft = false`:
          # Crystal reads the retrieved `false` as a failed match, so a nested
          # section could never un-draft what an ancestor cascaded. The build
          # merges per ancestor, deeper wins — `false` included.
          next unless cascade.has_key?({ancestor, language})
          result = cascade[{ancestor, language}]
        end
        result
      end

      # Path of `file_path`'s directory relative to the content root, with
      # `""` for the root itself.
      private def relative_dir(file_path : String) : String
        relative = Path[file_path].relative_to?(Path[@content_dir]).try(&.to_s) || file_path
        dir = File.dirname(relative)
        dir == "." ? "" : dir
      end

      # The language suffix of a content filename (`about.ko.md` → `"ko"`),
      # or `""` for the default language. The build normalizes an absent
      # language to `config.default_language`, so a file that spells the
      # DEFAULT code out (`about.en.md` on an `en` site) has to normalize to
      # the same bucket as `about.md` — otherwise the two stop sharing a
      # section's cascade.
      private def language_token(basename : String) : String
        code = filename_language(basename)
        return "" if code.nil? || code == language_setup.default
        code
      end

      # Mirrors `Phases::ReadContent#extract_language_from_filename`: the
      # text between the last two dots is a language only on a multilingual
      # site, and only when it is a DECLARED code (or the default). A
      # shape-based guess read `setup.mac.md` — or `about.en.md` on a site
      # with no `[languages]` — as a translation, so the file missed its
      # section's `[cascade] draft = true` and was listed as published while
      # the build dropped it.
      private def filename_language(basename : String) : String?
        setup = language_setup
        return unless setup.multilingual
        ext = File.extname(basename)
        return if ext.empty?
        Utils::PathUtils.language_suffix(basename[0, basename.size - ext.size]) do |code|
          setup.codes.includes?(code) || code == setup.default
        end
      end

      # The bare content path (`about.md`) the build also indexes a
      # default-language file that spells its suffix out (`about.en.md`)
      # under, as `InternalLinkResolver.add_default_language_aliases` does;
      # nil when `relative` is no such file.
      def default_language_bare_path(relative : String) : String?
        setup = language_setup
        return unless setup.multilingual
        ext = File.extname(relative)
        stem = relative.rchop(ext)
        suffix = ".#{setup.default}"
        return unless stem.ends_with?(suffix)
        bare = stem.rchop(suffix)
        return if bare.empty? || bare.ends_with?('/')
        "#{bare}#{ext}"
      end

      # A section `_index` the way ReadContent decides it: the basename with
      # any recognised language suffix removed is `_index` + extension. An
      # undeclared suffix (`_index.old.md`) makes a regular page.
      private def section_index?(basename : String) : Bool
        ext = File.extname(basename)
        clean = if code = filename_language(basename)
                  "#{basename.rchop(".#{code}#{ext}")}#{ext}"
                else
                  basename
                end
        clean == "_index#{ext.downcase}"
      end

      private record LanguageSetup, default : String, codes : Set(String), multilingual : Bool

      # The project's language configuration, read from its `config.toml`
      # with the build's defaults (`default_language` falls back to "en").
      # Parsed directly rather than through `Models::Config` so the lister
      # keeps taking nothing but a directory.
      private def language_setup : LanguageSetup
        @language_setup ||= read_language_setup
      end

      private def read_language_setup : LanguageSetup
        default = "en"
        codes = Set(String).new
        parent = File.dirname(@content_dir.rstrip(File::SEPARATOR))
        {File.join(parent, "config.toml"), "config.toml"}.each do |path|
          next unless File.exists?(path)
          begin
            text = Utils::TextUtils.strip_bom(File.read(path))
            raw = TOML.parse(Utils::EnvSubstitutor.substitute_toml(text)[0])
            default = raw["default_language"]?.try(&.as_s?) || default
            # Config#load_languages only registers table-valued entries.
            raw["languages"]?.try(&.as_h?).try &.each do |code, entry|
              codes << code if entry.as_h?
            end
          rescue
          end
          break
        end
        all = codes.to_a
        all << default unless default.empty?
        LanguageSetup.new(default, codes, all.uniq.size > 1)
      end

      # Cap a cell at `max_length` terminal COLUMNS. Measuring in codepoints
      # while the table pads by display width let a 30-codepoint CJK title
      # claim a 60-column column, undoing the alignment fix one step earlier.
      private def truncate(str : String, max_length : Int32) : String
        return str if Utils::TextUtils.display_width(str) <= max_length

        budget = max_length - 3
        kept = String.build do |io|
          used = 0
          str.each_char do |c|
            w = Utils::TextUtils.display_width(c.to_s)
            break if used + w > budget
            io << c
            used += w
          end
        end
        "#{kept}..."
      end
    end
  end
end
