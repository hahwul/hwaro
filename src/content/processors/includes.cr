# The text half of the built-in `include_code` / `include_md` shortcodes and
# of `![[note]]` transclusion: path guard, region / line selection, dedent,
# the fenced block and the heading section. The builder (`expand_includes`
# in phases/parse_content.cr) finds the calls and splices what these return
# into the page's Markdown BEFORE shortcodes run, so the included text takes
# the normal pipeline — highlighting, fence options, the copy button,
# render hooks, shortcodes, the TOC and heading ids — as if it were written
# at that spot.

require "html"
require "./fence_tracker"
require "./syntax_highlighter"
require "../../utils/code_spans"
require "../../utils/frontmatter_scanner"
require "../../utils/errors"
require "../../utils/path_utils"
require "../../utils/text_utils"

class Fiber
  # Splices the page expansion running on this fiber has made; see
  # `Includes::MAX_SPLICES` and `Phases::ParseContent#expand_includes`.
  property hwaro_include_splices : Int32 = 0
  property hwaro_include_bytes : Int64 = 0_i64
end

module Hwaro
  module Content
    module Processors
      module Includes
        extend self

        # A bad call: the builder prefixes the page and the call, then raises
        # it as a template error.
        class Error < Exception
        end

        # The build error an include or transclusion failure surfaces as
        # (HWARO_E_TEMPLATE, exit 4). Its own type, so the summary passes can
        # leave the report to the body render instead of repeating it.
        class IncludeError < Hwaro::HwaroError
          def initialize(message : String)
            super(Hwaro::Errors::HWARO_E_TEMPLATE, message)
          end
        end

        # The file does not exist (yet). Unlike a refusal, the caller still
        # tracks the path, so creating the file re-renders the page.
        class MissingFile < Error
        end

        MAX_DEPTH = 8
        # Splices (includes + transclusions) one page may expand in total.
        # MAX_DEPTH bounds the chain, not the fan-out: ten includes per file,
        # eight deep, is 10^8 splices from nine tiny files — a build that
        # never finishes. Far above what any real page includes.
        MAX_SPLICES = 10_000
        # Bytes one page may bring in that way: 2,500 copies of a 42 KB file
        # made a 135 MB page and took over a gigabyte.
        MAX_SPLICE_BYTES = 20_000_000

        # `#region name` / `#endregion name` after any comment leader (`//`,
        # `#`, `--`, `<!--`, `/*`, `;`). A name is a word run that may hold
        # `.` and inner `-`, so `<!-- #region brew-->` still reads `brew`.
        CODE_REGION_RE = /\A[ \t]*(?:\/\/+|\/\*+|<!--|--|;+|#)?[ \t]*#(end)?region\b[ \t]*([\w.]+(?:-[\w.]+)*)?/
        # Markdown only takes the HTML-comment form: any other leader is text
        # (or code inside a fence) in a Markdown file.
        MD_REGION_RE = /\A[ \t]*<!--[ \t]*#(end)?region\b[ \t]*([\w.]+(?:-[\w.]+)*)?[ \t]*-->[ \t]*\r?\n?\z/
        LINES_RE     = /\A[ \t]*(\d+)(?:[ \t]*-[ \t]*(\d+))?[ \t]*\z/
        SETEXT_RE    = /\A {0,3}(=+|-+)[ \t]*\r?\n?\z/
        REF_DEF_RE   = /\A {0,3}\[(?!\^)[^\]]+\]:/
        THEMATIC_RE  = /\A {0,3}(?:(?:\*[ \t]*){3,}|(?:_[ \t]*){3,}|(?:-[ \t]*){3,})\r?\n?\z/
        # Linear in a whitespace run (a lazy `(.*?)` before a backtracking
        # closing-sequence tail was quadratic and hit the match limit). The
        # text still ends at the first point the rest is a closing sequence;
        # that point always follows a non-blank character (a blank before it
        # would close too), so the text grows one blank run plus one
        # character at a time, and the tail commits (possessive) since each
        # of its runs has one possible length.
        ATX_RE = /\A {0,3}(\#{1,6})(?:[ \t]+((?:[ \t]*+[^ \t\n])*?))?(?:[ \t]++#++)?+[ \t]*+\r?\n?\z/

        # The fence-option keys `include_code` passes through, in the order
        # they are written (`title` is the alias `FenceOptions` reads as `name`).
        FENCE_OPTION_KEYS = %w[title name hl_lines hide_lines linenos linenostart copy]

        # `path` as a project-relative path, or an Error for an absolute path
        # or one that climbs out (`..`). Lexical only: `read` re-checks the
        # real path, so a symlink cannot reach outside either. The decoded
        # segments only decide the refusal (`%2e%2e` climbs too); the path
        # read is the literal one, so `a%20b.txt` names that file.
        def relative_path(path : String) : String
          raise Error.new("path is empty") if path.strip.empty?
          # NUL first: `absolute?` builds a `Path`, which raises on one.
          raise Error.new("path contains a NUL byte: #{path.inspect}") if path.includes?('\0')
          raise Error.new("absolute paths are refused: #{path}") if Utils::PathUtils.absolute?(path)
          literal = path.split('/').reject { |segment| segment.empty? || segment == "." }
          _, refused = Utils::PathUtils.split_safe_segments(literal.join('/'))
          raise Error.new("path escapes the project root: #{path}") if refused || literal.empty?
          literal.join('/')
        end

        # The bytes of the project file `relative` (see `clean`). Refused when its path —
        # as written, and with symlinks resolved — leaves the project root or
        # lands in `.hwaro/` or the build output: reading the output would be
        # a rebuild loop.
        def read(relative : String, output_dir : String?) : String
          root = File.realpath(Dir.current)
          refuse_output(File.join(root, relative), relative, root, output_dir)
          real = begin
            File.realpath(File.join(root, relative))
          rescue File::Error
            raise MissingFile.new("file not found: #{relative}")
          end
          unless Utils::PathUtils.within?(real, root)
            raise Error.new("#{relative} resolves outside the project root and is refused")
          end
          refuse_output(real, relative, root, output_dir)
          raise Error.new("not a file: #{relative}") unless File.info(real).file?
          File.read(real)
        rescue ex : File::Error | IO::Error
          raise Error.new("cannot read #{relative}: #{ex.message}")
        end

        private def refuse_output(path : String, relative : String, root : String, output_dir : String?) : Nil
          if Utils::PathUtils.within?(path, File.join(root, ".hwaro")) ||
             (output_dir && Utils::PathUtils.within?(path, File.expand_path(output_dir, root)))
            raise Error.new("#{relative} is inside the build output and is refused")
          end
          # Version-control metadata is never site content and can hold
          # credentials; content must not be able to publish it. Checked on
          # the lexical and the resolved path, case-folded for APFS/NTFS.
          if rel = Utils::PathUtils.relative_path(path, root)
            segments = rel.split(/[\/\\]/).map(&.downcase)
            {".git", ".hwaro"}.each do |dir|
              raise Error.new("#{relative} is inside #{dir}/ and is refused") if segments.includes?(dir)
            end
            if segments.any? { |s| Utils::PathUtils.dotenv_name?(s) }
              raise Error.new("#{relative} is a dotenv file and is refused")
            end
          end
        end

        # Invalid UTF-8 scrubbed, a BOM dropped, and NUL replaced the way
        # CommonMark does: the shortcode and Markdown passes use NUL-delimited
        # tokens, and a NUL in source would forge one.
        def clean(text : String) : String
          text = text.scrub.lchop('\u{FEFF}')
          text.includes?('\0') ? text.gsub('\0', '\u{FFFD}') : text
        end

        def strip_front_matter(text : String) : String
          Utils::FrontmatterScanner.strip_frontmatter(text)
        end

        # The lines between `#region name` and its `#endregion`, with every
        # marker inside dropped. A bare `#endregion` closes the innermost open
        # region.
        def region(text : String, name : String, markdown : Bool) : String
          re = markdown ? MD_REGION_RE : CODE_REGION_RE
          tracker = FenceTracker.new(raw_html_code: false) if markdown
          inside = false
          open = [] of String
          String.build do |io|
            text.each_line(chomp: false) do |line|
              # An example of a region marker inside a Markdown code fence
              # is literal content, whether it appears before or inside the
              # selected region.
              if tracker.try(&.fence_line?(line))
                io << line if inside
                next
              end
              if m = re.match(line)
                marker = m[2]? || ""
                if !inside
                  inside = true if m[1]?.nil? && marker == name
                elsif m[1]?.nil?
                  open << marker
                elsif !open.empty?
                  open.pop?
                elsif marker == name || marker.empty?
                  return io.to_s
                end
                next
              end
              io << line if inside
            end
            raise Error.new(inside ? "region '#{name}' is never closed" : "region '#{name}' not found")
          end
        end

        # Lines `spec` ("a-b" or "a", 1-based, inclusive) of `text`.
        def lines(text : String, spec : String) : String
          m = LINES_RE.match(spec)
          raise Error.new("lines=\"#{spec}\" is not a range like \"2-8\"") unless m
          first = m[1].to_i? || 0
          last = m[2]?.try(&.to_i?) || (m[2]? ? 0 : first)
          line = pos = start = 0
          while pos < text.bytesize
            line += 1
            start = pos if line == first
            pos = text.byte_index('\n', pos).try { |lf| lf + 1 } || text.bytesize
            return text.byte_slice(start...pos) if line == last && first >= 1 && last >= first
          end
          raise Error.new("lines=\"#{spec}\" is out of range (#{line} #{line == 1 ? "line" : "lines"})")
        end

        # `text` without the leading whitespace every non-blank line shares.
        def dedent(text : String) : String
          prefix : String? = nil
          text.each_line(chomp: false) do |line|
            next if line.blank?
            count = 0
            while line.byte_at?(count).in?(' '.ord, '\t'.ord)
              count += 1
            end
            return text if count == 0
            lead = line.byte_slice(0, count)
            prefix = prefix.nil? ? lead : common_prefix(prefix, lead)
            break if prefix.empty?
          end
          return text if prefix.nil? || prefix.empty?
          String.build(text.bytesize) do |io|
            text.each_line(chomp: false) do |line|
              if line.blank?
                io << line.lstrip(" \t")
              else
                io.write(line.to_slice[prefix.bytesize..])
              end
            end
          end
        end

        private def common_prefix(a : String, b : String) : String
          n = 0
          while n < a.size && n < b.size && a[n] == b[n]
            n += 1
          end
          a[0, n]
        end

        # The highlighter's lexer for `path`: the whole-name entry in
        # Tartrazine's filename table (`Makefile`, `CMakeLists.txt`), else its
        # `*.ext` entry, else the first glob matching the base name
        # (`Dockerfile.dev`). The table's names are lowercase, so the base
        # name is matched lowercased. "" when nothing matches.
        def language_for(path : String) : String
          base = File.basename(path)
          low = base.downcase
          # `[highlight] lexers_dir` grammars win, as they do by name.
          if custom = Tartrazine.hwaro_custom_language_for(low)
            return custom
          end
          if names = Tartrazine::LEXERS_BY_FILENAME[low]?
            return names.first
          end
          ext = File.extname(base)
          unless ext.empty?
            if names = Tartrazine::LEXERS_BY_FILENAME["*#{ext}"]? || Tartrazine::LEXERS_BY_FILENAME["*#{ext.downcase}"]?
              return names.first
            end
          end
          Tartrazine::LEXERS_BY_FILENAME.each do |glob, lexers|
            return lexers.first if File.match?(glob, low)
          end
          ""
        end

        # Tartrazine lexer names highlight.js knows under another name. Client
        # mode puts the lexer in the fence's class; server mode needs it as is.
        HLJS_NAMES = {
          "react" => "jsx", "mysql" => "sql", "cassandra_cql" => "sql", "protocol_buffer" => "protobuf",
          "txtpb" => "protobuf", "c#" => "csharp", "c++" => "cpp", "batchfile" => "dos",
          "bash_session" => "shell", "viml" => "vim", "vb_net" => "vbnet", "common_lisp" => "lisp",
          "emacslisp" => "lisp", "systemverilog" => "verilog", "objectpascal" => "delphi",
          "nginx_configuration_file" => "nginx", "apacheconf" => "apache", "standard_ml" => "sml",
          "docker" => "dockerfile",
        }

        # The highlight.js language for a Tartrazine lexer name.
        def hljs_language(lexer : String) : String
          HLJS_NAMES[lexer]? || lexer
        end

        # A fenced code block of `code`, longer than any backtick run inside
        # it. `options` are fence options (`title`, `hl_lines`, …); a value
        # loses the characters the fence-option grammar cannot hold.
        def fenced(code : String, lang : String, options : Hash(String, String)) : String
          code += "\n" unless code.empty? || code.ends_with?('\n')
          longest = 0
          code.scan(/`+/) { |m| longest = m[0].size if m[0].size > longest }
          fence = "`" * Math.max(3, longest + 1)
          info = lang.gsub(/[\s`{}]/, "")
          pairs = FENCE_OPTION_KEYS.compact_map do |key|
            value = options[key]?.try(&.gsub(/["{}`\r\n]/, ""))
            %(#{key}="#{value}") if value && !value.empty?
          end
          info += "#{info.empty? ? "" : " "}{#{pairs.join(", ")}}" unless pairs.empty?
          "#{fence}#{info}\n#{code}#{fence}\n"
        end

        # The section of `markdown` under the heading (ATX or setext) whose
        # slug matches `heading`'s, through the line before the next heading
        # of the same or a higher level. A heading is matched by the text it
        # renders (link and image syntax, tags and entities reduced to what
        # the reader sees), the id the build gives it. Headings inside code
        # fences do not count.
        def heading_section(markdown : String, heading : String) : String?
          want = Utils::TextUtils.slugify(heading)
          first = nil
          level = 0
          each_section_heading(markdown) do |index, depth, text|
            if start = first
              return markdown.byte_slice(start...index) if depth <= level
            elsif Utils::TextUtils.slugify(text) == want
              first = index
              level = depth
            end
          end
          first.try { |start| markdown.byte_slice(start) }
        end

        # The custom id (`## Setup {#install}`, `{#install .cls}`) of every
        # ATX heading of `markdown`, by the slug `heading_section` matches a
        # heading on (look one up with `slugify(heading)`). The first heading
        # with a slug wins; its id is nil when it has none (its id is then
        # the slug).
        def heading_ids(markdown : String) : Hash(String, String?)
          ids = {} of String => String?
          tracker = FenceTracker.new
          markdown.each_line(chomp: false) do |line|
            next if tracker.fence_line?(line)
            next unless m = ATX_RE.match(line)
            text = m[2]? || ""
            stripped = strip_attribute_block(text)
            # An escaped `\{#id}` is heading text, not an id.
            id = stripped == text ? nil : text[/\{\#([\w][\w:-]*)(?:[ \t][^{}]*)?\}\z/, 1]?
            ids.put_if_absent(Utils::TextUtils.slugify(visible_text(stripped)), id)
          end
          ids
        end

        # Byte offset, level and visible text of each heading outside code.
        private def each_section_heading(markdown : String, & : Int32, Int32, String ->) : Nil
          tracker = FenceTracker.new
          para = nil.as(Int32?) # first line of the paragraph being read
          skip = false          # inside a list item, quote or HTML block: no setext heading
          offset = 0
          markdown.each_line(chomp: false) do |line|
            i = offset
            offset += line.bytesize
            if tracker.fence_line?(line)
              para, skip = nil, false
            elsif m = ATX_RE.match(line)
              text = strip_attribute_block(m[2]? || "")
              yield i, m[1].size, visible_text(text)
              para, skip = nil, false
            elsif line.blank?
              para, skip = nil, false
            elsif (start = para) && (u = SETEXT_RE.match(line))
              text = markdown.byte_slice(start...i).each_line(chomp: false).join(' ', &.strip)
              yield start, (u[1].starts_with?('=') ? 1 : 2), visible_text(text)
              para = nil
            elsif para && line.includes?('|') && TableParser.separator_row?(line)
              para, skip = nil, true # a table: its rows are not a heading's text
            elsif para.nil? && REF_DEF_RE.matches?(line)
              next # a reference definition is no paragraph: a `---` after it is a rule
            elsif tracker.html_block_line? || tracker.list_item_line? || line.lstrip(' ').starts_with?('>')
              para, skip = nil, true
            elsif THEMATIC_RE.matches?(line)
              para = nil
            elsif !skip
              para ||= i
            end
          end
        end

        # A heading's source as the reader sees it: images and links reduced
        # to their text, tags dropped, entities decoded.
        # A heading's text without its trailing `{#id .class}` block. An
        # escaped `\{…}` stays: the renderer keeps it as literal text.
        private def strip_attribute_block(text : String) : String
          return text unless m = text.match(/[ \t]*(\{[^{}]*\})\z/)
          return text if MarkdownExtensions.escaped_brace?(text, m.byte_begin(1))
          text.byte_slice(0, m.byte_begin(0))
        end

        private def visible_text(source : String) : String
          # Code spans are text as written, so they are set aside first.
          codes = [] of String
          text = Utils::CodeSpans.gsub(source) do |span, ticks|
            codes << span.byte_slice(ticks, span.bytesize - 2 * ticks).strip
            "\u{E000}#{codes.size - 1}\u{E001}"
          end
          text = text.gsub(/!\[([^\]]*)\]\([^)]*\)/, "\\1")
            .gsub(/\[([^\]]+)\](?:\([^)]*\)|\[[^\]]*\])/, "\\1")
            .gsub(/<(?:([A-Za-z][A-Za-z0-9+.-]*:[^\s<>]*)|\/?[A-Za-z][^<>]*)>/) { $1? || "" }
          HTML.unescape(text).gsub(/\x{E000}(\d{1,9})\x{E001}/) { codes[$1.to_i]? || $0 }
        end
      end
    end
  end
end
