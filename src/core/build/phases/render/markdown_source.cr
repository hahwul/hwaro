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
  private def markdown_source_for(page : Models::Page, output_dir : String) : NamedTuple(url: String, dest: String?, source_file: String?, unsafe: Bool)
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
    dest = markdown_source_dest(page, output_dir)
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

  # Sibling `index.md` of this page's HTML, or nil. `get_output_path` returns
  # nil instead of the output root, and a destination that is not that sibling
  # is not written.
  private def markdown_source_dest(page : Models::Page, output_dir : String) : String?
    return if collision_suppressed?(page, page.url)
    html = get_output_path(page, output_dir, "index.html")
    dest = get_output_path(page, output_dir, "index.md")
    return unless html && dest
    return if dest == html
    return unless File.basename(dest) == "index.md"
    return unless File.dirname(dest) == File.dirname(html)
    return if Dir.exists?(dest)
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
