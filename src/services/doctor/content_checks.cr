# Doctor — content/ structure and front matter diagnostics.
#
# Split out of doctor.cr, which keeps the require order, the Doctor ivars
# and `run`. Parts only define or reopen types: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    class Doctor
      # Recursively flag content directories that look like sections
      # but lack an `_index.md`. A directory is treated as a section
      # candidate when it contains at least one markdown file (anywhere
      # underneath it); directories that are pure attachment folders —
      # `images/`, `assets/`, etc. — are skipped automatically. Hidden
      # (`.`) and underscore-prefixed (`_`) directories are also skipped
      # so private/draft trees stay quiet. Issued at `:info` level so
      # CI doesn't gate on it.
      private def check_directory_structure(issues : Array(Issue), config : Models::Config?)
        {@content_dir, @static_dir}.each do |dir|
          next unless Utils::SourceRoot.leads_out?(dir)
          issues << Issue.new(id: "source-dir-outside-project", level: :error, category: "content", file: dir,
            message: "#{Utils::SourceRoot.message(dir)} — the build refuses to publish it")
        end
        unless Dir.exists?(@content_dir)
          # A site with no content directory builds zero pages. `hwaro
          # build` says so at the end of a run; doctor used to skip both
          # the structure walk and the front-matter scan in silence and
          # then report "no issues found — your site looks great".
          issues << Issue.new(id: "content-dir-missing", level: :warning, category: "content", file: @content_dir,
            message: "Content directory not found: #{@content_dir} — the build will produce no pages")
          return
        end

        # The per-language index spellings come from the config. Without
        # one, every `index.ko.md` reads as loose markdown and each
        # multilingual page bundle is reported as a broken section — the
        # false positive fixed below, reappearing whenever `config.toml`
        # fails to parse. Report nothing rather than report wrongly; the
        # board renders this check as skipped (`CheckSpec#blocked_by`).
        return unless config

        # A `[[versions.list]]` parent (`docs/` over `docs/v1`, `docs/v2`) is
        # not a section missing its index: with `latest_at_root` an authored
        # `docs/_index.md` collides with the latest version's root, and
        # without it the build writes a redirect stub there.
        version_parents = config.versions.list.map(&.parent_dir).reject(&.empty?).to_set
        check_broad_ignore_patterns(issues, config)
        # Nor is a taxonomy directory (`content/tags/`): the build generates
        # `/tags/` itself and replaces an authored `tags/_index.md`, warning.
        config.taxonomies.each { |taxonomy| version_parents << taxonomy.name }
        walk_section_dirs(@content_dir, issues, index_names(config), version_parents)

        # A `tags/<dir>/_index.md` no term page takes (usually `<dir>` spelled
        # as the term rather than its URL slug) quietly publishes as a section.
        term_metadata(config).strays.each do |stray|
          taxonomy = Path[stray.path].parts[0]
          message = if stray.known_term
                      "No term page #{stray.url} is generated: no published page in this file's language carries that term, so it publishes as an ordinary section"
                    else
                      "Matches no term page of taxonomy #{taxonomy}: no page carries a term with the URL slug \"#{Path[stray.url].basename}\", so it publishes as an ordinary section; name its directory after the term's URL slug (/#{taxonomy}/<slug>/) to describe that term page"
                    end
          issues << Issue.new(id: "taxonomy-term-file-unmatched", level: :info, category: "structure", file: stray.file, message: message)
        end
      end

      # Content-relative paths of the `_index` files a default build reads as
      # taxonomy term metadata (Content::Taxonomies.match_term_metadata, over
      # the published files with their front-matter terms and URLs). Empty
      # without a candidate (`term_metadata_path?`), which skips the parse.
      # Terms a section `[cascade]` hands down count, as in the build; output
      # collisions don't — doctor approximates, the build decides. Computed
      # once per run (two checks read it). The candidates no term page takes
      # are `strays`, minus those a `path` or `[permalinks]` rule moves away
      # from `<lang>/<taxonomy>/<dir>/` on purpose.
      private def term_metadata(config : Models::Config) : TermMetadata
        @term_metadata ||= compute_term_metadata(config)
      end

      private def content_files : Array(String)
        @content_files ||= ContentWalk.find_content_files(@content_dir, @content_ignore)
      end

      private def content_listing(config : Models::Config) : Array(ContentInfo)
        @content_listing ||= Doctor.listed_content(@content_dir, config, @content_ignore, content_files)
      end

      # Keep language cascades and generated pages on the same environment
      # as the schema, translation and taxonomy checks that consume them.
      protected def self.listed_content(content_dir : String, config : Models::Config, ignore : ContentWalk::Ignore, files : Array(String)? = nil) : Array(ContentInfo)
        generated = GeneratedContent.infos(content_dir, ignore.rules, config: config)
        ContentLister.new(content_dir, generated, ignore, config: config).list_content(ContentFilter::All, files: files)
      end

      # The build collects cascades before filtering by publication date
      # and draft status. These sections supply defaults only. They cannot
      # claim a term URL or become a translation target.
      private def unpublished_cascades(listed : Array(ContentInfo), menus : MenuScope) : Array(Models::Section)
        listed.compact_map do |info|
          next if info.published? || !section_index_file?(info.path, menus)
          path = info.generated_from ? info.path : Path[info.path].relative_to(@content_dir).to_s
          data = begin
            Processor::Markdown.parse(info.generated_source || File.read(info.path), info.path)
          rescue Hwaro::HwaroError | File::Error
            next
          end
          next if data[:cascade].empty?
          section = Models::Section.new(path)
          code = menus.filename_language(path)
          section.language = code unless code == menus.default_language
          section.cascade = data[:cascade]
          section
        end
      end

      private def compute_term_metadata(config : Models::Config) : TermMetadata
        none = TermMetadata.new(Set(String).new, [] of StrayTermFile)
        return none if config.taxonomies.empty? || !Dir.exists?(@content_dir)
        # Most sites have no authored term pages. Only an _index file or
        # a generated page can supply one, so avoid parsing every header
        # just to rule out that case.
        if config.content_generate.empty?
          candidate = content_files.any? do |file|
            file.includes?("_index.") && Content::Taxonomies.term_metadata_path?(Path[file].relative_to(@content_dir).to_s, config)
          end
          return none unless candidate
        end
        listed = content_listing(config)
        infos = listed.select(&.published?)
        relative = ->(info : ContentInfo) { info.generated_from ? info.path : Path[info.path].relative_to(@content_dir).to_s }
        return none unless infos.any? { |info| Content::Taxonomies.term_metadata_path?(relative.call(info), config) }

        default = config.default_language
        menus = MenuScope.new(config)
        pages = [] of Models::Page
        sections = [] of Models::Section
        drafts = [] of Models::Page # read for their terms only (`known_term`)
        candidates = [] of {Models::Section, String}
        previous = Logger.level
        Logger.level = Logger::Level::Error # the build reports front-matter warnings
        begin
          listed.each do |info|
            path = relative.call(info)
            section_index = section_index_file?(path, menus)
            next if !info.published? && section_index
            file = info.generated_from ? File.join(@content_dir, info.path) : info.path
            data = begin
              Processor::Markdown.parse(info.generated_source || File.read(file), file)
            rescue Hwaro::HwaroError | File::Error
              next
            end
            language = menus.filename_language(file)
            language = nil if language == default
            if section_index
              section = Models::Section.new(path)
              section.language = language
              section.url = Utils::PermalinkResolver.resolve_url_lenient(path, config, slug: data[:slug], custom_path: data[:custom_path],
                language: language, date: data[:date], title: data[:title], version: config.versions.for_path(path))[0]
              section.cascade = data[:cascade]
              sections << section
              candidates << {section, file} if data[:custom_path].nil? && Content::Taxonomies.term_metadata_path?(path, config)
            else
              page = Models::Page.new(path)
              page.language = language
              page.render = data[:render]
              page.unlisted = unlisted_page?(page, data, config, menus)
              page.tags = data[:tags]
              page.taxonomies = data[:taxonomies]
              page.authors = data[:authors]
              page.front_matter_keys = data[:front_matter_keys]
              page.version = config.versions.for_path(path)
              (info.published? ? pages : drafts) << page
            end
          end
          builder = Core::Build::Builder.new
          cascade_map = builder.build_cascade_map(sections + unpublished_cascades(listed, menus))
          (pages + drafts).each { |page| builder.apply_cascade_to(page, cascade_map) } unless cascade_map.empty?
        ensure
          Logger.level = previous
        end
        files = Content::Taxonomies.match_term_metadata(pages, sections, config).keys.to_set
        unmatched = candidates.compact_map do |section, file|
          next if files.includes?(section.path)
          taxonomy = Path[section.path].parts[0]
          prefix = "#{section.language.try { |code| "/#{code}" }}/#{taxonomy}/"
          slug = section.url.lchop(prefix).rchop("/")
          # Moved by a `[permalinks]` rule: not meant to be a term page.
          next if !section.url.starts_with?(prefix) || slug.empty? || slug.includes?('/')
          {section, file, taxonomy, slug}
        end
        return TermMetadata.new(files, [] of StrayTermFile) if unmatched.empty?

        # Every term slug some page carries, in any language, drafts and
        # `[content] ignore`d pages included.
        slugs = Set({String, String}).new
        add_slugs = ->(page : Models::Page) do
          config.taxonomies.each { |t| page.taxonomy_values(t.name).each { |term| slugs << {t.name, Utils::TextUtils.safe_slugify(term)} } }
        end
        (pages + drafts).each { |page| add_slugs.call(page) }
        unless @content_ignore.empty?
          Logger.level = Logger::Level::Error
          begin
            ContentWalk.find_content_files(@content_dir, ContentWalk::Ignore.none).each do |file|
              next unless @content_ignore.ignored?(file)
              data = begin
                Processor::Markdown.parse(File.read(file), file)
              rescue Hwaro::HwaroError | File::Error
                next
              end
              page = Models::Page.new(file)
              page.tags = data[:tags]
              page.taxonomies = data[:taxonomies]
              page.authors = data[:authors]
              add_slugs.call(page)
            end
          ensure
            Logger.level = previous
          end
        end
        TermMetadata.new(files, unmatched.map { |section, file, taxonomy, slug| StrayTermFile.new(section.path, file, section.url, slugs.includes?({taxonomy, slug})) })
      end

      # A pattern that hides a section's `_index.*` while pages of that
      # section still build: the section page and its listing are gone. Each
      # pattern is tested against the real index files.
      #
      # `["_*"]` (or `**/_*`, `blog/_*`) usually means "underscore folders",
      # but without a trailing `/` it matches files too: the advice is the
      # folders-only form. A pattern naming index files itself
      # (`notes/_index.md`, `**/_index*`) is deliberate, so it gets an info
      # line saying which index it hides instead.
      private def check_broad_ignore_patterns(issues : Array(Issue), config : Models::Config) : Nil
        patterns = config.content_files.ignore
        return if patterns.empty?

        menus = MenuScope.new(config)
        indexes = [] of String
        built_dirs = Set(String).new
        ContentWalk.find_content_files(@content_dir, ContentWalk::Ignore.none).each do |file|
          if section_index_file?(file, menus)
            indexes << file
          elsif !@content_ignore.ignored?(file)
            # Every folder above a page that builds holds that page.
            dir = File.dirname(file)
            loop do
              break unless built_dirs.add?(dir)
              parent = File.dirname(dir)
              break if parent == dir
              dir = parent
            end
          end
        end
        return if indexes.empty?

        patterns.each do |pattern|
          probe = Models::ContentFilesConfig.new
          probe.ignore = [pattern]
          rules = @content_ignore.with_rules(probe)
          hidden = indexes.select { |index| rules.ignored?(index) && built_dirs.includes?(File.dirname(index)) }
          next if hidden.empty?

          named = hidden.first(3).join(", ") + (hidden.size > 3 ? ", …" : "")
          last = pattern.rstrip('/').split('/').last
          if last.includes?("_index") || last.each_char.none?(&.in?('*', '?', '[', '{'))
            issues << Issue.new(id: "content-ignore-hides-sections", level: :info, category: "structure", file: @config_path,
              message: "[content] ignore pattern \"#{pattern}\" hides the section index #{named}; its pages still build, without a section page")
          else
            issues << Issue.new(id: "content-ignore-hides-sections", level: :warning, category: "structure", file: @config_path,
              message: "[content] ignore pattern \"#{pattern}\" also hides section index files whose pages still build (#{named}); end it with / to match folders only (\"#{pattern.rstrip('/')}/\")")
          end
        end
      end

      # The base names that count as an index page for this site: always
      # `index`/`_index`, plus one language-suffixed spelling per declared
      # language (`index.ko`, `_index.zh-tw`, …) exactly as
      # `Phases::ReadContent#extract_language_from_filename` resolves them.
      #
      # Without the language variants a perfectly ordinary multilingual
      # page bundle (`index.md` + `index.ko.md`) looked like a section
      # holding loose markdown, so doctor reported "Section directory
      # missing _index.md" for it — reproduced on hwaro's own docs site.
      private def index_names(config : Models::Config?) : Set(String)
        names = Set{"index", "_index"}
        return names unless config && config.multilingual?

        codes = config.languages.keys.dup
        codes << config.default_language unless config.default_language.empty?
        codes.each do |code|
          next if code.empty?
          names << "index.#{code}"
          names << "_index.#{code}"
        end
        names
      end

      private def walk_section_dirs(root : String, issues : Array(Issue), index_names : Set(String), version_parents : Set(String))
        Dir.each_child(root) do |entry|
          next if entry.starts_with?(".") || entry.starts_with?("_")
          child = File.join(root, entry)
          next if content_ignored?(child)
          # A symlinked directory can close a cycle (`ln -s .. content/x/y`),
          # and this walk follows it: `File.directory?` resolves the link, so
          # the recursion only stops when the kernel gives up at MAXSYMLINKS
          # and `File.info?` raises ELOOP — which used to escape the whole
          # doctor run, printing a raw filesystem error and zero diagnostics.
          # Skip, don't descend, exactly like Importers::Base#walk_files_into.
          # `Dir.glob` (used by the markdown probes below) never follows
          # symlinked directories either, so this keeps the two consistent.
          if File.symlink?(child)
            Logger.debug "Doctor: skipping symlinked content entry #{child}"
            next
          end
          next unless File.directory?(child)
          next unless dir_contains_markdown?(child)

          has_index = section_index?(child, index_names)

          # Many documentation sites use page bundles (index.md directly in
          # a folder) for individual guides rather than true sections with
          # _index.md. Only warn when the folder actually contains other
          # markdown content beneath it (suggesting it intends to be a section).
          has_nested_content = dir_has_markdown_in_subdirs?(child, index_names)

          relative = child.lchop(@content_dir).lchop(File::SEPARATOR)
          if !has_index && has_nested_content && !version_parents.includes?(relative.gsub(File::SEPARATOR, '/'))
            issues << Issue.new(id: "structure-missing-index", level: :info, category: "structure", file: child,
              message: "Section directory missing _index.md: #{relative}/")
          end

          walk_section_dirs(child, issues, index_names, version_parents)
        end
      rescue ex : File::Error
        # Belt and braces: an unreadable (or concurrently removed) directory
        # must not take the whole doctor run down. This check is advisory
        # (`:info` level), so a missing sub-branch is far better than no
        # report at all.
        Logger.debug "Doctor: cannot walk #{root}: #{ex.message}"
      end

      # Quick "is there content under here?" check used to filter out
      # plain attachment directories. Returns on the first hit so we
      # don't enumerate the entire subtree. Extensions compare
      # case-insensitively, like `ReadContent`: a `*.{md,markdown}` glob
      # missed `Post.MD`, which the build publishes.
      private def dir_contains_markdown?(dir : String) : Bool
        Dir.glob(File.join(Utils::PathUtils.glob_escape(dir), "**", "*")) { |path| return true if ContentWalk.markdown?(path) && !content_ignored?(path) }
        false
      end

      # Hidden by the site's `[content] ignore`: never a page, so never a
      # finding either.
      private def content_ignored?(path : String) : Bool
        @content_ignore.ignored?(path)
      end

      # Returns true if the directory contains markdown files anywhere
      # besides a direct top-level index page (page bundle), counting the
      # per-language spellings in `index_names`. This helps avoid noisy
      # warnings on documentation-style sites that organize guides as page
      # bundles rather than true sections.
      private def dir_has_markdown_in_subdirs?(dir : String, index_names : Set(String)) : Bool
        # Any markdown deeper than direct children of this dir?
        Dir.glob(File.join(Utils::PathUtils.glob_escape(dir), "*", "*")) { |path| return true if ContentWalk.markdown?(path) && !content_ignored?(path) }

        # Any direct markdown file that is *not* an index page?
        Dir.glob(File.join(Utils::PathUtils.glob_escape(dir), "*")) do |path|
          next unless ContentWalk.markdown?(path)
          next if content_ignored?(path)
          return true unless index_names.includes?(markdown_stem(File.basename(path)))
        end

        false
      end

      # True when `dir` holds a section index (`_index.md`, or a declared
      # per-language spelling such as `_index.ko.md`).
      private def section_index?(dir : String, index_names : Set(String)) : Bool
        return true if visible_file?(File.join(dir, "_index.md")) ||
                       visible_file?(File.join(dir, "_index.markdown"))
        # Only a multilingual site has more spellings to look for, and only
        # then is the extra glob per directory worth paying for.
        return false if index_names.size <= 2

        Dir.glob(File.join(Utils::PathUtils.glob_escape(dir), "_index.*.{md,markdown}")) do |path|
          next if content_ignored?(path)
          return true if index_names.includes?(markdown_stem(File.basename(path)))
        end
        false
      end

      private def visible_file?(path : String) : Bool
        File.exists?(path) && !content_ignored?(path)
      end

      # `index.ko.md` -> "index.ko". Only the markdown extension is
      # stripped; the language suffix is left on so the caller can match it
      # against the declared codes. An upper-case extension is left on too:
      # `ReadContent` compares the basename against `index.md` verbatim, so
      # `index.MD` is an ordinary page, not an index.
      private def markdown_stem(basename : String) : String
        if basename.ends_with?(".markdown")
          basename[0, basename.size - ".markdown".size]
        elsif basename.ends_with?(".md")
          basename[0, basename.size - ".md".size]
        else
          basename
        end
      end

      # Parse every markdown file's front matter so doctor flags what
      # would otherwise only surface at `hwaro build` time. Reuses the
      # canonical `Processor::Markdown.parse` so the check stays in
      # sync with the parser used by the build pipeline — any
      # front-matter shape the builder rejects as `HWARO_E_CONTENT`
      # appears here as an `:error` issue.
      #
      # Sites in the wild can have thousands of markdown files; this
      # used to scan them serially with a fresh `File.read` +
      # `Processor::Markdown.parse` per entry. Routed through the
      # existing `ParallelHelper.map` which already powers the build
      # pipeline so I/O overlaps and (on `-Dpreview_mt`) parsing
      # actually runs concurrently across cores. Each worker returns
      # the file's issue list (size 0 or 1) so we never share a
      # mutable issues array across fibers.
      #
      # `templates` is the loader-name set from `check_templates`, nil when
      # there is no templates/ to check against — that is reported (as an
      # error) by the templates group already.
      private def check_content_frontmatter(issues : Array(Issue), config : Models::Config?, templates : Set(String)?)
        return unless Dir.exists?(@content_dir)

        # The same walk `tool validate`/`list`/`stats` use: extensions
        # compared case-insensitively like `ReadContent` (a lowercase-only
        # glob skipped `Post.MD`, so doctor reported a clean site the build
        # then failed on), and lstat-first so a symlink cycle
        # (`ln -s loop.md content/loop.md`) can't raise ELOOP out of the run.
        files = content_files
        return if files.empty?

        menus = MenuScope.new(config)
        # Both sets, as the build's parse passes them: the declared keys
        # silence the typo hint, the taxonomy names decide which lists'
        # non-string members are reported as dropped terms.
        declared = config.try { |c| Content::FrontMatterSchema.declared_keys(c) }
        taxonomy_names = config.try { |c| Content::FrontMatterSchema.taxonomy_names(c).to_set }

        per_file = Hwaro::Core::Build::ParallelHelper.map(files) do |path|
          scan_content_file_for_frontmatter(path, menus, templates, declared, taxonomy_names)
        end
        per_file.each { |arr| arr.each { |i| issues << i } }
      end

      # `[[content.schema]]` violations, one error per violation.
      private def check_content_schema(issues : Array(Issue), config : Models::Config)
        results = Doctor.check_schema_pages(@content_dir, config, File.dirname(File.expand_path(@config_path))) { content_listing(config) }
        results.each do |_, result|
          result.violations.each { |v| issues << Doctor.schema_issue(v) }
        end
      end

      def self.schema_issue(v : Content::FrontMatterSchema::Violation) : Issue
        message = "field #{v.field.inspect}: #{v.message}"
        message = "line #{v.line}: #{message}" if v.line
        Issue.new(id: "content-schema-violation", level: :error, category: "content", file: v.file, message: message, line: v.line)
      end

      # The build's `[[content.schema]]` check over the regular pages a
      # default build publishes (ContentLister, plus `[[content.generate]]`
      # pages), with section cascades resolved by the build's own
      # `build_cascade_map` / `merged_cascade_for`. {file, result} per
      # checked page, in path order. Shared by doctor and `tool validate`.
      def self.content_schema_results(content_dir : String, config : Models::Config, ignore : ContentWalk::Ignore = ContentWalk.ignore_rules(content_dir), project_root : String = File.dirname(File.expand_path(content_dir))) : Array({String, Content::FrontMatterSchema::Result})
        check_schema_pages(content_dir, config, project_root) { listed_content(content_dir, config, ignore) }
      end

      protected def self.check_schema_pages(content_dir : String, config : Models::Config, project_root : String, & : -> Array(ContentInfo))
        results = [] of {String, Content::FrontMatterSchema::Result}
        return results if config.content_schema.empty? || !Dir.exists?(content_dir)

        # Re-parsing replays the build's front-matter warnings; those belong
        # to `hwaro build` (see PageRouteIndex).
        previous = Logger.level
        Logger.level = Logger::Level::Error
        begin
          menus = MenuScope.new(config)
          sections = [] of Models::Section
          pages = [] of {Models::Page, String, String, Hash(String, Models::ExtraValue), Bool, Models::ContentSchemaConfig}
          listing = yield
          listing.each do |info|
            generated = !info.generated_from.nil?
            relative = generated ? info.path : Path[info.path].relative_to(content_dir).to_s
            file = generated ? File.join(content_dir, info.path) : info.path

            # Section / language placement, as ReadContent assigns it.
            language = menus.filename_language(file)
            basename = File.basename(relative)
            ext = File.extname(basename).downcase
            clean = language ? "#{basename.rchop(".#{language}#{ext}")}#{ext}" : basename
            # Only matched pages need their source retained for line
            # numbers. Section cascades still apply across schema boundaries.
            unless clean == "_index#{ext}"
              next unless info.published?
              parts = Path[relative].parts
              depth = clean == "index#{ext}" ? 2 : 1
              section_path = parts.size > depth ? parts[0..-(depth + 1)].join("/") : ""
              rule = Content::FrontMatterSchema.rule_for(config, section_path) || next
            end
            source = generated ? (info.generated_source || next) : File.read(info.path)
            data = begin
              Processor::Markdown.parse(source, file)
            rescue Hwaro::HwaroError
              next # doctor's parse check and the build report it
            end
            unless rule && section_path
              section = Models::Section.new(relative)
              section.cascade = data[:cascade]
              section.language = language == config.default_language ? nil : language
              sections << section
              next
            end
            page = Models::Page.new(relative)
            page.section = section_path
            page.language = language == config.default_language ? nil : language
            pages << {page, file, source, data[:extra], generated, rule}
          end

          builder = Core::Build::Builder.new
          cascade_map = builder.build_cascade_map(sections)
          taxonomies = Content::FrontMatterSchema.taxonomy_names(config)
          author_ids = Content::FrontMatterSchema.author_ids(config.content_schema) do
            Dir.cd(project_root) { Core::Build::DataDisk.load_hash["authors"]? }
          end
          # Never raises inside the map (which would drop the page); see
          # Phases::ParseContent#apply_content_schemas.
          checked = Hwaro::Core::Build::ParallelHelper.map(pages.sort_by!(&.[1])) do |page, file, source, extra, generated, rule|
            result = begin
              cascade = builder.merged_cascade_for(page, cascade_map)
              Content::FrontMatterSchema.check(rule, file, source, extra, cascade, locate: !generated, taxonomies: taxonomies, author_ids: author_ids)
            rescue ex
              ex
            end
            {file, result}
          end
          checked.each do |file, result|
            raise result if result.is_a?(Exception)
            results << {file, result} if result
          end
        ensure
          Logger.level = previous
        end
        results
      end

      # Pages and sections that exist in the default language but not in
      # another configured one, and translations with no default-language
      # original. Pairing is the build's own: `Multilingual.link_translations!`
      # over the files a default build publishes (ContentLister, so drafts and
      # future/expired pages never count either way), with each file's
      # language read the way ReadContent reads it. Info only: a partial
      # translation is a normal state, not a defect `--strict` should fail on.
      private def check_translations(issues : Array(Issue), config : Models::Config, review : TranslationReview?)
        return unless config.multilingual? && Dir.exists?(@content_dir)

        default = config.default_language
        others = Content::Multilingual.ordered_language_codes(config) - [default]
        menus = MenuScope.new(config)
        # `[[content.generate]]` pages pair with authored translations in the
        # build (`products/blue.ko.md` ↔ generated `products/blue.md`), so they
        # count as originals; they have no file to report as untranslated.
        generated = {} of String => String
        listed = content_listing(config)
        entries = listed.select(&.published?).sort_by!(&.path).map do |info|
          relative = info.generated_from ? info.path : Path[info.path].relative_to(@content_dir).to_s
          file = info.generated_from ? File.join(@content_dir, info.path) : info.path
          info.generated_source.try { |source| generated[file] = source }
          # `_index` files are sections: their own `[cascade]` skips them.
          page = section_index_file?(relative, menus) ? Models::Section.new(relative) : Models::Page.new(relative)
          language = menus.filename_language(file)
          page.language = language == default ? nil : language
          page.version = config.versions.for_path(relative) # scopes `translation_key`
          {page, file}
        end
        apply_render_state(entries, generated, config, review, menus, listed)
        # A file that describes a term page is headless in the build, which
        # is what link_translations! pairs on: a matched `_index.md` is then
        # nobody's original, and each language's term page exists anyway.
        term_files = term_metadata(config).files
        entries.each { |page, _| page.render = false if term_files.includes?(page.path) } unless term_files.empty?
        files = entries.to_h { |page, file| {page.path, file} }
        pages = entries.map(&.[0])
        # A page that loses its output path to another page is never written,
        # so the build links it as no one's translation (ParseContent).
        unwritten = Core::Build::Builder.new.output_losers(pages)
        losers = Set(String).new
        Content::Multilingual.link_translations!(pages, config, unwritten).each do |c|
          losers << c.loser.path
          issues << Issue.new(id: "translation-key-collision", level: :warning, category: "i18n", file: files[c.loser.path],
            message: "translation_key #{c.key.inspect} is already used by the '#{c.code}' page #{files[c.winner.path]} — not linked as a translation", language: c.code)
        end

        review.try &.index_originals(entries, unwritten, losers)
        # Grouped per language, in configured order.
        others.each do |other|
          entries.each do |page, file|
            # A page the build never writes (or that only redirects) needs no
            # translation, and is no one's missing counterpart.
            next if !page.render || page.unlisted || page.has_redirect? || unwritten.includes?(page.path)
            # A collision loser is reported once, as the collision.
            next if losers.includes?(page.path)
            code = Content::Multilingual.language_code(page, config)
            codes = page.translations.empty? ? [code] : page.translations.map(&.code)
            if code == default && !codes.includes?(other)
              next if generated.has_key?(file)
              issues << Issue.new(id: "translation-missing", level: :info, category: "i18n", file: file,
                message: "No '#{other}' translation", language: other)
            elsif code == other && !codes.includes?(default)
              issues << Issue.new(id: "translation-orphan", level: :info, category: "i18n", file: file,
                message: "'#{other}' translation has no '#{default}' original", language: other)
            elsif review && code == other && (original = page.translations.find(&.is_default))
              review.compare(other, file, original.url)
            end
          end
        end
      end

      # Apply schema defaults first here. The cascade below may override a
      # default, while an explicit value blocks both.
      private def unlisted_page?(page : Models::Page, data, config : Models::Config, menus : MenuScope) : Bool
        return false if page.is_a?(Models::Section)
        return data[:unlisted] if data[:front_matter_keys].includes?("unlisted") || config.content_schema.empty?
        directory, _, basename = Path[page.path].to_posix.to_s.rpartition('/')
        stem = markdown_stem(basename)
        code = menus.filename_language(page.path)
        section = stem == "index" || (code && stem == "index.#{code}") ? directory.rpartition('/')[0] : directory
        rule = Content::FrontMatterSchema.rule_for(config, section)
        rule.try(&.fields.find { |field| field.name == "unlisted" }).try(&.default) == true
      end

      # Fill in what `link_translations!` reads besides the path: `render`
      # (front matter, or a section `[cascade]`, as the build resolves it) and
      # `redirect_to`. Without them every page looks renderable and linkable.
      # Also the URL the build gives the page (ParseContent#calculate_page_url)
      # and whether it is generated (generated pages claim URLs after authored
      # ones), which decide the pages that lose their output path.
      private def apply_render_state(entries : Array({Models::Page, String}), sources : Hash(String, String), config : Models::Config, review : TranslationReview?, menus : MenuScope, listed : Array(ContentInfo)) : Nil
        previous = Logger.level
        Logger.level = Logger::Level::Error # the build reports front-matter warnings
        begin
          parsed = entries.compact_map do |page, file|
            data = begin
              Processor::Markdown.parse(sources[file]? || File.read(file), file)
            rescue Hwaro::HwaroError | File::Error
              next # doctor's parse check and the build report it
            end
            page.render = data[:render]
            page.unlisted = unlisted_page?(page, data, config, menus)
            page.redirect_to = data[:redirect_to]
            page.url = Utils::PermalinkResolver.resolve_url_lenient(page.path, config,
              slug: data[:slug], custom_path: data[:custom_path], language: page.language,
              date: data[:date], title: data[:title], version: page.version)[0]
            sources[file]?.try { |markdown| page.synthesis = Models::Page::Synthesis.new(markdown, Crinja::Value.new(nil), "doctor") }
            review.try &.observe(file, page.language, data)
            page.translation_key = data[:translation_key]
            page.front_matter_keys = data[:front_matter_keys]
            {page, data[:cascade]}
          end

          sections = parsed.compact_map do |page, cascade|
            next unless page.is_a?(Models::Section)
            page.cascade = cascade
            page
          end
          builder = Core::Build::Builder.new
          cascade_map = builder.build_cascade_map(sections.concat(unpublished_cascades(listed, menus)))
          return if cascade_map.empty?
          parsed.each { |page, _| builder.apply_cascade_to(page, cascade_map) }
        ensure
          Logger.level = previous
        end
      end

      # The `[[menus.*]]` names a page may register into, resolved per
      # language exactly like `Content::Menus.build_for_language`: a
      # `[languages.<code>]` block with its own `menus` table REPLACES the
      # global set for that language, one without inherits it. Checking every
      # page against the global names alone flagged a Korean page that
      # registers into `[[languages.ko.menus.footer]]` as undeclared, and let
      # a Korean page register into a global-only menu ko never renders.
      #
      # A language whose resolved set is empty is using front-matter-only,
      # ad-hoc menus (`Content::Menus` builds those regardless), so nothing
      # is checked for it.
      record MenuScope, config : Models::Config? do
        def default_language : String
          config.try(&.default_language) || ""
        end

        # The language code a file name carries, mirroring
        # `ReadContent#extract_language_from_filename`: only on a
        # multilingual site, and only a declared code (or the default).
        # nil otherwise — then the suffix is part of an ordinary page name.
        def filename_language(path : String) : String?
          cfg = config
          return unless cfg && cfg.multilingual?
          basename = File.basename(path)
          stem = basename[0, basename.size - File.extname(basename).size]
          idx = stem.rindex('.')
          return unless idx && idx > 0
          code = stem[(idx + 1)..]
          code if cfg.languages.has_key?(code) || code == default_language
        end

        # The language a page renders in.
        def language_for(path : String) : String
          filename_language(path) || default_language
        end

        # {names, the table spelling to cite in the message}.
        def names_for(language : String) : {Array(String), String}
          cfg = config
          return {[] of String, "menus"} unless cfg
          names, table = if lang_menus = cfg.language(language).try(&.menus)
                           {lang_menus.keys, "languages.#{language}.menus"}
                         else
                           {cfg.menus.keys, "menus"}
                         end
          # `[menus] auto_sections` declares its menu too.
          if (auto = cfg.menus_auto_sections) && !names.empty? && !names.includes?(auto)
            names += [auto]
          end
          {names, table}
        end
      end

      # Pure function: read + parse one markdown file, return any issue
      # produced as a small array. Fiber-safe because it touches no
      # shared state (`menus` and `templates` are read-only).
      private def scan_content_file_for_frontmatter(path : String, menus : MenuScope, templates : Set(String)?, declared : Set(String)?, taxonomy_names : Set(String)?) : Array(Issue)
        raw = begin
          File.read(path)
        rescue ex : IO::Error | File::Error
          return [Issue.new(id: "content-read-error", level: :error, category: "content", file: path,
            message: "Failed to read content file: #{ex.message}")]
        end

        data = begin
          Processor::Markdown.parse(raw, path, declared, taxonomy_names)
        rescue ex : Hwaro::HwaroError
          first_line = (ex.message || "Invalid front matter").lines.first?.to_s.strip
          return [Issue.new(id: "content-frontmatter-invalid", level: :error, category: "content", file: path,
            message: first_line.empty? ? "Invalid front matter" : first_line)]
        rescue ex
          # A parse failure that isn't a classified HwaroError (invalid
          # UTF-8 raising ArgumentError out of the front-matter regex,
          # etc.) used to escape into ParallelHelper.map, whose
          # success-only filter silently dropped the file — doctor said
          # "no issues found" while `hwaro build` fails on the same file.
          first_line = (ex.message || "").lines.first?.to_s.strip
          detail = first_line.empty? ? ex.class.name : first_line
          return [Issue.new(id: "content-frontmatter-invalid", level: :error, category: "content", file: path,
            message: "Cannot parse content file (invalid encoding or front matter): #{detail}")]
        end

        issues = [] of Issue
        unless data[:menus].empty?
          language = menus.language_for(path)
          known, table = menus.names_for(language)
          unless known.empty?
            data[:menus].each_key do |menu_name|
              next if known.includes?(menu_name)
              issues << Issue.new(id: "menu-undeclared", level: :warning, category: "content", file: path,
                message: "Front matter registers menu \"#{menu_name}\" but no [[#{table}.#{menu_name}]] is declared in config.toml (defined: #{known.sort.join(", ")})")
            end
          end
        end

        if templates
          check_template_reference(issues, path, "template", data[:template], templates,
            "the page renders with the default template instead")
          # `page_template` and `[cascade]` only mean something on a section
          # index; the build ignores them anywhere else.
          if section_index_file?(path, menus)
            check_template_reference(issues, path, "page_template", data[:page_template], templates,
              "pages in this section render with the page template instead")
            check_template_reference(issues, path, "cascade.template", data[:cascade]["template"]?.try(&.as?(String)), templates,
              "pages below this section render with the default template instead")
          end
        end
        issues
      end

      # A front matter template name with no matching file. The build
      # normalizes the extension away (`post.html` -> "post") and, on a miss,
      # falls back to the default with only a build-log warning — or, for
      # `page_template`, with no message at all.
      private def check_template_reference(issues : Array(Issue), path : String, key : String, value : String?, templates : Set(String), consequence : String)
        return unless value
        # An empty name (`template = ".html"`) is a miss for the build too.
        return if templates.includes?(value.sub(Core::Build::Builder::TEMPLATE_EXTENSION_REGEX, ""))
        issues << Issue.new(id: "content-template-missing", level: :warning, category: "content", file: path,
          message: "Front matter #{key} \"#{value}\" matches no file in #{@templates_dir}/ — #{consequence}")
      end

      # `_index.md` / `_index.<lang>.md`, as `ReadContent` classifies it
      # (the extension compared case-sensitively, like its basename check).
      private def section_index_file?(path : String, menus : MenuScope) : Bool
        stem = markdown_stem(File.basename(path))
        return true if stem == "_index"
        code = menus.filename_language(path)
        !code.nil? && stem == "_index.#{code}"
      end
    end
  end
end
