# Builder — explains the layout chosen by the normal render resolver.
module Hwaro::Core::Build
  class Builder
    record TemplateExplanation,
      source : String,
      url : String,
      status : String,
      candidates : Array(Phases::Render::TemplateCandidate),
      selected : Phases::Render::TemplateCandidate? = nil do
      include JSON::Serializable
    end

    def explain_template(target : String, options : Config::Options::BuildOptions) : TemplateExplanation
      cascade_sections = [] of Models::Section
      routes = plan_urls(options, cascade_sections: cascade_sections)
      site = @site || raise "Site not initialized"
      ctx = @context || raise "Build context not initialized"
      templates = ctx.templates
      config = site.config
      candidates = [] of Phases::Render::TemplateCandidate

      route = template_explanation_route(target, routes, config)
      if route.try(&.kind) == "source"
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
          message: "The requested URL is a copied Markdown source.",
          hint: "Use the content path or the page's HTML URL to explain its template.")
      end
      page = if route && route.kind == "page" && route.source.nil?
               ctx.all_pages.find { |item| item.synthesized? && !item.output_suppressed && "/#{item.url.lchop('/')}" == route.url }
             else
               source = (route.try(&.source) || target).lchop("./").lchop("content/")
               ctx.all_pages.find { |item| item.path == source }
             end
      unless page
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
          message: "No content page or section matches the requested path or URL.",
          hint: "Use a path under content/ or a published site URL.")
      end

      path = page.synthesis.try(&.origin) || File.join("content", page.path)
      page_url = "/#{page.url.lchop('/')}"
      url = config.with_base_path(route.try(&.url) || page_url)
      if route.try(&.kind) == "alias"
        return TemplateExplanation.new(path, url, "redirect", candidates)
      end
      destination = get_output_path(page, options.output_dir)
      if !page.render || page.output_suppressed || destination.nil?
        return TemplateExplanation.new(path, url, "unpublished", candidates)
      end
      if route.nil? || route.kind.in?("page", "section")
        planned_source = page.synthesized? ? nil : path
        unless template_owns_output?(routes, destination, options.output_dir, planned_source)
          return TemplateExplanation.new(path, url, "unpublished", candidates)
        end
      end
      if page.has_redirect?
        return TemplateExplanation.new(path, url, "redirect", candidates)
      end

      if route.try(&.kind) == "reading"
        name = Content::ReadingView::TEMPLATE
        template_candidate?(name, "reading", templates, candidates)
        unless candidates.last.available
          candidates << Phases::Render::TemplateCandidate.new(name, "built-in reading layout", nil, true)
        end
      else
        origin = page.template ? template_setting_source(page, cascade_sections, config, path) : nil
        determine_template(page, templates, site, trace: candidates, template_source: origin)
      end
      selected = candidates.find(&.available)
      TemplateExplanation.new(path, url, selected ? "template" : "raw-content", candidates, selected)
    end

    # Distinct URL spellings can publish the same file. The last writer in
    # the URL plan owns that file, even if its URL has different escaping.
    private def template_owns_output?(routes : Array(PlannedUrl), destination : String, output_dir : String, source : String?) : Bool
      root = File.expand_path(output_dir, output_cwd)
      return false unless expected = Utils::PathUtils.relative_path(destination, root)
      folds_case = Utils::PathUtils.case_folding_fs?(Dir.exists?(root) ? root : output_cwd)
      expected = Utils::PathUtils.output_fold_key(expected) if folds_case
      owner = routes.reverse_each.find do |entry|
        next false unless key = Utils::PathUtils.output_file_key(entry.url)
        if entry.url.ends_with?('/') || entry.kind.in?("page", "section", "taxonomy", "term", "pagination")
          key = Path.posix(key, "index.html").to_s
        end
        key = Utils::PathUtils.output_fold_key(key) if folds_case
        key == expected
      end
      !!owner && owner.kind.in?("page", "section") && owner.source == source
    end

    private def template_explanation_route(target : String, routes : Array(PlannedUrl), config : Models::Config) : PlannedUrl?
      if target.starts_with?("http://") || target.starts_with?("https://")
        url = URI.parse(target)
        base = URI.parse(config.base_url)
        return unless base.host && url.host && url.user.nil? && url.password.nil? && template_url_origin(url) == template_url_origin(base)
        path = url.path.empty? ? "/" : url.path
        unprefixed = Utils::PathUtils.strip_url_base_path(path, config.base_path)
        return if !config.base_path.empty? && unprefixed == path
        find_template_route(routes, unprefixed.empty? ? "/" : unprefixed)
      elsif target.starts_with?('/') && !target.starts_with?("//")
        path = target.split(/[?#]/, 2).first
        unprefixed = Utils::PathUtils.strip_url_base_path(path, config.base_path)
        find_template_route(routes, unprefixed.empty? ? "/" : unprefixed) || find_template_route(routes, path)
      end
    rescue URI::Error | OverflowError
      nil
    end

    private def template_url_origin(url : URI)
      scheme = url.scheme.try(&.downcase)
      {scheme, url.host.try(&.downcase), url.port || (scheme == "https" ? 443 : 80)}
    end

    private def find_template_route(routes : Array(PlannedUrl), path : String) : PlannedUrl?
      resolver = Content::Processors::InternalLinkResolver
      key = resolver.route_key(path)
      routes.find { |entry| entry.url == path } || routes.find { |entry| resolver.route_key(entry.url) == key }
    end

    private def template_setting_source(page : Models::Page, cascade_sections : Array(Models::Section), config : Models::Config, path : String) : String?
      return "#{path} (front matter)" if page.front_matter_keys.includes?("template")

      if map = @cascade_map
        ancestor : String? = nil
        each_ancestor_cascade(page, map) do |directory, cascade|
          ancestor = directory if cascade.has_key?("template")
        end
        if directory = ancestor
          language = effective_cascade_language(page)
          section = cascade_sections.reverse_each.find do |item|
            parent = File.dirname(item.path)
            parent = "" if parent == "."
            directory == parent && language == effective_cascade_language(item) && item.cascade.has_key?("template")
          end
          return "#{File.join("content", section.path)} ([cascade])" if section
        end
      end

      "[[content.schema]] default" if Content::FrontMatterSchema.rule_for(config, page.section)
    end
  end
end
