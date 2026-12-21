# Tool command - Parent command for various utility tools
#
# This command serves as a container for utility subcommands.
# Usage:
#   hwaro tool <subcommand> [options]
#
# Available subcommands:
#   convert       - Convert frontmatter between YAML and TOML formats
#   list          - List content files by status
#   check-links   - Check for dead links
#   stats         - Show content statistics
#   urls          - Preview the URLs a build would publish
#   graph         - List body links and pages with no incoming links
#   explain-template - Explain which layout a page uses
#   validate      - Validate content frontmatter and markup
#   unused-assets - Find unreferenced static files
#   platform      - Generate hosting platform config files
#   import        - Import content from other systems
#   export        - Export content to other platforms
#   agents-md     - Generate or update AGENTS.md file

require "option_parser"
require "../metadata"
require "./tool/convert_command"
require "./tool/list_command"
require "./tool/deadlink_command"
require "./tool/platform_command"
require "./tool/import_command"
require "./tool/export_command"
require "./tool/stats_command"
require "./tool/validate_command"
require "./tool/unused_assets_command"
require "./tool/agents_md_command"
require "./tool/urls_command"
require "./tool/explain_template_command"
require "./tool/graph_command"
require "../../utils/errors"
require "../../utils/logger"
require "../../utils/command_suggester"

module Hwaro
  module CLI
    module Commands
      class ToolCommand
        # Single source of truth for command metadata
        NAME               = "tool"
        DESCRIPTION        = "Utility tools (stats, validate, export, import, ...)"
        POSITIONAL_ARGS    = [] of String
        POSITIONAL_CHOICES = [] of String

        FLAGS = [
          QUIET_FLAG,
          HELP_FLAG,
        ]

        # Subcommand registry - single registration point for dispatch and metadata
        @@sub_handlers = {} of String => Proc(Array(String), Nil)
        @@sub_metadata = [] of CommandInfo

        private def self.register_sub(metadata : CommandInfo, &handler : Array(String) -> Nil)
          @@sub_handlers[metadata.name] = handler
          @@sub_metadata << metadata
        end

        # Register all subcommands
        register_sub(Tool::ConvertCommand.metadata) { |args| Tool::ConvertCommand.new.run(args) }
        register_sub(Tool::ListCommand.metadata) { |args| Tool::ListCommand.new.run(args) }
        register_sub(Tool::DeadlinkCommand.metadata) { |args| Tool::DeadlinkCommand.new.run(args) }
        register_sub(Tool::PlatformCommand.metadata) { |args| Tool::PlatformCommand.new.run(args) }
        register_sub(Tool::ImportCommand.metadata) { |args| Tool::ImportCommand.new.run(args) }
        register_sub(Tool::ExportCommand.metadata) { |args| Tool::ExportCommand.new.run(args) }
        register_sub(Tool::StatsCommand.metadata) { |args| Tool::StatsCommand.new.run(args) }
        register_sub(Tool::ValidateCommand.metadata) { |args| Tool::ValidateCommand.new.run(args) }
        register_sub(Tool::UnusedAssetsCommand.metadata) { |args| Tool::UnusedAssetsCommand.new.run(args) }
        register_sub(Tool::AgentsMdCommand.metadata) { |args| Tool::AgentsMdCommand.new.run(args) }
        register_sub(Tool::UrlsCommand.metadata) { |args| Tool::UrlsCommand.new.run(args) }
        register_sub(Tool::ExplainTemplateCommand.metadata) { |args| Tool::ExplainTemplateCommand.new.run(args) }
        register_sub(Tool::GraphCommand.metadata) { |args| Tool::GraphCommand.new.run(args) }

        def self.subcommands : Array(CommandInfo)
          @@sub_metadata
        end

        def self.metadata : CommandInfo
          CommandInfo.new(
            name: NAME,
            description: DESCRIPTION,
            flags: FLAGS,
            subcommands: subcommands,
            positional_args: POSITIONAL_ARGS,
            positional_choices: POSITIONAL_CHOICES
          )
        end

        def run(args : Array(String))
          # A missing subcommand is a usage error like any other: the bare
          # `exit(1)` gave scripts the generic exit code and no
          # `HWARO_E_USAGE` line (the same fix `hwaro completion` got).
          if args.empty?
            Logger.to_stderr { print_help }
            raise Hwaro::HwaroError.new(
              code: Hwaro::Errors::HWARO_E_USAGE,
              message: "missing <subcommand> argument",
              hint: "Usage: hwaro tool <subcommand> — run 'hwaro tool --help' to see all subcommands.",
            )
          end

          subcommand = args.shift

          case subcommand
          when "-h", "--help", "help"
            print_help
          else
            if handler = @@sub_handlers[subcommand]?
              handler.call(args)
            else
              ToolCommand.report_unknown_subcommand(subcommand, args)
            end
          end
        end

        # Raise a classified usage error for an unknown `tool <subcommand>`,
        # mirroring the top-level Runner behavior. The `Did you mean …`
        # suggestion is printed to stderr in text mode only; the final
        # `Error [HWARO_E_USAGE]: …` line (and the help hint) come from the
        # Runner's shared `emit_hwaro_error` path.
        def self.report_unknown_subcommand(subcommand : String, args : Array(String) = [] of String)
          json_mode = Runner.json_flag?(args)
          unless json_mode
            candidates = ToolCommand.subcommands.map(&.name)
            if suggestion = Utils::CommandSuggester.suggest(subcommand, candidates)
              STDERR.puts "Did you mean '#{suggestion}'?"
            end
          end
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "unknown command 'tool #{subcommand}'",
            hint: "Run 'hwaro tool --help' to see all subcommands.",
          )
        end

        # Category display order and membership for help output
        CATEGORIES = {
          "Content" => ["list", "convert", "check-links", "stats", "validate", "unused-assets", "urls", "explain-template", "graph"],
          "Site"    => ["platform", "import", "export", "agents-md"],
        }

        private def print_help
          visible = ToolCommand.subcommands
          sub_by_name = visible.index_by(&.name)

          # Render usage syntax inline so mandatory positional args (e.g.
          # `<all|drafts|published>` for `list`) are visible without
          # drilling into each subcommand's `--help`. Width is computed
          # over the rendered "name + args" string, not just the name.
          name_with_args = ->(sub : CommandInfo) { format_usage(sub) }
          max_len = visible.max_of { |s| name_with_args.call(s).size }

          Logger.result "Usage: hwaro tool <subcommand> [options]"
          Logger.result ""
          Logger.result "Available subcommands:"

          # Bold subcommand names, dim descriptions, dim-bold category labels
          # (pad before paint so escapes never skew the column).
          render_sub = ->(sub : CommandInfo) do
            usage = Logger.paint(name_with_args.call(sub).ljust(max_len + 2), Logger::Role::Plain, bold: true)
            Logger.result "    #{usage} #{Logger.paint(sub.description, Logger::Role::Dim)}"
          end

          categorized = Set(String).new
          CATEGORIES.each do |category, names|
            Logger.result ""
            Logger.result "  #{Logger.paint("#{category}:", Logger::Role::Dim, bold: true)}"
            names.each do |name|
              if sub = sub_by_name[name]?
                render_sub.call(sub)
                categorized << name
              end
            end
          end

          # Show uncategorized commands
          uncategorized = visible.reject { |s| categorized.includes?(s.name) }
          unless uncategorized.empty?
            Logger.result ""
            Logger.result "  #{Logger.paint("Other:", Logger::Role::Dim, bold: true)}"
            uncategorized.each { |sub| render_sub.call(sub) }
          end

          Logger.result ""
          Logger.result Logger.paint("Run 'hwaro tool <subcommand> --help' for more information on a subcommand.", Logger::Role::Dim)
        end

        # Render a subcommand's usage signature for the help summary:
        # `name <choice|...>` when the command exposes a closed choice
        # positional (list, convert, export), `name <arg>` for free-form
        # positionals, or just `name`. Inline choice lists longer than
        # CHOICE_INLINE_LIMIT collapse to the positional arg name (e.g.
        # `import <source-type> <path>`) so wide alternatives like
        # `wordpress|jekyll|hugo|notion|...` don't blow out the column.
        private CHOICE_INLINE_LIMIT = 40

        private def format_usage(sub : CommandInfo) : String
          parts = [sub.name]
          if !sub.positional_choices.empty?
            joined = sub.positional_choices.join("|")
            head = if joined.size <= CHOICE_INLINE_LIMIT
                     "<#{joined}>"
                   else
                     # Fall back to the positional arg label when the
                     # choices list is too wide for the summary table.
                     placeholder = sub.positional_args.first? || "value"
                     "<#{placeholder}>"
                   end
            parts << head
            # Tail args after the choice slot — e.g. `import` takes
            # `<source-type> <path>`, where path is free-form.
            sub.positional_args[1..]?.try &.each { |arg| parts << "<#{arg}>" }
          else
            sub.positional_args.each { |arg| parts << "<#{arg}>" }
          end
          parts.join(" ")
        end
      end
    end
  end
end
