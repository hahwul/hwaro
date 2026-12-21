module Hwaro::Core::Build
  class Builder
    record GraphNode, url : String, language : String, title : String, kind : String, source : String? do
      include JSON::Serializable
    end

    # Use the URL planner's final owners and the build's body-link resolver.
    # A template need not enable page.backlinks to use this diagnostic.
    def content_graph(options : Config::Options::BuildOptions, language : String? = nil)
      routes = plan_urls(options).to_h { |route| {route.url, route} }
      site = @site || raise "Site not initialized"
      config = site.config
      if language && language != config.default_language && !config.languages.has_key?(language)
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
          message: "Unknown language: #{language.inspect}")
      end
      # Planning skips the summary pass that normally populates both.
      refresh_wikilink_index((site.pages + site.sections).as(Array(Models::Page)), site)
      compute_backlinks(site)

      nodes = [] of GraphNode
      urls = {} of String => String
      pages = (site.pages + site.sections).select do |page|
        next false unless page.published_content?
        code = page.language || config.default_language
        next false if language && code != language
        route = routes["/#{page.url.lchop('/')}"]?
        next false unless route && route.kind.in?("page", "section")
        url = config.with_base_path(route.url)
        nodes << GraphNode.new(url, code, page.title, route.kind, route.source)
        urls[page.path] = url
        true
      end

      edges = [] of NamedTuple(from: String, to: String)
      without_incoming = [] of String
      pages.each do |page|
        target = urls[page.path]
        before = edges.size
        page.backlinks.each do |source|
          if origin = urls[source.path]?
            edges << {from: origin, to: target}
          end
        end
        without_incoming << target if edges.size == before
      end
      {nodes: nodes.sort_by!(&.url), edges: edges.sort_by! { |edge| {edge[:from], edge[:to]} },
       without_incoming: without_incoming.sort!}
    end
  end
end
