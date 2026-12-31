# Render phase — output paths, URL-collision arbitration, aliases and redirects.
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  # A URL's relative output path, or nil when the URL cannot be published
  # safely. The refuse-outright half of `PathUtils.split_safe_segments` (see
  # there for why dropping a segment is not an option for a writer: it
  # relocates the page onto whatever already occupies the shortened path).
  private def url_output_path(url_path : String) : String?
    Utils::PathUtils.joined_safe_segments(url_path)
  end

  private def alias_output_file(alias_path : String) : String?
    clean = url_output_path(alias_path)
    return unless clean
    # Decide whether this is an explicit file after decoding the URL path.
    return clean if clean.ends_with?(".html") || clean.ends_with?(".htm")
    Path.posix(clean, "index.html").to_s
  end

  private def alias_covers_page_file?(alias_file : String, page_file : String?) : Bool
    return false unless page_file
    page_file == alias_file || page_file.starts_with?("#{alias_file}/")
  end

  # Record that a page the render loop counted could not be published by any
  # sink, so `pages_rendered` can be corrected before it reaches the receipt.
  protected def note_unpublished_page
    @unpublished_pages.add(1)
  end

  # Record that a page actually wrote its output file.
  protected def note_published_page
    @published_pages.add(1)
  end

  # Absolute output path for `page`, or nil when its URL cannot be published
  # safely — either a segment would traverse (see `url_output_path`) or the
  # result lands outside `output_dir`. It must stay nil rather than fall back
  # to `output_dir/<filename>`: that fallback dropped EVERY rejected page onto
  # the site root `index.html`, so the homepage ended up holding whichever
  # page rendered last instead of the page being skipped.
  # The working directory captured for this build (see `@output_cwd`).
  private def output_cwd : String
    @output_cwd || Dir.current
  end

  private def get_output_path(page : Models::Page, output_dir : String, filename : String = "index.html") : String?
    cwd = output_cwd
    if (resolver = @output_resolver) && resolver[0] == output_dir && resolver[1] == cwd
      return resolver[2].call(page.url, filename)
    end
    url_path = url_output_path(page.url)
    return unless url_path
    output_path = File.join(output_dir, url_path, filename)
    Utils::OutputGuard.safe_output_path(output_path, output_dir, cwd)
  end

  # Source + output path pair the cache keys a page by. The output path is
  # nil for a page whose URL escapes the output directory (see above).
  private def cache_paths_for(page : Models::Page, output_dir : String) : {String, String?}
    {cache_source_path(page), get_output_path(page, output_dir)}
  end

  private def cache_source_path(page : Models::Page) : String
    File.join("content", page.path)
  end

  # Only a content-only pass reparses the same set of source paths in
  # place. Recheck each owner before reusing both lookup tables. A prior
  # case-fold warning also needs a fresh pass, even on a case-sensitive FS.
  private def refresh_output_claims(pages : Array(Models::Page)) : Nil
    winners = @output_url_winners
    if @unique_page_claims && winners && winners.size == pages.size &&
       pages.all? { |p| p.render && !p.output_suppressed && p.aliases.empty? && winners[p.url]? == p.path }
      warn_static_dir_case(@page_output_files)
      record_markdown_source_directories(@page_output_files)
      return
    end
    @output_url_winners = compute_output_url_winners(pages)
  end

  # Claim a deterministic owner (page.path) for every output URL. Two passes,
  # both in source-path order so a collision resolves identically on every
  # build: real page URLs claim first — a page's own content always beats a
  # redirect stub, whatever the path order — then aliases claim what's left.
  # Pages with render=false never write output and therefore claim nothing.
  #
  # Recomputed by the full build and by the incremental/rerender paths, so a
  # collision resolved (or introduced) during a serve session doesn't leave
  # a stale winner suppressing writes until restart.
  private def compute_output_url_winners(all_pages : Array(Models::Page), tables : RenderTables? = nil) : Hash(String, String)
    @unique_page_claims = false
    writers = output_writers(all_pages)
    winners = tables.try(&.winners) || Hash(String, String).new(initial_capacity: writers.size)
    @suppressed_aliases.clear

    # Second index, keyed by the output FILE rather than the URL string. Two
    # different URLs can name one file — `/foo/` and `/foo//`, or a pair whose
    # difference decodes away — and keying only on the string let the second
    # page overwrite the first with no warning and an exit code of 0.
    by_file = tables.try(&.files) || Hash(String, String).new(initial_capacity: writers.size)

    # Third index, case- and NFC-folded, because `/Foo/` and `/foo/` ARE the
    # same file on macOS and Windows. The WARNING fires everywhere (a
    # case-sensitive Linux CI must still tell the author their site loses a
    # page on a contributor's Mac), but the write is only suppressed where the
    # filesystem actually folds — suppressing on a case-sensitive host would
    # stop publishing a page that legitimately has both spellings there.
    by_fold = tables.try(&.folded) || Hash(String, String).new(initial_capacity: writers.size)

    # Cleared before every pass, not just set: this runs again on incremental
    # and serve rerenders, so a collision the author has since resolved must
    # stop suppressing the page (and its sitemap/feed/search entries).
    all_pages.each(&.output_suppressed=(false))

    suppressed, folds_case = claim_page_urls(writers, winners, by_file, by_fold)
    unless suppressed.empty?
      page_by_path = writers.index_by(&.path)
      suppressed.each { |path| page_by_path[path].output_suppressed = true }
    end

    # Snapshot before the alias pass: only a page's own HTML counts as
    # authored output for the generated writers (see `page_output_owner`).
    @page_output_files = by_file
    warn_static_dir_case(by_file)

    # A term `_index.md` writes no page, but its aliases redirect to its term
    # page (Builder#write_term_aliases), so they claim like any other.
    alias_owners = writers
    if all_pages.any?(&.term_metadata)
      alias_owners = (writers + all_pages.select(&.term_metadata)).sort_by! { |p| {p.synthesized? ? 1 : 0, p.path} }
    end
    # Key claimed stub files and directories by their case/NFC-folded paths.
    # Build the directory map on the first stub file.
    stub_files = {} of String => {String, String}
    claimed_dirs : Hash(String, {String, String, Bool})? = nil
    # Only a numeric directory ending in index.html can be a pager.
    # Gather section writers on demand, preserving claim order.
    pager_writers : Array(Models::Section)? = nil
    alias_owners.each do |page|
      next if page.aliases.empty?
      own_file = Utils::PathUtils.output_file_key(page.url).try { |dir| Path.posix(dir, "index.html").to_s }
      page.aliases.each do |a|
        norm = Utils::PathUtils.normalize_alias_url(a)
        if prev_path = winners[norm]?
          # An alias duplicating its OWN page's URL is silently ignored at
          # write time (generate_aliases); only cross-page collisions warn.
          unless prev_path == page.path
            Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' collides with '#{prev_path}' and is not written"
          end
          next
        end

        # A section's `/page/N/` pager pages are its own content, written by
        # its render, so they beat a redirect stub too. Without the claim the
        # winner was write order: the pager page on a cold build, the stub on
        # a `--cache` build that re-rendered only the aliasing page.
        alias_file = alias_output_file(a)
        if alias_file && alias_file.matches?(/\/[1-9]\d*\/index\.html\z/)
          pager_writers ||= writers.compact_map(&.as?(Models::Section))
          if owner = pager_page_owner(alias_file, pager_writers)
            Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' collides with a pagination page of '#{owner}' and is not written"
            winners[norm] = owner
            next
          end
        end

        # A redirect stub is a published file too, so it goes through the same
        # file/fold identity check a page URL does.
        if file_key = alias_file
          # The folded directory map can hold another spelling of this path.
          # Check against the exact owner file before claiming the stub.
          next if alias_covers_page_file?(file_key, own_file)
          if (prev_path = by_file[file_key]?) && prev_path != page.path
            Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' collides with '#{prev_path}' and is not written"
            winners[norm] = prev_path
            next
          end

          # Every stub writes a file, including a pretty alias such as
          # `/old/` that writes `old/index.html`. Reject a stub when that
          # file is a directory claimed by a page or an earlier alias, or
          # when a parent directory was claimed as an earlier alias file.
          dirs = (claimed_dirs ||= output_dirs(by_file))
          fold_key = Utils::PathUtils.output_fold_key(file_key)
          clash = dirs[fold_key]?.try { |spelling, dir_owner, alias_claim| {dir_owner, spelling == file_key, alias_claim} }
          unless clash || stub_files.empty?
            dir = File.dirname(file_key)
            until dir == "."
              if stub = stub_files[Utils::PathUtils.output_fold_key(dir)]?
                clash = {stub[1], stub[0] == dir, true}
                break
              end
              dir = File.dirname(dir)
            end
          end
          if clash
            owner, exact, alias_claim = clash
            folds_case = Utils::PathUtils.case_folding_fs?(Dir.current) if !exact && folds_case.nil?
            if owner == page.path && !alias_claim
              # The writer quietly drops a stub naming its own page's
              # directory. It must not claim that path against later aliases.
              next if exact || folds_case
            elsif exact
              other = owner == page.path ? "an earlier alias on the same page" : "'#{owner}'"
              Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' collides with #{other} (a file where the other needs a directory) and is not written"
            else
              Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' differs from a directory or file of '#{owner}' only in letter case or Unicode form, which name the same path on macOS and Windows"
            end
            if exact || folds_case
              @suppressed_aliases << {page.path, norm} if owner == page.path
              winners[norm] = owner
              next
            end
          end

          if (prev_path = by_fold[fold_key]?) && prev_path != page.path
            Logger.warn "Duplicate alias output path '#{norm}' — alias on '#{page.path}' differs from '#{prev_path}' only in letter case or Unicode form, which name the same file on macOS and Windows"
            folds_case = Utils::PathUtils.case_folding_fs?(Dir.current) if folds_case.nil?
            if folds_case
              winners[norm] = prev_path
              next
            end
          else
            by_fold[fold_key] = page.path
          end

          # Copy only on the first alias that actually claims a file.
          by_file = by_file.dup if by_file.same?(@page_output_files)
          by_file[file_key] = page.path
          stub_files[fold_key] ||= {file_key, page.path}
          claim_output_dirs(dirs, file_key, page.path)
        end

        winners[norm] = page.path
      end
    end

    record_markdown_source_directories(by_file)
    @unique_page_claims = suppressed.empty? && folds_case.nil? && writers.size == all_pages.size &&
                          writers.all?(&.aliases.empty?)
    winners
  end

  # Folded directory => {spelling, owner, claimed by an alias}.
  private def output_dirs(files : Hash(String, String)) : Hash(String, {String, String, Bool})
    dirs = {} of String => {String, String, Bool}
    files.each { |file, owner| claim_output_dirs(dirs, file, owner) }
    dirs
  end

  private def claim_output_dirs(dirs : Hash(String, {String, String, Bool}), file : String, owner : String) : Nil
    # Nothing is written to a path this long, and it has thousands of parents.
    return if file.bytesize > Utils::FileSafe::MAX_PATH_BYTES
    dir = File.dirname(file)
    alias_claim = !@page_output_files.has_key?(file)
    until dir == "."
      key = Utils::PathUtils.output_fold_key(dir)
      # Its ancestors were added with it.
      break if dirs.has_key?(key)
      dirs[key] = {dir, owner, alias_claim}
      dir = File.dirname(dir)
    end
  end

  # A `static/` directory and a page directory spelled alike but for letter
  # case (`static/reference/`, `content/Reference/`) are ONE output directory
  # on macOS and Windows. Whichever is written first names it there, so the
  # other side's URLs 404 on a case-sensitive host, and a cold and a `--cache`
  # build can spell it differently. Neither side is the wrong one, so nothing
  # is suppressed: the author has to rename. Warned everywhere, like the page
  # collisions above. `page_files` maps output files to source paths.
  private def warn_static_dir_case(page_files : Hash(String, String)) : Nil
    static = {} of String => String
    @static_dirs.each do |dir|
      until dir == "."
        key = Utils::PathUtils.output_fold_key(dir)
        break if static.has_key?(key)
        static[key] = dir
        dir = File.dirname(dir)
      end
    end
    return if static.empty?

    seen = Set(String).new
    page_files.each do |file, page_path|
      dir = File.dirname(file)
      until dir == "." || !seen.add?(dir)
        other = static[Utils::PathUtils.output_fold_key(dir)]?
        # Compared in NFC: a name in two Unicode forms is not a case clash.
        if other && Utils::PathUtils.nfc(File.basename(other)) != Utils::PathUtils.nfc(File.basename(dir))
          Logger.warn "Output directory '#{dir}/' of '#{page_path}' and 'static/#{other}/' differ only in letter case, which name the same directory on macOS and Windows — rename one, or the URLs of the other break there or on a case-sensitive host"
        end
        dir = File.dirname(dir)
      end
    end
  end

  # Pages that write their own HTML, in claim order. Authored pages claim
  # before `[[content.generate]]` pages: when a generated slug lands on an
  # authored URL, the authored page must own the file deterministically —
  # never "whichever path sorts first". Sites without generated pages sort
  # identically to the plain path sort this replaces (every key is {0, path}).
  private def output_writers(pages : Array(Models::Page)) : Array(Models::Page)
    # The usual case keeps every page. Filter a single sized copy so a
    # later sort can never reorder the caller's array.
    writers = pages.dup.select!(&.render)
    # Discovery is already in path order on flat ASCII sites. Avoid the
    # decorated sort there, but keep the original tie order on mixed sites.
    ordered = writers.each_with_index.all? do |page, i|
      !page.synthesized? && (i == 0 || writers[i - 1].path <= page.path)
    end
    return writers if ordered
    writers.sort_by! { |p| {p.synthesized? ? 1 : 0, p.path} }
  end

  # The URL-claim pass of compute_output_url_winners: fills `winners`,
  # `by_file` and `by_fold` and returns the paths of the writers that lose
  # their URL (plus whether the filesystem folds case, when it was probed).
  # `quiet` is the dry run the parse phase takes to know, before the render
  # phase claims for real, which pages will publish (ParseContent's term
  # metadata match).
  private def claim_page_urls(
    writers : Array(Models::Page),
    winners : Hash(String, String),
    by_file : Hash(String, String),
    by_fold : Hash(String, String),
    quiet : Bool = false,
  ) : {Set(String), Bool?}
    suppressed = Set(String).new
    folds_case : Bool? = nil
    index_dirs = {} of String => String
    folded_index_dirs = {} of String => String
    writers.each do |page|
      url = page.url
      if prev_path = winners[url]?
        unless quiet
          # Page URLs are NFC, so two names that only a normalization-
          # sensitive file system (ext4) keeps apart land here — and print
          # identically, so say why.
          same_name = Utils::PathUtils.nfc(page.path) == Utils::PathUtils.nfc(prev_path)
          Logger.warn "Duplicate output path '#{url}' — '#{page.path}' collides with '#{prev_path}' and is not written#{" (the two file names differ only in Unicode form, NFC vs NFD: rename or remove one)" if same_name}"
        end
        suppressed << page.path
        next
      end

      # nil = this URL is unpublishable (a segment traverses or hides a
      # separator); write_output refuses it by itself and it claims nothing.
      # It still has to be marked suppressed: the discovery surfaces
      # (sitemap, feeds, search index, llms.txt) and the auto-OG generator
      # only consult `output_suppressed`, so without this the build warned
      # "Not publishing", wrote no file, and then advertised the URL in
      # sitemap.xml and search.json anyway — and rendered an OG image for it.
      output_path = Utils::PathUtils.output_file_key(url)
      suppressed << page.path if output_path.nil?
      if output_path
        # output_file_key already joined the nonempty segments with '/'.
        file_key = output_path.empty? ? "index.html" : "#{output_path}/index.html"
        if prev_path = by_file[file_key]?
          Logger.warn "Duplicate output path '#{url}' — '#{page.path}' collides with '#{prev_path}' and is not written" unless quiet
          # Point the loser's own URL key at the winner: every sink asks
          # `collision_suppressed?(page, page.url)`, so this is what makes the
          # warning true instead of merely informative.
          winners[url] = prev_path
          suppressed << page.path
          next
        end

        fold_key = Utils::PathUtils.output_fold_key(file_key)
        # Only a dot in the URL itself can introduce an index.html
        # directory. Still check earlier directory claims in both maps.
        dotted = output_path.includes?('.')
        if owner = index_directory_collision(file_key, by_file, index_dirs, dotted)
          Logger.warn "Duplicate output path '#{url}' — '#{page.path}' collides with '#{owner}' (a file where the other needs a directory) and is not written" unless quiet
          winners[url] = owner
          suppressed << page.path
          next
        end

        folded_file_owner = by_fold[fold_key]?
        if prev_path = folded_file_owner || index_directory_collision(fold_key, by_fold, folded_index_dirs, dotted)
          unless quiet
            detail = folded_file_owner ? "the same file" : "a file and directory at the same path"
            Logger.warn "Duplicate output path '#{url}' — '#{page.path}' differs from '#{prev_path}' only in letter case or Unicode form, which name #{detail} on macOS and Windows"
          end
          # Probed lazily: a collision like this is rare, and the probe costs
          # two stat calls. `Dir.current` stands in for the output directory,
          # which hwaro always writes inside the project it was invoked on.
          folds_case = Utils::PathUtils.case_folding_fs?(Dir.current) if folds_case.nil?
          if folds_case
            winners[url] = prev_path
            suppressed << page.path
            next
          end
        end

        by_fold[fold_key] ||= page.path
        by_file[file_key] = page.path
        if dotted
          each_index_directory(file_key) { |dir| index_dirs[dir] ||= page.path }
          each_index_directory(fold_key) { |dir| folded_index_dirs[dir] ||= page.path }
        end
      end

      winners[url] = page.path
    end

    {suppressed, folds_case}
  end

  # Page files end in index.html. A format or pagination conflict
  # requires a dot in a directory component before that final name.
  private def dotted_output_directory?(file : String) : Bool
    size = file.bytesize - "index.html".bytesize
    size > 0 && !file.to_slice[0, size].index('.'.ord.to_u8).nil?
  end

  # Only directories named index.html can conflict with a page's HTML file.
  # A claim can run into an earlier one in either direction.
  private def index_directory_collision(file : String, files : Hash(String, String), directories : Hash(String, String), dotted : Bool) : String?
    if owner = directories[file]?
      return owner
    end
    return unless dotted
    each_index_directory(file) do |dir|
      if owner = files[dir]?
        return owner
      end
    end
    nil
  end

  private def each_index_directory(file : String, & : String ->) : Nil
    return unless Utils::ByteScan.includes?(file, "index.html/")
    dir = File.dirname(file)
    until dir == "."
      yield dir if File.basename(dir) == "index.html"
      dir = File.dirname(dir)
    end
  end

  # The writers that would lose their URL to another page; no warnings, no
  # page state touched. Public for the doctor, which pairs translations the
  # way the build does and so must drop the same pages.
  def output_losers(pages : Array(Models::Page), tables : RenderTables? = nil) : Set(String)
    writers = output_writers(pages)
    winners = tables.try(&.winners) || Hash(String, String).new(initial_capacity: writers.size)
    by_file = tables.try(&.files) || Hash(String, String).new(initial_capacity: writers.size)
    by_fold = tables.try(&.folded) || Hash(String, String).new(initial_capacity: writers.size)
    losers = claim_page_urls(writers, winners, by_file, by_fold, quiet: true)[0]
    if tables
      winners.clear
      by_file.clear
      by_fold.clear
    end
    losers
  end

  # The section whose render writes the pager page file `file_key`
  # (`<section dir>/<paginate_path>/<N>/index.html`, N ≥ 2, the decoded
  # output path `paginated_output_path` writes), or nil. Compared as files,
  # not URLs: a pager URL escapes `paginate_path` (`/blog/p%23x/2/`) while
  # its directory keeps the raw name (`blog/p#x/2/`).
  private def pager_page_owner(file_key : String, writers : Array(Models::Section)) : String?
    return unless (site = @site) && (templates = @templates)
    writers.each do |section|
      next unless dir = url_output_path(section.url.lchop("/").rstrip("/"))
      base = dir.empty? ? "#{section.paginate_path}/" : "#{dir}/#{section.paginate_path}/"
      next unless file_key.starts_with?(base) && (match = file_key[base.size..].match(/\A([1-9]\d*)\/index\.html\z/))
      number = match[1].to_i? || next
      next unless number >= 2 && paginated_section?(section, determine_template(section, templates, site))
      return section.path if number <= section_pagination(section, site).paginated_pages.size
    end
  end

  # The page whose own HTML lands on `output_path` (inside `output_dir`),
  # or nil. A generated page — a paginator's `/page/N/`, a taxonomy index or
  # term page — whose path an authored page already publishes is not
  # written: authored content wins a path (the `[[content.generate]]` rule),
  # deterministically, where the generated write used to race the page's
  # under parallel render or silently replace it after.
  def page_output_owner(output_path : String, output_dir : String) : String?
    return if @page_output_files.empty?
    return unless key = Utils::PathUtils.relative_path(output_path, output_dir)
    @page_output_files[key]?
  end

  # True when this page is not the deterministic owner of `url_key` (see
  # compute_output_url_winners) and must not write it.
  private def collision_suppressed?(page : Models::Page, url_key : String) : Bool
    return false unless winners = @output_url_winners
    (winner = winners[url_key]?) ? winner != page.path : false
  end

  private def generate_redirect_page(
    page : Models::Page,
    site : Models::Site,
    output_dir : String,
    verbose : Bool = false,
  )
    redirect_url = page.redirect_to
    return unless redirect_url
    redirect_url = resolve_redirect_target(page, site, redirect_url)

    # Prefix a root-relative target with `base_url`'s path component, exactly
    # as generate_aliases does: without it, `redirect_to = "/about/"` on a
    # site deployed under `/repo/` sent readers to the domain root, which 404s.
    # `with_base_path` leaves http(s) and protocol-relative targets untouched,
    # so an intentional off-site redirect still works.
    redirect_url = site.config.with_base_path(redirect_url)
    return if collision_suppressed?(page, page.url)

    # Same refusal contract as the main page sink: a redirect stub is still a
    # published file, so a traversing URL must be refused loudly rather than
    # written to whatever `sanitize_path` collapses it to. `/../` collapsed to
    # `""`, which put the redirect stub on `<output_dir>/index.html` — on a
    # site without its own `content/index.md` that stub BECAME the homepage.
    url_path = url_output_path(page.url)
    unless url_path
      Logger.warn "Not publishing #{page.path}: its URL #{page.url.inspect} cannot be written inside the output directory (a path segment traverses, escapes it or names .git). Rename the file or set an explicit `slug`/`path` in its front matter."
      note_unpublished_page
      return
    end
    candidate = File.join(output_dir, url_path, "index.html")
    output_path = Utils::OutputGuard.safe_output_path(candidate, output_dir, output_cwd)
    unless output_path
      Logger.warn "Skipping redirect outside output directory: #{candidate}"
      note_unpublished_page
      return
    end

    ensure_dir(Path[output_path].dirname.to_s)
    publish_output(output_path, Utils::RedirectHtml.full_redirect(redirect_url))
    note_published_page
    Logger.action :create, output_path if verbose
  end

  # `redirect_to = "@/blog/post.md"` names a content file the way an `@/`
  # body link does, and resolves the same way (query/fragment kept); it was
  # emitted literally as `url=@/blog/post.md`. An unresolved target is kept
  # as written and reported like an unresolved body link.
  private def resolve_redirect_target(page : Models::Page, site : Models::Site, target : String, *, warn : Bool = true) : String
    return target unless target.starts_with?("@/")
    rest = target.lchop("@/")
    split = rest.index(/[?#]/) || rest.size
    pages_by_path = @pages_by_path || build_pages_by_path(site)
    if dest = Content::Processors::InternalLinkResolver.page_for(pages_by_path, rest[0, split])
      url = dest.url.starts_with?('/') ? dest.url : "/#{dest.url}"
      return "#{url}#{rest[split..]}"
    end
    return target unless warn
    Logger.warn "`redirect_to` #{target.inspect} in '#{page.path}' could not be resolved: page not found."
    if site.config.links.broken_internal == "error"
      @broken_links_mutex.synchronize { @broken_internal_links << "#{page.path} → #{target} (page not found)" }
    end
    target
  end

  # The redirect stubs `page`'s aliases publish: yields each one's URL
  # (`normalize_alias_url`, the spelling collisions are keyed by) and the
  # file it is written to. ONE decision
  # feeds the writer (`generate_aliases`) and `Builder#plan_urls`, so the
  # URL preview cannot list a stub the build refuses.
  private def each_alias_output(page : Models::Page, output_dir : String, except : Set(String)? = nil, & : String, String ->) : Nil
    return if page.aliases.empty?
    own_url = Utils::PathUtils.normalize_alias_url(page.url)
    own_path = Utils::PathUtils.output_file_key(page.url)
    own_file = Path.posix(own_path, "index.html").to_s if own_path
    own_fold = Utils::PathUtils.output_fold_key(own_file) if own_file
    folds_case : Bool? = nil
    page.aliases.each do |alias_path|
      norm = Utils::PathUtils.normalize_alias_url(alias_path)
      # An alias pointing at the page's own URL would overwrite the real
      # content with a redirect stub to itself.
      next if norm == own_url
      next if @suppressed_aliases.includes?({page.path, norm})
      next if collision_suppressed?(page, norm)
      next if except.try(&.includes?(norm))

      alias_file = alias_output_file(alias_path)
      unless alias_file
        # NOT counted as an unpublished page: the page itself published
        # fine, only one of its redirect stubs was refused. Counting it
        # here made the receipt claim "N not published" for pages that are
        # on disk, and inflated `pages_not_published` in `--json` by one
        # per bad alias.
        Logger.warn "Skipping alias #{alias_path.inspect} on #{page.path}: a path segment would escape the output directory."
        next
      end
      # Encoded paths and case-folded paths can point to the page's own
      # file — or, for a stub that is a file (`/legacy.html` on the page at
      # `/legacy.html/` or `/legacy.html/post/`), name a directory that file
      # lives in.
      next if alias_covers_page_file?(alias_file, own_file)
      alias_fold = Utils::PathUtils.output_fold_key(alias_file)
      if alias_covers_page_file?(alias_fold, own_fold)
        # The output directory's filesystem; a plan (`Builder#plan_urls`)
        # runs before it exists and probes the project's instead.
        folds_case = Utils::PathUtils.case_folding_fs?(Dir.exists?(output_dir) ? output_dir : Dir.current) if folds_case.nil?
        next if folds_case
      end
      dest_path = File.join(output_dir, alias_file)
      # Same refusal, reported the same way: a silent `next` here left an
      # alias the user declared simply absent from the output with no trace
      # in the log.
      unless Utils::OutputGuard.within_output_dir?(dest_path, output_dir)
        Logger.warn "Skipping alias #{alias_path.inspect} on #{page.path}: it resolves outside the output directory."
        next
      end

      yield norm, dest_path
    end
  end

  private def generate_aliases(page : Models::Page, site : Models::Site, output_dir : String, verbose : Bool, except : Set(String)? = nil)
    each_alias_output(page, output_dir, except) do |_, dest_path|
      ensure_dir(File.dirname(dest_path))

      # Prefix the page's root-relative URL with `base_url`'s path component so
      # the redirect still resolves when the site is deployed under a subpath
      # (e.g. GitHub Pages project sites at `/repo/`). `page.url` may arrive
      # without a leading slash (see sitemap), so normalize before prefixing;
      # `with_base_path` is a no-op for a domain-root deployment.
      target = page.url.starts_with?('/') ? page.url : "/#{page.url}"
      redirect_url = site.config.with_base_path(target)
      # The canonical is absolute (base_url + target), the same URL the
      # target page itself declares.
      canonical = Content::Seo::Tags.canonical_url(page, site.config)
      publish_output(dest_path, Utils::RedirectHtml.simple_redirect(redirect_url, canonical))
      # The page's front matter is the only record that this stub exists, so a
      # page that is deleted (or drops the alias) has to take it along.
      record_page_derived_output(page.path, dest_path)
      Logger.action :create, dest_path, Logger::Role::Warn if verbose
    end
  end
end
