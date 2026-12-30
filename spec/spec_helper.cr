require "spec"
require "../src/hwaro"
require "./support/config_helper"
require "./support/unit_helper"
require "./support/registry_helper"
require "./support/template_helper"
require "./support/image_hooks_helper"
require "./support/platform_helper"

# [highlight] settings propagate into SyntaxHighlighter module state during
# builds (Initialize phase: server_mode / default_line_numbers /
# default_copy). Reset after every example so one spec's config — e.g. a
# scaffold build's `mode = "server"` + `copy = true` — never leaks into a
# later example that renders outside a build.
Spec.after_each do
  Hwaro::Content::Processors::SyntaxHighlighter.server_mode = false
  Hwaro::Content::Processors::SyntaxHighlighter.default_line_numbers = false
  Hwaro::Content::Processors::SyntaxHighlighter.default_copy = false

  # `Runner.enable_json_mode!` silences the Logger process-wide and never
  # restores it, so an example that drives a command with `--json` used to
  # blackhole every later example's log assertions. Reset both here rather
  # than in each such example.
  Hwaro::CLI::Runner.json_mode = false
  Hwaro::CLI::Prompt.interactive = nil
end
