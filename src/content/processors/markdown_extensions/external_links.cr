# Markdown extensions — external link rel/target attributes.
#
# One file per `# --- X ---` pass of the pre/post-processing pipeline; the
# pass ORDER is fixed in ../markdown_extensions.cr (`preprocess` /
# `postprocess`). Parts only reopen the module: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Content
    module Processors
      module MarkdownExtensions
        # --- External links ---
        # Site-wide policy for absolute http(s) links (Zola parity):
        # target="_blank" (+ rel="noopener", Zola's pairing), rel="nofollow",
        # rel="noreferrer". Applied as an HTML pass because <a> tags come
        # from four producers (the renderer, InlineMarkdown table cells/definitions,
        # footnote sections, render-link hooks) — only postprocess sees them
        # all. Merge semantics, not override: an anchor that already carries
        # target= keeps it, and rel tokens are deduped into an existing
        # rel="…" — so a render-link hook's explicit choices win. Applies to
        # every absolute http(s) href, including ones pointing at the site's
        # own domain (documented; matches Zola). Code blocks are immune:
        # the parser entity-escapes `<a` inside them.
        EXTERNAL_ANCHOR_RE = /<a\s(#{Utils::TextUtils::HTML_TAG_ATTRS})>/i
        # Consume complete attributes so names inside another quoted value
        # cannot stand in for href, target or rel.
        EXTERNAL_ATTRIBUTE_RE = /([^\s\/=<>"']+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/
        EXTERNAL_URL_RE       = /\Ahttps?:\/\//i

        def postprocess_external_links(html : String, config : Models::MarkdownConfig) : String
          target_blank = config.external_links_target_blank
          rel_tokens = [] of String
          rel_tokens << "noopener" if target_blank
          rel_tokens << "nofollow" if config.external_links_no_follow
          rel_tokens << "noreferrer" if config.external_links_no_referrer
          # Every active flag contributes a rel token, so empty ⇒ policy off.
          return html if rel_tokens.empty?
          return html unless /<a\s/i.matches?(html)
          outside_raw_text(html) { |chunk| apply_external_link_policy(chunk, target_blank, rel_tokens) }
        end

        private def external_link_attribute_value(attribute : Regex::MatchData) : String
          attribute[2]? || attribute[3]? || attribute[4]? || ""
        end

        private def apply_external_link_policy(html : String, target_blank : Bool, rel_tokens : Array(String)) : String
          html.gsub(EXTERNAL_ANCHOR_RE) do |match|
            attrs = $1
            href = rel = nil
            has_target = false
            attrs.scan(EXTERNAL_ATTRIBUTE_RE) do |attribute|
              case attribute[1].downcase(:ascii)
              when "href"   then href ||= external_link_attribute_value(attribute)
              when "target" then has_target = true
              when "rel"    then rel ||= attribute
              end
            end
            next match unless (url = href) && EXTERNAL_URL_RE.matches?(HTML.unescape(url).lstrip)

            new_attrs = attrs
            if target_blank && !has_target
              new_attrs = %(#{new_attrs.rstrip} target="_blank")
            end
            if rel_match = rel
              # Quote an unquoted value before adding space-separated tokens.
              # Appending a second rel attribute would leave the browser using
              # the original value, silently dropping noreferrer/noopener.
              quote = rel_match[3]? ? "'" : "\""
              value = external_link_attribute_value(rel_match)
              value = HTML.escape(HTML.unescape(value)) unless rel_match[2]? || rel_match[3]?
              existing = value.split
              merged = existing + rel_tokens.reject { |token| existing.includes?(token) }
              replacement = %(rel=#{quote}#{merged.join(' ')}#{quote})
              new_attrs = new_attrs.byte_slice(0, rel_match.byte_begin(0)) + replacement + new_attrs.byte_slice(rel_match.byte_end(0)..)
            else
              new_attrs = %(#{new_attrs.rstrip} rel="#{rel_tokens.join(' ')}")
            end
            "<a #{new_attrs}>"
          end
        end
      end
    end
  end
end
