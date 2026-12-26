# Check the bare parser against Hwaro's patched Markd and the upstream
# examples. Supply the unmodified 0.31.2 spec.txt from
# https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt
#   crystal run scripts/compare_markdown.cr -- /path/to/spec.txt
require "digest/sha256"
require "../src/hwaro"

alias NativeMarkdown = Hwaro::Content::MarkdownEngine
SPEC_SHA256 = "257c41ad946f7a1414a499aca402a1aa8fdac3678532266611348c1cf54f4b80"

# Snapshot of the five differences from CommonMark 0.31.2 that both
# engines retain for compatibility. Changing one needs an explicit review.
COMPATIBILITY_HTML = {
  171 => "<textarea>\n<p><em>foo</em></p>\n<p><em>bar</em></p>\n</textarea>\n",
  354 => "<p>*$*alpha.</p>\n<p><em>£</em>bravo.</p>\n<p><em>€</em>charlie.</p>\n",
  540 => "<p>[ẞ]</p>\n",
  625 => "<p>foo &lt;!-- this is a --\ncomment - with hyphens --&gt;</p>\n",
  626 => "<p>foo &lt;!--&gt; foo --&gt;</p>\n<p>foo &lt;!---&gt; foo --&gt;</p>\n",
}

abort "Expected a path to CommonMark 0.31.2 spec.txt" unless ARGV.size == 1
source = File.read(ARGV.first)
abort "Unexpected CommonMark spec.txt checksum" unless Digest::SHA256.hexdigest(source) == SPEC_SHA256

count = 0
different = [] of Int32
failures = 0
source.scan(/^`{32} example\n(.*?)^\.\n(.*?)^`{32}$/m) do |example|
  count += 1
  markdown = example[1].gsub('→', '\t')
  expected = example[2].gsub('→', '\t')
  {false, true}.each do |safe|
    {false, true}.each do |smart|
      legacy = Markd.to_html(markdown, Markd::Options.new(safe: safe, smart: smart))
      native = NativeMarkdown.to_html(markdown, NativeMarkdown::Options.new(safe: safe, smart: smart))
      unless safe || smart
        different << count if native != expected
        if native != (COMPATIBILITY_HTML[count]? || expected)
          STDERR.puts "Unexpected CommonMark result for example #{count}   #{native.inspect}"
          failures += 1
        end
      end
      if legacy != native
        STDERR.puts "Example #{count} (safe=#{safe}, smart=#{smart})"
        STDERR.puts "  Markd   #{legacy.inspect}"
        STDERR.puts "  Native  #{native.inspect}"
        failures += 1
      end
    end
  end
end
abort "Expected 652 examples, found #{count}" unless count == 652
puts "#{count * 4} renders, #{failures} unexpected differences"
puts "Examples with different HTML bytes from the spec (#{different.size}) #{different.join(", ")}"
corrected = 0
Markd::HTMLEntities::ENTITIES_MAPPINGS.each do |name, value|
  entity = "&#{name};"
  decoded = NativeMarkdown::Entities.decode(entity)
  unless value.valid_encoding?
    value = HTML.unescape(entity)
    corrected += 1
  end
  abort "Unexpected result for #{entity}" unless decoded == value && decoded.valid_encoding?
end
puts "#{Markd::HTMLEntities::ENTITIES_MAPPINGS.size} named entities checked, #{corrected} invalid legacy values corrected"
exit 1 unless failures == 0
