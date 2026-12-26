# Use the unmodified 0.31.2 spec.txt by John MacFarlane (CC BY-SA 4.0).
# https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt
#   crystal run scripts/compare_markdown.cr -- /path/to/spec.txt
require "digest/sha256"
require "json"
require "../src/content/markdown_engine"

SPEC_SHA256 = "257c41ad946f7a1414a499aca402a1aa8fdac3678532266611348c1cf54f4b80"

abort "Expected a path to CommonMark 0.31.2 spec.txt" unless ARGV.size == 1
source = File.read(ARGV.first)
abort "Unexpected CommonMark spec.txt checksum" unless Digest::SHA256.hexdigest(source) == SPEC_SHA256

examples = [] of Tuple(String, String)
failures = 0
source.scan(/^`{32} example\n(.*?)^\.\n(.*?)^`{32}$/m) do |example|
  markdown = example[1].gsub('→', '\t')
  expected = example[2].gsub('→', '\t')
  examples << {markdown, expected}
  {"LF" => "\n", "CRLF" => "\r\n", "CR" => "\r"}.each do |name, separator|
    input = separator == "\n" ? markdown : markdown.gsub('\n', separator)
    actual = Hwaro::Content::MarkdownEngine.to_html(input)
    next if actual == expected
    failures += 1
    STDERR.puts "Example #{examples.size} (#{name})   #{input.inspect}"
    STDERR.puts "  expected  #{expected.inspect}"
    STDERR.puts "  actual    #{actual.inspect}"
  end
end
abort "Expected 652 examples, found #{examples.size}" unless examples.size == 652
fixture = File.join(__DIR__, "../spec/unit/content/markdown_engine/fixtures/commonmark-0.31.2.jsonl")
abort "Offline fixture differs from spec.txt" unless File.read_lines(fixture).map { |line| Tuple(String, String).from_json(line) } == examples
puts "CommonMark 0.31.2   #{examples.size} examples × LF/CRLF/CR, #{failures} differences"
exit 1 unless failures == 0
