module Hwaro::Core::Build
  class Builder
    record GraphNode, url : String, language : String, title : String, kind : String, source : String? do
      include JSON::Serializable
    end

    # Use the URL planner's final owners and the build's body-link resolver.
    # A template need not enable page.backlinks to use this diagnostic.
    def content_graph(options : Config::Options::BuildOptions, language : String? = nil, *, orphans_only : Bool = false, follow_aliases : Bool = false)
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

      aliases = graph_aliases(routes, by_route) if follow_aliases
      edges = [] of NamedTuple(from: String, to: String)
      without_incoming = urls.values.to_set
      pages.each do |source|
        break if orphans_only && without_incoming.empty?
        origin = urls[source.path]
        source_uri = URI.parse(origin)
        targets = graph_link_targets(source, config.markdown) do |link|
          if link.starts_with?("@/")
            path = link.lchop("@/").partition('#')[0].partition('?')[0]
            Content::Processors::InternalLinkResolver.page_for(pages_by_path, path)
          elsif path = graph_path(link, source_uri, base, base_path, needs_prefix)
            by_route[Content::Processors::InternalLinkResolver.route_key(path)]? ||
              aliases.try { |index| graph_alias_target(path, index) }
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

    private def graph_link_targets(source : Models::Page, markdown : Models::MarkdownConfig, &resolve : String -> Models::Page?) : Set(Models::Page)
      raw = source.raw_content
      # Keep the build's lightweight scanner for simple links. Only graph
      # needs the parser to distinguish images, reference uses and autolinks.
      unless raw.includes?('<') || Utils::ByteScan.includes?(raw, "![") || Utils::ByteScan.includes?(raw, "]:")
        return outbound_link_targets(source) do |link|
          yield link.includes?('&') ? HTML.unescape(link) : link
        end
      end

      raw = strip_shortcode_spans(raw) if content_may_contain_shortcodes?(raw)
      if index = @wikilink_index
        raw = Content::Processors::Wikilinks.rewrite(raw, source, index, safe: markdown.safe, warn: false, math: markdown.math)
      end
      if markdown.math
        raw = Content::Processors::MarkdownExtensions.protect_math(raw) do |stashed, _|
          stashed.gsub(Content::Processors::MarkdownExtensions::MATH_PLACEHOLDER_RE, " ")
        end
        raw = raw.gsub(Content::Processors::Wikilinks::TEX_TOKEN, " ")
      end

      targets = Set(Models::Page).new
      if Content::MarkdownBackend.native?
        Content::MarkdownEngine.each_target(raw, markdown.safe) do |value, html|
          if html
            each_graph_href(value) do |href|
              target = resolve.call(href)
              targets << target if target
            end
          else
            target = resolve.call(value)
            targets << target if target
          end
          nil
        end
        return targets
      end
      walker = Markd::Parser.parse(raw).walker
      while step = walker.next
        node, entering = step
        next unless entering
        case node.type
        when .image?
          walker.resume_at(node, false) # Alt text cannot contain navigable links.
        when .link?
          # Markd already resolved references and decoded entities.
          target = yield node.data["destination"].as(String)
          targets << target if target
        when .html_inline?, .html_block?
          next if markdown.safe
          each_graph_href(node.text) do |href|
            target = yield href
            targets << target if target
          end
        end
      end
      targets
    end

    private def each_graph_href(html : String, & : String ->) : Nil
      html = html.gsub(/<!--.*?(?:-->|\z)/m, "") if html.includes?("<!--")
      Content::Processors::MarkdownExtensions.outside_raw_text(html) do |chunk|
        chunk.scan(Content::Processors::InternalLinkResolver::TAG_REGEX) do |tag|
          next unless tag[1].downcase.in?("a", "area")
          tag[2].scan(Utils::TextUtils::HTML_ATTRIBUTE_RE) do |attr|
            next unless attr[1].compare("href", case_insensitive: true) == 0
            value = attr[2]? || attr[3]? || attr[4]?
            yield HTML.unescape(value).strip if value
            break
          end
        end
        chunk
      end
    end

    # The plan has already removed suppressed aliases. Index the winning
    # output files, including explicit .html/.htm stubs, never raw front matter.
    private def graph_aliases(routes : Hash(String, PlannedUrl), by_route : Hash(String, Models::Page))
      aliases = {} of String => Models::Page
      routes.each_value do |route|
        next unless file = route.output_file_key
        # A later writer may publish the same file at a different URL.
        aliases.delete(file)
        next unless route.kind == "alias" && (target = route.redirect_target)
        next unless owner = routes["/#{target.lchop('/')}"]?
        next unless owner.kind.in?("page", "section") && owner.source == route.source
        if page = by_route[Content::Processors::InternalLinkResolver.route_key(owner.url)]?
          aliases[file] = page
        end
      end
      aliases
    end

    private def graph_alias_target(path : String, aliases : Hash(String, Models::Page)) : Models::Page?
      return if aliases.empty?
      return unless key = Utils::PathUtils.output_file_key(path)
      if !path.ends_with?('/') && (page = aliases[key]?)
        return page
      end
      aliases[Path.posix(key, "index.html").to_s]?
    end

    # The build prefixes root-relative links. Absolute links must already
    # belong to the configured deployment, including its path and port.
    private def graph_path(link : String, source : URI, base : URI, base_path : String, needs_prefix : Proc(String, Bool)?) : String?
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
      Utils::PathUtils.strip_url_base_path(path, base_path)
    rescue URI::Error | OverflowError
      nil
    end

    private def graph_origin(uri : URI)
      scheme = uri.scheme.try(&.downcase)
      {scheme, uri.host.try(&.downcase), uri.port || (scheme == "https" ? 443 : 80)}
    end
  end
end
