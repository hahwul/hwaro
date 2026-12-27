require "../models/page"
require "../utils/path_utils"

# Shared page-list shaping for the public discovery surfaces (sitemap,
# search index): URL dedupe and config-driven path exclusion.

module Hwaro
  module Content
    module DiscoveryPages
      extend self

      # Deduplicate by URL, keeping the page the build actually wrote: the
      # render phase resolves an output-URL collision in source-path sort
      # order, first claim wins (render.cr#compute_output_url_winners), so
      # the winner is the page whose `path` sorts FIRST. Original list
      # order is preserved.
      def dedupe_by_url(pages : Array(Models::Page)) : Array(Models::Page)
        dedupe_by_url!(pages.dup)
      end

      # Generators already own a filtered array and can reuse its storage.
      def dedupe_by_url!(pages : Array(Models::Page)) : Array(Models::Page)
        # Strict URL order proves uniqueness without a second page index.
        # A tie or an inversion still needs the path-based winner below.
        return pages if pages.each_with_index.all? { |page, i| i == 0 || pages[i - 1].url < page.url }

        winners = Hash(String, Models::Page).new(initial_capacity: pages.size)
        pages.each do |p|
          if prev = winners[p.url]?
            winners[p.url] = p if p.path < prev.path
          else
            winners[p.url] = p
          end
        end
        pages.select! { |p| winners[p.url].same?(p) } if winners.size != pages.size
        pages
      end

      # Drop pages whose URL equals an excluded path or lives under an
      # excluded prefix. Exclude entries may omit the leading slash.
      def reject_excluded!(pages : Array(Models::Page), exclude : Array(String)) : Array(Models::Page)
        return pages if exclude.empty?

        excluded_paths = exclude.map do |path|
          path = Utils::PathUtils.nfc(path)
          path = "/#{path}" unless path.starts_with?('/')
          {path, path.ends_with?('/') ? path : "#{path}/"}
        end

        pages.reject! do |page|
          url = Utils::PathUtils.nfc(page.url)
          page_url = url.starts_with?('/') ? url : "/#{url}"
          excluded_paths.any? { |exact, prefix| page_url == exact || page_url.starts_with?(prefix) }
        end
        pages
      end
    end
  end
end
