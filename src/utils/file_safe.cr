# File operations safe to call from multiple fibers in MT mode.
#
# Crystal's stdlib `Dir.mkdir_p` is check-then-create, which races when
# `-Dpreview_mt` is enabled: two workers can both pass `Dir.exists?` and
# then both call `mkdir`, the second raising `File::AlreadyExistsError`.
# In single-threaded mode the race window is closed by cooperative
# scheduling (no preemption between `exists?` and `mkdir`), so this only
# became a real bug once MT was on the table.
#
# These wrappers are safe to call from any number of concurrent fibers —
# they treat "directory already exists" as success, which is what
# `mkdir -p` semantics promise anyway.

require "digest"
require "file_utils"
require "./errors"
require "./path_utils"

module Hwaro
  module Utils
    module FileSafe
      # Longer than any system takes a path (see `mkdir_p`).
      MAX_PATH_BYTES = {{ flag?(:win32) ? 32_767 : 4096 }}

      # Stat before opening to stamp the source for cache validation. A
      # concurrent save can change the size, so bound the initial allocation
      # and let the buffer grow through EOF on the same open file.
      def self.read_source(path : String, info : File::Info) : String
        capacity = info.size.clamp(256, 1024 * 1024).to_i
        {% if flag?(:linux) %}
          if info.file?
            return String.build(capacity) do |io|
              read_regular_file(path) { |bytes| io.write(bytes) }
            end
          end
        {% end %}
        File.open(path) do |file|
          String.build(capacity) { |io| IO.copy(file, io) }
        end
      end

      # The returned bytes are borrowed until this worker reads another
      # source. Keep large documents on the ordinary, non-retained path.
      def self.read_source(path : String, info : File::Info, buffer : IO::Memory?) : Bytes | String
        return read_source(path, info) unless buffer && info.file? && 256 < info.size <= 64 * 1024

        buffer.clear
        {% if flag?(:linux) %}
          read_regular_file(path) { |bytes| buffer.write(bytes) }
        {% else %}
          File.open(path) { |file| IO.copy(file, buffer) }
        {% end %}
        buffer.to_slice
      end

      # Stream a known regular file to EOF without retaining its contents.
      # The caller supplies a fresh or reset context, local to its scan.
      def self.digest_file(path : String, digest : ::Digest) : String
        {% if flag?(:linux) %}
          read_regular_file(path) { |bytes| digest.update(bytes) }
        {% else %}
          digest.file(path)
        {% end %}
        digest.hexfinal
      end

      {% if flag?(:linux) %}
        # Regular files don't need a polling descriptor or its fcntl setup.
        # Keep O_NONBLOCK in case the source was replaced by a pipe after
        # discovery, and retry interrupted reads on the original fd.
        private def self.read_regular_file(path : String, & : Bytes ->) : Nil
          path.check_no_null_byte
          flags = LibC::O_RDONLY | LibC::O_CLOEXEC | LibC::O_NONBLOCK
          fd = loop do
            result, error = Fiber.syscall { {LibC.open(path, flags), Errno.value} }
            break result if result >= 0
            next if error == Errno::EINTR
            raise File::Error.from_os_error("Error opening file with mode 'r'", error, file: path)
          end
          begin
            buffer = uninitialized UInt8[32768]
            bytes = buffer.to_slice
            loop do
              count, error = Fiber.syscall { {LibC.read(fd, bytes, bytes.size), Errno.value} }
              break if count == 0
              if count < 0
                next if error == Errno::EINTR
                raise File::Error.from_os_error("Error reading file", error, file: path)
              end
              yield bytes[0, count.to_i]
            end
          ensure
            LibC.close(fd)
          end
        end
      {% end %}

      # Equivalent to `FileUtils.mkdir_p` but tolerates concurrent creation
      # of any path component. Safe to call from MT workers without an
      # external mutex.
      #
      # We walk parents ourselves so EEXIST is absorbed *per component*.
      # Crystal's `Dir.mkdir_p` is `exists? → mkdir` for each parent and the
      # leaf, so two workers calling `mkdir_p("/out/a/b/x")` and
      # `mkdir_p("/out/a/b/y")` can race on every shared parent
      # (`/out`, `/out/a`, `/out/a/b`). A single retry of the whole call
      # isn't enough: the retry's parent walk can re-race on a *different*
      # shared parent, raise again, and a post-hoc `Dir.exists?(leaf)` check
      # is false because we never reached the leaf — so the EEXIST bubbles
      # out and a render fails ("Unable to create directory: '…': File
      # exists"). Tolerating EEXIST per component avoids the cascade.
      #
      # The parent walk runs deepest-first and stops at the first component
      # that already exists, then creates downward from there. Walking from
      # the root instead (what `each_parent` yields, and what this used to do)
      # cost one `Dir.exists?` stat per ancestor on every call — and every
      # page of a large site creates a fresh leaf directory under an
      # already-existing tree, so a six-deep output path paid six stats to
      # create one directory. Only the components actually missing are
      # touched now, which for that shape is a single stat plus one mkdir.
      #
      # EEXIST is still absorbed per component, so the concurrency argument
      # above is unchanged: another fiber may materialize any of these
      # directories between our stat and our mkdir.
      def self.mkdir_p(path : String | Path, mode : Int32 = 0o777, *, fresh : Bool = false) : Nil
        path = Path.new(path)
        # A fresh output tree typically needs one new leaf per page under
        # an existing section. Try that single syscall before walking up.
        if fresh
          begin
            mkdir_tolerant(path, mode)
            return
          rescue File::NotFoundError
            # Missing parents still need the normal recursive walk.
          end
        end
        return if Dir.exists?(path)
        # Longer than any system takes: let `mkdir` say so. Listing the
        # parents of a 40,000-segment `path` from front matter took gigabytes.
        return mkdir_tolerant(path, mode) if path.to_s.bytesize > MAX_PATH_BYTES

        missing = [] of Path
        current = path
        while parent = current.parent
          # `Path#parent` is a fixed point at the root ("/" and "." both
          # return themselves), which would spin forever without this.
          break if parent == current
          break if Dir.exists?(parent)
          missing << parent
          current = parent
        end

        missing.reverse_each { |dir| mkdir_tolerant(dir, mode) }
        mkdir_tolerant(path, mode)
      end

      # Create a single directory, treating "already exists as a directory"
      # as success. The walk already checked that this component is missing,
      # so check again only if another writer created it in the meantime.
      private def self.mkdir_tolerant(path : Path, mode : Int32) : Nil
        Dir.mkdir(path, mode)
      rescue ex : File::AlreadyExistsError
        return if Dir.exists?(path)
        # `Dir.exists?` resolves symlinks, so a link whose target is missing
        # (or is not a directory) reads as "does not exist" while `mkdir` still
        # hits EEXIST on the link itself. `output_dir` pointing at a dangling
        # symlink (`public -> nowhere`) therefore reached here and re-raised a
        # bare `File::AlreadyExistsError` — an unclassified crash with no hint
        # about which path was at fault. Refuse with a classified error naming
        # the link instead. We deliberately do NOT create the link's target:
        # it can point anywhere on the filesystem, and a build must never
        # materialize (or disturb) directories outside the project on its own.
        # Only an already-failed `mkdir` reaches this rescue, so the extra
        # `symlink?` stat costs nothing on the hot path.
        raise dangling_symlink_error(path, ex) if File.symlink?(path)
        raise ex
      end

      # Classified error for `mkdir_p` running into a symlink that does not
      # resolve to a usable directory. Names the link *and* its target so the
      # user can tell which of the two is missing.
      private def self.dangling_symlink_error(path : Path, cause : Exception) : Hwaro::HwaroError
        target = File.readlink?(path)
        described = target ? "#{path} -> #{target}" : path.to_s
        Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Cannot create directory '#{described}': the path is a symbolic link that does not point at an existing directory",
          hint: "Create the directory the link points at, repoint the link, or remove the link. Hwaro will not create or delete anything on the far side of it.",
          cause: cause
        )
      end

      # Same-directory temp path for an atomic write/copy of `target`. The
      # name is fixed-length and unrelated to the target's own: suffixing the
      # target basename pushed any legal name within ~22 bytes of NAME_MAX
      # over it (ENAMETOOLONG aborted the build). Unique per process AND
      # fiber, so parallel workers writing siblings can't collide; one fiber
      # writes one file at a time, so reusing the name sequentially is safe.
      def self.temp_path(target : String | Path) : String
        File.join(File.dirname(target.to_s), "hwaro-#{Process.pid}-#{Fiber.current.object_id}.tmp")
      end

      # The one pattern `temp_path` produces, capturing the owning pid. A
      # process killed between the write and the rename leaves such a file
      # behind: source scans skip the name (it is never content to publish)
      # and `sweep_dead_temps` removes the orphans a kept output tree holds.
      TEMP_NAME = /\Ahwaro-(\d+)-\d+\.tmp\z/

      def self.temp_name?(basename : String) : Bool
        # The prefix test keeps the regex off the per-file hot path.
        basename.starts_with?("hwaro-") && TEMP_NAME.matches?(basename)
      end

      # Delete temp files under `dir` whose owner process is gone (never this
      # process's own, nor a live one's in-flight file). One walk — callers
      # run it only for a kept tree's first build, never per warm rebuild.
      def self.sweep_dead_temps(dir : String) : Nil
        return unless Dir.exists?(dir)
        match = File::MatchOptions.glob_default | File::MatchOptions::DotFiles
        Dir.glob(File.join(PathUtils.glob_escape(dir), "**", "hwaro-*.tmp"), match: match) do |path|
          next unless m = TEMP_NAME.match(File.basename(path))
          next unless pid = m[1].to_i64?
          next if pid == Process.pid || Process.exists?(pid)
          File.delete?(path)
        end
      rescue File::Error
        # Best effort: an unreadable subtree keeps its orphans until the next run.
      end

      # Write `content` to `path` atomically: write to a same-directory
      # temp file, then rename over the target. `hwaro serve` rewrites
      # output files while HTTP fibers stream them to the browser — a plain
      # `File.write` truncates first, so a request landing mid-rebuild could
      # read an empty or half-written page. Rename is atomic on the same
      # filesystem, so readers see either the old bytes or the new bytes.
      #
      # The temp name is unique per process AND fiber so parallel render
      # workers writing sibling outputs can't collide on it.
      #
      # `permissions`, when given, is applied to the temp file before the
      # rename: the replacement is a new file, born with the umask mode.
      def self.atomic_write(path : String | Path, content : String | Bytes, permissions : File::Permissions? = nil) : Nil
        replace_atomically(path, permissions) do |tmp|
          {% if flag?(:linux) %}
            # Kept trees, including serve, write every page via rename.
            # Avoid a finalizable File per page. With explicit permissions
            # the temporary file was already created with its private mode.
            next if !permissions && create_exclusive(tmp, content.to_slice)
          {% end %}
          write_unbuffered(tmp, content)
        end
      end

      # Stream a large document without retaining the entire result in RAM.
      # Close (and flush) the file before publishing it.
      def self.atomic_write(path : String | Path, & : File ->) : Nil
        replace_atomically(path, nil) do |tmp|
          File.open(tmp, "w") { |file| yield file }
        end
      end

      private def self.replace_atomically(path : String | Path, permissions : File::Permissions?, & : String ->) : Nil
        target = path.to_s
        tmp = temp_path(target)
        published = false
        begin
          # Private from the start: until the `chmod`, the umask would let
          # others read the content of a 0600 file.
          File.open(tmp, "w", perm: permissions | File::Permissions::OwnerWrite) { } if permissions
          yield tmp
          File.chmod(tmp, permissions) if permissions
          File.rename(tmp, target)
          published = true
        rescue ex
          raise directory_in_the_way_error(target, ex) if Dir.exists?(target)
          raise ex
        ensure
          # A streaming writer can also leave via break or return.
          File.delete?(tmp) unless published
        end
      end

      # `atomic_write` for a user-facing file that may be a symlink the user
      # set up on purpose (`AGENTS.md -> docs/agents.md`): the rename must land
      # on what the link points at, or it would replace the link itself with a
      # regular file. A dangling link resolves to its (not yet existing) target.
      # A file being replaced keeps its permissions (a private 0600 file
      # must not come back world-readable), as `tool convert` and
      # `doctor --fix` already do for the files they rewrite.
      def self.atomic_write_through_links(path : String | Path, content : String) : Nil
        target = path.to_s
        40.times do
          break unless File.symlink?(target)
          link = File.readlink(target)
          target = PathUtils.link_target(target, link)
        end
        atomic_write(target, content, File.info?(target).try(&.permissions))
      end

      # A fresh output tree can already contain static files and symlinks.
      # Publish those by rename, just as we do for a kept tree.
      def self.write_new(path : String | Path, content : String | Bytes) : Nil
        target = path.to_s
        {% if flag?(:linux) %}
          return if create_exclusive(target, content.to_slice)
        {% else %}
          return write_unbuffered(target, content) unless File.info?(target, follow_symlinks: false)
        {% end %}
        atomic_write(target, content)
      end

      {% if flag?(:linux) %}
        # O_EXCL checks for an existing directory entry (even a dangling
        # link) in the create itself. This descriptor is always a new
        # regular file, so it needs neither nonblocking setup nor a
        # GC-finalized IO wrapper. As in Crystal's polling event loop,
        # notify the scheduler around open and write/close directly.
        private def self.create_exclusive(path : String, bytes : Bytes) : Bool
          path.check_no_null_byte
          flags = LibC::O_CREAT | LibC::O_EXCL | LibC::O_WRONLY | LibC::O_CLOEXEC
          fd = loop do
            result, error = Fiber.syscall { {LibC.open(path, flags, File::DEFAULT_CREATE_PERMISSIONS), Errno.value} }
            break result if result >= 0
            return false if error == Errno::EEXIST
            next if error == Errno::EINTR
            raise File::Error.from_os_error("Error opening file with mode 'w'", error, file: path)
          end

          begin
            until bytes.empty?
              count = LibC.write(fd, bytes, bytes.size)
              if count < 0
                error = Errno.value
                next if error == Errno::EINTR
                raise File::Error.from_os_error("Error writing file", error, file: path)
              end
              raise IO::Error.new("No progress writing '#{path}'") if count == 0
              bytes = bytes[count.to_i..]
            end
          ensure
            # Linux releases the descriptor even if close reports EINTR.
            status = LibC.close(fd)
            close_error = Errno.value
          end
          raise File::Error.from_os_error("Error closing file", close_error, file: path) if status != 0
          true
        end
      {% end %}

      # One `write(2)` straight from the string's bytes. `File.write` with a
      # String goes through `IO::Buffered`, which allocates a 32 KiB buffer
      # per file for anything smaller than that — on a 20k-page site that is
      # 640 MB of large-object garbage, and every collection it triggers
      # stops all render workers on the GC lock. A Bytes payload makes
      # `File.write` set `sync` and skip the buffer; the bytes on disk are
      # the same.
      private def self.write_unbuffered(path : String | Path, content : String | Bytes) : Nil
        File.write(path, content.to_slice)
      end

      # A directory where a FILE must go is almost always a content page
      # whose slug/path names a generated file (`slug = "sitemap.xml"`
      # publishes `sitemap.xml/index.html`, and the sitemap generator then
      # cannot rename onto it). Raw, that surfaced as an internal error
      # ("Error renaming file … Is a directory"); classify it and say why.
      private def self.directory_in_the_way_error(target : String, cause : Exception) : Hwaro::HwaroError
        name = File.basename(target)
        Hwaro::HwaroError.new(
          code: Hwaro::Errors::HWARO_E_IO,
          message: "Cannot write '#{target}': a directory already exists at that path",
          hint: "A content page whose slug or path is '#{name}' publishes '#{target}/index.html' there. Rename that page so it does not shadow the generated '#{name}'.",
          cause: cause
        )
      end

      # Copy `src` onto `dest` atomically: copy into a same-directory temp
      # file, then rename it into place. Same invariant as `atomic_write`, for
      # the paths that publish bytes from a source file instead of a rendered
      # string.
      #
      # `FileUtils.cp` is `File.copy`, which opens the destination with
      # O_TRUNC and then streams — so while a copy runs the destination is
      # observably 0 bytes and then every intermediate size. `hwaro serve`
      # answers HTTP requests for those very paths from fibers of the same
      # process, so a request landing in that window gets a truncated body
      # whose header agrees with the short length, which means nothing
      # retries. `rename` is atomic within a filesystem, so a reader sees
      # either the old bytes or the new ones.
      #
      # Permissions carry over from the source exactly as with `FileUtils.cp`
      # (`File.copy` opens the destination with the source's mode); callers
      # that also want the source mtime keep stamping it after the copy.
      #
      # The temp name is unique per process AND fiber so parallel copies of
      # sibling files can't collide on it.
      def self.atomic_copy(src : String | Path, dest : String | Path, *, into_directory : Bool = true) : Nil
        source = src.to_s
        target = dest.to_s

        # `FileUtils.cp` copies INTO a directory of that name; there is no
        # single file to replace atomically then, so keep the old behaviour
        # instead of failing the rename on it.
        if into_directory && Dir.exists?(target)
          FileUtils.cp(source, target)
          return
        end

        tmp = temp_path(target)
        begin
          File.copy(source, tmp)
          File.rename(tmp, target)
        rescue ex
          # Never leave the temp file behind — a failed copy must look exactly
          # like the old non-atomic failure (destination unchanged).
          File.delete(tmp) if File.exists?(tmp)
          raise ex
        end
      end
    end
  end
end
