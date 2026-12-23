require "../../../spec_helper"
require "../../../../src/services/server/server"

class Hwaro::Services::DevHTTPServer
  def network_handle_client_for_test(io : IO)
    handle_client(io)
  end
end

describe Hwaro::Services::DevHTTPServer do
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
