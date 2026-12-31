# Compare the discovery writers and text processing in isolation, without timing Markdown or
# templates. Run this same script in both checkouts, then diff the new trees.
#
#   crystal run scripts/benchmark_discovery.cr --release --no-debug -- ../results
#
# Each row reports the median of five runs after one warm-up. Allocated bytes
# are cumulative GC allocations during generation, not peak resident memory.
require "../src/hwaro"

private def measure_writer(name : String, &)
  times = [] of Float64
  allocations = [] of UInt64
  6.times do |i|
    GC.collect
    before = GC.stats.total_bytes
    start = Time.instant
    yield
    ms = (Time.instant - start).total_milliseconds
    allocated = GC.stats.total_bytes - before
    next if i == 0
    times << ms
    allocations << allocated.to_u64
  end
  puts "#{name}  #{times.sort![2].round(2)} ms  #{allocations.sort![2]} bytes allocated"
end

abort "Pass a new output directory" unless ARGV.size == 1
dir = ARGV.first
Dir.mkdir(dir)

config = Hwaro::Models::Config.new
config.base_url = "https://example.com"
config.sitemap.enabled = true
config.search.enabled = true
config.llms.enabled = true
config.llms.full_enabled = true
site = Hwaro::Models::Site.new(config)
body = %(<h2 id="a">Section</h2><p>Hello <em>world</em>, <a href="/">testing</a> &amp; examples.</p><h3 id="b">검색엔진</h3><p>한글테스트 <strong>사용법</strong></p>)
pages = Array(Hwaro::Models::Page).new(8_000) do |i|
  page = Hwaro::Models::Page.new("guide/#{i}.md")
  page.url = "/guide/#{i}/"
  page.section = "guide#{i % 16}/news"
  page.title = "Article #{i}"
  page.date = Time.utc(2025, 1, 2)
  page.content = body
  page.raw_content = "## Section\n\nHello *world*\n\n### 검색엔진\n\n한글테스트 **사용법**"
  page
end

measure_writer("sitemap") { Hwaro::Content::Seo::Sitemap.generate(pages, site, dir) }
measure_writer("classic") { Hwaro::Content::Search.generate(pages, config, dir) }

config.search.shards = "section"
config.search.single_file = false
config.search.split_by_heading = true
config.search.tokenize_cjk = true
config.search.exclude = (1..12).map { |i| "/excluded#{i}" }
measure_writer("shards") { Hwaro::Content::Search.generate(pages, config, dir) }
measure_writer("llms") { Hwaro::Content::Seo::Llms.generate(config, pages, dir) }

config.feeds.enabled = true
config.feeds.limit = 10
measure_writer("latest") { Hwaro::Content::Seo::Feeds.process_feed(pages, config, dir, "latest.xml", "Recent") }
config.feeds.limit = 0
{"rss", "atom", "json"}.each do |kind|
  config.feeds.type = kind
  measure_writer(kind) { Hwaro::Content::Seo::Feeds.process_feed(pages, config, dir, "feed.#{kind}", "Archive") }
end

# Exercise two long UTF-8 inputs and preserve their output for comparison.
article = "자동 요약 예시입니다. 정적 사이트 생성기를 사용합니다. " * 5000
measure_writer("excerpt") do
  50.times { Hwaro::Utils::TextUtils.truncate_excerpt(article, 70, "…") }
end
File.write(File.join(dir, "excerpt.txt"), Hwaro::Utils::TextUtils.truncate_excerpt(article, 70, "…")[0])

responsive = %(<img srcset=") + (1..400).join(", ") { |i| "/이미지-#{i}.png #{i}w" } + %(">)
resolver = Hwaro::Content::Processors::InternalLinkResolver
measure_writer("srcset") do
  10.times { resolver.prefix_root_relative_links(responsive, "https://example.com/docs") }
end
File.write(File.join(dir, "srcset.html"), resolver.prefix_root_relative_links(responsive, "https://example.com/docs"))
