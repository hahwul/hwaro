require "yaml"
require "./base"

module Hwaro
  module Services
    module Importers
      class HexoImporter < Base
        # Hexo post filename pattern: YYYY-MM-DD-slug.md
        FILENAME_PATTERN = /^(\d{4}-\d{2}-\d{2})-(.+)\.(md|markdown)$/

        # Hexo tag plugin pattern: {% tag_name args %}
        HEXO_TAG_PATTERN = /\{%\s*\w+.*?%\}/

        # Keys `import_file` maps (or consumes) itself. `layout` is Hexo's
        # post/page switch, not page data. Every other key (`mathjax`,
        # `comments`, `author`, …) goes to `[extra]`.
        MAPPED_KEYS = Set{
          "title", "date", "updated", "tags", "categories", "description",
          "excerpt", "cover", "thumbnail", "permalink", "published", "layout",
        }

        def run(options : Config::Options::ImportOptions) : ImportResult
          path = options.path
          output_dir = options.output_dir

          reset_written_paths(options)

          unless Dir.exists?(path)
            return ImportResult.new(
              success: false,
              message: "Hexo source directory not found: #{path}",
            )
          end

          files = collect_files(path, options.drafts)

          if files.empty?
            return ImportResult.new(
              success: true,
              message: "No Hexo posts found in #{path}",
              skipped_count: outside_source_skips,
            )
          end

          warn_unimported_assets(path, ["source"])

          import_each(files, "Hexo", wrapped_note: "contained Hexo tag plugins. Imports kept the raw syntax — each will render as literal text, or run as a Hwaro shortcode where it is written like one (`{{ name(...) }}`), until you hand-convert them.") do |file_info|
            import_file(file_info, output_dir, options.verbose, options.force)
          end
        end

        private def collect_files(path : String, include_drafts : Bool) : Array(NamedTuple(path: String, draft: Bool))
          files = [] of NamedTuple(path: String, draft: Bool)

          # Hexo stores posts in source/_posts/
          posts_dir = File.join(path, "source", "_posts")
          if Dir.exists?(posts_dir)
            scan_markdown(posts_dir, path).each do |file|
              files << {path: file, draft: false}
            end
          end

          if include_drafts
            drafts_dir = File.join(path, "source", "_drafts")
            if Dir.exists?(drafts_dir)
              scan_markdown(drafts_dir, path).each do |file|
                files << {path: file, draft: true}
              end
            end
          end

          files
        end

        private def scan_markdown(dir : String, source_root : String) : Array(String)
          walk_files(dir, source_root: source_root)
        end

        private def import_file(
          file_info : NamedTuple(path: String, draft: Bool),
          output_dir : String,
          verbose : Bool,
          force : Bool,
        ) : Symbol
          raw = read_text(file_info[:path])
          frontmatter_yaml, body = split_yaml_frontmatter(raw)
          filename = File.basename(file_info[:path])

          fields = Hash(String, FieldValue).new

          slug = extract_slug(filename)
          filename_date = extract_date_from_filename(filename)

          # Comment-only or scalar frontmatter parses to a non-hash document
          # whose `[]?` raises — treat anything but a mapping as no frontmatter.
          yaml = frontmatter_yaml ? YAML.parse(frontmatter_yaml) : nil
          yaml = nil unless yaml.try(&.as_h?)

          if yaml
            # Title
            if (title = yaml["title"]?) && (title_text = yaml_title(title))
              fields["title"] = title_text
            end

            # Date
            if date_val = yaml["date"]?
              assign_date_field(fields, "date", date_val)
            end

            # Updated
            if updated = yaml["updated"]?
              assign_date_field(fields, "updated", updated)
            end

            # Tags
            tags = [] of String

            if tags_val = yaml["tags"]?
              collect_string_list(tags_val, into: tags)
            end

            tags = tags.uniq
            fields["tags"] = tags unless tags.empty?

            # Categories — preserve as their own taxonomy key. Hexo supports
            # nested arrays (`[[tech, rust], [life]]`) for hierarchical
            # categories; we flatten the hierarchy since hwaro's taxonomy
            # is currently flat. The values stay distinct from tags.
            categories = [] of String

            if cats = yaml["categories"]?
              case cats.raw
              when Array
                cats.as_a.each do |c|
                  case c.raw
                  when Array
                    c.as_a.each { |sub| categories << yaml_string(sub) }
                  else
                    categories << yaml_string(c)
                  end
                end
              when String
                cats.as_s.split(/[\s,]+/).each { |c| categories << c.strip unless c.strip.empty? }
              end
            end

            categories = categories.uniq
            fields["categories"] = categories unless categories.empty?

            # Description. `first_present`, not `if/elsif` on `[]?`: a
            # present-but-null `description:` would discard the excerpt.
            if desc = first_present(yaml, "description", "excerpt")
              fields["description"] = yaml_string(desc)
            end

            # Image / thumbnail
            if image = first_present(yaml, "cover", "thumbnail")
              fields["image"] = yaml_string(image)
            end

            # Permalink slug — normalize to safe filename
            if permalink = yaml["permalink"]?
              if ps = permalink.as_s?
                unless ps.empty?
                  # Strip leading/trailing slashes and extensions, take last segment
                  normalized = ps.strip("/").sub(/\.\w+$/, "")
                  parts = normalized.split("/")
                  slug = Utils::TextUtils.slugify(parts.last) unless parts.empty?
                  # The permalink is the post's published address; the slug
                  # alone moved `hello/world/` to /posts/world/, breaking
                  # every inbound link. Kept as `path`, as Jekyll's is.
                  apply_source_url(fields, ps, file_info[:path])
                end
              end
            end
          end

          # Fall back to the filename date when frontmatter had none (or an
          # unparseable one).
          if !fields.has_key?("date") && filename_date
            fields["date"] = format_date(filename_date)
          end

          # Mark drafts. Hexo also withholds a `_posts` file marked
          # `published: false` (as the Jekyll importer maps it); dropping the
          # key published it.
          if file_info[:draft] || yaml.try { |y| y["published"]?.try(&.raw) == false }
            fields["draft"] = true
          end

          # Hexo's `title` defaults to the file name; without this every
          # title-less post built as "Untitled".
          unless fields.has_key?("title")
            stem = filename_stem(filename)
            fields["title"] = stem unless stem.blank?
          end

          # Hexo's `<!-- more -->` excerpt separator is kept verbatim: hwaro
          # reads the same marker as the page summary, so deleting it threw
          # away the excerpt the author chose.

          # Track files with Hexo tag plugins; the `run` method emits a
          # single summary so the user knows how many files need manual
          # conversion even when per-file warnings scroll off.
          has_hexo_tags = body.matches?(HEXO_TAG_PATTERN)
          if has_hexo_tags
            Logger.warn "Hexo tag plugins detected in #{file_info[:path]} — manual conversion needed."
          end

          if slug.empty?
            if title = fields["title"]?.as?(String)
              slug = file_slug(title)
            else
              slug = "untitled"
            end
          end

          frontmatter = generate_frontmatter(fields)
          frontmatter = append_frontmatter(frontmatter, unmapped_fields(yaml, fields, MAPPED_KEYS)) if yaml
          body = strip_redundant_title_h1(body, fields["title"]?.as?(String))
          written = write_content_file(output_dir, "posts", slug, frontmatter, body.strip, verbose, force)
          return :skipped unless written
          has_hexo_tags ? :imported_wrapped : :imported
        end

        # The filename without its extension and `YYYY-MM-DD-` prefix.
        private def filename_stem(filename : String) : String
          if match = FILENAME_PATTERN.match(filename)
            match[2]
          else
            File.basename(filename, File.extname(filename))
          end
        end

        # URL-safe slug of the filename (the date-prefixed branch used to
        # return the raw name: spaces, `%`, `#`, `?` ended up in the URL).
        private def extract_slug(filename : String) : String
          Utils::TextUtils.slugify(filename_stem(filename))
        end

        private def extract_date_from_filename(filename : String) : Time?
          if match = FILENAME_PATTERN.match(filename)
            Utils::DateUtils.parse_import(match[1])
          end
        end
      end
    end
  end
end
