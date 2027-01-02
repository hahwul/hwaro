# Phase: Transform — site population, taxonomy, related posts
#
# Handles the transformation phase: populating the site model with
# pages and sections, aggregating authors, computing series groupings,
# computing related posts, and building lookup indices.

module Hwaro::Core::Build::Phases::Transform
  private def execute_transform_phase(ctx : Lifecycle::BuildContext, profiler : Profiler) : Lifecycle::HookResult
    profiler.start_phase("Transform")
    result = @lifecycle.run_phase(Lifecycle::Phase::Transform, ctx) do
      Logger.status_phase("transform")
      # Hooks handle transformation (Markdown → HTML)
    end
    profiler.end_phase
    return result if result != Lifecycle::HookResult::Continue

    site = @site || raise "Site not initialized"
    # Populate site with pages and sections from context
    site.pages = ctx.pages
    site.sections = ctx.sections

    aggregate_site_authors(site)

    # Both computations see the same writers after the Transform hooks.
    series = site.config.series.enabled && site.pages.any?(&.series)
    related = site.config.related.enabled && site.config.related.limit > 0
    if series || related
      losers = site_output_losers(site)
      compute_series(site, losers) if series
      compute_related_posts(site, losers) if related
    end

    # `page.backlinks` were filled in ParseContent, before the summaries.

    # Build optimized lookup indices
    site.build_lookup_index

    Lifecycle::HookResult::Continue
  end

  # Link lower/higher page navigation for previous/next page links.
  # Builds a flat ordered list following sidebar/TOC order (like mdBook/Docusaurus):
  # section index → section pages → subsection index → subsection pages → ...
  # This enables cross-section navigation following the natural reading order.
  private def link_page_navigation(ctx : Lifecycle::BuildContext, losers = output_losers(ctx.all_pages))
    default_lang = ctx.site.try(&.config.default_language) || ""
    build_reading_orders(ctx.sections, ctx.pages, default_lang, losers).each do |flat_list|
      flat_list.each_with_index do |page, idx|
        page.lower = idx > 0 ? flat_list[idx - 1] : nil
        page.higher = idx < flat_list.size - 1 ? flat_list[idx + 1] : nil
      end
    end
  end

  # Build the flat reading order used for prev/next, one list per language.
  # `section` is language-blind (`posts/_index.md` and `posts/_index.ko.md`
  # both have section "posts"), so a single global list interleaved
  # languages — an English page's "next" was its own translation. Each
  # language links as a self-contained chain, matching how ancestors
  # (build_subsections) and section listings (Site#pages_for_section) are
  # already scoped. Single-language sites (language nil everywhere) collapse
  # to one partition and keep the previous order exactly.
  #
  # Versions partition the same way: each `[[versions.list]]` directory is
  # its own chain (a v1 page's "next" must never be a v2 page), keyed by
  # {language, version name}. Unversioned content keeps the nil-version
  # partition, so sites without versions are unaffected.
  private def build_reading_orders(
    sections : Array(Models::Section),
    pages : Array(Models::Page),
    default_lang : String,
    losers = output_losers((pages + sections).as(Array(Models::Page))),
  ) : Array(Array(Models::Page))
    sections_by_lang = sections.group_by { |s| {s.language || default_lang, s.version.try(&.name)} }
    pages_by_lang = pages.group_by { |p| {p.language || default_lang, p.version.try(&.name)} }
    # Every language's sections, for sort settings a partition lacks.
    all_sections = {} of {String, String?} => Models::Section
    sections.each { |s| all_sections[{s.section, s.language}] ||= s }

    (sections_by_lang.keys | pages_by_lang.keys).map do |key|
      order = build_language_reading_order(
        sections_by_lang[key]? || [] of Models::Section,
        pages_by_lang[key]? || [] of Models::Page,
        key[0], default_lang, all_sections)
      losers.empty? ? order : order.reject! { |p| losers.includes?(p.path) }
    end
  end

  # Paths of the pages that lose their output URL to another page and so
  # publish nothing: no one's prev/next, series neighbour, related post or
  # backlink. A dry run of the render phase's claims, which run after these
  # relationships are linked — the stored `output_suppressed` is unset on a
  # cold build and the last pass's in serve.
  private def site_output_losers(site : Models::Site) : Set(String)
    output_losers((site.pages + site.sections).as(Array(Models::Page)))
  end

  private def build_language_reading_order(
    sections : Array(Models::Section),
    pages : Array(Models::Page),
    lang : String,
    default_lang : String,
    all_sections : Hash({String, String?}, Models::Section),
  ) : Array(Models::Page)
    # Build sections lookup
    sections_by_path = {} of String => Models::Section
    sections.each { |s| sections_by_path[s.section] = s }

    # Group pages by section. `pages` only contains regular pages and
    # page-bundle leaves (`index.md`) — section indexes (`_index.md`) live
    # in `sections` and are interleaved separately by
    # `flatten_section_tree`. Page bundles set `is_index = true` for URL
    # generation, but for navigation they're ordinary pages within their
    # parent section. Headless (`render = false`) pages are never written,
    # so they are no one's prev/next — the rule flatten_section_tree already
    # applies to section indexes and Site#pages_for_section to listings.
    # A `redirect_to` stub only bounces elsewhere, so it is skipped over too.
    pages_by_section = {} of String => Array(Models::Page)
    pages.each do |page|
      next if !page.render || page.unlisted || page.has_redirect?
      section = page.section
      (pages_by_section[section] ||= [] of Models::Page) << page
    end

    # Sort pages within each section using the section's sort_by setting.
    # A section with no `_index` in this language sorts by the
    # default-language one's settings — the fallback Site#section_for gives
    # `section.pages`, which must list them in the same order.
    pages_by_section.each do |section_name, section_pages|
      section = sections_by_path[section_name]? || lookup_ancestor_section(all_sections, section_name, lang, default_lang)
      sort_by = section.try(&.sort_by) || "date"
      reverse = section.try(&.reverse) || false
      Utils::SortUtils.sort_pages!(section_pages, sort_by, reverse)
    end

    # Find top-level sections (no parent) and sort by weight (path tiebreaker
    # so equal weights keep a stable, deterministic reading order).
    #
    # The top level is every section whose parent directory is not itself a
    # section of the partition: the literal top-level sections, a version
    # root (`docs/v2`), plus any subtree with a missing intermediate `_index`
    # (`guide/basics/_index.md` without `guide/_index.md`). Taking only the
    # sections without a "/" left such a subtree unwalked — and
    # append_orphan_pages skips a known section's pages — so it dropped out
    # of prev/next entirely. With every parent present this is exactly the
    # literal top-level set, so complete trees keep their reading order.
    #
    # The root `_index.md` (section "") leads, as a root `index.md` does in
    # append_orphan_pages: it is the homepage, not a sibling to sort by
    # weight among the top-level sections. Its own pages follow it.
    top_sections = sections.select do |s|
      idx = s.section.rindex('/')
      idx.nil? || !sections_by_path.has_key?(s.section[0, idx])
    end
    root_sections, top_sections = top_sections.partition(&.section.empty?)
    top_sections = root_sections + top_sections.sort! { |a, b| compare_sections_by_weight(a, b) }

    # Recursively flatten sections into reading order
    flat_list = Array(Models::Page).new(pages.size + sections.size)
    flatten_section_tree(top_sections, sections_by_path, pages_by_section, flat_list, lang, default_lang)

    # Add any orphan pages not belonging to any section, leading with the
    # site root index so prev/next starts at the homepage. Pages whose
    # section has no `_index` in this language land here too — better a
    # tail entry than absence from the chain.
    orphan_sections = pages_by_section.keys.reject! { |name| sections_by_path.has_key?(name) }
    append_orphan_pages(pages_by_section, orphan_sections, flat_list) unless orphan_sections.empty?
    flat_list
  end

  # Weight-then-path ordering shared by the cold build's navigation link and
  # the incremental relink. Both MUST use the same comparator: the relink
  # previously sorted by weight alone, so equal-weight sections could come out
  # in a different order than the full build produced, flipping prev/next
  # links across whole section blocks on serve-mode incremental rebuilds.
  private def compare_sections_by_weight(a : Models::Section, b : Models::Section) : Int32
    cmp = a.weight <=> b.weight
    cmp.zero? ? Utils::SortUtils.compare_paths(a, b) : cmp
  end

  # Append pages that belong to no rendered section to the reading-order list.
  #
  # The site root index (`content/index.md`, whose `section` is "") is the
  # entry point of the reading order, not a trailing page — without this it was
  # pushed to the END, so the book scaffold's prev/next chain wrapped (the home
  # "Introduction" page landed last and the first chapter lost its prev link).
  # Prepend such root index pages; every other true orphan follows at the tail.
  #
  # Orphans are taken from `pages_by_section` — grouped by section, sections
  # in path order, each group already sorted like a section's own pages
  # (`sort_pages`: default `date`, path tiebreak) — never from the order of
  # the input list. That order is filesystem discovery order for the cold
  # build (`ctx.pages`) and the site model's order for the serve relink
  # (`site.pages`): the chain differed between hosts (ext4 hash order vs
  # APFS), and a relink right after a build saw neighbours "move", so a serve
  # edit re-rendered pages it never touched.
  private def append_orphan_pages(
    pages_by_section : Hash(String, Array(Models::Page)),
    orphan_sections : Array(String),
    flat_list : Array(Models::Page),
  )
    # Membership via a path set — `flat_list.includes?(page)` was a linear
    # scan per page, O(n²) on sites with no `_index.md` sections at all
    # (every page an orphan), and this runs again on every incremental relink.
    seen_paths = flat_list.each_with_object(Set(String).new) { |p, set| set << p.path }
    root_indexes = [] of Models::Page
    orphan_sections.sort!.each do |section|
      pages_by_section[section].each do |page|
        next unless seen_paths.add?(page.path)
        if page.home?
          root_indexes << page
        else
          flat_list << page
        end
      end
    end
    flat_list[0, 0] = root_indexes unless root_indexes.empty?
  end

  # Recursively flatten a list of sections into depth-first reading order.
  # For each section: section index (if renderable) → pages → subsections (recursive)
  private def flatten_section_tree(
    sections : Array(Models::Section),
    sections_by_path : Hash(String, Models::Section),
    pages_by_section : Hash(String, Array(Models::Page)),
    result : Array(Models::Page),
    lang : String,
    default_lang : String,
  )
    sections.each do |section|
      # Add section index page if it renders
      result << section if section.render

      # Add sorted pages in this section
      if pages = pages_by_section[section.section]?
        result.concat(pages)
      end

      # Recurse into subsections (sorted by weight). build_subsections links
      # only same-language, same-version children; the filter keeps the
      # walk inside this partition regardless.
      # The root section's subsections are the top-level sections, which the
      # caller already walks as `top_sections` — recursing would list them twice.
      if section.subsections.size > 0 && !section.section.empty?
        same_lang = section.subsections.select { |sub| (sub.language || default_lang) == lang && sub.version.same?(section.version) }
        # Path tiebreak mirrors top-level sections (compare_sections_by_weight):
        # equal-weight subsections otherwise follow insertion/glob order and
        # can flip prev/next blocks across rebuilds.
        sorted_subsections = same_lang.sort! { |a, b| compare_sections_by_weight(a, b) }
        flatten_section_tree(sorted_subsections, sections_by_path, pages_by_section, result, lang, default_lang)
      end
    end
  end

  # Resolve a section by path using the requested language, with the same
  # fallback chain as Site#section_for: exact language → language-neutral
  # (default-language `_index.md`) → configured default language. Keeps
  # single-language sites (language nil everywhere) on the existing behavior.
  private def lookup_ancestor_section(
    map : Hash({String, String?}, Models::Section),
    path : String,
    language : String?,
    default_language : String,
  ) : Models::Section?
    map[{path, language}]? ||
      map[{path, nil}]? ||
      map[{path, default_language}]?
  end

  # Build subsections hierarchy
  private def build_subsections(ctx : Lifecycle::BuildContext)
    default_lang = ctx.site.try(&.config.default_language) || ""

    # Key by {section path, language}. `section` is language-blind (the language
    # suffix lives in the filename basename, stripped before section is computed),
    # so `posts/_index.md` and `posts/_index.ko.md` both have section "posts". A
    # plain `Hash(String, Section)` made the second overwrite the first, so every
    # page's breadcrumb ancestors came from whichever language's _index loaded
    # last — an English post linking to `/ko/posts/`. `||=` mirrors the
    # first-write-wins of Site#build_lookup_index.
    sections_by_path = {} of {String, String?} => Models::Section
    ctx.sections.each { |s| sections_by_path[{s.section, s.language}] ||= s }

    ctx.sections.each do |section|
      path_parts = section.section.split("/")
      if path_parts.size <= 1
        # A top-level section is a direct child of the root `_index.md` (the
        # section named ""), which is not a breadcrumb ancestor — templates
        # render "Home" themselves — but must list it in `subsections`. Same
        # language only: a translated top-level section must not show up on
        # the default-language homepage when its language has no root index.
        next if section.section.empty?
        if (root = lookup_ancestor_section(sections_by_path, "", section.language, default_lang)) &&
           (root.language || default_lang) == (section.language || default_lang) &&
           root.version.same?(section.version)
          root.add_subsection(section)
        end
        next
      end

      # Link to the immediate parent section when it exists. Same language
      # only, like the root branch above: the lookup falls back to the
      # default-language parent (right for breadcrumbs), but listing a
      # translated subsection there put `가이드` beside `Guide` in the English
      # `section.subsections`. Never across a version boundary either: an
      # unversioned `docs/_index.md` is not the parent of `docs/v1/_index.md`
      # in any listing, and a version root's breadcrumb stops at the version.
      parent_path = path_parts[0..-2].join("/")
      if (parent = lookup_ancestor_section(sections_by_path, parent_path, section.language, default_lang)) &&
         (parent.language || default_lang) == (section.language || default_lang) &&
         parent.version.same?(section.version)
        parent.add_subsection(section)
      end

      # Build the ancestors chain from every EXISTING ancestor section, even
      # when an intermediate `_index.md` is missing — otherwise a gap in the
      # tree (e.g. `a/_index.md` + `a/b/c/_index.md`, no `a/b/_index.md`) drops
      # all ancestors and the subsection link. Walk only path_parts[0..-2] so a
      # section never becomes its own ancestor.
      current_path = ""
      path_parts[0..-2].each do |part|
        current_path = current_path.empty? ? part : "#{current_path}/#{part}"
        if (ancestor = lookup_ancestor_section(sections_by_path, current_path, section.language, default_lang)) &&
           ancestor.version.same?(section.version)
          section.ancestors << ancestor
        end
      end
    end

    # Also build ancestors for regular pages, resolved in the page's own language.
    return if sections_by_path.empty?
    # Siblings resolve the same chain. Keep each page's own mutable array.
    chains = {} of {String, String?, Models::VersionConfig?} => Array(Models::Section)
    ctx.pages.each do |page|
      next if page.section.empty?
      key = {page.section, page.language, page.version}
      chain = chains[key] ||= begin
        ancestors = [] of Models::Section
        current_path = ""
        page.section.split('/').each do |part|
          current_path = current_path.empty? ? part : "#{current_path}/#{part}"
          if (ancestor = lookup_ancestor_section(sections_by_path, current_path, page.language, default_lang)) &&
             ancestor.version.same?(page.version)
            ancestors << ancestor
          end
        end
        ancestors
      end
      page.ancestors.concat(chain)
    end
  end

  # Collect assets for each section and page
  private def collect_assets(ctx : Lifecycle::BuildContext)
    content_files = ctx.config.try(&.content_files)

    # Content-relative directories that host their own bundle index,
    # INCLUDING language-suffixed variants (`photos/index.ko.md`) — the
    # on-disk probe in Page#nested_bundle? only sees literal
    # index.md/_index.md, so a translated-only bundle's assets were also
    # collected (and published) by every ancestor bundle.
    bundle_dirs = Set(String).new
    bundles = ctx.all_pages.select(&.is_index)
    bundles.each { |p| bundle_dirs << File.dirname(p.path) }

    # Avoid a second index on sites with one page per directory.
    scanned = {} of String => Models::Page if bundle_dirs.size < bundles.size
    bundles.each do |page|
      if scanned
        dir = File.dirname(page.path)
        if first = scanned[dir]?
          page.copy_assets_from(first)
          next
        end
        scanned[dir] = page
      end
      page.collect_assets("content", content_files, bundle_dirs)
    end
  end

  # Populate site.taxonomies from all pages (lifecycle context variant)
  private def populate_taxonomies(ctx : Lifecycle::BuildContext)
    if site = ctx.site
      rebuild_taxonomies(site, ctx.all_pages)
    end
  end

  # Rebuild site.taxonomies from the given set of pages.
  # Shared by both full-build (via populate_taxonomies) and incremental build.
  private def rebuild_taxonomies(site : Models::Site, pages : Array(Models::Page))
    site.taxonomies.clear

    pages.each do |page|
      # The generator reads site.pages only: a section `_index.md` carrying
      # `tags` never gets onto a term page, so it must not inflate
      # get_taxonomy counts or yield a get_taxonomy_url to an unwritten term.
      next if page.is_a?(Models::Section)
      # Match Content::Taxonomies.build_taxonomy_index: draft / unpublished
      # (--include-future/--include-expired) / generated pages must not inflate
      # get_taxonomy counts or terms_sort_by="count" relative to written
      # /tags/… pages and term feeds.
      next if page.excluded_from_listings?
      # `[versions] taxonomies = "latest"` (default): older versions stay off
      # the term pages, mirroring Content::Taxonomies.build_taxonomy_index.
      next unless site.config.versions.in_taxonomies?(page)

      page.taxonomies.each do |name, terms|
        buckets = site.taxonomies[name] ||= {} of String => Array(Models::Page)
        terms.each do |term|
          # Match the generator (Content::Taxonomies.build_taxonomy_index):
          # an empty/whitespace term never gets a written page, so exposing
          # it through get_taxonomy yields a 404 term link.
          next if term.strip.empty?
          (buckets[term] ||= [] of Models::Page) << page
        end
      end

      # "authors" (and any future configured taxonomy whose terms live on a
      # dedicated Page property rather than in page.taxonomies — see
      # NON_TAXONOMY_ARRAY_KEYS in markdown.cr) is not merged into page.taxonomies
      # the way "tags" is, so it is missing here. Add it from taxonomy_values so
      # the render-phase site.taxonomies matches what the generator writes —
      # otherwise get_taxonomy("authors") is empty at render and get_taxonomy_url
      # falls back to undisambiguated slugs that miss colliding author pages.
      each_property_backed_taxonomy_term(page, site) do |name, term|
        buckets = site.taxonomies[name] ||= {} of String => Array(Models::Page)
        (buckets[term] ||= [] of Models::Page) << page
      end
    end

    # Sort pages in taxonomies in-place — the same helper the generator
    # uses, so per-term ordering can't drift between the written pages
    # and the render phase's get_taxonomy view.
    Content::Taxonomies.sort_taxonomy_pages(site.taxonomies, site.config)
  end

  # Yield each {name, term} a page carries via a taxonomy whose terms live on
  # a dedicated Page property (authors — see Page#taxonomy_values) rather
  # than in page.taxonomies. ONE implementation drives rebuild_taxonomies,
  # update_taxonomies_incremental, and snapshot_page_taxonomies — an
  # asymmetry between those three is exactly how serve-mode taxonomy
  # staleness arises (a term the snapshot missed is never removed, a term
  # the add-side missed never appears).
  private def each_property_backed_taxonomy_term(page : Models::Page, site : Models::Site, & : String, String ->)
    site.config.taxonomies.each do |tax|
      name = tax.name
      next if name.strip.empty?
      next if page.taxonomies.has_key?(name) # already carried by page.taxonomies
      page.taxonomy_values(name).each do |term|
        next if term.strip.empty?
        yield name, term
      end
    end
  end

  # Snapshot a page's taxonomy assignments BEFORE re-parsing, including
  # taxonomies whose terms live on dedicated Page properties (authors) that
  # page.taxonomies doesn't carry. update_taxonomies_incremental's removal
  # step reads this snapshot — without the property-backed terms, a page
  # whose `authors` changed kept its old author-term membership forever.
  protected def snapshot_page_taxonomies(page : Models::Page, site : Models::Site) : Hash(String, Array(String))
    snapshot = page.taxonomies.transform_values(&.dup)
    each_property_backed_taxonomy_term(page, site) do |name, term|
      (snapshot[name] ||= [] of String) << term
    end
    snapshot
  end

  # Incremental taxonomy update: only remove/add entries for changed pages.
  # Returns the set of affected {taxonomy_name, term} pairs. Tuples rather
  # than "name:term" strings: a taxonomy name containing ":" would make the
  # joined form ambiguous to split back apart, silently skipping that term's
  # re-sort below.
  #
  # `excluded_paths` are changed pages the caller is about to drop from the
  # site model (newly draft/expired/future). Their OLD terms still need the
  # removal pass, but re-adding their NEW terms would resurrect them in
  # site.taxonomies — every page rendered in the same pass would then show
  # the drafted page in tag clouds / term counts until the next full build.
  private def update_taxonomies_incremental(
    site : Models::Site,
    changed_pages : Array(Models::Page),
    old_taxonomies_snapshot : Hash(String, Hash(String, Array(String))),
    excluded_paths : Set(String) = Set(String).new,
  ) : Set({String, String})
    affected_tax_keys = Set({String, String}).new

    changed_pages.each do |page|
      page_path = page.path

      # 1. Remove old assignments from snapshot
      if old_tax = old_taxonomies_snapshot[page_path]?
        old_tax.each do |name, terms|
          tax_terms = site.taxonomies[name]?
          next unless tax_terms
          terms.each do |term|
            if term_pages = tax_terms[term]?
              term_pages.reject! { |p| p.path == page_path }
              affected_tax_keys << {name, term}
              # Clean up empty term
              tax_terms.delete(term) if term_pages.empty?
            end
          end
          # Clean up empty taxonomy when all terms have been removed
          site.taxonomies.delete(name) if tax_terms.empty?
        end
      end

      # 2. Add new assignments from re-parsed page — unless the caller is
      # about to exclude it from the site model (removal above still ran,
      # so its old terms are gone; skipping the add keeps it gone). Also
      # skip unpublished/draft/generated pages so get_taxonomy membership
      # stays aligned with build_taxonomy_index (and rebuild_taxonomies).
      next if excluded_paths.includes?(page_path)
      next if page.is_a?(Models::Section) # see rebuild_taxonomies
      next if page.excluded_from_listings?
      next unless site.config.versions.in_taxonomies?(page)

      page.taxonomies.each do |name, terms|
        buckets = site.taxonomies[name] ||= {} of String => Array(Models::Page)
        terms.each do |term|
          # Same empty-term guard as rebuild_taxonomies — a serve-mode edit
          # must not introduce a "" term the full rebuild would drop.
          next if term.strip.empty?
          (buckets[term] ||= [] of Models::Page) << page
          affected_tax_keys << {name, term}
        end
      end

      # Property-backed taxonomies ("authors" — see rebuild_taxonomies) don't
      # live in page.taxonomies, so the loop above misses them and a serve-mode
      # edit to `authors` frontmatter never reached site.taxonomies until the
      # next full build.
      each_property_backed_taxonomy_term(page, site) do |name, term|
        buckets = site.taxonomies[name] ||= {} of String => Array(Models::Page)
        (buckets[term] ||= [] of Models::Page) << page
        affected_tax_keys << {name, term}
      end
    end

    # 3. Re-sort only affected terms (same per-taxonomy order as the full rebuild)
    tax_configs = site.config.taxonomies.index_by(&.name)
    affected_tax_keys.each do |(name, term)|
      if pages_list = site.taxonomies[name]?.try(&.[term]?)
        cfg = tax_configs[name]?
        Utils::SortUtils.sort_pages!(pages_list, cfg.try(&.sort_by) || "date", cfg.try(&.reverse) || false)
      end
    end

    affected_tax_keys
  end

  # Re-link lower/higher navigation for the entire site.
  # Since navigation is now cross-section (flat), any change requires a full relink.
  # Re-link lower/higher across the whole global reading order and RETURN the set
  # of pages whose lower/higher pointer actually changed, so the incremental
  # rebuild can re-render exactly those. The `affected_sections` arg is no longer
  # used to scope the relink (the reading order is global), but the changed-set
  # return is what callers need: a section `_index.md` weight/sort_by/reverse edit
  # reorders an entire BLOCK of pages, flipping prev/next on many pages that are
  # neither the changed page nor its immediate neighbors.
  private def relink_navigation_for_sections(
    site : Models::Site,
    affected_sections : Set(String),
    losers = site_output_losers(site),
  ) : Set(Models::Page)
    # Same per-language partitioning as the cold build's
    # link_page_navigation — both MUST produce identical orders, or
    # serve-mode incremental rebuilds flip prev/next links.
    flat_lists = build_reading_orders(site.sections, site.pages, site.config.default_language, losers)

    # Updating one page's pointers leaves its neighbours' pointers intact.
    changed = Set(Models::Page).new
    flat_lists.each do |flat_list|
      flat_list.each_with_index do |page, idx|
        lower = idx > 0 ? flat_list[idx - 1] : nil
        higher = flat_list[idx + 1]?
        if page.lower.try(&.path) != lower.try(&.path) || page.higher.try(&.path) != higher.try(&.path)
          changed << page
        end
        page.lower = lower
        page.higher = higher
      end
    end
    changed
  end

  # Recompute series only for series that contain changed pages.
  # Includes old_series_names so that series a page has left are also recomputed.
  # Returns the set of affected series names.
  private def recompute_series_for_pages(
    site : Models::Site,
    changed_pages : Array(Models::Page),
    old_series_names : Hash(String, String?) = {} of String => String?,
    losers = site_output_losers(site),
  ) : Set(String)
    affected_series = Set(String).new

    # Include current series from changed pages
    changed_pages.each do |page|
      if name = page.series
        affected_series << name
      end
    end

    # Include old series names (page may have left a series)
    old_series_names.each_value do |name|
      affected_series << name if name
    end

    return affected_series if affected_series.empty?

    # Rebuild groups only for affected series
    default_lang = site.config.default_language
    groups = {} of {String, String, String} => Array(Models::Page)
    site.pages.each do |page|
      next unless series_member?(page, losers)
      if (key = series_group_key(page, default_lang)) && affected_series.includes?(key[0])
        (groups[key] ||= [] of Models::Page) << page
      end
    end

    assign_series_groups(groups)

    # Clear series data for every page outside the rebuilt groups: one whose
    # group became empty, one left out of its group (draft, render = false)
    # and one that left every series (no group key any more) — an old index
    # must not outlive the membership.
    site.pages.each do |page|
      if key = series_group_key(page, default_lang)
        next unless affected_series.includes?(key[0])
        # Same predicate as group construction. Searching the whole group
        # for each member made a one-page edit quadratic in series length.
        next if series_member?(page, losers)
      else
        next if page.series_index == 0 && page.series_pages.empty?
      end
      page.series_index = 0
      page.series_pages = [] of Models::Page
    end

    affected_series
  end

  # Recompute related posts only for changed pages and pages that previously
  # referenced them. Returns the set of page paths that were updated.
  private def recompute_related_posts_for_pages(
    site : Models::Site,
    changed_pages : Array(Models::Page),
    removed_paths : Set(String) = Set(String).new,
    losers = site_output_losers(site),
  ) : Set(String)
    config = site.config.related
    return Set(String).new unless config.enabled

    taxonomy_names = config.taxonomies
    limit = config.limit
    all_pages = site.pages.select { |p| related_candidate?(p) && !losers.includes?(p.path) }

    # Build inverted index first (needed for both candidate discovery and scoring)
    index = build_related_index(all_pages, taxonomy_names)
    inverted, index_of = index.inverted, index.index_of

    # Collect paths of pages that need related_posts recomputed:
    # 1. Changed pages themselves
    # 2. Pages that previously referenced a changed OR REMOVED page
    # 3. Pages sharing any taxonomy term with changed pages (may become newly related)
    changed_paths = changed_pages.map(&.path).to_set
    pages_to_update = Set(String).new(changed_paths)

    # A changed page that just left the candidate set (an --include-future
    # preview, render = false) is skipped by the loop below; drop the list it
    # carried over, as a cold build never gives it one.
    changed_pages.each do |page|
      page.related_posts = [] of Models::Page unless index_of.has_key?(page.path)
    end

    # A page turned draft/future/expired is removed from site.pages, so it is
    # neither a changed page nor in the inverted index — but pages that listed it
    # as a related post still link to a now-deleted output. Seed discovery with
    # the removed paths so those referrers are found and recomputed (the removed
    # page is not in the index, so scoring correctly drops it).
    discovery_paths = removed_paths.empty? ? changed_paths : (changed_paths | removed_paths)
    all_pages.each do |page|
      if page.related_posts.any? { |rp| discovery_paths.includes?(rp.path) }
        pages_to_update << page.path
      end
    end

    # Include pages sharing taxonomy terms with changed pages
    changed_pages.each do |page|
      taxonomy_names.each do |tax_name|
        values = related_terms(page, tax_name)
        inv_tax = inverted[tax_name]?
        next unless inv_tax
        values.each do |term|
          if candidates = inv_tax[term]?
            candidates.each { |j| pages_to_update << all_pages[j].path }
          end
        end
      end
    end

    # Recompute only for affected pages
    scores = Array(Int32).new(all_pages.size, 0)
    touched = [] of {Int32, Int32}
    pages_to_update.each do |page_path|
      next unless i = index_of[page_path]?
      all_pages[i].related_posts = top_related_posts(i, all_pages, index, limit, scores, touched)
    end

    pages_to_update
  end

  # Aggregate authors from pages and data
  private def aggregate_site_authors(site : Models::Site)
    site.authors.clear

    # Temporary storage to build author data
    temp_authors = {} of String => NamedTuple(
      name: String,
      pages: Array(Models::Page),
      extra: Hash(String, Crinja::Value))

    # 1. Collect authors from all pages. Skip what the /authors/ taxonomy
    # generator skips (build_taxonomy_index): otherwise under `--drafts`
    # site.authors would list draft posts the generated author page omits,
    # and a headless (`render = false`) page — never written — showed up as
    # a dead link in `author.pages`.
    site.pages.each do |page|
      next if page.excluded_from_listings?
      page.authors.each do |author_id|
        # Normalize ID: lower case, stripped
        id = author_id.strip.downcase

        unless temp_authors.has_key?(id)
          temp_authors[id] = {
            name:  author_id, # Default name is the ID as it appeared first
            pages: [] of Models::Page,
            extra: {} of String => Crinja::Value,
          }
        end
        temp_authors[id][:pages] << page
      end
    end

    # 2. Enrich with data from site.data["authors"]
    # We expect site.data["authors"] to be a Hash(String, Crinja::Value)
    # where keys match author IDs
    if authors_data = site.data["authors"]?
      # Check the SHAPE before indexing: `authors_data[id]` goes through
      # `Crinja::Value#[]` → `Crinja::Resolver.resolve_attribute`, which raises
      # UndefinedError for attribute access on a scalar (see
      # src/ext/crinja_resolve_fix.cr). A `data/authors.yml` holding a bare
      # string ("see AUTHORS.md") therefore killed the build with "<author id>
      # is undefined. / template: <unknown>" — an unclassified error that named
      # an author as a template variable, implied a template was involved, and
      # never mentioned the data file. Enrichment is optional metadata, so a
      # wrong shape degrades to a warning naming the file instead.
      if (data_hash = authors_data.raw).is_a?(Hash)
        # Author ids are normalized (stripped, downcased) above, so the data
        # keys are too: `authors = ["JohnDoe"]` with a `JohnDoe:` entry — the
        # id exactly as written — never matched the lookup of "johndoe" and
        # the author silently lost its name and fields. An exact lowercase key
        # wins over a differently cased one.
        by_id = {} of String => Crinja::Value
        data_hash.each do |key, value|
          raw_key = key.to_s
          id = raw_key.strip.downcase
          by_id[id] = value if raw_key == id || !by_id.has_key?(id)
        end
        temp_authors.each_key do |id|
          author_info = by_id[id]? || next
          next if author_info.raw.nil?

          # Normalize Crinja hash entries to {String, Crinja::Value} pairs
          pairs = [] of {String, Crinja::Value}
          if info_hash = author_info.raw.as?(Hash(Crinja::Value, Crinja::Value))
            info_hash.each { |k_val, v| pairs << {k_val.to_s, v} }
          elsif info_hash = author_info.raw.as?(Hash(String, Crinja::Value))
            info_hash.each { |k, v| pairs << {k, v} }
          end

          pairs.each do |k, v|
            if k == "name"
              # A blank name keeps the ID, like an entry with no name at all.
              next if v.raw.nil? || v.to_s.blank?
              current = temp_authors[id]
              temp_authors[id] = {name: v.to_s, pages: current[:pages], extra: current[:extra]}
            else
              temp_authors[id][:extra][k] = v
            end
          end
        end
      else
        Logger.warn "data/authors.*: expected a mapping of author id to details; skipping author enrichment."
      end
    end

    # 3. Convert to Crinja Values and store in site.authors
    temp_authors.each do |id, data|
      # Sort pages by date descending
      sorted_pages = Utils::SortUtils.sort_pages!(data[:pages], "date")

      page_values = sorted_pages.map do |p|
        # Expose the same common leaf fields a section/term page list provides,
        # so a post-card partial reused over `author.pages` renders the same as
        # over `section.pages` instead of silently blanking. (series_index is
        # computed after this phase, and permalink lazily during render, so both
        # are intentionally omitted.)
        Crinja::Value.new({
          "title"             => Crinja::Value.new(p.title),
          "url"               => Crinja::Value.new(p.url),
          "date"              => Crinja::Value.new(p.date.try(&.to_s("%Y-%m-%d")) || ""),
          "description"       => Crinja::Value.new(p.description || ""),
          "image"             => Crinja::Value.new(p.image || ""),
          "summary"           => summary_crinja(p, site.config.templates.autoescape),
          "summary_truncated" => Crinja::Value.new(p.summary_truncated),
          "tags"              => Crinja::Value.new(p.tags.map { |t| Crinja::Value.new(t) }),
          "reading_time"      => Crinja::Value.new(p.reading_time),
          "word_count"        => Crinja::Value.new(p.word_count),
          "language"          => Crinja::Value.new(p.language || site.config.default_language),
        })
      end

      # Construct the final author object
      author_hash = {} of String => Crinja::Value
      author_hash["key"] = Crinja::Value.new(id)
      author_hash["name"] = Crinja::Value.new(data[:name])
      author_hash["pages"] = Crinja::Value.new(page_values)

      # Merge extra data
      data[:extra].each do |k, v|
        author_hash[k] = v
      end

      site.authors[id] = Crinja::Value.new(author_hash)
    end
  end

  # Sort each series group by weight/date/title and assign series_index and
  # series_pages. A single-post series gets empty series_pages so the
  # template's `page.series_pages` guard skips the orphan series-nav box.
  private def assign_series_groups(groups : Hash({String, String, String}, Array(Models::Page)))
    groups.each do |_name, pages|
      # An undated part sorts after the dated ones (as in SortUtils) rather
      # than as 1970-01-01, which put it ahead of every part dated after
      # that. Path last so equal weight/date/title still order the same
      # way on every build.
      sorted = pages.sort_by! do |p|
        date = p.date
        {p.series_weight, date ? 0 : 1, date || Time::UNIX_EPOCH, p.title, p.path}
      end

      sorted.each_with_index do |page, idx|
        page.series_index = idx + 1
        page.series_pages = sorted.size > 1 ? sorted : ([] of Models::Page)
      end
    end
  end

  private def series_member?(page : Models::Page, losers : Set(String)) : Bool
    !page.draft && !page.unpublished && !page.unlisted && page.render && !page.has_redirect? && !losers.includes?(page.path)
  end

  # A series is scoped to one language and one version, like related posts
  # and the prev/next chain: `hello.md` and its translation `hello.ko.md`
  # sharing `series = "intro"` are two parallel series, not one interleaved
  # four-part series. nil for pages outside every series.
  private def series_group_key(page : Models::Page, default_lang : String) : {String, String, String}?
    return unless name = page.series
    {name, page.language || default_lang, page.version.try(&.name) || ""}
  end

  # Group pages by series and assign series_index, series_pages.
  # Pages within a series are sorted by series_weight, then date, then title.
  private def compute_series(site : Models::Site, losers = site_output_losers(site))
    default_lang = site.config.default_language
    groups = {} of {String, String, String} => Array(Models::Page)

    site.pages.each do |page|
      next unless series_member?(page, losers)
      if key = series_group_key(page, default_lang)
        (groups[key] ||= [] of Models::Page) << page
      end
    end

    assign_series_groups(groups)
  end

  # Related-post candidates. A page bundle (`post/index.md`) is `is_index`
  # too, but it is an ordinary post; only home pages and section indexes
  # (`_index.md`) are left out with drafts, headless, generated and
  # `redirect_to` stub pages.
  private def related_candidate?(page : Models::Page) : Bool
    return false if page.excluded_from_listings? || page.home?
    !(page.is_index && File.basename(page.path).starts_with?("_index"))
  end

  # A term on more pages than this is "broad"; the broadest few are scored
  # per group of pages instead of pair by pair (see top_related_posts).
  RELATED_BROAD_TERM_PAGES = 256
  RELATED_BROAD_TERMS      =   8

  # What top_related_posts reads, built once per computation.
  private record RelatedIndex,
    # {taxonomy => {term => page indices, ascending}}
    inverted : Hash(String, Hash(String, Array(Int32))),
    index_of : Hash(String, Int32),
    # `[related] taxonomies` without repeats, and what one shared term of
    # each adds to a score.
    names : Array(String),
    weights : Hash(String, Int32),
    # The broad terms' bits, each page's set of them, and the pages that
    # carry the same set in one language and version, ascending.
    broad : Hash({String, String}, Int32),
    masks : Array(UInt8),
    classes : Hash({String?, UInt64}, Hash(UInt8, Array(Int32)))

  private def related_terms(page : Models::Page, name : String) : Array(String)
    values = page.taxonomy_values(name)
    return values if values.size < 2 || (values.size == 2 && values[0] != values[1])
    values.uniq
  end

  # Build the taxonomy inverted index and a path->index lookup for the given
  # candidate pages. Shared by the full and incremental related-posts
  # computations.
  private def build_related_index(pages : Array(Models::Page), taxonomy_names : Array(String)) : RelatedIndex
    inverted = {} of String => Hash(String, Array(Int32))
    index_of = Hash(String, Int32).new(initial_capacity: pages.size)
    names = taxonomy_names.uniq

    pages.each_with_index do |page, i|
      index_of[page.path] = i
      names.each do |tax_name|
        # uniq: a term repeated in front matter is still one shared term,
        # as on the taxonomy pages; counting it twice inflated scores.
        values = related_terms(page, tax_name)
        values.each do |term|
          inv_tax = inverted[tax_name]? || (inverted[tax_name] = {} of String => Array(Int32))
          arr = inv_tax[term]? || (inv_tax[term] = [] of Int32)
          arr << i
        end
      end
    end

    # A taxonomy listed n times was indexed and walked n times each: n² a term.
    weights = names.to_h { |name| {name, taxonomy_names.count(name) ** 2} }

    sized = [] of {Int32, String, String}
    inverted.each do |tax_name, terms|
      terms.each { |term, list| sized << {list.size, tax_name, term} if list.size > RELATED_BROAD_TERM_PAGES }
    end
    broad = {} of {String, String} => Int32
    masks = Array(UInt8).new(pages.size, 0_u8)
    classes = {} of {String?, UInt64} => Hash(UInt8, Array(Int32))
    return RelatedIndex.new(inverted, index_of, names, weights, broad, masks, classes) if sized.empty?
    sized.sort_by! { |size, _, _| -size }.each_with_index do |(_, tax_name, term), bit|
      break if bit == RELATED_BROAD_TERMS
      broad[{tax_name, term}] = bit
      inverted[tax_name][term].each { |j| masks[j] |= 1_u8 << bit }
    end
    masks.each_with_index do |mask, j|
      next if mask == 0
      group = classes[related_group(pages[j])] ||= {} of UInt8 => Array(Int32)
      (group[mask] ||= [] of Int32) << j
    end

    RelatedIndex.new(inverted, index_of, names, weights, broad, masks, classes)
  end

  # Related posts stay inside one language and one version — a v2 page
  # recommending its own v1 twin is noise, not a relation.
  private def related_group(page : Models::Page) : {String?, UInt64}
    {page.language, page.version.object_id}
  end

  # The `limit` pages most related to `pages[i]`: those sharing a taxonomy
  # term with it in its own language and version, by shared-term count, ties
  # by the first of its terms they share, then page order. `scores` (one zero
  # per page) and `touched` are scratch buffers reused across calls and left
  # zeroed/empty.
  #
  # A term nearly every page carries (`tags = ["blog"]`) made the pair walk
  # O(pages²) site-wide. Only the other terms are walked now. Pages that walk
  # misses share nothing but broad terms with this one, so all those carrying
  # the same broad terms score alike and the first `limit` of each such class
  # are the only ones that can rank. Only the broadest `RELATED_BROAD_TERMS`
  # are skipped this way. Further terms of that size are still walked pair
  # by pair.
  private def top_related_posts(
    i : Int32,
    pages : Array(Models::Page),
    index : RelatedIndex,
    limit : Int32,
    scores : Array(Int32),
    touched : Array({Int32, Int32}),
  ) : Array(Models::Page)
    return [] of Models::Page if limit <= 0
    page = pages[i]
    page_lang = page.language
    # This page's broad terms: where each sits among its terms, what it scores.
    broad_pos = StaticArray(Int32, RELATED_BROAD_TERMS).new(0)
    broad_weight = StaticArray(Int32, RELATED_BROAD_TERMS).new(0)
    pos = 0
    index.names.each do |tax_name|
      next unless inv_tax = index.inverted[tax_name]?
      weight = index.weights[tax_name]
      related_terms(page, tax_name).each do |term|
        next unless candidates = inv_tax[term]?
        if bit = index.broad[{tax_name, term}]?
          broad_pos[bit] = pos
          broad_weight[bit] = weight
        else
          candidates.each do |j|
            next if j == i
            other = pages[j]
            next unless other.language == page_lang
            next unless other.version.same?(page.version)
            touched << {j, pos} if scores[j] == 0
            scores[j] += weight
          end
        end
        pos += 1
      end
    end

    # Best first: {-score, first shared term, page index}.
    top = [] of {Int32, Int32, Int32}
    own = index.masks[i]
    if own != 0 && (group = index.classes[related_group(page)]?)
      group.each do |mask, members|
        next if mask & own == 0
        score, first = related_broad_score(mask & own, broad_pos, broad_weight, Int32::MAX)
        taken = 0
        members.each do |j|
          next if j == i || scores[j] != 0
          related_offer(top, limit, {-score, first, j})
          break if (taken += 1) == limit
        end
      end
    end
    # Every touched slot is reset on the way through.
    touched.each do |j, first|
      score, first = related_broad_score(index.masks[j] & own, broad_pos, broad_weight, first)
      related_offer(top, limit, {-(score + scores[j]), first, j})
      scores[j] = 0
    end
    touched.clear
    top.map { |_, _, j| pages[j] }
  end

  # What the broad terms in `shared` add to a score, and the earliest of
  # them (or `first`).
  private def related_broad_score(
    shared : UInt8,
    broad_pos : StaticArray(Int32, RELATED_BROAD_TERMS),
    broad_weight : StaticArray(Int32, RELATED_BROAD_TERMS),
    first : Int32,
  ) : {Int32, Int32}
    score = 0
    RELATED_BROAD_TERMS.times do |bit|
      next unless shared.bit(bit) == 1
      score += broad_weight[bit]
      first = Math.min(first, broad_pos[bit])
    end
    {score, first}
  end

  # Bounded top-k insertion: `top` stays sorted, at most `limit` long.
  private def related_offer(top : Array({Int32, Int32, Int32}), limit : Int32, candidate : {Int32, Int32, Int32}) : Nil
    return if top.size == limit && candidate > top[-1]
    idx = top.size
    while idx > 0 && candidate < top[idx - 1]
      idx -= 1
    end
    top.insert(idx, candidate)
    top.pop if top.size > limit
  end

  # Compute related posts for each page based on shared taxonomy terms.
  # Pages with more shared terms are ranked higher.
  private def compute_related_posts(site : Models::Site, losers = site_output_losers(site))
    config = site.config.related
    limit = config.limit
    return if limit <= 0
    pages = site.pages.select { |p| related_candidate?(p) && !losers.includes?(p.path) }

    index = build_related_index(pages, config.taxonomies)
    scores = Array(Int32).new(pages.size, 0)
    touched = [] of {Int32, Int32}

    pages.each_with_index do |page, i|
      related = top_related_posts(i, pages, index, limit, scores, touched)
      page.related_posts = related unless related.empty?
    end
  end

  # A shortcode call (`{{ x() }}`) or block tag (`{% x() %}`) on one line.
  SHORTCODE_TAG_RE = /\{\{.*?\}\}|\{%.*?%\}/
  # A block shortcode opened and closed on one line, body included.
  SHORTCODE_LINE_BLOCK_RE = Regex.new(
    "#{Hwaro::Core::Build::ShortcodeProcessor::BLOCK_OPEN_RE.source}.*?#{Hwaro::Core::Build::ShortcodeProcessor::BLOCK_ANY_CLOSE_RE.source}",
    Regex::Options::IGNORE_CASE)

  # `raw` without its shortcode calls and block bodies, the way the
  # shortcode pass sees them: fenced code stays (FenceTracker, fed outside
  # bodies only, as process_shortcodes_jinja does) and the bodies are the
  # matched pairs block_body_lines finds. On the other lines a one-line
  # block goes whole, and an opener whose body runs on takes the rest of
  # its line with it (that text is body too).
  private def strip_shortcode_spans(raw : String) : String
    body = block_body_lines(raw)
    tracker = Content::Processors::FenceTracker.new(raw_html_code: false, footnote_bodies: true)
    String.build(raw.bytesize) do |io|
      raw.each_line(chomp: false).each_with_index do |line, i|
        next if body[i]?
        if tracker.fence_line?(line)
          io << line
          next
        end
        text = line.gsub(SHORTCODE_LINE_BLOCK_RE, "")
        if body[i + 1]?
          opener = nil
          text.scan(ShortcodeProcessor::BLOCK_OPEN_RE) do |m|
            opener = m unless ShortcodeProcessor::BLOCK_ANY_CLOSE_RE.matches?(m[0])
          end
          text = "#{text[0, opener.begin(0)]}\n" if opener
        end
        io << text.gsub(SHORTCODE_TAG_RE, "")
      end
    end
  end

  private def site_math? : Bool
    @site.try(&.config.markdown.math) || false
  end

  # `page.backlinks`: every rendered page in the same language whose SOURCE
  # Markdown links here through an `@/` link, a wikilink (with `[markdown]
  # wikilinks`) or a Markdown/HTML link whose URL is a page's URL. Links a
  # shortcode or template produces are not seen, nor links written inside a
  # shortcode call or body (the wikilink rewrite never reaches those either).
  # Sorted by date (newest first, undated last), then path. Rescans every
  # page's raw content on each call. Serve calls this once per content save.
  private def compute_backlinks(site : Models::Site, losers = site_output_losers(site)) : Nil
    pages = (site.pages + site.sections).as(Array(Models::Page))
    pages_by_path = build_pages_by_path(site)
    # A URL is the page that publishes it, not a collision loser that sorts first.
    by_url = Hash(String, Models::Page).new(initial_capacity: pages.size)
    pages.each { |p| by_url[p.url] ||= p unless losers.includes?(p.path) }
    incoming = {} of String => Array(Models::Page)
    pages.each do |source|
      # A `redirect_to` stub publishes no body, so it links nowhere.
      next if !source.render || source.unlisted || source.has_redirect? || losers.includes?(source.path)
      targets = outbound_link_targets(source) do |link|
        page_for_link_url(link, source, pages_by_path, by_url, site.config.base_path)
      end
      targets.each do |target|
        next if target.same?(source) || target.language != source.language
        (incoming[target.path] ||= [] of Models::Page) << source
      end
    end
    pages.each do |page|
      page.backlinks = incoming[page.path]?.try(&.sort_by! { |p| {p.date ? 0 : 1, -(p.date.try(&.to_unix_ms) || 0_i64), p.path} }) || [] of Models::Page
    end
  end

  # Share the body scanner and wiki resolver with tool graph. Only the
  # diagnostic needs to resolve alternate spellings of deployed URLs.
  private def outbound_link_targets(source : Models::Page, & : String -> Models::Page?) : Set(Models::Page)
    targets = Set(Models::Page).new
    index = @wikilink_index
    raw = source.raw_content
    raw = strip_shortcode_spans(raw) if content_may_contain_shortcodes?(raw)
    Content::Processors::Wikilinks.each_link(raw, math: site_math?) do |link|
      target = case link
               in Content::Processors::Wikilinks::Link
                 index.try(&.resolve(link.target, source)) unless link.image? || link.target.empty?
               in String
                 yield link
               end
      targets << target if target
    end
    targets
  end

  # The page a link URL in `source`'s Markdown points at, if any: an `@/`
  # content path, or a root- or document-relative URL equal to a page URL.
  private def page_for_link_url(
    url : String,
    source : Models::Page,
    pages_by_path : Hash(String, Models::Page),
    by_url : Hash(String, Models::Page),
    base_path : String,
  ) : Models::Page?
    path = url.partition('#')[0].partition('?')[0]
    return if path.empty? || path.includes?('\0')
    if path.starts_with?("@/")
      return Content::Processors::InternalLinkResolver.page_for(pages_by_path, path.lchop("@/"))
    end
    return if Content::Processors::InternalLinkResolver.has_own_origin?(path)
    if path.starts_with?('/')
      path = path.lchop(base_path) if !base_path.empty? && path.starts_with?("#{base_path}/")
    else
      # Joined to the source's URL, which never carries the base path.
      base = source.url.ends_with?('/') ? source.url : "#{source.url}/"
      path = Path.posix(base, path).normalize.to_s
      path += "/" if url.partition('#')[0].partition('?')[0].ends_with?('/') && !path.ends_with?('/')
    end
    by_url[path]? || by_url["#{path}/"]?
  end
end
