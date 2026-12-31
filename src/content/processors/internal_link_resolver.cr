require "html"
require "uri"
require "../../utils/text_utils"
require "./markdown_extensions"

# Internal Link Resolver
#
# Resolves Zola-style internal links (`@/path.md`) in rendered HTML.
# After the parser converts `[text](@/path.md)` to `<a href="@/path.md">`,
# this module scans the HTML for `href="@/..."` patterns and replaces
# them with the target page's calculated output URL.
#
# This post-processing approach catches links from both the parser and
# TableParser output in one pass, and avoids false positives in code
# blocks (where `@/` would be entity-encoded by the parser).

module Hwaro
  module Content
    module Processors
      module InternalLinkResolver
        extend self

        # Matches href="@/path" and href="@/path#anchor"
        INTERNAL_LINK_REGEX = /href="@\/([^"#]*)(?:#([^"]*))?"/

        # Matches a fragment link in not-yet-resolved content HTML: an
        # `href="@/path#frag"` ($1 = "@/path") or a same-page `href="#frag"`.
        # The lookbehind keeps `data-href=` / `xlink:href=` out.
        FRAGMENT_LINK_REGEX = /(?<![\w:-])href="(@\/[^"#]*)?#([^"]*)"/

        # An opening tag: `$1` = tag name, `$2` = its attributes. Quoted values
        # are skipped whole, so a `>` inside `title="a>b"` does not end the tag.
        # Possessive, so a tag with thousands of attributes cannot exhaust the
        # JIT stack (`Regex::Error`) on backtracking frames.
        TAG_REGEX = /<([a-zA-Z][^\s\/>]*)((?:"[^"]*+"|'[^']*+'|[^>"']++)*+)>/

        # Every anchor target in `html`, entity-decoded: an `id` on any element,
        # or a `name` on `<a>` - the only element a browser scrolls to by name.
        # `<meta name="description">` and `<input name="q">` are not targets, so
        # `#description` must not pass as one.
        def anchor_ids(html : String) : Set(String)
          ids = Set(String).new
          html.scan(TAG_REGEX) do |tag|
            attrs = tag[2]
            next unless attrs.byte_index('=')
            anchor = tag[1].compare("a", case_insensitive: true) == 0
            attrs.scan(Utils::TextUtils::HTML_ATTRIBUTE_RE) do |attr|
              key = attr[1]
              next unless key.compare("id", case_insensitive: true) == 0 ||
                          (anchor && key.compare("name", case_insensitive: true) == 0)
              value = attr[2]? || attr[3]? || attr[4]?
              ids << HTML.unescape(value) if value
            end
          end
          ids
        end

        # True when `fragment` (as written in an href, possibly percent- and
        # entity-encoded) names an anchor in `ids`. Like a browser, the raw
        # fragment is tried before the percent-decoded one, a `:~:` fragment
        # directive (scroll-to-text, `#:~:text=…`) is not part of the id, and
        # `#top` always resolves (scrolls to the top when no element has it).
        def anchor_exists?(fragment : String, ids : Set(String)) : Bool
          raw = HTML.unescape(fragment).partition(":~:")[0]
          return true if raw.empty? || ids.includes?(raw)
          if raw.byte_index('%')
            raw = URI.decode(raw)
            return true if ids.includes?(raw)
          end
          raw.compare("top", case_insensitive: true) == 0
        end

        # An opening tag carrying at least one `href`/`src`/`srcset` outside
        # its quoted values (any case). As in HTML, a quote opens a value only
        # right after `=` (a stray one, `alt=don't`, is text); quoted values
        # are skipped whole. The unquoted run stops only at an `h`/`s` to test
        # for a link name, so every other tag fails without a match being
        # built. A `<` ends an unquoted run, so a stray `<` in text cannot
        # drag a scan to the next `>`. Possessive, so nothing backtracks.
        LINK_TAG_REGEX = /<[a-zA-Z][^\s\/<>]*+(?:[^<>=hs]++|=\s*+"[^"]*+"|=\s*+'[^']*+'|=|(?!\b(?:srcset|href|src)=)[hs])*+\b(?:srcset|href|src)=(?:"[^"]*+"|'[^']*+')?+(?:[^<>=]++|=\s*+"[^"]*+"|=\s*+'[^']*+'|=)*+>/i

        # One `href`/`src`/`srcset` attribute inside a LINK_TAG_REGEX match, in
        # any case and quote style: `$1` = `name=`, `$2` = name, `$3` = the
        # quote (empty when unquoted), `$4` = value. An unquoted value ends at
        # whitespace or `>`, and never starts with `\`: `href=\"/x/\"` is a
        # JS-escaped quote in a script string, not a value. The first two
        # alternatives step over every other quoted value whole, so
        # `title="href='/x'"` is not a link; `\b` keeps `data-src=` (lazy
        # loaders) in.
        LINK_ATTR_REGEX = /=\s*+"[^"]*+"|=\s*+'[^']*+'|\b((srcset|href|src)=)(?|(")([^"]*+)"|(')([^']*+)'|()([^\s"'`>\\][^\s>]*+))/i

        # The start of an `<a>` or `<area>` opening tag, the elements whose
        # `href` is a navigation link.
        HYPERLINK_TAG_REGEX = /\A<(?:a|area)(?=[\s\/>])/i

        # Cheap any-case probe for a link attribute, behind the byte probes.
        LINK_ATTR_PROBE = /(?:href|src|srcset)=/i

        # A URI scheme prefix (e.g. `https:`, `mailto:`, `tel:`, `data:`).
        SCHEME_PREFIX_REGEX = /\A[a-zA-Z][a-zA-Z0-9+.\-]*:/

        # True when `value` already carries its own origin: any `scheme:` URL
        # (`https:`, `mailto:`, `tel:`, `data:`, …) or a protocol-relative
        # `//host/…`. Such a value must never have a base_url or page-URL
        # prefix glued onto it.
        #
        # Single source of truth for every "is this already absolute?" test.
        # The ad-hoc `starts_with?("http")` form it replaces was wrong in both
        # directions: it missed `mailto:`/`data:`/`//cdn…` (which then got a
        # base_url prefix — and `//cdn…` even took the *root-relative* branch,
        # yielding `https://site.com//cdn.example.com/og.png`), and it
        # false-positived on a relative path that merely starts with the
        # letters "http" (`http-guide/cover.png`), leaving it un-absolutized.
        def has_own_origin?(value : String) : Bool
          value.starts_with?("//") || (value.includes?(':') && value.matches?(SCHEME_PREFIX_REGEX))
        end

        # The page an `@/` path names. The parser percent-encodes a destination
        # (`@/my note.md` arrives as `@/my%20note.md`), so the decoded path is
        # tried first: `%20` means a space, as it does to the parser. A literal
        # `%` file name is still reached when nothing decodes to it (or as
        # `%25`). A path captured from rendered HTML carries the parser's `&amp;`
        # for a `&` (`@/odd/a&amp;b.md`), so that spelling is tried first.
        #
        # A non-ASCII path that misses verbatim is retried NFC-folded on both
        # sides: macOS, zip and Dropbox hand out decomposed (NFD) file names
        # while links are typed precomposed, and the two never compare equal
        # byte-wise. An exact spelling always wins; the fold scan only runs on
        # a miss, so resolved links cost nothing extra.
        def page_for(pages_by_path : Hash(String, Models::Page), path : String) : Models::Page?
          exact_page_for(pages_by_path, path) || folded_page_for(pages_by_path, path.includes?('%') ? URI.decode(path) : path)
        end

        # Index a default-language page whose file spells its suffix out
        # (`about.en.md`) under the bare path too (`about.md`), the way
        # `get_page(path="about.md")` finds it — `@/about.md` otherwise warned
        # and shipped literally. A literal file of the bare name keeps its key.
        # Multilingual sites only: elsewhere `about.en.md` is just a name.
        # Call on a finished content-path map; returns it.
        def add_default_language_aliases(map : Hash(String, Models::Page), config : Models::Config) : Hash(String, Models::Page)
          return map unless config.multilingual?
          suffix = ".#{config.default_language}"
          aliases = [] of {String, Models::Page}
          map.each do |path, page|
            next unless page.language.nil? && page.path == path
            ext = File.extname(path)
            stem = path.rchop(ext)
            next unless stem.ends_with?(suffix)
            bare = stem.rchop(suffix)
            next if bare.empty? || bare.ends_with?('/')
            aliases << {"#{bare}#{ext}", page}
          end
          aliases.each { |path, page| map[path] ||= page }
          map
        end

        private def exact_page_for(pages_by_path : Hash(String, Models::Page), path : String) : Models::Page?
          if Utils::ByteScan.includes?(path, "&amp;")
            unescaped = path.gsub("&amp;", "&")
            if page = lookup_path(pages_by_path, unescaped)
              return page
            end
          end
          lookup_path(pages_by_path, path)
        end

        private def lookup_path(pages : Hash(String, Models::Page), path : String) : Models::Page?
          (path.byte_index('%') ? pages[URI.decode(path)]? : nil) || pages[path]?
        end

        private def folded_page_for(pages_by_path : Hash(String, Models::Page), path : String) : Models::Page?
          return if path.ascii_only?
          folded = path.unicode_normalize(:nfc)
          pages_by_path.each do |key, page|
            return page if !key.ascii_only? && key.unicode_normalize(:nfc) == folded
          end
          nil
        end

        # Resolve internal `@/` links in HTML to actual page URLs.
        #
        # - `html` — rendered HTML string
        # - `pages_by_path` — map from content path (e.g. "blog/post.md") to Page
        # - `source_path` — path of the page being rendered (for warning messages)
        # - `base_url` — site base_url, used to prepend the path component (e.g. "/noir")
        #   so links work when the site is served from a subpath. When empty or root,
        #   no prefix is added and behavior matches the previous output.
        # - `misses` — optional accumulator for unresolved links. Each entry is
        #   `{target, reason}` with reason "page not found" or "empty link".
        #   Callers running under `[links] broken_internal = "error"` collect
        #   them to fail the build after the render fan-out; warnings are
        #   still logged either way. `nil` keeps warn-only behavior.
        def resolve(
          html : String,
          pages_by_path : Hash(String, Models::Page),
          source_path : String,
          base_url : String = "",
          misses : Array({String, String})? = nil,
        ) : String
          return html unless Utils::ByteScan.includes?(html, "@/")

          # Only treat base_url as a subpath prefix when it is a real absolute
          # URL (has a scheme). A host-only or malformed value like
          # "example.com" parses with the whole string as `.path`, which would
          # otherwise be prepended to every link ("example.com/a/"). Match the
          # defensive URI::Error rescue used by the sibling absolutize methods.
          base_path = if base_url.empty?
                        ""
                      else
                        begin
                          uri = URI.parse(base_url)
                          uri.scheme ? uri.path.rstrip("/") : ""
                        rescue URI::Error
                          ""
                        end
                      end

          html.gsub(INTERNAL_LINK_REGEX) do |match|
            content_path = $1
            anchor = $2?

            # Split off a query string so `@/path.md?x=y` resolves on the path
            # alone (pages_by_path keys never contain `?`), then re-append it.
            # partition leaves path_part == content_path / query == "" when
            # there's no `?`, preserving existing behavior.
            path_part, _, query = content_path.partition('?')

            if path_part.empty?
              Logger.warn "Empty internal link '@/' in '#{source_path}'"
              misses << {content_path, "empty link"} if misses
              next match
            end

            if page = page_for(pages_by_path, path_part)
              String.build do |io|
                io << %(href=")
                HTML.escape(base_path, io)
                io << '/' unless page.url.starts_with?('/')
                HTML.escape(page.url, io)
                # Only unwrap &amp; before escaping. A full unescape would
                # corrupt literal query parameters such as ?a=1&copy=2.
                unless query.empty?
                  io << '?'
                  HTML.escape(query.gsub("&amp;", "&"), io)
                end
                if anchor && !anchor.empty?
                  io << '#'
                  HTML.escape(anchor.gsub("&amp;", "&"), io)
                end
                io << '"'
              end
            else
              # Markdown percent-encoded the href (`ü` → `%C3%BC`); report the
              # file name the author wrote.
              shown = content_path.includes?('%') ? URI.decode(content_path) : content_path
              Logger.warn "Internal link '@/#{shown}' in '#{source_path}' could not be resolved: page not found."
              misses << {shown, "page not found"} if misses
              match
            end
          end
        end

        # The renderer and content graph must interpret ambiguous subpaths alike.
        def root_prefix_predicate(base_path : String, route : Proc(String, Bool)?) : Proc(String, Bool)
          prefix_slash = "#{base_path}/"
          ->(value : String) do
            value.starts_with?('/') && !value.starts_with?("//") && value != base_path &&
              (!value.starts_with?(prefix_slash) ||
                (!route.nil? && route.call(route_key(value)) && !route.call(route_key(value[base_path.size..]))))
          end
        end

        # Prefix plain root-relative links in rendered content (e.g. a scaffold
        # or author-written `[Posts](/posts/)` -> `<a href="/posts/">`) with the
        # base_url path component so they resolve under a subpath deployment
        # (GitHub/GitLab project pages served at `https://user.github.io/repo/`).
        #
        # This mirrors `Config#with_base_path` for content-body anchors that the
        # template layer never touches. Because `page.content` is reused by the
        # feed and search generators, fixing it here also keeps RSS
        # `<content:encoded>` and the search index subpath-correct.
        #
        # A complete no-op when `base_url` has no subpath (the common
        # domain-root deploy), so root-relative links are preserved there.
        # Protocol-relative (`//host`), absolute (`http(s)://`), anchor (`#`),
        # and already-prefixed links are left untouched.
        # `base_path` short-circuits the per-call `URI.parse(base_url)` when
        # the caller already holds the memoized `Config#base_path` (they are
        # the same value by construction).
        #
        # A link that already starts with `<base_path>/` is ambiguous when a
        # route of the site lives under that path too (`base_url` ending in
        # `/docs` plus a `content/docs/` section): `/docs/intro/` is either
        # the hand-prefixed `/intro/` or the site-relative `/docs/intro/`.
        # `route` (true when a route_key names a route of the site; nil when
        # no route sits under the base path) settles it: the link is prefixed
        # only when it names a route and its unprefixed reading does not.
        # `@/` links and URL helpers emit `<base_path><a route>`, whose
        # unprefixed reading always resolves, so they are never prefixed twice.
        def prefix_root_relative_links(html : String, base_url : String, base_path : String? = nil, route : Proc(String, Bool)? = nil) : String
          return html if base_url.empty?
          return html unless Utils::ByteScan.includes?(html, "=\"/") || Utils::ByteScan.includes?(html, "='/") ||
                             Utils::ByteScan.includes?(html, "=/")

          base_path ||= URI.parse(base_url).path.rstrip("/")
          return html if base_path.empty?

          needs_prefix = root_prefix_predicate(base_path, route)

          # Leave values that already carry the base_path (e.g. links the
          # InternalLinkResolver pass above already resolved) untouched,
          # unless `route` says only the site-relative reading exists.
          # An author's `<img srcset>` / `<picture><source srcset>` names one
          # URL per candidate; the browser prefers them over `src`, so every
          # root-relative candidate needs the prefix too.
          rewrite_link_attrs(html) do |srcset, value|
            if srcset
              rewrite_srcset(value) { |url| "#{base_path}#{url}" if needs_prefix.call(url) }
            elsif needs_prefix.call(value)
              "#{base_path}#{value}"
            end
          end
        rescue URI::Error
          html
        end

        private def rewrite_srcset(value : String, & : String -> String?) : String
          copied = 0
          output = nil
          Utils::TextUtils.each_srcset_url(value) do |start, stop|
            next unless replacement = yield value.byte_slice(start...stop)
            io = output ||= String::Builder.new(value.bytesize)
            io.write(value.to_slice[copied...start])
            io << replacement
            copied = stop
          end
          return value unless output
          output.write(value.to_slice[copied..])
          output.to_s
        end

        # The form of a URL the `route` of prefix_root_relative_links judges:
        # entities and percent-escapes decoded, query and fragment dropped,
        # a trailing `index.html` dropped, and a trailing slash
        # (`/docs/a.pdf` → `/docs/a.pdf/`, `/x/index.html#y` → `/x/`).
        def route_key(url : String) : String
          url = HTML.unescape(url) if url.includes?('&')
          url = Utils::TextUtils.without_query_or_fragment(url)
          url = URI.decode(url) if url.includes?('%')
          url = "/#{url}" unless url.starts_with?('/')
          url = url.rchop("index.html") if url.ends_with?("/index.html")
          url.ends_with?('/') ? url : "#{url}/"
        end

        # Make every relative href/src in `html` absolute against `page_url`
        # (an absolute URL like "https://host/blog/post/").
        #
        # Feed bodies (RSS <content:encoded>, Atom <content>) are consumed out
        # of the page's URL context, so document-relative ("../x/") and
        # root-relative ("/img.svg") links must be absolutized — otherwise a
        # reader resolves them against the feed/reader URL and they break.
        # Absolute URLs, protocol-relative (`//host`), scheme links
        # (`mailto:`/`tel:`/`data:`), and pure in-page anchors (`#x`) are left
        # untouched. A no-op when `page_url` is not an absolute URL (no host
        # to resolve against — e.g. an empty base_url deploy).
        #
        # Every candidate of a `srcset` (the responsive-image pass injects
        # them, authors write them in `<img>`/`<picture>`) is resolved too,
        # descriptors kept.
        #
        # `document_relative_only` is for a page that is moved verbatim to a
        # different directory (the AMP mirror under `/amp/…`): only the values
        # that resolve against the document's own location ("cover.png",
        # "../b2/") are rewritten, root-relative ones keep their bytes, and a
        # host-less `page_url` ("/posts/b1/") yields root-relative results.
        def absolutize_links(html : String, page_url : String, document_relative_only : Bool = false) : String
          return html if page_url.empty?
          return html unless Utils::ByteScan.includes?(html, "href=") || Utils::ByteScan.includes?(html, "src=") ||
                             html.matches?(LINK_ATTR_PROBE)

          base = URI.parse(page_url)
          return html if base.host.nil? && !document_relative_only

          # All root-relative links on this page share an authority. Without
          # dot segments URI#resolve keeps the path, query and fragment
          # verbatim, including the entities already escaped in the HTML.
          # Serialize the parsed authority once, even for a long srcset.
          # URI's parser strips whitespace and stops at the first NUL.
          origin = ""
          absolute = ->(url : String) do
            if url.empty? || absolute_or_anchor?(url) || (document_relative_only && url.starts_with?('/'))
              nil
            elsif url.starts_with?('/') && !Utils::ByteScan.includes?(url, "/.") &&
                  !url.to_slice.includes?(0_u8) && url.rstrip == url
              if origin.empty?
                origin = String.build do |io|
                  io << base.scheme << ':' if base.scheme
                  io << "//"
                  base.authority(io)
                end
              end
              origin + url
            else
              begin
                base.resolve(url).to_s
              rescue URI::Error
                nil
              end
            end
          end

          rewrite_link_attrs(html) do |srcset, value|
            if srcset
              rewrite_srcset(value) { |url| absolute.call(url) }
            else
              absolute.call(value)
            end
          end
        rescue URI::Error
          html
        end

        # Point the same-page `#frag` links of a page summary at the page
        # itself (`page_url`, site-relative). Listings and other pages print
        # the summary out of its page, where `[see below](#details)` aimed at
        # a heading past `<!-- more -->` names nothing. A fragment the summary
        # carries itself (a footnote ref whose note it includes) keeps its
        # bytes, and so does `#top`.
        #
        # Only the `href` of an `<a>`/`<area>` navigates: an inline SVG
        # sprite's `<use href="#icon">` names a symbol the layout defines on
        # every page, and pointed at the post it showed no icon.
        def anchor_links_to_page(html : String, page_url : String) : String
          return html if page_url.empty? || !Utils::ByteScan.includes?(html, "#")
          ids : Set(String)? = nil
          escaped_url = nil
          rewrite_link_attrs(html, hyperlinks_only: true) do |srcset, value|
            next if srcset || value.bytesize < 2 || !value.starts_with?('#')
            found = ids ||= anchor_ids(html)
            next if anchor_exists?(value.byte_slice(1), found)
            escaped_url ||= HTML.escape(page_url)
            "#{escaped_url}#{value}"
          end
        end

        # Rewrites every href/src/srcset value in the opening tags of `html`
        # (any case; double-, single- or unquoted, the quote kept). The block
        # gets `(srcset?, value)` and returns the new value; nil or `value`
        # keeps the attribute's bytes. `hyperlinks_only` limits it to the
        # `href` of `<a>` and `<area>` tags.
        #
        # `<style>`/`<textarea>` bodies are text, not markup: a textarea's
        # sample HTML is visible and stays as written. A `<script>` body is
        # rewritten: a tag in it is HTML the script inserts
        # (`el.innerHTML = '<a href="/x/">'`), which needs the same prefix.
        # Each body is scanned on its own, so a quote opened in one never
        # swallows the markup after it.
        private def rewrite_link_attrs(html : String, hyperlinks_only : Bool = false, & : Bool, String -> String?) : String
          MarkdownExtensions.outside_raw_text(html, scripts: true) do |chunk|
            output = nil
            copied = 0
            chunk.scan(LINK_TAG_REGEX) do |match|
              tag = match[0]
              next if hyperlinks_only && !tag.matches?(HYPERLINK_TAG_REGEX)
              tag.scan(LINK_ATTR_REGEX) do |am|
                next unless name = am[2]?
                next if hyperlinks_only && name.size != 4 # 4: href
                value = am[4]
                new_value = yield name.size == 6, value # 6: srcset
                next if new_value.nil? || new_value == value
                io = output ||= String::Builder.new(chunk.bytesize)
                io.write(chunk.to_slice[copied...match.byte_begin + am.byte_begin(4)])
                io << new_value
                copied = match.byte_begin + am.byte_end(4)
              end
            end
            next chunk unless output
            output.write(chunk.to_slice[copied..])
            output.to_s
          end
        end

        # True for href/src values that must NOT be resolved against the page
        # URL: absolute URLs (scheme:), protocol-relative (//host), and pure
        # in-page anchors (#section).
        private def absolute_or_anchor?(value : String) : Bool
          value.starts_with?('#') || has_own_origin?(value)
        end
      end
    end
  end
end
