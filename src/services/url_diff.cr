require "json"
require "../core/build/builder"
require "../utils/text_utils"

module Hwaro
  module Services
    class UrlDiff
      alias Route = Core::Build::Builder::PlannedUrl

      private record ManifestEntry, url : String, kind : String, source : String? do
        include JSON::Serializable
      end

      private record Manifest, count : Int32, urls : Array(ManifestEntry) do
        include JSON::Serializable
      end

      record Change, url : String, kind : String, source : String?, target : String? = nil do
        include JSON::Serializable

        def self.from(route : Route, target : String? = nil) : self
          new(route.url, route.kind, route.source, target)
        end
      end

      record Report, added : Array(Change), removed : Array(Change), redirected : Array(Change) do
        include JSON::Serializable
      end

      def self.read_baseline(path : String) : Array(Route)
        unless File.info(path).file?
          raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO,
            message: "URL baseline #{path.inspect} must be a regular file.")
        end
        manifest = File.open(path) { |io| Manifest.from_json(io) }
        if manifest.count != manifest.urls.size || manifest.urls.map(&.url).to_set.size != manifest.count ||
           manifest.urls.any? { |entry| !entry.url.starts_with?('/') || entry.kind.blank? }
          raise invalid_manifest(path, "expected a count and unique site-root URLs")
        end
        manifest.urls.map { |entry| Route.new(entry.url, entry.kind, entry.source) }
      rescue ex : File::Error
        raise Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_IO,
          message: "Could not read URL baseline #{path.inspect}: #{Utils::TextUtils.strip_control(ex.message.to_s)}")
      rescue ex : JSON::ParseException | JSON::SerializableError
        raise invalid_manifest(path, ex.message || "invalid JSON")
      end

      def self.compare(baseline : Array(Route), current : Array(Route)) : Report
        before = baseline.index_by(&.url)
        after = current.index_by(&.url)
        added = current.reject { |route| before.has_key?(route.url) }
        # Suggest an alias only for a single new page or section of the same
        # kind and source. Shared sources can own several URLs.
        new_by_source = added.select { |route| route.source && route.kind.in?("page", "section") }
          .group_by { |route| {route.kind, route.source} }
        removed = [] of Change
        redirected = [] of Change

        baseline.sort_by(&.url).each do |route|
          if replacement = after[route.url]?
            if route.kind != "alias" && replacement.kind == "alias"
              redirected << Change.from(route, replacement.redirect_target)
            end
          else
            matches = new_by_source[{route.kind, route.source}]?
            target = matches && matches.size == 1 ? matches.first.url : nil
            removed << Change.from(route, target)
          end
        end

        Report.new(added.sort_by!(&.url).map { |route| Change.from(route) }, removed, redirected)
      end

      private def self.invalid_manifest(path : String, detail : String) : Hwaro::HwaroError
        Hwaro::HwaroError.new(code: Hwaro::Errors::HWARO_E_USAGE,
          message: "Invalid URL baseline #{path.inspect}: #{Utils::TextUtils.strip_control(detail)}",
          hint: "Generate the baseline with `hwaro tool urls --json`.")
      end
    end
  end
end
