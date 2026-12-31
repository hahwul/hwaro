require "../models/page"
require "./discovery_pages"
require "../models/config"
require "../utils/logger"
require "../utils/text_utils"
require "./processors/markdown"
require "html"
require "json"
require "uri"

module Hwaro
  module Content
    class Search
      # Sharded output lives under `<output_dir>/search/`: one
      # `<shard-id>.json` per shard plus this manifest. Fixed names (not
      # derived from `filename`) so a client can discover the layout from a
      # single well-known URL.
      SHARDS_DIR        = "search"
      MANIFEST_FILENAME = "index.json"
      MANIFEST_VERSION  = 1

      # Internal cache revision for changes to which entries go into which
      # shard. The public manifest version still describes the same schema.
      private MANIFEST_LAYOUT_KEY      = "_layout_revision"
      private MANIFEST_LAYOUT_REVISION = 1

      # Shard id for pages outside every section (`content/about.md`).
      ROOT_SHARD_ID = "_root"

      # Entry fields the generator knows how to emit; anything else in
      # `search.fields` is silently skipped, so the manifest's `fields` list
      # must be filtered the same way.
      KNOWN_FIELDS = %w[title content tags url section description]

      alias Entry = Hash(String, String | Array(String))
      private alias ShardKey = {id: String, language: String?, section: String?}
      private alias ShardGroups = Hash(ShardKey, Array(Entry))
      private alias ShardPages = Hash(ShardKey, Array(Models::Page))
      private record ShardManifest, files : Array(String), current : Bool

      # An h2/h3 element of the rendered page, and the `id` attribute in its
      # attribute list (quote-aware: `title="a > b"` does not end the tag).
      # `split_by_heading` cuts the page body at these.
      # Match at the start chosen by scan_headings. Compile the anchor
      # into the pattern to keep PCRE2's JIT fast path.
      SPLIT_HEADING_RE       = /\G<h([23])\b(#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES})>(.*?)<\/h\1\s*>/im
      SPLIT_HEADING_OPEN_RE  = /<h([23])\b#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}>/i
      SPLIT_HEADING_CLOSE_RE = /<\/h([23])\s*>/i
      HEADING_ID_ATTR        = /\sid\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+))/i
      HTML_COMMENT           = /<!--.*?-->/m

      def self.manifest_path(output_dir : String) : String
        File.join(output_dir, SHARDS_DIR, MANIFEST_FILENAME)
      end

      # The configured classic index and the manifest with its listed shards.
      # The generator can exclude the classic path when there are no entries.
      # The builder claims these, so a warm `--cache` build (or a serve
      # rebuild) removes what an earlier config published and this one does
      # not — `search.json` after `single_file = false` or a `filename`
      # change, the `search/` tree after `shards = "none"`, everything once
      # search is disabled.
      def self.published_outputs(config : Models::Config, output_dir : String, *, include_classic : Bool = true) : Array(String)
        outputs = [] of String
        return outputs unless config.search.enabled
        if include_classic && (path = classic_index_path(config, output_dir))
          outputs << path
        end
        if config.search.sharded?
          manifest_file = manifest_path(output_dir)
          outputs << manifest_file
          shards_dir = File.join(output_dir, SHARDS_DIR)
          if manifest = read_shard_manifest(manifest_file)
            manifest.files.each do |name|
              if path = shard_output_path(shards_dir, name)
                outputs << path
              end
            end
          end
        end
        outputs
      end

      # Used by both Generate and the Render phase's cache hydration.
      def self.outputs_reusable?(config : Models::Config, output_dir : String, *, include_classic : Bool = true) : Bool
        return true unless config.search.enabled
        reusable_outputs?(config, output_dir, include_classic, nil)
      end

      # Generate needs to claim the files it reuses. Collect them while
      # validating the manifest, so it only needs to be read once.
      private def self.reusable_outputs?(config : Models::Config, output_dir : String, include_classic : Bool, outputs : Array(String)?) : Bool
        if include_classic && (path = classic_index_path(config, output_dir))
          return false unless File.file?(path)
          outputs.try(&.push(path))
        end
        return true unless config.search.sharded?

        file = manifest_path(output_dir)
        manifest = read_shard_manifest(file)
        return false unless manifest && manifest.current
        outputs.try(&.push(file))
        shards_dir = File.join(output_dir, SHARDS_DIR)
        manifest.files.each do |name|
          return false unless (path = shard_output_path(shards_dir, name)) && File.file?(path)
          outputs.try(&.push(path))
        end
        true
      end

      # Check the selected filename before walking pages to see whether
      # the classic index will be emitted.
      def self.planned_classic_index(pages : Array(Models::Page), config : Models::Config, output_dir : String, & : String -> Bool) : String?
        return unless config.search.enabled && (path = classic_index_path(config, output_dir)) && yield path
        path if has_indexable_page?(pages, config)
      end

      private def self.has_indexable_page?(pages : Array(Models::Page), config : Models::Config) : Bool
        # Language flags apply to the URL winner, so keep the full selection
        # order for multilingual sites and for path exclusions.
        if config.multilingual? || !config.search.exclude.empty?
          return !indexable_pages(pages, config).empty?
        end
        versions = config.versions
        pages.any? { |p| p.search_index_eligible? && (!versions.enabled? || versions.in_search?(p)) }
      end

      private def self.indexable_pages(pages : Array(Models::Page), config : Models::Config) : Array(Models::Page)
        # Filter out drafts, pages opted out of the index, `render = false`
        # pages, and auto-generated pages (e.g. taxonomy index/term listings).
        # The `render` check keeps the index in lockstep with the pages that
        # actually emit HTML; the `generated` check mirrors llms.cr so
        # navigational listing pages don't pollute search results. Both match
        # the guards sitemap.cr / feeds.cr / llms.cr already apply.
        # `[versions] search = "latest"` (default) keeps older versions out
        # of the index; "all" indexes every version (each record then
        # carries a `version` field for client-side filtering).
        versions = config.versions
        versioned = versions.enabled?
        search_pages = pages.select { |p| p.search_index_eligible? && (!versioned || versions.in_search?(p)) }

        DiscoveryPages.dedupe_by_url!(search_pages)
        DiscoveryPages.reject_excluded!(search_pages, config.search.exclude)

        # Multilingual: honor each language's `build_search_index` toggle so a
        # language opted out is excluded from the index. Pages without an
        # explicit language fall back to the default language.
        if config.multilingual?
          default_lang = config.default_language
          search_pages.reject! do |page|
            lang_config = config.language(page.language || default_lang)
            lang_config ? !lang_config.build_search_index : false
          end
        end

        search_pages
      end

      private def self.classic_index_path(config : Models::Config, output_dir : String) : String?
        # `single_file` only applies when shards are enabled.
        return if config.search.sharded? && !config.search.single_file
        File.join(output_dir, File.basename(config.search.filename))
      end

      private def self.shard_output_path(shards_dir : String, name : String) : String?
        path = File.join(shards_dir, name)
        path if Utils::OutputGuard.within_output_dir?(path, shards_dir)
      end

      # Returns the paths the search generator publishes, including reused
      # outputs. Full builds defer removal of an old classic index to Finalize.
      def self.generate(pages : Array(Models::Page), config : Models::Config, output_dir : String, verbose : Bool = false, skip_if_unchanged : Bool = false, *, builder : Core::Build::Builder? = nil, defer_classic_prune : Bool = false) : Array(String)
        return [] of String unless config.search.enabled

        sharded = config.search.sharded?
        search_path = classic_index_path(config, output_dir)

        if skip_if_unchanged
          include_classic = !search_path.nil? && has_indexable_page?(pages, config)
          outputs = [] of String
          if (include_classic || search_path.nil? || defer_classic_prune) &&
             reusable_outputs?(config, output_dir, include_classic, outputs)
            Logger.debug "  Search index unchanged (cache hit), skipping."
            return outputs
          end
        end

        search_pages = indexable_pages(pages, config)
        if search_pages.empty?
          Logger.info "  No pages to include in search index."
          # An empty manifest still tells a sharded client "nothing to
          # load" instead of a 404, and pruning drops shards a previous
          # build wrote for pages that no longer exist.
          write_shards(ShardGroups.new, config, output_dir, verbose, builder) if sharded
          # Finalize can retire a previous build's unclaimed index without
          # removing a static file, page or other output at the same path.
          if search_path && !defer_classic_prune
            retire_classic_index(search_path, output_dir, builder)
          end
          return published_outputs(config, output_dir, include_classic: false)
        end

        if search_path
          # When both formats are requested, reuse the entries we produce
          # for the classic index instead of processing Markdown twice.
          groups = ShardGroups.new if sharded
          builder.try(&.reclaim_generated_output_directories([search_path], output_dir))
          Hwaro::Utils::FileSafe.atomic_write(search_path) do |io|
            write_classic(io, search_pages, config, groups)
          end
          Logger.action :create, search_path if verbose
        else
          # Shards alone need only references to pages. Render records
          # directly into their shard, including all heading records.
          groups = search_pages.group_by { |page| shard_key(page, config) }
        end

        write_shards(groups, config, output_dir, verbose, builder) if groups
        Logger.info "  Generated search index with #{search_pages.size} pages." if verbose
        published_outputs(config, output_dir)
      end

      private def self.retire_classic_index(path : String, output_dir : String, builder : Core::Build::Builder?) : Nil
        if builder
          builder.prune_unclaimed_outputs([path], output_dir)
        else
          File.delete?(path)
        end
      rescue File::Error
        # Best effort, like remove_stale_shard.
      end

      # The entry keys every emitted entry carries, in emission order:
      # the configured fields (known ones only), then `url` (always
      # present) and `lang` (always appended). Exposed for the manifest.
      def self.entry_fields(config : Models::Config) : Array(String)
        fields = page_fields(config)
        fields << "lang"
        fields << "heading" if config.search.split_by_heading
        config.search.facets.each { |f| fields << f unless fields.includes?(f) }
        fields
      end

      private def self.page_fields(config : Models::Config) : Array(String)
        fields = config.search.fields.map(&.downcase).select! { |f| KNOWN_FIELDS.includes?(f) }.uniq!
        fields << "url" unless fields.includes?("url")
        fields
      end

      # Truncate `text` to at most `max` characters, backing up to the last
      # whitespace inside the cut so no word is split. A run with no
      # whitespace at all (a long URL, untokenized CJK) is cut hard at `max`.
      # `max <= 0` disables truncation.
      def self.truncate_words(text : String, max : Int32) : String
        return text if max <= 0 || text.size <= max
        max = Utils::TextUtils.cluster_cut(text, max)
        cut = text[0, max]
        # A cut that already ends on a word boundary (the next character is
        # whitespace) keeps its last word; otherwise back up to the last
        # whitespace inside the cut. A first cluster kept whole can reach the
        # end of the text.
        unless (next_char = text[max]?).nil? || next_char.whitespace?
          # For ASCII, byte and character offsets agree and PCRE2's
          # whitespace set is exactly space and bytes 9 through 13.
          idx = if cut.ascii_only?
                  cut.to_slice.rindex(&.unsafe_chr.ascii_whitespace?)
                else
                  cut.rindex(/\s/)
                end
          cut = cut[0, idx] if idx && idx > 0
        end
        cut.rstrip
      end

      # Shard identity for one page under the configured `shards` mode.
      # `section` is the page's TOP-LEVEL section (`blog` for `blog/news`)
      # because that is the granularity a client can lazy-load by; nested
      # sections would explode the shard count without helping.
      private def self.shard_key(page : Models::Page, config : Models::Config) : ShardKey
        lang = page.language || config.default_language
        lang = "_default" if lang.empty?
        return {id: lang, language: lang, section: nil} if config.search.shards == "language"

        # NFC like the page URLs. Ignore leading slashes and stop at the
        # first separator without splitting the rest of a nested path.
        section = page.section.lstrip('/')
        stop = section.to_slice.index('/'.ord.to_u8)
        top = Utils::PathUtils.nfc(stop ? section.byte_slice(0, stop) : section)
        case config.search.shards
        when "section-language"
          {id: "#{lang}/#{top.empty? ? ROOT_SHARD_ID : top}", language: lang, section: top}
        else # "section"
          {id: top.empty? ? ROOT_SHARD_ID : top, language: nil, section: top}
        end
      end

      private def self.shard_keys_by_id(keys : Array(ShardKey)) : Hash(String, ShardKey)
        # The ordinary `_root` section shares the root pages' preferred id.
        # Reserve everyone else's ids first, then move that section only if
        # its own language already has a root-pages shard.
        preferred, root_sections = keys.partition { |key| key[:section] != ROOT_SHARD_ID }
        by_id = preferred.to_h { |key| {key[:id], key} }
        root_sections.each do |key|
          id = key[:id]
          dir, separator, stem = id.rpartition('/')
          while by_id.has_key?(id)
            stem = "_#{stem}"
            id = "#{dir}#{separator}#{stem}"
          end
          by_id[id] = key
        end
        by_id
      end

      # Emit `search/<id>.json` per shard plus the `search/index.json`
      # manifest. Shards are always plain JSON arrays whatever `format`
      # says: the `*_javascript` wrapper only serves `<script src>` loading,
      # and shards exist to be fetched on demand. Deterministic: shards are
      # written in id order and the manifest lists them the same way;
      # entries keep the order `search.json` uses.
      private def self.write_shards(groups : ShardGroups | ShardPages, config : Models::Config, output_dir : String, verbose : Bool, builder : Core::Build::Builder?) : Nil
        shards_dir = File.join(output_dir, SHARDS_DIR)
        manifest_file = manifest_path(output_dir)
        previous_files = read_shard_manifest(manifest_file).try(&.files) || [] of String

        by_id = shard_keys_by_id(groups.keys)
        ids = by_id.keys.sort!
        root_ids, other_ids = ids.partition { |id| by_id[id][:section] == "" }
        files = shard_file_names(root_ids.concat(other_ids))
        paths = ids.map { |id| File.join(shards_dir, files[id]) }
        if builder
          builder.reclaim_generated_output_file(shards_dir, output_dir)
          paths << manifest_file
          builder.reclaim_generated_output_directories(paths, output_dir)
        end
        base_path = config.base_path
        Hwaro::Utils::FileSafe.mkdir_p(shards_dir)
        manifest = JSON.build do |json|
          json.object do
            json.field "version", MANIFEST_VERSION
            json.field MANIFEST_LAYOUT_KEY, MANIFEST_LAYOUT_REVISION
            json.field "fields", entry_fields(config)
            json.field "shards" do
              json.array do
                ids.each_with_index do |id, i|
                  key = by_id[id]
                  group = groups[key]
                  name = files[id]
                  shard_file = paths[i]
                  Hwaro::Utils::FileSafe.mkdir_p(File.dirname(shard_file)) if name.includes?('/')
                  count = 0
                  bytes = 0_i64
                  Hwaro::Utils::FileSafe.atomic_write(shard_file) do |io|
                    # A site may have many tiny sections. Bound their buffers
                    # while retaining normal buffering for large shards.
                    io.buffer_size = Math.min(io.buffer_size, 512 * group.size.clamp(1, 64))
                    count = write_group(io, group, config)
                    bytes = io.pos
                  end
                  Logger.action :create, shard_file if verbose
                  json.object do
                    json.field "id", id
                    # Percent-encode: a section directory may carry spaces
                    # or non-ASCII the filesystem accepts but a URL must escape.
                    json.field "url", "#{base_path}/#{SHARDS_DIR}/#{URI.encode_path(name)}"
                    json.field "language", key[:language]
                    json.field "section", key[:section]
                    json.field "count", count
                    json.field "bytes", bytes
                  end
                end
              end
            end
          end
        end

        Hwaro::Utils::FileSafe.atomic_write(manifest_file, manifest)
        Logger.action :create, manifest_file if verbose

        # A surviving id can move to another file when the set of names
        # changes. Prune by the previous manifest's files, even in that case.
        # A build may still publish a static copy at a retired path.
        return if previous_files.empty?
        names = files.values
        retired = previous_files - names
        return if retired.empty?
        current = names.to_h { |name| {Utils::PathUtils.output_fold_key(name), name} }
        current[MANIFEST_FILENAME] = MANIFEST_FILENAME
        stale = [] of String
        retired.each do |name|
          if replacement = current[Utils::PathUtils.output_fold_key(name)]?
            old_info = File.info?(File.join(shards_dir, name))
            new_info = File.info?(File.join(shards_dir, replacement))
            # On a case-folding filesystem the old spelling can now refer
            # to the file we just wrote under its new spelling.
            next if old_info && new_info && old_info.same_file?(new_info)
          end
          if builder
            path = File.join(shards_dir, name)
            next if Dir.exists?(path)
            next unless Utils::OutputGuard.safe_to_delete_file?(path, shards_dir)
            stale << path if Utils::OutputGuard.safe_to_delete_file?(path, output_dir)
          else
            remove_stale_shard(shards_dir, name)
          end
        end
        builder.try &.prune_unclaimed_outputs(stale, output_dir)
      end

      private def self.write_group(io : IO, entries : Array(Entry), config : Models::Config) : Int32
        entries.to_json(io)
        entries.size
      end

      private def self.write_group(io : IO, pages : Array(Models::Page), config : Models::Config) : Int32
        count = 0
        JSON.build(io) do |json|
          json.array do
            each_entry(pages, config, nil) do |entry|
              entry.to_json(json)
              count += 1
            end
          end
        end
        count
      end

      private def self.shard_file_names(ids : Array(String)) : Hash(String, String)
        names = {} of String => String
        taken = Set{MANIFEST_FILENAME}
        # Preserve the established filename for a shard literally named
        # `index`. Claim all other available natural names before assigning
        # alternatives, so a fallback cannot displace an unrelated shard.
        if ids.includes?("index")
          names["index"] = "_index.json"
          taken << "_index.json"
        end
        conflicts = [] of String
        ids.each do |id|
          next if names.has_key?(id)
          name = "#{id}.json"
          if taken.add?(Utils::PathUtils.output_fold_key(name))
            names[id] = name
          else
            conflicts << id
          end
        end
        conflicts.each do |id|
          dir, separator, stem = id.rpartition('/')
          loop do
            stem = "_#{stem}"
            name = "#{dir}#{separator}#{stem}.json"
            if taken.add?(Utils::PathUtils.output_fold_key(name))
              names[id] = name
              break
            end
          end
        end
        names
      end

      private def self.read_shard_manifest(manifest_file : String) : ShardManifest?
        return unless File.file?(manifest_file)
        parsed = JSON.parse(File.read(manifest_file)).as_h? || return
        shards = parsed["shards"]?.try(&.as_a?) || return
        files = shards.compact_map do |shard|
          next unless fields = shard.as_h?
          next unless (id = fields["id"]?.try(&.as_s?)) && (url = fields["url"]?.try(&.as_s?))
          dir, separator, stem = id.rpartition('/')
          filename = URI.decode(url.rpartition('/').last)
          natural = "#{stem}.json"
          # A generated URL can only add underscores before the id's
          # basename. Match its suffix, since the site's base path may have
          # changed and may itself contain a `/search/` segment.
          next unless filename.ends_with?(natural) && filename.rchop(natural).each_char.all? { |char| char == '_' }
          name = "#{dir}#{separator}#{filename}"
          next if name == MANIFEST_FILENAME || name.includes?('\u0000') || name.includes?('\\')
          path = Path.posix(name)
          next unless path.relative? && path.normalize.to_s == name
          name if url.ends_with?("/#{SHARDS_DIR}/#{URI.encode_path(name)}")
        end.uniq!
        current = parsed["version"]?.try(&.as_i64?) == MANIFEST_VERSION &&
                  parsed[MANIFEST_LAYOUT_KEY]?.try(&.as_i64?) == MANIFEST_LAYOUT_REVISION &&
                  !parsed["fields"]?.try(&.as_a?).nil? && files.size == shards.size
        ShardManifest.new(files, current)
      rescue JSON::ParseException | File::Error
        nil
      end

      private def self.remove_stale_shard(shards_dir : String, name : String) : Nil
        root = File.expand_path(shards_dir)
        path = File.expand_path(File.join(shards_dir, name))
        return unless Utils::OutputGuard.safe_to_delete_file?(path, root)
        File.delete?(path)
        # Drop now-empty nested id directories (`search/ko/`) best-effort.
        dir = File.dirname(path)
        while dir != root && Utils::PathUtils.within?(dir, root)
          break unless Dir.empty?(dir)
          Dir.delete(dir)
          dir = File.dirname(dir)
        end
      rescue File::Error | ArgumentError
        # Best effort: a stale shard is harmless, a failed build is not.
        # ArgumentError: an id holding a NUL (a manifest shipped from
        # `static/`) names no file, and building its path raises.
      end

      private def self.each_entry(pages : Array(Models::Page), config : Models::Config, groups : ShardGroups?, & : Entry ->) : Nil
        # Pre-lowercase field names once instead of per-page per-field
        fields = page_fields(config)
        cjk = config.search.tokenize_cjk
        max_content = config.search.content_max_length

        # Extract base path from base_url for subpath deployments. Use the
        # memoized Config helper rather than re-parsing: it also rescues a
        # malformed base_url (a bare `URI.parse` raised out of the generator
        # and aborted the build) and normalizes a "/" path to "".
        base_path = config.base_path

        split = config.search.split_by_heading
        facets = config.search.facets

        # Documentation often repeats the same heading labels. Bound both
        # the number and size retained, and keep the map local to this
        # writer so it cannot cross tokenization settings.
        labels = {} of String => String if split

        # The streaming writers consume each entry before yielding control
        # back. Only dual output keeps entries alive for later shard writes.
        buffer = Entry.new unless groups
        pages.each do |page|
          data = buffer ? buffer.clear : Entry.new
          html_content = nil

          fields.each do |field|
            case field
            when "title"
              # The root index commonly has an empty title; fall back to the
              # site title so the search entry isn't blank (mirrors llms.cr/feeds).
              # Store the title verbatim: it is plain frontmatter text, and
              # stripping "tags" from it destroyed titles like `Using <canvas>`.
              # XSS safety is the renderer's job — every bundled search UI
              # escapes via escapeHtml() before innerHTML (like feeds escape
              # via escape_xml), so defense belongs there, not in the data.
              data["title"] = search_text(page.title.empty? ? config.title : page.title, cjk)
            when "content"
              html_content = page_html(page, config)
              data["content"] = plain_text(html_content, cjk, max_content)
            when "tags"
              data["tags"] = page.tags
            when "url"
              data["url"] = base_path.empty? ? page.url : base_path + page.url
            when "section"
              data["section"] = page.section
            when "description"
              data["description"] = search_text(page.description || "", cjk)
            end
          end

          # Always include the page language so the client can scope results
          # to the current language (mirrors per-language feeds).
          data["lang"] = page.language || config.default_language
          if version = page.version
            data["version"] = version.name
          end

          # `lang` is already on every record.
          facets.each do |facet|
            case facet
            when "lang"    then next
            when "section" then data["section"] = page.section
            when "tags"    then data["tags"] = page.tags
            else                data[facet] = page.taxonomy_values(facet)
            end
          end

          # All heading records follow the page in both output formats.
          group = groups.try { |shards| shards[shard_key(page, config)] ||= [] of Entry }
          group.try(&.push(data))
          yield data
          if labels
            html_content ||= page_html(page, config)
            title = data["title"]? || search_text(page.title.empty? ? config.title : page.title, cjk)
            page_url = data["url"].as(String)
            each_heading_section(html_content) do |section|
              # In streaming mode the page has already been written, and
              # each heading replaces the same four fields in the same order.
              record = group ? data.dup : data
              record["url"] = "#{page_url}##{section[:id]}"
              record["title"] = title
              label = section[:heading]
              record["heading"] = labels.fetch(label) do
                text = plain_text(label, cjk, 0)
                labels[label] = text if labels.size < 64 && label.bytesize <= 256
                text
              end
              record["content"] = plain_text(section[:body], cjk, max_content)
              group.try(&.push(record))
              yield record
            end
          end
        end
      end

      # The page body as HTML. Reuses the rendered content when available;
      # the fallback passes the site's markdown options so cache-hit pages
      # index the same text a rendered page produces (safe-mode HTML
      # stripping, emoji, extensions).
      private def self.page_html(page : Models::Page, config : Models::Config) : String
        return page.content unless page.content.empty?
        md = config.markdown
        hooks = Content::Processors::RenderHooks.fallback_context(page, config)
        Processor::Markdown.render_body_cached(page.raw_content, safe: md.safe, emoji: md.emoji, lazy_loading: md.lazy_loading, markdown_config: md,
          hooks: hooks, hooks_key: "#{page.url}:#{page.language}")
      end

      # Strip HTML tags AND decode entities so the index stores actual
      # characters (`print("hi")`) rather than the HTML-escaped form
      # (`print(&quot;hi&quot;)`): client-side search matches on the raw
      # stored string. Truncation runs after CJK tokenization so the cap
      # bounds what actually lands in the file.
      private def self.plain_text(html : String, cjk : Bool, max : Int32) : String
        text = HTML.unescape(Utils::TextUtils.strip_html(html))
        truncate_words(search_text(text, cjk), max)
      end

      # ASCII, Latin-1, unified ideographs and precomposed Hangul
      # syllables are NFC-stable in any combination. A combining mark,
      # Jamo or any other character sends the whole field through NFC
      # so it can still compose with the preceding character.
      private def self.search_text(text : String, cjk : Bool) : String
        ascii = true
        text.each_char do |char|
          next if char.ascii?
          ascii = false
          case char.ord
          when 0x80..0xFF, 0x3400..0x4DBF, 0x4E00..0x9FFF, 0xAC00..0xD7A3
            next
          else
            text = text.unicode_normalize(:nfc)
            break
          end
        end
        cjk && !ascii ? Utils::TextUtils.tokenize_cjk(text) : text
      end

      # The h2/h3 sections of a rendered page body, in document order: each
      # heading's real `id` (as the page's own anchor links use it), its
      # inner HTML, and the HTML up to the next h2/h3. A heading without an
      # id still ends the previous section but yields no record: it has no
      # anchor to link to.
      def self.heading_sections(html : String) : Array({id: String, heading: String, body: String})
        sections = [] of {id: String, heading: String, body: String}
        each_heading_section(html) { |section| sections << section }
        sections
      end

      private def self.each_heading_section(html : String, & : {id: String, heading: String, body: String} ->) : Nil
        return unless Utils::ByteScan.includes?(html, "<h") || Utils::ByteScan.includes?(html, "<H")
        # A heading inside an HTML comment has no anchor on the page.
        html = html.gsub(HTML_COMMENT, "") if Utils::ByteScan.includes?(html, "<!--")
        pending = nil
        Utils::TextUtils.scan_headings(html, SPLIT_HEADING_RE, SPLIT_HEADING_OPEN_RE, SPLIT_HEADING_CLOSE_RE) do |match|
          if previous = pending
            if section = heading_section(html, previous, match.byte_begin)
              yield section
            end
          end
          pending = match
        end
        if last = pending
          if section = heading_section(html, last, html.bytesize)
            yield section
          end
        end
      end

      private def self.heading_section(html : String, match : Regex::MatchData, stop : Int32)
        # Generated headings normally have exactly one quoted id. Keep
        # the attribute parser for authored HTML and additional fields.
        start = match.byte_begin(2)
        attrs = html.to_slice[start...match.byte_end(2)]
        id = if attrs.size >= 6 && attrs[0, 5] == " id=\"".to_slice && attrs.index('"'.ord.to_u8, 5) == attrs.size - 1
               html.byte_slice(start + 5, attrs.size - 6)
             else
               attr = match[2].match(HEADING_ID_ATTR) || return
               attr[1]? || attr[2]? || attr[3]? || ""
             end
        id = HTML.unescape(id)
        return if id.empty?
        start = match.byte_end
        {id: id, heading: match[3], body: html.byte_slice(start, stop - start)}
      end

      private def self.write_classic(io : IO, pages : Array(Models::Page), config : Models::Config, groups : ShardGroups?) : Nil
        javascript = case config.search.format.downcase
                     when "fuse_javascript", "elasticlunr_javascript" then true
                     when "fuse_json", "elasticlunr_json"             then false
                     else
                       Logger.warn "Unknown search format '#{config.search.format}'. Defaulting to 'fuse_json'."
                       false
                     end
        io << "var searchData = " if javascript
        JSON.build(io) do |json|
          json.array do
            each_entry(pages, config, groups) do |entry|
              if javascript
                # Escape inline script terminators in the serialized record.
                # An array separator cannot be part of a closing tag.
                row = entry.to_json
                json.raw(Utils::ByteScan.includes?(row, "</") ? row.gsub("</", "<\\/") : row)
              else
                entry.to_json(json)
              end
            end
          end
        end
        io << ';' if javascript
      end
    end
  end
end
