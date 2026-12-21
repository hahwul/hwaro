# Run against a release binary, e.g.
# crystal run scripts/benchmark_diagnostics.cr -- --binary bin/hwaro --count 1000 --runs 7
# Use --legacy to measure an older binary without graph --orphans-only.
require "file_utils"
require "json"
require "option_parser"

binary = "bin/hwaro"
count = 1000
runs = 7
legacy = false
OptionParser.parse do |parser|
  parser.banner = "Usage: benchmark_diagnostics [options]"
  parser.on("--binary PATH", "Path to hwaro") { |value| binary = value }
  parser.on("--count N", "Number of articles (minimum 10)") { |value| count = value.to_i }
  parser.on("--runs N", "Samples after one warmup") { |value| runs = value.to_i }
  parser.on("--legacy", "Skip --orphans-only for older binaries") { legacy = true }
  parser.on("-h", "--help", "Show this help") { puts parser; exit }
end
abort "Expected --count >= 10 and --runs >= 1" unless count >= 10 && runs > 0
binary = File.expand_path(binary)

private def run_cli(binary, args)
  output = IO::Memory.new
  status = Process.run(binary, args, output: output, error: STDERR)
  raise "#{args.join(' ')} failed: #{output}" unless status.success?
  output.to_s
end

# Include startup and writing the JSON report, but exclude fixture changes,
# JSON parsing and assertions. Never count a failed or silently empty run.
private def measure(label, binary, args, runs, prepare = nil, &)
  samples = [] of Float64
  bytes = 0
  (runs + 1).times do |i|
    prepare.try(&.call(i))
    start = Time.instant
    result = run_cli(binary, args)
    elapsed = (Time.instant - start).total_milliseconds
    yield JSON.parse(result)
    bytes = result.bytesize
    samples << elapsed unless i == 0
  end
  samples.sort!
  median = (samples[(runs - 1) // 2] + samples[runs // 2]) / 2
  puts "#{label}: #{median.round(2)} ms median, #{bytes} bytes"
end

dir = File.tempname("hwaro_diagnostics")
Dir.mkdir(dir)
begin
  Dir.cd(dir) do
    puts "#{count} articles, #{runs} measured runs per command"
    %w[content templates static].each { |path| Dir.mkdir(path) }
    File.write("config.toml", %(base_url = "https://example.org/docs"\n))
    File.write("templates/page.html", %({% include "header.html" %}{{ content }}))
    File.write("templates/header.html", %(<h2 id="before">Heading</h2>))
    count.times do |i|
      # A ring with eight links per article, plus one unreferenced article.
      links = (1..8).map { |j| "[Next](@/p#{(i + j) % (count - 1)}.md)" }
      File.write("content/p#{i}.md", "## Article #{i}\n\n#{links.join(' ')}\n\n" + "A paragraph of text.\n\n" * 30)
    end
    build = %w[build --cache --json]
    run_cli(binary, build)
    FileUtils.cp_r("public", "previous")
    check = %w[tool check-links --internal-only --compare-headings previous --json]
    measure("headings unchanged", binary, check, runs) do |report|
      raise "Unexpected comparison" unless report["compared_files"].as_i >= count && report["removed_headings"].as_a.empty?
    end
    edited = Math.max(count // 100, 1)
    edited.times do |i|
      path = "previous/p#{i}/index.html"
      File.write(path, File.read(path).sub("before", "absent"))
    end
    measure("headings changed", binary, check, runs) do |report|
      raise "Missing heading changes" unless report["removed_headings"].as_a.size == edited
    end
    graph = %w[tool graph --json]
    measure("graph", binary, graph, runs) do |report|
      raise "Missing edges" unless report["edges"].as_a.size == 8 * count
      raise "Incorrect orphans" unless report["without_incoming"].as_a.map(&.as_s) == ["/docs/p#{count - 1}/"]
    end
    unless legacy
      measure("graph orphans", binary, graph + ["--orphans-only"], runs) do |report|
        raise "Incorrect compact graph" unless report.as_h.size == 1 && report["without_incoming"].as_a.map(&.as_s) == ["/docs/p#{count - 1}/"]
      end
    end
    measure("cached build", binary, build, runs) do |report|
      raise "Unexpected rebuild" unless report["cache_hits"].as_i == count
    end
    explain = build + ["--explain-cache"]
    measure("explain hits", binary, explain, runs) do |report|
      raise "Unexpected rebuild" unless report["cache_explanation"]["pages"].as_a.empty?
    end
    edit = ->(i : Int32) { File.write("templates/header.html", "<h2>Revision #{i}</h2>") }
    measure("explain partial edit", binary, explain, runs, edit) do |report|
      pages = report["cache_explanation"]["pages"].as_a
      raise "Missing template rebuilds" unless pages.size == count && pages.all? { |page| page["reason"] == "template_changed" }
      unless legacy
        raise "Missing dependency" unless pages.all? { |page| page["changed_templates"].as_a.map(&.as_s) == ["templates/header.html"] }
      end
    end
  end
ensure
  FileUtils.rm_rf(dir)
end
