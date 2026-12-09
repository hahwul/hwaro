require "json"
require "uri"
require "../core/build/builder"
require "../utils/build_output"

module Hwaro
  module Services
    class RedirectDiagnostics
      alias Route = Core::Build::Builder::PlannedUrl

      record Finding, rule : String, severity : String, url : String, source : String?, path : Array(String) do
        include JSON::Serializable
      end

      private record Edge, route : Route, destination : String, key : String?

      @base : URI
      @output : Utils::BuildOutput::Oracle
      @folds_case : Bool

      def initialize(@routes : Array(Route), @config : Models::Config, output_dir : String, @planned_files : Set(String), @replacements : Set(String))
        # A hostless site still has a root against which to resolve relative
        # redirects. Only a configured origin can identify absolute local URLs.
        @base = URI.parse(@config.base_url.presence || "https://hwaro.invalid")
        @output = Utils::BuildOutput.oracle(output_dir, tool: "urls --check-redirects")
        @folds_case = Utils::PathUtils.case_folding_fs?(Dir.exists?(output_dir) ? output_dir : Dir.current)
      end

      def run : Array(Finding)
        # The plan is in write order. Group alternate URLs for the same
        # file so a later non-redirect writer can replace a redirect.
        owners = {} of String => Route
        route_keys = {} of String => String
        @routes.each do |route|
          next unless file = route.output_file_key
          key = @folds_case ? Utils::PathUtils.output_fold_key(file) : file
          route_keys[file] = key
          owners[key] = route
        end
        @replacements.each do |file|
          key = @folds_case ? Utils::PathUtils.output_fold_key(file) : file
          owners.delete(key)
        end
        edges = {} of String => Edge
        owners.each do |source, route|
          next unless target = local_target(route)
          destination = nil
          file_candidates(target).each do |file|
            destination = route_keys[file]?
            break if destination || @planned_files.includes?(file)
          end
          edges[source] = Edge.new(route, target, destination)
        end

        findings = [] of Finding
        previous_output = [] of Edge
        edges.each_value do |edge|
          next if edge.key
          files = file_candidates(edge.destination)
          next if files.any?(&.in?(@planned_files))

          if files.any? { |file| artifact_file?(file) && @output.exists?(file, file_only: true) }
            previous_output << edge
          else
            findings << missing_target(edge)
          end
        end

        if @output.consulted? && (hint = @output.hint)
          Logger.warn hint
          previous_output.each { |edge| findings << missing_target(edge) }
        end
        cyclic = mark_cycles(edges, findings)
        check_chains(edges, cyclic, findings)
        findings.sort_by! { |item| {item.url, item.rule} }
      end

      private def local_target(route : Route) : String?
        return unless target = route.redirect_target
        # Alias destinations are always in the site-relative URL plan.
        return path_only(target) if route.kind == "alias"

        # The build preserves the original value for an unresolved @/ link.
        return path_only(target) if target.starts_with?("@/")
        if Content::Processors::InternalLinkResolver.has_own_origin?(target)
          return if @config.base_url.empty?
        end
        base = @base.resolve(@config.with_base_path(route.url))
        uri = base.resolve(target)
        return unless origin(uri) == origin(base)
        path = uri.path.empty? ? "/" : uri.path
        stripped = Utils::PathUtils.strip_url_base_path(path, @config.base_path)
        return if !@config.base_path.empty? && path == stripped
        stripped.empty? ? "/" : stripped
      rescue URI::Error | OverflowError
        nil
      end

      private def path_only(value : String) : String
        value.split(/[?#]/, 2).first
      end

      private def origin(uri : URI)
        scheme = uri.scheme.try(&.downcase)
        {scheme, uri.host.try(&.downcase), uri.port || (scheme == "https" ? 443 : 80)}
      end

      private def file_key(path : String) : String?
        return if path.starts_with?("@/") || path.includes?('\0') || (path.includes?('%') && URI.decode(path).includes?('\0'))
        Utils::PathUtils.output_file_key(path)
      end

      private def file_candidates(path : String) : Array(String)
        return [] of String unless key = file_key(path)
        index = Path.posix(key, "index.html").to_s
        key.empty? || path.ends_with?('/') ? [index] : [key, index]
      end

      # The plan is authoritative for pages. Built output supplies evidence
      # for other artifacts, such as a fingerprinted bundle or image variant,
      # only while the output is fresh.
      private def artifact_file?(file : String) : Bool
        extension = File.extname(file).downcase
        !extension.empty? && !extension.in?(".html", ".htm")
      end

      private def missing_target(edge : Edge) : Finding
        finding(edge.route, "redirect-target-missing", "error", [edge.route.url, edge.destination])
      end

      # A redirect graph has at most one outgoing edge per route. A node
      # revisited during the same walk closes a cycle. Memoize the result
      # through its incoming path so later starts don't re-report the loop.
      private def mark_cycles(edges : Hash(String, Edge), findings : Array(Finding)) : Hash(String, Bool)
        ends_in_cycle = {} of String => Bool
        edges.each_key do |start|
          next if ends_in_cycle.has_key?(start)
          order = [] of String
          positions = {} of String => Int32
          key : String? = start
          while current_key = key
            break if ends_in_cycle.has_key?(current_key)
            edge = edges[current_key]?
            break unless edge
            if index = positions[current_key]?
              cycle = order[index..]
              first = cycle.each_with_index.min_by { |member, _| edges[member].route.url }[1]
              cycle = cycle.rotate(first)
              trace = cycle.map { |member| edges[member].route.url }
              trace << trace.first
              findings << finding(edges[cycle.first].route, "redirect-cycle", "error", trace)
              ends_in_cycle[current_key] = true
              break
            end
            positions[current_key] = order.size
            order << current_key
            key = edge.key
          end
          cyclic = key.try { |member| ends_in_cycle[member]? } || false
          order.each { |member| ends_in_cycle[member] = cyclic }
        end
        ends_in_cycle
      end

      private def check_chains(edges : Hash(String, Edge), cyclic : Hash(String, Bool), findings : Array(Finding)) : Nil
        incoming = edges.each_value.compact_map(&.key).to_set
        edges.each do |key, edge|
          target = edge.key
          next if target.nil? || incoming.includes?(key) || cyclic[key]? || !edges.has_key?(target)
          trace = [edge.route.url]
          current = edge
          while (next_key = current.key) && (next_edge = edges[next_key]?)
            trace << next_edge.route.url
            current = next_edge
          end
          trace << current.destination
          findings << finding(edge.route, "redirect-chain", "warning", trace)
        end
      end

      private def finding(route : Route, rule : String, severity : String, path : Array(String)) : Finding
        Finding.new(rule, severity, route.url.scrub, route.source.try(&.scrub), path.map(&.scrub))
      end
    end
  end
end
