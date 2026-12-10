require "uri"
require "html"
require "./processors/internal_link_resolver"
require "../utils/sort_utils"

module Hwaro
  module Content
    module ReadingView
      extend self

      FILENAME         = "print.html"
      TEMPLATE         = "section.print"
      DEFAULT_TEMPLATE = <<-HTML
        <!DOCTYPE html>
        <html lang="{{ page_language | e }}">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="robots" content="noindex">
          <title>{{ page.title | e }}</title>
          <style>
            body { font: 1.05rem/1.6 system-ui, sans-serif; margin: 2rem auto; max-width: 48rem; padding: 0 1rem; }
            img { max-width: 100%; height: auto; }
            pre { overflow-x: auto; }
            @media print { body { margin: 0; padding: 0; max-width: none; } pre { white-space: pre-wrap; } }
          </style>
        </head>
        <body><main><h1>{{ page.title | e }}</h1>{{ content }}</main></body>
        </html>
        HTML

      private ID_REFERENCES      = %w[for form list headers popovertarget aria-labelledby aria-describedby aria-controls aria-owns aria-details aria-errormessage aria-activedescendant aria-flowto]
      private SVG_URL_ATTRIBUTES = %w[style fill stroke clip-path filter mask marker-start marker-mid marker-end]
      private SVG_ID_URL         = /url\(\s*(["']?)#([^"'\s)]+)\1\s*\)/i
      private MARKUP             = /<!--.*?(?:-->|\z)|#{Processors::InternalLinkResolver::TAG_REGEX.source}/m
      private record Chapter, page_url : String, anchor : String, ids : Set(String)

      def sections(site : Models::Site) : Array(Models::Section)
        paths = site.config.outputs.print_sections
        return [] of Models::Section if paths.empty?
        site.sections.select { |section| paths.includes?(section.section) && section.published_content? }.sort_by!(&.url)
      end

      def url(section : Models::Section) : String
        path = section.url.strip('/')
        path.empty? ? "/#{FILENAME}" : "/#{path}/#{FILENAME}"
      end

      def body(section : Models::Section, site : Models::Site) : String
        pages = [section.as(Models::Page)]
        append_chapters(section, site, pages, Set{section.path})
        chapters = pages.map_with_index do |page, index|
          path = site.config.with_base_path("/#{page.url.lchop('/')}")
          Chapter.new(path, "chapter-#{index + 1}", anchor_ids(page.content))
        end
        by_route = chapters.index_by { |chapter| Processors::InternalLinkResolver.route_key(chapter.page_url) }

        base = URI.parse(site.config.base_url)
        String.build do |io|
          pages.each_with_index do |page, index|
            chapter = chapters[index]
            io << %(<section id="#{chapter.anchor}">)
            io << "<h2>" << HTML.escape(page.title) << "</h2>" unless index.zero?
            io << rewrite(page.content, chapter, by_route, base)
            io << "</section>\n"
          end
        end
      end

      private def append_chapters(section : Models::Section, site : Models::Site, pages : Array(Models::Page), seen : Set(String)) : Nil
        children = site.pages_for_section(section.section, section.language)
        ordered = Utils::SortUtils.sort_pages(children, section.sort_by || "date", section.reverse || false)
        ordered.each do |child|
          next unless child.version.same?(section.version) && seen.add?(child.path)
          pages << child if child.published_content?
          if child.is_a?(Models::Section) && child.render && !child.draft && !child.unpublished
            append_chapters(child, site, pages, seen)
          end
        end
      end

      private def anchor_ids(html : String) : Set(String)
        ids = Set(String).new
        Processors::MarkdownExtensions.outside_raw_text(html) do |chunk|
          chunk.scan(MARKUP) do |tag|
            next unless name = tag[1]?
            anchor = name.compare("a", case_insensitive: true) == 0
            tag[2].scan(Utils::TextUtils::HTML_ATTRIBUTE_RE) do |attribute|
              key = attribute[1].downcase
              next unless key == "id" || (anchor && key == "name")
              value = attribute[2]? || attribute[3]? || attribute[4]?
              ids << HTML.unescape(value) if value
            end
          end
          chunk
        end
        ids
      end

      private def rewrite(html : String, chapter : Chapter, by_route : Hash(String, Chapter), base : URI) : String
        links = Processors::InternalLinkResolver
        html = links.absolutize_links(html, chapter.page_url, document_relative_only: true)
        Processors::MarkdownExtensions.outside_raw_text(html) do |chunk|
          chunk.gsub(MARKUP) do |tag, match|
            next tag unless name = match[1]?
            tag_name = name.downcase
            # Quoted attribute values can themselves contain tag names or
            # attribute-like text. Scan the attributes as complete tokens.
            rewritten = match[2].gsub(Utils::TextUtils::HTML_ATTRIBUTE_RE) do |attribute, attr|
              key = attr[1]
              value = attr[2]? || attr[3]? || attr[4]?
              next attribute unless value
              decoded = HTML.unescape(value)
              replacement = rewrite_attribute(key.downcase, decoded, chapter, by_route, base, tag_name)
              replacement && replacement != decoded ? %( #{key}="#{HTML.escape(replacement)}") : attribute
            end
            "<#{name}#{rewritten}>"
          end
        end
      end

      private def rewrite_attribute(key : String, value : String, chapter : Chapter, by_route : Hash(String, Chapter), base : URI, tag_name : String) : String?
        if key == "id" || (key == "name" && tag_name == "a")
          namespaced(chapter, value) unless value.empty?
        elsif ID_REFERENCES.includes?(key)
          value.split.map { |id| chapter.ids.includes?(id) ? namespaced(chapter, id) : id }.join(" ")
        elsif key == "href" && tag_name.in?("a", "area")
          rewrite_link(value, chapter, by_route, base)
        elsif key.in?("href", "xlink:href") && value.starts_with?('#') && chapter.ids.includes?(value[1..])
          "##{namespaced(chapter, value[1..])}"
        elsif SVG_URL_ATTRIBUTES.includes?(key)
          value.gsub(SVG_ID_URL) do |reference, match|
            id = match[2]
            chapter.ids.includes?(id) ? "url(#{match[1]}##{namespaced(chapter, id)}#{match[1]})" : reference
          end
        end
      end

      private def rewrite_link(value : String, chapter : Chapter, by_route : Hash(String, Chapter), base : URI) : String?
        return if value.empty?
        path, marker, fragment = value.partition('#')
        if Processors::InternalLinkResolver.has_own_origin?(path)
          return unless base.host
          uri = base.resolve(path)
          return if uri.query || origin(uri) != origin(base)
          path = uri.path
        end
        return if path.includes?('?')
        target = path.empty? ? chapter : by_route[Processors::InternalLinkResolver.route_key(path)]?
        return unless target
        return "##{target.anchor}" if marker.empty? || fragment.empty?

        id = target.ids.includes?(fragment) ? fragment : URI.decode(fragment)
        return "##{URI.encode_path(namespaced(target, id))}" if target.ids.includes?(id)
        return "##{target.anchor}" if fragment.compare("top", case_insensitive: true) == 0

        # A fragment can name an ID supplied by the original layout rather
        # than the chapter body. Keep the reader on that original page.
        "#{target.page_url}##{fragment}" if path.empty?
      rescue URI::Error | OverflowError
        nil
      end

      private def origin(uri : URI)
        scheme = uri.scheme.try(&.downcase)
        {scheme, uri.host.try(&.downcase), uri.port || (scheme == "https" ? 443 : 80)}
      end

      private def namespaced(chapter : Chapter, id : String) : String
        "#{chapter.anchor}-#{id}"
      end
    end
  end
end
