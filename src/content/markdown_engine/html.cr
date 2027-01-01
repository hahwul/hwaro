require "./visitor"

module Hwaro::Content::MarkdownEngine
  # Keep Unicode spaces in the language. Decoded entities can introduce
  # leading ASCII whitespace even after the parser removed fence padding.
  def self.fence_language(info : String) : String?
    name = info.lstrip(" \t\r\n\f\v")
    return if name.empty?
    limit = name.to_slice.index(&.unsafe_chr.ascii_whitespace?)
    limit ? name.byte_slice(0, limit) : name
  end

  record Options, safe : Bool = false, smart : Bool = false do
    def safe?
      safe
    end
  end

  # Transient payload for the callbacks shared with page rendering.
  record Element, text : String = "", fence_language : String = "",
    level : Int32 = 0, destination : String = "", title : String = ""

  class Html
    @disable_tag = 0
    @last_output = "\n"
    private ESCAPES  = {'&' => "&amp;", '"' => "&quot;", '<' => "&lt;", '>' => "&gt;"}
    private HEADINGS = %w[h1 h2 h3 h4 h5 h6]

    def initialize(@options : Options, capacity : Int32 = 64)
      @output_io = String::Builder.new(capacity)
    end

    def render(source : String) : String
      MarkdownEngine.render(source, self, @options.smart)
      @output_io.to_s
    end

    def escape(value : String) : String
      value.gsub(ESCAPES)
    end

    def literal(value : String)
      @output_io << value
      @last_output = value
    end

    def output(value : String)
      text(value.to_slice)
    end

    # Escape Markdown text directly from byte spans. Apostrophes in text
    # remain literal, matching the stock renderer's four-character policy.
    def text(bytes : Bytes)
      start = 0
      bytes.each_with_index do |b, i|
        escaped = case b
                  when '&'.ord then "&amp;"
                  when '<'.ord then "&lt;"
                  when '>'.ord then "&gt;"
                  when '"'.ord then "&quot;"
                  else              next
                  end
        @output_io.write(bytes[start...i])
        @output_io << escaped
        start = i + 1
      end
      @output_io.write(bytes[start..])
      @last_output = bytes.size == 1 && bytes[0] == '\n'.ord ? "\n" : ""
    end

    def newline
      literal("\n") unless @last_output == "\n"
    end

    def start_text(node, tight)
      if node.kind.heading?
        heading(Element.new(level: node.number), true)
      elsif !tight
        newline
        literal("<p>")
      end
    end

    def end_text(node, tight)
      if node.kind.heading?
        heading(Element.new(level: node.number), false)
      elsif !tight
        literal("</p>")
        newline
      end
    end

    def heading(node : Element, entering : Bool)
      newline if entering
      tag(HEADINGS[node.level - 1], end_tag: !entering)
      newline unless entering
    end

    def container(node, entering)
      case node.kind
      when .quote?
        block_quote(Element.new, entering)
      when .item?
        tag("li", end_tag: !entering)
        newline unless entering
      when .list?
        newline
        ordered = node.marker.in?('.'.ord, ')'.ord)
        if entering && ordered && node.number != 1
          literal(%(<ol start="#{node.number}">))
        else
          tag(ordered ? "ol" : "ul", end_tag: !entering)
        end
        newline
      end
    end

    def block_quote(node : Element, entering : Bool)
      newline
      tag("blockquote", end_tag: !entering)
      newline
    end

    def rule
      newline
      literal("<hr />")
      newline
    end

    def fence(node, source)
      # A contiguous fenced body normally already has its final LF.
      if node.marker != 0 && !node.value && node.first >= 0 && source.byte_at?(node.limit) == '\n'.ord
        value = source.byte_slice(node.first, node.limit - node.first + 1)
      else
        value = node.marker == 0 ? node.trimmed_text(source) : node.text(source)
        value += "\n" if node.first >= 0 || node.value
      end
      code_block(Element.new(value, node.info), true)
    end

    def code_block(node : Element, entering : Bool)
      lang = MarkdownEngine.fence_language(node.fence_language)
      newline
      literal("<pre>")
      code_tag(lang.try { |name| escape(name) }) do
        code_block_body(node, lang)
      end
      literal("</pre>")
      newline
    end

    def code_block_body(node : Element, lang : String?)
      output(node.text)
    end

    # A code tag has at most one attribute. Its language has already
    # been escaped according to the renderer's HTML policy.
    private def code_tag(language : String?, highlight = false, &)
      if language
        @output_io << %(<code class="language-) << language
        @output_io << " hljs" if highlight
        literal(%(">))
      else
        literal("<code>")
      end
      yield
      literal("</code>")
    end

    def inline_code(value : Bytes)
      tag("code") { text(value) }
    end

    def break_line(hard)
      if hard
        literal("<br />") if @disable_tag == 0
        newline
      else
        literal("\n")
      end
    end

    def emphasis(strong, entering)
      tag(strong ? "strong" : "em", end_tag: !entering)
    end

    def raw_block(value)
      html_block(Element.new(value), true)
    end

    def raw_inline(value : Bytes)
      if @options.safe?
        # Trusted extension markup and shortcode placeholders need the
        # page renderer's policy even when ordinary HTML is omitted.
        html_inline(Element.new(String.new(value)), true)
      elsif @disable_tag > 0
        text(value)
      else
        @output_io.write(value)
        @last_output = "" # A tag cannot be a lone newline.
      end
    end

    def html_block(node : Element, entering : Bool)
      newline
      literal(@options.safe? ? "<!-- raw HTML omitted -->" : node.text)
      newline
    end

    def html_inline(node : Element, entering : Bool)
      inline_html(@options.safe? ? "<!-- raw HTML omitted -->" : node.text)
    end

    private def inline_html(value)
      @disable_tag > 0 ? output(value) : literal(value)
    end

    def inline_link(target, entering)
      link(Element.new(destination: target.destination, title: target.title), entering)
    end

    def inline_image(target, entering)
      image(Element.new(destination: target.destination, title: target.title), entering)
    end

    private def potentially_unsafe(value)
      Grammar::UNSAFE_PROTOCOL.matches?(value) && !Grammar::UNSAFE_DATA_PROTOCOL.matches?(value)
    end

    def link(node : Element, entering : Bool)
      return if @disable_tag > 0
      return literal("</a>") unless entering
      literal("<a")
      unless @options.safe? && potentially_unsafe(node.destination)
        @output_io << %( href=")
        output(node.destination)
        @output_io << '"'
      end
      unless node.title.empty?
        @output_io << %( title=")
        output(node.title)
        @output_io << '"'
      end
      literal(">")
    end

    def image(node : Element, entering : Bool)
      if entering
        if @disable_tag == 0
          @output_io << %(<img src=")
          output(node.destination) unless @options.safe? && potentially_unsafe(node.destination)
          literal(%(" alt="))
        end
        @disable_tag += 1
      else
        @disable_tag -= 1
        if @disable_tag == 0
          unless node.title.empty?
            @output_io << %(" title=")
            output(node.title)
          end
          literal(%(" />))
        end
      end
    end

    private def tag(name : String, attrs = nil, *, end_tag = false)
      return if @disable_tag > 0
      @output_io << (end_tag ? "</" : "<") << name
      attrs.try &.each { |k, v| @output_io << ' ' << k << '=' << '"' << v << '"' }
      literal(">")
    end

    private def tag(name : String, attrs = nil, &)
      tag(name, attrs)
      yield
      tag(name, end_tag: true)
    end
  end
end
