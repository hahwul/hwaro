# Config section — [markdown_source].
#
# One file per config.toml table family: the nested config class(es) plus the
# `Config.load_*` loader(s) that read them. To add a section: create a file
# like this one, then add its property + default in config.cr, its loader to
# `SECTION_LOADERS` there, and its TOML snippet to services/config_snippets.cr.
# Parts only reopen Models / Config: no requires, no load-time statements.
module Hwaro
  module Models
    # `[markdown_source]` — publish a page's authored Markdown next to its
    # HTML, or point templates at a repository URL. Off by default.
    # See docs/content/features/markdown-source.md.
    class MarkdownSourceConfig
      enum Mode
        Copy       = 0
        Repository = 1
      end

      property enabled : Bool = false
      property mode : Mode = Mode::Copy
      # Absolute http(s) base used when `mode` is `repository`. Ignored for `copy`.
      property repository : String = ""

      def repository_mode? : Bool
        mode == Mode::Repository
      end

      # Root-relative URL of the copied file, the same shape as `page.url`
      # (no `base_url`). `/` becomes `/index.md`, `/blog/hello/` becomes
      # `/blog/hello/index.md`.
      def copy_url(page_url : String) : String
        url = page_url.starts_with?('/') ? page_url : "/#{page_url}"
        url = "#{url}/" unless url.ends_with?('/')
        "#{url}index.md"
      end

      # Absolute URL of `path` under `repository`. Strips one trailing slash
      # from the base, then encodes each path segment. "" when `path` is not
      # a content-relative Markdown path.
      def repository_url(path : String) : String
        return "" unless segments = self.class.markdown_segments(path)
        base = repository
        base = base.rchop('/') if base.ends_with?('/')
        encoded = segments.map { |segment| URI.encode_path_segment(segment) }.join('/')
        "#{base}/#{encoded}"
      end

      # Content-relative Markdown path as safe segments, or nil. Rejects an
      # empty path, a NUL, an absolute path, and `.` / `..` / empty segments
      # so the joined file cannot leave `content/`.
      def self.markdown_segments(path : String) : Array(String)?
        return if path.empty? || path.includes?('\0')
        return if Utils::PathUtils.absolute?(path)
        segments = path.split(/[\/\\]/)
        return if segments.empty?
        return if segments.any? { |segment| segment.empty? || segment == "." || segment == ".." }
        ext = File.extname(segments.last).downcase
        return unless ext == ".md" || ext == ".markdown"
        segments
      end

      # The file `path` names under `project_root/content`, or nil when no
      # authored Markdown file is there. `unsafe` is true when that file
      # resolves outside the content directory or fails
      # `PathUtils.publishable_project_source?`.
      def authored_source(path : String, project_root : String) : NamedTuple(file: String, unsafe: Bool)?
        return unless segments = self.class.markdown_segments(path)
        file = File.join([project_root, "content"] + segments)
        return unless Utils::PathUtils.file?(file)
        content_root = File.join(project_root, "content")
        safe = Utils::PathUtils.resolves_within?(file, content_root) &&
               Utils::PathUtils.publishable_project_source?(file, project_root)
        {file: file, unsafe: !safe}
      end

      def self.http_repository?(value : String) : Bool
        text = value.strip
        return false if text.empty? || text.starts_with?("//")
        uri = URI.parse(text)
        scheme = uri.scheme.try(&.downcase)
        return false unless scheme == "http" || scheme == "https"
        host = uri.host
        return false if host.nil? || host.empty?
        return false unless uri.user.nil? && uri.password.nil?
        uri.query.nil? && uri.fragment.nil?
      rescue URI::Error
        false
      end
    end
  end
end

module Hwaro
  module Models
    class Config
      private def self.load_markdown_source(config : Config)
        return unless s = config.raw["markdown_source"]?.try(&.as_h?)
        source = config.markdown_source

        source.enabled = bool_value(s["enabled"]?, source.enabled)

        if mode_any = s["mode"]?
          case mode_any.as_s?
          when "copy"
            source.mode = MarkdownSourceConfig::Mode::Copy
          when "repository"
            source.mode = MarkdownSourceConfig::Mode::Repository
          else
            raise markdown_source_config_error("[markdown_source] unknown mode #{mode_any.raw.inspect} — expected \"copy\" or \"repository\".")
          end
        end

        if repo_any = s["repository"]?
          if repo = repo_any.as_s?
            source.repository = repo.strip
          elsif source.repository_mode?
            raise markdown_source_config_error("[markdown_source] repository must be a string.")
          else
            Logger.warn "[markdown_source]: ignoring non-string repository #{repo_any.raw.inspect}; copy mode does not read it."
          end
        end

        if source.repository_mode?
          if source.repository.empty?
            raise markdown_source_config_error("[markdown_source] repository is required when mode is \"repository\".")
          end
          unless MarkdownSourceConfig.http_repository?(source.repository)
            raise markdown_source_config_error("[markdown_source] repository must be an http or https URL without userinfo, a query, or a fragment, got #{source.repository.inspect}.")
          end
        end

        s.each_key do |key|
          next if key.in?("enabled", "mode", "repository")
          Logger.warn "[markdown_source]: unknown key '#{key}' — hwaro does not read it."
        end
      end

      private def self.markdown_source_config_error(message : String) : Hwaro::HwaroError
        Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_CONFIG,
          message: message,
          hint: "[markdown_source] keys: enabled, mode (\"copy\" or \"repository\"), repository (an http or https URL with no userinfo, query, or fragment; required when mode is \"repository\").",
        )
      end
    end
  end
end
