require "xml"
require "./doctor"
require "../utils/build_output"

module Hwaro
  module Services
    class HtmlValidator
      private PARSER_OPTIONS = XML::HTMLParserOptions.default |
                               XML::HTMLParserOptions::NOERROR |
                               XML::HTMLParserOptions::NONET
      private HIDDEN_ELEMENTS = %w[script style template noscript]
      private HEADINGS        = %w[h1 h2 h3 h4 h5 h6]
      # Non-abstract WAI-ARIA 1.2 roles. The first token in this set is the
      # role browsers use; a later token is only a fallback for an unknown one.
      private ARIA_ROLES = Set{
        "alert", "alertdialog", "application", "article", "banner", "blockquote",
        "button", "caption", "cell", "checkbox", "code", "columnheader", "combobox",
        "complementary", "contentinfo", "definition", "deletion", "dialog",
        "directory", "document", "emphasis", "feed", "figure", "form", "generic",
        "grid", "gridcell", "group", "heading", "img", "insertion", "link", "list",
        "listbox", "listitem", "log", "main", "marquee", "math", "menu", "menubar",
        "menuitem", "menuitemcheckbox", "menuitemradio", "meter", "navigation",
        "none", "note", "option", "paragraph", "presentation", "progressbar",
        "radio", "radiogroup", "region", "row", "rowgroup", "rowheader",
        "scrollbar", "search", "searchbox", "separator", "slider", "spinbutton",
        "status", "strong", "subscript", "superscript", "switch", "tab", "table",
        "tablist", "tabpanel", "term", "textbox", "time", "timer", "toolbar",
        "tooltip", "tree", "treegrid", "treeitem",
      }

      def initialize(@output_dir : String)
      end

      def run : Array(Issue)
        output = Utils::BuildOutput.oracle(@output_dir, tool: "validate --html")
        unless output.usable?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
            message: output.hint || "No build output to validate.")
        end

        files = html_files.sort!
        if files.empty?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_CONTENT,
            message: "No HTML files found in '#{@output_dir}'.", hint: "Run `hwaro build` or pass --output DIR.")
        end

        issues = [] of Issue
        files.each { |file| validate_file(file, issues) }
        issues
      end

      private def html_files : Array(String)
        files = [] of String
        Utils::BuildOutput.each_regular_file(@output_dir) do |path, _|
          files << path if File.extname(path).downcase.in?(".html", ".htm")
        end
        files
      end

      private def validate_file(file : String, issues : Array(Issue)) : Nil
        document = File.open(file) { |io| XML.parse_html(io, PARSER_OPTIONS) }
        html = document.root
        return if instant_redirect?(document)

        unless html.try { |node| nonblank_attribute?(node, "lang") }
          issues << finding(file, "html-lang-missing", "Add a language to the <html> element.", html)
        end

        ids = {} of String => XML::Node
        document.xpath_nodes("//*[@id]").each { |node| ids.put_if_absent(node["id"], node) }
        labels = document.xpath_nodes("//label[@for]").group_by { |node| node["for"] }
        mains = [] of XML::Node
        previous_heading = nil
        document.xpath_nodes("//body//*").each do |node|
          next if hidden?(node)

          if html_image?(node) && node["alt"]?.nil?
            issues << finding(file, "html-img-alt-missing", "The <img> element needs an alt attribute.", node)
          end

          if (control = link_or_button(node)) && !named?(node, ids, labels)
            issues << finding(file, "html-#{control}-name-missing", "Provide an accessible name for this #{control}.", node)
          end

          if index = HEADINGS.index(node.name)
            level = index + 1
            if (previous = previous_heading) && level > previous + 1
              issues << finding(file, "html-heading-level-skipped", "Heading level jumps from h#{previous} to h#{level}.", node)
            end
            previous_heading = level
          end

          mains << node if node.name == "main" || effective_role(node) == "main"
        end

        if mains.empty?
          issues << finding(file, "html-main-missing", "Add a main landmark with <main> or role=\"main\".")
        else
          mains.each_with_index do |node, index|
            next if index.zero?

            issues << finding(file, "html-main-duplicate", "The page has more than one main landmark.", node)
          end
        end
      rescue ex : File::Error | XML::Error
        issues << Issue.new(id: "html-read-error", level: :error, category: "html", file: file,
          message: "Could not read HTML: #{ex.message}")
      end

      # Hwaro's aliases and redirect_to pages send the reader straight to
      # another page and do not render the site's layout.
      private def instant_redirect?(document : XML::Node) : Bool
        document.xpath_nodes("//head/meta[@http-equiv]").any? do |node|
          node["http-equiv"].strip.downcase == "refresh" &&
            !!node["content"]?.try(&.matches?(/\A\s*0\s*;\s*url\s*=\s*\S/i))
        end
      end

      private def hidden?(node : XML::Node) : Bool
        current = node.as(XML::Node?)
        while element = current
          return true if element_hidden?(element)
          current = element.parent
        end
        false
      end

      private def element_hidden?(node : XML::Node) : Bool
        HIDDEN_ELEMENTS.includes?(node.name) || !node["hidden"]?.nil? || !node["inert"]?.nil? ||
          node["aria-hidden"]?.try(&.strip.downcase) == "true"
      end

      # Browsers parse a start tag named `image` as `img`, except inside SVG,
      # where `<image>` is the SVG image element.
      private def html_image?(node : XML::Node) : Bool
        case node.name
        when "img"   then true
        when "image" then !inside?(node, "svg")
        else              false
        end
      end

      private def inside?(node : XML::Node, name : String) : Bool
        current = node.parent
        while element = current
          return true if element.name == name
          current = element.parent
        end
        false
      end

      # The first supported role token. `role="main button"` is main;
      # `role="navigation main"` is navigation, not a second main.
      private def effective_role(node : XML::Node) : String?
        raw = node["role"]?
        return unless raw
        raw.split.each { |token| return token if ARIA_ROLES.includes?(token) }
        nil
      end

      private def link_or_button(node : XML::Node) : String?
        role = effective_role(node)
        return role if role.in?("link", "button")
        return "link" if node.name == "a" && node["href"]?
        return "button" if node.name == "button" || button_input_type(node)
        nil
      end

      private def button_input_type(node : XML::Node) : String?
        return unless node.name == "input"
        type = node["type"]?.try(&.downcase)
        type if type.in?("button", "submit", "reset", "image")
      end

      private def named?(node : XML::Node, ids : Hash(String, XML::Node), labels : Hash(String, Array(XML::Node))) : Bool
        if refs = node["aria-labelledby"]?
          references = refs.split.compact_map { |id| ids[id]? }
          # A resolved IDREF takes precedence, even if the label is empty.
          unless references.empty?
            return references.any? { |label| name_content?(label, include_hidden: hidden?(label)) }
          end
        end

        return true if nonblank_attribute?(node, "aria-label")
        type = button_input_type(node)
        return true if (type || node.name == "button") && named_by_label?(node, ids, labels)
        return true if nonblank_attribute?(node, "title")

        case type
        when "image"           then nonblank_attribute?(node, "alt")
        when "submit", "reset" then node["value"]?.nil? || nonblank_attribute?(node, "value")
        when "button"          then nonblank_attribute?(node, "value")
        else                        name_content?(node)
        end
      end

      private def named_by_label?(node : XML::Node, ids : Hash(String, XML::Node), labels : Hash(String, Array(XML::Node))) : Bool
        if (id = node["id"]?) && ids[id]? == node && (labels[id]?.try &.any? { |label| !hidden?(label) && name_content?(label) })
          return true
        end

        parent = node.parent
        while ancestor = parent
          if ancestor.name == "label"
            return ancestor["for"]?.nil? && name_content?(ancestor)
          end
          parent = ancestor.parent
        end
        false
      end

      private def name_content?(node : XML::Node, *, include_hidden : Bool = false) : Bool
        return false if HIDDEN_ELEMENTS.includes?(node.name) || (!include_hidden && element_hidden?(node))
        return !node.content.blank? if node.text?
        return false unless node.element?
        return true if nonblank_attribute?(node, "aria-label")
        return nonblank_attribute?(node, "alt") if node.name == "img"

        node.children.any? { |child| name_content?(child, include_hidden: include_hidden) }
      end

      private def nonblank_attribute?(node : XML::Node, name : String) : Bool
        value = node[name]?
        !!value && !value.blank?
      end

      private def finding(file : String, id : String, message : String, node : XML::Node? = nil) : Issue
        line : Int32? = nil
        {% if XML::Node.has_method?(:line_number) %}
          line = node.try(&.line_number).try { |number| number.to_i if number.in?(1..Int32::MAX) }
        {% end %}
        Issue.new(id: id, level: :warning, category: "html", file: file, message: message, line: line)
      end
    end
  end
end
