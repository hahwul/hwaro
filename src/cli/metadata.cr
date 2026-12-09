# CLI Metadata - Base structures for command metadata
#
# This module provides the base structures for CLI command metadata.
# Each command defines its own FLAGS constant which is used both for
# OptionParser and for completion generation.

require "../utils/date_utils"
require "../utils/errors"

module Hwaro
  module CLI
    # Flag information for CLI options
    # This is the single source of truth for flag metadata
    record FlagInfo,
      short : String?,
      long : String,
      description : String,
      takes_value : Bool = false,
      value_hint : String? = nil

    # Command information including subcommands and flags
    class CommandInfo
      property name : String
      property description : String
      property flags : Array(FlagInfo)
      property subcommands : Array(CommandInfo)
      property positional_args : Array(String)
      property positional_choices : Array(String)

      def initialize(
        @name : String,
        @description : String,
        @flags : Array(FlagInfo) = [] of FlagInfo,
        @subcommands : Array(CommandInfo) = [] of CommandInfo,
        @positional_args : Array(String) = [] of String,
        @positional_choices : Array(String) = [] of String,
      )
      end
    end

    # Common help flag used by all commands
    HELP_FLAG = FlagInfo.new(short: "-h", long: "--help", description: "Show this help")

    # Common JSON output flag
    JSON_FLAG = FlagInfo.new(short: "-j", long: "--json", description: "Output result as JSON")

    # Global flags - shared across multiple commands
    VERBOSE_FLAG               = FlagInfo.new(short: "-v", long: "--verbose", description: "Show detailed output")
    QUIET_FLAG                 = FlagInfo.new(short: "-q", long: "--quiet", description: "Suppress info output and banner (errors still shown on stderr)")
    DEBUG_FLAG                 = FlagInfo.new(short: nil, long: "--debug", description: "Print debug information")
    ENV_FLAG                   = FlagInfo.new(short: "-e", long: "--env", description: "Environment name (loads config.<env>.toml override)", takes_value: true, value_hint: "ENV")
    PROFILE_FLAG               = FlagInfo.new(short: nil, long: "--profile", description: "Show build timing profile")
    JOBS_FLAG                  = FlagInfo.new(short: nil, long: "--jobs", description: "Concurrent render workers (default: auto, from the site listing fan-out)", takes_value: true, value_hint: "N")
    DRAFTS_FLAG                = FlagInfo.new(short: "-d", long: "--drafts", description: "Include draft content")
    INCLUDE_EXPIRED_FLAG       = FlagInfo.new(short: nil, long: "--include-expired", description: "Include expired content")
    INCLUDE_FUTURE_FLAG        = FlagInfo.new(short: nil, long: "--include-future", description: "Include future-dated content")
    PUBLICATION_AT_FLAG        = FlagInfo.new(short: nil, long: "--at", description: "Preview publication at an ISO 8601 timestamp with a timezone", takes_value: true, value_hint: "TIME")
    MINIFY_FLAG                = FlagInfo.new(short: nil, long: "--minify", description: "Minify HTML/JSON/XML output (strips comments, intra-tag and inter-tag whitespace by neighbour class; preserves pre/code/script/style/svg/math/textarea/noscript)")
    BASE_URL_FLAG              = FlagInfo.new(short: nil, long: "--base-url", description: "Override base_url from config.toml", takes_value: true, value_hint: "URL")
    SKIP_CACHE_BUSTING_FLAG    = FlagInfo.new(short: nil, long: "--skip-cache-busting", description: "Disable cache busting query parameters on CSS/JS resources")
    SKIP_OG_IMAGE_FLAG         = FlagInfo.new(short: nil, long: "--skip-og-image", description: "Skip auto OG image generation")
    SKIP_IMAGE_PROCESSING_FLAG = FlagInfo.new(short: nil, long: "--skip-image-processing", description: "Skip image resizing and LQIP generation")
    OPEN_BROWSER_FLAG          = FlagInfo.new(short: nil, long: "--open", description: "Open browser after starting server")
    NO_OPEN_BROWSER_FLAG       = FlagInfo.new(short: nil, long: "--no-open", description: "Do not open browser after starting server (default behavior)")
    INPUT_DIR_FLAG             = FlagInfo.new(short: "-i", long: "--input", description: "Input directory (default: current directory)", takes_value: true, value_hint: "DIR")
    DRY_RUN_FLAG               = FlagInfo.new(short: nil, long: "--dry-run", description: "Preview what would be written without changing any file")
    CONTENT_DIR_FLAG           = FlagInfo.new(short: "-c", long: "--content-dir", description: "Content directory (default: content)", takes_value: true, value_hint: "DIR")

    # An unknown flag (`--bogus`) lands in a parser's `unknown_args` along with
    # the positionals. Call this first in that block so it is reported as
    # "Invalid option: --bogus" rather than as an "unexpected extra argument".
    # A bare `-` is a positional, and everything after `--` is one too.
    def self.reject_unknown_flag!(before_dash : Array(String)) : Nil
      if flag = before_dash.find { |arg| arg.starts_with?('-') && arg != "-" }
        raise OptionParser::InvalidOption.new(flag)
      end
    end

    # `value` of a text flag (a title, tags, a size, a pattern, a header),
    # or a usage error when it is not valid UTF-8. argv carries raw bytes —
    # a latin-1 terminal or a script passes `caf\xE9` as is — and the
    # regexes those values meet raise PCRE2's "UTF-8 error", which reached
    # the runner as an unclassified exit 1 with no JSON under `--json`.
    # Path flags are not checked: a non-UTF-8 file name is a valid path.
    def self.utf8_flag!(flag : String, value : String) : String
      return value if value.valid_encoding?
      raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_USAGE,
        message: "#{flag} value is not valid UTF-8: #{value.scrub.inspect}",
        hint: "Pass the value as UTF-8 text (check the terminal's or script's encoding).",
      )
    end

    def self.publication_at_flag!(value : String) : Time
      time = Utils::DateUtils.parse_zoned_timestamp(utf8_flag!("--at", value))
      time || raise Hwaro::HwaroError.new(
        code: Hwaro::Errors::HWARO_E_USAGE,
        message: "Invalid --at timestamp #{value.inspect}.",
        hint: "Use an ISO 8601 timestamp with Z or a UTC offset, e.g. 2030-06-15T09:00:00+09:00.",
      )
    end

    # Register a FlagInfo on an OptionParser, eliminating manual duplication
    # between FLAGS metadata and OptionParser definitions.
    def self.register_flag(parser : OptionParser, flag : FlagInfo, &block : String ->)
      if flag.takes_value
        hint = flag.value_hint || "VALUE"
        if short = flag.short
          parser.on("#{short} #{hint}", "#{flag.long} #{hint}", flag.description) { |v| block.call(v) }
        else
          parser.on("#{flag.long} #{hint}", flag.description) { |v| block.call(v) }
        end
      else
        if short = flag.short
          parser.on(short, flag.long, flag.description) { block.call("") }
        else
          parser.on(flag.long, flag.description) { block.call("") }
        end
      end
    end

    # Register the shared --base-url flag, validating the value and raising a
    # usage error on a malformed URL. Yields the validated value to `block`.
    def self.register_base_url(parser : OptionParser, &block : String ->)
      register_flag(parser, BASE_URL_FLAG) do |v|
        begin
          Models::Config.validate_base_url!(v)
        rescue ex : ArgumentError
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: ex.message || "Invalid --base-url",
            hint: "Examples: https://example.com, https://example.com/subpath, http://localhost:3000.",
          )
        end
        block.call(v)
      end
    end

    # Register the shared --jobs flag, parsing a positive worker count and
    # raising a usage error otherwise. Yields the parsed Int32 to `block`.
    def self.register_jobs(parser : OptionParser, &block : Int32 ->)
      register_flag(parser, JOBS_FLAG) do |v|
        n = v.to_i?
        if n.nil? || n < 1
          raise Hwaro::HwaroError.new(
            code: Hwaro::Errors::HWARO_E_USAGE,
            message: "Invalid --jobs value: #{v}",
            hint: "Pass a positive integer, e.g. --jobs 2. Omit it for automatic (CPU-based) parallelism.",
          )
        end
        block.call(n)
      end
    end
  end
end
