# The markup expressions follow Markd 0.5.0 (MIT, see LICENSE.markd).
module Hwaro::Content::MarkdownEngine
  module Grammar
    ESCAPABLE_STRING    = %Q([!"#$%&'()*+,./:;<=>?@[\\\\\\]^_`{|}~-])
    ESCAPED_CHAR_STRING = %Q(\\\\) + ESCAPABLE_STRING

    # Tag separators allow spaces, tabs and at most one line ending.
    # A Unicode space can be part of an unquoted value.
    TAG_SPACE                  = %q([ \t]*+(?:(?:\r\n?+|\n)[ \t]*+)?+)
    TAG_NAME_STRING            = %Q([A-Za-z][A-Za-z0-9-]*)
    ATTRIBUTE_NAME_STRING      = %Q([a-zA-Z_:][a-zA-Z0-9:._-]*)
    UNQUOTED_VALUE_STRING      = %Q([^"'=<>`\\x00 \\t\\r\\n]+)
    SINGLE_QUOTED_VALUE_STRING = %Q('[^']*')
    DOUBLE_QUOTED_VALUE_STRING = %Q("[^"]*")
    ATTRIBUTE_VALUE_STRING     = "(?:" + UNQUOTED_VALUE_STRING + "|" + SINGLE_QUOTED_VALUE_STRING + "|" + DOUBLE_QUOTED_VALUE_STRING + ")"
    ATTRIBUTE_START            = "(?=[ \\t\\r\\n])#{TAG_SPACE}#{ATTRIBUTE_NAME_STRING}"
    ATTRIBUTE_EQUALS           = "#{TAG_SPACE}=#{TAG_SPACE}"
    ATTRIBUTE                  = "(?:#{ATTRIBUTE_START}(?:#{ATTRIBUTE_EQUALS}#{ATTRIBUTE_VALUE_STRING})?)"
    OPEN_TAG                   = "<#{TAG_NAME_STRING}#{ATTRIBUTE}*#{TAG_SPACE}/?>"
    CLOSE_TAG                  = "</#{TAG_NAME_STRING}#{TAG_SPACE}>"

    # A comment ends at the first -->. CommonMark also recognizes the
    # empty <!--> and <!---> forms. Runs of hyphens in the body are legal.
    COMMENT_STRING                = "<!--(?:>|->|(?:[^-]++|-(?!->))*+-->)"
    PROCESSING_INSTRUCTION_STRING = "<\\?[\\s\\S]*?\\?>"
    DECLARATION_STRING            = "<![A-Za-z][^>]*>"
    CDATA_STRING                  = "<!\\[CDATA\\[[\\s\\S]*?\\]\\]>"
    HTML_TAG_STRING               = "(?:#{OPEN_TAG}|#{CLOSE_TAG}|#{COMMENT_STRING}|#{PROCESSING_INSTRUCTION_STRING}|#{DECLARATION_STRING}|#{CDATA_STRING})"
    HTML_TAG                      = /^#{HTML_TAG_STRING}/

    # Only ASCII names can open or close an HTML block. PCRE's Unicode
    # case folding would also accept long s and the Kelvin sign.
    ASCII_BLOCK_NAME = %q((?=[A-Za-z0-9]++(?:[ \t/>]|\r?$)))
    RAW_TAG_NAME     = "#{ASCII_BLOCK_NAME}(?i:pre|script|style|textarea)"
    RAW_TAG_OPEN     = "<(#{RAW_TAG_NAME})(?:[ \\t>]|\\r?$)"

    # Type 6 tags can interrupt a paragraph.
    HTML_BLOCK_TAG = /^<\/?#{ASCII_BLOCK_NAME}(?i:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:[ \t]|\/?>|\r?$)/

    # Type 7 excludes type 1 opening names even when no space precedes
    # the slash in <pre/>. Closing tags are still eligible.
    def self.lone_tag(open_tag : String) : Regex
      Regex.new("^(?!<#{RAW_TAG_NAME}[ \\t/>])(?:#{open_tag}|#{CLOSE_TAG})[ \\t]*\\r?$")
    end

    HTML_BLOCK_OPEN = [
      Regex.new("^" + RAW_TAG_OPEN),
      /^<!--/,
      /^<[?]/,
      /^<![A-Za-z]/,
      /^<!\[CDATA\[/,
      HTML_BLOCK_TAG,
      lone_tag(OPEN_TAG),
    ]

    HTML_BLOCK_CLOSE = [
      /<\/#{RAW_TAG_NAME}>/,
      /-->/,
      /\?>/,
      />/,
      /\]\]>/,
    ]
    URI_SCHEME           = %q([A-Za-z][A-Za-z0-9.+-]{1,31}:)
    AUTO_LINK            = /^<#{URI_SCHEME}[^<>\x00-\x20\x7f]*>/
    UNSAFE_PROTOCOL      = /^javascript:|vbscript:|file:|data:/i
    UNSAFE_DATA_PROTOCOL = /^data:image\/(?:png|gif|jpeg|webp)/i
  end
end
