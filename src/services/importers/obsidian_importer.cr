require "yaml"
require "./base"
require "../../content/processors/fence_tracker"
require "../../utils/code_spans"

module Hwaro
  module Services
    module Importers
      class ObsidianImporter < Base
        private record LinkTargets,
          by_name : Hash(String, String),
          by_path : Hash(String, String)

        # Obsidian wiki-link pattern: [[Page Name]] or [[Page Name|Display Text]].
        # Inside a table Obsidian requires the alias pipe escaped
        # (`[[Page\|Text]]`); the backslash belongs to the pipe, not the name.
        # Bounded, or a row of `[` rescans the line from every bracket.
        WIKILINK_PATTERN = /\[\[([^\]|]{1,1000}?)\\?(?:\|([^\]]{1,1000}?))?\]\]/

        # Spans where `#word`, `[[links]]` and `![[embeds]]` are literal text:
        # HTML tags (an attribute value like `color: #fff` is not a tag) and
        # comments, and inline/display math (`$a #b$`). Math follows the pandoc
        # rules so prose like "$5 and #tag later $6" is not swallowed: the
        # opening `$` is followed by a non-space, the closing one preceded by
        # a non-space and not followed by a digit.
        HTML_SPAN_PATTERN = /<!--.*?(?:-->|$)|<\/?[A-Za-z][^<>\n]*>/
        MATH_SPAN_PATTERN = /\$\$.+?\$\$|(?<![\\$])\$[^\s$](?:[^$\n]*?[^\s$\\])?\$(?![\d$])/

        # Obsidian embed pattern: ![[filename]]
        EMBED_PATTERN = /!\[\[([^\]]{1,1000}?)\]\]/

        # Obsidian tag pattern: #tag (but not inside code blocks, headings,
        # or as a URL fragment like `path/#section`). Requires the `#` to
        # sit at start-of-line or after whitespace — this matches Obsidian's
        # own tag-detection heuristic and avoids treating URL anchors as tags.
        OBSIDIAN_TAG_PATTERN = /(?:^|(?<=\s))#([a-zA-Z][\w\-\/]*)/

        def run(options : Config::Options::ImportOptions) : ImportResult
          path = options.path
          output_dir = options.output_dir

          reset_written_paths(options)

          unless Dir.exists?(path)
            return ImportResult.new(
              success: false,
              message: "Obsidian vault directory not found: #{path}",
            )
          end

          files = collect_markdown_files(path)

          if files.empty?
            return ImportResult.new(
              success: true,
              message: "No Markdown files found in #{path}",
              skipped_count: outside_source_skips,
            )
          end

          # First pass: index every imported note by name and path so
          # second-pass `[[Wiki-Link]]` resolution can produce absolute URLs
          # instead of slugs that resolve relative to the current page.
          # Filenames, vault paths, titles and aliases are matched case-insensitively.
          # The pass also caches each file's raw bytes so the second pass below
          # reuses them instead of re-reading every note from disk (2N → N reads).
          content_cache = {} of String => String
          link_map = build_link_map(files, path, output_dir, options.drafts, content_cache)

          warn_unimported_assets(path, [""], ->(entry : String) { entry.starts_with?(".") })

          import_each(files, "Obsidian") do |file_path|
            import_file(file_path, path, output_dir, options.drafts, options.verbose, options.force, link_map, content_cache)
          end
        end

        private def collect_markdown_files(path : String) : Array(String)
          walk_files(path, skip_dir: ->(entry : String) { entry.starts_with?(".") }, source_root: path)
        end

        # Index vault paths independently of filenames, titles and aliases
        # so a name from another note cannot overwrite an actual path.
        # Both indexes point to the site URL assigned by import_file.
        #
        # The lookup is case-insensitive because Obsidian itself treats
        # wiki-links that way (`[[Note]]` and `[[note]]` resolve to the same
        # file), and Hwaro authors typically lowercase slugs on publish.
        private def build_link_map(
          files : Array(String),
          base_path : String,
          output_dir : String,
          include_drafts : Bool,
          content_cache : Hash(String, String) = {} of String => String,
        ) : LinkTargets
          by_name = {} of String => String
          by_path = {} of String => String
          # Replays the run's destination claims (`import_file` claims them in
          # this same order), so notes sharing a title map to the `-1`, `-2`…
          # file each one will actually be written to.
          claimed = Set(String).new
          suffixes = Hash(String, Int32).new
          files.each do |file_path|
            raw = read_text(file_path)
            content_cache[file_path] = raw
            # The link index only needs the header. Don't copy the body
            # until this note is actually converted.
            fm_yaml = YAML_FM_REGEX.match(raw).try { |match| match[1].strip.presence }

            # Section mirrors `import_file`'s computation so the URL we
            # emit lands at the same path the file will be written to.
            section, _ = section_from_path(file_path, base_path, "posts")
            section = section.split('/').reject(&.empty?).map { |s| Utils::TextUtils.slugify(s) }.join('/')

            basename = File.basename(file_path, File.extname(file_path))
            title = basename
            aliases = [] of String

            if fm_yaml && (yaml = YAML.parse(fm_yaml).as_h?)
              next if unpublished?(yaml) && !include_drafts

              if (t = yaml["title"]?) && (title_text = yaml_title(t))
                title = title_text
              end
              if a = yaml["aliases"]?
                case a.raw
                when Array
                  flatten_yaml_strings(a).each { |s| aliases << s }
                when String
                  aliases << a.as_s
                end
              end
            end

            relative_path = file_path.sub(base_path, "").lstrip('/')
            # `rchop`, not `sub`: sub strips the FIRST occurrence of the
            # extension substring, registering the wrong link-map key for a
            # stem that itself contains ".md" (`a.md.old.md` → `a.old.md`).
            relative_path_no_ext = relative_path.rchop(File.extname(relative_path))

            slug = file_slug(title)
            if resolved = resolve_content_path(output_dir, section, slug, quiet: true)
              slug = File.basename(claim_path_in(claimed, suffixes, resolved), ".md")
            end
            url = "/#{section}/#{slug}/"

            by_path[relative_path.downcase.strip] = url
            by_path[relative_path_no_ext.downcase.strip] = url
            [basename, "#{basename}.md", title, *aliases].each do |name|
              key = name.downcase.strip
              by_name[key] = url unless key.empty?
            end
          rescue ex
            # Don't fail the whole import if one note's YAML is malformed;
            # we just won't be able to resolve links pointing at it. The
            # per-file import below will surface the actual error.
            Logger.debug "build_link_map: skipped #{file_path}: #{ex.message}"
          end
          LinkTargets.new(by_name, by_path)
        end

        # Map a `[[Wiki-Link]]` target to either an absolute site URL (when
        # the target was found in the vault) or the slugified fallback (so
        # external references still produce *some* link rather than nothing).
        private def resolve_wikilink(page : String, link_map : LinkTargets, note_dir : String) : String
          # Obsidian links can include a `#heading` anchor (`[[Note#Section]]`)
          # and `^block-ref` ids (`[[Note#^abc]]`). Strip those before lookup
          # and re-append the anchor in slugified form afterwards.
          name, anchor = page, ""
          if hash_idx = page.index('#')
            name = page[0...hash_idx]
            anchor = page[hash_idx..]
          end

          key = name.strip.downcase
          # Bare filenames prefer a note in the same folder. For qualified
          # links, try the vault path, the note-relative path, then a suffix
          # of an actual vault path. Titles and aliases are fallbacks.
          relative = link_map.by_path[Path.posix(note_dir.downcase, key).normalize.to_s]? unless key.empty?
          url = if key.includes?('/')
                  link_map.by_path[key]? || relative || lookup_suffix(link_map, key)
                else
                  relative
                end
          url ||= link_map.by_name[key]?
          if url
            return anchor.empty? ? url : "#{url}##{Utils::TextUtils.slugify(anchor.lchop('#').lchop('^'))}"
          end
          # Unknown target: fall back to a relative slug. This keeps behavior
          # backwards-compatible for vaults that link to pages outside the
          # import scope, and the user can fix up by hand.
          slug = Utils::TextUtils.slugify(name)
          anchor.empty? ? slug : "#{slug}##{Utils::TextUtils.slugify(anchor.lchop('#').lchop('^'))}"
        end

        private def lookup_suffix(link_map : LinkTargets, key : String) : String?
          suffix = "/#{key}"
          link_map.by_path.find { |path, _| path.ends_with?(suffix) }.try(&.[1])
        end

        private def import_file(
          file_path : String,
          base_path : String,
          output_dir : String,
          include_drafts : Bool,
          verbose : Bool,
          force : Bool,
          link_map : LinkTargets,
          content_cache : Hash(String, String) = {} of String => String,
        ) : Symbol
          raw = content_cache.delete(file_path) || read_text(file_path)
          frontmatter_yaml, body = split_yaml_frontmatter(raw)
          body = strip_comments(body)

          fields = Hash(String, FieldValue).new
          tags = [] of String

          if frontmatter_yaml
            if yaml = YAML.parse(frontmatter_yaml).as_h?
              if (title = yaml["title"]?) && (title_text = yaml_title(title))
                fields["title"] = title_text
              end

              if date_val = yaml["date"]?
                assign_date_field(fields, "date", date_val)
              end

              if created = yaml["created"]?
                unless fields.has_key?("date")
                  assign_date_field(fields, "date", created)
                end
              end

              # Tags from frontmatter
              if tags_val = yaml["tags"]?
                case tags_val.raw
                when Array
                  flatten_yaml_strings(tags_val).each { |t| tags << t }
                when String
                  tags_val.as_s.split(/[\s,]+/).each { |t| tags << t.strip unless t.strip.empty? }
                end
              end

              if desc = yaml["description"]?
                fields["description"] = yaml_string(desc)
              end

              if unpublished?(yaml)
                return :skipped unless include_drafts
                fields["draft"] = true
              end

              # Aliases
              if aliases_val = yaml["aliases"]?
                aliases = [] of String
                case aliases_val.raw
                when Array
                  flatten_yaml_strings(aliases_val).each { |a| aliases << a }
                when String
                  aliases << aliases_val.as_s
                end
                fields["aliases"] = aliases unless aliases.empty?
              end
            end
          end

          # Extract inline tags from body (#tag)
          inline_tags = extract_inline_tags(body)
          tags = (tags + inline_tags).uniq

          fields["tags"] = tags unless tags.empty?

          # Title from frontmatter or filename
          unless fields.has_key?("title")
            fields["title"] = File.basename(file_path, File.extname(file_path))
          end

          # Date from file modification time if not in frontmatter
          unless fields.has_key?("date")
            if info = File.info?(file_path)
              fields["date"] = format_date(info.modification_time)
            end
          end

          # Convert Obsidian-specific syntax
          note_dir = File.dirname(file_path.sub(base_path, "").lstrip('/'))
          body = convert_obsidian_syntax(body, link_map, note_dir)

          # Determine section from vault folder structure
          section, _ = section_from_path(file_path, base_path, "posts")
          section = section.split('/').reject(&.empty?).map { |s| Utils::TextUtils.slugify(s) }.join('/')

          slug = file_slug(fields["title"].as?(String) || File.basename(file_path, File.extname(file_path)))

          frontmatter = generate_frontmatter(fields)
          body = strip_redundant_title_h1(body, fields["title"]?.as?(String))
          written = write_content_file(output_dir, section, slug, frontmatter, body.strip, verbose, force)
          written ? :imported : :skipped
        end

        # `draft: true`, or `publish: false`, which keeps a note off Obsidian
        # Publish. A text property may spell the value as a string.
        private def unpublished?(yaml : Hash(YAML::Any, YAML::Any)) : Bool
          return true if yaml["draft"]?.try(&.raw) == true
          publish = yaml["publish"]?.try(&.raw)
          publish == false || (publish.is_a?(String) && publish.strip.downcase.in?("false", "no", "off"))
        end

        # Recursively flatten a YAML array value into a flat list of strings.
        # Obsidian users write nested arrays for tags (e.g. `tags: [[a, b]]`)
        # and the naive per-element `t.raw.to_s` on an Array element yielded
        # a JSON-literal tag like `["a", "b"]`. Skips nested hashes since
        # they don't map to a scalar tag — the caller can warn separately
        # if needed.
        private def flatten_yaml_strings(value : YAML::Any, depth : Int32 = 0) : Array(String)
          # A self-referencing YAML anchor makes this walk unbounded; see
          # `Utils::Nesting`.
          Utils::Nesting.check!(depth)
          result = [] of String
          case value.raw
          when Array
            value.as_a.each do |item|
              flatten_yaml_strings(item, depth + 1).each { |s| result << s }
            end
          when Hash
            # Nested object: skip silently; tags/aliases don't carry objects.
          else
            s = yaml_string(value)
            result << s unless s.empty?
          end
          result
        end

        # Remove Obsidian comments (`%%hidden%%`, inline or spanning lines).
        # Obsidian never renders them — they hold private notes and TODOs —
        # so importing them verbatim published them on the site. `%%` inside
        # fenced or inline code is literal. A note whose comments don't
        # balance is left untouched rather than guessing where one ends.
        private def strip_comments(body : String) : String
          return body unless body.includes?("%%")
          tracker = Content::Processors::FenceTracker.new
          in_comment = false
          result = String.build do |io|
            body.each_line(chomp: false) do |line|
              # Only text outside comments reaches the fence tracker: a
              # ``` inside a comment would otherwise leave it "in a fence"
              # and publish every comment after it.
              started_in_comment = in_comment
              if !in_comment && tracker.fence_line?(line)
                io << line
                next
              end
              text = line.chomp
              ranges = in_comment ? [] of Range(Int32, Int32) : inline_code_ranges(text)
              had_comment = in_comment
              kept = String.build do |buf|
                from = 0
                search = 0
                while marker = text.byte_index("%%", search)
                  in_code = !in_comment && Utils::TextUtils.covered?(ranges, marker)
                  search = marker + (in_code ? 1 : 2)
                  next if in_code
                  buf << text.byte_slice(from, marker - from) unless in_comment
                  in_comment = !in_comment
                  had_comment = true
                  from = search
                end
                buf << text.byte_slice(from) unless in_comment
              end
              # A line that held nothing but comment disappears entirely.
              next if had_comment && kept.blank?
              # The visible tail of a line that closed a comment is fed now.
              tracker.fence_line?(kept) if started_in_comment
              io << (had_comment ? kept.rstrip : kept) << line.byte_slice(text.bytesize)
            end
          end
          in_comment ? body : result
        end

        # Byte ranges, in order.
        private def inline_code_ranges(line : String) : Array(Range(Int32, Int32))
          ranges = [] of Range(Int32, Int32)
          Utils::CodeSpans.each(line) { |start, _, finish| ranges << (start..(finish - 1)) }
          ranges
        end

        # `inline_code_ranges` plus HTML tag/comment and math spans, merged.
        private def protected_ranges(line : String) : Array(Range(Int32, Int32))
          ranges = inline_code_ranges(line)
          if line.includes?('<')
            code = ranges.dup
            at = 0
            options = line.valid_encoding? ? Regex::MatchOptions::NO_UTF_CHECK : Regex::MatchOptions::None
            while m = HTML_SPAN_PATTERN.match_at_byte_index(line, at, options)
              # A `<!--` in inline code opens no comment.
              if Utils::TextUtils.covered?(code, m.byte_begin(0))
                at = m.byte_begin(0) + 1
              else
                ranges << (m.byte_begin(0)..(m.byte_end(0) - 1))
                at = m.byte_end(0)
              end
            end
          end
          if line.includes?('$')
            line.scan(MATH_SPAN_PATTERN) { |math| ranges << (math.byte_begin(0)..(math.byte_end(0) - 1)) }
          end
          return ranges if ranges.size < 2
          merged = [] of Range(Int32, Int32)
          ranges.sort_by!(&.begin).each do |range|
            last = merged.last?
            if last && range.begin <= last.end
              merged[-1] = last.begin..{last.end, range.end}.max
            else
              merged << range
            end
          end
          merged
        end

        private def extract_inline_tags(body : String) : Array(String)
          tags = [] of String
          return tags unless body.includes?('#')
          # Skip code blocks (and `$$` display math) when extracting tags
          tracker = Content::Processors::FenceTracker.new
          in_math_block = false
          body.each_line do |line|
            if in_math_block
              in_math_block = false if line.strip == "$$"
              next
            elsif tracker.fence_line?(line)
              next
            elsif line.strip == "$$"
              in_math_block = true
              next
            end
            next unless line.includes?('#')
            # Skip headings (all markdown heading levels)
            next if line.matches?(/^\s*\#{1,6}\s/)

            next if line.starts_with?('\t') || line.match(/^ {4,}/)

            ranges = protected_ranges(line)

            line.scan(OBSIDIAN_TAG_PATTERN) do |tag_match|
              next if Utils::TextUtils.covered?(ranges, tag_match.byte_begin(0))
              tag = tag_match[1]
              # Convert nested tags (tag/subtag) to just the leaf
              tags << tag.gsub("/", "-")
            end
          end
          tags.uniq
        end

        private def convert_obsidian_syntax(body : String, link_map : LinkTargets, note_dir : String) : String
          unless body.includes?('#') || body.includes?("[[")
            return body.gsub(/\n{3,}/, "\n\n")
          end

          tracker = Content::Processors::FenceTracker.new
          in_math_block = false
          lines = body.split("\n").map! do |line|
            if in_math_block
              in_math_block = false if line.strip == "$$"
              line
            elsif tracker.fence_line?(line)
              line
            elsif line.strip == "$$"
              in_math_block = true
              line
            else
              # Always advance fence and math state, but ordinary prose
              # needs no code-span scan, substitutions or link lookup.
              next line unless line.includes?('#') || line.includes?("[[")
              if line.starts_with?('\t') || line.match(/^ {4,}/)
                line
              else
                ranges = protected_ranges(line)

                line = line.gsub(EMBED_PATTERN) do |match|
                  if Utils::TextUtils.covered?(ranges, $~.byte_begin(0))
                    match
                  else
                    full_match = $1
                    parts = full_match.split('|', 2)
                    target = parts[0].rstrip('\\').strip
                    alt_or_width = parts.size > 1 ? parts[1].strip : ""

                    if target.matches?(/\.(png|jpg|jpeg|gif|svg|webp|avif)$/i)
                      # `![[img.png|300]]` / `![[img.png|400x200]]` — the
                      # pipe segment on an IMAGE embed is Obsidian's display
                      # size, not an alias. Using it as alt text gave every
                      # sized image a meaningless numeric alt attribute.
                      sized = alt_or_width.matches?(/\A\d+(x\d+)?\z/)
                      alt = (alt_or_width.empty? || sized) ? target : alt_or_width
                      # A space (Obsidian's default `Pasted image …` names) or
                      # a paren ends a bare link destination, so the embed
                      # rendered as literal text; `<…>` keeps it whole.
                      dest = target.matches?(/[\s()]/) ? "<#{target}>" : target
                      "![#{alt}](#{dest})"
                    else
                      display = alt_or_width.empty? ? target : alt_or_width
                      resolved_url = resolve_wikilink(target, link_map, note_dir)
                      "[#{display}](#{resolved_url})"
                    end
                  end
                end

                ranges = protected_ranges(line)

                line = line.gsub(WIKILINK_PATTERN) do |match|
                  if Utils::TextUtils.covered?(ranges, $~.byte_begin(0))
                    match
                  else
                    page = $1
                    display = $~[2]? || page
                    target = resolve_wikilink(page, link_map, note_dir)
                    "[#{display}](#{target})"
                  end
                end

                next line unless line.includes?('#')
                # Headings can contain links and embeds, but their tags stay
                # in the heading text, just as in extract_inline_tags.
                next line if line.matches?(/^\s*\#{1,6}\s/)

                ranges = protected_ranges(line)

                stripped = line.gsub(OBSIDIAN_TAG_PATTERN) do |match|
                  if Utils::TextUtils.covered?(ranges, $~.byte_begin(0))
                    match
                  else
                    ""
                  end
                end
                # Trim only what removing a tag left behind: an unconditional
                # rstrip also ate the two trailing spaces of every Markdown
                # hard line break.
                stripped == line ? line : stripped.rstrip
              end
            end
          end
          result = lines.join("\n")

          # Clean up multiple blank lines
          result.gsub(/\n{3,}/, "\n\n")
        end
      end
    end
  end
end
