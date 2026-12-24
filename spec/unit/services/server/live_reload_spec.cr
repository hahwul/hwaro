require "../../../spec_helper"
require "../../../../src/services/server/live_reload_handler"
require "../../../../src/services/server/server"

# Reopened to register a client without a real WebSocket upgrade — what's under
# test is the broadcast path, not the handshake.
module Hwaro
  module Services
    class LiveReloadHandler
      def test_register_client(socket : HTTP::WebSocket)
        register_client(socket)
      end
    end
  end
end

# A socket that completes the handshake and then never reads: every write
# blocks forever. Models the tab hwaro cannot control — a suspended laptop, a
# paused debugger, a hand-rolled client left open.
private class WedgedIO < IO
  @gate = Channel(Nil).new

  def read(slice : Bytes) : Int32
    @gate.receive
    0
  end

  def write(slice : Bytes) : Nil
    @gate.receive
  end
end

# Runs the handler against a synthetic livereload request carrying the given
# Origin (no real server needed) and returns the response status code.
private def livereload_status_for_origin(origin : String) : Int32
  headers = HTTP::Headers{"Origin" => origin, "Host" => "localhost:1313"}
  request = HTTP::Request.new("GET", Hwaro::Services::LiveReloadHandler::LIVE_RELOAD_PATH, headers)
  response = HTTP::Server::Response.new(IO::Memory.new)
  context = HTTP::Server::Context.new(request, response)
  Hwaro::Services::LiveReloadHandler.new.call(context)
  context.response.status_code
end

private def with_livereload_socket(port : Int32, &)
  socket = HTTP::WebSocket.new("127.0.0.1", Hwaro::Services::LiveReloadHandler::LIVE_RELOAD_PATH,
    port: port, headers: HTTP::Headers{"Origin" => "http://127.0.0.1:#{port}"})
  messages = Channel(String).new(4)
  socket.on_message { |message| messages.send(message) }
  spawn { socket.run }
  yield messages
ensure
  socket.try(&.close)
end

private def receive_livereload_message(messages : Channel(String)) : String
  select
  when message = messages.receive
    message
  when timeout(2.seconds)
    raise "Timed out waiting for a live-reload message"
  end
end

# Sets a short write timeout on upgraded connections.
private class ShortWrites
  include HTTP::Handler

  def call(context)
    call_next(context)
    return unless session = context.response.upgrade_handler
    context.response.upgrade_handler = ->(io : IO) do
      io.write_timeout = 200.milliseconds if io.is_a?(Socket)
      session.call(io)
    end
  end
end

describe "a live reload tab that stops reading" do
  # It used to stay connected with no updates, so it never reconnected.
  it "is disconnected once a write to it times out" do
    pending!("a socket timeout can crash this Crystal on Windows") if Hwaro::Services::DevHTTPServer::IDLE_TIMEOUT.nil?
    handler = Hwaro::Services::LiveReloadHandler.new
    server = HTTP::Server.new([ShortWrites.new, handler])
    port = server.bind_tcp("127.0.0.1", 0).port
    spawn { server.listen }
    Fiber.yield
    begin
      client = TCPSocket.new("127.0.0.1", port)
      client.read_timeout = 3.seconds
      client << "GET #{Hwaro::Services::LiveReloadHandler::LIVE_RELOAD_PATH} HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nOrigin: http://127.0.0.1:#{port}\r\n" \
                "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
      client.gets.to_s.should contain("101")
      sleep 100.milliseconds
      handler.notify_build_error("x" * 8_000_000)
      sleep 600.milliseconds
      # Reads what the kernel still held, then the end of the connection.
      begin
        client.gets_to_end
      rescue ex : IO::Error
        ex.should_not be_a(IO::TimeoutError)
      end
    ensure
      client.try(&.close)
      server.close
    end
  end
end

describe Hwaro::Services::LiveReloadInjectHandler do
  describe "#inject_script" do
    it "injects script before </body>" do
      handler = Hwaro::Services::LiveReloadInjectHandler.new("/tmp/public")
      html = "<html><body><p>Hello</p></body></html>"

      result = handler.inject_script(html)
      result.should contain("__hwaro_livereload")
      result.should contain("</body>")
      # Script should appear before </body>
      script_idx = result.index!("__hwaro_livereload")
      body_idx = result.index!("</body>")
      script_idx.should be < body_idx
    end

    it "appends script when no </body> tag exists" do
      handler = Hwaro::Services::LiveReloadInjectHandler.new("/tmp/public")
      html = "<p>No body tag</p>"

      result = handler.inject_script(html)
      result.should contain("__hwaro_livereload")
      result.should start_with("<p>No body tag</p>")
    end

    it "includes WebSocket reconnection logic" do
      handler = Hwaro::Services::LiveReloadInjectHandler.new("/tmp/public")
      result = handler.inject_script("<body></body>")

      result.should contain("WebSocket")
      result.should contain("reconnectDelay")
      result.should contain("location.reload()")
    end

    it "ships the build-error overlay branch in the client script" do
      handler = Hwaro::Services::LiveReloadInjectHandler.new("/tmp/public")
      result = handler.inject_script("<body></body>")

      # Client must dispatch on the three message shapes the server sends.
      result.should contain("'reload'")
      result.should contain("'clear-error'")
      result.should contain("'error:'")
      # And actually render an overlay node + clean it up.
      result.should contain("__hwaro_build_error__")
      result.should contain("Build failed")
    end
  end
end

describe Hwaro::Services::LiveReloadHandler do
  it "defines the livereload path constant" do
    Hwaro::Services::LiveReloadHandler::LIVE_RELOAD_PATH.should eq("/__hwaro_livereload")
  end

  it "replays the current build revision and advances it after offline saves" do
    handler = Hwaro::Services::LiveReloadHandler.new
    server = HTTP::Server.new([handler.as(HTTP::Handler)])
    address = server.bind_unused_port("127.0.0.1")
    spawn { server.listen }
    until server.listening?
      Fiber.yield
    end

    read_revision = ->(messages : Channel(String)) do
      message = receive_livereload_message(messages)
      message.should start_with("revision:")
      JSON.parse(message.lchop("revision:"))
    end

    first = with_livereload_socket(address.port) do |messages|
      receive_livereload_message(messages).should eq("clear-error")
      read_revision.call(messages)
    end
    first["healthy"].as_bool.should be_true

    with_livereload_socket(address.port) do |messages|
      receive_livereload_message(messages).should eq("clear-error")
      read_revision.call(messages).should eq(first)
    end

    handler.notify_build_error("broken")
    with_livereload_socket(address.port) do |messages|
      receive_livereload_message(messages).should start_with("error:")
      failed = read_revision.call(messages)
      failed["healthy"].as_bool.should be_false
      failed["revision"].should eq(first["revision"])
    end

    handler.notify_reload
    with_livereload_socket(address.port) do |messages|
      receive_livereload_message(messages).should eq("clear-error")
      updated = read_revision.call(messages)
      updated["healthy"].as_bool.should be_true
      updated["revision"].should_not eq(first["revision"])
    end
  ensure
    server.try(&.close)
  end

  # The handler tracks the latest unresolved build error so a tab
  # opened mid-failure replays the overlay on connect. These tests
  # exercise the state-machine transitions without spinning up the
  # full HTTP server (the broadcast itself is best-effort over live
  # WebSocket connections, which we don't fixture here).
  describe "build-error state machine" do
    it "starts with no current error" do
      handler = Hwaro::Services::LiveReloadHandler.new
      handler.@current_error.should be_nil
    end

    it "stores the message on notify_build_error" do
      handler = Hwaro::Services::LiveReloadHandler.new
      handler.notify_build_error("Template error: unterminated tag")
      handler.@current_error.should eq("Template error: unterminated tag")
    end

    it "clears the error on notify_reload (successful rebuild)" do
      handler = Hwaro::Services::LiveReloadHandler.new
      handler.notify_build_error("boom")
      handler.notify_reload
      handler.@current_error.should be_nil
    end

    it "overwrites the previous error so only the latest is replayed" do
      handler = Hwaro::Services::LiveReloadHandler.new
      handler.notify_build_error("first")
      handler.notify_build_error("second")
      handler.@current_error.should eq("second")
    end
  end

  # `broadcast` runs on the WATCHER fiber (apply_changeset → notify_reload, and
  # the watch-loop rescue → push_build_error). While it wrote to the sockets
  # itself, a single client that stopped reading blocked that fiber and EVERY
  # rebuild stopped for the rest of the serve session — invisibly, because the
  # HTTP server kept answering from the frozen output.
  describe "#broadcast" do
    it "never waits on a client that stopped reading" do
      handler = Hwaro::Services::LiveReloadHandler.new
      handler.test_register_client(HTTP::WebSocket.new(WedgedIO.new))

      done = Channel(Nil).new
      spawn do
        # More messages than the per-client queue holds, so the wedged client
        # is dropped rather than the sender waiting on it.
        (Hwaro::Services::LiveReloadHandler::QUEUE_LIMIT * 4).times { handler.notify_reload }
        done.send(nil)
      end

      select
      when done.receive
        # Reached only if no broadcast waited on the socket.
      when timeout(5.seconds)
        fail "broadcast blocked on a client that stopped reading"
      end

      handler.@clients.should be_empty
    end
  end

  # The stdlib buffers a message until it ends, whatever size it declares,
  # and ends a session over a protocol error without calling `on_close`.
  describe "hostile clients" do
    {
      "a message past the inbound limit" => ->(socket : TCPSocket) do
        limit = Hwaro::Services::LiveReloadHandler::INBOUND_LIMIT
        # A masked text frame declaring 1 TiB; only the start is ever sent.
        socket.write(Bytes[0x81, 0xff])
        socket.write_bytes(1_u64 << 40, IO::ByteFormat::NetworkEndian)
        socket.write(Bytes.new(4))
        socket.write(Bytes.new(limit + 1, 0x61_u8))
      end,
      "a fragmented ping" => ->(socket : TCPSocket) do
        socket.write(Bytes[0x09, 0x80, 0, 0, 0, 0])
      end,
    }.each do |label, attack|
      it "drops a client that sends #{label}" do
        {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
          pending!("the stdlib before 1.22 takes a fragmented ping") if label == "a fragmented ping"
        {% end %}
        handler = Hwaro::Services::LiveReloadHandler.new
        server = Hwaro::Services::DevHTTPServer.new([handler.as(HTTP::Handler)])
        port = server.bind_unused_port("127.0.0.1").port
        spawn { server.listen }
        until server.listening?
          Fiber.yield
        end
        socket = TCPSocket.new("127.0.0.1", port)
        begin
          socket.read_timeout = 5.seconds
          socket << "GET #{Hwaro::Services::LiveReloadHandler::LIVE_RELOAD_PATH} HTTP/1.1\r\nHost: localhost:#{port}\r\nOrigin: http://localhost:#{port}\r\n" \
                    "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
          socket.flush
          until (line = socket.gets) == ""
            line.should_not be_nil
          end
          deadline = Time.instant + 5.seconds
          while handler.@clients.empty? && Time.instant < deadline
            sleep 5.milliseconds
          end
          handler.@clients.size.should eq(1)
          # An open tab is silent between saves, so it must not time out.
          handler.@clients.first.socket.@ws.@io.as(Hwaro::Services::LiveReloadHandler::InboundLimit).@io.as(Socket).read_timeout.should be_nil

          begin
            attack.call(socket)
            socket.flush
          rescue IO::Error
            # Closed while still sending: that is the point.
          end
          while !handler.@clients.empty? && Time.instant < deadline
            sleep 5.milliseconds
          end
          handler.@clients.should be_empty
        ensure
          socket.close rescue nil
          server.close
        end
      end
    end
  end

  describe "Origin validation" do
    it "rejects an unparseable Origin with 403 instead of raising" do
      # URI.parse raises on inputs like an oversized port; the handler must
      # fail closed, not crash. (This used to raise OverflowError.)
      livereload_status_for_origin("http://localhost:999999999999").should eq(403)
    end

    it "rejects a cross-site Origin with 403" do
      livereload_status_for_origin("http://evil.example.com").should eq(403)
    end

    it "rejects a request with no Origin header with 403 (fail closed)" do
      # A browser always sends Origin on a WebSocket handshake; an absent
      # Origin means a non-browser or crafted request. The handler must
      # reject it rather than skip validation entirely.
      headers = HTTP::Headers{"Host" => "localhost:1313"}
      request = HTTP::Request.new("GET", Hwaro::Services::LiveReloadHandler::LIVE_RELOAD_PATH, headers)
      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(request, response)
      Hwaro::Services::LiveReloadHandler.new.call(context)
      context.response.status_code.should eq(403)
    end
  end
end
