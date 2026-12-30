# Unused Assets Service
#
# Scans static files and co-located content assets, then checks
# whether each asset is referenced by any content or template file.
# Reports unreferenced files that may be candidates for removal.

require "html"
require "json"
require "uri"
require "./content_lister"
require "../models/config"
require "../utils/logger"
require "../utils/source_root"

module Hwaro
  module Services
    struct UnusedAssetsResult
      include JSON::Serializable

      property unused_files : Array(String)
      property total_assets : Int32
      property referenced_count : Int32
      property unused_count : Int32

      def initialize(
        @unused_files : Array(String) = [] of String,
        @total_assets : Int32 = 0,
        @referenced_count : Int32 = 0,
        @unused_count : Int32 = 0,
      )
      end
    end

    class UnusedAssets
      ASSET_EXTENSIONS = Set{
        ".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp", ".avif", ".ico",
        ".bmp", ".tiff", ".tif",
        ".css", ".js",
        ".woff", ".woff2", ".ttf", ".eot", ".otf",
        ".mp4", ".webm", ".ogg", ".mp3", ".wav",
        ".pdf", ".zip",
      }

      CONTENT_EXTENSIONS = Set{".md", ".markdown"}

      # Files browsers request by a well-known root URL with no markup
      # reference (`/favicon.ico`, `/apple-touch-icon[-precomposed][-WxH].png`),
      # so the textual scan can never see them used.
      IMPLICIT_ROOT_ASSET = /\A(?:favicon\.ico|apple-touch-icon(?:-precomposed)?(?:-\d+x\d+)?\.png)\z/i

      # Template files that may reference an asset. `.html` alone was not
      # enough: `Builder::TEMPLATE_EXTENSION_REGEX` also accepts `.j2`,
      # `.jinja`, `.jinja2` and `.ecr`, and feed/manifest templates are
      # authored as `rss.xml.jinja` / `site.webmanifest`. Anything missing
      # here is invisible to the reference scan, so its assets are reported
      # unused — and `--delete` removes files the build still needs.
      # Sass entries and bundles can also import SCSS sources from templates/.
      TEMPLATE_SCAN_EXTENSIONS = %w[html j2 jinja jinja2 ecr css scss js xml json webmanifest svg txt]

      # Static sources that reference other static files: Sass (`@font-face`
      # / `url()` in a `.scss` that compiles to `.css`), PWA manifests
      # (`site.webmanifest` icons), and `<image href>` inside an SVG.
      #
      # `html`/`htm` belong here too. Hand-written pages under `static/` are
      # copied into the output verbatim by the build, so an `<img src=...>`
      # inside one is a fully static, literal reference — yet without the
      # extension the scan never read the file and reported its images as
      # unused, which `--delete` then removed (real data loss).
      STATIC_SCAN_EXTENSIONS = %w[css scss sass js mjs json webmanifest xml svg txt html htm]

      # Data and translation sources that can name an asset (`logo: /img/a.png`
      # in `data/site.yml`, an icon path in `i18n/en.toml`). `data/` is loaded
      # by `Phases::Initialize#load_data_files` with the first four, and
      # `load_data()` also reads `.csv` (`DATA_DIGEST_EXTENSIONS`); i18n locale
      # files are TOML. Templates render whatever those hold, so a path that
      # only ever appears there is still in use.
      DATA_SCAN_EXTENSIONS = %w[yml yaml json toml csv]

      # Whether a source could not be read. Assets only it uses look unused,
      # so nothing may be deleted on the strength of this scan.
      getter? incomplete : Bool = false
      @ignore : ContentWalk::Ignore?

      @content_dir : String
      @static_dir : String
      @templates_dir : String
      @project_root : String

      def initialize(
        @content_dir : String = "content",
        @static_dir : String = "static",
        @templates_dir : String = "templates",
        templates_dir_explicit : Bool = false,
        static_dir_explicit : Bool = false,
      )
        @project_root = resolve_project_root

        # Only the true defaults get re-rooted. An explicitly passed
        # `--templates-dir templates` (or `--static-dir static`) was
        # existence-checked by the command against the CWD; silently
        # re-rooting it would scan a different directory than the one the
        # user named — the `*_explicit` flags keep that path as given.
        if !templates_dir_explicit && @templates_dir == "templates"
          @templates_dir = rooted("templates")
        end
        if !static_dir_explicit && @static_dir == "static"
          @static_dir = rooted("static")
        end
      end

      # One coherent project root for every derived input (static/,
      # templates/, data/, i18n/, config.toml). The root used to be pinned to
      # "." as soon as the CWD held a config.toml — even when --content-dir
      # pointed into a DIFFERENT project — so the scan mixed two trees:
      # assets came from one project, references from another, and
      # `--delete --force` removed files the other project still uses.
      private def resolve_project_root : String
        candidate = Utils::PathUtils.find_project_root(@content_dir)
        # A config.toml next to the content tree is authoritative.
        return candidate if File.exists?(File.join(candidate, "config.toml"))
        # Fall back to the CWD only when the content tree actually lives
        # inside it; a foreign tree without its own config.toml still roots
        # at itself rather than borrowing the CWD's project files.
        return "." if File.exists?("config.toml") && inside_cwd?(@content_dir)
        candidate
      end

      private def inside_cwd?(path : String) : Bool
        expanded = File.expand_path(path)
        cwd = Dir.current
        Hwaro::Utils::PathUtils.within?(expanded, cwd)
      end

      # Join `name` under the project root, keeping the historical relative
      # form ("static", not "./static") for the in-project case so reported
      # paths stay byte-identical.
      private def rooted(name : String) : String
        @project_root == "." ? name : File.join(@project_root, name)
      end

      def run : UnusedAssetsResult
        # Before anything is listed as unused: `--delete` removes it.
        Utils::SourceRoot.guard!(@content_dir)
        Utils::SourceRoot.guard!(@static_dir)
        assets = collect_assets
        return UnusedAssetsResult.new if assets.empty?

        overrides = Dir.glob(File.join(Utils::PathUtils.glob_escape(@project_root), "config.*.toml")).sort!
        configs = site_configs(overrides)

        # Ordinary basenames are single tokens. Only unusual names (spaces,
        # parentheses, non-ASCII or URL escapes) need a literal search.
        # Keep the joined sources for that case, including cross-line names.
        needs_literals = assets.any? do |path|
          name = File.basename(path)
          name.valid_encoding? && !TOKEN_NAME.matches?(name)
        end
        literals = String::Builder.new if needs_literals
        referenced = collect_references(overrides, configs, literals)
        scanned_text = literals.try(&.to_s)
        configs.each { |config| add_config_references(referenced, config) }

        unused = [] of String
        assets.each do |asset_path|
          basename = File.basename(asset_path)
          # A non-UTF-8 basename (possible on Linux filesystems; APFS refuses
          # them) cannot be matched against the UTF-8 scan corpus — building
          # a PCRE2 Regex from it raises ArgumentError, which used to abort
          # the whole command. Warn and leave the file alone rather than flag
          # it unused and let `--delete` remove something we could not check.
          unless basename.valid_encoding?
            Logger.warn "Skipping #{asset_path.inspect}: file name is not valid UTF-8"
            next
          end
          basename = Utils::PathUtils.nfc(basename)
          next if referenced.includes?(basename)
          # Only the copy at the root of the static dir is served at that URL.
          next if basename.matches?(IMPLICIT_ROOT_ASSET) && File.dirname(asset_path) == File.dirname(File.join(@static_dir, basename))
          if scanned_text && !TOKEN_NAME.matches?(basename) && UnusedAssets.boundary_referenced?(scanned_text, basename)
            next
          end
          unused << asset_path
        end

        UnusedAssetsResult.new(
          unused_files: unused.sort!,
          total_assets: assets.size,
          referenced_count: assets.size - unused.size,
          unused_count: unused.size,
        )
      end

      # Boundary-anchored literal check backing the safety net above. A class
      # method so it stays testable on filesystems (APFS) that refuse to
      # create non-UTF-8 filenames at all. A basename that is not valid UTF-8
      # cannot become a PCRE2 pattern — `Regex.new` raises `ArgumentError` —
      # so it is reported as not-referenced here without raising; `run` skips
      # (and warns about) such assets before this check is reached.
      def self.boundary_referenced?(scanned_text : String, basename : String) : Bool
        return false unless basename.valid_encoding?
        return true if scanned_text.matches?(/(?<![\w\-.])#{Regex.escape(basename)}(?![\w\-.])/)
        encoded = URI.encode_path(basename)
        encoded != basename && scanned_text.matches?(/(?<![\w\-.])#{Regex.escape(encoded)}(?![\w\-.])/)
      end

      def delete_unused(files : Array(String))
        files.each do |file|
          if File.exists?(file)
            File.delete(file)
            Logger.action(:remove, file, Logger::Role::Warn)
          end
        end
      end

      # Walk `static/` and `content/` for candidate asset files.
      #
      # The extension test now runs BEFORE the filesystem test, and the old
      # `File.directory?` guard is gone: `File.directory?` resolves the path,
      # and on a symlink cycle (`ln -s loop.png static/img/loop.png`) that
      # raises `File::Error` (ELOOP) — nothing here caught it, so the whole
      # command died with a raw "Unable to get file info" on a tree `hwaro
      # build` walks fine. `ContentWalk.readable_file?` skips directories the
      # same way while surviving links it cannot follow, and testing the
      # extension first keeps that check (and its warning) off the thousands of
      # non-asset entries a content tree contains.
      private def collect_assets : Array(String)
        assets = [] of String

        # Static directory assets
        if Dir.exists?(@static_dir)
          Dir.glob(File.join(Utils::PathUtils.glob_escape(@static_dir), "**", "*")) do |path|
            ext = File.extname(path).downcase
            next unless ASSET_EXTENSIONS.includes?(ext)
            assets << path if ContentWalk.readable_file?(path)
          end
        end

        # Co-located assets in content directory
        if Dir.exists?(@content_dir)
          # A file `[content] ignore` hides is not the site's asset: never
          # reported, never deleted.
          ignore = ContentWalk.ignore_rules(@content_dir)
          Dir.glob(File.join(Utils::PathUtils.glob_escape(@content_dir), "**", "*")) do |path|
            ext = File.extname(path).downcase
            next if CONTENT_EXTENSIONS.includes?(ext)
            next unless ASSET_EXTENSIONS.includes?(ext)
            next if ignore.ignored?(path)
            assets << path if ContentWalk.readable_file?(path)
          end
        end

        # Overlapping roots can spell the same path differently. Keep the
        # static spelling for implicit root assets, and keep symlinks distinct.
        assets.uniq! { |path| File.expand_path(path) }
        assets
      end

      # A simple name is unchanged by URI.encode_path. The source index
      # includes every literal occurrence between token boundaries.
      TOKEN_NAME = /\A[A-Za-z0-9_.-]+\.[A-Za-z0-9]+\z/

      private def collect_references(overrides : Array(String), configs : Array(Models::Config), literals : String::Builder?) : Set(String)
        scan_files = [] of String

        if Dir.exists?(@content_dir)
          # Ignored Markdown too: a page can `include_md` an ignored partial,
          # and an asset only that partial names is still published.
          scan_files.concat(ContentWalk.find_content_files(@content_dir, ContentWalk::Ignore.none))
          # Text files content/ publishes verbatim (raw `.json`/`.xml`,
          # `[content.files]` html/css/js) name sibling assets as literally as
          # a static/ file does; only Markdown was read, so `--delete` removed
          # a bundle image only its HTML demo page used.
          collect_scan_sources(@content_dir, scan_files)
        end

        if Dir.exists?(@templates_dir)
          collect_scan_sources(@templates_dir, scan_files, TEMPLATE_SCAN_EXTENSIONS, linked: Set(String).new)
        end

        # Stylesheets/scripts shipped under static/ commonly reference other
        # assets via url()/@font-face/import (e.g. the scaffold's
        # static/css/style.css pulls in static/fonts/*.woff2). Without scanning
        # them, those fonts are misreported as unused — and `--delete` would
        # remove in-use files (data loss).
        if Dir.exists?(@static_dir)
          collect_scan_sources(@static_dir, scan_files, match_hidden: true)
        end

        # The asset pipeline's own source dir (`[assets] source_dir =
        # "assets"`): a bundled stylesheet's `url(/images/bg.png)` ships in
        # the compiled bundle, yet the file was never read, so `bg.png` was
        # reported unused and `--delete` removed it.
        configs.compact_map { |config| asset_source_dir(config) }.uniq!.each do |source_dir|
          collect_scan_sources(source_dir, scan_files, match_hidden: true)
        end

        # Environment overrides (`config.production.toml`, merged by
        # `hwaro build --env production`) are config too: an asset named only
        # there — a production `og.default_image`, say — is still in use.
        config_path = File.join(@project_root, "config.toml")
        scan_files << config_path if File.exists?(config_path)
        scan_files.concat(overrides)

        # `data/` and `i18n/` are build inputs too — templates read them as
        # `site.data.*` / translation strings, so an asset path that lives only
        # in a data or locale file is genuinely referenced. Neither directory
        # was scanned at all, so those assets were reported unused and
        # `--delete` removed them.
        {"data", "i18n"}.each do |rel_dir|
          dir = File.join(@project_root, rel_dir)
          next unless Dir.exists?(dir)
          collect_scan_sources(dir, scan_files, DATA_SCAN_EXTENSIONS)
        end

        # `include_md`, `include_code`, `load_data` and a stylesheet's imports
        # read any file of the project; what they name is added as it is found.
        seen = Set(String).new
        refs = Set(String).new
        scan_files.each do |file|
          text = readable_scan_source(file) || next
          named_sources(file, text) do |path|
            if seen.empty?
              scan_files.each { |source| seen << File.expand_path(source) }
            end
            scan_files << path if seen.add?(File.expand_path(path))
          end
          index_source(refs, literals, text)
          # Keep literal CSS/JS spellings as well as HTML attribute values.
          if text.includes?('&')
            decoded = HTML.unescape(text)
            index_source(refs, literals, decoded) if decoded != text
          end
        end
        refs
      end

      READING_CALL_RE = /\b(?:include_md|include_code|load_data)\s*+\(((?:[^()"']++|"[^"]*+"|'[^']*+'|\((?:[^()"']++|"[^"]*+"|'[^']*+')*+\))*+)\)/
      SASS_LOAD_RE    = /@(?:use|forward|import)\b((?:[^;{}"']++|"[^"\n]*+"|'[^'\n]*+')*+)/
      # A comment, or text in which `//` starts none.
      SASS_COMMENT_RE = /\/\/[^\n]*+|\/\*(?:[^*]++|\*(?!\/))*+(?:\*\/|\z)|("(?:[^"\\\n]++|\\.)*+"|'(?:[^'\\\n]++|\\.)*+'|url\([^)\n]*+\))/

      # Files named by a literal argument of such a call, or by a stylesheet.
      private def named_sources(file : String, text : String, &) : Nil
        text.scan(READING_CALL_RE) do |call|
          call[1].scan(/"([^"]++)"|'([^']++)'|([^\s,=()"']++)/) do |argument|
            path = rooted(argument[1]? || argument[2]? || argument[3])
            yield path if project_file?(path)
          end
        end
        return unless File.extname(file).downcase.in?(".scss", ".sass")
        # An apostrophe in a comment opens no string.
        text.gsub(SASS_COMMENT_RE) { $1? || " " }.scan(SASS_LOAD_RE) do |load|
          load[1].scan(/"([^"]++)"|'([^']++)'/) do |argument|
            path = File.join(File.dirname(file), argument[1]? || argument[2]).chomp(".scss")
            partial = File.join(File.dirname(path), "_#{File.basename(path)}")
            {path, partial, File.join(path, "index"), File.join(path, "_index")}.each do |stem|
              {"", ".scss", ".import.scss", ".css"}.each { |ext| yield stem + ext if project_file?(stem + ext) }
            end
          end
        end
      end

      private def project_file?(path : String) : Bool
        return false if path.includes?('\0')
        Utils::PathUtils.within?(File.expand_path(path), File.expand_path(@project_root)) && Utils::PathUtils.file?(path)
      end

      # Decode before matching extensions and normalizing Unicode. A URL
      # may encode the dot itself, or only part of a filename. An unrelated
      # invalid escape must not make the entire scan corpus invalid UTF-8.
      private def index_source(refs : Set(String), literals : String::Builder?, text : String) : Nil
        index_names(refs, literals, text)
        return unless text.includes?('%')
        decoded = URI.decode(text)
        index_names(refs, literals, decoded.scrub) if decoded != text
      end

      # Start at a token boundary to avoid retrying every suffix of a long
      # word. Group 1 is the historical asset match. Keep a trailing dot or
      # dash in group 0 so splitting at % never invents a literal reference
      # to "two.png" in "one.png%two.png-more" or "one.png%two.png.bak".
      ASSET_NAME = /(?<![\w.%\-])([\w.%\-]+\.(?:png|jpe?g|gif|svg|webp|avif|ico|bmp|tiff?|css|js|woff2?|ttf|eot|otf|mp[34]|webm|ogg|wav|pdf|zip)\b)[.-]?/i

      private def index_names(refs : Set(String), literals : String::Builder?, text : String) : Nil
        return unless literals || text.includes?('.')
        # Each source is separated by a newline, so NFC normalization and
        # token matching can run independently without joining the site.
        text = Utils::PathUtils.nfc(text)
        literals.try { |io| io << text << '\n' }
        text.scan(ASSET_NAME) do |match|
          name = match[1]
          refs << name
          # The literal check treats % as a separator. Only split actual
          # matches, not every dotted word in a script containing a %.
          if name.includes?('%')
            match[0].split('%') { |part| refs << part if TOKEN_NAME.matches?(part) }
          end
        end
      end

      # The build copies static files regardless of extension case and
      # includes directories such as .well-known. A template is also found
      # through a linked directory; `linked` holds those already followed.
      private def collect_scan_sources(dir : String, files : Array(String), extensions : Array(String) = STATIC_SCAN_EXTENSIONS, match_hidden : Bool = false, linked : Set(String)? = nil) : Nil
        match = File::MatchOptions.glob_default
        match |= File::MatchOptions::DotFiles if match_hidden
        check_directory(dir)
        Dir.glob(File.join(Utils::PathUtils.glob_escape(dir), "**", "*"), match: match) do |path|
          if extensions.includes?(File.extname(path).lchop('.').downcase)
            files << path
          else
            check_directory(path)
            # The content walk leaves out a page whose link is broken.
            incomplete_without(path) if ContentWalk.markdown?(path) && broken_link?(path)
            if linked && File.symlink?(path) && (target = linked_directory(path)) && linked.add?(target)
              collect_scan_sources(target, files, extensions, match_hidden, linked)
            end
          end
        end
      end

      # `Dir.glob` passes over a directory it may not list.
      private def check_directory(path : String) : Nil
        return unless File.info?(path, follow_symlinks: false).try(&.directory?)
        # A directory is never "executable" on Windows.
        return if File::Info.readable?(path) && ({{ flag?(:windows) }} || File::Info.executable?(path))
        unread(path, "directory is not readable")
      rescue ex : File::Error
        unread(path, ex.message)
      end

      private def linked_directory(path : String) : String?
        target = File.realpath(path)
        target if File.directory?(target)
      rescue File::Error
        nil
      end

      private def unread(path : String, reason : String?) : Nil
        Logger.warn "Skipping #{path}: #{reason}"
        incomplete_without(path)
      end

      # What `[content] ignore` hides is no part of the site.
      private def incomplete_without(path : String) : Nil
        ignore = @ignore ||= ContentWalk.ignore_rules(@content_dir)
        hidden = Utils::PathUtils.within?(File.expand_path(path), File.expand_path(@content_dir)) && ignore.ignored?(path)
        @incomplete = true unless hidden
      end

      # Read one reference source, or nil when it cannot be scanned.
      #
      # A file containing invalid UTF-8 makes every later PCRE2 operation on
      # the concatenated corpus raise `ArgumentError`, which aborted the whole
      # command with a bare "Error: Regex match error" and zero results. An
      # old script or stylesheet in Latin-1 still names its assets in ASCII, so
      # it is read as that; text with NULs (UTF-16) is not understood at all.
      private def readable_scan_source(file : String) : String?
        # A FIFO matching the glob would block `File.read` forever.
        unless ContentWalk.readable_file?(file)
          incomplete_without(file) if broken_link?(file)
          return
        end
        text = File.read(file)
        return text if text.valid_encoding?
        return "#{text.scrub}\n#{String.new(text.to_slice, "ISO-8859-1")}" unless text.to_slice.includes?(0_u8)
        unread(file, "not valid UTF-8")
        nil
      rescue ex : IO::Error | ArgumentError
        unread(file, ex.message)
        nil
      end

      private def broken_link?(path : String) : Bool
        File.symlink?(path) && File.info?(path).nil?
      rescue File::Error
        true
      end

      private def add_config_references(refs : Set(String), config : Models::Config) : Nil
        # `[highlight] use_cdn = false` makes the build itself link the
        # self-hosted highlight.js files (`highlight_css` / `highlight_js`
        # template variables, see `Render#missing_local_highlight_assets`).
        # Their names appear in no scanned file, so they were reported unused
        # and `--delete` broke syntax highlighting.
        if config.highlight.enabled && !config.highlight.use_cdn
          refs << "#{config.highlight.theme}.min.css"
          refs << "highlight.min.js" unless config.highlight.server?
        end
        config.assets.bundles.each do |bundle|
          bundle.files.each { |path| refs << File.basename(path) }
          # The compiled bundle name (e.g. `main.css`) is referenced
          # from templates via `{{ asset(name=...) }}`; that already
          # gets picked up by the regex scan above, so no extra work
          # needed here.
        end
        config.auto_includes.dirs.each do |rel_dir|
          dir = File.join(@static_dir, rel_dir)
          next unless Dir.exists?(dir)
          Dir.glob(File.join(Utils::PathUtils.glob_escape(dir), "**", "*")) do |path|
            # Resolve entries like the asset walk so a symlink cycle does
            # not interrupt the scan of the remaining files.
            next unless ContentWalk.readable_file?(path)

            basename = File.basename(path)
            refs << Utils::PathUtils.nfc(basename) if basename.valid_encoding?
          end
        rescue ex : File::Error
          Logger.warn "Skipping auto-include directory #{dir}: #{ex.message}"
        end
      end

      # Protect references from the default build and every environment.
      # Load each overlay through Config so it inherits unchanged base values.
      private def site_configs(overrides : Array(String)) : Array(Models::Config)
        config_path = File.join(@project_root, "config.toml")
        return [] of Models::Config unless ContentWalk.readable_file?(config_path)

        configs = [] of Models::Config
        if base = load_site_config(config_path)
          configs << base
        end
        overrides.each do |path|
          next unless ContentWalk.readable_file?(path)
          env = File.basename(path).lchop("config.").rchop(".toml")
          if config = load_site_config(config_path, env)
            configs << config
          end
        end
        configs
      end

      private def load_site_config(path : String, env : String? = nil) : Models::Config?
        Models::Config.load(path, env: env)
      rescue ex : Exception
        # An environment that does not load builds nothing, and may be no more
        # than a `config.example.toml`. Its text is scanned all the same.
        if env
          Logger.warn "Skipping environment '#{env}': #{ex.message}"
        else
          unread(path, ex.message)
        end
        nil
      end

      # `[assets] source_dir` when the pipeline reads its bundles from
      # somewhere other than the static dir: those stylesheets and scripts
      # ship (bundled) and reference static files like any other.
      private def asset_source_dir(config : Models::Config) : String?
        return unless config.assets.enabled
        dir = File.expand_path(config.assets.source_dir, @project_root)
        return if dir == File.expand_path(@static_dir)
        dir if Dir.exists?(dir)
      rescue ex : File::Error
        Logger.warn "Skipping asset source directory #{dir}: #{ex.message}"
        nil
      end
    end
  end
end
