# Built-in asset pipeline for CSS/JS bundling, minification, and fingerprinting
#
# Processes static CSS/JS files into optimized bundles with content-hash
# based filenames for cache busting.

require "digest/sha256"
require "file_utils"
require "../utils/css_minifier"
require "../utils/file_safe"
require "../utils/js_minifier"
require "../utils/logger"
require "../utils/output_guard"
require "../utils/path_utils"
require "../utils/text_utils"
require "../models/config"
require "./sass_compiler"

module Hwaro
  module Assets
    class Pipeline
      private record BundleOutput, name : String, path : String, url : String, contents : String

      # Manifest mapping original names to fingerprinted output paths
      # e.g. "main.css" => "/assets/main.a1b2c3d4.css"
      getter manifest : Hash(String, String)

      # Output files this run actually wrote, as filesystem paths under the
      # build output directory. The caller (AssetHooks) claims them so a
      # `--cache` build — which never wipes the output directory — can drop
      # the previous fingerprinted bundle instead of accumulating one file
      # per edit in `public/assets/` forever.
      getter written_paths : Array(String)

      # `sass_enabled` mirrors `[sass].enabled`: `.scss` bundle entries
      # compile through the built-in compiler only when the feature is on;
      # otherwise they concatenate verbatim (pre-Sass behavior, and the
      # escape hatch for sources outside the supported subset).
      def initialize(@config : Models::AssetsConfig, @sass_enabled : Bool = false,
                     @on_sass_import : Sass::Importer::Observer? = nil)
        @manifest = {} of String => String
        @written_paths = [] of String
      end

      # Probe sources only when a bundle's configured path suggests an
      # output conflict. The result uses the actual output name, including
      # any fingerprint, and omits bundles whose inputs are unavailable.
      def outputs_needing_validation(output_dir : String, &blocked : String -> Bool) : Array(String)
        assets_output = File.join(output_dir, @config.output_dir)
        return [] of String unless @config.enabled && Utils::OutputGuard.within_output_dir?(assets_output, output_dir)

        @config.bundles.compact_map do |bundle|
          candidate = File.join(assets_output, bundle.name)
          next unless Utils::OutputGuard.within_output_dir?(candidate, assets_output) && blocked.call(candidate)
          build_bundle(bundle, assets_output).try(&.path)
        end
      end

      def process(output_dir : String, *, before_publish : Proc(Array(String), Nil)? = nil)
        return unless @config.enabled

        assets_output = File.join(output_dir, @config.output_dir)
        # `[assets] output_dir` is joined onto the build output directory and,
        # unchanged, becomes the manifest URL every page links. A traversing
        # value ("../../oops") published the fingerprinted bundles above the
        # site root — public/ ended up with no CSS at all and every page linked
        # a 404. The source side is already validated in process_bundle; this is
        # the missing check on the destination side.
        unless Utils::OutputGuard.within_output_dir?(assets_output, output_dir)
          Logger.warn "Asset pipeline: output_dir '#{@config.output_dir}' escapes the output directory; skipping asset processing."
          return
        end
        # The directory is created by `process_bundle` when a bundle actually
        # has bytes to write. Creating it up front left an empty `assets/`
        # in the output of every build that produced no bundle (all sources
        # missing, or `bundles` empty) — a stray directory a cold build ships
        # and a `--cache` build, which prunes emptied directories, does not.
        defer_publish = stage_sass_bundles?(assets_output)
        staged = [] of BundleOutput
        @config.bundles.each do |bundle|
          next unless built = build_bundle(bundle, assets_output)

          if defer_publish
            staged << built
          else
            before_publish.try(&.call([built.path]))
            publish_bundle(built)
          end
        end
        before_publish.try(&.call(staged.map(&.path))) unless staged.empty?
        staged.each { |built| publish_bundle(built) }
      end

      # A later Sass error must leave the previous bundles on disk. Preserve
      # sequential publication when a bundle can read another's output.
      private def stage_sass_bundles?(assets_output : String) : Bool
        return false unless @sass_enabled && @config.bundles.any?(&.files.any?(&.ends_with?(".scss")))
        # A bundle named *.scss can also be read through a Sass import.
        return false if @config.bundles.any?(&.name.ends_with?(".scss"))

        source_dir = File.expand_path(@config.source_dir)
        source_root = Utils::PathUtils.resolved_real_path(source_dir)
        assets_root = Utils::PathUtils.resolved_real_path(File.expand_path(assets_output))
        return false if Utils::PathUtils.within?(source_root, assets_root)
        return true unless Utils::PathUtils.within?(assets_root, source_root)

        @config.bundles.none? do |bundle|
          bundle.files.any? do |file|
            source = File.expand_path(File.join(source_dir, file))
            Utils::PathUtils.within?(Utils::PathUtils.resolved_real_path(source), assets_root)
          end
        end
      end

      private def build_bundle(bundle : Models::AssetBundleConfig, assets_output : String) : BundleOutput?
        separator = bundle_separator(bundle.name)
        css_bundle = File.extname(bundle.name).downcase == ".css"
        sass_css_bundle = css_bundle && @sass_enabled && bundle.files.any?(&.ends_with?(".scss"))
        # Output-root-relative directory the bundle is published in
        # ("assets", or "assets/vendor" for a "vendor/x.css" bundle name).
        bundle_dir = Path.posix(@config.output_dir, File.dirname(bundle.name)).normalize.to_s
        source_dir_real = File.expand_path(@config.source_dir)
        # Configured source directories outside the project are trusted, but
        # an in-project directory symlink must not turn into an outside read.
        source_dir_in_project = Utils::PathUtils.within?(source_dir_real, File.expand_path(Dir.current))
        # Read and concatenate source files
        explicit_charset = false
        contents = String.build do |io|
          wrote_any = false
          bundle.files.each do |file|
            # Validate source path stays within source_dir
            source = File.join(@config.source_dir, file)
            source_real = File.expand_path(source)
            unless Utils::PathUtils.within?(source_real, source_dir_real)
              Logger.warn "Asset pipeline: source file outside source directory: #{file}"
              next
            end
            unless File.exists?(source)
              Logger.warn "Asset pipeline: source file not found: #{source}"
              next
            end
            # Symlink targets outside the configured source_dir must not be
            # read into a published bundle. Bound against source_dir (not
            # Dir.current) so mktmpdir-based tests and custom source roots
            # still work while still rejecting /etc-style escapes.
            unless Utils::PathUtils.resolves_within?(source, source_dir_real)
              Logger.warn "Asset pipeline: source outside source directory (symlink?): #{file}"
              next
            end
            if source_dir_in_project && !Utils::PathUtils.publishable_project_source?(source, Dir.current)
              Logger.warn "Asset pipeline: source leaves the project or has a protected target: #{file}"
              next
            end
            content = Utils::TextUtils.strip_bom(File.read(source))
            # Sass and CSS processing use PCRE2, which rejects the whole
            # subject over one legacy (Latin-1) byte. Keep bundles UTF-8.
            unless content.valid_encoding?
              Logger.warn "Asset pipeline: '#{file}' is not valid UTF-8; invalid bytes were replaced with U+FFFD. Re-save it as UTF-8."
              content = content.scrub
            end
            # `.scss` bundle entries compile before concatenation when the
            # built-in Sass feature is on; verbatim otherwise.
            if @sass_enabled && file.ends_with?(".scss")
              content = SassCompiler.compile_source(content, source, @on_sass_import)
            end
            if sass_css_bundle
              # A charset applies only at the beginning of the combined
              # stylesheet. Keep a single declaration for the UTF-8 bytes.
              if charset = content.match(/\A@charset "[^"\r\n\f]*";(?:\r\n?|\n)?/)
                explicit_charset = true
                content = content.lchop(charset[0])
              end
              next if content.empty?
            end
            content = rebase_css_urls(content, file, bundle_dir) if css_bundle && publishes_source_dir?
            # `@import` is only honoured before every other rule, so one in a
            # later entry is dropped by the browser once concatenated.
            if css_bundle && wrote_any && css_import?(content)
              Logger.warn "Asset pipeline: '#{file}' has an @import that browsers ignore after the earlier files of bundle '#{bundle.name}'; move it to the first file."
            end
            io << separator if wrote_any
            io << content
            wrote_any = true
          end
        end

        if contents.empty?
          Logger.warn "Asset pipeline: bundle '#{bundle.name}' produced empty output"
          return
        end

        if sass_css_bundle && (explicit_charset || !contents.ascii_only?)
          contents = "#{Sass::Css::Serializer::UTF8_CHARSET}\n" + contents
        end

        # A `.scss`-named bundle would publish with a non-CSS extension and
        # skip the extension-keyed minifier — almost certainly a mistake.
        if bundle.name.ends_with?(".scss")
          Logger.warn "Asset pipeline: bundle '#{bundle.name}' keeps the .scss extension in output — name the bundle '#{bundle.name.sub(/\.scss\z/, ".css")}' to serve it as CSS."
        end

        # Minify if enabled
        if @config.minify
          contents = minify(contents, bundle.name)
        end

        # Determine output filename (with or without fingerprint)
        output_name = if @config.fingerprint
                        fingerprint(bundle.name, contents)
                      else
                        bundle.name
                      end

        output_path = File.join(assets_output, output_name)
        # A bundle `name` may legitimately carry a subdirectory ("vendor/x.css"),
        # so it is joined rather than basenamed — which means it can also carry
        # "..". Bound it to the asset output directory before writing.
        unless Utils::OutputGuard.within_output_dir?(output_path, assets_output)
          Logger.warn "Asset pipeline: bundle '#{bundle.name}' resolves outside the asset output directory; skipping."
          return
        end
        manifest_path = "/" + File.join(@config.output_dir, output_name)
        BundleOutput.new(bundle.name, output_path, manifest_path, contents)
      end

      private def publish_bundle(bundle : BundleOutput) : Nil
        Hwaro::Utils::FileSafe.mkdir_p(File.dirname(bundle.path))
        Hwaro::Utils::FileSafe.atomic_write_through_links(bundle.path, bundle.contents)
        @written_paths << bundle.path
        @manifest[bundle.name] = bundle.url
        Logger.debug "  Asset: #{bundle.name} → #{bundle.url} (#{bundle.contents.bytesize} bytes)"
      end

      # `static/` is copied to the output root verbatim, so a file beside a
      # stylesheet in `source_dir = "static"` is published beside that
      # stylesheet's own copy. Any other source_dir is not published, and
      # its relative URLs have no published target to rebase onto.
      private def publishes_source_dir? : Bool
        File.expand_path(@config.source_dir) == File.expand_path("static")
      end

      CSS_ESCAPE = /\\(?:([0-9a-fA-F]{1,6})(?:\r\n|[ \t\r\n\f])?|\r\n|[\r\n\f]|(.))/

      # Relative stylesheet references resolve from the bundle directory
      # after publication. Rebase only references whose targets exist beside
      # the source, leaving URLs already written for the output location alone.
      private def rebase_css_urls(css : String, file : String, bundle_dir : String) : String
        source_dir = File.dirname(file)
        return css if source_dir == bundle_dir
        bytes = css.to_slice
        n = bytes.size
        # Most sheets have no references to rewrite. Allocate the copy
        # only when the first local reference actually changes.
        io : String::Builder? = nil
        i = 0
        copied = 0
        # At the start of an import or image candidate, a CSS string is
        # a URL. Strings in image-set type() descriptors and nested
        # function arguments keep their ordinary meaning.
        reference_start = -1
        depth = 0
        image_set_depths = [] of Int32
        url_end = Utils::CssMinifier.url_end(bytes)
        while i < n
          b = bytes[i]
          if css_import_at?(bytes, i)
            i = reference_start = skip_css_trivia(css, i + 7)
          elsif css_quote?(b)
            start = i
            i, closed = css_string_end(bytes, start, n)
            if start == reference_start && closed &&
               (ref = rebase_css_reference(String.new(bytes[start + 1, i - start - 2]), b, source_dir, bundle_dir))
              io ||= String::Builder.new(n)
              io.write(bytes[copied, start - copied])
              io << ref
              copied = i
            end
          elsif b == '/'.ord && bytes[i + 1]? == '*'.ord
            i = css_comment_end(css, i)
          elsif b == '\\'.ord
            i += 2
          elsif (b == 'u'.ord || b == 'U'.ord) && (url = Utils::CssMinifier.read_url(bytes, i, url_end))
            if ref = rebase_css_reference(url.value, url.quote, source_dir, bundle_dir)
              io ||= String::Builder.new(n)
              io.write(bytes[copied, i - copied])
              io << "url(" << ref << ')'
              copied = url.stop
            end
            i = url.stop
          elsif b == '('.ord
            depth += 1
            if css_image_set_open?(bytes, i)
              image_set_depths << depth
              reference_start = skip_css_trivia(css, i + 1)
            end
            i += 1
          elsif b == ')'.ord
            image_set_depths.pop if image_set_depths.last? == depth
            depth -= 1 if depth > 0
            i += 1
          elsif b == ','.ord && image_set_depths.last? == depth
            reference_start = skip_css_trivia(css, i + 1)
            i += 1
          else
            i += 1
          end
        end
        return css unless io
        io.write(bytes[copied, n - copied])
        io.to_s
      end

      private def css_image_set_open?(bytes : Bytes, i : Int32) : Bool
        {"image-set", "-webkit-image-set"}.any? do |name|
          start = i - name.bytesize
          start >= 0 && (start == 0 || !css_ident_byte?(bytes[start - 1])) &&
            String.new(bytes[start, name.bytesize]).compare(name, case_insensitive: true) == 0
        end
      end

      # Preserve the spelling of ordinary URLs. A CSS escape is decoded before
      # path resolution, and the result is serialized in a quoted CSS string
      # so spaces, parentheses and quotes still belong to the URL.
      private def rebase_css_reference(raw_url : String, quote : UInt8, source_dir : String, bundle_dir : String) : String?
        unescaped = decode_css_escapes(raw_url)
        url = unescaped.strip(" \t\r\n\f")
        return if url.empty? || url.starts_with?('/') || url.starts_with?('#') ||
                  url.includes?("://") || url.matches?(/\A[a-z][a-z0-9+.-]*:/i)
        path_part = Utils::TextUtils.without_query_or_fragment(url)
        suffix = url.byte_slice(path_part.bytesize)
        # Decode percent escapes only for the existence check. Encoded dots
        # or slashes can change the segment structure, so keep those as-is.
        return if path_part.includes?('\0') || path_part.matches?(/%2[EeFf]/)
        target = Path.posix(source_dir, path_part).normalize
        return if Utils::PathUtils.escapes_parent?(target.to_s)
        decoded = URI.decode(target.to_s)
        return if decoded.includes?('\0') || !File.file?(File.join(@config.source_dir, decoded))
        rebased = target.relative_to(Path.posix(bundle_dir)).to_s + suffix
        if raw_url != unescaped
          "\"" + rebased.gsub(/["\\\r\n\f]/) { |c| "\\#{c[0].ord.to_s(16)} " } + "\""
        elsif quote == 0
          rebased
        else
          "#{quote.unsafe_chr}#{rebased}#{quote.unsafe_chr}"
        end
      end

      private def decode_css_escapes(url : String) : String
        return url unless url.includes?('\\')
        url.gsub(CSS_ESCAPE) do |_, match|
          if hex = match[1]?
            codepoint = hex.to_i(16)
            (codepoint == 0 || codepoint > 0x10ffff || codepoint.in?(0xd800..0xdfff) ? '\u{fffd}' : codepoint.chr).to_s
          else
            match[2]? || ""
          end
        end
      end

      private def css_quote?(b : UInt8) : Bool
        b == '"'.ord || b == '\''.ord
      end

      private def css_comment_end(css : String, start : Int32) : Int32
        close = css.byte_index("*/", start + 2)
        close ? close + 2 : css.bytesize
      end

      private def skip_css_trivia(css : String, i : Int32) : Int32
        bytes = css.to_slice
        while b = bytes[i]?
          if b.unsafe_chr.in?(' ', '\t', '\r', '\n', '\f')
            i += 1
          elsif b == '/'.ord && bytes[i + 1]? == '*'.ord
            i = css_comment_end(css, i)
          else
            break
          end
        end
        i
      end

      # A string ends at its closing quote, an unescaped newline, or EOF.
      private def css_string_end(bytes : Bytes, start : Int32, n : Int32) : {Int32, Bool}
        quote = bytes[start]
        i = start + 1
        while i < n
          c = bytes[i]
          return {i + 1, true} if c == quote
          return {i, false} if c.in?('\r'.ord, '\n'.ord, '\f'.ord)
          if c == '\\'.ord
            i += bytes[i + 1]? == '\r'.ord && bytes[i + 2]? == '\n'.ord ? 3 : 2
          else
            i += 1
          end
        end
        {n, false}
      end

      private def css_import_at?(bytes : Bytes, i : Int32) : Bool
        bytes[i] == '@'.ord && i + 7 <= bytes.size &&
          String.new(bytes[i + 1, 6]).compare("import", case_insensitive: true) == 0 &&
          (i + 7 == bytes.size || !css_ident_byte?(bytes[i + 7]))
      end

      # True when a stylesheet holds an @import rule outside strings and comments.
      private def css_import?(css : String) : Bool
        bytes = css.to_slice
        return false unless bytes.index('@'.ord.to_u8)
        n = bytes.size
        i = 0
        while i < n
          b = bytes[i]
          if css_quote?(b)
            i, _ = css_string_end(bytes, i, n)
          elsif b == '/'.ord && bytes[i + 1]? == '*'.ord
            i = css_comment_end(css, i)
          elsif b == '\\'.ord
            i += 2
          elsif css_import_at?(bytes, i)
            return true
          else
            i += 1
          end
        end
        false
      end

      private def css_ident_byte?(b : UInt8) : Bool
        b >= 0x80 || b.unsafe_chr.ascii_alphanumeric? || b == '-'.ord || b == '_'.ord
      end

      # Separator placed between concatenated bundle sources.
      #
      # JavaScript needs an explicit statement terminator: a newline alone does
      # NOT trigger automatic semicolon insertion when the next file opens with
      # `(`, `[`, a backtick, `+`, `-` or `/`. Two individually valid files —
      # `const a = 1` and `(function(){…})()` — then concatenate into
      # `1(function(){…})()`, a runtime `TypeError` with nothing in the build
      # log. The `;` sits on its own line so a source ending in an unterminated
      # `// line comment` cannot swallow it (the minifier drops the blank
      # framing lines, keeping the `;`). CSS keeps the bare newline: a stray
      # top-level `;` is a parse error browsers only recover from.
      private def bundle_separator(name : String) : String
        case File.extname(name).downcase
        when ".js", ".mjs" then "\n;\n"
        else                    "\n"
        end
      end

      private def minify(content : String, filename : String) : String
        ext = File.extname(filename).downcase
        case ext
        when ".css"
          Utils::CssMinifier.minify(content)
        when ".js", ".mjs"
          Utils::JsMinifier.minify(content)
        else
          content
        end
      end

      private def fingerprint(name : String, content : String) : String
        hash = Digest::SHA256.hexdigest(content)[0, 8]
        ext = File.extname(name)
        base = File.basename(name, ext)
        dir = File.dirname(name)
        fingerprinted = "#{base}.#{hash}#{ext}"
        if dir == "."
          fingerprinted
        else
          File.join(dir, fingerprinted)
        end
      end
    end
  end
end
