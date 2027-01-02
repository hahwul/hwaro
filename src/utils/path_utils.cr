require "uri"

module Hwaro
  module Utils
    module PathUtils
      extend self

      # `path` without trailing separators, unless it is a filesystem root:
      # `/`, and on Windows `C:/`, which stripped to `C:` would name that
      # drive's current directory instead of its root.
      def chomp_separator(path : String) : String
        return path unless path.ends_with?(File::SEPARATOR)
        return path if path == File::SEPARATOR_STRING
        {% if flag?(:windows) %}
          return path if path.matches?(/\A[A-Za-z]:\/+\z/)
        {% end %}
        path.rstrip(File::SEPARATOR)
      end

      # `File.file?` for an entry found by walking a user's tree. It follows
      # symlinks, and only a MISSING target answers false: a link that
      # cannot be resolved at all (`ln -s loop.md loop.md` fails with ELOOP)
      # raises `File::Error`, which took the whole build down over a link
      # the copiers had already warned about and skipped.
      def file?(path : String) : Bool
        File.file?(path)
      rescue File::Error
        false
      end

      # True when the normalized relative *path* climbs out of its base: its
      # first segment is exactly `..`. A string-prefix test also matched
      # legal names such as `..public`.
      def escapes_parent?(path : String) : Bool
        Path[path].normalize.parts.first? == ".."
      end

      # `Path#absolute?`, plus a rooted path (`/x`, `\x`) on Windows. The
      # stdlib calls those drive-relative, but they never name something
      # under the current directory: `File.join(root, "/x")` would quietly
      # nest what the user meant as `C:\x`, and a "no absolute paths" check
      # would let `/etc/x` through.
      def absolute?(path : String) : Bool
        {% if flag?(:windows) %}
          Path[path].absolute? || path.starts_with?('/') || path.starts_with?('\\')
        {% else %}
          Path[path].absolute?
        {% end %}
      end

      # Sanitize path to prevent directory traversal and normalize separators
      #
      # This method performs the following operations:
      # 1. By default, URL-decodes the path (repeated until stable to catch double-encoding)
      # 2. Removes null bytes
      # 3. Splits into segments and rejects traversal components
      # 4. Rejoins with "/" separator
      #
      # Example:
      #   sanitize_path("/foo/../bar//baz/") # => "foo/bar/baz"
      #   sanitize_path("%2Ffoo%2Fbar")      # => "foo/bar"
      #   sanitize_path("....//etc/passwd")  # => "etc/passwd"
      #   sanitize_path("notes/v1..v2")      # => "notes/v1..v2"
      def sanitize_path(path : String, *, decode_percent : Bool = true) : String
        return path.strip('/') if simple_segments?(path)
        if decode_percent
          split_safe_segments(normalize_separators(path))[0].join("/")
        else
          # Paths from Git trees contain literal filename characters.
          cleaned = path.delete('\u0000').scrub.tr("\\", "/")
          collect_safe_segments(cleaned.split('/'))[0].join("/")
        end
      end

      # Fold every separator spelling this input might carry — percent-encoded
      # (`%2f`, `%252f`) and Windows' `\` — into a real `/` BEFORE the segment
      # split.
      #
      # Only the neutralize policy does this, and only because its inputs
      # legitimately arrive that way: a Windows-authored archive entry names
      # `content\posts\a.md`, and refusing the entry outright instead of
      # normalizing it would silently drop a scaffold file. The refuse-outright
      # policy must NOT normalize — see `split_safe_segments` for why turning a
      # hidden separator into a real one is data loss for a writer.
      private def normalize_separators(path : String) : String
        return path unless path.includes?('%') || path.includes?('\\')
        decode_until_stable(path).scrub.tr("\\", "/")
      end

      # Percent-decode until the result stops changing, so double- and
      # triple-encoded input (`%252e%252e`) is judged in its final decoded
      # form. Every pass either shortens the string or leaves it untouched, so
      # this cannot spin.
      private def decode_until_stable(value : String) : String
        decoded = value
        loop do
          next_decoded = URI.decode(decoded)
          break if next_decoded == decoded
          decoded = next_decoded
        end
        decoded
      end

      # ONE traversal predicate, TWO policies.
      #
      # Returns the safe segments of `path`, plus whether any segment had to be
      # refused because it could name something other than a child of the
      # directory it appears in. Callers pick a policy:
      #
      #   * neutralize-and-continue (`sanitize_path`) — for untrusted input
      #     that must still yield a usable path: importer section names,
      #     remote-scaffold archive entries.
      #   * refuse-outright (the build's `url_output_path`) — for writers,
      #     where dropping a segment does not sanitize anything, it RELOCATES
      #     the page onto whatever already occupies the shortened path. That is
      #     how `content/a..b/` came to overwrite the site's `index.html`.
      #
      # Both policies share this body deliberately. They were hand-copied
      # before and drifted, which is precisely how one build writer
      # (`generate_redirect_page`) kept the wrong policy and clobbered the
      # homepage while its sibling refused the same URL.
      #
      # A segment is refused when it is nothing but dots and ASCII spaces.
      # Windows' `RtlDosPathNameToNtPathName` trims trailing `.` and ASCII
      # space and nothing else, so `..`, `.. `, `. ` and `...` all name `.`
      # or `..` there. Segments that merely CONTAIN dots (`v1..v2`, `..foo`)
      # are ordinary names and are kept.
      #
      # This is not identical to the pre-2026-08 rule, which refused any
      # segment containing `..`. Newly KEPT are segments that contain `..` but
      # cannot traverse on any supported platform — `a..b`, and the
      # whitespace-suffixed forms `"..\t"`, `"..\u00a0"` (only ASCII space
      # and `.` are trimmed by Win32, so these stay distinct filenames).
      # Newly REFUSED are all-space segments such as `"   "`, which the old
      # rule let through.
      #
      # A segment is ALSO refused when decoding it reveals a separator, and the
      # split therefore happens BEFORE the decode. Decoding the whole path
      # first turned `%2f` into a real separator: the content file
      # `posts/a%2fb.md` claims the URL `/posts/a%2fb/` but resolved to the
      # output path `posts/a/b/index.html` and overwrote the page that
      # legitimately owns it — the build reported "render: 2 pages", left one
      # file on disk, and said nothing. A literal `\` is refused for the same
      # reason from the other side: it separates on Windows, and browsers
      # normalize it to `/` inside a URL path, so a segment holding one can
      # never be both published and linked to correctly everywhere. Refusing
      # is the only honest answer for a name whose depth is ambiguous;
      # resolving it either way silently destroys somebody's page.
      #
      # `.git` is refused in any letter case. The output often is, or is
      # synced into, a Git checkout, and a front matter `path` must not reach
      # that repository's hooks and config.
      def split_safe_segments(path : String) : {Array(String), Bool}
        # Fast path — no percent-encoding, no NUL, no backslash: the decode
        # loop and NUL-strip are identity and no segment can be hiding a
        # separator behind an escape.
        # This runs several times per page on every output-path computation.
        # (A backslash can also arrive percent-encoded, but that input
        # contains '%' and takes the slow path.)
        unless path.includes?('%') || path.includes?('\u0000') || path.includes?('\\')
          return collect_safe_segments(path.split('/'))
        end

        decoded_parts = [] of String
        names = [] of String
        separator_refused = false

        path.split('/').each do |raw|
          next if raw.empty?

          # Decode repeatedly so percent-encoded traversal (`%2e%2e`,
          # `%252e%252e`) is judged in its decoded form — but one segment at a
          # time, so a separator that only appears after decoding stays inside
          # the segment it came from instead of becoming a directory level.
          decoded = decode_until_stable(raw)
          decoded = decoded.gsub("\u0000", "")

          # A percent-encoded overlong sequence (`%C0%AE`) decodes to invalid
          # UTF-8, and PCRE2 raises on it — letting a hostile archive entry or
          # importer path crash the CLI. Neutralize invalid bytes instead
          # (scrub is a no-op for valid UTF-8); overlong ".." is not ".." to
          # any filesystem, so this loses no traversal protection.
          decoded = decoded.scrub

          if decoded.includes?('/') || decoded.includes?('\\')
            separator_refused = true
            next
          end

          decoded_parts << decoded
          # The NAME is decoded once, as a web server decodes a request path:
          # a page named `a%2520b.md` is requested as `/a%2520b/`, which
          # reaches the file `a%20b`, never the fully decoded `a b` this
          # used to write. The full decode above stays the refusal judge.
          names << (raw.includes?('%') ? URI.decode(raw).gsub("\u0000", "").scrub : decoded)
        end

        # The dots-and-spaces predicate stays in ONE place for both paths —
        # see the note above about hand-copied policies drifting.
        _, dots_refused = collect_safe_segments(decoded_parts)
        segments, name_refused = collect_safe_segments(names)
        {segments, separator_refused || dots_refused || name_refused}
      end

      # Ordinary slugs already contain only nonempty, literal names.
      # Anything that could require decoding, refusal or collapsing empty
      # components goes through the same segment policy as other callers.
      def joined_safe_segments(path : String) : String?
        if simple_segments?(path)
          return path.strip('/')
        end
        segments, refused = split_safe_segments(path)
        segments.join("/") unless refused
      end

      # A pretty URL that can be appended verbatim between a canonical
      # output root and a fixed filename. Reuse the segment allowlist.
      def simple_directory_url?(path : String) : Bool
        path.starts_with?('/') && path.ends_with?('/') && simple_segments?(path)
      end

      private def simple_segments?(path : String) : Bool
        # A single leading slash is stripped together with the trailing one.
        slash = false
        path.each_byte do |byte|
          if byte == '/'.ord
            return false if slash
            slash = true
          else
            return false unless byte.unsafe_chr.ascii_alphanumeric? || byte == '-'.ord || byte == '_'.ord
            slash = false
          end
        end
        true
      end

      private def collect_safe_segments(parts : Array(String)) : {Array(String), Bool}
        # Both the split and decoded arrays belong to split_safe_segments.
        # Compact them in place without changing the refusal decision.
        refused = false
        parts.reject! do |segment|
          next true if segment.empty?
          name = segment.rstrip(". ")
          next false unless name.empty? || name.compare(".git", case_insensitive: true) == 0
          refused = true
        end
        {parts, refused}
      end

      # A URL scheme prefix (`https:`, `mailto:`, …) on an alias.
      ALIAS_SCHEME_RE = /\A[a-z][a-z0-9+.\-]*:/i

      # An alias names an incoming path ON THIS SITE, so one carrying a URL
      # scheme or an authority (`//host/path`) is not something a build can
      # publish. The single predicate the build's alias filter
      # (Phases::ParseContent) and the tools that mirror it (`tool export`,
      # `tool platform`) share.
      def external_alias?(value : String) : Bool
        # `.scrub` before the regex: PCRE2 runs in UTF mode and raises on an
        # invalid-UTF-8 subject, which a latin-1 byte in a hand-edited front
        # matter file would produce — one bad alias must not abort the build.
        trimmed = value.strip
        trimmed.starts_with?("//") || ALIAS_SCHEME_RE.matches?(trimmed.scrub)
      end

      # Why the parse phase drops `value` from a page's aliases, or nil.
      # Besides external URLs: a `?query` or `#fragment` is not part of the
      # path a static host maps to a file, so `/old/a?x=1` became the
      # directory `public/old/a?x=1/` — unreachable on every host, and an
      # illegal filename on Windows.
      def unpublishable_alias(value : String) : String?
        if external_alias?(value)
          "an alias is a path on this site, not an absolute or protocol-relative URL"
        elsif value.includes?('?') || value.includes?('#')
          "a `?query` or `#fragment` is not part of a path a static host serves (drop it)"
        end
      end

      # Why a build would not publish `value` as an alias, or nil when it
      # would: external URLs are dropped at parse time, and a path segment
      # that would traverse (`..`, `.`) is refused when the redirect stub is
      # written (`url_output_path` in the render phase).
      def alias_refusal(value : String) : String?
        if reason = unpublishable_alias(value)
          return reason
        end
        _, refused = split_safe_segments(value.lchop("/"))
        "a path segment would escape the output directory or enter .git" if refused
      end

      # The output FILE a site-relative URL will be written to, normalized so
      # that two different URL strings landing on one file share a key.
      # `nil` when the URL cannot be published at all (a refused segment) —
      # the writer reports those through its own warn-and-skip path.
      #
      # The Render phase's collision detector used to key on the raw URL
      # string, so `/posts/a/b/` and `/posts/a%2fb/` looked like two separate
      # outputs while being one `posts/a/b/index.html`: the build claimed
      # "render: 2 pages", wrote one file, and never mentioned the page it
      # destroyed.
      def output_file_key(url : String) : String?
        joined_safe_segments(url)
      end

      # Match the deployment prefix on the URL path, before decoding the
      # remainder for a filesystem lookup.
      def strip_url_base_path(path : String, base_path : String) : String
        return path if base_path.empty?
        return "" if path == base_path
        path.starts_with?("#{base_path}/") ? path.lchop(base_path) : path
      end

      # NFC form of `value` (the identity for ASCII, which is nearly every
      # path). Config patterns are typed precomposed while macOS, zip and
      # Dropbox hand out decomposed (NFD) file names, so every
      # pattern-versus-path comparison folds both sides first. It is also
      # the spelling of every URL and output name derived from a content
      # path (PermalinkResolver, bundle assets, search shards). Never use it
      # to spell a path that is READ: Linux file systems are
      # normalization-sensitive, so the source keeps its on-disk spelling.
      def nfc(value : String) : String
        value.ascii_only? ? value : value.unicode_normalize(:nfc)
      end

      # Case- and Unicode-folded form of an `output_file_key`. APFS/HFS+ and
      # NTFS treat `Foo/index.html` and `foo/index.html` as the same file, and
      # APFS additionally folds the NFD and NFC spellings of one accented name
      # together — so two pages whose URLs differ only that way overwrite each
      # other there while both publish fine on a case-sensitive host.
      def output_fold_key(key : String) : String
        # String#downcase allocates even for a lowercase ASCII path.
        key.each_byte do |byte|
          return nfc(key).downcase if byte >= 0x80
          return nfc(key).downcase if 'A'.ord <= byte <= 'Z'.ord
        end
        key
      end

      # Does the filesystem that `reference` lives on fold letter case in file
      # names? Probed rather than inferred from the platform: a macOS
      # developer can format a case-SENSITIVE APFS volume and a Linux box can
      # mount a case-insensitive one, so `flag?(:darwin)` would both suppress
      # pages that would have published and miss pages that won't.
      #
      # The probe writes nothing into the user's tree: it flips the case of
      # the ASCII letters of an existing path and asks whether the result
      # names the SAME file. Inode identity, not mere existence — a directory
      # that genuinely holds both spellings must not read as case-folding.
      # Anything inconclusive (no ASCII letters to flip, an unreadable path)
      # answers "case sensitive", which is the behavior that predates this
      # check.
      def case_folding_fs?(reference : String) : Bool
        original = File.expand_path(reference)
        flipped = original.gsub do |char|
          if char.ascii_lowercase?
            char.upcase
          elsif char.ascii_uppercase?
            char.downcase
          else
            char
          end
        end
        return false if flipped == original

        info = File.info?(original)
        return false unless info
        other = File.info?(flipped)
        return false unless other
        info.same_file?(other)
      rescue File::Error
        false
      end

      # True when `path`, with all symbolic links resolved, lies inside
      # `root` (also fully resolved). Used to stop symlinked source files
      # from publishing content that lives outside the project — e.g. a
      # `static/leak -> ~/.ssh/id_rsa` symlink would otherwise be copied
      # into the public output. In-repo symlinks resolve back within the
      # root and are kept. Returns false on a dangling/unreadable path
      # rather than raising.
      def resolves_within?(path : String, root : String) : Bool
        real_path = begin
          File.realpath(path)
        rescue File::Error
          return false
        end
        real_root = begin
          File.realpath(root)
        rescue File::Error
          return false
        end
        within?(real_path, real_root)
      end

      # A relative link starts in the directory that holds it. Resolve that
      # directory first so Windows cannot collapse `..` against the spelling
      # of a directory symlink before following it.
      def link_target(path : String, link : String) : String
        return link if Path[link].absolute?
        File.join(File.realpath(File.dirname(path)), link)
      end

      # Publishing follows symlinks, so check the resolved target as well as
      # the project boundary before exposing a source file in site output.
      def publishable_project_source?(path : String, root : String) : Bool
        !publishable_project_source(path, root).nil?
      end

      # Return the checked path so callers can read it without following the
      # original symlink again.
      def publishable_project_source(path : String, root : String) : String?
        real_path = File.realpath(path)
        real_root = File.realpath(root)
        real_path if publishable_project_path?(real_path, real_root)
      rescue File::Error
        nil
      end

      # Whether bytes of a file the (trusted) config names may reach the
      # output. A path outside the project is the operator's own choice. One
      # inside it names a file a contributor can replace with a link, so it
      # follows the policy above. A linked top-level directory (`static ->
      # ../shared`) is judged from the directory it leads to, like the copy
      # of its files.
      def publishable_config_source?(path : String, root : String) : Bool
        full = File.expand_path(path, root)
        relative = relative_path(full, File.expand_path(root))
        return true unless relative
        return true if publishable_project_source?(full, root)
        top = File.join(root, relative.split('/').first)
        top != full && File.symlink?(top) && publishable_project_source?(full, top)
      end

      # Both arguments are already resolved by the caller.
      def publishable_project_path?(path : String, root : String) : Bool
        relative_path(path, root) do |normalized, offset|
          # Protected names begin with a dot at a component boundary.
          # Ordinary extensions need neither a split nor case folding.
          bytes = normalized.to_slice
          cursor = offset
          while dot = bytes.index('.'.ord.to_u8, cursor)
            if dot == offset || bytes[dot - 1].in?('/'.ord, '\\'.ord)
              return normalized.byte_slice(offset).split(/[\/\\]/).none? { |part| protected_name?(part) }
            end
            cursor = dot + 1
          end
          true
        end || false
      end

      # A path segment nothing is published from or copied out of.
      def protected_name?(segment : String) : Bool
        return false unless segment.starts_with?('.')
        name = segment.downcase
        name == ".git" || name == ".hwaro" || dotenv_name?(name)
      end

      DOTENV_NAME_RE = /\A\.env(?:rc)?(?:\z|[^a-z0-9](?!(?:example|sample|template)\z))/

      # Files that hold the credentials a build runs with: dotenv files and
      # direnv's `.envrc`, with their variants and backups (`.env.local`,
      # `.env-prod`, `.envrc~`). The committed samples are documentation. `name` is
      # one lowercase path segment.
      def dotenv_name?(name : String) : Bool
        DOTENV_NAME_RE.matches?(name)
      end

      CREDENTIAL_NAMES = Set{
        ".npmrc", ".netrc", ".pypirc", ".pgpass", ".git-credentials",
        "id_rsa", "id_ecdsa", "id_ed25519",
      }

      # A file name (any case) that usually means the file holds credentials.
      def credential_name?(name : String) : Bool
        name = name.downcase
        dotenv_name?(name) || CREDENTIAL_NAMES.includes?(name)
      end

      # True when `path` is `root` or lies under it. Both must already be in
      # comparable (expanded or resolved) form. A root that already ends in a
      # separator — the filesystem root "/" — is not given a second one, and
      # any other trailing separator is dropped: `File.expand_path` keeps the
      # one in `public/`, and the directory itself then tested as outside it.
      def within?(path : String, root : String) : Bool
        path = comparable_path(path)
        root = chomp_separator(comparable_path(root))
        !relative_offset(path, root).nil?
      end

      # Import and export may write into a subtree of their input. Resolve
      # both roots once, then express the destination using the spelling the
      # source walk sees, even if either root is reached through a symlink.
      def nested_output_dir(source : String, output : String) : String?
        root = File.expand_path(source)
        target = resolved_real_path(File.expand_path(output))
        relative = relative_path(target, resolved_real_path(root))
        return if relative.nil? || relative.empty?
        File.join(root, relative)
      end

      # Return a slash-separated path relative to `root`, or nil when it is
      # outside. This uses the same Windows extended-path normalization as
      # `within?`, so callers do not slice using the original prefix length.
      def relative_path(path : String, root : String) : String?
        relative_path(path, root) { |normalized, offset| normalized.byte_slice(offset) }
      end

      # Path#relative_to for files discovered under a known directory.
      # A literal child has no components to normalize. Keep native path
      # handling for Windows, dot segments and unrelated paths.
      def relative_file_path(path : String, root : String) : String
        {% unless flag?(:win32) %}
          unless root.empty? || path.ends_with?('/') || path.includes?("/.") || path.includes?("//")
            if offset = relative_offset(path, chomp_separator(root))
              return path.byte_slice(offset) if offset < path.bytesize
            end
          end
        {% end %}
        Path[path].relative_to(root).to_s
      end

      # Stream a relative path without allocating a second string per file.
      def relative_path(path : String, root : String, & : String, Int32 -> T) : T? forall T
        path = comparable_path(path)
        root = chomp_separator(comparable_path(root))
        return unless offset = relative_offset(path, root)
        yield path, offset
      end

      # Both paths already have comparable separators. Check the component
      # boundary in place instead of allocating a prefix for every file.
      private def relative_offset(path : String, root : String) : Int32?
        return unless path.starts_with?(root)
        size = root.bytesize
        return size if path.bytesize == size || root.ends_with?(File::SEPARATOR)
        size + 1 if path.byte_at(size) == File::SEPARATOR.ord
      end

      private def comparable_path(path : String) : String
        {% if flag?(:windows) %}
          return path unless path.includes?('\\')
          path = if path.starts_with?("\\\\?\\UNC\\")
                   "//" + path[8..]
                 elsif path.starts_with?("\\\\?\\")
                   path[4..]
                 else
                   path
                 end
          path.tr("\\", "/")
        {% else %}
          path
        {% end %}
      end

      # `path` with exactly one leading slash, for joining onto a base URL
      # that has none (`base_url`). The idiom used to be spelled
      # inline at every URL-building site.
      def root_relative(path : String) : String
        path.starts_with?("/") ? path : "/#{path}"
      end

      # The project root for a content directory argument: `content` or
      # `<root>/content` → its parent, a directory that itself holds a
      # `content/` (or sits beside one) → itself, anything else → itself.
      # Lets `tool check-links` / `tool unused-assets` run with `-c content`,
      # `-c .` or from inside a subdirectory and still find config.toml.
      def find_project_root(content_dir : String) : String
        if File.basename(content_dir) == "content"
          parent = File.dirname(content_dir)
          return parent.empty? || parent == "." ? "." : parent
        end

        if Dir.exists?(File.join(content_dir, "content")) || Dir.exists?(File.join(content_dir, "../content"))
          return content_dir
        end

        content_dir
      end

      # `path` with every symlink resolved, including when it does not exist
      # yet: resolve the deepest existing ancestor and re-append the missing
      # tail. A not-yet-created destination is the normal case (`-o export` on
      # a fresh checkout), so bailing out on a missing leaf would leave exactly
      # the paths a destination guard exists for unresolved.
      #
      # Guards that compare a requested destination against project
      # directories MUST resolve both sides through here: `File.expand_path`
      # is purely lexical, so `ln -s . selfdir` made `-o selfdir` look like a
      # dedicated sibling directory while it named the project root.
      #
      # Falls back to the given path when resolution fails (broken link,
      # symlink loop, unreadable ancestor) — lexical matching is what the
      # callers had before, so a failure never loosens a guard below its old
      # behavior.
      def resolved_real_path(path : String) : String
        suffix = [] of String
        current = path
        until File.exists?(current)
          parent = File.dirname(current)
          return path if parent == current
          suffix << File.basename(current)
          current = parent
        end
        real = File.realpath(current)
        suffix.reverse_each { |part| real = File.join(real, part) }
        real
      rescue File::Error | IO::Error
        path
      end

      # Check a destination that may not exist yet against its output root.
      # Resolve existing ancestors so an external symlink cannot hide behind
      # a missing child. A dangling link is not a creatable directory: treat
      # it as outside instead of mistaking it for an ordinary missing child.
      def destination_within?(path : String, root : String) : Bool
        {path, root}.each do |candidate|
          current = candidate
          until File.exists?(current)
            return false if File.symlink?(current)
            parent = File.dirname(current)
            break if parent == current
            current = parent
          end
        end
        within?(resolved_real_path(path), resolved_real_path(root))
      rescue File::Error | IO::Error
        false
      end

      # `path` with glob metacharacters escaped, so a content-derived
      # directory can prefix a glob pattern
      # (`Dir.glob(File.join(glob_escape(dir), "**", "*"))`) and match
      # literally: unescaped, `posts/[WIP] Hello` or `a{b,c}` matched nothing.
      #
      # POSIX: backslash escapes. Windows has no escape character (`\` is a
      # separator there), so `*`, `?` and `[` become one-character classes
      # (`[[]`); braces cannot be escaped at all (brace expansion only honours
      # `\`), so a `{a,b}` directory still matches nothing there.
      def glob_escape(path : String) : String
        {% if flag?(:win32) %}
          return path unless path.each_char.any?(&.in?('*', '?', '['))
          path.gsub(/[*?\[]/) { |char| "[#{char}]" }
        {% else %}
          return path unless path.each_char.any?(&.in?('*', '?', '[', ']', '{', '}', ',', '\\'))
          path.gsub(/[*?\[\]{},\\]/) { |char| "\\#{char}" }
        {% end %}
      end

      # File.match? that treats a malformed glob as non-matching by default instead of
      # raising File::BadPatternError, so a single config typo can't crash a
      # build or deploy.
      def glob_match?(pattern : String, path : String, *, strict : Bool = false) : Bool
        File.match?(nfc(pattern), nfc(path))
      rescue ex : File::BadPatternError
        raise ex if strict
        false
      end

      # File.match? may stop matching before reaching a malformed part of a
      # pattern. Check the syntax independently of any particular path.
      def glob_syntax_error(glob : String) : String?
        chars = glob.chars
        i = 0
        braces = 0
        while i < chars.size
          case chars[i]
          when '\\'
            i += 1
            return "trailing escape" if i >= chars.size
          when '{'
            braces += 1
            return "brace nesting deeper than 10 levels" if braces > 10
          when '}'
            braces -= 1 if braces > 0
          when '['
            i += 1
            i += 1 if chars[i]? == '^'
            # The first member is literal, even if it is a closing bracket.
            first = true
            while i < chars.size && (first || chars[i] != ']')
              i += 1 if chars[i] == '\\'
              i += 1
              first = false
            end
            return "unterminated character set" if i >= chars.size
          end
          i += 1
        end
        "unterminated brace group" if braces > 0
      end

      # Collision key for an alias target: one spelling per published path.
      #
      # `/foo`, `/foo/`, `/foo/index.html` and `/foo/index.htm` all name the
      # same file on disk, so they must collapse to ONE key or alias collision
      # detection cannot see the conflict. `aliases = ["/index.html"]` kept
      # its own key, never collided with the homepage's `/`, and its redirect
      # stub was written straight over `public/index.html` — silently, and
      # order-dependently under the parallel render. Shared by the render
      # phase and platform redirect generation so the two never drift.
      def normalize_alias_url(alias_path : String) : String
        norm = alias_path.starts_with?("/") ? alias_path : "/#{alias_path}"
        {"index.html", "index.htm"}.each do |leaf|
          if norm == "/#{leaf}"
            return "/"
          elsif norm.ends_with?("/#{leaf}")
            return norm[0, norm.size - leaf.size]
          end
        end
        return norm if norm.ends_with?("/") || norm.ends_with?(".html") || norm.ends_with?(".htm")
        "#{norm}/"
      end

      # The language code an extension-less content filename carries
      # (`about.ko` → "ko", `_index.zh-tw` → "zh-tw"): the non-empty text
      # after the last dot, provided a non-empty base name precedes it
      # (".ko" is not a translation) and the block accepts the code. Callers
      # pass the site's DECLARED codes (plus the default) — never a shape
      # check, which read `setup.mac.md` as a translation. Shared by the
      # build's ReadContent and the tools that must route files the same way.
      def language_suffix(stem : String, & : String -> Bool) : String?
        idx = stem.rindex('.')
        return unless idx && idx > 0
        code = stem[(idx + 1)..]
        code if !code.empty? && yield(code)
      end
    end
  end
end
