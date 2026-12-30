# Markdown processor for converting Markdown to HTML
#
# This processor handles:
# - TOML, YAML, and JSON front matter parsing
# - Markdown to HTML conversion using MarkdownEngine
# - Table of Contents generation with header IDs
# - Syntax highlighting support via HighlightingRenderer

require "yaml"
require "toml"
require "json"
require "xml"
require "html"
require "digest/md5"
require "levenshtein"
require "./table_parser"
require "./syntax_highlighter"
require "./markdown_extensions"
require "./heading_ids"
require "./render_hooks"
require "./render_cache"
require "../../models/toc"
require "../../utils/date_utils"
require "../../utils/errors"
require "../../utils/frontmatter_scanner"
require "../../utils/logger"
require "../../utils/path_utils"
require "../../utils/text_utils"

require "./markdown/frontmatter"
require "./markdown/frontmatter_fields"
require "./markdown/html_post"

module Hwaro
  module Content
    module Processors
      # Markdown processor implementation
      class Markdown
        # Renders Markdown to HTML and generates a Table of Contents
        # Returns {html_content, toc_headers}
        # @param highlight - whether to enable syntax highlighting for code blocks
        # @param safe - if true, raw HTML will not be passed through (replaced by comments)
        # @param lazy_loading - if true, adds loading="lazy" to img tags
        # @param emoji - if true, converts emoji shortcodes to emoji characters
        # @param hooks - render-hook context; nil (the default) renders exactly
        #   as before this parameter existed.
        def render(content : String, highlight : Bool = true, safe : Bool = false, lazy_loading : Bool = false, emoji : Bool = false, markdown_config : Models::MarkdownConfig? = nil,
                   hooks : Content::Processors::RenderHooks::HookRenderContext? = nil, *, heading_labels : Hash(String, String)? = nil, collect_toc : Bool = true) : Tuple(String, Array(Models::TocHeader))
          # Tables are converted FIRST: cell bodies render through
          # InlineMarkdown, which HTML-escapes — so the HTML-injecting
          # extension passes (strikethrough/footnote refs/math) must not have
          # touched cell text yet, or their tags get escaped into visible
          # literal markup. The footnote-ref and math passes still reach the
          # generated <td> text afterwards, so refs and `$…$` inside cells
          # keep working. The math flag keeps `$~~x~~$` formula internals in
          # cells out of InlineMarkdown's strikethrough/emphasis passes.
          # `flags` also threads the F10 opt-in inline markup (ins/mark/sub/
          # sup) into cell rendering, alongside the existing math flag.
          # Without `safe`, inline HTML tags in a cell are markup, as they
          # are in a paragraph.
          # The table and extension regexes run before the parser.
          content = MarkdownEngine::Lexical.normalize_breaks(MarkdownEngine::Lexical.scrub_source(content))
          flags = markdown_config ? MarkdownExtensions.inline_flags(markdown_config) : InlineMarkdown::Flags.new
          processed = TableParser.process(
            content,
            flags: flags.copy_with(raw_html: !safe),
            hooks: hooks,
            trusted: safe)

          # Pre-process markdown extensions (task lists, footnotes, etc.)
          if md_cfg = markdown_config
            processed = MarkdownExtensions.preprocess(processed, md_cfg)
          end

          # Use SyntaxHighlighter for rendering with highlighting support.
          # Tables were already converted above.
          smart = markdown_config.try(&.smart_punctuation) || false
          html, headings_done = SyntaxHighlighter.render_document(processed, highlight, safe, smart, hooks, heading_labels, assign_ids: !collect_toc)
          # Safe mode: drop the marks that kept extension markup alive.
          html = MarkdownExtensions.untrust(html) if safe

          # Post-process markdown extensions (footnotes section, mermaid)
          if md_cfg = markdown_config
            html = MarkdownExtensions.postprocess(html, md_cfg)
          end

          # ByteScan, not String#includes? — two whole-document probes per page.
          has_headers = !headings_done && Utils::ByteScan.includes?(html, "<h")
          has_images = lazy_loading && Utils::ByteScan.includes?(html, "<img")

          # Optimization: If no headers and no images (or lazy loading disabled), don't parse XML
          unless has_headers || has_images
            result_html = emoji ? apply_emoji(html) : html
            return {result_html, [] of Models::TocHeader}
          end

          result_html, toc = post_process_html(html, has_headers, has_images, emoji, heading_labels, collect_toc)
          result_html = apply_emoji(result_html) if emoji
          {result_html, toc}
        rescue ex : XML::Error
          Logger.debug "Markdown post-process: XML error, returning raw html: #{ex.message}"
          {(html || ""), [] of Models::TocHeader}
        end
      end
    end
  end
end

# Module-level Markdown entry points (shared processor + body render memo)
module Hwaro
  module Processor
    module Markdown
      extend self

      # Module-level access to a shared (stateless) Markdown processor.
      @@instance = Content::Processors::Markdown.new
      delegate render, render_with_anchors, parse, typo_suggestion, extra_value, heading_text, taxonomy_terms, to: @@instance

      # Cascade values arrive as ExtraValue; tags/taxonomies/authors need plain
      # string arrays. Non-string elements are skipped.
      # Values are stripped and blank-dropped to match `fm_string_array` —
      # cascaded taxonomy terms must not become distinct whitespace-padded terms
      # either, and a term that strips to "" gets no written page, so leaving it
      # on the page renders a term link to a 404.
      def cascade_string_array(value : Models::ExtraValue) : Array(String)?
        if value.is_a?(Array(String))
          value.map { |term| Utils::TextUtils.normalize_term(term) }.reject(&.empty?)
        elsif value.is_a?(Array(Models::ExtraValue))
          value.compact_map(&.as?(String)).map { |term| Utils::TextUtils.normalize_term(term) }.reject(&.empty?)
        end
      end

      # The site's [markdown] config, published for template filters
      # (currently `markdownify`) that have no per-call config access.
      # Set once per build in Phases::Initialize — mirroring
      # `SyntaxHighlighter.server_mode` — so `serve` config reloads
      # propagate; nil in library/spec contexts keeps the bare defaults.
      class_property filter_markdown_config : Models::MarkdownConfig? = nil

      # Memoized body render for the Generate-phase fallbacks: on warm
      # --cache builds (and in streaming mode) feeds and search hit pages
      # whose `page.content` is empty because the Render phase skipped
      # them, and the same page can be re-rendered up to four times in one
      # build (feed summary + full body + section feed + search index).
      # Output is a pure function of the raw content and the passed
      # options, so it is shared by content digest + options fingerprint.
      #
      # Callers should pass the site's markdown options so fallback bodies
      # match what the render phase produces (safe-mode HTML stripping,
      # emoji, extensions) instead of a default-options approximation.
      #
      # Feeds and search run in parallel. Count keys too, and bound
      # entry overhead for documents that produce little or no HTML.
      BODY_CACHE_MAX_BYTES   = 32_i64 * 1024 * 1024
      BODY_CACHE_MAX_ENTRIES = 16_384
      @@body_cache = Content::Processors::RenderCache(String).new(BODY_CACHE_MAX_ENTRIES, BODY_CACHE_MAX_BYTES)

      # @param hooks - render-hook context for feed/search fallback rendering
      #   (see `RenderHooks.fallback_context`); nil when no registry is
      #   configured, in which case the memo key and render call are
      #   unaffected by this parameter.
      # @param hooks_key - identifies the page for the hook page/config
      #   vars (`"#{page.url}:#{page.language}"`); only consulted when
      #   `hooks` is present, since the vars aren't otherwise part of the
      #   cache key.
      def render_body_cached(content : String, safe : Bool = false, emoji : Bool = false, lazy_loading : Bool = false, markdown_config : Models::MarkdownConfig? = nil,
                             hooks : Content::Processors::RenderHooks::HookRenderContext? = nil, hooks_key : String? = nil) : String
        key = String.build do |io|
          io << (safe ? '1' : '0') << (emoji ? '1' : '0') << (lazy_loading ? '1' : '0') << ':'
          io << Content::Processors::SyntaxHighlighter.body_fingerprint << ':'
          io << (markdown_config.try(&.cache_fingerprint) || "-") << ':'
          io << Digest::MD5.hexdigest(content)
          if hooks
            # The escape mode changes hook output, so it must key the memo —
            # the process-global cache outlives one build's autoescape setting.
            io << "|hooks:" << hooks.registry_fingerprint << (hooks.autoescape? ? ":ae1|" : ":ae0|") << hooks_key
          end
        end
        @@body_cache.fetch(key) do
          render(content, safe: safe, lazy_loading: lazy_loading, emoji: emoji, markdown_config: markdown_config, hooks: hooks, collect_toc: false).first
        end
      end
    end
  end
end
