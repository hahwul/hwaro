# Privacy mode (`[privacy]` in config.toml, issue #840).
#
# Downloads the third-party assets an emitted HTML page references —
# stylesheets, scripts, images, media — and rewrites the page to serve them
# from the site itself, so the built site makes no third-party requests.
# Downloaded stylesheets are rewritten the same way, recursively, so a
# Google Fonts `<link>` ends up as a local CSS file pointing at local woff2s.
#
# The rewrite runs at WRITE time, on the final (minified) HTML of each page,
# section, pagination page, taxonomy page and the 404 page. A `--cache` hit
# keeps the already-rewritten file, and the page's cache entry remembers the
# files it published (`derived_paths`), so they stay claimed.
#
# Downloads persist under `.hwaro/external/` — outside every directory
# `hwaro serve` watches and outside the build cache, like
# `.hwaro/remote_data/` — with a small JSON index. A fresh entry is used
# without touching the network, so serve rebuilds and warm builds within
# `cache_ttl` stay offline.
#
# Published files are content-addressed: `<sha256-12>-<name>.<ext>` under
# `[privacy] output_dir`, so identical bytes dedupe and a changed upstream
# file gets a new URL.
#
# The URLs fetched here come from third parties (redirects, stylesheet
# bodies), not from the author, so every hop is vetted: a host that resolves
# to a loopback, private, link-local, CGNAT, unspecified, multicast, or
# transition address embedding one of those (6to4, NAT64, Teredo,
# IPv4-compatible) is refused unless `include` names it, and the connection
# is pinned to the address that was vetted. The extension a file is published
# under comes from a per-tag allowlist, so a fetched body can never become
# same-origin HTML.

require "digest/sha256"
require "html"
require "json"
require "openssl"
require "socket"
require "uri"
require "../../models/config"
require "../../utils/digest_utils"
require "../../utils/errors"
require "../../utils/file_safe"
require "../../utils/hwaro_dir"
require "../../utils/logger"
require "../../utils/path_utils"
require "../../utils/text_utils"
require "./remote_fetch"

module Hwaro
  module Core
    module Build
      class Privacy
        CACHE_DIR      = ".hwaro/external"
        INDEX_FILE     = "index.json"
        MAX_BYTES      = 20_i64 * 1024 * 1024
        FETCH_DEADLINE = 120.seconds
        # Stylesheet nesting followed from a page: the page's own `<link>` is
        # depth 0, what that file imports or references is depth 1, and so on.
        # Anything deeper keeps its absolute URL.
        MAX_DEPTH = 4
        # Google Fonts picks the font format from the User-Agent: an unknown
        # agent gets TrueType, a modern browser gets woff2.
        USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
        # A URL that failed is not retried for this long by the same process
        # (a `hwaro serve` session's full rebuilds), so a dead host costs one
        # timeout, not one per rebuild.
        RETRY_AFTER = 10.minutes
        # Scripts that load their own siblings relative to their URL and
        # break when moved (Hwaro's `math = "mathjax"` tag): left external.
        SELF_LOCATING = {"https://cdn.jsdelivr.net/npm/mathjax@"}

        # What a reference is loaded as; it decides which file types may be
        # published for it.
        enum Kind
          Style
          Script
          Image
          Media
          Source
          CssRef
          Preload
        end

        STYLE  = {"text/css" => ".css"}
        SCRIPT = {
          "text/javascript"          => ".js",
          "application/javascript"   => ".js",
          "application/x-javascript" => ".js",
          "text/ecmascript"          => ".js",
          "application/ecmascript"   => ".js",
        }
        IMAGE = {
          "image/png"                => ".png",
          "image/jpeg"               => ".jpg",
          "image/jpg"                => ".jpg",
          "image/pjpeg"              => ".jpg",
          "image/gif"                => ".gif",
          "image/webp"               => ".webp",
          "image/avif"               => ".avif",
          "image/bmp"                => ".bmp",
          "image/x-icon"             => ".ico",
          "image/vnd.microsoft.icon" => ".ico",
        }
        # SVG can carry script when opened directly; publishing needs explicit
        # trust in the final host, even for `<img>`-like references.
        SVG  = {"image/svg+xml" => ".svg"}
        FONT = {
          "font/woff2"                    => ".woff2",
          "font/woff"                     => ".woff",
          "font/ttf"                      => ".ttf",
          "font/otf"                      => ".otf",
          "application/font-woff2"        => ".woff2",
          "application/font-woff"         => ".woff",
          "application/x-font-ttf"        => ".ttf",
          "application/x-font-woff"       => ".woff",
          "application/x-font-woff2"      => ".woff2",
          "font/sfnt"                     => ".ttf",
          "application/font-sfnt"         => ".ttf",
          "application/x-font-otf"        => ".otf",
          "application/x-font-opentype"   => ".otf",
          "font/collection"               => ".ttc",
          "application/vnd.ms-fontobject" => ".eot",
        }
        MEDIA = {
          "video/mp4"       => ".mp4",
          "video/webm"      => ".webm",
          "video/ogg"       => ".ogv",
          "audio/mpeg"      => ".mp3",
          "audio/ogg"       => ".ogg",
          "audio/wav"       => ".wav",
          "audio/mp4"       => ".m4a",
          "audio/webm"      => ".weba",
          "video/quicktime" => ".mov",
          "audio/flac"      => ".flac",
          "audio/aac"       => ".aac",
        }
        ALLOWED = {
          Kind::Style   => STYLE,
          Kind::Script  => SCRIPT,
          Kind::Image   => IMAGE.merge(SVG),
          Kind::Media   => MEDIA,
          Kind::Source  => IMAGE.merge(SVG).merge(MEDIA),
          Kind::CssRef  => FONT.merge(IMAGE).merge(STYLE),
          Kind::Preload => STYLE.merge(SCRIPT).merge(FONT).merge(IMAGE).merge(MEDIA),
        }
        # Spellings a URL path may use for an allowed extension.
        EXTENSION_ALIASES = {".jpeg" => ".jpg", ".mjs" => ".js"}
        # Content-Types that mean "not the file the URL names".
        NOT_A_FILE = ["text/html", "application/xhtml+xml", "text/xml", "application/xml", "application/json"]

        # A localized URL: what to print in its place, its file in the output,
        # every output file it published (itself plus, for a stylesheet, what
        # it pulls in), the remote URL it came from, and whether a stylesheet
        # kept a reference external because its download failed. `rewritten`:
        # the published bytes differ from the download (a stylesheet whose
        # references were localized), so the tag's own `integrity` cannot match.
        record Localized, url : String, path : String, files : Array(String), source : String,
          incomplete : Bool = false, rewritten : Bool = false

        # What one rewrite (a page, or a downloaded stylesheet) used: the
        # output files, and whether a reference stayed external because a
        # download failed — a transient state a `--cache` build must not keep.
        # Refusals and type rejections are deterministic and do not count.
        class Pass
          getter files = [] of String
          property incomplete = false
          # The page's `integrity` for each URL. Its preload tag, or a second
          # reference, rarely repeats the hash but names the same file.
          getter promises = {} of String => String

          def add(localized : Localized) : Nil
            @files.concat(localized.files)
            @incomplete ||= localized.incomplete
          end
        end

        record IndexEntry, file : String, fetched_at : Int64, content_type : String?,
          sha256 : String, final_url : String do
          include JSON::Serializable
        end

        # Tag attributes are quote-aware: `alt="a > b"` does not end the tag.
        # An unclosed comment or raw-text element runs to the end of the page,
        # as in a browser; without that branch every further `<!--` or
        # `<style>` rescanned the rest of it. Any other tag is matched whole,
        # last, so a `<!--` or `<style>` inside its attributes opens nothing.
        # A self-closed one (`<title/>` in an inline SVG) has no body. `<!x>`
        # and `<?x>` are comments too, up to their first `>`. A tag that never
        # ends takes the rest of the page with it, for the same reason.
        HTML_RE = /<!--(?:-?>|[\s\S]*?(?:--!?>|\z))|<[!?][^>]*+(?:>|\z)|<(script|style|textarea|title|iframe|xmp|noembed|noframes)(?=[\s\/>])(#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES})>(?:(?<=[\s"']\/>|script\/>|style\/>|title\/>)|([\s\S]*?)(?:<\/\1(?=[\s\/>])[^>]*+>|\z))|<(link|img|source|video|audio)(?=[\s\/>])(#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES})>|<\/?[a-z][^\s\/>]*+#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}(?:>|\z)/i
        LINK_RE = /<link(?=[\s\/>])#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}>/i
        # One attribute: what separates it from the last one in $1, name in $2,
        # value in $3, $4 or $5.
        ATTR_RE = /([\s\/]*+)(=?[^\s\/>=]++)(?:\s*+=\s*+(?:"([^"]*+)"|'([^']*+)'|([^\s"'>][^\s>]*+)))?+/

        # `name` as CSS reads it, each letter also as an escape (`\\75rl`).
        private def self.css_name(name : String) : String
          name.chars.join do |char|
            hex = {char.downcase, char.upcase}.map(&.ord.to_s(16)).join('|')
            plain = Regex.escape(char.to_s)
            "(?:#{plain}|\\\\0{0,4}(?:#{hex})(?:\\r\\n|\\s)?+#{"|\\\\#{plain}" unless char.to_i?(16)})"
          end
        end

        CSS_STRING  = %q("(?:[^"\\\n\r\f]++|\\[\s\S])*+"|'(?:[^'\\\n\r\f]++|\\[\s\S])*+')
        CSS_COMMENT = %q(\/\*[\s\S]*?(?:\*\/|\z))
        CSS_URL     = "(?:#{css_name("url")}|#{css_name("src")}(?=\\(\\s*+[\"']))"
        # The value of `url(`: quoted in the first two groups, else in the third.
        CSS_URL_VALUE = %q(\(\s*+(?:"((?:[^"\\]++|\\[\s\S])*+)"|'((?:[^'\\]++|\\[\s\S])*+)'|((?:[^()"'\s\\]++|\\[^\n\r\f])*+))\s*+\))
        # The arguments of `image-set(`, with parentheses up to four deep.
        CSS_ARGUMENT  = "[^()\"'\\\\]++|\\\\[\\s\\S]|#{CSS_STRING}|[\"']"
        CSS_ARGUMENTS = (1..4).reduce(CSS_ARGUMENT) { |inner, _| "#{CSS_ARGUMENT}|\\((?:#{inner})*+\\)" }
        # Fetched CSS is a third party's: every repetition is possessive, an
        # unquoted `url(` stops at `(` (invalid there anyway) and an unclosed
        # comment runs to the end, so no input makes the scan backtrack. Any
        # other string is matched whole, last (an unclosed one ends with its
        # line), so a `/*` in `content: "/*"` opens nothing. Nor does an
        # escaped quote (`.content-\[\'\'\]`) or one in an unquoted `url(`,
        # which runs to its `)`. `@namespace` names a vocabulary, not a file.
        CSS_RE = Regex.new(
          "#{CSS_COMMENT}" \
          "|@#{css_name("namespace")}(?:[^;{}\"']++|#{CSS_STRING})*+" \
          "|((?:-webkit-)?#{css_name("image-set")}\\((?:#{CSS_ARGUMENTS})*+\\))" \
          "|#{CSS_URL}#{CSS_URL_VALUE}" \
          "|#{CSS_URL}\\(\\s*+(?![\"'])(?:[^)\\\\]++|\\\\[\\s\\S])*+(?:\\)|\\z)" \
          "|@#{css_name("import")}(?:\\s++|#{CSS_COMMENT})*+(?:\"((?:[^\"\\\\]++|\\\\[\\s\\S])*+)\"|'((?:[^'\\\\]++|\\\\[\\s\\S])*+)')" \
          "|\\\\[\\s\\S]|#{CSS_STRING}|\"(?:[^\"\\\\\\n\\r\\f]++|\\\\[\\s\\S])*+|'(?:[^'\\\\\\n\\r\\f]++|\\\\[\\s\\S])*+",
          Regex::Options::IGNORE_CASE)
        CSS_ESCAPE_RE = /\\(?:([0-9a-f]{1,6})(?:\r\n|\s)?|\r?\n|(\P{Cc}))/i
        # A reference inside `image-set(...)`: `url(...)` or a bare string.
        # A `type("image/avif")` argument is a MIME type, matched first so
        # it passes through untouched.
        IMAGE_SET_REF_RE = Regex.new(
          "type\\(\\s*+(?:\"[^\"]*+\"|'[^']*+')\\s*+\\)" \
          "|#{CSS_URL}#{CSS_URL_VALUE}|\"((?:[^\"\\\\]++|\\\\[\\s\\S])*+)\"|'((?:[^'\\\\]++|\\\\[\\s\\S])*+)'",
          Regex::Options::IGNORE_CASE)

        URL_ATTRS = {
          "link"   => %w[href],
          "script" => %w[src],
          "img"    => %w[src srcset],
          "source" => %w[src srcset],
          "video"  => %w[src poster],
          "audio"  => %w[src],
        }

        # A hop `vet_hop` refused: policy, not a flaky network, so it is
        # never remembered as a failure.
        class Refused < RemoteFetch::FetchError
        end

        # url => when it last failed, and why.
        @@failures = {} of String => {Time::Instant, String}
        @@failures_mutex = Mutex.new

        # True for an address a build must never fetch from on a third
        # party's say-so: loopback, private (RFC 1918, ULA), link-local,
        # CGNAT, benchmarking ranges, unspecified, multicast/reserved,
        # IPv4-mapped forms, and transition addresses that embed one of those.
        def self.internal_address?(ip : Socket::IPAddress) : Bool
          address = ip.address
          if address.starts_with?("::ffff:") && (v4 = address.lchop("::ffff:")).includes?('.')
            return internal_address?(Socket::IPAddress.new(v4, 0))
          end
          return true if embedded_internal?(address)
          return true if ip.loopback? || ip.private? || ip.link_local? || ip.unspecified?
          if ip.family.inet?
            a, b = address.split('.').first(2).map(&.to_i)
            a == 0 || (a == 100 && 64 <= b <= 127) || (a == 192 && b == 0 && address.split('.')[2] == "0") || (a == 198 && 18 <= b <= 19) || a >= 224
          else
            # Multicast ff00::/8, deprecated site-local fec0::/10, benchmarking 2001:2::/48.
            address.downcase.matches?(/\A(?:ff[0-9a-f]{2}|fe[c-f][0-9a-f]):|\A2001:2:(?:0:|:)/)
          end
        end

        # Crystal's `IPAddress#address` is canonical and has no dotted quad
        # except for IPv4-mapped form, which `internal_address?` unwraps first.
        # An embedding is internal when the IPv4 it names is internal. Local-use
        # NAT64 is internal as a prefix: it is not routed on the public internet.
        private def self.embedded_internal?(address : String) : Bool
          return false unless hextets = ipv6_hextets(address)
          # RFC 8215. The whole /48 is for a local NAT64, like RFC 1918.
          return true if hextets[0] == 0x64 && hextets[1] == 0xff9b && hextets[2] == 1
          ipv4s = [] of String
          # 6to4 (RFC 3056): 2002:{ipv4}::/16.
          ipv4s << ipv4_octets(hextets[1], hextets[2]) if hextets[0] == 0x2002
          # Deprecated IPv4-compatible ::/96. Mapped ::ffff:0:0/96 is not this:
          # its sixth hextet is 0xffff, and Crystal prints that form with a dotted tail.
          ipv4s << ipv4_octets(hextets[6], hextets[7]) if hextets[0, 6].all?(&.zero?)
          # IPv4-translated ::ffff:0:0:0/96 (RFC 2765), which a SIIT gateway
          # turns back into the IPv4 it ends with.
          ipv4s << ipv4_octets(hextets[6], hextets[7]) if hextets[0, 4].all?(&.zero?) && hextets[4] == 0xffff && hextets[5].zero?
          # Well-known NAT64 (RFC 6052) 64:ff9b::/96. `64:ff9b::` is 0.0.0.0;
          # the old parser skipped that empty tail.
          if hextets[0] == 0x64 && hextets[1] == 0xff9b && hextets[2, 4].all?(&.zero?)
            ipv4s << ipv4_octets(hextets[6], hextets[7])
          end
          # Teredo (RFC 4380): server is hextets 2-3; client is 6-7 XOR 0xffff.
          # Either side being internal is enough — the relay still reaches it.
          if hextets[0] == 0x2001 && hextets[1] == 0
            ipv4s << ipv4_octets(hextets[2], hextets[3])
            ipv4s << ipv4_octets(hextets[6] ^ 0xffff, hextets[7] ^ 0xffff)
          end
          ipv4s.any? { |v4| internal_address?(Socket::IPAddress.new(v4, 0)) }
        end

        private def self.ipv6_hextets(address : String) : Array(Int32)?
          return if address.includes?('.') || address.includes?(":::")
          text = address.downcase
          if text.includes?("::")
            return if text.scan("::").size > 1
            left, right = text.split("::", 2)
            left_parts = left.empty? ? [] of String : left.split(':')
            right_parts = right.empty? ? [] of String : right.split(':')
            missing = 8 - left_parts.size - right_parts.size
            return if missing < 0
            parts = left_parts + Array.new(missing, "0") + right_parts
          else
            parts = text.split(':')
            return unless parts.size == 8
          end
          return unless parts.size == 8 && parts.all?(&.matches?(/\A[0-9a-f]{1,4}\z/))
          parts.map(&.to_i(16))
        end

        private def self.ipv4_octets(hi : Int32, lo : Int32) : String
          "#{hi >> 8}.#{hi & 0xff}.#{lo >> 8}.#{lo & 0xff}"
        end

        @site_origins : Set(String)
        @scheme : String
        @base_path : String
        @output_root : String
        @sri_root : String?
        @memo = {} of String => Localized?
        @warned = Set(String).new
        # Hosts something was downloaded from: their preconnect hints go.
        @localized_hosts = Set(String).new
        # URLs whose download failed this build (not refused), or brought
        # other bytes than the tag's `integrity` promises: see `Pass`.
        @network_failed = Set(String).new
        @index : Hash(String, IndexEntry)
        # One lock around the memo, the fetch and the index, so concurrent
        # render fibers never fetch the same URL twice; fetches serialize.
        # Reentrant because a stylesheet localizes its own references while
        # holding it. Per-URL locks would deadlock on an import cycle reached
        # from two pages at once.
        @mutex = Mutex.new(:reentrant)

        # `output_dir` is the build output root; `sri_root` is it again when
        # `[assets] sri` is on (nil otherwise).
        def initialize(config : Models::Config, output_dir : String, @sri_root : String? = nil,
                       @cache_dir : String = CACHE_DIR, @now : Time = Time.utc,
                       @max_bytes : Int64 = MAX_BYTES, @deadline : Time::Span = FETCH_DEADLINE)
          @privacy = config.privacy
          @base_path = config.base_path
          @output_root = File.join(output_dir, @privacy.output_dir)
          # The configured origin AND a `--base-url` override (serve's
          # localhost): a URL on either is the site's own.
          configured = config.raw["base_url"]?.try(&.as_s?) || config.base_url
          @site_origins = {config.base_url, configured}.compact_map { |u| origin_of(u) }.to_set
          # A protocol-relative `//host/x` loads over the page's scheme: the
          # CONFIGURED one, so serve (http://localhost) and build share cache
          # entries.
          @scheme = (URI.parse(configured).scheme rescue nil).try(&.downcase).presence || "https"
          @index = read_index
        end

        # Rewrite every localizable reference in `html`. Returns the new HTML,
        # the output files those references now point at, and whether a
        # reference stayed external because a download failed.
        def rewrite_html(html : String) : {String, Array(String), Bool}
          pass = Pass.new
          return {html, pass.files, false} unless html.includes?("//") || html.includes?('&') || html.includes?('\\')
          collect_promises(html, pass.promises) if html.includes?("ntegrity") || html.includes?("NTEGRITY")
          result = html.gsub(HTML_RE) do |match, m|
            if script_attrs = m[2]?
              next match unless m[1].downcase == "script"
              open_tag = "<#{m[1]}#{script_attrs}>"
              rewritten = rewrite_tag("script", script_attrs, pass)
              rewritten ? "<#{m[1]}#{rewritten}>#{match[open_tag.size..]}" : match
            elsif tag_attrs = m[5]?
              rewritten = rewrite_tag(m[4].downcase, tag_attrs, pass)
              rewritten ? "<#{m[4]}#{rewritten}>" : match
            else
              match # a comment, or a tag that loads nothing
            end
          end
          result = drop_connection_hints(result) if result.includes?("preconnect") || result.includes?("dns-prefetch")
          {result, pass.files.uniq, pass.incomplete}
        end

        private def collect_promises(html : String, promises : Hash(String, String)) : Nil
          html.scan(HTML_RE) do |m|
            next unless attrs = m[1]?.try(&.downcase) == "script" ? m[2]? : m[5]?
            parsed = parse_attrs(attrs)
            next unless integrity = parsed["integrity"]?.presence
            next unless url = absolute_url((parsed["src"]? || parsed["href"]? || "").strip)
            promises[url] ||= integrity
          end
        end

        # Localize one absolute (or protocol-relative) URL if the filters
        # allow it. Nil = keep the external URL (filtered out, refused, or a
        # failed fetch under `warn-and-keep`).
        # `integrity` is the author's promise about the file: a download that
        # breaks it is not published.
        def localize(url : String, kind : Kind = Kind::Preload, pass : Pass? = nil, integrity : String? = nil) : Localized?
          absolute = absolute_url(url)
          return unless absolute && included?(absolute)
          return if SELF_LOCATING.any? { |prefix| absolute.starts_with?(prefix) }
          integrity ||= pass.try(&.promises[absolute]?)
          localized = localize_absolute(absolute, kind, 0, [] of String, integrity)
          pass.incomplete = true if pass && localized.nil? && network_failed?(absolute)
          localized
        end

        # Every output file this instance has published — the serve prune
        # keeps them (an incremental pass re-claims nothing).
        def published_files : Array(String)
          @mutex.synchronize { @memo.values.compact.flat_map(&.files).uniq! }
        end

        # `<link rel=preconnect|dns-prefetch>` to a host whose assets are now
        # served locally would still open a connection to it from every
        # visitor's browser.
        private def drop_connection_hints(html : String) : String
          html.gsub(LINK_RE) do |tag|
            attrs = parse_attrs(tag.lchop("<link").rchop(">"))
            rel = attrs["rel"]?.try(&.downcase.split) || [] of String
            next tag unless rel.any?(&.in?("preconnect", "dns-prefetch"))
            next tag unless (href = attrs["href"]?) && (absolute = absolute_url(href.strip))
            host = host_of(absolute)
            localized = host && @mutex.synchronize { @localized_hosts.includes?(host) }
            localized ? "" : tag
          end
        end

        # The rewritten attribute string, or nil when nothing changed.
        private def rewrite_tag(tag : String, attrs : String, pass : Pass) : String?
          targets = URL_ATTRS[tag]
          parsed = parse_attrs(attrs)
          link_kind = nil
          if tag == "link"
            rel = parsed["rel"]?.try(&.downcase.split) || [] of String
            link_kind = if rel.includes?("stylesheet")
                          Kind::Style
                        elsif rel.includes?("modulepreload")
                          Kind::Script
                        elsif rel.includes?("preload")
                          preload_kind(parsed["as"]?)
                        end
            return unless link_kind
          end

          integrity = parsed["integrity"]? if tag.in?("link", "script")
          localized = [] of Localized
          changed = attrs.gsub(ATTR_RE) do |full, m|
            name = m[2].downcase
            raw = m[3]? || m[4]? || m[5]?
            next full unless raw && targets.includes?(name)
            kind = link_kind || attr_kind(tag, name)
            value = HTML.unescape(raw)
            new_value = name == "srcset" ? rewrite_srcset(value, kind, localized, pass) : localize_one(value, kind, localized, pass, integrity)
            next full unless new_value
            space = m[1].ends_with?('/') ? m[1] : "#{m[1].rchop} "
            %(#{space}#{m[2]}="#{HTML.escape(new_value)}")
          end
          return if localized.empty?
          localized.each { |l| pass.add(l) }
          return changed unless tag.in?("link", "script")

          local = localized.first
          if sri_root = @sri_root
            # Hwaro's own value over the bytes it serves.
            relative = "/#{@privacy.output_dir}/#{File.basename(local.path)}"
            changed = append_attrs(without_integrity(changed), Models.integrity_attr(sri_root, relative))
          elsif integrity && (local.rewritten || integrity_tokens(integrity).empty?)
            # The hash describes the stylesheet before its references changed.
            changed = without_integrity(changed)
          end
          changed
        end

        private def without_integrity(attrs : String) : String
          attrs.gsub(ATTR_RE) do |full, m|
            next full unless m[2].downcase.in?("integrity", "crossorigin")
            # `integrity="…"async` may follow an unquoted value.
            following = attrs.byte_at?(m.byte_end).try(&.unsafe_chr)
            following.nil? || following.ascii_whitespace? || following == '/' ? "" : " "
          end
        end

        private def attr_kind(tag : String, attr : String) : Kind
          case tag
          when "script" then Kind::Script
          when "img"    then Kind::Image
          when "source" then Kind::Source
          else               attr == "poster" ? Kind::Image : Kind::Media
          end
        end

        private def preload_kind(as_value : String?) : Kind
          case as_value.try(&.downcase)
          when "style"          then Kind::Style
          when "script"         then Kind::Script
          when "image"          then Kind::Image
          when "audio", "video" then Kind::Media
          else                       Kind::Preload
          end
        end

        private def append_attrs(attrs : String, extra : String) : String
          stripped = attrs.rstrip
          if stripped.ends_with?('/')
            "#{stripped.rchop.rstrip}#{extra} /"
          else
            "#{attrs.rstrip}#{extra}"
          end
        end

        private def parse_attrs(attrs : String) : Hash(String, String)
          parsed = {} of String => String
          attrs.scan(ATTR_RE) do |m|
            parsed[m[2].downcase] ||= HTML.unescape(m[3]? || m[4]? || m[5]? || "")
          end
          parsed
        end

        private def localize_one(value : String, kind : Kind, localized : Array(Localized), pass : Pass, integrity : String? = nil) : String?
          return unless l = localize(value.strip, kind, pass, integrity)
          localized << l
          l.url
        end

        # WHATWG srcset candidates: a URL is a run of non-whitespace (trailing
        # commas end it), its descriptors run to the next comma outside
        # parentheses. Only the URL spans are replaced, so the rest of the
        # attribute keeps its exact spelling.
        private def rewrite_srcset(value : String, kind : Kind, localized : Array(Localized), pass : Pass) : String?
          # Preserve reverse fetch and diagnostic order, then copy spans once.
          replacements = [] of {Int32, Int32, String}
          Utils::TextUtils.srcset_byte_spans(value).reverse_each do |(start, stop)|
            next unless local = localize_one(value.byte_slice(start...stop), kind, localized, pass)
            replacements << {start, stop, local}
          end
          return if replacements.empty?
          String.build(value.bytesize) do |io|
            copied = 0
            replacements.reverse_each do |(start, stop, local)|
              io.write(value.to_slice[copied...start])
              io << local
              copied = stop
            end
            io.write(value.to_slice[copied..])
          end
        end

        private def localize_absolute(url : String, kind : Kind, depth : Int32, chain : Array(String), integrity : String? = nil) : Localized?
          key = "#{kind}\t#{url}\t#{integrity}"
          @mutex.synchronize do
            return @memo[key] if @memo.has_key?(key)
            @memo[key] = localize_uncached(url, kind, depth, chain, integrity)
          end
        end

        private def localize_uncached(url : String, kind : Kind, depth : Int32, chain : Array(String), integrity : String?) : Localized?
          return unless fetched = obtain(url)
          # A copy from an earlier build may only predate the hash.
          if breaks_promise?(integrity, fetched[0]) && @index[url]?.try { |entry| entry.fetched_at < @now.to_unix }
            return unless fetched = obtain(url, refresh: true)
          end
          body, content_type, final_url = fetched
          return reject_tampered(url) if breaks_promise?(integrity, body)
          unless ext = extension_for(kind, url, content_type)
            warn_once("type:#{url}", "[privacy] #{RemoteFetch.sanitized_url(url)}: #{media_type(content_type) || "an unknown type"} is not a file type Hwaro publishes for this reference — keeping the external URL.")
            return
          end
          if ext == ".svg"
            trusted = host_of(final_url).try { |host| @privacy.allow_svg.includes?(host) } || false
            unless trusted
              warn_once("svg:#{url}", "[privacy] #{RemoteFetch.sanitized_url(url)}: SVG requires its final host in [privacy] allow_svg before it can be published on your site — keeping the external URL.")
              return
            end
          end
          pass = Pass.new
          downloaded = body
          begin
            body = rewrite_css(body, final_url, depth + 1, chain + [url], pass) if ext == ".css"
          rescue ex : Regex::Error
            # PCRE2 gave up on this stylesheet (a match or stack limit).
            warn_once("css:#{url}", "[privacy] #{RemoteFetch.sanitized_url(url)}: could not scan the stylesheet for references (#{ex.message}) — keeping the external URL.")
            return
          end
          name = published_name(url, ext, body)
          path = File.join(@output_root, name)
          unless File.info?(path).try(&.size) == body.bytesize
            Utils::FileSafe.mkdir_p(@output_root)
            Utils::FileSafe.atomic_write(path, body)
          end
          host_of(url).try { |h| @localized_hosts << h }
          Localized.new(public_url(name), path, [path] + pass.files, url, pass.incomplete, body != downloaded)
        end

        # The browser refuses this file under the tag's own `integrity`, and it
        # may be an attacker's: like a failed download, it stays external and
        # the next build tries again.
        private def reject_tampered(url : String) : Nil
          shown = RemoteFetch.sanitized_url(url)
          if @privacy.on_error == "fail"
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "[privacy] #{shown}: the downloaded bytes do not match the tag's integrity attribute",
              hint: "Check that the file is the one you expect and correct the hash, or set [privacy] on_error = \"warn-and-keep\" to leave the URL external.",
            )
          end
          warn_once("integrity:#{url}", "[privacy] #{shown}: the downloaded bytes do not match the tag's integrity attribute — keeping the external URL. Check that the file is the one you expect.")
          @network_failed << url
          nil
        end

        # The extension to publish under: the Content-Type's, else the URL
        # path's, and only from the allowlist for `kind`. Nil = not a type
        # this reference may publish (an `<img>` answered with HTML).
        private def extension_for(kind : Kind, url : String, content_type : String?) : String?
          allowed = ALLOWED[kind]
          if ext = allowed[media_type(content_type)]?
            return ext
          end
          # A response that says it is markup or data is not the file its URL
          # names (a CDN's soft-404 or challenge page); generic and legacy
          # types still fall back to the URL path.
          return if NOT_A_FILE.includes?(media_type(content_type))
          ext = File.extname(URI.decode(url_path(url)).scrub).downcase
          ext = EXTENSION_ALIASES[ext]? || ext
          allowed.values.includes?(ext) ? ext : nil
        end

        # References inside a downloaded stylesheet resolve against the URL it
        # was served from. Every external one is localized (the `include`
        # filter picks pages' references; what a localized stylesheet needs
        # comes with it), except excluded hosts. A reference that stays
        # remote is written back absolute, so it still resolves from here.
        private def rewrite_css(css : String, base : String, depth : Int32, chain : Array(String), pass : Pass) : String
          css = css.scrub unless css.valid_encoding?
          return css unless base_uri = parse_uri?(base)
          css.gsub(CSS_RE) do |match, m|
            next match if match.starts_with?("/*")
            if image_set = m[1]?
              next image_set.gsub(IMAGE_SET_REF_RE) do |ref_match, r|
                next ref_match if ref_match.starts_with?("type")
                raw = r[1]? || r[2]? || r[3]? || r[4]? || r[5]? || ""
                next ref_match unless target = css_ref(raw, base_uri, depth, chain, pass)
                ref_match.ends_with?(')') ? %(url(#{css_quote(target)})) : css_quote(target)
              end
            end
            raw = m[2]? || m[3]? || m[4]? || m[5]? || m[6]? || ""
            next match unless target = css_ref(raw, base_uri, depth, chain, pass)
            match.starts_with?("@") ? "@import #{css_quote(target)}" : "url(#{css_quote(target)})"
          end
        end

        private def css_quote(text : String) : String
          %("#{text.gsub(/["\\\n\r\f]/) { |char| "\\#{char[0].ord.to_s(16)} " }}")
        end

        private def css_unescape(text : String) : String
          return text unless text.includes?('\\')
          text.gsub(CSS_ESCAPE_RE) do |_, m|
            next m[2]? || "" unless hex = m[1]?
            code = hex.to_i(16)
            code == 0 || 0xD800 <= code <= 0xDFFF || code > Char::MAX_CODEPOINT ? Char::REPLACEMENT : code.chr
          end
        end

        # What one stylesheet reference becomes: the local sibling filename,
        # or the absolute remote URL. Nil = leave it as written.
        private def css_ref(raw : String, base_uri : URI, depth : Int32, chain : Array(String), pass : Pass) : String?
          ref = css_unescape(raw).strip
          return if ref.empty? || ref.starts_with?('#') || ref.downcase.starts_with?("data:")
          fragment = ""
          if hash = ref.index('#')
            fragment = ref[hash..]
            ref = ref[0, hash]
          end
          resolved = begin
            base_uri.resolve(ref).to_s
          rescue URI::Error | OverflowError
            return
          end
          return unless resolved.downcase.matches?(/\Ahttps?:\/\//)
          target = if depth <= MAX_DEPTH && !chain.includes?(resolved) && !excluded?(resolved) && !site_url?(resolved)
                     if l = localize_absolute(resolved, Kind::CssRef, depth, chain)
                       pass.add(l)
                       File.basename(l.path)
                     else
                       pass.incomplete = true if network_failed?(resolved)
                       nil
                     end
                   end
          (target || resolved) + fragment
        end

        # The body, Content-Type and final URL for `url`: a fresh cache entry,
        # else the network, else (with a warning) a stale entry. Nil when
        # nothing is available under `warn-and-keep`; raises under `fail`.
        # `refresh` asks the network even when the cache entry is fresh.
        private def obtain(url : String, refresh : Bool = false) : {String, String?, String}?
          entry = @index[url]?
          cached = entry.try { |e| read_blob(e.file) }
          # A literal address `vet_hop` would refuse must not come back from
          # the cache. The entry can outlive the check that first allowed it.
          refused = false
          if entry && cached
            refused = refused_literal_url?(url) || refused_literal_url?(entry.final_url)
          end
          if entry && cached && !refused && !refresh && Time.unix(entry.fetched_at) <= @now && @now - Time.unix(entry.fetched_at) < @privacy.cache_ttl
            return {cached, entry.content_type, entry.final_url}
          end

          if (failed = @@failures_mutex.synchronize { @@failures[url]? }) && Time.instant - failed[0] < RETRY_AFTER
            reason = "#{failed[1]} (not retried for #{RETRY_AFTER.total_minutes.to_i} minutes)"
          end
          reason ||= begin
            body, content_type, final_url = RemoteFetch.fetch(url, {} of String => String, @max_bytes, @deadline, USER_AGENT,
              ->(hop : URI) { vet_hop(hop) })
            store(url, body, content_type, final_url)
            Logger.debug "[privacy] fetched #{RemoteFetch.sanitized_url(url)} (#{body.bytesize} bytes)"
            return {body, content_type, final_url}
          rescue ex : RemoteFetch::FetchError | Socket::Error | IO::Error | OpenSSL::SSL::Error | URI::Error | Compress::Gzip::Error | Compress::Deflate::Error | ArgumentError
            message = ex.message || ex.class.name
            @@failures_mutex.synchronize { @@failures[url] = {Time.instant, message} } unless ex.is_a?(Refused)
            message
          end

          if entry && cached && !refused
            Logger.warn "[privacy] #{RemoteFetch.sanitized_url(url)}: #{reason} — using the cached copy from #{Time.unix(entry.fetched_at)}."
            return {cached, entry.content_type, entry.final_url}
          end
          if @privacy.on_error == "fail"
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "[privacy] could not download #{RemoteFetch.sanitized_url(url)}: #{reason}",
              hint: "Check the URL and your network, add the host to [privacy] exclude, or set [privacy] on_error = \"warn-and-keep\" to leave it external.",
            )
          end
          warn_once(url, "[privacy] could not download #{RemoteFetch.sanitized_url(url)}: #{reason} — keeping the external URL (on_error = \"warn-and-keep\").")
          # Refusals never enter the failure table, so this is a network one.
          @network_failed << url if @@failures_mutex.synchronize { @@failures.has_key?(url) }
          nil
        end

        private def network_failed?(url : String) : Bool
          @mutex.synchronize { @network_failed.includes?(url) }
        end

        # True when `url`'s host is a literal IP `vet_hop` would refuse.
        # Hosts named in `include` stay cacheable: the operator allowed them.
        # Compared the same way as `vet_hop` (brackets stripped).
        private def refused_literal_url?(url : String) : Bool
          uri = parse_uri?(url)
          return false unless uri
          host = uri.host.to_s.downcase.lchop('[').rchop(']')
          return false if host.empty? || @privacy.include.includes?(host)
          # `IPAddress` rejects a zone on anything but link-local, but
          # `Addrinfo` (what `vet_hop` uses) still returns the address.
          literal = host
          if cut = literal.index('%')
            literal = literal[0, cut]
          end
          ip = Socket::IPAddress.new(literal, 0) rescue return false
          Privacy.internal_address?(ip)
        end

        # Every hop of every privacy fetch: refuse a host that resolves to an
        # internal address (a redirect or a stylesheet must not make the
        # build read the machine's own network and publish it), and pin the
        # connection to the address vetted here. A host listed in `include`
        # is trusted as is (intranet CDNs, local fixtures).
        private def vet_hop(uri : URI) : Array(String)?
          host = uri.host.to_s.downcase.lchop('[').rchop(']')
          return if @privacy.include.includes?(host)
          port = uri.port || (uri.scheme.try(&.downcase) == "https" ? 443 : 80)
          addresses = Socket::Addrinfo.tcp(host, port, timeout: RemoteFetch::CONNECT_TIMEOUT).map(&.ip_address)
          raise RemoteFetch::FetchError.new("#{host} did not resolve") if addresses.empty?
          if internal = addresses.find { |ip| Privacy.internal_address?(ip) }
            raise Refused.new("refused: #{host} resolves to the non-public address #{internal.address} (list the host in [privacy] include to allow it)")
          end
          addresses.map(&.address).uniq!
        end

        private def media_type(content_type : String?) : String?
          content_type.try(&.split(';', 2).first.strip.downcase)
        end

        private def url_path(url : String) : String
          parse_uri?(url).try(&.path) || ""
        end

        # `<sha256-12>-<name><ext>`: the name comes from the URL path, reduced
        # to a safe character set; `ext` from `extension_for`.
        private def published_name(url : String, ext : String, body : String) : String
          base = File.basename(Utils::PathUtils.sanitize_path(URI.decode(url_path(url)).scrub))
          stem = base.chomp(File.extname(base))
          stem = stem.gsub(/[^A-Za-z0-9._-]/, "-").strip("-.")[0, 48]
          stem = "file" if stem.empty?
          "#{Digest::SHA256.hexdigest(body)[0, 12]}-#{stem}#{ext}"
        end

        private def public_url(name : String) : String
          "#{@base_path}/#{@privacy.output_dir}/#{name}"
        end

        # `integrity` holds space-separated `<alg>-<base64>` tokens. Like a
        # browser, only the tokens of the strongest algorithm count, and any
        # one of those matching keeps the attribute valid.
        private def integrity_matches?(integrity : String, bytes : String) : Bool
          tokens = integrity_tokens(integrity)
          return false unless strongest = tokens.max_of?(&.first)
          actual = Base64.strict_encode(OpenSSL::Digest.new(strongest.upcase).update(bytes).final)
          tokens.any? { |alg, expected| alg == strongest && expected == actual }
        end

        # True when the author's hash names other bytes than these.
        private def breaks_promise?(integrity : String?, bytes : String) : Bool
          return false if integrity.nil? || integrity_tokens(integrity).empty? # nothing was promised
          !integrity_matches?(integrity, bytes)
        end

        # `{algorithm, base64 digest}` of each token a browser would check. It
        # takes the URL-safe alphabet too.
        private def integrity_tokens(integrity : String) : Array({String, String})
          integrity.split.compact_map do |token|
            alg, _, expected = token.partition('-')
            {alg.downcase, expected.split('?').first.tr("-_", "+/")} if alg.downcase.in?("sha256", "sha384", "sha512")
          end
        end

        private def absolute_url(url : String) : String?
          url = "#{@scheme}:#{url}" if url.starts_with?("//")
          url.downcase.matches?(/\Ahttps?:\/\//) ? url.split('#', 2).first : nil
        end

        private def included?(url : String) : Bool
          return false unless host = host_of(url)
          return false if site_url?(url) || @privacy.exclude.includes?(host)
          @privacy.include.empty? || @privacy.include.includes?(host)
        end

        private def excluded?(url : String) : Bool
          host_of(url).try { |h| @privacy.exclude.includes?(h) } || false
        end

        # Same origin as the site: host AND effective port, so another port
        # on `localhost` is a different site.
        private def site_url?(url : String) : Bool
          origin_of(url).try { |o| @site_origins.includes?(o) } || false
        end

        private def origin_of(url : String) : String?
          return unless uri = parse_uri?(url)
          return unless host = uri.host.try(&.downcase).presence
          "#{host}:#{uri.port || (uri.scheme.try(&.downcase) == "https" ? 443 : 80)}"
        end

        private def host_of(url : String) : String?
          parse_uri?(url).try(&.host.try(&.downcase).presence)
        end

        # `URI.parse` raises `OverflowError`, not `URI::Error`, for a port
        # beyond Int32 — third-party input must not abort the build.
        private def parse_uri?(url : String) : URI?
          URI.parse(url)
        rescue URI::Error | OverflowError
          nil
        end

        private def warn_once(key : String, message : String) : Nil
          Logger.warn message if @mutex.synchronize { @warned.add?(key) }
        end

        private def index_path : String
          File.join(@cache_dir, INDEX_FILE)
        end

        private def read_index : Hash(String, IndexEntry)
          return {} of String => IndexEntry unless Utils::HwaroDir.state_file?(index_path)
          # `Time.unix` raises past year 9999; a hand-edited or corrupt
          # `fetched_at` is just a stale entry, not a render failure.
          Hash(String, IndexEntry).from_json(File.read(index_path))
            .select! { |_, entry| (0_i64..253_402_300_799_i64).includes?(entry.fetched_at) }
        rescue JSON::ParseException | JSON::SerializableError | IO::Error
          {} of String => IndexEntry
        end

        private def read_blob(file : String) : String?
          path = File.join(@cache_dir, File.basename(file))
          Utils::HwaroDir.state_file?(path) ? File.read(path) : nil
        rescue IO::Error
          nil
        end

        # Best-effort, like the remote-data cache: a failed write costs a
        # refetch next build, never this build.
        private def store(url : String, body : String, content_type : String?, final_url : String) : Nil
          sha = Digest::SHA256.hexdigest(body)
          Utils::FileSafe.mkdir_p(@cache_dir)
          Utils::HwaroDir.ensure_self_ignore(File.dirname(@cache_dir))
          Utils::FileSafe.atomic_write(File.join(@cache_dir, sha), body)
          @index[url] = IndexEntry.new(sha, @now.to_unix, content_type, sha, final_url)
          Utils::FileSafe.atomic_write(index_path, @index.to_pretty_json)
        rescue ex
          Logger.warn "[privacy] could not write the download cache under #{@cache_dir}/: #{ex.message}"
        end
      end
    end
  end
end
