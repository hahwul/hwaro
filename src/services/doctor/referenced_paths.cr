# Doctor — referenced files/dirs/routes and Sass source checks.
#
# Split out of doctor.cr, which keeps the require order, the Doctor ivars
# and `run`. Parts only define or reopen types: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    class Doctor
      # Validate that path-shaped fields in `config.toml` actually point at
      # files (or directories) that exist on disk. The build pipeline
      # doesn't fail when a referenced asset is missing — it just emits a
      # 404 in production — so a typoed `[og] default_image` would
      # otherwise only surface in the wild. Each missing path becomes a
      # `[warn]` issue under `config-path-missing` (file) or
      # `config-dir-missing` (directory), both suppressible via
      # `[doctor] ignore = [...]`. See
      # https://github.com/hahwul/hwaro/issues/489.
      # Emit a "<kind> not found" config warning for `value` unless it's blank
      # or `resolver` reports it resolves. `id`/`kind` are passed independently
      # so route checks can keep the "config-path-missing"/"file" pairing.
      private def emit_missing(issues : Array(Issue), label : String, value : String, *, resolver : String -> Bool, id : String, kind : String)
        # A value that carries its own origin (`https://cdn…/og.png`,
        # `//cdn…/og.png`, `data:…`) names something outside the project
        # tree, so "file not found" is simply the wrong answer: `[og]
        # default_image` explicitly supports absolute URLs (see
        # `OgConfig#resolve_image_url`) and doctor flagged every site using
        # a CDN. Doctor cannot validate a remote URL, so it says nothing.
        return if Content::Processors::InternalLinkResolver.has_own_origin?(value)
        stripped = strip_query_hash(value)
        return if stripped.empty?
        return if resolver.call(stripped)
        issues << Issue.new(
          id: id,
          level: :warning,
          category: "config",
          file: @config_path,
          message: "#{label}: #{value} — #{kind} not found",
        )
      end

      # Report a URL-path config value (`/images/og.png`, `og.png`) that no
      # published file backs: nothing under `static/` (copied to the site
      # root), no `content/` file the build copies to the same path, and
      # nothing in a trustworthy build output (which also covers page-bundle
      # assets, published at their page's URL rather than their content
      # path). `strip_static` mirrors writers that drop a leading `static/`
      # themselves. Returns true when it reported, so route accounting can
      # decide whether the build-output advisory is relevant.
      #
      # The `static/` literal is the build's (`normalize_icon_path`, the
      # static copy root), not `@static_dir`.
      private def emit_unpublished(issues : Array(Issue), config : Models::Config, label : String, value : String, oracle : Utils::BuildOutput::Oracle, *, strip_static : Bool) : Bool
        return false if Content::Processors::InternalLinkResolver.has_own_origin?(value)
        stripped = strip_query_hash(value)
        stripped = stripped.lchop("static/") if strip_static
        url_path = stripped.lchop("/")
        return false if url_path.empty?

        # The browser decodes a URL path once. Keep the original URL for
        # diagnostics and decode only the path we pass to the filesystem.
        if relative = published_relative_path(stripped)
          return false if published_static_file?(config, relative) ||
                          published_content_file?(config, relative) ||
                          oracle.exists?(relative, file_only: true)

          # A published static file with a redundant prefix needs a URL
          # correction. The old prefix check also accepted excluded files.
          if url_path.starts_with?("static/") && published_static_file?(config, relative.lchop("static/"))
            issues << Issue.new(id: "config-path-missing", level: :warning, category: "config", file: @config_path,
              message: "#{label}: #{value} — the value is a URL path, so it points at /#{url_path}; the file publishes at /#{url_path.lchop("static/")} (drop the static/ prefix)")
            return false
          end
        end

        issues << Issue.new(id: "config-path-missing", level: :warning, category: "config", file: @config_path,
          message: "#{label}: #{value} — no file under #{@static_dir}/ or #{@content_dir}/ publishes at /#{url_path}")
        true
      end

      private def published_relative_path(path : String) : String?
        relative = URI.decode(path.lchop("/"))
        return unless relative.valid_encoding?
        return if relative.includes?('\0')
        return if Utils::PathUtils.absolute?(relative) || Utils::PathUtils.escapes_parent?(relative)
        relative
      end

      private def published_static_file?(config : Models::Config, relative : String) : Bool
        return false if config.static.excluded?(relative) || config.sass_source?(relative)
        return false if Utils::FileSafe.temp_name?(File.basename(relative))

        path = File.join(@static_dir, relative)
        return false unless Utils::PathUtils.file?(path)
        !File.symlink?(path) || Utils::PathUtils.publishable_project_source?(path, File.dirname(@config_path))
      end

      # A non-markdown file under `content/` is copied to the same relative
      # path only as a raw file (`.json`/`.xml`) or when `[content.files]`
      # publishes it — `ReadContent`'s rule. Anything else under `content/`
      # never reaches the site at that path.
      private def published_content_file?(config : Models::Config, url_path : String) : Bool
        source = File.join(@content_dir, url_path)
        return false unless Utils::PathUtils.file?(source)
        # `[content] ignore` hides it from the build, raw `.json`/`.xml` too.
        return false if @content_ignore.ignored?(source)
        ext = File.extname(url_path).downcase
        return true if ext == ".json" || ext == ".xml"
        config.content_files.enabled? && config.content_files.publish?(url_path)
      end

      private def check_referenced_paths(issues : Array(Issue), config : Models::Config)
        # A prior build's output is the only evidence doctor has for a route
        # no source file explains (a pipeline-emitted asset, a generated
        # listing). Since #758 `hwaro serve` builds into `.hwaro/serve/`, so a
        # serve-only workflow leaves `output_dir` absent or frozen at an old
        # build — consult it through the oracle, which refuses a tree it may
        # not trust and explains itself instead of leaving the route reported
        # missing with no clue why (#761).
        oracle = Utils::BuildOutput.oracle(
          config.build.output_dir || "public",
          sources: config.loaded_paths + [@content_dir, @templates_dir, @static_dir, "data", "themes"],
          tool: "doctor",
        )
        unresolved_routes = 0

        emit_file = ->(label : String, value : String) do
          emit_missing(issues, label, value, resolver: ->(s : String) { path_resolves?(s) }, id: "config-path-missing", kind: "file")
        end

        emit_dir = ->(label : String, value : String) do
          emit_missing(issues, label, value, resolver: ->(s : String) { dir_resolves?(s) }, id: "config-dir-missing", kind: "directory")
        end

        # PWA offline_page / precache_urls are routes, not just static files:
        # `/about/` builds to `public/about/index.html` from `content/about.md`,
        # so resolving them against `static/` alone yields false "file not
        # found" warnings. Use a route-aware check that also accepts a matching
        # content source or a built output page.
        emit_route = ->(label : String, value : String) do
          before = issues.size
          resolver = ->(s : String) do
            if relative = published_relative_path(s)
              published_static_file?(config, relative) ||
              published_content_file?(config, relative) ||
              route_resolves?(relative, oracle)
            else
              false
            end
          end
          emit_missing(issues, label, value, resolver: resolver, id: "config-path-missing", kind: "file")
          unresolved_routes += 1 if issues.size > before
        end

        # URL-valued fields: the build writes these into the page as
        # `base_url + "/" + value`, so what matters is whether a file is
        # PUBLISHED at that path — not whether the string names some file in
        # the repository. `static/og.png` exists on disk but publishes as
        # `/og.png`, so the generated `og:image` URL `/static/og.png` 404s;
        # an image at the project root is never published at all.
        emit_published = ->(label : String, value : String, strip_static : Bool) do
          unresolved_routes += 1 if emit_unpublished(issues, config, label, value, oracle, strip_static: strip_static)
        end

        config.og.default_image.try { |v| emit_published.call("[og] default_image", v, false) }
        # The PNG renderer opens these as project-relative files, with no
        # `static/` or URL-path fallback (`OgImage.generate`): `logo =
        # "logo.png"` beside a `static/logo.png` resolved here and was
        # silently left out of every image. Only the SVG renderer falls back
        # to a URL, so only there does the lenient lookup apply.
        emit_og_file = ->(label : String, value : String) do
          if config.og.auto_image.format == "png"
            emit_missing(issues, "#{label} (a file path from the project root, e.g. static/logo.png)", value,
              resolver: ->(s : String) { File.file?(File.expand_path(s, File.dirname(@config_path))) }, id: "config-path-missing", kind: "file")
          else
            emit_file.call(label, value)
          end
        end
        config.og.auto_image.logo.try { |v| emit_og_file.call("[og.auto_image] logo", v) }
        config.og.auto_image.background_image.try { |v| emit_og_file.call("[og.auto_image] background_image", v) }
        config.pwa.offline_page.try { |v| emit_route.call("[pwa] offline_page", v) }
        config.pwa.precache_urls.each_with_index do |url, idx|
          # External URLs aren't ours to validate; `emit_missing` drops any
          # value that carries its own origin, which also covers the
          # protocol-relative and non-http schemes the old
          # `starts_with?("http")` pair missed.
          emit_route.call("[pwa] precache_urls[#{idx}]", url)
        end
        config.pwa.icons.each_with_index do |icon, idx|
          # The manifest writer drops a leading `static/` (normalize_icon_path).
          emit_published.call("[pwa] icons[#{idx}]", icon, true)
        end

        # auto_includes.dirs are globbed under `static/` at build time
        # (`File.join("static", dir)`); a missing entry produces no link
        # tags and silently ships an incomplete page. Only that location
        # counts: `dirs = ["assets/css"]` with a root-level `assets/css/`
        # resolved for doctor and included nothing in the build.
        if config.auto_includes.enabled
          config.auto_includes.dirs.each_with_index do |dir, idx|
            next if dir.empty? || Dir.exists?(File.join(@static_dir, dir))
            issues << Issue.new(
              id: "config-dir-missing",
              level: :warning,
              category: "config",
              file: @config_path,
              message: "[auto_includes] dirs[#{idx}]: #{dir} — directory not found under #{@static_dir}/",
            )
          end
        end

        # assets pipeline only matters when enabled; bundle inputs live
        # under assets.source_dir.
        if config.assets.enabled
          source_dir = config.assets.source_dir
          emit_dir.call("[assets] source_dir", source_dir) unless source_dir.empty?

          config.assets.bundles.each_with_index do |bundle, b_idx|
            label_prefix = bundle.name.empty? ? "[[assets.bundles]][#{b_idx}]" : "[[assets.bundles]] #{bundle.name}"
            bundle.files.each_with_index do |file, f_idx|
              # Bundle file paths are resolved against assets.source_dir
              # at build time, so check there directly rather than going
              # through path_resolves?'s static/ heuristic.
              candidate = source_dir.empty? ? file : File.join(source_dir, file)
              next if File.exists?(candidate)
              issues << Issue.new(
                id: "config-path-missing",
                level: :warning,
                category: "config",
                file: @config_path,
                message: "#{label_prefix} files[#{f_idx}]: #{file} — file not found under #{source_dir.empty? ? "(repo root)" : source_dir}/",
              )
            end
          end
        end

        # One advisory for the whole run, never one per route. `hint` is nil
        # unless the tree could not be used at all (absent / serve output) or
        # was used and predates the sources; the extra condition keeps an
        # unusable tree quiet until a route actually failed because of it —
        # a site that references no pipeline-emitted path does not need to
        # hear about `public/`.
        if (hint = oracle.hint) && (oracle.usable? || unresolved_routes > 0)
          issues << Issue.new(
            id: oracle.usable? ? "build-output-stale" : "build-output-unusable",
            level: :info,
            category: "config",
            file: nil,
            message: hint,
          )
        end
      end

      # True when an `[[assets.bundles]]` entry names a `.scss` file under
      # `dir`: the asset pipeline compiles those from `[assets] source_dir`
      # (features/sass, "Bundles"), so `dir` IS read and the sources are fine.
      private def bundles_read_scss_from?(config : Models::Config, dir : String) : Bool
        return false unless config.assets.enabled
        root = File.expand_path(dir)
        base = File.dirname(@config_path)
        config.assets.bundles.any? do |bundle|
          bundle.files.any? do |file|
            file.ends_with?(".scss") &&
              Utils::PathUtils.within?(File.expand_path(File.join(base, config.assets.source_dir, file)), root)
          end
        end
      end

      # [sass] pitfalls that build and serve stay silent about: SCSS sources
      # in a directory the compiler never scans, or sources in the right
      # place with compilation left off. Both ship a site whose stylesheet
      # URLs silently 404 — worth a diagnostic here since no build phase
      # ever touches the files.
      private def check_sass(issues : Array(Issue), config : Models::Config)
        glob = File::MatchOptions.glob_default | File::MatchOptions::DotFiles

        # Zola keeps SCSS under a root `sass/` directory, so that's where
        # migrating users put it. Hwaro compiles from `static/`
        # (features/sass) and never scans `sass/`. Anchored next to
        # config.toml rather than the CWD so a doctor run pointed at
        # another project (-i / spec temp dirs) inspects that project.
        sass_dir = File.join(File.dirname(@config_path), "sass")
        if Dir.exists?(sass_dir) && !bundles_read_scss_from?(config, sass_dir) && Dir.glob(File.join(Utils::PathUtils.glob_escape(sass_dir), "**", "*.scss"), match: glob).any? { |p| File.file?(p) }
          issues << Issue.new(
            id: "sass-dir-not-scanned",
            level: :warning,
            category: "config",
            file: "sass/",
            message: "SCSS files found under sass/, which Hwaro never scans — SCSS sources belong under #{@static_dir}/ (e.g. #{@static_dir}/css/style.scss). Move them there (see features/sass).",
          )
        end

        # Entry files under static/ while [sass] is disabled: the raw
        # `.scss` publishes verbatim and any `<link>` to the compiled
        # `.css` 404s. Shipping raw sources can be deliberate (the bundles
        # escape hatch), so this stays advisory. Sources `[static] exclude`
        # filters out (e.g. `exclude = ["*.scss"]` beside an external Sass
        # toolchain) never publish at all, so they are not "raw .scss" either.
        unless config.sass.enabled
          entries = Dir.glob(File.join(Utils::PathUtils.glob_escape(@static_dir), "**", "*.scss"), match: glob)
            .select { |p| File.file?(p) && !File.basename(p).starts_with?("_") }
            .reject { |p| config.static.excluded?(Path[p].relative_to(@static_dir).to_s) }
          unless entries.empty?
            issues << Issue.new(
              id: "sass-disabled-with-sources",
              level: :info,
              category: "config",
              file: entries.first,
              message: "#{entries.size} SCSS entry file(s) under #{@static_dir}/ but [sass] is not enabled — they publish as raw .scss. Add a [sass] section with enabled = true to compile them to .css (see features/sass).",
            )
          end
        end
      end

      # `[highlight] lexers_dir`: the build only warns (and falls back to
      # plain output) when the directory is missing or a grammar does not
      # parse; doctor reports the same through the build's own parser.
      # Anchored next to config.toml, like check_sass. Client mode never
      # reads the grammars, so there is nothing to check.
      private def check_lexers(issues : Array(Issue), config : Models::Config)
        return unless (dir = config.highlight.lexers_dir) && config.highlight.enabled && config.highlight.server?
        path = Utils::PathUtils.absolute?(dir) ? dir : Path[File.dirname(@config_path), dir].normalize.to_s
        unless Dir.exists?(path)
          issues << Issue.new(id: "config-dir-missing", level: :warning, category: "config", file: @config_path,
            message: "[highlight] lexers_dir: #{dir} — directory not found")
          return
        end
        _, problems, _ = Content::Processors::CustomLexers.scan(path)
        problems.each do |file, message|
          issues << Issue.new(id: "highlight-lexer-invalid", level: :warning, category: "config", file: file,
            message: "syntax grammar #{message}")
        end
      end

      # Strip query string and fragment off a config-style path so values
      # like `/images/og.png?v=2` or `/og.png#anchor` resolve against the
      # underlying file rather than failing.
      private def strip_query_hash(path : String) : String
        path.split('?', 2).first.split('#', 2).first
      end

      # Decide whether a config-shaped path string points at an existing
      # file. Authors write these in three flavors:
      # - URL-style (`/images/og.png`) → resolved against `static/`
      # - `static/foo.png` → already rooted under static/ (use as-is)
      # - `content/foo.md` or any other repo-relative path → use as-is
      private def path_resolves?(path : String) : Bool
        candidates(path).any? { |c| File.exists?(c) }
      end

      # Same lookup strategy as `path_resolves?`, but for directories.
      private def dir_resolves?(path : String) : Bool
        candidates(path).any? { |c| Dir.exists?(c) }
      end

      # Decide whether a route-shaped value (e.g. `/about/`, `/offline.html`)
      # corresponds to a page the site builds, even when no matching static
      # file exists. A route is considered valid when:
      #   - a content source exists (`content/about.md` or
      #     `content/about/index.md` for `/about/`), or
      #   - the built output page exists (`<output_dir>/about/index.html`,
      #     which follows `[build] output_dir` rather than assuming `public/`,
      #     and only when that tree is trustworthy — see `Utils::BuildOutput`).
      # This keeps doctor from flagging valid routes as "file not found" while
      # still catching genuinely-missing pages.
      private def route_resolves?(path : String, oracle : Utils::BuildOutput::Oracle) : Bool
        # Remove a trailing index.html so `/about/` and `/about/index.html`
        # resolve to the same slug.
        slug = path
        # Only a whole `index.html` segment: `/myindex.html` is its own file,
        # and chopping the suffix resolved it against `content/my.md`.
        slug = slug.rchop("index.html") if slug == "index.html" || slug.ends_with?("/index.html")
        slug = slug.rstrip("/")

        # Content sources that would render to this route.
        content_candidates = if slug.empty?
                               ["_index.md", "_index.markdown", "index.md", "index.markdown"]
                             else
                               [
                                 "#{slug}.md",
                                 "#{slug}.markdown",
                                 File.join(slug, "index.md"),
                                 File.join(slug, "index.markdown"),
                                 File.join(slug, "_index.md"),
                                 File.join(slug, "_index.markdown"),
                               ]
                             end
        return true if content_candidates.any? do |candidate|
                         source = File.join(@content_dir, candidate)
                         Utils::PathUtils.file?(source) && !@content_ignore.ignored?(source)
                       end

        # A prior build's output (`[build] output_dir`, "public" by default):
        # a pretty route lands
        # at `<slug>/index.html`, while an explicit file (an `.html` alias or a
        # pipeline-built asset such as `/css/app.css`) lands at the path itself.
        # The oracle answers false for a tree doctor may not trust — absent,
        # empty, or written by `hwaro serve` (#761).
        return true if oracle.exists?(File.join(slug, "index.html"), file_only: true)
        return true if oracle.exists?(path, file_only: true)

        # Otherwise it's a pretty route or listing (taxonomy/section page)
        # produced at build time — doctor runs BEFORE the build (often on a clean
        # checkout) so it can't see these. Treat route-style values as valid
        # rather than false-positive; the build-time PWA precache validation is
        # authoritative for genuinely-missing entries.
        path.ends_with?("/") || File.extname(slug).empty?
      end

      private def candidates(path : String) : Array(String)
        result = [path]
        if path.starts_with?("/")
          result << File.join(@static_dir, path.lchop("/"))
        elsif !path.starts_with?("#{@static_dir}#{File::SEPARATOR}") && !path.starts_with?("#{@content_dir}#{File::SEPARATOR}")
          result << File.join(@static_dir, path)
        end
        result
      end
    end
  end
end
