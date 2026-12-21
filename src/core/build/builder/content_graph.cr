module Hwaro::Core::Build
  class Builder
    record GraphNode, url : String, language : String, title : String, kind : String, source : String? do
      include JSON::Serializable
    end

    # Use the URL planner's final owners and the build's body-link resolver.
    # A template need not enable page.backlinks to use this diagnostic.
    def content_graph(options : Config::Options::BuildOptions, language : String? = nil, *, orphans_only : Bool = false)
      routes = plan_urls(options).to_h { |route| {route.url, route} }
      site = @site || raise "Site not initialized"
      config = site.config
      if language && language != config.default_language && !config.languages.has_key?(language)
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
          message: "Unknown language: #{language.inspect}")
      end
      all_pages = (site.pages + site.sections).as(Array(Models::Page))
      refresh_wikilink_index(all_pages, site)
      pages_by_path = build_pages_by_path(site)
      base = URI.parse(config.base_url)
      base_path = config.base_path
      unless base_path.empty?
        needs_prefix = Content::Processors::InternalLinkResolver.root_prefix_predicate(base_path, pass_link_routes(site, pages_by_path))
      end
      nodes = [] of GraphNode
      urls = {} of String => String
      by_route = {} of String => Models::Page
      pages = all_pages.select do |page|
        next false unless page.published_content?
        code = page.language || config.default_language
        next false if language && code != language
        route = routes["/#{page.url.lchop('/')}"]?
        next false unless route && route.kind.in?("page", "section")
        url = config.with_base_path(route.url)
        nodes << GraphNode.new(url, code, page.title, route.kind, route.source) unless orphans_only
        by_route[Content::Processors::InternalLinkResolver.route_key(route.url)] = page
        urls[page.path] = url
        true
      end

      edges = [] of NamedTuple(from: String, to: String)
      without_incoming = urls.values.to_set
      pages.each do |source|
        break if orphans_only && without_incoming.empty?
        origin = urls[source.path]
        source_uri = URI.parse(origin)
        targets = outbound_link_targets(source) do |link|
          if link.starts_with?("@/")
            path = link.lchop("@/").partition('#')[0].partition('?')[0]
            Content::Processors::InternalLinkResolver.page_for(pages_by_path, path)
          elsif route = graph_route(link, source_uri, base, base_path, needs_prefix)
            by_route[route]?
          end
        end
        targets.each do |target|
          next if target.same?(source) || target.language != source.language
          next unless destination = urls[target.path]?
          edges << {from: origin, to: destination} unless orphans_only
          without_incoming.delete(destination)
        end
      end
      {nodes: nodes.sort_by!(&.url), edges: edges.sort_by! { |edge| {edge[:from], edge[:to]} },
       without_incoming: without_incoming.to_a.sort!}
    end

    # The build prefixes root-relative links. Absolute links must already
    # belong to the configured deployment, including its path and port.
    private def graph_route(link : String, source : URI, base : URI, base_path : String, needs_prefix : Proc(String, Bool)?) : String?
      resolver = Content::Processors::InternalLinkResolver
      if resolver.has_own_origin?(link)
        return unless base.host
        uri = base.resolve(link)
        return unless graph_origin(uri) == graph_origin(base)
        path = uri.path.presence || "/"
      else
        link = base_path + link if needs_prefix.try(&.call(link))
        path = source.resolve(link).path
      end
      return unless base_path.empty? || path == base_path || path.starts_with?("#{base_path}/")
      resolver.route_key(Utils::PathUtils.strip_url_base_path(path, base_path))
    rescue URI::Error | OverflowError
      nil
    end

    private def graph_origin(uri : URI)
      scheme = uri.scheme.try(&.downcase)
      {scheme, uri.host.try(&.downcase), uri.port || (scheme == "https" ? 443 : 80)}
    end
  end
end
