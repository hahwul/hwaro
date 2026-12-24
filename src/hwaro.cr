# Hwaro - A fast and lightweight static site generator
#
# This is the main entry point for the Hwaro library; src/main.cr wraps it in
# the process entry. The require list below is ORDERED and explicit; part
# files of a split owner (e.g. core/build/phases/render/*.cr) are required
# from their owner, never from here. .github/ARCHITECTURE.md is the map:
#
# - cli/       : Runner + CommandRegistry, commands/, commands/tool/
# - config/    : options/ — typed option structs (BuildOptions, ServeOptions, ...)
# - models/    : Page, Section, Site, Toc, Deployment, GitInfo, Config (+ config/ per section)
# - content/   : processors/ (markdown, template, html, ...), hooks/, seo/, pagination/,
#                search, taxonomies, menus, i18n, versions
# - core/      : lifecycle/ (Manager, phases, BuildContext) and build/ (Builder + phases/)
# - services/  : everything the CLI does that is not a build: doctor, deployer, server,
#                scaffolds, importers/exporters, content tools, defaults
# - assets/    : asset pipeline and the Sass compiler (sass/)
# - utils/     : Logger, PathUtils, TextUtils, FileSafe, minifiers, ...
# - ext/       : vendored patches for markd/crinja/toml/tartrazine, stb_image bindings

require "option_parser"
require "yaml"
require "./ext/yaml_local_time_fix"
require "./ext/yaml_alias_limit_fix"
require "file_utils"
require "./ext/windows_paths"
require "./ext/string_scan_fix"
require "./ext/dir_glob_handle_leak"
require "./ext/execution_context_wake"
require "./ext/fiber_closure_release"
require "crinja"
require "./ext/crinja_resolve_fix"
require "./ext/crinja_tag_args_memo"
require "./ext/crinja_include_depth_fix"
require "./ext/crinja_import_cycle_fix"
require "./ext/crinja_caller_fix"
require "./ext/crinja_recursion_depth_fix"
require "./ext/crinja_render_perf"
require "./ext/crinja_error_location_fix"
require "./ext/crinja_in_operator"
require "./ext/crinja_striptags_fix"
require "./ext/crinja_whitespace_control_fix"
require "./ext/crinja_raw_fix"
require "./ext/crinja_comment_fix"
require "./ext/crinja_value_to_s_fix"
require "./ext/crinja_logic_operators_fix"
require "./ext/crinja_loop_fix"
require "./ext/crinja_wordwrap_fix"
require "./ext/crinja_attribute_path_fix"
require "./ext/crinja_filter_fixes"
require "./ext/crinja_string_escape_fix"
require "./ext/crinja_conditional_expression"
require "./ext/crinja_slice_subscript"
require "./ext/crinja_parenthesis_postfix_fix"
require "./ext/crinja_tag_dict_literal_fix"
require "./ext/crinja_comparison_tests"
require "./ext/crinja_test_argument_fix"
require "./ext/crinja_autoescape"
require "http/server"
require "markd"
require "./ext/markd_entity_fix"
require "./ext/markd_inline_perf"
require "./ext/markd_list_fix"
require "./ext/markd_line_offset_fix"
require "./ext/markd_thematic_break_fix"
require "./ext/markd_regex_stack_fix"
require "./ext/markd_closing_fence_fix"
require "./ext/markd_link_label_fix"
require "./ext/markd_smart_quote_fix"
require "./ext/markd_uri_fix"
require "./ext/markd_unsafe_image_fix"
require "./ext/markd_image_alt_html_fix"
require "./ext/markd_shortcode_placeholder_line"
require "toml"
require "./ext/toml_nesting_limit_fix"
require "./ext/toml_datetime_fix"
require "./ext/toml_nul_byte_fix"
require "./ext/toml_multiline_string_fix"
require "./ext/toml_syntax_fix"
require "./ext/toml_parser_fix"
require "./ext/toml_bare_key_fix"
require "./ext/toml_key_lex_perf"
require "./ext/dir_denied_record"
require "./ext/toml_float_fix"
require "emoji"

# Load utilities
require "./utils/byte_scan"
require "./utils/errors"
require "./utils/nesting"
require "./utils/logger"
require "./utils/denied_dirs"
require "./utils/profiler"
require "./utils/command_runner"
require "./utils/text_utils"
require "./utils/sort_utils"
require "./utils/permalink_resolver"
require "./utils/path_utils"
require "./utils/debug_printer"
require "./utils/crinja_utils"

# Load options
require "./config/options/init_options"
require "./config/options/build_options"
require "./config/options/serve_options"

# Load models
require "./models/config"
require "./models/git_info"
require "./models/page"
require "./models/section"
require "./models/site"
require "./models/toc"

# Load content processors
require "./content/processors/markdown"
require "./content/processors/xml"
require "./content/processors/table_parser"
require "./content/processors/internal_link_resolver"
require "./content/processors/syntax_highlighter"
require "./content/processors/image_processor"
require "./content/processors/template"
require "./content/multilingual"
require "./content/versions"
require "./content/front_matter_schema"

# Load lifecycle system
require "./core/lifecycle"

# Load core modules
require "./core/build/cache"
require "./core/build/git_info"
require "./core/build/parallel"
require "./core/build/builder"

# Load services
require "./services/scaffolds/registry"
require "./services/initializer"
require "./services/creator"
require "./services/server/server"
require "./services/frontmatter_converter"
require "./services/content_lister"

# Load content domain
require "./content/seo/feeds"
require "./content/seo/sitemap"
require "./content/seo/robots"
require "./content/seo/llms"
require "./content/seo/jsonld"
require "./content/search"
require "./content/search_ui"
require "./content/taxonomies"
require "./content/menus"

# Load pagination
require "./content/pagination/paginator"
require "./content/pagination/renderer"

# Load content hooks
require "./content/hooks"

# Load CLI
require "./cli/runner"

module Hwaro
  VERSION = "1.2.1"

  # The release line a generated CI config follows: the major version (`1`),
  # published as the `v1` action tag and the `:1` image tag, which move to
  # each 1.x release. A site then gets fixes and features but never an
  # unreleased build or the next major. A prerelease names itself
  # (`1.0.0-rc.1`): no major tag ever points at one.
  def self.release_channel(version : String = VERSION) : String
    version.includes?('-') ? version : version.partition('.')[0]
  end
end
