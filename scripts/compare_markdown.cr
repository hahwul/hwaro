# Use the unmodified 0.31.2 spec.txt by John MacFarlane (CC BY-SA 4.0).
# https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt
#   crystal run scripts/compare_markdown.cr -- /path/to/spec.txt
require "digest/sha256"
require "../src/content/markdown_engine"

SPEC_SHA256 = "257c41ad946f7a1414a499aca402a1aa8fdac3678532266611348c1cf54f4b80"

abort "Expected a path to CommonMark 0.31.2 spec.txt" unless ARGV.size == 1
source = File.read(ARGV.first)
abort "Unexpected CommonMark spec.txt checksum" unless Digest::SHA256.hexdigest(source) == SPEC_SHA256

count = 0
failures = 0
source.scan(/^`{32} example\n(.*?)^\.\n(.*?)^`{32}$/m) do |example|
  count += 1
  markdown = example[1].gsub('→', '\t')
  expected = example[2].gsub('→', '\t')
  actual = Hwaro::Content::MarkdownEngine.to_html(markdown)
  next if actual == expected
  failures += 1
  STDERR.puts "Example #{count}   #{markdown.inspect}"
  STDERR.puts "  expected  #{expected.inspect}"
  STDERR.puts "  actual    #{actual.inspect}"
end
abort "Expected 652 examples, found #{count}" unless count == 652
puts "CommonMark 0.31.2   #{count} examples, #{failures} differences"
exit 1 unless failures == 0
