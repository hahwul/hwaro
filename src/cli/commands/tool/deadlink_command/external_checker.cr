# check-links — concurrent HTTP checks with SSRF-safe host resolution.
#
# Reopens `Tool::DeadlinkCommand`; deadlink_command.cr keeps the flag
# metadata, the ivars and `run`. Parts only reopen the class: no requires, no
# load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module CLI
    module Commands
      module Tool
        class DeadlinkCommand
          # Identical external URLs are checked ONCE and the outcome fanned
          # back out to every occurrence — 50 pages linking the same site used
          # to fire 50 simultaneous requests and collect 429 false positives.
          # The worker/channel accounting stays exact: one outcome per unique
          # URL from the pool, then one reported Result per occurrence (each
          # with its own file), in the caller's link order.
          private def check_links_concurrently(links : Array(Link), timeout_seconds : Int32, max_concurrency : Int32) : Array(Result)
            unique_urls = [] of String
            seen = Set(String).new
            links.each do |link|
              unique_urls << link.url if seen.add?(link.url)
            end

            outcomes = check_urls_concurrently(unique_urls, timeout_seconds, max_concurrency)

            links.map do |link|
              status, error_message = outcomes[link.url]
              Result.new(link: link, status: status, error: error_message)
            end
          end

          private def check_urls_concurrently(urls : Array(String), timeout_seconds : Int32, max_concurrency : Int32) : Hash(String, {Int32, String?})
            results_channel = Channel({String, Int32, String?}).new(urls.size)
            work_channel = Channel(String?).new(max_concurrency)

            # Spawn bounded worker pool.
            #
            # Exactly one result per dequeued URL — the same send-guarantee the
            # build's pools carry (see Core::Build::Parallel#process_parallel).
            # A raise here does not kill the process (Crystal's `Fiber#run`
            # prints `Unhandled exception in spawn` and carries on); it kills
            # this WORKER, which is worse: the collector below blocks on
            # `urls.size` receives with no timeout, so one lost result hangs
            # `hwaro tool check-links` forever. `check_external_url` rescues
            # its own network errors today — this makes surviving a raise a
            # property of the pool rather than of one callee.
            max_concurrency.times do
              spawn do
                while url = work_channel.receive?
                  status, error_message = begin
                    check_external_url(url, timeout_seconds)
                  rescue ex
                    # Pure construction — nothing here can raise — so the send
                    # below always runs, exactly once per dequeued URL.
                    {-1, ex.message || ex.class.name}
                  end
                  results_channel.send({url, status, error_message})
                end
              end
            end

            # Feed URLs to workers
            urls.each { |url| work_channel.send(url) }
            max_concurrency.times { work_channel.send(nil) }

            # Collect all results
            outcomes = {} of String => {Int32, String?}
            urls.size.times do
              url, status, error_message = results_channel.receive
              outcomes[url] = {status, error_message}
            end
            outcomes
          end

          # Check one external URL, following redirects. Returns
          # {status, error}. Redirect FAILURES (loop, missing Location,
          # exhausted time budget) report the -1 sentinel, never the redirect
          # code itself, so `--allow-status 301` only matches links whose
          # TERMINAL response is 301 — a broken redirect used to be classified
          # healthy by it.
          private def check_external_url(url : String, timeout_seconds : Int32) : {Int32, String?}
            error_message : String? = nil
            status = begin
              current_uri = URI.parse(url)
              method = "HEAD"
              redirects_left = 5
              response_status = -1
              # Total time budget for the whole redirect chain: each hop can
              # take up to the per-request timeout (HEAD may retry as GET),
              # so without this a slow chain multiplied the configured
              # --timeout by up to 12×. 3× leaves room for a slow-but-healthy
              # chain of a few hops while still bounding the worst case.
              # Int64 math: an absurd-but-accepted --timeout must not
              # overflow Int32 here and flip every link to "dead".
              deadline = Time.instant + (timeout_seconds.to_i64 * 3).seconds
              request_timeout = timeout_seconds.seconds

              loop do
                attempt_deadline = Math.min(deadline, Time.instant + request_timeout)
                scheme = current_uri.scheme.try(&.downcase)
                host = current_uri.hostname.presence
                unless host && scheme.in?("http", "https")
                  return {-1, "URL must be absolute HTTP(S)"}
                end
                if (port = current_uri.port) && !port.in?(1..65535)
                  return {-1, "URL port out of range"}
                end
                remaining = attempt_deadline - Time.instant
                raise IO::TimeoutError.new("timed out") unless remaining.positive?

                # `hostname`, not `host`: an IPv6 literal's `host` keeps its
                # brackets, which the resolver does not accept.
                connect_host = ascii_host(host)
                addresses = public_addresses(connect_host, remaining)
                unless addresses
                  error_message = "Skipped: private/internal address"
                  response_status = -1
                  break
                end

                request_uri = current_uri
                if connect_host != host
                  request_uri = current_uri.dup
                  request_uri.host = connect_host
                end

                client = Core::Build::RemoteFetch.pinned_client(request_uri, addresses, attempt_deadline - Time.instant,
                  connect_timeout: request_timeout, read_timeout: request_timeout)

                begin
                  headers = HTTP::Headers{"User-Agent" => "hwaro-link-checker/1.0"}
                  # Only status and Location are read, so the block forms keep a
                  # GET fallback from buffering the whole body; the wall-clock
                  # budget bounds a peer that trickles bytes inside the read
                  # timeout (which only bounds one read).
                  target = Core::Build::RemoteFetch.request_target(request_uri)
                  status_code, location = Core::Build::RemoteFetch.with_deadline(client, attempt_deadline - Time.instant, "timed out") do
                    read = ->(res : HTTP::Client::Response) { {res.status_code, res.headers["Location"]?} }
                    method == "HEAD" ? client.head(target, headers: headers, &read) : client.get(target, headers: headers, &read)
                  end

                  if {301, 302, 303, 307, 308}.includes?(status_code)
                    if redirects_left > 0
                      if location
                        if Time.instant > deadline
                          error_message = "Request timed out (#{timeout_seconds}s): redirect chain exceeded the time budget"
                          response_status = -1
                          break
                        end
                        current_uri = current_uri.resolve(location)
                        # RFC 9110: 303 See Other is followed with GET.
                        method = "GET" if status_code == 303
                        redirects_left -= 1
                        next
                      else
                        error_message = "Redirect without Location header (#{status_code})"
                        response_status = -1
                        break
                      end
                    else
                      error_message = "Too many redirects (last status #{status_code})"
                      response_status = -1
                      break
                    end
                  elsif method == "HEAD" && {405, 403, 501}.includes?(status_code)
                    method = "GET"
                    next
                  else
                    response_status = status_code
                    break
                  end
                ensure
                  client.close
                end
              end

              response_status
            rescue ex : Socket::ConnectError
              error_message = "Connection failed: #{ex.message}"
              -1
            rescue IO::TimeoutError
              error_message = "Request timed out (#{timeout_seconds}s)"
              -1
            rescue ex : Socket::Addrinfo::Error
              error_message = "DNS resolution failed: #{ex.message}"
              -1
            rescue ex
              error_message = ex.message
              -1
            end
            {status, error_message}
          end

          # RFC 3490 conversion for a host with non-ASCII labels
          # (`例え.jp` → `xn--r8jz45g.jp`) so DNS resolution and the
          # connection use the registrable form — such links used to fail
          # DNS and be reported dead.
          private def ascii_host(host : String) : String
            return host if host.ascii_only?
            URI::Punycode.to_ascii(host)
          rescue ArgumentError
            host
          end

          # Keep the vetted addresses themselves so the client never resolves
          # the hostname a second time. A cached nil records a refused host.
          private def public_addresses(host : String, timeout : Time::Span) : Array(String)?
            host = host.downcase
            @public_addresses_mutex.synchronize do
              return @public_addresses[host] if @public_addresses.has_key?(host)
            end
            addresses = resolve_public_addresses(host, timeout)
            @public_addresses_mutex.synchronize { @public_addresses[host] = addresses }
          end

          private def resolve_public_addresses(host : String, timeout : Time::Span) : Array(String)?
            name = host.rchop('.')
            return if name == "localhost" || name.ends_with?(".local") || name.ends_with?(".internal")

            addresses = Socket::Addrinfo.tcp(host, 0, timeout: timeout).map(&.ip_address)
            return if addresses.empty? || addresses.any? { |ip| private_ip_address?(ip) }
            addresses.map(&.address).uniq!
          end

          # Same classifier as a privacy-mode fetch. The stdlib predicates miss
          # CGNAT, benchmarking, multicast, and IPv4 embedded in 6to4, NAT64,
          # Teredo, and IPv4-compatible addresses.
          private def private_ip_address?(ip : Socket::IPAddress) : Bool
            Hwaro::Core::Build::Privacy.internal_address?(ip)
          end
        end
      end
    end
  end
end
