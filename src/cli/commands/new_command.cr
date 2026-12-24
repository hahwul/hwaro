require "option_parser"
require "json"
require "../metadata"
require "../prompt"
require "./new_wizard"
require "../../config/options/new_options"
require "../../models/config"
require "../../services/creator"
require "../../utils/errors"
require "../../utils/source_root"
require "../../utils/logger"

module Hwaro
  module CLI
    module Commands
      class NewCommand
        # Single source of truth for command metadata
        NAME               = "new"
        DESCRIPTION        = "Create a new content file"
        POSITIONAL_ARGS    = ["path"]
        POSITIONAL_CHOICES = [] of String

        FIELD_FLAG = FlagInfo.new(short: nil, long: "--field", description: "Set a schema field (repeatable)", takes_value: true, value_hint: "KEY=VALUE")

        # Flags defined here are used both for OptionParser and completion generation
        FLAGS = [
          # Content metadata
          FlagInfo.new(short: "-t", long: "--title", description: "Content title", takes_value: true, value_hint: "TITLE"),
          FlagInfo.new(short: nil, long: "--date", description: "Content date (default: now, e.g. 2026-03-22)", takes_value: true, value_hint: "DATE"),
          FlagInfo.new(short: nil, long: "--draft", description: "Mark as draft"),
          FIELD_FLAG,
          FlagInfo.new(short: nil, long: "--tags", description: "Comma-separated tags", takes_value: true, value_hint: "TAGS"),
          FlagInfo.new(short: "-s", long: "--section", description: "Section directory (e.g. blog, docs)", takes_value: true, value_hint: "NAME"),
          FlagInfo.new(short: "-a", long: "--archetype", description: "Archetype to use", takes_value: true, value_hint: "NAME"),
          FlagInfo.new(short: nil, long: "--bundle", description: "Create a leaf-bundle directory (foo/index.md) instead of a single file"),
          FlagInfo.new(short: nil, long: "--no-bundle", description: "Create a single file (foo.md); overrides config default"),

          # Introspection
          FlagInfo.new(short: nil, long: "--list-archetypes", description: "List archetypes available in the current project and exit"),
          JSON_FLAG,

          QUIET_FLAG,
          HELP_FLAG,
        ]

        def self.metadata : CommandInfo
          CommandInfo.new(
            name: NAME,
            description: DESCRIPTION,
            flags: FLAGS,
            positional_args: POSITIONAL_ARGS,
            positional_choices: POSITIONAL_CHOICES
          )
        end

        ARCHETYPES_DIR = "archetypes"

        def run(args : Array(String))
          # Parse first so an unknown flag alongside `--list-archetypes` is
          # still rejected instead of being silently swallowed.
          options, json_output = parse_options(args)

          if @list_archetypes
            print_archetypes(json_output)
            return
          end

          # Signal json mode to the Runner so any HwaroError we raise is
          # rendered as the structured payload on stdout instead of the
          # human "Error [CODE]: …" line on stderr. Also silence the
          # `created: …` outcome line so stdout stays pure JSON.
          Runner.enable_json_mode! if json_output

          # Refuse to run outside a Hwaro project. Previously `hwaro new` would
          # happily create `content/drafts/foo.md` in any directory, so a typo
          # in `cd` (or running before `hwaro init`) silently scattered files
          # in unexpected places. Match `hwaro build`'s contract: require a
          # config.toml first.
          unless File.exists?("config.toml")
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_CONFIG,
              message: "config.toml not found in current directory",
              hint: "Run 'hwaro init' to scaffold a project, or cd into a directory containing config.toml.",
            )
          end

          # When no <path> is given, an interactive human session (TTY + color,
          # not --json / --quiet) gets a guided wizard that collects the title,
          # description, recommended path, tags, date, draft, and archetype.
          # Every non-interactive context — pipes, CI, agents, --json, --quiet —
          # keeps the fast classified usage error so scripted callers see the
          # same taxonomy (code/category/exit) as before and never block on a
          # prompt that will not be answered.
          interactive = !json_output && !Logger.quiet? && Prompt.interactive?
          raw_path = options.path
          if raw_path.nil?
            if interactive
              unless NewWizard.new.run(options, discover_archetypes)
                Logger.info "Cancelled."
                return
              end
              raw_path = options.path
            else
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: "missing <path> argument",
                hint: "Usage: hwaro new <path> [options] — run 'hwaro new --help' for details.",
              )
            end
          end

          # The wizard always sets a path on success; this guard is defensive
          # and also narrows `raw_path` to String for the pipeline below.
          return if raw_path.nil?

          # Record the trailing-separator intent before normalization strips
          # it. `hwaro new notes/` means "a page inside content/notes/", which
          # is otherwise indistinguishable from `hwaro new notes` once the
          # slash is gone — and that ambiguity made the result depend on
          # whether content/notes/ happened to exist yet.
          options.path_is_dir = raw_path.rstrip.ends_with?('/')

          # Canonicalize early so the rest of the pipeline (and the
          # `Created new content: …` log line) works with a path that
          # has no `..`, no absolute-root leak, and no double slashes.
          # Empty / absolute / content-escaping paths fail here with a
          # classified usage error instead of silently landing at an
          # unexpected filesystem location.
          # Auto-sanitize URL-unsafe characters (spaces, `!@#$%…`) in each
          # path segment so the on-disk directory also works as a clean URL
          # path once the site is built. CJK / Unicode letters, digits, and
          # the RFC 3986 unreserved ASCII set pass through untouched. We
          # surface the rewrite via `Logger.info` so the author sees what
          # landed on disk — silent transformation would be confusing.
          begin
            normalized = Services::Creator.validate_and_normalize_path!(raw_path)
            sanitized = Services::Creator.sanitize_url_path(normalized)
            # Sanitizing rewrites characters, and the rewrite can change the
            # path's *structure* (segments dropped, dots collapsing together),
            # so the structural guard must run again on the result —
            # sanitization must never be able to undo validation.
            sanitized = Services::Creator.validate_and_normalize_path!(sanitized) if sanitized != normalized
          rescue ex : ArgumentError
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_USAGE,
              message: ex.message || "Invalid <path> argument",
              hint: "Usage: hwaro new <path> [options] — run 'hwaro new --help' for details.",
            )
          end
          if sanitized != normalized
            Logger.info "Sanitized path: '#{normalized}' → '#{sanitized}' (URL-unsafe characters replaced)"
          end

          # A case-variant extension (`Foo.MD`) would slip past every
          # `ends_with?(".md")` heuristic downstream and scaffold
          # `Foo.MD.md`; the build's content scan only accepts exactly
          # `.md`, so normalize the extension and tell the author.
          if sanitized.size > 3 && sanitized[-3..].downcase == ".md" && !sanitized.ends_with?(".md")
            fixed = sanitized[0...-3] + ".md"
            Logger.info "Normalized extension: '#{sanitized}' → '#{fixed}'"
            sanitized = fixed
          end

          # --section is joined to the on-disk path just like <path>, so it
          # has to go through the same sanitizer or a space-laden --section
          # reintroduces the exact problem we just fixed for <path>.
          if section = options.section
            begin
              sanitized_section = Services::Creator.sanitize_url_path(section)
              # `sanitize_url_path` treats `.` as URL-safe, so it does NOT strip
              # `..`. The section becomes an on-disk directory under content/, so
              # run it through the same traversal guard as <path> — otherwise
              # `--section ..` writes outside content/.
              Services::Creator.validate_and_normalize_path!(File.join(sanitized_section, "x.md"))
            rescue ex : ArgumentError
              raise Hwaro::HwaroError.new(
                code: Hwaro::Errors::HWARO_E_USAGE,
                message: ex.message || "Invalid --section argument",
                hint: "Sections become directory names under content/; use ASCII letters/digits, CJK, or `- . _ ~`, and they cannot escape it with '..'.",
              )
            end
            if sanitized_section != section
              Logger.info "Sanitized section: '#{section}' → '#{sanitized_section}' (URL-unsafe characters replaced)"
              options.section = sanitized_section
            end
          end

          # Feed the sanitized path back into the Creator. The stored
          # path keeps the `content/` prefix so downstream branches that
          # check `starts_with?("content/")` take the already-rooted
          # path as-is (see Creator#run).
          options.path = sanitized

          schema_prompt = ->prompt_schema_field(Models::ContentSchemaField) if interactive
          Utils::SourceRoot.guard!(Services::Creator::CONTENT_DIR)
          created_path = Services::Creator.new.run(options, load_config_if_present, schema_prompt: schema_prompt)

          if json_output
            payload = {
              "status" => "ok",
              "path"   => created_path,
            }
            STDOUT.puts payload.to_json
          end
        rescue Services::NewContentSchema::Cancelled
          Logger.info "Cancelled."
        end

        private def prompt_schema_field(field : Models::ContentSchemaField) : String?
          label = "#{field.name} (#{field.type}#{", JSON" if field.type.in?("array", "table")})"
          if values = field.enum_values
            choices = values.map(&.inspect)
            choice = Prompt.select(label, choices, "Enter to cancel")
            return unless index = choices.index(choice)
            values[index].to_s
          else
            Prompt.ask_required(label)
          end
        end

        # Try to load `config.toml` so `hwaro new` can honour site-level
        # preferences (front matter format, default fields). A missing
        # `config.toml` is tolerated (freshly-scaffolded projects), but a
        # malformed one is surfaced as the same classified HwaroError every
        # other command raises — silent fallback would mask user typos.
        private def load_config_if_present : Models::Config?
          return unless File.exists?("config.toml")
          Models::Config.load(env: ENV["HWARO_ENV"]?.presence)
        end

        # Print archetypes found under the current project's archetypes/ dir.
        # When the directory does not exist, the list is empty (not an error).
        private def print_archetypes(json : Bool)
          entries = discover_archetypes

          if json
            mapped = entries.map { |e| {name: e[:name], path: e[:path]} }
            STDOUT.puts mapped.to_json
          else
            if entries.empty?
              Logger.result "No archetypes found."
              return
            end

            Logger.result "Available archetypes:"
            entries.each do |e|
              Logger.result "  #{e[:name].ljust(16)} #{e[:path]}"
            end
          end
        end

        private def discover_archetypes : Array(NamedTuple(name: String, path: String))
          results = [] of NamedTuple(name: String, path: String)
          return results unless Dir.exists?(ARCHETYPES_DIR)

          Dir.glob(File.join(ARCHETYPES_DIR, "**", "*.md")).sort.each do |path|
            # Strip the leading "archetypes/" segment and the ".md" suffix so
            # the name matches how users pass it via --archetype.
            prefix = "#{ARCHETYPES_DIR}/"
            rel = path.starts_with?(prefix) ? path[prefix.size..] : path
            name = rel.ends_with?(".md") ? rel[0...-3] : rel
            results << {name: name, path: path}
          end

          results
        end

        # Set by #parse_options so #run can act on `--list-archetypes` after —
        # rather than before — full option parsing.
        @list_archetypes = false

        def parse_options(args : Array(String)) : {Config::Options::NewOptions, Bool}
          path = nil.as(String?)
          title = nil.as(String?)
          archetype = nil.as(String?)
          date = nil.as(String?)
          draft = nil.as(Bool?)
          tags = [] of String
          fields = {} of String => String
          section = nil.as(String?)
          bundle = nil.as(Bool?)
          json_output = false

          OptionParser.parse(args) do |parser|
            parser.banner = "Usage: hwaro new <path> [options]"

            # Content metadata
            parser.on("-t TITLE", "--title TITLE", "Content title") { |t| title = CLI.utf8_flag!("--title", t) }
            parser.on("--date DATE", "Content date (default: now)") { |d| date = d }
            parser.on("--draft", "Mark as draft") { draft = true }
            CLI.register_flag(parser, FIELD_FLAG) do |argument|
              key, separator, value = CLI.utf8_flag!("--field", argument).partition('=')
              if key.empty? || separator.empty?
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "--field expects KEY=VALUE.",
                  hint: "Use a field name from the matching [[content.schema]] rule.",
                )
              end
              fields[key] = value
            end
            parser.on("--tags TAGS", "Comma-separated tags") { |t| tags = CLI.utf8_flag!("--tags", t).split(",").map(&.strip).reject(&.empty?) }
            parser.on("-s NAME", "--section NAME", "Section directory (e.g. blog, docs)") { |s| section = s }
            parser.on("-a NAME", "--archetype NAME", "Archetype to use") { |a| archetype = a }
            # `--bundle` / `--no-bundle` are mutually exclusive in intent but
            # OptionParser doesn't enforce that — last one wins, which matches
            # typical Unix convention.
            parser.on("--bundle", "Create a leaf-bundle directory (foo/index.md)") { bundle = true }
            parser.on("--no-bundle", "Create a single file (foo.md)") { bundle = false }
            CLI.register_flag(parser, JSON_FLAG) { |_| json_output = true }
            # Introspection (acted on by #run after parsing).
            parser.on("--list-archetypes", "List archetypes available in the current project and exit") { @list_archetypes = true }
            CLI.register_flag(parser, QUIET_FLAG) { |_| Logger.quiet = true }
            CLI.register_flag(parser, HELP_FLAG) { |_| Logger.result parser.to_s; exit }
            parser.unknown_args do |before_dash, after_dash|
              # Accept the single <path> from either side of `--` (the latter
              # lets authors create leading-dash filenames). Anything beyond
              # one positional is almost always an unquoted multi-word title
              # (`--title My Post`) — silently dropping the extras used to
              # scaffold a file the author didn't ask for, so reject instead.
              # Flag-looking leftovers (`--bogus`) are not positionals — leave
              # them for OptionParser's invalid-option error, which names the
              # actual offending flag.
              positionals = before_dash.reject(&.starts_with?('-')) + after_dash
              if positionals.size > 1
                raise Hwaro::HwaroError.new(
                  code: Hwaro::Errors::HWARO_E_USAGE,
                  message: "unexpected extra argument(s): '#{positionals[1..].join("', '")}'",
                  hint: "hwaro new takes a single <path>. Quote multi-word values, e.g. --title \"My Post\".",
                )
              end
              path = positionals.first?
            end
          end

          {Config::Options::NewOptions.new(
            path: path,
            title: title,
            archetype: archetype,
            date: date,
            draft: draft,
            tags: tags,
            fields: fields,
            section: section,
            bundle: bundle,
          ), json_output}
        end
      end
    end
  end
end
