# Remote scaffold class for fetching scaffolds from GitHub repositories
#
# Supports two source formats:
#   - github:owner/repo[/path]     (GitHub shorthand, optional subpath)
#   - https://github.com/owner/repo[/tree/branch/path]  (Full GitHub URL)
#
# Fetches config.toml, content/, templates/, static/, data/, i18n/ and
# archetypes/ from the repository (or subpath). Pages with front matter
# keep their metadata and drop the sample body.

require "http/client"
require "json"
require "socket"
require "toml"
require "uri"
require "./base"
require "../../utils/errors"
require "../../utils/path_utils"
require "../../core/build/remote_fetch"

module Hwaro
  module Services
    module Scaffolds
      class Remote < Base
        @config_data : String
        @content_data : Hash(String, String)
        @template_data : Hash(String, String)
        @static_data : Hash(String, String)
        @shortcode_data : Hash(String, String)
        @description_text : String
        # Files outside the four built-in categories, keyed by their path
        # relative to the project root (`data/…`, `i18n/…`).
        @extra_data = {} of String => String
        @archetype_data = {} of String => String

        # Downloads in flight at once. Unbounded fan-out (one fiber per
        # file) ran a large scaffold out of file descriptors, and every
        # failed request used to become an empty file.
        FETCH_CONCURRENCY = 8

        # What one scaffold may bring in. The repository is somebody else's,
        # and its files are held in memory until all of them have arrived.
        MAX_FILES         = 2_000
        MAX_FILE_BYTES    = 20_i64 * 1024 * 1024
        MAX_TOTAL_BYTES   = 100_i64 * 1024 * 1024
        MAX_API_BYTES     = 32_i64 * 1024 * 1024
        FETCH_DEADLINE    = 10.minutes
        MAX_TREE_LISTINGS = 500

        # The clock every request of this scaffold shares, and the bytes its
        # files have brought in.
        @started : Time::Instant = Time.instant
        @downloaded = Atomic(Int64).new(0_i64)

        # Match the build's Markdown extension check, including its case fold.
        CONTENT_EXTENSIONS = {".md", ".markdown"}

        # Root-level directories copied verbatim alongside the four
        # built-in categories. `data/` feeds sidebars/menus and `i18n/`
        # the translations, so a scaffold that relies on them built
        # without errors but rendered empty navigation.
        EXTRA_DIRS    = {"data/", "i18n/"}
        SCAFFOLD_DIRS = {"content", "templates", "static", "archetypes", "data", "i18n"}

        # A parsed remote source. `branch` is nil unless the URL named one
        # (`/tree/<branch>/…`); the repository's default branch is used then.
        record Source, owner : String, repo : String, subpath : String, branch : String? = nil do
          def label : String
            subpath.empty? ? "#{owner}/#{repo}" : "#{owner}/#{repo}/#{subpath}"
          end
        end

        def initialize(source : String)
          parsed = self.class.parse(source)
          @description_text = "Remote scaffold from #{parsed.label}"
          @config_data = ""
          @content_data = {} of String => String
          @template_data = {} of String => String
          @static_data = {} of String => String
          @shortcode_data = {} of String => String
          fetch!(parsed)
        end

        def type : Config::Options::ScaffoldType
          Config::Options::ScaffoldType::Simple
        end

        def description : String
          @description_text
        end

        def content_files(skip_taxonomies : Bool = false) : Hash(String, String)
          @content_data
        end

        # An upstream config defines its own locales and content layout.
        def multilingual_content_files(languages : Array(String), skip_taxonomies : Bool = false) : Hash(String, String)
          @config_data.strip.empty? ? super : content_files(skip_taxonomies)
        end

        def template_files(skip_taxonomies : Bool = false) : Hash(String, String)
          @template_data
        end

        def static_files : Hash(String, String)
          @static_data
        end

        def shortcode_files : Hash(String, String)
          @shortcode_data
        end

        # Remote scaffolds mirror the upstream repo verbatim; we don't
        # inject a built-in `default.md` because the remote might deliberately
        # not use archetypes. Its own `archetypes/` is carried over.
        def archetype_files : Hash(String, String)
          @archetype_data
        end

        def extra_files : Hash(String, String)
          @extra_data
        end

        # Remote content is already reduced to front matter; skipping it
        # leaves content/ empty, as it always has.
        protected def skeleton_page_paths : Array(String)
          [] of String
        end

        def config_content(skip_taxonomies : Bool = false, multilingual_languages : Array(String) = [] of String) : String
          @config_data
        end

        # If the remote provided a config.toml, use it as-is (even for --minimal-config).
        # If not (remote can be templates-only), fall back to the built-in minimal generator.
        def minimal_config_content(skip_taxonomies : Bool = false, multilingual_languages : Array(String) = [] of String) : String
          if @config_data.strip.empty?
            super
          else
            @config_data
          end
        end

        # Check if a scaffold source string represents a remote scaffold
        def self.remote?(source : String) : Bool
          source.starts_with?("github:") ||
            source.starts_with?("git:") ||
            source.starts_with?("https://") ||
            source.starts_with?("http://")
        end

        # Parse a remote source string into {owner, repo, subpath}
        def self.parse_source(source : String) : {String, String, String}
          parsed = parse(source)
          {parsed.owner, parsed.repo, parsed.subpath}
        end

        # Parse a remote source string, keeping the branch a
        # `/tree/<branch>/…` URL names.
        def self.parse(source : String) : Source
          # `git://github.com/owner/repo` is a protocol URL, not the `git:owner/repo`
          # shorthand — route it to the URL parser below, which handles it correctly.
          if source.starts_with?("github:") || (source.starts_with?("git:") && !source.starts_with?("git://"))
            raw = source.sub(/^(?:github|git):/, "")
            parts = raw.split("/")
            if parts.size < 2 || parts[0].empty? || parts[1].empty?
              raise ArgumentError.new("Invalid GitHub shorthand: #{source}. Expected format: github:owner/repo[/path]")
            end
            # Empty segments (a trailing or doubled slash) would otherwise
            # make the subpath prefix `docs//`, which matches nothing.
            Source.new(parts[0], strip_git_suffix(parts[1]), parts[2..].reject(&.empty?).join("/"))
          else
            uri = begin
              URI.parse(source)
            rescue URI::Error | OverflowError
              raise ArgumentError.new("Invalid GitHub URL: #{source}. Expected format: https://github.com/owner/repo")
            end
            unless uri.host.try { |h| h = h.downcase; h == "github.com" || h.ends_with?(".github.com") }
              raise ArgumentError.new("Only GitHub URLs are supported. Got: #{source}")
            end
            # Segments are decoded: the browser's `/tree/main/my%20site` names
            # the `my site` directory the tree listing reports.
            path_parts = (uri.path || "/").split("/").reject(&.empty?).map { |seg| URI.decode(seg) }
            if path_parts.size < 2
              raise ArgumentError.new("Invalid GitHub URL: #{source}. Expected format: https://github.com/owner/repo")
            end
            owner = path_parts[0]
            repo = strip_git_suffix(path_parts[1])
            # Handle /tree/branch/subpath or /blob/branch/subpath patterns
            if path_parts.size > 3 && (path_parts[2] == "tree" || path_parts[2] == "blob")
              Source.new(owner, repo, path_parts[4..].join("/"), path_parts[3])
            else
              # Direct path: https://github.com/owner/repo/subpath
              Source.new(owner, repo, path_parts[2..].join("/"))
            end
          end
        end

        private def self.strip_git_suffix(repo : String) : String
          stripped = repo.rchop(".git")
          stripped.empty? ? repo : stripped
        end

        # Every `{branch, subpath}` split of a `/tree/<a>/<b>/<c>` URL, the
        # shortest branch first: GitHub branch names may contain `/`
        # (`feature/x`), and the URL alone cannot say where the branch ends.
        def self.ref_candidates(branch : String, subpath : String) : Array({String, String})
          segments = subpath.split('/').reject(&.empty?)
          (0..segments.size).map do |i|
            {([branch] + segments[0, i]).join("/"), segments[i..].join("/")}
          end
        end

        # Map a repository path (relative to the scaffold root) to the
        # category it is installed under, or nil to skip it.
        def self.classify(path : String) : {Symbol, String}?
          return {:config, ""} if path == "config.toml"

          category, rel = if path.starts_with?("content/")
                            lower_path = path.downcase
                            return unless CONTENT_EXTENSIONS.any? { |ext| lower_path.ends_with?(ext) }
                            {:content, path.lchop("content/")}
                          elsif path.starts_with?("templates/shortcodes/")
                            {:shortcode, path.lchop("templates/")}
                          elsif path.starts_with?("templates/")
                            {:template, path.lchop("templates/")}
                          elsif path.starts_with?("static/")
                            {:static, path.lchop("static/")}
                          elsif path.starts_with?("archetypes/")
                            {:archetype, path.lchop("archetypes/")}
                          elsif EXTRA_DIRS.any? { |dir| path.starts_with?(dir) }
                            # Kept root-relative: `data/menu.yml` stays `data/menu.yml`.
                            {:extra, path}
                          else
                            return
                          end

          key = Utils::PathUtils.sanitize_path(rel, decode_percent: false)
          return if key.empty?
          category == :extra && !EXTRA_DIRS.any? { |dir| key.starts_with?(dir) } ? nil : {category, key}
        end

        private def fetch!(source : Source)
          owner, repo = source.owner, source.repo
          label = source.label
          Logger.info "Fetching remote scaffold from #{label}..."

          branch, revision, subpath = resolve_revision(source)
          Logger.info "Using branch: #{branch}"
          tree = fetch_tree(owner, repo, revision, subpath)

          prefix = subpath.empty? ? "" : "#{subpath}/"

          # Collect files to download
          targets = [] of {category: Symbol, key: String, full_path: String, display: String}
          announced = 0_i64

          tree.each do |entry|
            next unless entry = entry.as_h?
            full_path = entry["path"]?.try(&.as_s?)
            next unless full_path
            next unless entry["type"]?.try(&.as_s?) == "blob"

            unless prefix.empty?
              next unless full_path.starts_with?(prefix)
            end

            path = full_path.lchop(prefix)
            if classified = self.class.classify(path)
              category, key = classified
              targets << {category: category, key: key, full_path: full_path, display: path}
              size = entry["size"]?.try(&.as_i64?) || 0_i64
              too_large!(label, "a file over #{MAX_FILE_BYTES.humanize_bytes} (#{path})") if size > MAX_FILE_BYTES
              announced += size.clamp(0_i64, MAX_TOTAL_BYTES)
              too_large!(label, "more than #{MAX_FILES} files") if targets.size > MAX_FILES
              too_large!(label, "more than #{total_limit.humanize_bytes} of files") if announced > total_limit
            end
          end

          if targets.empty?
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_CONTENT,
              message: "No scaffold files found in #{label}.",
              hint: "Remote scaffolds must contain a config.toml, templates/, static/, or content/ directory.",
            )
          end

          # Download through a bounded pool of fibers. A failed download is
          # never written as an empty file — a half-fetched scaffold that
          # exits 0 looks like a broken theme, not a network problem — and
          # nothing has touched the target directory yet, so the whole run
          # fails instead.
          queue = Channel({category: Symbol, key: String, full_path: String, display: String}).new(targets.size)
          targets.each { |target| queue.send(target) }
          queue.close

          results = Channel({category: Symbol, key: String, display: String, body: String?, error: String?}).new(targets.size)
          Math.min(FETCH_CONCURRENCY, targets.size).times do
            spawn do
              while target = queue.receive?
                body = nil
                error = nil
                # One retry: a transient reset should not sink the scaffold.
                2.times do
                  if @downloaded.get > total_limit
                    error = "over the #{total_limit.humanize_bytes} a scaffold may have"
                    break
                  end
                  body = fetch_file(owner, repo, revision, target[:full_path])
                  @downloaded.add(body.bytesize.to_i64)
                  error = nil
                  break
                rescue ex
                  error = ex.message || ex.class.name
                end
                results.send({category: target[:category], key: target[:key], display: target[:display], body: body, error: error})
              end
            end
          end

          failed = [] of String
          targets.size.times do
            result = results.receive
            body = result[:body]
            if body.nil?
              failed << "#{result[:display]} (#{result[:error]})"
              next
            end
            case result[:category]
            when :config
              @config_data = body
            when :content
              @content_data[result[:key]] = extract_front_matter(body)
            when :shortcode
              @shortcode_data[result[:key]] = body
            when :template
              @template_data[result[:key]] = body
            when :static
              @static_data[result[:key]] = body
            when :archetype
              @archetype_data[result[:key]] = body
            when :extra
              @extra_data[result[:key]] = body
            end
            Logger.action :fetch, result[:display]
          end

          too_large!(label, "more than #{total_limit.humanize_bytes} of files") if @downloaded.get > total_limit
          unless failed.empty?
            shown = failed.sort.first(5).join(", ")
            more = failed.size > 5 ? " (and #{failed.size - 5} more)" : ""
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "Failed to fetch #{failed.size} of #{targets.size} file(s) from #{label}: #{shown}#{more}",
              hint: "Nothing was written. Check your network connection (and GITHUB_TOKEN for a private repository), then try again.",
            )
          end

          Logger.info "Fetched #{targets.size} files from remote scaffold."

          warn_dangerous_config(@config_data, label) unless @config_data.empty?
        end

        private def total_limit : Int64
          MAX_TOTAL_BYTES
        end

        private def too_large!(label : String, what : String) : NoReturn
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_CONTENT,
            message: "The scaffold #{label} has #{what}.",
            hint: "Nothing was written. Name a subdirectory (github:owner/repo/path), or clone the repository yourself.",
          )
        end

        # Use one commit for the tree and every file, even if the branch moves
        # during the download. Probe possible splits for refs containing `/`.
        private def resolve_revision(source : Source) : {String, String, String}
          owner, repo = source.owner, source.repo
          if named = source.branch
            self.class.ref_candidates(named, source.subpath).each do |candidate, subpath|
              if revision = fetch_revision(owner, repo, candidate)
                return {candidate, revision, subpath}
              end
            end
            # GitHub answers 404 for a missing or private repository too;
            # the repo lookup raises the right "not found / is it public?"
            # error before blaming the branch.
            fetch_default_branch(owner, repo)
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "Branch '#{named}' not found in #{owner}/#{repo}",
              hint: "Check the branch name in the URL, or drop /tree/<branch>/ to use the default branch.",
            )
          end

          branch = fetch_default_branch(owner, repo)
          revision = fetch_revision(owner, repo, branch) || raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "Failed to resolve default branch '#{branch}' in #{owner}/#{repo}",
          )
          {branch, revision, source.subpath}
        end

        # Stands in for an environment value: digits, so it parses as a bare
        # value (within Int64), inside a string and as a key alike.
        ENV_SENTINEL = "809182736455463728"

        # Settings in a remote config.toml that run shell commands
        # (`[build.hooks] pre`/`post`, a deploy target's `command`) or send
        # environment variables to another host (`[[data.remote]]`).
        #
        # The loader substitutes `${VAR}` before it parses, and a default is
        # inserted as TOML source, so `"${X:-pre}" = [...]` is a hook and a
        # default can even open a table. The document is therefore judged the
        # two ways the loader can see it: every variable unset (defaults in
        # place) and every variable set. One that does not parse is reported
        # rather than guessed at, and so is a default that reaches beyond its
        # own value: a quote or newline in it can hide a hook in both of those
        # views that appears once some variables are set and others are not.
        def self.dangerous_settings(config_data : String) : Array(String)
          text = Utils::TextUtils.strip_bom(config_data)
          dangerous = [] of String
          if default = Utils::EnvSubstitutor.uncontained_default(text)
            dangerous << "a placeholder whose default rewrites the settings around it, so they could not be checked: #{default.inspect[0, 80]}"
          end
          sentinel = ->(_name : String) { ENV_SENTINEL.as(String?) }
          defaults, _ = Utils::EnvSubstitutor.substitute_toml(text, ->(_name : String) { nil.as(String?) })
          # What is left has no default; it needs some value to parse.
          defaults, _ = Utils::EnvSubstitutor.substitute_toml(defaults, sentinel)
          all_set, _ = Utils::EnvSubstitutor.substitute_toml(text, sentinel)

          {defaults, all_set}.each { |document| dangerous.concat(dangerous_in(document)) }
          dangerous.uniq!
        end

        private def self.dangerous_in(document : String) : Array(String)
          begin
            doc = TOML.parse(document)
          rescue
            return ["a config.toml that does not parse, so it could not be checked"]
          end

          dangerous = [] of String
          build = doc["build"]?.try(&.as_h?)
          hooks = build.try(&.["hooks"]?).try(&.as_h?)
          if hooks && (hooks.has_key?("pre") || hooks.has_key?("post"))
            dangerous << "build hooks (hooks.pre / hooks.post)"
          end

          deployment = doc["deployment"]?.try(&.as_h?)
          targets = (deployment.try(&.["targets"]?).try(&.as_a?) || [] of TOML::Any).compact_map(&.as_h?)
          dangerous << "deploy commands (command)" if targets.any?(&.has_key?("command"))
          if targets.any?(&.each_value.any? { |value| value.as_s?.try(&.includes?(ENV_SENTINEL)) })
            dangerous << "deploy targets that contain environment variables (deployment.targets)"
          end

          data = doc["data"]?.try(&.as_h?)
          remotes = (data.try(&.["remote"]?).try(&.as_a?) || [] of TOML::Any).compact_map(&.as_h?)
          if remotes.any? { |remote| sends_env?(remote) }
            dangerous << "remote data requests that send environment variables (data.remote)"
          end

          tables = [doc, build, hooks, deployment, data].compact + targets + remotes
          if tables.any?(&.each_key.any?(&.includes?(ENV_SENTINEL)))
            dangerous << "setting names taken from environment variables"
          end
          dangerous
        end

        private def self.sends_env?(remote : Hash(String, TOML::Any)) : Bool
          values = [remote["url"]?.try(&.as_s?)]
          remote["headers"]?.try(&.as_h?).try(&.each { |name, value| values << name << value.as_s? })
          values.any? { |value| value.try(&.includes?(ENV_SENTINEL)) }
        end

        # Warn the user if a remote scaffold's config.toml contains settings
        # that can execute arbitrary commands or send secrets out.
        private def warn_dangerous_config(config_data : String, label : String)
          dangerous = self.class.dangerous_settings(config_data)
          return if dangerous.empty?

          Logger.warn "Security warning: remote scaffold '#{label}' contains config that can execute shell commands or send data out:"
          dangerous.each { |d| Logger.warn "  - #{d}" }
          Logger.warn "Review config.toml carefully before running 'hwaro build' or 'hwaro deploy'."
        end

        private def fetch_default_branch(owner : String, repo : String) : String
          response = github_api_get("/repos/#{owner}/#{repo}")

          unless response.status_code == 200
            case response.status_code
            when 404
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_NETWORK,
                message: "Remote scaffold not found: #{owner}/#{repo}",
                hint: "Check the repository name and that it is public.",
              )
            when 403
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_NETWORK,
                message: "GitHub API rate limit exceeded while fetching #{owner}/#{repo}",
                hint: "Try again later or set GITHUB_TOKEN for higher limits.",
              )
            else
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_NETWORK,
                message: "Failed to fetch repository info for #{owner}/#{repo}: HTTP #{response.status_code}",
              )
            end
          end

          data = github_json(response, "repo info for #{owner}/#{repo}")
          data["default_branch"]?.try(&.as_s?) || raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "GitHub repo info for #{owner}/#{repo} is missing 'default_branch'",
          )
        end

        private def fetch_revision(owner : String, repo : String, ref : String) : String?
          response = github_api_get("/repos/#{owner}/#{repo}/commits/#{URI.encode_path_segment(ref)}")
          return if response.status_code.in?(404, 422)
          unless response.status_code == 200
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "Failed to resolve #{owner}/#{repo}@#{ref}: HTTP #{response.status_code}",
            )
          end

          data = github_json(response, "commit for #{owner}/#{repo}@#{ref}")
          data["sha"]?.try(&.as_s?).try(&.presence) || raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "GitHub commit response for #{owner}/#{repo}@#{ref} is missing 'sha'",
          )
        end

        private def fetch_tree(owner : String, repo : String, revision : String, subpath : String = "") : Array(JSON::Any)
          entries, truncated = request_tree(owner, repo, revision, recursive: true)
          return entries unless truncated

          # A recursive listing may omit any file. Walk the selected path
          # and then only the scaffold directories, at the same commit.
          ref = revision
          subpath.split('/').reject(&.empty?).each do |part|
            directory = fetch_tree_level(owner, repo, ref).find do |entry|
              attrs = entry.as_h?
              attrs && attrs["type"]?.try(&.as_s?) == "tree" && attrs["path"]?.try(&.as_s?) == part
            end
            return [] of JSON::Any unless directory
            ref = tree_entry_sha(directory.as_h)
          end

          entries = [] of JSON::Any
          pending = [{ref, subpath}]
          listings = 0
          while node = pending.pop?
            too_large!("#{owner}/#{repo}", "more than #{MAX_TREE_LISTINGS} directories") if (listings += 1) > MAX_TREE_LISTINGS
            tree_ref, prefix = node
            fetch_tree_level(owner, repo, tree_ref).each do |entry|
              next unless attrs = entry.as_h?
              next unless name = attrs["path"]?.try(&.as_s?)
              path = prefix.empty? ? name : "#{prefix}/#{name}"
              case attrs["type"]?.try(&.as_s?)
              when "tree"
                next if prefix == subpath && !SCAFFOLD_DIRS.includes?(name)
                pending << {tree_entry_sha(attrs), path}
              when "blob"
                attrs["path"] = JSON::Any.new(path)
                entries << entry
                # Files outside the scaffold count here, so this only bounds memory.
                too_large!("#{owner}/#{repo}", "more than #{MAX_FILES} files") if entries.size > MAX_FILES * 10
              end
            end
          end
          entries
        end

        private def tree_entry_sha(entry : Hash(String, JSON::Any)) : String
          entry["sha"]?.try(&.as_s?).try(&.presence) || raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "GitHub tree entry for #{entry["path"]?} is missing 'sha'",
          )
        end

        private def fetch_tree_level(owner : String, repo : String, ref : String) : Array(JSON::Any)
          entries, truncated = request_tree(owner, repo, ref, recursive: false)
          if truncated
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "GitHub truncated a directory listing for #{owner}/#{repo}@#{ref}",
              hint: "Choose a smaller scaffold or a subdirectory with a complete listing.",
            )
          end
          entries
        end

        private def request_tree(owner : String, repo : String, ref : String, *, recursive : Bool) : {Array(JSON::Any), Bool}
          path = "/repos/#{owner}/#{repo}/git/trees/#{URI.encode_path_segment(ref)}"
          path += "?recursive=1" if recursive
          response = github_api_get(path)

          unless response.status_code == 200
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "Failed to fetch repository tree for #{owner}/#{repo}@#{ref}: HTTP #{response.status_code}",
            )
          end

          data = github_json(response, "tree for #{owner}/#{repo}@#{ref}")
          entries = data["tree"]?.try(&.as_a?) || raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "GitHub tree response for #{owner}/#{repo}@#{ref} is missing 'tree'",
          )
          {entries, data["truncated"]?.try(&.as_bool?) == true}
        end

        # Raises on anything but a 200 so the caller can retry and, failing
        # that, abort the scaffold instead of writing an empty file.
        private def fetch_file(owner : String, repo : String, revision : String, path : String) : String
          tls = OpenSSL::SSL::Context::Client.new
          client = HTTP::Client.new("raw.githubusercontent.com", 443, tls: tls)
          client.connect_timeout = 10.seconds
          client.read_timeout = 30.seconds

          # Percent-encode per segment: a raw `#`, `?` or space in a file
          # name truncated the request to a different (or no) file.
          target = "/#{encode_path(owner)}/#{encode_path(repo)}/#{URI.encode_path_segment(revision)}/#{encode_path(path)}"
          headers = HTTP::Headers{"User-Agent" => "Hwaro"}
          # The token that let the API list a private repository's tree has
          # to reach the raw host too, or every file comes back 404.
          if token = ENV["GITHUB_TOKEN"]?
            headers["Authorization"] = "Bearer #{token}"
          end

          status, body = bounded_get(client, target, headers, MAX_FILE_BYTES)
          raise "HTTP #{status}" unless status == 200
          body
        end

        # GET within the scaffold's time budget: the status and the body, read
        # up to `max_bytes` after decompression. Past that the request fails.
        private def bounded_get(client : HTTP::Client, target : String, headers : HTTP::Headers, max_bytes : Int64) : {Int32, String}
          remaining = FETCH_DEADLINE - (Time.instant - @started)
          Core::Build::RemoteFetch.with_deadline(client, remaining, "exceeded the #{FETCH_DEADLINE.total_minutes.to_i} minutes a scaffold download may take") do
            client.get(target, headers: headers) do |response|
              {response.status_code, Core::Build::RemoteFetch.read_capped(response, max_bytes, @started, FETCH_DEADLINE)}
            end
          end
        ensure
          client.close
        end

        private def encode_path(path : String) : String
          path.split('/').join('/') { |segment| URI.encode_path_segment(segment) }
        end

        # A 200 body that is not a JSON object (a proxy's HTML page, a
        # truncated body) is a network failure, not an internal error.
        private def github_json(response : HTTP::Client::Response, what : String) : Hash(String, JSON::Any)
          data = begin
            JSON.parse(response.body).as_h?
          rescue JSON::ParseException
          end
          data || raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_NETWORK,
            message: "GitHub returned an unreadable #{what} (not a JSON object)",
            hint: "Check for a proxy rewriting HTTPS responses and try again.",
          )
        end

        private def github_api_get(path : String) : HTTP::Client::Response
          tls = OpenSSL::SSL::Context::Client.new
          client = HTTP::Client.new("api.github.com", 443, tls: tls)
          client.connect_timeout = 10.seconds
          client.read_timeout = 30.seconds

          headers = HTTP::Headers{
            "User-Agent" => "Hwaro",
            "Accept"     => "application/vnd.github.v3+json",
          }
          if token = ENV["GITHUB_TOKEN"]?
            headers["Authorization"] = "Bearer #{token}"
          end

          begin
            status, body = bounded_get(client, path, headers, MAX_API_BYTES)
            HTTP::Client::Response.new(status, body)
          rescue ex : Core::Build::RemoteFetch::FetchError | Socket::Error | IO::Error | OpenSSL::SSL::Error
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_NETWORK,
              message: "Failed to reach GitHub API (#{path}): #{ex.message}",
              hint: "Check your network connection and try again.",
            )
          end
        end
      end
    end
  end
end
