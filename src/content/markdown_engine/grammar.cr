# The markup expressions follow Markd 0.5.0 (MIT, see LICENSE.markd).
module Hwaro::Content::MarkdownEngine
  module Grammar
    ESCAPABLE_STRING    = %Q([!"#$%&'()*+,./:;<=>?@[\\\\\\]^_`{|}~-])
    ESCAPED_CHAR_STRING = %Q(\\\\) + ESCAPABLE_STRING

    TAG_NAME_STRING             = %Q([A-Za-z][A-Za-z0-9-]*)
    ATTRIBUTE_NAME_STRING       = %Q([a-zA-Z_:][a-zA-Z0-9:._-]*)
    UNQUOTED_VALUE_STRING       = %Q([^"'=<>`\\x00-\\x20]+)
    SINGLE_QUOTED_VALUE_STRING  = %Q('[^']*')
    DOUBLE_QUOTED_VALUE_STRING  = %Q("[^"]*")
    ATTRIBUTE_VALUE_STRING      = "(?:" + UNQUOTED_VALUE_STRING + "|" + SINGLE_QUOTED_VALUE_STRING + "|" + DOUBLE_QUOTED_VALUE_STRING + ")"
    ATTRIBUTE_VALUE_SPEC_STRING = "(?:" + "\\s*=" + "\\s*" + ATTRIBUTE_VALUE_STRING + ")"
    ATTRIBUTE                   = "(?:" + "\\s+" + ATTRIBUTE_NAME_STRING + ATTRIBUTE_VALUE_SPEC_STRING + "?)"
    OPEN_TAG                    = "<" + TAG_NAME_STRING + ATTRIBUTE + "*" + "\\s*/?>"
    CLOSE_TAG                   = "</" + TAG_NAME_STRING + "\\s*[>]"

    # A comment ends at the first -->. CommonMark also recognizes the
    # empty <!--> and <!---> forms. Runs of hyphens in the body are legal.
    COMMENT_STRING                = "<!--(?:>|->|(?:[^-]++|-(?!->))*+-->)"
    PROCESSING_INSTRUCTION_STRING = "<\\?[\\s\\S]*?\\?>"
    DECLARATION_STRING            = "<![A-Za-z][^>]*>"
    CDATA_STRING                  = "<!\\[CDATA\\[[\\s\\S]*?\\]\\]>"
    HTML_TAG_STRING               = "(?:#{OPEN_TAG}|#{CLOSE_TAG}|#{COMMENT_STRING}|#{PROCESSING_INSTRUCTION_STRING}|#{DECLARATION_STRING}|#{CDATA_STRING})"
    HTML_TAG                      = /^#{HTML_TAG_STRING}/

    # CommonMark type 6. Only these tag names can interrupt a paragraph
    # and start a block that runs to the next blank line.
    HTML_BLOCK_TAG = /^<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:[ \t]|\/?>|\r?$)/i

    HTML_BLOCK_OPEN = [
      /^<(?:script|pre|style|textarea)(?:\s|>|$)/i,
      /^<!--/,
      /^<[?]/,
      /^<![A-Za-z]/,
      /^<!\[CDATA\[/,
      HTML_BLOCK_TAG,
      Regex.new("^(?:" + OPEN_TAG + "|" + CLOSE_TAG + ")\\s*$"),
    ]

    HTML_BLOCK_CLOSE = [
      /<\/(?:script|pre|style|textarea)>/i,
      /-->/,
      /\?>/,
      />/,
      /\]\]>/,
    ]
    AUTO_LINK            = /^<[A-Za-z][A-Za-z0-9.+-]{1,31}:[^<>\x00-\x20]*>/i
    UNSAFE_PROTOCOL      = /^javascript:|vbscript:|file:|data:/i
    UNSAFE_DATA_PROTOCOL = /^data:image\/(?:png|gif|jpeg|webp)/i
  end
end
