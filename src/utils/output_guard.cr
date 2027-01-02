# Output directory guard utilities
#
# Provides path traversal safety checks for file output operations.
# Ensures generated files never escape the designated output directory.

module Hwaro
  module Utils
    module OutputGuard
      extend self

      # Verify that the given output path is within the output directory.
      # Returns the output_path if safe, or a fallback path and logs a warning.
      #
      # Example:
      #   safe_path("public/../etc/passwd", "public")  # => "public/index.html" (with warning)
      #   safe_path("public/blog/index.html", "public") # => "public/blog/index.html"
      #
      #
      # `cwd` lets a caller that resolves many paths in one build pass the
      # working directory it already holds.
      def safe_output_path(output_path : String, output_dir : String, cwd : String = Dir.current) : String?
        # Canonicalize once — the previous within_output_dir? + canonical
        # sequence expanded output_path twice (a getcwd syscall and several
        # Path allocations each), and this runs for every written file.
        #
        # One `Dir.current` for both expansions. `File.expand_path` with no
        # base resolves the working directory itself, and that is a `getcwd`
        # syscall — on macOS an `open` plus `stat`, not a cheap read. This
        # method runs for every file a build writes, so paying it twice per
        # page was pure waste. Resolving it here (rather than memoizing it
        # process-wide) keeps the guard correct for callers that run under a
        # different working directory later in the same process.
        checked_path(output_path, canonical?(output_dir, cwd), cwd)
      end

      # A pass has a fixed base directory. Capture only immutable strings
      # so workers can share this check without a lock.
      def resolver(output_dir : String, cwd : String, *, warn : Bool = true) : Proc(String, String?)
        root = canonical?(output_dir, cwd)
        ->(path : String) { checked_path(path, root, cwd, warn) }
      end

      # The cache and the renderer resolve the same shape of URL several
      # times per page. Literal slug segments cannot change a canonical
      # POSIX root. Keep decoding, normalization and alternate filenames
      # on the general path, including all Windows drive handling.
      def page_resolver(output_dir : String, cwd : String) : Proc(String, String, String?)
        root = canonical?(output_dir, cwd)
        ->(url : String, filename : String) { checked_page_path(url, filename, output_dir, root, cwd) }
      end

      private def checked_page_path(url : String, filename : String, output_dir : String, root : String?, cwd : String) : String?
        {% unless flag?(:win32) %}
          if root && root != "/" && filename == "index.html" && PathUtils.simple_directory_url?(url)
            target = "#{root}#{url}index.html"
            return target if PathUtils.within?(target, root)
          end
        {% end %}
        if relative = PathUtils.joined_safe_segments(url)
          checked_path(File.join(output_dir, relative, filename), root, cwd)
        end
      end

      private def checked_path(output_path : String, canonical_dir : String?, cwd : String, warn : Bool = true) : String?
        canonical_output = canonical?(output_path, cwd)
        if canonical_output && canonical_dir && PathUtils.within?(canonical_output, canonical_dir)
          canonical_output
        else
          Logger.warn "Skipping output outside output directory: #{output_path}" if warn
          nil
        end
      end

      # Check if a path is within the output directory.
      #
      def within_output_dir?(output_path : String, output_dir : String) : Bool
        cwd = Dir.current
        dir = canonical?(output_dir, cwd)
        target = canonical?(output_path, cwd)
        return false unless dir && target
        PathUtils.within?(target, dir)
      end

      # Check an existing file before unlinking it. Lexical containment alone
      # is not enough for a persisted stale path such as
      # `public/link/secret`: `public/link` may point outside the output tree.
      # The leaf may itself be a symlink because deleting it removes the link,
      # so resolve and check its parent instead.
      def safe_to_delete_file?(path : String, output_dir : String) : Bool
        return false unless within_output_dir?(path, output_dir)

        cwd = Dir.current
        root = File.realpath(File.expand_path(output_dir, cwd))
        parent = File.realpath(File.expand_path(File.dirname(path), cwd))
        within_output_dir?(parent, root)
      rescue File::Error | IO::Error | ArgumentError
        false
      end

      # Check an existing directory before pruning it. Resolve the directory
      # itself (including symlinked ancestors), reject a symlink leaf, and
      # never allow pruning the output root.
      def safe_to_delete_directory?(path : String, output_dir : String) : Bool
        return false unless within_output_dir?(path, output_dir)
        return false if File.symlink?(path)

        cwd = Dir.current
        root = File.realpath(File.expand_path(output_dir, cwd))
        directory = File.realpath(File.expand_path(path, cwd))
        directory != root && within_output_dir?(directory, root)
      rescue File::Error | IO::Error | ArgumentError
        false
      end

      # A path that cannot be canonicalized at all is, by definition, not
      # inside the output directory. `File.expand_path` builds a `Path`, whose
      # `check_no_null_byte` raises `ArgumentError` for an embedded NUL — so
      # these two SAFETY predicates used to abort the build with a bare
      # "String contains null byte" instead of answering "not safe", which is
      # exactly the outcome a guard exists to produce. Nil means "no canonical
      # form"; the callers treat that as outside.
      private def canonical?(path : String, base : String? = nil) : String?
        canonical(path, base)
      rescue ArgumentError
        nil
      end

      # Absolute, comparison-ready form of `path`.
      #
      # `File.expand_path` resolves `.`/`..` segments but PRESERVES a trailing
      # separator, so `expand_path("public/")` is `"…/public/"` while
      # `expand_path("public/index.html")` is `"…/public/index.html"`. The
      # containment test then compared against `"…/public//"` and rejected
      # every page — a `-o public/` build (what shell directory completion
      # types for you) silently published nothing. Dropping trailing
      # separators makes `public/` and `public` the same directory again.
      private def canonical(path : String, base : String? = nil) : String
        PathUtils.chomp_separator(File.expand_path(path, base))
      end
    end
  end
end
