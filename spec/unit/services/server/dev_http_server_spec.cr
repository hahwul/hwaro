require "../../../spec_helper"
require "../../../../src/services/server/server"

class Hwaro::Services::DevHTTPServer
  def network_handle_client_for_test(io : IO)
    handle_client(io)
  end
end

describe Hwaro::Services::DevHTTPServer do
  it "reads headers across small socket buffers and keeps the next request intact" do
    listener = TCPServer.new("127.0.0.1", 0)
    begin
      TCPSocket.open("127.0.0.1", listener.local_address.port) do |client|
        client.read_timeout = 5.seconds
        client << "GET /first HTTP/1.1\r\nHost: x\r\nX-Pad: #{"x" * 10_000}\r\n\r\n"
        client << "GET /second HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        client.flush
        socket = listener.accept
        no_delay = false
        server = Hwaro::Services::DevHTTPServer.new do |ctx|
          no_delay = socket.tcp_nodelay?
          length = ctx.request.headers["X-Pad"]?.try(&.bytesize) || 0
          ctx.response.print("#{ctx.request.path} #{length}")
        end
        server.network_handle_client_for_test(socket)
        replies = client.gets_to_end
        replies.should contain("/first 10000")
        replies.should end_with("/second 0")
        socket.buffer_size.should be < IO::DEFAULT_BUFFER_SIZE
        no_delay.should be_true
      end
    ensure
      listener.close
    end
  end

  # The stdlib raises HTTP::Server::ClientError from `Response#close` (outside
  # its own rescue) when the peer resets after the request was read; it used to
  # escape into the fiber serving the connection as an "Unhandled exception in
  # spawn" backtrace.
  it "does not raise when the client resets before the response is flushed" do
    server = Hwaro::Services::DevHTTPServer.new do |ctx|
      sleep 100.milliseconds # the client resets while the handler is still working
      ctx.response.print("x" * 10_000)
    end
    listener = TCPServer.new("127.0.0.1", 0)
    begin
      spawn do
        client = TCPSocket.new("127.0.0.1", listener.local_address.port)
        client << "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
        client.flush
        sleep 30.milliseconds
        client.linger = 0
        client.close
      end
      server.network_handle_client_for_test(listener.accept)
    ensure
      listener.close
    end
  end

  it "refuses connections past its limit and serves again once one ends" do
    server = Hwaro::Services::DevHTTPServer.new(&.response.print("served"))
    server.max_connections = 2
    port = server.bind_tcp("127.0.0.1", 0).port
    spawn { server.listen }
    held = [] of TCPSocket
    ask = -> {
      TCPSocket.open("127.0.0.1", port) do |socket|
        socket.read_timeout = 5.seconds
        socket << "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        socket.gets_to_end
      rescue IO::Error
        "" # closed on us with the request unread
      end
    }
    begin
      log = with_captured_log do
        2.times { held << TCPSocket.new("127.0.0.1", port) }
        held.each { |socket| socket << "GET / HTTP/1.1\r\nHost: x\r\n" } # never finished
        sleep 50.milliseconds
        TCPSocket.open("127.0.0.1", port) do |socket|
          socket.read_timeout = 5.seconds
          socket.gets_to_end.should start_with("HTTP/1.1 503 Service Unavailable\r\n")
        end
        ask.call.should_not contain("served")
      end
      log.scan("Refusing connections past 2").size.should eq(1)
      held.pop.close
      100.times do
        break if ask.call.includes?("served")
        sleep 10.milliseconds
      end
      ask.call.should contain("served")
    ensure
      held.each(&.close)
      server.close
    end
  end

  # A silent client used to hold its descriptor for the whole session.
  it "bounds how long a client may stay silent or stop reading" do
    server = Hwaro::Services::DevHTTPServer.new { |ctx| ctx.response.print(ctx.request.remote_address) }
    listener = TCPServer.new("127.0.0.1", 0)
    begin
      client = TCPSocket.new("127.0.0.1", listener.local_address.port)
      client << "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
      client.flush
      socket = listener.accept
      server.network_handle_client_for_test(socket)
      socket.read_timeout.should eq(Hwaro::Services::DevHTTPServer::IDLE_TIMEOUT)
      socket.write_timeout.should eq(Hwaro::Services::DevHTTPServer::IDLE_TIMEOUT)
      # The handlers see the peer, which --access-log prints.
      client.gets_to_end.should contain("127.0.0.1:")
    ensure
      listener.close
    end
  end
end
