# Dev server — HTTP::Server subclass that answers malformed requests instead of dropping them.
#
# Split out of server.cr, which keeps the require order, the Server ivars
# and the boot sequence. Parts only define or reopen types: no requires, no
# load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    # The dev server's `HTTP::Server`, hardened against requests the stdlib
    # refuses to parse.
    #
    # `HTTP::Request.from_io` runs at the very top of
    # `HTTP::Server::RequestProcessor#process` — outside that method's
    # `rescue IO::Error` and outside the per-handler 500 rescue — and it parses
    # `Content-Length` eagerly and strictly. So `Content-Length: abc`, `0x5`, a
    # value past UInt64, or two Content-Length headers that disagree raise
    # `ArgumentError` straight out of the fiber `HTTP::Server#dispatch` spawned:
    # the client received zero bytes (not even a status line) and the
    # developer's terminal was repainted with an "Unhandled exception in spawn"
    # backtrace for every such request. No handler in hwaro's chain runs early
    # enough to catch it — the request object does not exist yet — so the only
    # place to intervene is around the processor itself.
    class DevHTTPServer < HTTP::Server
      BAD_REQUEST_BODY = "400 Bad Request\n"

      # A client that connects and says nothing, stalls inside a header or
      # stops reading would otherwise hold its descriptor for the whole
      # session; a few hundred of those are the default limit on macOS. It
      # also ends an idle keep-alive connection, which browsers reopen.
      # LiveReloadHandler lifts the read side for its sockets.
      #
      # None on Windows before Crystal 1.23, where a socket timeout can crash
      # the whole process (crystal-lang/crystal#17058).
      IDLE_TIMEOUT = {% if flag?(:windows) && compare_versions(Crystal::VERSION, "1.23.0") < 0 %} nil {% else %} 30.seconds {% end %}

      # Connections served at once. macOS gives a process 256 descriptors by
      # default, and a rebuild needs its share: without a bound, one client
      # holding connections open made every save fail to read its files. A
      # browser opens six per host, plus one live-reload socket per tab.
      MAX_CONNECTIONS = 128
      BUSY_BODY       = "503 Service Unavailable\n"

      # How long to wait after a failed `accept`. Out of descriptors, it fails
      # again at once, which kept a core busy printing the same error.
      ACCEPT_RETRY = 100.milliseconds

      property max_connections : Int32 = MAX_CONNECTIONS

      # Skip a second 32 KiB write buffer once both length and headers are
      # final. Crystal resets sync on the next request on the same socket.
      def self.stream_body(response : HTTP::Server::Response) : Nil
        output = response.output
        output.sync = true if output.is_a?(HTTP::Server::Response::Output)
      end

      protected def dispatch(io)
        if @connections.add(1) >= max_connections
          @connections.sub(1)
          Logger.warn "Refusing connections past #{max_connections} at once." unless @busy_warned.swap(true)
          return respond_busy(io)
        end
        spawn do
          handle_client(io)
        ensure
          @connections.sub(1)
        end
      end

      private def handle_exception(e : Exception)
        super
        sleep ACCEPT_RETRY
      end

      # Mirrors `HTTP::Server#handle_client` minus its TLS branch (the dev
      # server only ever binds plain TCP) plus the ArgumentError rescue.
      # Wrapping `super` instead would not work: the parent's `ensure` closes
      # the connection before the rescue could answer on it.
      private def handle_client(io : IO)
        if io.is_a?(IO::Buffered)
          io.sync = false
        end

        if io.is_a?(Socket)
          # Each socket holds both a read and a write buffer for its lifetime.
          # Headers can span reads and HTTP responses have their own buffering.
          io.buffer_size = 4096
          # Headers and a larger body can now leave in separate writes.
          # Don't wait for a delayed ACK between them on keep-alive TCP.
          io.tcp_nodelay = true if io.is_a?(TCPSocket)
          io.read_timeout = IDLE_TIMEOUT
          io.write_timeout = IDLE_TIMEOUT
        end

        begin
          # Like the stdlib of each version. Since 1.22, `process(io, io)`
          # staples the socket to itself, which hides it (and the client
          # address) from the handlers.
          {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
            @processor.process(io)
          {% else %}
            @processor.process(io, io)
          {% end %}
        rescue ex : ArgumentError
          # Only the request parser can raise out here — an exception from a
          # handler is already turned into a 500 inside the processor — so this
          # is a malformed request, not an internal error. Debug level: the
          # console belongs to the build output.
          Logger.debug "Malformed request answered with 400: #{ex.message}"
          respond_bad_request(io)
        end
      rescue HTTP::Server::ClientError
        # The peer went away while the response was being flushed (a browser
        # navigating on, a reset): the stdlib raises it from `Response#close`,
        # outside the processor's own rescue, so it would otherwise surface as
        # an "Unhandled exception in spawn" backtrace in the developer's terminal.
      ensure
        begin
          io.close
        rescue IO::Error
        end
      end

      private def respond_bad_request(io : IO)
        respond_plain(io, BAD_REQUEST_BODY)
      end

      # Runs on the accept fiber: a fresh connection takes this many bytes
      # without waiting for the client.
      private def respond_busy(io : IO)
        respond_plain(io, BUSY_BODY)
      ensure
        begin
          io.close
        rescue IO::Error
        end
      end

      # Written by hand because the connection never produced an
      # `HTTP::Server::Response` to write through.
      private def respond_plain(io : IO, body : String)
        io << "HTTP/1.1 " << body.chomp << "\r\n"
        io << "Content-Type: text/plain; charset=utf-8\r\n"
        io << "Content-Length: #{body.bytesize}\r\n"
        io << "Connection: close\r\n"
        io << "\r\n"
        io << body
        io.flush
      rescue IO::Error
        # Peer hung up first; nothing to report.
      end
    end
  end
end
