# Phase: ReadContent — content path collection
#
# Handles collecting content file paths from the content/ directory
# without parsing them. Creates Page and Section objects and collects
# raw files (JSON, XML) for later processing.

module Hwaro::Core::Build::Phases::ReadContent
  # Page source extensions. Must agree with the markdown processor's
  # `extensions` declaration — a `.markdown` file the processor claims but
  # this phase skips would silently vanish from the build.
  PAGE_EXTENSIONS = {".md", ".markdown"}

  private def execute_read_content_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    profiler.start_phase("ReadContent")
    result = @lifecycle.run_phase(Lifecycle::Phase::ReadContent, ctx) do
      Logger.status_phase("read")
      collect_content_paths(ctx, ctx.options.drafts)
      synthesize_generated_pages(ctx)
      # Count surfaces in the closing build receipt's "read" row instead of an
      # inline line, keeping the build quiet until the summary.
      ctx.stats.pages_read = ctx.all_pages.size
    end
    profiler.end_phase
    result
  end

  # Collect content file paths without parsing (single directory traversal)
  private def collect_content_paths(ctx : Lifecycle::BuildContext, include_drafts : Bool)
    config = ctx.config
    seen_raw = Set(String).new
    @content_index_dirs = Set(String).new

    # Single pass over content directory for both markdown and raw files.
    # Sorted: glob yields raw readdir order (hash order on APFS/ext4, name
    # order on HFS+), which would otherwise leak into `site.pages`,
    # sitemap.xml and the search index, so one tree built differently per host.
    # Keyed by the NFC spelling, so an NFD-stored tree reads (and lists) in
    # the order an NFC one does; raw bytes only order two spellings of one
    # name.
    content_paths = Dir.glob("content/**/*")
    if content_paths.all?(&.ascii_only?)
      content_paths.sort!
    else
      content_paths.sort_by! { |path| {Utils::PathUtils.nfc(path), path} }
    end
    Utils::DeniedDirs.warn("content")
    content_paths.each do |file_path|
      # `[content] ignore` first: a matched path is invisible to the build —
      # no page, section, raw file, and no symlink warning either.
      # This glob always starts at the literal content directory. Keep
      # Windows path construction for native separators.
      relative_path = {% if flag?(:windows) %}
                        Path[file_path].relative_to("content").to_s
                      {% else %}
                        file_path.lchop("content/")
                      {% end %}
      next if config && config.content_files.ignored?(relative_path)

      # lstat, not `File.directory?`: that follows symlinks, and following a
      # symlink cycle (`ln -s loop content/loop`) fails with ELOOP, which
      # `File.info?` raises as `File::Error` — aborting the whole build with a
      # raw filesystem error. lstat never follows, so a cycle is just an
      # ordinary symlink entry here.
      lstat = File.info?(file_path, follow_symlinks: false)
      next if lstat.nil? || lstat.directory?
      # An interrupted atomic write's leftover, never content.
      next if Utils::FileSafe.temp_name?(File.basename(file_path))

      if lstat.symlink?
        # A content symlink whose target lives outside the project would
        # publish a file from outside the site — `content/leak.md ->
        # ../../secrets.env` rendered straight into public/leak/index.html.
        # This is the same policy already applied to static files
        # (phases/initialize.cr), raw files and page-bundle assets
        # (phases/write.cr). Safe in-project symlinks still work; the shared
        # source policy also refuses protected targets. It answers false for
        # dangling links and cycles (realpath fails), so those are skipped
        # before the parse phase's `File.read`.
        unless Hwaro::Utils::PathUtils.publishable_project_source?(file_path, Dir.current)
          Logger.warn "Skipping content symlink that does not resolve inside the project or has a protected target: #{file_path}"
          next
        end
        # The source policy already resolved the link (realpath succeeded),
        # so this stat cannot hit the ELOOP the lstat above avoids.
        target = File.info?(file_path, follow_symlinks: true)
        next if target.nil?
        # The glob does not descend into a linked directory, so a symlinked
        # section would vanish from the site without a word.
        if target.directory?
          Logger.warn "Skipping content directory symlink (directory symlinks are not followed): #{file_path}"
          next
        end
      else
        target = lstat
      end

      # Only regular files are readable content. A FIFO or socket dropped into
      # content/ would otherwise reach the parse phase's `File.read`, and
      # `open(2)` on a writer-less FIFO blocks forever — a build that hangs
      # with no output and no error. Directories, linked ones included, were
      # dropped above.
      next unless target.file?

      ext = Path[file_path].extension.downcase

      if PAGE_EXTENSIONS.includes?(ext)
        # Process markdown file
        basename = Path[relative_path].basename
        # The extension is matched case-insensitively here, but `_index`,
        # `index` bundles and `.<lang>` suffixes (and dozens of consumers
        # comparing against `_index.md`) only know the lowercase spelling, so
        # `_index.MD` quietly became an ordinary page with no section list.
        if (written_ext = Path[file_path].extension) != ext
          Logger.warn "content/#{relative_path}: page extension #{written_ext.inspect} is not lowercase — it builds as an ordinary page, never as a section index (_index), bundle (index) or translation (.<lang>). Rename it to #{ext.inspect}."
        end
        language = extract_language_from_filename(basename, config, ext)

        clean_basename = if language
                           # basename is guaranteed to end with
                           # ".<language><ext>" (extract_language_from_filename
                           # just matched it), so plain string surgery replaces
                           # what was a per-file interpolated Regex compile.
                           "#{basename.rchop(".#{language}#{ext}")}#{ext}"
                         else
                           basename
                         end

        is_section_index = clean_basename == "_index#{ext}"
        is_index = clean_basename == "index#{ext}" || is_section_index

        if is_section_index
          page = Models::Section.new(relative_path)
          ctx.sections << page
        else
          page = Models::Page.new(relative_path)
          ctx.pages << page
        end

        path_parts = Path[relative_path].parts
        if is_section_index
          page.section = path_parts.size > 1 ? path_parts[0..-2].join("/") : ""
        elsif is_index
          page.section = path_parts.size > 2 ? path_parts[0..-3].join("/") : ""
        else
          page.section = path_parts.size > 1 ? path_parts[0..-2].join("/") : ""
        end
        page.is_index = is_index
        # The root directory is never a bundle (Page#collect_assets).
        if is_index && path_parts.size > 1
          @content_index_dirs << path_parts[0..-2].join("/")
        end
        # Default-language content carries `nil` whether or not the file
        # spells the suffix out (`about.md` vs `about.en.md`): section
        # listings, per-language feeds and lookups compare `language`
        # exactly, so an explicit default suffix silently dropped the page
        # from its section's `pages` (and a suffixed `_index.en.md` lost all
        # of its unsuffixed pages). PermalinkResolver strips the suffix.
        page.language = language == config.try(&.default_language) ? nil : language
        # Version membership is purely positional: whatever `[[versions.list]]`
        # directory the file sits under. nil (the common case) when the site
        # declares no versions.
        page.version = config.try(&.versions.for_path(relative_path))
      else
        # Collect raw files (JSON, XML) and content files. Raw JSON/XML is
        # published without an `allow_extensions` opt-in, but the
        # `[content.files]` deny rules still apply to it — `disallow_paths =
        # ["drafts/**"]` must not leak `drafts/secrets.json`.
        next if seen_raw.includes?(relative_path)

        if config && publishes_content_file?(config, relative_path)
          ctx.raw_files << Lifecycle::RawFile.new(file_path, relative_path)
          seen_raw << relative_path
        end
      end
    end
  end

  # Is the non-page file `content/<relative_path>` published by the Write
  # phase's raw lane? Raw JSON/XML is published without an
  # `allow_extensions` opt-in, but the `[content.files]` deny rules still
  # apply to it — `disallow_paths = ["drafts/**"]` must not leak
  # `drafts/secrets.json`. Shared with serve's content-file republish, which
  # used to test `allow_extensions` alone and so never refreshed an edited
  # `data.json` that every build publishes.
  def publishes_content_file?(config : Models::Config, relative_path : String) : Bool
    ext = File.extname(relative_path).downcase
    return !config.content_files.denied?(relative_path) if ext == ".json" || ext == ".xml"
    config.content_files.enabled? && config.content_files.publish?(relative_path)
  end

  # Extract the language code from a filename (`about.ko.md` -> "ko",
  # `_index.zh-tw.md` -> "zh-tw"). The candidate is whatever sits between
  # the last two dots and is matched against the DECLARED language codes
  # (plus the default) — not a fixed `[a-z]{2,3}` alphabet, which silently
  # read `about.zh-tw.md` as a regular page published at /about.zh-tw/.
  # An undeclared suffix still means "no language" (regular page).
  private def extract_language_from_filename(basename : String, config : Models::Config?, ext : String = ".md") : String?
    return unless config
    return unless config.multilingual?
    return unless basename.size > ext.size && basename[-ext.size..].downcase == ext

    Utils::PathUtils.language_suffix(basename[0, basename.size - ext.size]) do |code|
      config.languages.has_key?(code) || code == config.default_language
    end
  end

  # `[[content.generate]]` — materialize planned data pages into the build's
  # page list, HERE, so they enter the pipeline at the same point authored
  # files do and every later phase (parse, cascade/draft filtering,
  # taxonomies, feeds, search, sitemap, render, output formats) treats them
  # as ordinary content. See Core::Build::ContentGenerate for the plan
  # contract and Models::Page::Synthesis for why these pages must NOT carry
  # the `generated` flag.
  private def synthesize_generated_pages(ctx : Lifecycle::BuildContext)
    config = ctx.config
    return unless config
    return if config.content_generate.empty?
    site = @site || return

    plans = ContentGenerate.plan(config, site.data, crinja_env)
    return if plans.empty?

    # Authored content always wins a path. Collected paths cover what this
    # build read; the shared disk probe additionally covers files the
    # collect pass excluded (a draft without --drafts, a `.markdown` twin)
    # and the leaf-bundle twin `<slug>/index.md` that publishes the same
    # URL — those still OWN their URL, and a generated page silently
    # replacing an authored one is the one collision outcome this feature
    # must never produce.
    collected_paths = Set(String).new
    ctx.pages.each { |p| collected_paths << p.path }
    ctx.sections.each { |s| collected_paths << s.path }

    default_language = config.multilingual? ? config.default_language : nil
    added = Hash(String, Int32).new(0)
    plans.each do |plan|
      if collected_paths.includes?(plan.path) || ContentGenerate.authored_twin_exists?(plan.path, ignore: config.content_files, default_language: default_language,
           config: config, page_url: ContentGenerate.plan_url(plan, config))
        Logger.warn "  #{plan.origin}: skipping generated page '#{plan.path}' — an authored content file already claims that path (authored content wins)."
        next
      end
      page = Models::Page.new(plan.path)
      page.section = plan.section
      page.version = config.versions.for_path(plan.path)
      page.synthesis = Models::Page::Synthesis.new(plan.markdown, plan.item, plan.origin)
      ctx.pages << page
      collected_paths << plan.path
      added[plan.origin] += 1
    end
    ctx.invalidate_all_pages_cache

    added.each do |origin, count|
      Logger.info "  Generated #{count} page(s) from #{origin}"
    end
  end
end
