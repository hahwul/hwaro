# Phase: Output Formats — sibling non-HTML output files (see `[outputs]`)
#
# HTML always renders. This module additively renders sibling
# `<url>/index.<fmt>` files (json/txt/xml/csv) from user-supplied
# `templates/<name>.<fmt>.jinja` templates for pages/sections that opt in via
# config (`[outputs]`) or front matter (`page.extra["outputs"]`). Hooked into
# the render phase (see Phases::Render#render_page) so pagination naturally
# limits generation to page 1 of a section.
require "../../../content/reading_view"

module Hwaro::Core::Build::Phases::OutputFormats
  # MIME types for the `rel=alternate` link tags (see `alternate_output_tags`)
  # and the dev server's Content-Type header.
  FORMAT_MIME = {
    "json" => "application/json",
    "xml"  => "application/xml",
    "txt"  => "text/plain",
    "csv"  => "text/csv",
  }

  # Match an index.<fmt> directory in a planned HTML path. Keep the trailing
  # slash out of the match so adjacent format directories are both found.
  private FORMAT_DIRECTORY = /(?:\A|\/)index\.(?:#{Models::OutputsConfig::VALID_FORMATS.join("|")})(?=\/)/i

  private def validate_format_output_directories(pages : Array(Models::Page), config : Models::Config, output_dir : String) : Nil
    directories = {} of String => String
    @page_output_files.each do |file, source|
      next unless dotted_output_directory?(file)
      file.scan(FORMAT_DIRECTORY) do |match|
        directory = file.byte_slice(0, match.byte_end(0))
        directories[directory] ||= source
      end
    end
    return if directories.empty?

    folds_case = Utils::PathUtils.case_folding_fs?(output_dir)
    files = folds_case ? @page_output_files.transform_keys { |file| Utils::PathUtils.output_fold_key(file) } : @page_output_files
    pages_by_path = pages.index_by(&.path)
    directories.keys.sort!.each do |directory|
      key = folds_case ? Utils::PathUtils.output_fold_key(directory) : directory
      parent, _, filename = key.rpartition('/')
      next unless owner = files[Path.posix(parent, "index.html").to_s]?
      format = filename.lchop("index.")
      next unless effective_output_formats(pages_by_path[owner], config).includes?(format)

      blocking_page = directories[directory]
      raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_IO,
        message: "Output format '#{format}' for '#{owner}' needs '#{directory}' as a file, but page '#{blocking_page}' needs it as a directory.",
        hint: "Change the output path of '#{blocking_page}' or remove '#{format}' from the output formats for '#{owner}'.",
      )
    end
  end

  # Effective set of extra output formats for `page`, after applying (in
  # order): the generated/redirect/404 exclusions, a front matter override
  # (`outputs = [...]`, which takes total precedence — including an explicit
  # `[]` to opt back out), and finally the `[outputs]` config default plus its
  # `sections` allowlist.
  def effective_output_formats(page : Models::Page, config : Models::Config) : Array(String)
    return [] of String if page.generated || page.has_redirect? || page.path == "404.html"

    if extra_val = page.extra["outputs"]?
      arr = extra_val.as?(Array(String))
      unless arr
        warn_once(page, "Front matter 'outputs' for #{page.path} must be a list of format names (#{Models::OutputsConfig::VALID_FORMATS.join(", ")}); ignoring and rendering HTML only.")
        return [] of String
      end

      invalid = arr.reject { |f| Models::OutputsConfig::VALID_FORMATS.includes?(f) }
      unless invalid.empty?
        warn_once(page, "Front matter 'outputs' for #{page.path} has unknown format(s) #{invalid.join(", ")} (valid: #{Models::OutputsConfig::VALID_FORMATS.join(", ")}); ignoring and rendering HTML only.")
        return [] of String
      end

      return arr
    end

    base = page.is_a?(Models::Section) ? config.outputs.section : config.outputs.page
    return base if base.empty?
    # The `sections` allowlist scopes *section* output only (the documented
    # contract); page-level output is unscoped. Gating pages on it too meant
    # `sections = ["posts"]` silently dropped `page` formats everywhere
    # outside posts/ — scope page output per-section via `[cascade.extra]`
    # instead.
    return base unless page.is_a?(Models::Section)
    return base if config.outputs.sections.empty?

    matches_section = config.outputs.sections.any? { |s| page.section == s || page.section.starts_with?("#{s}/") }
    matches_section ? base : [] of String
  end

  # Log+record a build warning at most once per page (subsequent calls with
  # the same message are silent) — mirrors the dedup pattern used elsewhere
  # for repeated per-page warnings (e.g. `determine_template`).
  private def warn_once(page : Models::Page, msg : String)
    return if page.build_warnings.includes?(msg)
    Logger.warn msg
    page.build_warnings << msg
  end

  # Resolve the template to use for `fmt` on `page`, following the chain
  # `<entry-template>.<fmt>` -> `section.<fmt>` (sections only) -> `page.<fmt>`.
  # Raises a classified HWARO_E_TEMPLATE error listing every name tried when
  # none of them exist — a missing format template is a hard build failure,
  # not a silent skip.
  def determine_format_template(page : Models::Page, fmt : String, templates : Hash(String, String), site : Models::Site) : String
    entry = determine_template(page, templates, site)

    candidates = [] of String
    candidates << "#{entry}.#{fmt}"
    candidates << "section.#{fmt}" if page.is_a?(Models::Section)
    candidates << "page.#{fmt}"
    candidates.uniq!

    candidates.each do |name|
      return name if templates.has_key?(name)
    end

    raise Hwaro::HwaroError.new(
      code: Hwaro::Errors::HWARO_E_TEMPLATE,
      message: "No template found for output format '#{fmt}' on #{page.path}. Tried: #{candidates.join(", ")}.",
      hint: "Create one of: #{candidates.map { |name| "templates/#{name}.jinja" }.join(", ")}.",
    )
  end

  # True when one of `page`'s extra output formats resolves to a template in
  # `affected`. The serve-mode selective re-render checks this alongside the
  # HTML entry template: editing e.g. `templates/page.json.jinja` leaves the
  # entry template untouched, so without this check no page re-renders and
  # the sibling `index.json` files serve stale content until a full rebuild.
  def format_templates_affected?(page : Models::Page, templates : Hash(String, String), site : Models::Site, affected : Set(String)) : Bool
    formats = effective_output_formats(page, site.config)
    return false if formats.empty?

    formats.any? do |fmt|
      name = begin
        determine_format_template(page, fmt, templates, site)
      rescue Hwaro::HwaroError
        # No template exists for this format — render_page will surface that
        # for the page when something else selects it; a missing template
        # can't be the one that changed.
        nil
      end
      name ? affected.includes?(name) : false
    end
  end

  # Render and write every enabled extra format for `page`. No-op when
  # `effective_output_formats` is empty — the common case when the feature
  # isn't configured at all, so this is a cheap guard on every page.
  def render_output_formats(
    page : Models::Page,
    site : Models::Site,
    templates : Hash(String, String),
    output_dir : String,
    html_content : String,
    toc_html : String,
    toc_headers : Array(Models::TocHeader),
    verbose : Bool,
    global_vars : Hash(String, Crinja::Value)?,
    crinja_env_override : Crinja? = nil,
    template_cache_override : Hash(UInt64, Crinja::Template)? = nil,
  )
    formats = effective_output_formats(page, site.config)
    return if formats.empty?

    formats.each do |fmt|
      template_name = determine_format_template(page, fmt, templates, site)
      template_content = templates[template_name]
      content = apply_template(template_content, html_content, page, site, "", toc_html, templates, toc_headers,
        global_vars: global_vars, crinja_env_override: crinja_env_override, template_cache_override: template_cache_override,
        template_name: template_name, text_output: fmt != "xml")
      write_format_output(page, output_dir, fmt, content, verbose)
    end
  end

  # Write a single format's rendered content to `<url>/index.<fmt>`. Computes
  # the path directly via OutputGuard (rather than through get_output_path's
  # HTML-oriented root fallback) so a rejected path is skipped with a warning
  # instead of silently colliding multiple pages onto one shared root-level
  # `index.<fmt>` file.
  def write_format_output(page : Models::Page, output_dir : String, fmt : String, content : String, verbose : Bool)
    url_path = url_output_path(page.url.lchop("/"))
    unless url_path
      Logger.warn "Skipping #{fmt} output for #{page.path}: a path segment in #{page.url.inspect} would escape the output directory."
      return
    end
    candidate = File.join(output_dir, url_path, "index.#{fmt}")
    output_path = Utils::OutputGuard.safe_output_path(candidate, output_dir, output_cwd)
    unless output_path
      Logger.warn "Skipping #{fmt} output outside output directory: #{candidate}"
      return
    end

    ensure_dir(Path[output_path].dirname.to_s)
    publish_output(output_path, content)
    Logger.action :create, output_path if verbose
  end

  # The URL planner runs without generators. Probe only configured names
  # that could claim a requested output file or one of its parents.
  private def planned_auxiliary_outputs(config : Models::Config, output_dir : String, *, plan_assets : Bool, &blocks_output : String -> Bool) : Array(String)
    pages = @context.try(&.all_pages) || [] of Models::Page
    root = File.expand_path(output_dir, output_cwd)
    candidate = ->(path : String) do
      relative = Utils::PathUtils.relative_path(File.expand_path(path, output_cwd), root)
      !!relative && blocks_output.call(relative)
    end
    paths = Content::Seo::Sitemap.published_outputs(config, output_dir, include_parts: false)
    paths.concat(Content::Seo::Feeds.published_outputs(pages, config, output_dir, warn_on_collision: false))
    paths.concat(Content::Seo::Llms.published_outputs(config, output_dir))
    paths << File.join(output_dir, File.basename(config.robots.filename)) if config.robots.enabled
    if search = Content::Search.planned_classic_index(pages, config, output_dir, &candidate)
      paths << search
    end
    paths.concat(sass_entry_outputs(output_dir)) if plan_assets
    if plan_assets && config.assets.enabled
      pipeline = Assets::Pipeline.new(config.assets, config.sass.enabled)
      paths.concat(pipeline.outputs_needing_validation(output_dir, &candidate))
    end
    paths.select!(&candidate)
  end

  private def each_reading_view(site : Models::Site, output_dir : String, occupied : Set(String), & : Models::Section, String ->) : Nil
    sections = Content::ReadingView.sections(site)
    return if sections.empty?

    probe_dir = Dir.exists?(output_dir) ? output_dir : output_cwd
    fold_case = Utils::PathUtils.case_folding_fs?(probe_dir)
    files = Set(String).new(occupied.size)
    directories = Set(String).new
    occupied.each do |path|
      expanded = File.expand_path(path, output_cwd)
      key = fold_case ? Utils::PathUtils.output_fold_key(expanded) : expanded
      directories << File.dirname(key) if files.add?(key)
    end
    @static_dirs.each do |dir|
      expanded = File.expand_path(File.join(output_dir, dir), output_cwd)
      directories << (fold_case ? Utils::PathUtils.output_fold_key(expanded) : expanded)
    end
    sections.each do |section|
      next unless path = get_output_path(section, output_dir, Content::ReadingView::FILENAME)
      key = fold_case ? Utils::PathUtils.output_fold_key(path) : path
      prefix = "#{key}/"
      if files.includes?(key) || directories.any? { |dir| dir == key || dir.starts_with?(prefix) }
        Logger.warn "Skipping reading view for #{section.path}: #{Content::ReadingView.url(section)} is already published."
        next
      end
      files << key
      yield section, path
    end
  end

  # A reading view depends on every published chapter body, so write it once
  # after the full Render phase has populated page.content.
  private def render_reading_views(site : Models::Site, templates : Hash(String, String), output_dir : String, minify : Bool, verbose : Bool) : Nil
    return if site.config.outputs.print_sections.empty?

    occupied = live_generated_replacement_paths(output_dir, current_derived_only: true)
    root = Path[output_dir].expand(output_cwd)
    name = Content::ReadingView::TEMPLATE
    template = templates[name]? || Content::ReadingView::DEFAULT_TEMPLATE
    each_reading_view(site, output_dir, occupied) do |section, path|
      if Dir.exists?(path) && !reclaim_output_directory(path, output_dir, occupied)
        Logger.warn "Skipping reading view for #{section.path}: #{Content::ReadingView.url(section)} is a directory."
        next
      end
      body = Content::ReadingView.body(section, site)
      html = Content::Processors::TemplateEngine.without_render_reads do
        apply_template(template, body, section, site, "", "", templates, template_name: name,
          global_vars: @render_global_vars, page_url_override: Content::ReadingView.url(section))
      end
      html = Utils::HtmlMinifier.minify(html) if minify
      html = privacy_rewrite(html, section.path)
      ensure_dir(File.dirname(path))
      publish_output(path, html)
      claim_generated_output(File.join(output_dir, Path[path].relative_to(root).to_s))
      record_html_stats(html, path)
      Logger.action :create, path if verbose
    end
  end

  # Output paths `formats` would resolve to for `page`, skipping any that
  # fail the OutputGuard check. Used by the cache (to detect a deleted sibling
  # file) and by stale-output removal (when a page's source disappears).
  def format_output_paths(page : Models::Page, output_dir : String, formats : Array(String)) : Array(String)
    return [] of String if formats.empty?
    url_path = url_output_path(page.url.lchop("/"))
    return [] of String unless url_path
    formats.compact_map do |fmt|
      candidate = File.join(output_dir, url_path, "index.#{fmt}")
      Utils::OutputGuard.safe_output_path(candidate, output_dir, output_cwd)
    end
  end

  # `<link rel="alternate" type="MIME" href="ABS">` tags for every enabled
  # format on `page`, one per line — empty string when no formats apply.
  # `ABS` matches the same `base_url + page.url` pattern used by
  # `canonical_tag`/`hreflang_tags` so subpath deployments resolve correctly.
  def alternate_output_tags(page : Models::Page, config : Models::Config) : String
    formats = effective_output_formats(page, config)
    return "" if formats.empty?

    base = config.base_url
    url_path = page.url.starts_with?("/") ? page.url : "/#{page.url}"
    # The sibling file is written at `<url>/index.<fmt>` (a directory join),
    # so the advertised href needs the separating slash too — otherwise a
    # page whose URL lacks a trailing slash (e.g. a custom `path`) yields
    # `/downloadsindex.json` instead of `/downloads/index.json`.
    url_path += "/" unless url_path.ends_with?("/")

    formats.map do |fmt|
      mime = FORMAT_MIME[fmt]? || "application/octet-stream"
      # Percent-encoded like the canonical link and the sitemap, so a page
      # at `/f g/` or `/über/` advertises a valid URL.
      href = Utils::TextUtils.encode_url_path("#{base}#{url_path}index.#{fmt}")
      %(<link rel="alternate" type="#{mime}" href="#{HTML.escape(href)}">)
    end.join("\n  ")
  end
end
