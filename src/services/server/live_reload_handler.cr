require "http/server"
require "http/web_socket"
require "html"
require "uuid"
require "./dev_path"

module Hwaro
  module Services
    class LiveReloadHandler
      include HTTP::Handler

      LIVE_RELOAD_PATH = "/__hwaro_livereload"

      # Sent by the client script on connect to opt in to `css:` messages.
      CSS_SWAP_HELLO = "hello:css"

      # How many outbound messages one client may fall behind by. Broadcast
      # enqueues here instead of writing to the socket, so a tab that
      # handshakes and then stops reading (suspended laptop, paused debugger,
      # a hand-rolled client left open) can absorb this many messages before
      # we give up on it. The watcher emits at most one message per rebuild,
      # so a client this far behind is wedged, not merely slow.
      QUEUE_LIMIT = 32

      # What one connection may send in total. The client script says
      # CSS_SWAP_HELLO once and nothing else, but the stdlib buffers a
      # message of any declared size until it ends.
      INBOUND_LIMIT = 64 * 1024

      # The upgraded connection, closed to further input past INBOUND_LIMIT:
      # the read error ends the session like a lost connection.
      class InboundLimit < IO
        def initialize(@io : IO)
          @remaining = INBOUND_LIMIT
        end

        def read(slice : Bytes) : Int32
          count = @io.read(slice)
          @remaining -= count
          raise IO::Error.new("live-reload client sent too much data") if @remaining < 0
          count
        end

        def write(slice : Bytes) : Nil
          @io.write(slice)
        end

        def flush : Nil
          @io.flush
        end

        def close : Nil
          @io.close
        end

        def closed? : Bool
          @io.closed?
        end
      end

      # A connected client: the socket, the bounded queue its writer fiber
      # drains, and a teardown flag.
      #
      # HTTP::WebSocket::Protocol#send has no internal lock, so the socket must
      # have exactly ONE writer or frames from two fibers interleave their
      # bytes — a WebSocket protocol error. That single writer is the client's
      # writer fiber, which is why `dropped` exists instead of a second fiber
      # closing the socket: a close frame is itself a blocking write, and the
      # only situation `drop_client` fires in is a peer that has stopped
      # reading, i.e. the writer fiber is *inside* `send` on that socket. A
      # would-be closer therefore has nothing to serialize against — it can
      # only wait for the writer, which is exactly what handing the teardown to
      # the writer does, without leaking a parked fiber for the rest of the
      # serve session.
      private class Client
        getter socket : HTTP::WebSocket
        # Outbound messages waiting for this client's writer fiber, which is
        # the only thing that ever writes to `socket`. Bounded — see
        # QUEUE_LIMIT.
        getter queue : Channel(String) = Channel(String).new(QUEUE_LIMIT)
        # Set by `drop_client` (under @sockets_mutex): close the socket when
        # the writer fiber retires, so the browser's `onclose` fires and its
        # reconnect replays the current build state.
        property? dropped : Bool = false
        # Set when the client announced CSS_SWAP_HELLO: it understands the
        # `css:` message. A page still running an older client script (open
        # across a hwaro upgrade) never says so and keeps getting `reload`.
        property? css_swap : Bool = false
        # The connection under `socket`, to end it when a write fails.
        getter connection : IO?

        def initialize(@socket, @connection = nil)
        end
      end

      @clients : Array(Client) = [] of Client
      # Guards every access to @clients and @current_error. Under -Dpreview_mt
      # (the CI/release build flag) HTTP::Server runs each connection in its own
      # fiber across worker threads, so the per-client `<<`/`delete` callbacks
      # race with the watcher fiber's broadcast. Array#<< triggering a resize
      # concurrently with a read/delete corrupts the buffer. Mirrors the mutex
      # pattern already used in builder.cr.
      @sockets_mutex = Mutex.new
      # Latest unresolved build-error message, replayed to any new
      # WebSocket so a tab opened mid-failure still gets the overlay
      # without waiting for the next save.
      @current_error : String? = nil
      # A successful build changes the revision. A new server starts with a
      # different one, so a tab open across a restart can catch up too.
      @revision = UUID.random.to_s

      def call(context)
        if context.request.path == LIVE_RELOAD_PATH
          # Validate Origin header to prevent Cross-Site WebSocket Hijacking.
          # Only allow connections from the same host the dev server is bound to.
          origin = context.request.headers["Origin"]?
          host = context.request.headers["Host"]?
          # Fail closed when either header is missing. Browsers always send an
          # Origin on a WebSocket handshake, so a same-origin live-reload client
          # never trips this; an absent Origin means a non-browser or crafted
          # request, which we reject rather than letting it skip the check
          # entirely (the previous `if origin && host` silently accepted those).
          unless origin && host
            context.response.status_code = 403
            context.response.print "Forbidden: missing origin or host"
            return
          end
          # Fail closed on unparseable Origins: URI.parse raises on inputs
          # like an oversized port ("http://h:99999999999" -> OverflowError),
          # and an attacker-controlled header must never crash the handler
          # or slip past the check.
          origin_uri = begin
            URI.parse(origin)
          rescue
            context.response.status_code = 403
            context.response.print "Forbidden: invalid origin"
            return
          end
          origin_host = origin_uri.host
          # Strip brackets from IPv6 literals (e.g. "[::1]" -> "::1")
          if origin_host && origin_host.starts_with?('[') && origin_host.ends_with?(']')
            origin_host = origin_host[1..-2]
          end
          # Host may be a bracketed IPv6 literal ("[::1]:1313") whose colons
          # would confuse a plain split-on-":" port strip.
          server_host = if host.starts_with?('[') && (close = host.index(']'))
                          host[1...close]
                        else
                          host.split(":").first?
                        end
          unless origin_host == server_host || origin_host == "localhost" || origin_host == "127.0.0.1" || origin_host == "::1"
            context.response.status_code = 403
            context.response.print "Forbidden: invalid origin"
            return
          end

          client = nil.as(Client?)
          connection = nil.as(IO?)
          ws = HTTP::WebSocketHandler.new do |socket, _ctx|
            client = register_client(socket, connection)
          end
          ws.call(context)
          return unless session = context.response.upgrade_handler
          context.response.upgrade_handler = ->(io : IO) do
            # An open tab is silent until the next save.
            io.read_timeout = nil if io.is_a?(Socket)
            connection = io
            begin
              session.call(InboundLimit.new(io))
            ensure
              # The stdlib ends a session over a protocol error without
              # calling `on_close`.
              client.try { |registered| unregister_client(registered) }
            end
          end
        else
          call_next(context)
        end
      end

      # Track a freshly handshaken live-reload socket: start its writer fiber,
      # register it for broadcasts, and queue the connect-time replay.
      private def register_client(socket : HTTP::WebSocket, connection : IO? = nil) : Client
        client = Client.new(socket, connection)
        # Started before the client is visible to broadcast: nothing else ever
        # writes to the socket, so a queued message with no writer is a message
        # that never arrives.
        spawn_writer(client)
        @sockets_mutex.synchronize do
          @clients << client
          # Replay the current build-error so a tab opened while the
          # build is broken sees the overlay immediately instead of
          # silently rendering whatever stale HTML happens to be on
          # disk. With NO pending error, send an explicit clear instead:
          # a tab that showed the overlay, lost its socket (laptop sleep,
          # the long recovery rebuild), and reconnected after the fix
          # would otherwise display "Build failed" forever over a healthy
          # site — the successful build's `reload` broadcast is long gone.
          #
          # Enqueued while holding the lock so the replay is guaranteed to be
          # this client's FIRST message; the queue is empty and bounded at
          # QUEUE_LIMIT, so the send cannot block here.
          if message = @current_error
            client.queue.send("error:#{{"message" => message}.to_json}")
          else
            client.queue.send("clear-error")
          end
          client.queue.send("revision:#{{revision: @revision, healthy: @current_error.nil?}.to_json}")
        end
        socket.on_message do |message|
          @sockets_mutex.synchronize { client.css_swap = true } if message == CSS_SWAP_HELLO
        end
        socket.on_close { unregister_client(client) }
        client
      end

      private def unregister_client(client : Client) : Nil
        @sockets_mutex.synchronize { @clients.delete(client) }
        # Let the writer fiber retire: `receive?` returns nil once the queue
        # is closed and drained.
        client.queue.close
      end

      # Drain one client's queue on its own fiber — the ONLY place this handler
      # writes to a socket. `HTTP::WebSocket#send` blocks until the kernel
      # accepts the frame, and `broadcast` runs on the WATCHER fiber, so
      # writing there let one tab that stopped reading freeze every rebuild for
      # the rest of the serve session: the HTTP server kept answering from the
      # frozen output, so the session looked perfectly healthy while no save
      # took effect.
      private def spawn_writer(client : Client)
        spawn do
          while message = client.queue.receive?
            begin
              client.socket.send(message)
            rescue IO::Error | Socket::Error
              # Peer is gone, or stopped reading for the write timeout.
              # `on_close` normally unregisters the client, but a write error
              # can beat the read loop to it. End the connection: a stalled
              # tab would otherwise stay open without updates, and only
              # `onclose` makes it reconnect.
              @sockets_mutex.synchronize { @clients.delete(client) }
              client.connection.try(&.close) rescue nil
              break
            end
          end

          # Sole owner of the socket, so the teardown for a dropped client
          # belongs here: nothing else can be mid-`send` at this point.
          if @sockets_mutex.synchronize { client.dropped? }
            begin
              client.socket.close
            rescue IO::Error | Socket::Error
              # Already gone.
            end
          end
        end
      end

      # Give up on a client whose queue overflowed: unregister it so no further
      # broadcast targets it, then retire its writer fiber, which closes the
      # socket on its way out (see spawn_writer). Closing is what keeps this
      # recoverable — the client script reconnects on `onclose` and a fresh
      # connection replays the current build state, so a tab that was merely
      # suspended catches up instead of silently going stale.
      #
      # Handing the close to the writer rather than spawning one here is not a
      # style choice: a close frame is a blocking write on a socket whose peer
      # has stopped reading, so a second fiber could only block too — either on
      # the socket or (worse) on a lock the wedged writer holds, parking a
      # fiber for the rest of the serve session. Residual: while the peer stays
      # wedged the writer stays inside `send`, so the close lands when that
      # write finally completes or errors, not immediately. Forcing it sooner
      # needs the raw IO, which HTTP::WebSocket does not expose.
      private def drop_client(client : Client)
        @sockets_mutex.synchronize do
          @clients.delete(client)
          client.dropped = true
        end
        client.queue.close
      end

      def current_revision : String
        @sockets_mutex.synchronize { @revision }
      end

      def notify_reload
        # A successful reload implicitly clears any previous error —
        # the client script removes the overlay before reloading.
        advance_revision
        broadcast("reload")
      end

      # A rebuild changed only stylesheets: clients that opted in (see
      # CSS_SWAP_HELLO) swap the `<link rel="stylesheet">`s whose site-relative
      # path matches one of `paths` (every same-origin one when `paths` is empty)
      # without reloading; any other client reloads as before.
      def notify_css(paths : Array(String))
        revision = advance_revision
        css = "css:#{{paths: paths, revision: revision}.to_json}"
        broadcast { |client| client.css_swap? ? css : "reload" }
      end

      private def advance_revision : String
        @sockets_mutex.synchronize do
          @current_error = nil
          @revision = UUID.random.to_s
        end
      end

      # Push a build-error message so connected browsers can render an
      # overlay. The message is a single line `error:<json>` so the
      # client side can split on the first colon and parse the rest;
      # using JSON keeps the schema extensible (we may want to add
      # `file`, `line`, etc. later) without ad-hoc string parsing.
      def notify_build_error(message : String)
        @sockets_mutex.synchronize { @current_error = message }
        payload = {"message" => message}.to_json
        broadcast("error:#{payload}")
      end

      private def broadcast(message : String)
        broadcast { message }
      end

      # Sends each client the message the block picks for it.
      private def broadcast(& : Client -> String)
        # Snapshot under the lock: a connection fiber may `<<`/`delete` from
        # @clients concurrently. Nothing below can wait on a socket — the
        # enqueue is non-blocking and each client's writer fiber owns the
        # actual write — because this runs on the watcher fiber.
        snapshot = @sockets_mutex.synchronize { @clients.map { |client| {client, yield client} } }
        overflowed = [] of Client
        snapshot.each do |client, message|
          # `select` with an `else` branch is the non-blocking send: a full
          # queue means the client is too far behind to be worth keeping.
          select
          when client.queue.send(message)
            # Handed off to that client's writer fiber.
          else
            overflowed << client
          end
        rescue Channel::ClosedError
          # Socket closed between the snapshot and the send; its `on_close`
          # has already unregistered it.
        end
        overflowed.each { |client| drop_client(client) }
      end
    end

    class LiveReloadInjectHandler
      include HTTP::Handler

      # Client-side script bundle: WebSocket reconnect loop + a
      # full-screen amber overlay rendered on `error:<json>` messages.
      # We render the overlay client-side (not server-side) because a
      # whole-build failure produces no new HTML to inject into. The
      # overlay clears on the next `reload` or `clear-error` message.
      # `css:<json>` swaps the matching stylesheets in place (see
      # LiveReloadHandler#notify_css); the script opts in on connect. A swap
      # still loading when the next `css:` arrives is retired and re-cloned
      # from the original link, so overlapping saves never leave duplicates;
      # a clone that fails to load falls back to a full reload.
      LIVE_RELOAD_SCRIPT = <<-JS
        <script>
        (function() {
          var reconnectDelay = 1000;
          var maxDelay = 30000;
          var script = document.currentScript;
          var revision = script && script.getAttribute("data-hwaro-revision");
          var basePath = (script && script.getAttribute("data-hwaro-base-path")) || '';
          var OVERLAY_ID = '__hwaro_build_error__';
          function showError(message) {
            var existing = document.getElementById(OVERLAY_ID);
            if (existing) existing.remove();
            var overlay = document.createElement('div');
            overlay.id = OVERLAY_ID;
            overlay.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:#fef3c7;color:#78350f;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:14px;line-height:1.55;padding:32px 40px;overflow:auto;box-sizing:border-box;';
            var title = document.createElement('div');
            title.textContent = 'Build failed';
            title.style.cssText = 'font-size:20px;font-weight:600;margin-bottom:16px;color:#92400e;';
            var body = document.createElement('pre');
            body.textContent = message || 'Unknown error';
            body.style.cssText = 'white-space:pre-wrap;margin:0;font-family:inherit;';
            var hint = document.createElement('div');
            hint.textContent = 'hwaro will clear this overlay on the next successful build.';
            hint.style.cssText = 'margin-top:24px;font-size:12px;color:#a16207;';
            overlay.appendChild(title);
            overlay.appendChild(body);
            overlay.appendChild(hint);
            document.body.appendChild(overlay);
          }
          function clearError() {
            var existing = document.getElementById(OVERLAY_ID);
            if (existing) existing.remove();
          }
          function swapLink(link, href) {
            var pending = link.__hwaroNext;
            if (pending) {
              pending.onload = pending.onerror = null;
              pending.remove();
            }
            var next = link.cloneNode();
            next.removeAttribute('integrity');
            next.href = href;
            next.__hwaroPending = true;
            next.onload = function() {
              next.__hwaroPending = false;
              link.remove();
            };
            next.onerror = function() { location.reload(); };
            link.__hwaroNext = next;
            link.parentNode.insertBefore(next, link.nextSibling);
          }
          function swapCss(paths) {
            var links = document.querySelectorAll('link[rel~="stylesheet"][href]');
            var unmatched = new Set(paths);
            var swaps = [];
            for (var i = 0; i < links.length; i++) {
              if (links[i].__hwaroPending) continue;
              var url = new URL(links[i].href, location.href);
              if (url.origin !== location.origin) continue;
              var path = url.pathname;
              if (basePath && path.startsWith(basePath + '/')) path = path.slice(basePath.length);
              try { path = decodeURIComponent(path); } catch (e) {}
              if (paths.length === 0 || paths.indexOf(path) !== -1) {
                unmatched.delete(path);
                swaps.push({ link: links[i], url: url });
              }
            }
            // A changed stylesheet without its own link can be loaded
            // through @import. Reload before swapping any partial matches.
            if (unmatched.size || swaps.length === 0) {
              location.reload();
              return;
            }
            swaps.forEach(function(swap) {
              swap.url.searchParams.set('__hwaro', Date.now());
              swapLink(swap.link, swap.url.href);
            });
          }
          function connect() {
            var protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
            var ws = new WebSocket(protocol + '//' + location.host + '/__hwaro_livereload');
            ws.onopen = function() {
              reconnectDelay = 1000;
              ws.send('hello:css');
            };
            ws.onmessage = function(event) {
              var data = event.data;
              if (data === 'reload') {
                clearError();
                location.reload();
              } else if (data === 'clear-error') {
                clearError();
              } else if (typeof data === 'string' && data.indexOf('revision:') === 0) {
                var state = JSON.parse(data.slice('revision:'.length));
                if (state.healthy && revision !== null && state.revision !== revision) {
                  location.reload();
                }
                if (state.healthy || revision === null) revision = state.revision;
              } else if (typeof data === 'string' && data.indexOf('css:') === 0) {
                clearError();
                var paths = [];
                try {
                  var css = JSON.parse(data.slice('css:'.length));
                  paths = css.paths || [];
                  if (css.revision) revision = css.revision;
                } catch (e) {}
                swapCss(paths);
              } else if (typeof data === 'string' && data.indexOf('error:') === 0) {
                try {
                  var payload = JSON.parse(data.slice('error:'.length));
                  showError(payload && payload.message);
                } catch (e) {
                  showError(data.slice('error:'.length));
                }
              }
            };
            ws.onclose = function() {
              setTimeout(function() {
                reconnectDelay = Math.min(reconnectDelay * 2, maxDelay);
                connect();
              }, reconnectDelay);
            };
          }
          connect();
        })();
        </script>
        JS

      private SCRIPT_TAIL = LIVE_RELOAD_SCRIPT.to_slice["<script>".bytesize..]

      def initialize(@public_dir : String, @live_reload : LiveReloadHandler? = nil, base_path : String = "", *, @stream_html : Bool = false)
        path = base_path.rstrip("/")
        @tag_end = path.empty? ? ">" : %( data-hwaro-base-path="#{HTML.escape(path)}">)
      end

      def current_revision : String?
        @live_reload.try(&.current_revision)
      end

      def call(context)
        path = context.request.path

        # GET and HEAD both answered here. HEAD used to fall through to
        # StaticFileHandler, which reported the on-disk size — short by the
        # injected script — so HEAD and GET disagreed on Content-Length for
        # every page. Crystal never suppresses a handler-written body for
        # HEAD, so we set the length and return without printing.
        method = context.request.method
        unless method == "GET" || method == "HEAD"
          call_next(context)
          return
        end

        # The extension itself may be percent-encoded. Keep the fast path
        # for ordinary assets whose filenames cannot resolve to HTML.
        html_suffix = html_path?(path)
        possible_escaped_extension = path.includes?('%') && !path.ends_with?('/')
        unless html_suffix || possible_escaped_extension
          call_next(context)
          return
        end

        # A non-canonical path (`//` or `/./` segments — `/guide//index.html`)
        # is answered by HTTP::StaticFileHandler with a canonicalising 302,
        # and the base-path mount pre-empts the same redirect. Serving it
        # here with a 200 (DevPath.safe_relative collapses those segments)
        # made dev accept URLs production redirects or 404s. Defer to the
        # next handler so the request gets the same treatment as everywhere
        # else in the chain.
        if noncanonical_request?(path)
          call_next(context)
          return
        end

        # Resolve strictly (see DevPath): routing through the lenient
        # `sanitize_path` made `/a%5Cb.html` and `/%2Fa%2Fb.html` serve pages
        # that every static host 404s.
        relative = DevPath.safe_relative(path)
        unless relative && (html_suffix || html_path?(relative))
          call_next(context)
          return
        end
        file_path = File.join(@public_dir, relative)

        # Verify resolved path is within public_dir
        resolved = begin
          File.realpath(file_path)
        rescue File::Error
          nil
        end
        public_real = begin
          File.realpath(@public_dir)
        rescue File::Error
          @public_dir
        end
        unless resolved && Hwaro::Utils::PathUtils.within?(resolved, public_real)
          call_next(context)
          return
        end

        # Capture before reading the file. A rebuild that finishes during
        # the read can cause an extra reload, but cannot label old HTML with
        # the already-published revision.
        revision = current_revision
        info = File.info?(resolved)
        unless info && info.file?
          call_next(context)
          return
        end

        context.response.content_type = "text/html; charset=utf-8"
        respond(context, info.size, revision) { File.read(resolved) }
      end

      # HEAD needs only the file size. For GET a rebuild may have replaced
      # the file since stat, so derive the length from the very bytes we send.
      def respond(context, file_size : Int64, revision : String?, & : -> String) : Nil
        tag = script_tag(revision)
        extra = tag.bytesize + SCRIPT_TAIL.size
        if context.request.method == "HEAD"
          context.response.content_length = file_size + extra
          return
        end
        html = yield
        length = html.bytesize.to_i64 + extra
        context.response.content_length = length
        # A single write of this size used to commit the headers immediately,
        # even at exactly the output buffer boundary.
        DevHTTPServer.stream_body(context.response) if @stream_html || length >= IO::DEFAULT_BUFFER_SIZE
        write_injected(context.response, html, tag)
      end

      private def html_path?(path : String) : Bool
        lower = path.downcase(:ascii)
        lower.ends_with?(".html") || lower.ends_with?(".htm")
      end

      # Mirrors HTTP::StaticFileHandler's own canonicalisation test — see
      # `DevPath.canonical_target`, the single definition the redirect
      # pre-empts in IndexRewriteHandler and BasePathHandler share — so this
      # defers when and only when stdlib would redirect. Both of those run
      # above this handler in the chain, so in the assembled server a
      # non-canonical path never reaches here; the guard stays because the
      # injector is also constructed standalone (NotFoundHandler's 404 body).
      private def noncanonical_request?(path : String) : Bool
        !DevPath.canonical_target(path).nil?
      end

      def inject_script(html : String, revision : String? = nil) : String
        tag = script_tag(revision)
        String.build(html.bytesize + tag.bytesize + SCRIPT_TAIL.size) do |io|
          write_injected(io, html, tag)
        end
      end

      private def script_tag(revision : String?) : String
        revision ? %(<script data-hwaro-revision="#{revision}"#{@tag_end}) : "<script#{@tag_end}"
      end

      # Look for the last literal </body> in byte offsets. Both slices
      # borrow the original page, including any multibyte text.
      private def write_injected(io : IO, html : String, tag : String) : Nil
        bytes = html.to_slice
        closing = "</body>".to_slice
        offset = bytes.size - closing.size
        split = bytes.size
        while offset >= 0 && (idx = bytes.rindex('<'.ord.to_u8, offset))
          if bytes[idx, closing.size] == closing
            split = idx
            break
          end
          offset = idx - 1
        end
        io.write(bytes[0, split])
        io << tag
        io.write(SCRIPT_TAIL)
        io.write(bytes[split..])
      end
    end
  end
end
