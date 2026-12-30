# Heading id assignment — the dedup/slugify core shared by
# `Markdown#post_process_html`'s TOC pass (the stock, no-hooks path) and
# `HookedRenderer#heading` (the render-hooks path, see `render_hooks.cr`).
#
# Both callers need the SAME algorithm so a heading rendered through the
# `render-heading` hook gets exactly the id `post_process_html` would have
# assigned it — that's what lets the two paths converge on byte-identical
# final HTML (see the render-hooks functional/unit specs).

require "html"
require "../markdown_engine/entities"
require "../../utils/text_utils"
require "../../utils/logger"

module Hwaro
  module Content
    module Processors
      module HeadingIds
        extend self

        # Assigns a unique id for one heading, mutating `used_ids`/
        # `id_counters` (shared, document-scoped state threaded across every
        # heading of one page) so later calls see this id as taken.
        #
        # `title_text` is the heading's plain-text title — tags stripped,
        # HTML entities still escaped (as `post_process_html` extracts it
        # from the rendered inner HTML). `existing_id` is the heading's own
        # `id="..."` attribute when it already has one (a custom `{#id}`,
        # or — on the hook path — an id a hook template already emitted);
        # when present it's used as-is instead of slugifying the title.
        #
        # Dedup: a collision appends `-1`, `-2`, ... via `id_counters`
        # (O(1) amortized instead of re-scanning `used_ids` for a free
        # suffix).
        def assign(title_text : String, existing_id : String?, used_ids : Set(String), id_counters : Hash(String, Int32)) : String
          # The heading text reaches us entity-escaped (`&` → `&amp;` by
          # the parser); unescape before slugifying so "Tom & Jerry" gets the id
          # "tom-jerry", not "tom-amp-jerry".
          id = existing_id || begin
            slug = Utils::TextUtils.slugify(HTML.unescape(title_text))
            slug.empty? ? "heading" : slug
          end

          # HTML character references can spell the same fragment in
          # different ways. Preserve the spelling but compare browser IDs.
          key = if existing_id && id.includes?('&')
                  id.gsub(MarkdownEngine::Entities::PATTERN) { |entity| MarkdownEngine::Entities.decode(entity) }
                else
                  id
                end
          unless used_ids.add?(key)
            base_id = id
            suffix = id_counters[key]
            loop do
              suffix += 1
              id = "#{base_id}-#{suffix}"
              break if used_ids.add?(key.same?(base_id) ? id : "#{key}-#{suffix}")
            end
            id_counters[key] = suffix
            # Renaming an auto-generated slug is routine (repeated section
            # titles), but renaming an AUTHOR-WRITTEN `{#id}` silently moves
            # the anchor the author explicitly asked for — warn, like menus
            # already do for duplicate identifiers. `used_ids` is page-scoped,
            # so this only fires for a duplicate within one page.
            if existing_id
              Logger.warn "Duplicate explicit heading id '##{base_id}' — this heading was renamed to '##{id}'; links to '##{base_id}' resolve to the first occurrence."
            end
          end

          id
        end
      end
    end
  end
end
