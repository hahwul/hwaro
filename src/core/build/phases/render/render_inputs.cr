# Render phase — the `--cache` key for what templates read outside the
# tracked files.
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
#
# The global cache key (Initialize) covers config, templates, data/ and the
# CLI options. Templates also read things none of those cover, so a warm
# build kept serving pages rendered against the old value:
#
#   * build-derived globals — the fingerprinted `asset()` bundle names (the
#     AfterInitialize asset hook produces them AFTER the key is set) and the
#     `[auto_includes]` / local-highlight tags with their `?v=` digest and,
#     under `[assets] sri`, their `integrity` digests;
#   * reads made mid-render — `env()`, `load_data()` of a file outside data/,
#     the source image behind `resize_image()`, where `get_url()` publishes a
#     bundle asset, and the wall clock behind
#     `now()` and the `current_year`/`current_date`/`current_datetime`
#     variables.
#
# The second group is only knowable by rendering, so the render records it
# (`TemplateEngine.record_render_read`) and the cache keeps the read KEYS;
# the next warm build re-reads those keys and compares one digest over all
# of it before any page is filtered.
module Hwaro::Core::Build::Phases::Render
  # `current_year`/`current_date`/`current_datetime` are computed once per
  # build (build_global_vars) and read by plain name, so the render cannot
  # tell which pages print them: record the clock read when any template
  # mentions one. A footer's copyright year then re-renders every page once
  # per year, not never.
  private def record_clock_variable_reads(templates : Hash(String, String)) : Nil
    Content::Processors::TemplateEngine::CLOCK_VARIABLE_FORMAT.each do |name, format|
      next unless templates.each_value.any? { |source| Utils::ByteScan.includes?(source, name) }
      Content::Processors::TemplateEngine.record_clock_read(format)
    end
  end

  # Digest of the build-derived template globals. Computed once per build.
  private def render_globals_digest(config : Models::Config, cache_busting : Bool) : String
    digest = Digest::SHA256.new
    manifest = Content::Hooks::AssetHooks.manifest
    manifest.keys.sort!.each do |name|
      Utils::DigestUtils.update_length_prefixed(digest, name)
      Utils::DigestUtils.update_length_prefixed(digest, manifest[name])
    end
    cache_bust = cache_busting ? compute_cache_bust(config) : ""
    Utils::DigestUtils.update_length_prefixed(digest, cache_bust)
    # The tag list itself, not just the digest: an empty file added to an
    # auto-include dir adds a `<link>` without moving `?v=`.
    sri_root = sri_root(config)
    Utils::DigestUtils.update_length_prefixed(digest, config.auto_includes.all_tags(config.base_url, cache_bust, sri_root, config.static))
    # `[assets] sri` prints a digest of the emitted bytes into the tags; the
    # `?v=` above is "" under --skip-cache-busting and never covers the
    # highlight files' bytes, so fold the tags themselves.
    Utils::DigestUtils.update_length_prefixed(digest, config.highlight.tags(cache_bust, sri_root, config.base_path)) if sri_root
    # `search_tags` carries i18n strings and the assets' digests.
    Content::SearchUi.tags_by_language(config, @i18n_translations, cache_busting, sri_root).each do |lang, tags|
      Utils::DigestUtils.update_length_prefixed(digest, lang)
      Utils::DigestUtils.update_length_prefixed(digest, tags)
    end
    if markdown_source_copy?
      Utils::DigestUtils.update_length_prefixed(digest, "markdown-source-directories")
      @markdown_source_directories.to_a.sort!.each do |directory|
        Utils::DigestUtils.update_length_prefixed(digest, directory)
      end
      unless @markdown_source_claimed_files.empty?
        Utils::DigestUtils.update_length_prefixed(digest, "markdown-source-files")
        @markdown_source_claimed_files.to_a.sort!.each do |file|
          Utils::DigestUtils.update_length_prefixed(digest, file)
        end
      end
    end
    digest.hexfinal
  end

  # Stored next to the read keys as a stamp per recorded file. A file whose
  # mtime, size and resolved path still match reuses its stamped digest
  # instead of reading the file — like `Cache#changed?` for content files.
  # Without it every warm
  # build re-hashed every `resize_image()` source: a site with 1.4 GB of
  # photos went from 0.03s to 2.5s for a build that rendered nothing. A
  # touched-but-identical file (a fresh CI checkout) is re-hashed once and
  # still matches, because only the digest — never the stamp — reaches the
  # render-inputs hash. A file whose mtime was not yet `Cache.stable_mtime?`
  # gets no stamp (racy-git), so a same-size rewrite inside that timestamp
  # tick is re-hashed rather than masked.
  private RENDER_INPUT_STAMP_PREFIX    = "stamp:"
  private RENDER_INPUT_STAMP_V2_PREFIX = "stamp:v2:"
  # In-memory memo key for the CURRENT stamp of a file (NUL keeps it apart
  # from every real read key).
  private RENDER_INPUT_STAMP_MEMO = "\0stamp:"
  # Set once `values` holds the build's bundle asset URLs.
  private RENDER_INPUT_BUNDLE_MEMO = "\0bundle_assets"

  # One digest over the globals and the current value of every read in
  # `keys`. SHA-256 rather than MD5: env values (possibly secrets) are folded
  # in, and only this digest is written to `.hwaro_cache.json`. `values`
  # memoizes per-key reads within one build (the digest is taken twice).
  # Stamp entries in `keys` are the previous build's (see above); they feed
  # the fast path and are not themselves digested.
  private def render_inputs_digest(globals : String, keys : Array(String), values : Hash(String, String)) : String
    stamps = previous_render_input_stamps(keys)
    digest = Digest::SHA256.new
    Utils::DigestUtils.update_length_prefixed(digest, globals)
    # Refresh cached HTML from the old load_data() memo, which shared parsed
    # results across formats when different aliases resolved to one file.
    if keys.any?(&.starts_with?(Content::Processors::TemplateEngine::FILE_READ_PREFIX))
      Utils::DigestUtils.update_length_prefixed(digest, "file-read-v2")
    end
    keys.each do |key|
      next if key.starts_with?(RENDER_INPUT_STAMP_PREFIX)
      Utils::DigestUtils.update_length_prefixed(digest, key)
      value = values[key] ||= render_read_value(key, stamps, values)
      Utils::DigestUtils.update_length_prefixed(digest, value)
    end
    digest.hexfinal
  end

  # The taxonomy generator renders in the Generate phase, after
  # `record_render_reads` stored this build's keys, so a read only a term or
  # taxonomy template makes (an `env()`, a `load_data()` outside data/) is
  # folded in here. `taxonomy_outputs_unchanged?` keeps last build's term
  # pages only because a change to one of these reads invalidates the build
  # like any other recorded read. Nothing to do without `--cache` or in serve.
  def record_taxonomy_render_reads : Nil
    state = @render_reads_state
    build_cache = @cache
    return unless state && build_cache
    reads = Content::Processors::TemplateEngine.take_render_reads
    return if reads.empty?
    render_globals, values = state
    keys = (reads.to_a + build_cache.render_input_keys).uniq.sort!
    build_cache.record_render_inputs(render_inputs_digest(render_globals, keys, values), stamped_render_input_keys(keys, values))
  end

  # Does this build record the taxonomy templates' reads? (see above)
  def taxonomy_render_reads_recorded? : Bool
    !@render_reads_state.nil?
  end

  # The keys to persist: the real read keys plus a fresh stamp for every
  # file among them that exists (computed by `render_inputs_digest`).
  private def stamped_render_input_keys(keys : Array(String), values : Hash(String, String)) : Array(String)
    real = keys.reject(&.starts_with?(RENDER_INPUT_STAMP_PREFIX))
    stamps = real.compact_map do |key|
      next unless key.starts_with?(Content::Processors::TemplateEngine::FILE_READ_PREFIX)
      values[RENDER_INPUT_STAMP_MEMO + key[Content::Processors::TemplateEngine::FILE_READ_PREFIX.size..]]?
    end
    (real + stamps).sort!
  end

  # Legacy stamps omitted the resolved path. Rehash those files once.
  private def previous_render_input_stamps(keys : Array(String)) : Hash(String, {Int64, Int64, String, String})
    stamps = {} of String => {Int64, Int64, String, String}
    keys.each do |key|
      next unless key.starts_with?(RENDER_INPUT_STAMP_V2_PREFIX)
      parts = key[RENDER_INPUT_STAMP_V2_PREFIX.size..].split(':', 5)
      next unless parts.size == 5
      mtime_text, size_text, target_hash, digest, path = parts
      mtime = mtime_text.to_i64?
      size = size_text.to_i64?
      next unless mtime && size
      stamps[path] = {mtime, size, target_hash, digest}
    end
    stamps
  end

  # The current value behind one recorded read: the env value (set vs unset
  # kept distinct — `env("X")` renders differently for each), or a content
  # digest of the file (from its stamp when the file and target are unchanged).
  private def render_read_value(key : String, stamps : Hash(String, {Int64, Int64, String, String}), values : Hash(String, String)) : String
    if key.starts_with?(Content::Processors::TemplateEngine::ENV_READ_PREFIX)
      name = key[Content::Processors::TemplateEngine::ENV_READ_PREFIX.size..]
      (value = ENV[name]?) ? "=#{value}" : "<unset>"
    elsif key.starts_with?(Content::Processors::TemplateEngine::FILE_READ_PREFIX)
      path = key[Content::Processors::TemplateEngine::FILE_READ_PREFIX.size..]
      begin
        now = Time.utc.to_unix_ms
        resolved = Utils::PathUtils.publishable_project_source(path, Dir.current)
        return "<absent>" unless resolved
        info = File.info?(resolved)
        return "<absent>" unless info && info.file?
        target_hash = Digest::MD5.hexdigest(resolved)
        mtime = info.modification_time.to_unix_ms
        size = info.size.to_i64
        stamp = stamps[path]?
        md5 = if stamp && stamp[0] == mtime && stamp[1] == size && stamp[2] == target_hash
                stamp[3]
              else
                Digest::MD5.new.file(resolved).hexfinal
              end
        if Cache.stable_mtime?(mtime, now)
          values[RENDER_INPUT_STAMP_MEMO + path] = "#{RENDER_INPUT_STAMP_V2_PREFIX}#{mtime}:#{size}:#{target_hash}:#{md5}:#{path}"
        end
        md5
      rescue File::NotFoundError
        "<absent>"
      rescue File::Error | IO::Error
        "<unreadable>"
      end
    elsif key.starts_with?(Content::Processors::TemplateEngine::CLOCK_READ_PREFIX)
      format = key[Content::Processors::TemplateEngine::CLOCK_READ_PREFIX.size..]
      Content::Processors::Filters::DateFilters.format_time(Time.local, format)
    elsif key.starts_with?(Content::Processors::TemplateEngine::ASSET_READ_PREFIX)
      name = key[Content::Processors::TemplateEngine::ASSET_READ_PREFIX.size..]
      Content::Hooks::AssetHooks.integrity(name, record: false) || "<absent>"
    elsif key.starts_with?(Content::Processors::TemplateEngine::BUNDLE_ASSET_READ_PREFIX)
      # The whole map lands in `values` once; a key missing from it names no
      # bundle asset.
      unless values.has_key?(RENDER_INPUT_BUNDLE_MEMO)
        values[RENDER_INPUT_BUNDLE_MEMO] = ""
        @site.try do |site|
          bundle_asset_urls(site).each do |asset, url|
            values[Content::Processors::TemplateEngine::BUNDLE_ASSET_READ_PREFIX + asset] = url
          end
        end
      end
      values[key]? || "<none>"
    else
      ""
    end
  end
end
