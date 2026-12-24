module Hwaro
  module CLI
    module Commands
      module Tool
        class DeadlinkCommand
          # The tree itself is authoritative. Only open regular files discovered
          # by the walk, never a path supplied by an href or inferred from sources.
          private def check_html(directory : String?, skip_anchors, ignore_patterns, previous_output, fail_on_removed, json_output)
            config = load_config
            output = Utils::BuildOutput.oracle(directory || config.try(&.build.output_dir) || "public", tool: "check-links")
            Logger.heading("check-links", output.dir) unless json_output
            files = Set(String).new
            pages = html_paths(output, files)
            site = URI.parse(config.try(&.base_url) || "").normalize!
            site.host = site.host.try { |host| ascii_host(host) }
            prefix = site.path.rstrip('/')
            dead_internal = [] of Result
            dead_anchors = [] of Result
            ids = {} of String => Set(String)
            anchors = [] of Tuple(Link, String, String)
            checked = ignored = 0

            pages.to_a.sort!.each do |file|
              output.exists?(file, file_only: true) # Include the page in the staleness hint.
              path = File.join(output.base, file)
              next if File.empty?(path)
              document = File.open(path) { |io| XML.parse_html(io, HEADING_PARSE_OPTIONS) }
              ids[file] = document_ids(document, headings_only: false) unless skip_anchors
              base = site.resolve("#{prefix}/#{URI.encode_path(file)}")
              if base_tag = document.xpath_node("//base[@href]#{ACTIVE_MARKUP}")
                candidate = resolve_html_url(base, base_tag["href"]?.to_s.strip)
                base = candidate unless candidate.scheme.in?("data", "javascript")
              end
              document.xpath_nodes("//a[@href]#{ACTIVE_MARKUP}").each do |node|
                href = node["href"]?.to_s.strip
                next unless target = local_html_target(site, base, href)
                url = target.path.presence || "/"
                next unless relative = html_relative_path(url, prefix)
                if ignore_patterns.any?(&.matches?(href))
                  ignored += 1
                  next
                end
                checked += 1
                unless destination = html_destination(relative, files)
                  dead_internal << Result.new(Link.new(file, url, :internal), -1, "Internal link target not found")
                  next
                end
                next if skip_anchors || !pages.includes?(destination)
                next unless fragment = target.fragment.presence
                anchors << {Link.new(file, "#{url}##{fragment}", :anchor), destination, fragment}
              end
            rescue ex : XML::Error | URI::Error | OverflowError
              raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
                message: "Could not check links in '#{file}': #{ex.message}")
            end

            # A link may precede its target in the walk. Resolve fragments
            # after indexing IDs so even a shared menu needs one parse per page.
            empty = Set(String).new
            anchors.each do |link, destination, fragment|
              # A browser tries the serialized fragment (including percent
              # escapes) first, then its decoded spelling. libxml has already
              # decoded entities, so escape once for the shared resolver.
              serialized = String.build do |io|
                URI.encode(fragment, io) do |byte|
                  byte > 32 && byte < 127 && !byte.unsafe_chr.in?('"', '<', '>', '`')
                end
              end
              next if Content::Processors::InternalLinkResolver.anchor_exists?(HTML.escape(serialized), ids.fetch(destination, empty))
              dead_anchors << Result.new(link, -1, "Anchor not found: ##{fragment}")
            end
            comparison = previous_output.try { |dir| compare_headings(dir, output) }
            counts = {external: 0, internal: checked, anchors: anchors.size, ignored: ignored}
            report_links(counts, dead_internal, dead_anchors, comparison, fail_on_removed, output.hint, json_output, group_destinations: true)
          end

          # Browser parsing differs from RFC 3986 for HTTP(S) URLs. Normalize
          # only the relevant components before letting URI resolve the path.
          private def resolve_html_url(base : URI, href : String) : URI
            if href.includes?('\t') || href.includes?('\r') || href.includes?('\n')
              href = href.delete("\t\r\n")
            end
            href = href.sub(/\A[^?#]+/, &.tr("\\", "/")) if href.includes?('\\')
            ref = URI.parse(href)
            # An explicit matching scheme without an authority is relative.
            ref.scheme = nil if ref.scheme == base.scheme && !ref.host && base.scheme.in?("http", "https")
            if ref.path.includes?("%2")
              ref.path = ref.path.gsub(%r{(?:\A|/)(?:\.|%2[eE]){1,2}(?=/|\z)}) { |dots| URI.decode(dots) }
            end
            base.resolve(ref).normalize!
          end

          private def local_html_target(site : URI, base : URI, href : String) : URI?
            target = resolve_html_url(base, href)
            return unless target.scheme == site.scheme && target.port == site.port
            return unless target.host.try { |host| ascii_host(host) } == site.host
            target
          rescue URI::Error | OverflowError
            nil
          end

          # Compare deployment segments independently so an encoded slash
          # cannot create a boundary. Leave the rest encoded for output_file_key.
          private def html_relative_path(path : String, prefix : String) : String?
            relative = Utils::PathUtils.strip_url_base_path(path, prefix)
            return relative if prefix.empty? || relative != path
            return unless path.includes?('%') || prefix.includes?('%')

            segments = prefix.split('/')
            parts = path.split('/', limit: segments.size + 1)
            return if parts.size < segments.size
            segments.each_with_index do |segment, index|
              return unless URI.decode(parts[index]) == URI.decode(segment)
            end
            parts.size == segments.size ? "" : "/#{parts.last}"
          end

          private def html_destination(path : String, files : Set(String)) : String?
            return if path.includes?("%00")
            return unless key = Utils::PathUtils.output_file_key(path)
            return key if !path.ends_with?('/') && files.includes?(key)
            index = key.empty? ? "index.html" : "#{key}/index.html"
            index if files.includes?(index)
          end

          private def report_html_destinations(results : Array(Result))
            results.group_by(&.link.url).each do |url, group|
              files = group.map(&.link.file).uniq!
              message = "#{sanitize_for_terminal(url)} — #{sanitize_for_terminal(group.first.error.to_s)} " \
                        "(#{files.size} #{files.size == 1 ? "file" : "files"}, e.g. #{sanitize_for_terminal(files.first)})"
              Logger.quiet? ? Logger.error(message) : Logger.item(message, glyph: :err)
            end
          end
        end
      end
    end
  end
end
