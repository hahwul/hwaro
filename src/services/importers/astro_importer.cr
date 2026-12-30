require "yaml"
require "./base"
require "../../content/processors/fence_tracker"

module Hwaro
  module Services
    module Importers
      class AstroImporter < Base
        # Astro uses content collections in src/content/ directory
        # Frontmatter is YAML between --- delimiters
        BUNDLE_MARKDOWN_EXTENSIONS = {".md", ".markdown", ".mdx"}

        # Keys `import_file` maps (or consumes) itself. Every other key
        # (`category`, `order`, `sidebar`, …) goes to `[extra]`.
        MAPPED_KEYS = Set{
          "title", "pubDate", "date", "publishDate", "updatedDate", "updated",
          "lastmod", "draft", "description", "tags", "categories", "heroImage",
          "image", "cover", "author", "slug",
        }

        @bundle_suffixes = Hash(String, Int32).new

        def run(options : Config::Options::ImportOptions) : ImportResult
          path = options.path
          output_dir = options.output_dir

          reset_written_paths(options)
          @bundle_suffixes.clear

          unless Dir.exists?(path)
            return ImportResult.new(
              success: false,
              message: "Astro project directory not found: #{path}",
            )
          end

          # Astro content lives in src/content/
          content_dir = File.join(path, "src", "content")
          unless Dir.exists?(content_dir)
            return ImportResult.new(
              success: false,
              message: "Astro content directory not found: #{content_dir}",
            )
          end

          files = collect_markdown_files(content_dir, path)

          if files.empty?
            return ImportResult.new(
              success: true,
              message: "No content files found in #{content_dir}",
              skipped_count: outside_source_skips,
            )
          end

          warn_unimported_assets(path, ["public", "src/assets"])

          import_each(files, "Astro", wrapped_note: "contained MDX components. Imports kept the raw markup — each will render as literal text until you hand-convert them.") do |file_path|
            import_file(file_path, content_dir, output_dir, options.drafts, options.verbose, options.force)
          end
        end

        private def collect_markdown_files(dir : String, source_root : String) : Array(String)
          walk_files(dir, [".md", ".mdx"], source_root: source_root)
        end

        private def import_file(
          file_path : String,
          content_dir : String,
          output_dir : String,
          include_drafts : Bool,
          verbose : Bool,
          force : Bool,
        ) : Symbol
          raw = read_text(file_path)
          frontmatter_yaml, body = split_yaml_frontmatter(raw)

          fields = Hash(String, FieldValue).new

          # Non-mapping frontmatter (comment-only, scalar) would raise on []?.
          yaml = frontmatter_yaml ? YAML.parse(frontmatter_yaml) : nil
          yaml = nil unless yaml.try(&.as_h?)

          if yaml
            # Title
            if (title = yaml["title"]?) && (title_text = yaml_title(title))
              fields["title"] = title_text
            end

            # Date (pubDate is Astro's convention). `first_present`, not
            # `||`: a present-but-null key would discard the fallbacks.
            if date_val = first_present(yaml, "pubDate", "date", "publishDate")
              assign_date_field(fields, "date", date_val)
            end

            # Updated date
            if updated = first_present(yaml, "updatedDate", "updated", "lastmod")
              assign_date_field(fields, "updated", updated)
            end

            # Draft
            if draft = yaml["draft"]?
              if draft.raw == true
                unless include_drafts
                  return :skipped
                end
                fields["draft"] = true
              end
            end

            # Description
            if desc = yaml["description"]?
              fields["description"] = yaml_string(desc)
            end

            # Tags
            tags = [] of String
            if tags_val = yaml["tags"]?
              collect_string_list(tags_val, into: tags)
            end

            # Categories
            if cats = yaml["categories"]?
              case cats.raw
              when Array
                cats.as_a.each { |c| tags << yaml_string(c) }
              end
            end

            tags = tags.uniq
            fields["tags"] = tags unless tags.empty?

            # Image (heroImage is Astro's blog template convention)
            if image = first_present(yaml, "heroImage", "image", "cover")
              case image.raw
              when String
                fields["image"] = image.as_s
              when Hash
                # Handle structured image objects (e.g., { src: "...", alt: "..." })
                if src = image["src"]?
                  fields["image"] = yaml_string(src)
                end
              end
            end

            # Author — Hwaro's parser only reads the plural `authors` array,
            # so map Astro's singular `author` onto it (Astro templates
            # occasionally use a list, so accept both shapes).
            if author = yaml["author"]?
              authors = [] of String
              case author.raw
              when Array
                author.as_a.each { |a| authors << yaml_string(a) }
              else
                authors << yaml_string(author)
              end
              fields["authors"] = authors unless authors.empty?
            end
          end

          # Fallback title from filename
          unless fields.has_key?("title")
            name = File.basename(file_path, File.extname(file_path))
            fields["title"] = name.gsub(/[-_]/, " ").split.map(&.capitalize).join(" ")
          end

          # MDX handling: strip import statements (no Crinja equivalent).
          # Track remaining JSX-ish component markup so the `run` method
          # can emit a single summary warning.
          has_mdx_components = false
          if file_path.ends_with?(".mdx")
            body = strip_mdx_imports(body)
            if body.matches?(/<[A-Z]/)
              Logger.warn "MDX components detected in #{file_path} — manual conversion needed."
              has_mdx_components = true
            end
          end

          # Determine section from content collection name (e.g. "blog", "posts")
          section = top_section_from_path(file_path, content_dir, "posts")

          # Page bundles (`blog/my-post/index.md`): the slug is the bundle
          # directory — a literal "index" slug collides across every bundle
          # in the section, silently dropping all but the first.
          base = File.basename(file_path, File.extname(file_path))
          source_dir = File.dirname(file_path)
          bundle = false
          if base == "index"
            parent = File.basename(source_dir)
            base = parent unless File.same?(source_dir, content_dir)
            bundle = !File.same?(source_dir, content_dir) && !File.same?(source_dir, File.join(content_dir, section))
          end
          slug = file_slug(base)

          # A `slug` field overrides the id Astro derives from the file name,
          # which is the page's URL segment; only a leaf bundle keeps its
          # directory name. Without this the page moved to the file name.
          if yaml && !bundle && (custom = yaml["slug"]?.try(&.as_s?))
            custom_slug = file_slug(safe_filename_component(custom))
            slug = custom_slug unless custom_slug.empty?
          end

          frontmatter = generate_frontmatter(fields)
          frontmatter = append_frontmatter(frontmatter, unmapped_fields(yaml, fields, MAPPED_KEYS)) if yaml
          body = strip_redundant_title_h1(body, fields["title"]?.as?(String))

          # A bundle with co-located files (`cover.png` beside `index.md`) is
          # written as a bundle too: flattening it to `<dir>.md` would leave
          # its relative `./cover.png` references pointing at nothing, and
          # the images would never be copied. Asset-less bundles stay flat.
          if bundle && BundleAssets.has_assets?(source_dir, BUNDLE_MARKDOWN_EXTENSIONS)
            # Recheck the last candidate, since a failed write can leave
            # it free. Earlier destinations were claimed for this run.
            stem = "#{section}/#{slug}"
            n = @bundle_suffixes[stem]? || 0
            dir = n.zero? ? stem : "#{stem}-#{n}"
            while (index_path = resolve_content_path(output_dir, dir, "index", quiet: true)) && destination_claimed?(index_path)
              n += 1
              dir = "#{stem}-#{n}"
            end
            @bundle_suffixes[stem] = n unless n.zero?
            written, dest_path = write_content_file_to(output_dir, dir, "index", frontmatter, body.strip, verbose, force)
            if dest_path
              copy_bundle_assets(source_dir, File.dirname(dest_path), output_dir, verbose, force,
                recursive: true, markdown_extensions: BUNDLE_MARKDOWN_EXTENSIONS)
            end
          else
            written = write_content_file(output_dir, section, slug, frontmatter, body.strip, verbose, force)
          end
          return :skipped unless written
          has_mdx_components ? :imported_wrapped : :imported
        end

        # Drop MDX's top-level ESM `import` statements. Only lines outside
        # fenced code are statements: a JavaScript sample in a ``` block
        # starting with `import …` is article content, and deleting it
        # mangled every MDX post that shows how to import a module.
        #
        # A multi-line `import {` statement is dropped through the line that
        # starts with its closing `}`, but only while the lines in between
        # look like a specifier list (identifiers, `as`, commas, `//`
        # comments). Anything else — a blank line, prose — means it was not
        # a statement after all, and the held lines are kept, so an
        # unclosed `import {` can't swallow the rest of the article.
        private def strip_mdx_imports(body : String) : String
          return body unless body.includes?("import")

          tracker = Content::Processors::FenceTracker.new
          # Keep a byte offset into the source so each specifier in a long
          # import doesn't copy all the preceding lines.
          pending : Int32? = nil
          offset = 0
          String.build do |io|
            body.each_line(chomp: false) do |line|
              start = offset
              offset += line.bytesize
              fenced = tracker.fence_line?(line)
              if held = pending
                code = line.sub(%r{//.*}, "").strip
                if !fenced && code.starts_with?('}')
                  pending = nil
                  next
                elsif !fenced && code.matches?(/\A[\w$\s,]+\z/)
                  next
                end
                io.write(body.to_slice[held, start - held])
                pending = nil
              end

              if fenced
                io << line
              elsif line.matches?(/\Aimport[ \t]/)
                code = line.sub(%r{//.*}, "")
                pending = start if code.includes?('{') && !code.includes?('}')
              else
                io << line
              end
            end
            # Never closed: not a statement, keep it.
            pending.try { |held| io.write(body.to_slice[held..]) }
          end
        end
      end
    end
  end
end
