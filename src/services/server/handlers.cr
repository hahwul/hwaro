# Dev server — HTTP handler chain (index rewrite, 404, no-cache, CORS, charset, headers, base path, lazy OG images).
#
# Split out of server.cr, which keeps the require order, the Server ivars
# and the boot sequence. Parts only define or reopen types: no requires, no
# load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    # Refuses requests whose `Host` is a name the developer did not choose:
    # the DNS-rebinding defence every dev server needs. A page on
    # `attacker.example` can re-point that name at 127.0.0.1 after it loaded;
    # the browser then treats the dev server as same-origin with the page, so
    # CORS and the WebSocket Origin check (which compares Origin to Host, both
    # attacker-chosen) no longer protect unpublished drafts or build errors.
    # The one thing the attacker cannot choose is that the browser's `Host`
    # stays their domain name.
    #
    # Answered: IP literals (a page cannot make a browser send one for a name
    # it controls), `localhost` and `*.localhost`, this machine's hostname,
    # and every name passed in (bind address, base_url host, `--allow-host`,
    # `[serve] allowed_hosts`; a leading `*.` matches a suffix, `*` anything).
    # A request without `Host` comes from a script, not a browser: answered.
    class HostCheckHandler
      include HTTP::Handler

      def initialize(allowed : Array(String))
        @any = false
        @exact = Set(String).new
        @suffixes = [] of String
        hostname = System.hostname.downcase
        [hostname, "#{hostname}.local"].each { |name| @exact << name }
        allowed.each do |entry|
          entry = entry.strip.downcase
          if entry == "*"
            @any = true
          elsif entry.starts_with?("*.")
            @suffixes << entry[1..]
          else
            @exact << HostCheckHandler.hostname_of(entry)
          end
        end
      end

      # The name part of a `Host` value: port, brackets, zone id and trailing
      # dot removed, lowercased.
      def self.hostname_of(value : String) : String
        host = value.strip.downcase
        if host.starts_with?('[')
          host = host[1...(host.index(']') || host.size)]
        elsif host.count(':') == 1
          host = host.split(':', 2).first
        end
        host = host.split('%', 2).first
        host.rchop('.')
      end

      def allowed?(value : String?) : Bool
        return true if @any || value.nil?
        name = HostCheckHandler.hostname_of(value)
        return true if name == "localhost" || name.ends_with?(".localhost") || @exact.includes?(name)
        return true if @suffixes.any? { |suffix| name.ends_with?(suffix) }
        begin
          Socket::IPAddress.new(name, 0)
          true
        rescue Socket::Error
          false
        end
      end

      def call(context)
        if allowed?(context.request.headers["Host"]?)
          call_next(context)
        else
          context.response.status_code = 403
          context.response.content_type = "text/plain; charset=utf-8"
          context.response.print "403 Forbidden: unrecognized Host header. If this is your own hostname, restart `hwaro serve` with --allow-host <name>.\n"
        end
      end
    end

    class IndexRewriteHandler
      include HTTP::Handler

      def initialize(@public_dir : String)
      end

      def call(context)
        path = context.request.path

        # Canonicalise BEFORE the `/` → `/index.html` rewrite below.
        # `HTTP::StaticFileHandler` answers a non-canonical path (`//posts/`,
        # `/posts//`, `/./posts/`) with its own canonicalising redirect, but by
        # then the rewrite is part of `request.path` — so `//posts/` was
        # answered with `Location: /posts/index.html`, a URL the site never
        # links to and that a static host does not produce. (`//` is a routine
        # artifact of `{{ base_url }}/…` concatenation, so this is reachable in
        # ordinary browsing.) `BasePathHandler` already pre-empts the same
        # redirect for mounted requests; this closes the unmounted chain.
        if target = DevPath.canonical_target(path)
          redirect(context, target)
          return
        end

        if path.ends_with?("/")
          context.request.path = path + "index.html"
          begin
            call_next(context)
          ensure
            # Put the request back the way it arrived. `HTTP::LogHandler` sits
            # outermost and reads `request.resource` AFTER call_next, so
            # leaving the rewrite in place made `--access-log` report
            # `GET /index.html` for a request to `/` (and
            # `GET /about/index.html` for `/about/`) — an access log that no
            # longer matches what the browser asked for is useless for
            # correlating with the browser's own network panel. BasePathHandler
            # already restores its own strip for exactly this reason; without a
            # mount point nothing was undoing this rewrite.
            context.request.path = path
          end
          return
        end

        # No extname pre-filter here: deciding by extension 404'd every
        # directory with a dot in its last segment (/docs/v1.2, /node.js)
        # because stdlib's StaticFileHandler only appends the trailing
        # slash when directory_listing is on. What's on disk decides.
        #
        # Resolve strictly (see DevPath) to prevent directory traversal and
        # separator smuggling before filesystem access. A nil result is a
        # path we refuse to route; an empty one is the output root itself,
        # which must not produce `Location: //`.
        sanitized = DevPath.safe_relative(path)
        if sanitized.nil? || sanitized.empty?
          call_next(context)
          return
        end
        fs_path = Path[@public_dir, sanitized]

        # Verify resolved path is within public_dir.
        # Only attempt realpath if the path exists on disk; otherwise skip
        # the redirect entirely so non-existent traversal paths cannot
        # bypass the boundary check (realpath returns nil for missing paths).
        public_real = begin
          File.realpath(@public_dir)
        rescue File::Error
          @public_dir
        end
        resolved = if File.exists?(fs_path.to_s)
                     begin
                       File.realpath(fs_path)
                     rescue File::Error
                       nil
                     end
                   end
        if resolved && Hwaro::Utils::PathUtils.within?(resolved, public_real) && Dir.exists?(resolved)
          # Build the Location from the already-resolved path to prevent
          # CRLF injection and path traversal in the redirect target, then
          # re-encode it: resolution decodes, so `/my page` would otherwise
          # emit a raw space (and `/한글` raw UTF-8) into the header, which
          # is not a valid URI reference.
          redirect(context, "/" + DevPath.encode_relative(sanitized) + "/")
          return
        end

        call_next(context)
      end

      # 302, not 301: browsers cache permanent redirects per URL, so a 301
      # would keep redirecting to a section long after a rebuild removed or
      # renamed it (or after a different project reuses the port) until the
      # user clears their browser cache.
      #
      # Keep the query string — /search?q=term must land on /search/?q=term,
      # not an empty-query page. (A request-line query can't contain CR/LF.)
      private def redirect(context, location : String)
        context.response.status_code = 302
        if (query = context.request.query) && !query.empty?
          location = "#{location}?#{query}"
        end
        context.response.headers["Location"] = location
      end
    end

    # Reject unsupported methods before redirects or file handling. OPTIONS
    # is answered by DevCorsHandler and still needs to appear in Allow.
    class MethodCheckHandler
      include HTTP::Handler

      ALLOWED_METHODS = "GET, HEAD, OPTIONS"

      def call(context)
        if context.request.method.in?("GET", "HEAD", "OPTIONS")
          call_next(context)
        else
          context.response.status_code = 405
          context.response.headers["Allow"] = ALLOWED_METHODS
          context.response.content_type = "text/plain; charset=utf-8"
          context.response.print "405 Method Not Allowed"
        end
      end
    end

    # Inject live reload into 404 pages so tabs awaiting generated output
    # refresh when their page is built and can display build errors.
    class NotFoundHandler
      include HTTP::Handler

      def initialize(@public_dir : String, @injector : LiveReloadInjectHandler? = nil)
      end

      def call(context)
        context.response.status_code = 404
        context.response.content_type = "text/html; charset=utf-8"

        revision = @injector.try(&.current_revision)
        path_404 = File.join(@public_dir, "404.html")
        info = File.info?(path_404)
        file_size = info.size if info && info.file?
        fallback = "404 Not Found"
        size = file_size || fallback.bytesize.to_i64
        if injector = @injector
          return injector.respond(context, size, revision) { file_size ? File.read(path_404) : fallback }
        end
        # HEAD must carry the headers of the matching GET but no body. Crystal
        # never suppresses a handler-written body, so printing here desynced
        # every keep-alive client: it read the 404 page as the start of the
        # next response. Set the length explicitly and return.
        if context.request.method == "HEAD"
          context.response.content_length = size
          return
        end
        body = file_size ? File.read(path_404) : fallback
        context.response.content_length = body.bytesize
        context.response.print body
      end
    end

    # Dev responses default to `no-store`. Set the header before call_next
    # so it reaches large responses that flush their headers mid-body.
    # Skipped entirely when the user supplies their own Cache-Control via
    # [serve.headers]/--header.
    class NoCacheHandler
      include HTTP::Handler

      def call(context)
        context.response.headers["Cache-Control"] = "no-store"
        call_next(context)
      end
    end

    # StaticFileHandler's validators use second-resolution timestamps.
    # Sending no-store alone still lets a validator from a previous response
    # match a different version of the file after a quick save.
    class DevStaticFileHandler < HTTP::StaticFileHandler
      def initialize(public_dir : String, @revalidate : Bool, *, @stream_html : Bool = false)
        super(public_dir, directory_listing: false, fallthrough: true)
      end

      # `bytes=a-b`, `bytes=a-` or `bytes=-n`, a few at most, with offsets
      # that fit an Int64. The stdlib reads the file once per listed range
      # (thousands fit in a header) and overflows on `--9223372036854775807`.
      RANGE_RE = /\Abytes=\s*(?:\d{1,18}-\d{0,18}|-\d{1,18})(?:\s*,\s*(?:\d{1,18}-\d{0,18}|-\d{1,18})){0,15}\s*\z/

      # A server may ignore any Range (RFC 9110, section 14.2). HEAD gets no
      # body, so only the one range whose length it reports is honoured.
      def call(context) : Nil
        headers = context.request.headers
        if range = headers["Range"]?
          headers.delete("Range") if !range.matches?(RANGE_RE) || (context.request.method == "HEAD" && range.includes?(','))
        end
        super
      end

      # Without this a HEAD reads the whole file for HeadBodyHandler to drop.
      private def serve_file_full(context : HTTP::Server::Context, file : IO, file_info)
        if context.request.method == "HEAD"
          context.response.status = :ok
          context.response.content_length = file_info.size
          return
        end
        # The stdlib sets Content-Length before copying a complete file.
        # Only bypass buffering when CharsetHandler has no work left.
        if @stream_html && context.response.headers["Content-Type"]? == "text/html; charset=utf-8"
          DevHTTPServer.stream_body(context.response)
        end
        super
      end

      private def add_cache_headers(headers : HTTP::Headers, last_modified : Time) : Nil
        super if @revalidate
      end

      private def cache_request?(context : HTTP::Server::Context, last_modified : Time) : Bool
        return super if @revalidate

        # The wildcard tests for existence, independently of any validator.
        context.request.if_none_match.try(&.includes?("*")) || false
      end
    end

    # Emits `Access-Control-Allow-Origin: *` on every dev-server response so
    # a site loaded via one local hostname can still `fetch()` resources
    # served under another — the canonical example being `localhost:3000`
    # in the address bar while `{{ base_url }}` was baked as
    # `http://127.0.0.1:3000` (the default bind). Same-origin policy treats
    # those as different origins and would otherwise block the fetch.
    #
    # Dev-only: the built output is untouched. Matches what other SSG dev
    # servers do (Zola, Hugo).
    class DevCorsHandler
      include HTTP::Handler

      # Allowed CORS origin hosts: loopback literals plus the host the server
      # was bound to (when it's concrete, not a 0.0.0.0/:: wildcard).
      def initialize(@allowed_hosts : Set(String) = Set{"localhost", "127.0.0.1", "::1"})
      end

      def call(context)
        allowed_origin = allowed_cors_origin(context.request.headers["Origin"]?)
        if allowed_origin
          context.response.headers["Access-Control-Allow-Origin"] = allowed_origin
          context.response.headers["Vary"] = "Origin"
        end

        if context.request.method == "OPTIONS"
          if allowed_origin
            requested_headers = context.request.headers["Access-Control-Request-Headers"]?
            context.response.headers["Access-Control-Allow-Methods"] = "GET, HEAD, OPTIONS"
            context.response.headers["Access-Control-Allow-Headers"] = requested_headers || "*"
            context.response.headers["Access-Control-Max-Age"] = "86400"
          end
          context.response.status_code = 204
          return
        end

        call_next(context)
      end

      # Reflect the request Origin only when its host is a loopback literal or
      # the exact host the dev server was bound to. Returns nil for any other
      # origin so the browser's default same-origin policy applies — an
      # arbitrary website the developer visits can no longer cross-origin read
      # served content (e.g. `--drafts`). This keeps the legitimate
      # localhost-vs-127.0.0.1 fetch() ergonomic while denying internet/LAN
      # origins the blanket `*` previously granted.
      private def allowed_cors_origin(origin : String?) : String?
        return unless origin
        host = begin
          URI.parse(origin).host
        rescue
          nil
        end
        return unless host
        host = host[1..-2] if host.starts_with?('[') && host.ends_with?(']')
        @allowed_hosts.includes?(host) ? origin : nil
      end
    end

    # `HTTP::StaticFileHandler` derives `Content-Type` from the file
    # extension via `MIME.from_extension` and writes it without a
    # charset parameter — so `robots.txt` / `llms.txt` / sitemap and
    # search index responses all advertise no charset, leaving UTF-8
    # bytes (e.g. Korean LLM-instructions) at the mercy of client-side
    # heuristics.
    #
    # The primary fix is `Server.register_utf8_mime_types`, which teaches the
    # MIME table the charset up front so `StaticFileHandler` writes the right
    # value at any response size. This handler stays as the safety net for
    # types we don't enumerate there and for handlers that set a bare
    # text-shaped Content-Type themselves — but note it can only work below
    # the response output buffer (`IO::DEFAULT_BUFFER_SIZE`, 32 KiB): past
    # that the headers are already on the wire when `call_next` returns.
    #
    # We only touch types we know are text. Binary types (image/png,
    # font/woff2, etc.) are left alone — adding a charset there would
    # be wrong, not just useless. `image/svg+xml` is treated as text
    # because it's XML.
    class CharsetHandler
      include HTTP::Handler

      TEXT_PREFIXES = ["text/"]
      TEXT_SUFFIXES = ["+xml", "+json"]
      TEXT_TYPES    = Set{
        "application/xml",
        "application/json",
        "application/javascript",
        "application/rss+xml",
        "application/atom+xml",
        "image/svg+xml",
      }

      def call(context)
        call_next(context)

        existing = context.response.headers["Content-Type"]?
        return unless existing
        return if charset_parameter?(existing)

        base = existing.split(';', 2).first.strip.downcase
        return unless text_like?(base)

        context.response.headers["Content-Type"] = "#{existing}; charset=utf-8"
      end

      CHARSET_PARAM = /\A[ \t]*charset[ \t]*=/i

      # Parameter names are case-insensitive. Only semicolons outside quoted
      # values divide parameters; `note="a;Charset=x"` is not a charset.
      private def charset_parameter?(content_type : String) : Bool
        bytes = content_type.to_slice
        segment_start : Int32? = nil
        quoted = false
        i = 0
        while i < bytes.size
          case bytes[i]
          when 34_u8 # quote
            quoted = !quoted
          when 92_u8 # escaped character inside a quoted value
            i += 1 if quoted && i + 1 < bytes.size
          when 59_u8 # semicolon
            unless quoted
              if start = segment_start
                return true if content_type.byte_slice(start, i - start).matches?(CHARSET_PARAM)
              end
              segment_start = i + 1
            end
          end
          i += 1
        end
        if start = segment_start
          return content_type.byte_slice(start, bytes.size - start).matches?(CHARSET_PARAM)
        end
        false
      end

      private def text_like?(base : String) : Bool
        TEXT_TYPES.includes?(base) ||
          TEXT_PREFIXES.any? { |p| base.starts_with?(p) } ||
          TEXT_SUFFIXES.any? { |s| base.ends_with?(s) }
      end
    end

    # Injects user-provided custom response headers on every dev-server response.
    #
    # Runs *after* `call_next` so the configured headers always win over any
    # headers set by built-in handlers (DevCorsHandler, CharsetHandler, 404
    # handler, redirect Location from IndexRewriteHandler, etc.). This gives
    # predictable "what I put in [serve.headers] is what the browser receives"
    # behaviour — exactly what users need when reproducing production server
    # configuration locally.
    class CustomHeadersHandler
      include HTTP::Handler

      def initialize(@headers : Hash(String, String))
      end

      def call(context)
        # Pre-set BEFORE call_next so the values survive responses that
        # flush their headers mid-body: files larger than the response's
        # output buffer (`IO::DEFAULT_BUFFER_SIZE`, 32 KiB) serialize
        # headers at first flush, and post-call_next edits never reach the
        # wire for those.
        apply_headers(context)
        call_next(context)
        # Re-assert after so user values still win over anything a
        # downstream handler set in between (Content-Type charset, CORS)
        # for the buffered small-response case. Only headers the static
        # handler itself overwrites (Content-Type, validators) remain
        # theirs on responses past the output buffer.
        apply_headers(context)
      end

      private def apply_headers(context)
        @headers.each do |name, value|
          # Final guard: never emit control characters in headers even if they
          # somehow made it through config/CLI validation.
          next if name.each_char.any?(&.ascii_control?) || value.each_char.any?(&.ascii_control?)
          context.response.headers[name] = value
        end
      end
    end

    # Answers 404 for the request shapes no static host serves (see
    # `DevPath.unservable?`): an encoded `/` or `\`, a literal backslash, or a
    # NUL in any form.
    #
    # Having our own handlers decline them was not enough — the request just
    # fell through to `HTTP::StaticFileHandler`, which decodes once as well and
    # resolved `/%2Fguide%2Findex.html` to the real page via a 302. That is the
    # exact dev/prod divergence this module exists to remove: a link that works
    # locally and 404s once deployed. Delegating to `NotFoundHandler` keeps the
    # 404 body (and its live-reload script) identical to every other 404.
    class UnservablePathHandler
      include HTTP::Handler

      def initialize(@not_found : NotFoundHandler)
      end

      def call(context)
        # Only the path — a query string may legitimately carry `%2F`.
        if DevPath.unservable?(context.request.path)
          @not_found.call(context)
          return
        end

        call_next(context)
      end
    end

    # Answers 404 for a path that exists on disk only under another case.
    #
    # macOS and Windows file systems ignore case, so `/About/` resolved to
    # `about/` and served 200 — a link that works locally and 404s on every
    # case-sensitive static host. `File.realpath` returns the on-disk
    # spelling, so a result that differs from the request only by case is
    # treated like any other miss. A no-op on case-sensitive file systems.
    class CaseMismatchHandler
      include HTTP::Handler

      def initialize(@public_dir : String, @not_found : NotFoundHandler)
      end

      def call(context)
        relative = DevPath.safe_relative(context.request.path)
        if relative && !relative.empty? && (actual = realpath?(File.join(@public_dir, relative)))
          expected = Path[realpath?(@public_dir) || @public_dir, relative].to_posix.to_s
          actual = Path[actual].to_posix.to_s
          if actual != expected && actual.compare(expected, case_insensitive: true) == 0
            @not_found.call(context)
            return
          end
        end

        call_next(context)
      end

      private def realpath?(path : String) : String?
        File.realpath(path)
      rescue File::Error
        nil
      end
    end

    # Mounts the built output under `base_url`'s path component.
    #
    # `hwaro serve --base-url http://localhost:3000/myblog/` builds a site
    # whose every link, stylesheet and script is `/myblog/…`, but the dev
    # server used to answer only at `/` — so the homepage loaded unstyled and
    # every internal link 404'd. Requests carrying the prefix now have it
    # stripped before routing, and `Location` headers produced downstream get
    # it added back so the address bar stays coherent.
    #
    # Deliberately lenient: an unprefixed request is passed through untouched
    # rather than 404'd, so `/css/style.css` typed by hand (or requested by an
    # older cached page) still resolves. Only the bare root is redirected, so
    # `--open` and manual browsing land on the prefixed site.
    #
    # A no-op when `base_path` is "" — the default, since serve derives
    # `base_url` from host:port unless `--base-url` says otherwise.
    class BasePathHandler
      include HTTP::Handler

      # Normalised here rather than assumed: a trailing slash made every
      # `starts_with?("#{@base_path}/")` test unmatchable and produced
      # `Location: /myblog//`, so the documented contract is now enforced.
      def initialize(base_path : String)
        @base_path = base_path.rstrip("/")
      end

      def call(context)
        return call_next(context) if @base_path.empty?

        path = context.request.path

        if path == "/"
          redirect(context, "#{@base_path}/")
          return
        end

        if path == @base_path
          redirect(context, "#{@base_path}/")
          return
        end

        stripped = path.starts_with?("#{@base_path}/")
        if stripped
          context.request.path = path[@base_path.size..]

          # `HTTP::StaticFileHandler` answers a non-canonical path (`//x`,
          # `/./x`, `/a/../x`) with its own canonicalising redirect, emitted
          # through `Response#redirect` — which CLOSES the response and flushes
          # the headers. A post-`call_next` edit therefore never reaches the
          # wire for those, so the mount point was silently dropped from the
          # Location. (`//` is a routine artifact of `{{ base_url }}/…`
          # concatenation, so this is reachable in ordinary use.) Issue the
          # same redirect ourselves, prefixed, before it can.
          if target = noncanonical_target(context.request.path)
            # The access logger reads request.resource after this handler
            # returns, including on this early redirect path.
            context.request.path = path
            redirect(context, "#{@base_path}#{target}")
            return
          end
        end

        call_next(context)

        # Put the request back the way it arrived. `HTTP::LogHandler` sits
        # outermost and reads `request.resource` AFTER call_next, so leaving it
        # stripped made `--access-log` report `/posts/` for a request to
        # `/myblog/posts/` — the access log was useless for debugging exactly
        # the mount-point problems this handler can cause.
        context.request.path = path if stripped

        # Re-prefix a downstream redirect (e.g. IndexRewriteHandler's
        # trailing-slash 302) so following it doesn't silently drop the mount
        # point from the URL.
        #
        # Keyed on whether we actually stripped, NOT on what the outgoing
        # Location looks like: a site with a top-level section named after the
        # mount point (`content/myblog/` under `--base-url http://host/myblog/`)
        # legitimately produces a downstream `/myblog/x` in stripped space, and
        # an "already prefixed?" string test would read that as done and emit a
        # Location that had lost the mount point. An unprefixed pass-through
        # request keeps its unprefixed redirect, matching how it was routed.
        return unless stripped

        location = context.response.headers["Location"]?
        if location && location.starts_with?("/") && !location.starts_with?("//")
          context.response.headers["Location"] = "#{@base_path}#{location}"
        end
      end

      # The path `HTTP::StaticFileHandler` would redirect to, or nil when it
      # would not redirect at all. See `DevPath.canonical_target` — shared with
      # `IndexRewriteHandler`, which pre-empts the same redirect for unmounted
      # requests, so the two can never disagree about what is canonical.
      private def noncanonical_target(path : String) : String?
        DevPath.canonical_target(path)
      end

      private def redirect(context, location : String)
        # 302, matching IndexRewriteHandler: a permanent redirect would stick
        # in the browser cache long after the prefix changes.
        context.response.status_code = 302
        if (query = context.request.query) && !query.empty?
          location = "#{location}?#{query}"
        end
        context.response.headers["Location"] = location
      end
    end

    # HEAD answered by `HTTP::StaticFileHandler` carries the whole file:
    # stdlib copies it to the response regardless of the method, and Crystal
    # never suppresses a handler-written body. Like the 404 body (see
    # NotFoundHandler), that desynced keep-alive clients, which read the bytes
    # as the start of the next response. For HEAD this swaps the response
    # output for a sink that drops the body; the Content-Length the static
    # handler already set stays, and closing the sink writes the headers.
    class HeadBodyHandler
      include HTTP::Handler

      def call(context)
        return call_next(context) unless context.request.method == "HEAD"
        context.response.output = BodySink.new(context.response.output, context.response)
        call_next(context)
      end

      # Counts what it drops: a response that set no Content-Length (the
      # static handler's single-range 206) would otherwise go out as
      # `Content-Length: 0` instead of the length the GET carries.
      private class BodySink < IO
        def initialize(@io : IO, @response : HTTP::Server::Response)
          @dropped = 0_i64
        end

        def read(slice : Bytes) : Int32
          raise IO::Error.new("Can't read from HTTP::Server::Response")
        end

        def write(slice : Bytes) : Nil
          @dropped += slice.size
        end

        def flush : Nil
        end

        def close : Nil
          headers = @response.headers
          if @dropped > 0 && !headers.has_key?("Content-Length") && !headers.has_key?("Transfer-Encoding")
            @response.content_length = @dropped
          end
          @io.close
        end

        def closed? : Bool
          @io.closed?
        end
      end
    end

    # Dev-only on-demand OG image generation for `[og.auto_image]
    # lazy_generate = true` under `hwaro serve`.
    #
    # Lazy serve builds assign each eligible page its predicted og:image URL
    # without rendering the file (OgImage.assign_lazy_urls) — this handler
    # fulfills the promised "generated on first request" contract that
    # previously didn't exist (the URLs 404'd all session). A request for a
    # path under the OG output directory generates the owning page's image,
    # then falls through to the static file handler to serve it from disk.
    #
    # Only ever mounted in the dev handler chain; a no-op unless the current
    # config enables auto-OG with lazy_generate.
    class OgLazyImageHandler
      include HTTP::Handler

      def initialize(@builder : Core::Build::Builder, @output_dir : String)
        @mutex = Mutex.new
      end

      private def image_owner(site : Models::Site, url_path : String) : Models::Page?
        site.pages.find { |p| p.image == url_path } || site.sections.find { |s| s.image == url_path }
      end

      def call(context)
        method = context.request.method
        return call_next(context) unless method == "GET" || method == "HEAD"

        config = @builder.config
        # Early in a full rebuild `site` is nil (reset, then Initialize).
        site = @builder.site || @builder.previous_site
        return call_next(context) unless config && site
        ai = config.og.auto_image
        return call_next(context) unless ai.enabled && ai.lazy_generate

        sanitized = DevPath.safe_relative(context.request.path)
        return call_next(context) if sanitized.nil? || sanitized.empty?
        return call_next(context) unless sanitized.starts_with?("#{ai.output_dir.strip("/")}/")
        return call_next(context) unless sanitized.ends_with?(".png") || sanitized.ends_with?(".svg")

        url_path = "/#{sanitized}"
        page = image_owner(site, url_path) || @builder.previous_site.try { |prev| image_owner(prev, url_path) }
        return call_next(context) unless page

        # Serialize generation: the og:image and twitter:image fetches of one
        # link preview land together and must not render the file twice.
        # generate() is manifest-cached — when the file exists and the page
        # hash matches, a repeat request costs a hash + stat, so no extra
        # freshness bookkeeping is needed here. `partial: true`: a
        # single-page call must not truncate every other page's manifest
        # entry.
        # The advertised URL carries the collision-disambiguated slug that
        # assign_lazy_urls computed against the FULL page set — pass it
        # through, because a single-page generate() call would recompute
        # the slug with fresh collision state and collapse colliding pages
        # (/posts/foo/ vs /posts-foo/) onto the same unsuffixed file.
        slug = File.basename(sanitized, File.extname(sanitized))
        # A `static/` file the build or the watcher copied onto this path is
        # not the image (a cold build generates over it), whatever the
        # manifest says.
        cwd = Dir.current
        static_copied = ->(path : String) { @builder.static_copied_output?(path, cwd) }
        @mutex.synchronize do
          Content::Seo::OgImage.generate([page], config, @output_dir, partial: true, parallel: false, forced_slug: slug, static_copied: static_copied)
          # Generated now: later requests are manifest cache hits again
          # instead of a re-render each.
          @builder.forget_static_copy(File.join(@output_dir, sanitized), cwd)
        rescue ex
          Logger.warn "On-demand OG image generation failed for #{url_path}: #{ex.message}"
        end

        # PNG rendering can fall back to SVG (no usable font). The advertised
        # .png path then has no backing file, but the page's updated image
        # URL does — serve those bytes under the requested path (dev-only
        # pragmatism: the preview still shows an image).
        requested = File.join(@output_dir, sanitized)
        if !File.exists?(requested) && (fallback = page.image) && fallback != url_path
          fallback_path = File.join(@output_dir, fallback.lchop('/'))
          if File.exists?(fallback_path) && Utils::OutputGuard.within_output_dir?(fallback_path, @output_dir)
            data = File.read(fallback_path)
            context.response.content_type = fallback.ends_with?(".svg") ? "image/svg+xml" : "image/png"
            context.response.content_length = data.bytesize
            context.response.print(data) unless method == "HEAD"
            return
          end
        end

        call_next(context)
      end
    end
  end
end
