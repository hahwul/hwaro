# Measure the Markdown processor in isolation, with the default Markdown
# settings, client-side highlighting and no TOC, templates or body memo.
#
#   crystal build scripts/benchmark_markdown.cr --release --no-debug -o /tmp/md-bench
#   CRYSTAL_WORKERS=1 /tmp/md-bench docs/content
#   CRYSTAL_WORKERS=1 /tmp/md-bench --bare docs/content
#
# Add -Dtrace_markdown at compile time for attribution. The extra timers perturb
# small documents. Use the uninstrumented build for comparisons between engines.
require "../src/hwaro"
require "digest/sha256"

class MarkdownMeter
  getter calls = 0
  getter nanos = 0_i64
  getter bytes = 0_u64

  def initialize(@name : String)
  end

  def measure(&)
    before = GC.stats.total_bytes.to_u64
    start = Time.instant
    value = yield
    @nanos += (Time.instant - start).total_nanoseconds.to_i64
    @bytes += GC.stats.total_bytes.to_u64 - before
    @calls += 1
    value
  end

  def reset
    @calls = 0
    @nanos = 0_i64
    @bytes = 0_u64
  end

  def sample
    {stage: @name, calls: @calls, ns: @nanos, allocated_bytes: @bytes}
  end
end

TOTAL = MarkdownMeter.new("markdown")

{% if flag?(:trace_markdown) %}
  TABLES = MarkdownMeter.new("tables")
  PRE    = MarkdownMeter.new("preprocess")
  CORE   = MarkdownMeter.new("parse_and_render")
  POST   = MarkdownMeter.new("postprocess")

  module Hwaro::Content::Processors
    module TableParser
      def process(content : String, *, math : Bool = false, flags : InlineMarkdown::Flags? = nil,
                  hooks : RenderHooks::HookRenderContext? = nil, trusted : Bool = false) : String
        TABLES.measure { previous_def(content, math: math, flags: flags, hooks: hooks, trusted: trusted) }
      end
    end

    module MarkdownExtensions
      def preprocess(content : String, config : Models::MarkdownConfig) : String
        PRE.measure { previous_def(content, config) }
      end

      def postprocess(html : String, config : Models::MarkdownConfig) : String
        POST.measure { previous_def(html, config) }
      end
    end

    class HighlightingRenderer
      def render(source : String) : String
        CORE.measure { super(source) }
      end
    end
  end
{% end %}

def render_markdown(source, bare, config)
  if bare
    Hwaro::Content::MarkdownEngine.to_html(source)
  else
    Hwaro::Processor::Markdown.render(source, markdown_config: config, collect_toc: false).first
  end
end

# The bare mode exercises the standalone parser even for prose. The page
# mode also includes extension passes, heading IDs and highlighting.
bare = ARGV.first? == "--bare"
ARGV.shift if bare
abort "Pass one or more Markdown content directories" if ARGV.empty?
meters = [TOTAL]
{% if flag?(:trace_markdown) %}
  meters.concat([TABLES, PRE, CORE, POST])
{% end %}

config = Hwaro::Models::MarkdownConfig.new
ARGV.each do |root|
  bodies = Dir.cd(root) do
    Dir.glob("**/*.md").sort.map { |path| Hwaro::Processor::Markdown.parse(File.read(path))[:content] }
  end
  abort "No Markdown files in #{root}" if bodies.empty?
  input_bytes = bodies.sum(&.bytesize.to_i64)
  # Hash the actual inputs and outputs once outside the timer. Frame each
  # pair by its lengths so bytes moving between pages can't cancel out.
  digest = Digest::SHA256.new
  warmup = bodies.sum do |source|
    html = render_markdown(source, bare, config)
    digest.update("#{source.bytesize}/#{html.bytesize}\n")
    digest.update(source)
    digest.update(html)
    html.bytesize.to_i64
  end
  fingerprint = digest.final.hexstring
  1.upto(7) do |run|
    meters.each(&.reset)
    GC.collect
    output_bytes = TOTAL.measure do
      bodies.sum { |source| render_markdown(source, bare, config).bytesize.to_i64 }
    end
    abort "Output size changed for #{root}" unless output_bytes == warmup
    puts({profile: bare ? "bare" : "page", root: root, run: run, pages: bodies.size, input_bytes: input_bytes,
          output_bytes: output_bytes, sha256: fingerprint, samples: meters.map(&.sample)}.to_json)
  end
end
