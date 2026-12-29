# Deployer — filesystem helpers (content comparison, tree walking, path relations).
#
# Reopens `Services::Deployer`; deployer.cr keeps the result records, the
# three entry points (plan / run / deploy_structured) and per-target
# dispatch. Parts only reopen the class: no requires, no load-time
# statements (scripts/check_no_toplevel_effects.sh).
module Hwaro
  module Services
    class Deployer
      # One sync compares files sequentially, including gzip siblings.
      # Keep the scratch space local to that sync and allocate it only
      # when at least one same-size pair needs a byte comparison.
      private class ComparisonBuffers
        getter left : Bytes { Bytes.new(8192) }
        getter right : Bytes { Bytes.new(8192) }
      end

      # Compare two files for identical content. Uses size check first,
      # then reads in 8 KiB chunks to avoid loading large files entirely
      # into memory for the common case where files differ early.
      private def same_file?(a : String, b : String, buffers : ComparisonBuffers) : Bool
        return false unless (source = File.info?(a)) && (dest = File.info?(b))
        return false unless source.size == dest.size

        File.open(a, "rb") do |fa|
          File.open(b, "rb") { |fb| same_contents?(fa, fb, buffers) }
        end
      rescue ex : IO::Error | File::Error
        Logger.debug "File comparison failed for #{a} vs #{b}: #{ex.message}"
        false
      rescue ex
        Logger.debug "File comparison failed: #{ex.message}"
        false
      end

      private def same_contents?(a : IO, b : IO, buffers : ComparisonBuffers) : Bool
        buf_a = buffers.left
        buf_b = buffers.right
        loop do
          # A short IO#read alone does not indicate EOF or different bytes.
          read_a = read_fully(a, buf_a)
          read_b = read_fully(b, buf_b)
          return false unless read_a == read_b
          return true if read_a == 0
          return false unless buf_a[0, read_a] == buf_b[0, read_b]
        end
      end

      # Read until `slice` is full or EOF; returns the byte count (< slice
      # size only at EOF).
      private def read_fully(io : IO, slice : Bytes) : Int32
        total = 0
        while total < slice.size
          read = io.read(slice[total, slice.size - total])
          break if read == 0
          total += read
        end
        total
      end

      # Prune the directories the delete pass emptied: the parents of each
      # deleted entry, deepest first, up to (never including) `root`. Only
      # those — sweeping every empty directory under the destination removed
      # ones the sync never selected (an empty `uploads/` outside `include`,
      # a placeholder the server expects), without a line in the plan.
      # lstat throughout, so a symlinked parent is never followed or removed.
      private def prune_emptied_directories(root : String, deleted : Array(String)) : Nil
        candidates = Set(String).new
        deleted.each do |rel|
          parent = File.dirname(rel)
          until parent == "." || parent.empty? || parent == "/"
            break unless candidates.add?(parent)
            parent = File.dirname(parent)
          end
        end

        candidates.to_a.sort_by! { |rel| -rel.count('/') }.each do |rel|
          full = File.join(root, rel)
          begin
            info = File.info?(full, follow_symlinks: false)
            next unless info && info.directory?
            Dir.delete(full) if Dir.empty?(full)
          rescue File::Error | IO::Error
            next
          end
        end
      end

      # Version-control metadata directories. A source tree that is itself a
      # checkout (`public/` as a gh-pages clone or submodule) must not ship
      # its repository; every other dot-directory the build wrote is content.
      private VCS_DIRS = {".git", ".svn", ".hg", ".bzr"}

      # Walk the regular files under `root`. `dot_dirs` decides which hidden
      # directories are entered: the source side (true) deploys every one but
      # VCS metadata, because the build publishes `static/` dot-paths and the
      # deploy docs promise to ship them; the destination side (false) enters
      # only `.well-known`, so the delete pass never reaches into hidden state
      # it did not create there.
      private def each_project_file(root : String, follow_symlinks : Bool = true, dot_dirs : Bool = true, &block : String ->) : Nil
        any_project_file?(root, follow_symlinks, dot_dirs) do |file|
          block.call(file)
          false
        end
      end

      # Stop at the first match for checks that only need evidence of a file.
      # `skipped` collects the paths left out, instead of a warning for each.
      private def any_project_file?(root : String, follow_symlinks : Bool = true, dot_dirs : Bool = true, skipped : Array(String)? = nil, &block : String -> Bool) : Bool
        visited = Set(String).new
        root_real = Hwaro::Utils::PathUtils.resolved_real_path(root)
        project_root_real = Hwaro::Utils::PathUtils.resolved_real_path(Dir.current)
        visited << root_real
        walk_project_files(root, root_real, project_root_real, visited, follow_symlinks, dot_dirs, skipped: skipped, &block)
      end

      private def walk_project_files(
        dir : String,
        source_root_real : String,
        project_root_real : String,
        visited : Set(String),
        follow_symlinks : Bool,
        dot_dirs : Bool,
        linked : Bool = false,
        skipped : Array(String)? = nil,
        &block : String -> Bool
      ) : Bool
        Dir.each_child(dir) do |entry|
          full = File.join(dir, entry)
          if entry == ".DS_Store"
            # A file of that name is Finder's; a link or directory is not.
            skipped << full if skipped && !File.info?(full, follow_symlinks: false).try(&.file?)
            next
          end
          # Below a followed link lies a directory of the project, not one the
          # build wrote: its dotenv files are the project's own.
          if linked && Hwaro::Utils::PathUtils.protected_name?(entry)
            skipped ? skipped << full : Logger.warn("Skipped protected path below a symlink: #{full}")
            next
          end
          # `public/` itself may be a symlink to an external output directory.
          # Follow links that stay within that resolved source root as well as
          # links within the project; reject links that escape both boundaries
          # or lead to a file no build publishes (`.git/`, `.hwaro/`, dotenv).
          # lstat supplies the type for every ordinary file. Only follow
          # a link once its resolved target has passed the boundary check.
          entry_info = begin
            File.info?(full, follow_symlinks: false)
          rescue ex : File::Error | IO::Error
            # Preserve the source walk's failure on an unreadable entry.
            # A no-follow destination walk skips it as before.
            raise ex if follow_symlinks
            next
          end
          next unless entry_info
          link = entry_info.symlink?
          if follow_symlinks && link && link_escapes_roots?(full, source_root_real, project_root_real)
            skipped ? skipped << full : Logger.warn("Skipped symlink outside project and deploy source roots or at a protected target: #{full}")
            next
          end
          # info? follows symlinks; broken links and ELOOP entries are
          # skipped instead of crashing the deploy mid-walk.
          info = begin
            follow_symlinks && link ? File.info?(full) : entry_info
          rescue File::Error | IO::Error
            nil
          end
          next unless info
          if !follow_symlinks && link
            # Report the link itself so the delete pass can unlink a stale
            # one, without ever reading through it.
            return true if block.call(full)
            next
          end
          if info.directory?
            if entry.starts_with?(".")
              if VCS_DIRS.includes?(entry.downcase)
                skipped.try(&.<<(full))
                next
              end
              next unless dot_dirs || entry == ".well-known"
            end
            # `visited` holds the resolved ancestors of the directory being
            # walked, so a symlink cycle (public/a → public) is cut where it
            # re-enters one. Sibling aliases of the same directory
            # (`latest -> v2` next to `v2`) are each walked: deduping them
            # dropped whichever the readdir order reached last, often the
            # real directory.
            real = begin
              File.realpath(full)
            rescue File::Error | IO::Error
              next
            end
            next if visited.includes?(real)
            visited << real
            matched = walk_project_files(full, source_root_real, project_root_real, visited, follow_symlinks, dot_dirs, linked || link, skipped, &block)
            visited.delete(real)
            return true if matched
          elsif info.file?
            return true if block.call(full)
          end
        end
        false
      end

      # Both the metadata pass and staging need the same source walk.
      private def uploadable_files(source_dir : String) : {Array(String), Array(String)}
        skipped = [] of String
        files = [] of String
        any_project_file?(source_dir, skipped: skipped) do |file|
          files << file
          false
        end
        {files, skipped}
      end

      # A copy of `source_dir` a provider CLI may upload whole, or nil when it
      # may upload `source_dir` itself. aws, gsutil and az walk the tree on
      # their own and follow its links, so they would publish what
      # `each_project_file` leaves out. A tree with nothing to leave out
      # (every tree Hwaro writes) needs no copy. The files keep their times,
      # which the CLIs compare. The caller removes the copy.
      private def stage_uploadable_tree(source_dir : String, dry_run : Bool, files : Array(String), skipped : Array(String)) : String?
        return if skipped.empty?

        Logger.warn "Leaving out #{skipped.size} path(s) of #{source_dir} that must not be published: #{skipped.first(5).join(", ")}#{", …" if skipped.size > 5}"
        return if dry_run

        staged = File.join(Dir.tempdir, "hwaro-deploy-#{Random::Secure.hex(8)}")
        begin
          Dir.mkdir(staged, 0o700)
          files.each do |file|
            destination = File.join(staged, relative_to(file, source_dir))
            Utils::FileSafe.mkdir_p(File.dirname(destination))
            stage_file(File.realpath(file), destination)
          end
        rescue ex
          FileUtils.rm_rf(staged)
          raise ex
        end
        staged
      end

      private def stage_file(source : String, destination : String) : Nil
        File.link(source, destination)
      rescue File::Error
        # Another filesystem, or one without hard links.
        modified = File.info(source).modification_time
        File.copy(source, destination)
        File.utime(modified, modified, destination)
      end

      # True only for a symlink that resolves, and resolves outside both
      # roots. Dangling and looping links do not resolve at all; they fall
      # through to the `File.info?` check below and are skipped silently, as
      # they always were, instead of being reported as escaping the project.
      private def link_escapes_roots?(path : String, source_root_real : String, project_root_real : String) : Bool
        real = begin
          File.realpath(path)
        rescue File::Error | IO::Error
          return false
        end
        !Hwaro::Utils::PathUtils.publishable_project_path?(real, project_root_real) &&
          !Hwaro::Utils::PathUtils.publishable_project_path?(real, source_root_real)
      end

      # The result names the file at the destination, so `\` becomes `/` only
      # where it is a separator. On POSIX `..\..\x` is one file name, and
      # folding it wrote and deleted outside the destination.
      private def relative_to(path : String, root : String) : String
        (Hwaro::Utils::PathUtils.relative_path(path, root) || path).lstrip('/')
      end

      # True when `b` is `a` or lies under it. Both are absolute, resolved
      # paths.
      private def nested_path?(a : String, b : String) : Bool
        return false if a.empty? || b.empty?
        a = a.rstrip('/')
        b = b.rstrip('/')
        # Identical directories also count as overlap — otherwise a
        # source == destination config slips past the overlap refusal and a
        # strip_index_html target can mutate/delete the source tree.
        return true if a == b
        # `/` strips to "" and contains everything; it used to fall out as
        # "no overlap", so `path = "/"` walked (and would sync over) the
        # whole filesystem.
        return true if a.empty?
        return false if b.empty?
        b.starts_with?(a + "/")
      end
    end
  end
end
