module Hwaro
  module CLI
    module Commands
      module Tool
        class DeadlinkCommand
          private HEADING_PARSE_OPTIONS = XML::HTMLParserOptions.default | XML::HTMLParserOptions::NOERROR | XML::HTMLParserOptions::NONET

          # Walk both trees independently so a symlink in either tree cannot
          # turn a relative path from the other into a read outside the build.
          private def html_paths(output : Utils::BuildOutput::Oracle) : Set(String)
            paths = Set(String).new
            if output.usable?
              Utils::BuildOutput.each_regular_file(output.base) do |path, _|
                next unless File.extname(path).downcase.in?(".html", ".htm")
                paths << Path[path].relative_to(output.base).to_posix.to_s
              end
            end
            if paths.empty?
              raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
                message: output.hint || "No HTML files found in '#{output.dir}'.")
            end
            paths
          end

          private def compare_headings(previous : String, current : Utils::BuildOutput::Oracle)
            old = Utils::BuildOutput.oracle(previous, tool: "check-links")
            common = html_paths(old) & html_paths(current)
            removed = [] of NamedTuple(file: String, id: String)
            common.to_a.sort!.each do |file|
              current.exists?(file, file_only: true) # Include this file in the staleness hint.
              before = File.join(old.base, file)
              after = File.join(current.base, file)
              # Same-size edits and preserved mtimes are common in deployments.
              # Equal bytes cannot lose an anchor. Still count the shared file.
              next if File.same_content?(before, after)
              ids = fragment_targets(before, headings_only: true)
              next if ids.empty?
              targets = fragment_targets(after, headings_only: false)
              ids.each do |id|
                next if targets.includes?(id) || targets.includes?(URI.decode(id))
                removed << {file: file, id: id}
              end
            end
            {compared_files: common.size, removed_headings: removed}
          end

          private def fragment_targets(path : String, *, headings_only : Bool) : Set(String)
            ids = Set(String).new
            return ids if File.empty?(path)
            document = File.open(path) { |io| XML.parse_html(io, HEADING_PARSE_OPTIONS) }
            # HTML parsing decodes entities and ignores markup in comments
            # and scripts. libxml can expose raw text as markup. Keep the
            # host element's own ID but skip inert and text-only descendants.
            document.xpath_nodes("//*[@id or (self::a and @name)][not(ancestor::template or ancestor::textarea or ancestor::title or ancestor::iframe or ancestor::xmp or ancestor::noembed or ancestor::noframes)]").each do |node|
              next if headings_only && !node.name.in?("h1", "h2", "h3", "h4", "h5", "h6")
              if id = node["id"]?
                ids << id unless id.empty?
              end
              if !headings_only && node.name == "a" && (name = node["name"]?)
                ids << name
              end
            end
            ids
          rescue ex : XML::Error
            raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
              message: "Could not compare headings in '#{path}': #{ex.message}")
          end
        end
      end
    end
  end
end
