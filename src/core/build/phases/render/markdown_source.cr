# Render phase — opt-in Markdown source (`[markdown_source]`).
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr.
# Parts only reopen the module: no requires, no load-time statements
# (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  # One answer for the template variable, the copied file, and `tool urls`.
  # `url` is "" whenever `dest` is nil in copy mode, so a template cannot
  # link to a file this build does not write. The warning for an unsafe
  # source is the writer's job (`publish_markdown_source`), not this method's:
  # templates and `tool urls` call it too.
  private def markdown_source_for(page : Models::Page, output_dir : String, *, plan_only : Bool = false) : NamedTuple(url: String, dest: String?, source_file: String?, unsafe: Bool)
    none = {url: "", dest: nil.as(String?), source_file: nil.as(String?), unsafe: false}
    cfg = markdown_source_config
    return none unless cfg && cfg.enabled
    return none unless markdown_source_page?(page)
    located = cfg.authored_source(page.path, output_cwd)
    return none unless located
    if located[:unsafe]
      return {url: "", dest: nil.as(String?), source_file: located[:file], unsafe: true}
    end
    if cfg.repository_mode?
      return {url: cfg.repository_url(page.path), dest: nil.as(String?), source_file: located[:file], unsafe: false}
    end
    dest = markdown_source_dest(page, output_dir, plan_only: plan_only)
    return none unless dest
    {url: cfg.copy_url(page.url), dest: dest, source_file: located[:file], unsafe: false}
  end

  private def markdown_source_config : Models::MarkdownSourceConfig?
    (@config || @site.try(&.config)).try(&.markdown_source)
  end

  # `page.source_url`. Empty when the feature is off, before any filesystem
  # or output-directory lookup.
  private def page_source_url(page : Models::Page) : String
    cfg = markdown_source_config
    return "" unless cfg && cfg.enabled
    return "" unless output_dir = @context.try(&.options.output_dir)
    markdown_source_for(page, output_dir)[:url]
  end

  private def markdown_source_page?(page : Models::Page) : Bool
    page.render && !page.draft && !page.unpublished && !page.output_suppressed &&
      !page.has_redirect? && !page.generated && !page.synthesized?
  end

  private def markdown_source_copy? : Bool
    cfg = markdown_source_config
    !!cfg && cfg.enabled && !cfg.repository_mode?
  end

  private def record_markdown_source_directories(files : Hash(String, String)) : Nil
    @markdown_source_directories.clear
    @markdown_source_claimed_files.clear
    return unless markdown_source_copy?
    output_dir = @context.try(&.options.output_dir) || output_cwd
    probe_dir = Dir.exists?(output_dir) ? output_dir : output_cwd
    @markdown_source_fold_case = Utils::PathUtils.case_folding_fs?(probe_dir)
    seen = Set(String).new
    directories = files.keys.map { |file| File.dirname(file) }
    directories.concat(@static_dirs)
    directories.each { |dir| record_markdown_source_directory(dir, seen) }
  end

  private def record_markdown_source_directory(dir : String, seen : Set(String)) : Nil
    until dir == "." || !seen.add?(dir)
      key = markdown_source_directory_key(dir)
      @markdown_source_directories << key if File.basename(key) == "index.md"
      dir = File.dirname(dir)
    end
  end

  private def record_markdown_source_aux_directories(site : Models::Site, templates : Hash(String, String), output_dir : String, *, plan_only : Bool = false) : Nil
    return unless markdown_source_copy?

    seen = Set(String).new
    root = File.expand_path(output_dir, output_cwd)
    paths = bundle_asset_outputs(output_dir) + planned_raw_output_paths(output_dir)
    paths.each do |file|
      next unless relative = Utils::PathUtils.relative_path(File.expand_path(file, output_cwd), root)
      record_markdown_source_directory(File.dirname(relative), seen)
    end

    reserved = planned_auxiliary_outputs(site.config, output_dir, plan_assets: plan_only) do |relative|
      markdown_source_directory_key(relative).split('/').includes?("index.md")
    end
    unless plan_only
      @generated_claims_mutex.synchronize do
        reserved.concat(@generator_output_claims)
        reserved.concat(@sass_output_claims)
      end
    end
    reserved.each do |file|
      next unless relative = Utils::PathUtils.relative_path(File.expand_path(file, output_cwd), root)
      key = markdown_source_directory_key(relative)
      @markdown_source_claimed_files << key if File.basename(key) == "index.md"
      record_markdown_source_directory(File.dirname(relative), seen)
    end

    # A taxonomy directory combines its language prefix with its URL name.
    # Test their decoded spelling before asking the writer for live paths.
    taxonomy_paths = site.config.taxonomies.map(&.name) + site.config.languages.keys
    if taxonomy_paths.any? { |name| (path = url_output_path(name)) && markdown_source_directory_key(path).split('/').includes?("index.md") }
      Content::Taxonomies.planned_urls(site, output_dir).each do |route|
        next if route.kind == "feed"
        next unless dir = Utils::PathUtils.output_file_key(route.url)
        record_markdown_source_directory(dir, seen) unless dir.empty?
      end
    end

    site.sections.each do |section|
      next if section.output_suppressed || !section.render
      paginate_path = markdown_source_directory_key(section.paginate_path)
      next unless paginate_path.split('/').includes?("index.md")
      next unless parent = url_output_path(section.url.lchop("/"))
      next unless paginated_section?(section, determine_template(section, templates, site))
      if section_pagination(section, site).paginated_pages.size > 1
        record_markdown_source_directory(Path.posix(parent, section.paginate_path).to_s, seen)
      end
    end
  end

  private def markdown_source_directory_key(path : String) : String
    @markdown_source_fold_case ? Utils::PathUtils.output_fold_key(path) : path
  end

  # A kept tree can still hold a source file at a newly claimed
  # directory, or a retired route directory where the copy now belongs.
  private def reclaim_markdown_source_destinations(pages : Array(Models::Page), output_dir : String) : Nil
    return unless @kept_output_dir && markdown_source_copy?

    files = @markdown_source_directories.compact_map do |dir|
      path = File.join(output_dir, dir)
      path if File.info?(path, follow_symlinks: false).try(&.file?)
    end
    directories = pages.compact_map do |page|
      dest = markdown_source_for(page, output_dir, plan_only: true)[:dest]
      dest if dest && Dir.exists?(dest)
    end
    return if files.empty? && directories.empty?

    # The current plan reserved live routes. Their prior files are
    # evidence of ownership, not a reason to keep a now-retired output.
    retired = retired_output_check(output_dir, live_generated_replacement_paths(output_dir, include_recorded_outputs: false))
    files.each { |path| remove_stale_file_in_the_way(path, &retired) }
    directories.each { |path| remove_stale_dir_in_the_way(path, &retired) }
  end

  # Sibling `index.md` of this page's HTML, or nil. `get_output_path` returns
  # nil instead of the output root, and a destination that is not that sibling
  # is not written.
  private def markdown_source_dest(page : Models::Page, output_dir : String, *, plan_only : Bool) : String?
    return if collision_suppressed?(page, page.url)
    html = get_output_path(page, output_dir, "index.html")
    dest = get_output_path(page, output_dir, "index.md")
    return unless html && dest
    return if dest == html
    return unless File.basename(dest) == "index.md"
    return unless File.dirname(dest) == File.dirname(html)
    return unless relative = Utils::PathUtils.relative_path(dest, File.expand_path(output_dir, output_cwd))
    key = markdown_source_directory_key(relative)
    return if @markdown_source_directories.includes?(key) || @markdown_source_claimed_files.includes?(key)
    return if !plan_only && Dir.exists?(dest)
    owner = page_output_owner(dest, output_dir)
    return if owner && owner != page.path
    dest
  end

  private def publish_markdown_source(page : Models::Page, output_dir : String, verbose : Bool) : Nil
    plan = markdown_source_for(page, output_dir)
    if plan[:unsafe]
      Logger.warn "Not publishing Markdown source for #{page.path}: its file is outside the content directory or has a protected target."
      return
    end
    dest = plan[:dest]
    source = plan[:source_file]
    return unless dest && source
    ensure_dir(File.dirname(dest))
    Hwaro::Utils::FileSafe.atomic_copy(source, dest, into_directory: false)
    record_page_derived_output(page.path, dest)
    Logger.action :create, dest if verbose
  end
end
