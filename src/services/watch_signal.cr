# A save notification can wake the watcher early. It never supplies paths
# to the build. A timeout, an untracked directory or a lost event still
# leads to the ordinary snapshot diff on the polling schedule.
module Hwaro::Services
  class WatchSignal
    {% if flag?(:linux) %}
      private lib LibInotify
        fun inotify_init1(flags : Int32) : Int32
        fun inotify_add_watch(fd : Int32, path : UInt8*, mask : UInt32) : Int32
      end

      # Only watch directories. Editors save either by closing a file after
      # writing or by renaming a temporary file over the original.
      private CLOSE_WRITE = 0x00000008_u32
      private MOVED_TO    = 0x00000080_u32
      private ONLY_DIR    = 0x01000000_u32
      private NO_FOLLOW   = 0x02000000_u32
      private MASK        = CLOSE_WRITE | MOVED_TO | ONLY_DIR | NO_FOLLOW
      private MAX_DIRS    = 1024
    {% end %}

    @buffer = Bytes.new(8192)

    private def initialize(@io : IO::FileDescriptor)
    end

    def self.open?(paths : Iterator(String), interval : Time::Span) : self?
      {% if flag?(:linux) %}
        fd = LibInotify.inotify_init1(LibC::O_NONBLOCK | LibC::O_CLOEXEC)
        return if fd < 0

        # A single descriptor covers the parents of already tracked files.
        # Skip the project root: build receipts and unrelated writes there
        # would wake the watcher continually. Bound kernel resources even
        # when every page has its own directory.
        seen = Set(String).new
        watched = false
        last = ""
        paths.each do |path|
          next unless slash = path.to_slice.rindex('/'.ord.to_u8)
          next if slash == 0
          next if last.bytesize == slash && path.starts_with?(last)
          dir = path.byte_slice(0, slash)
          last = dir
          next if dir == "." || !seen.add?(dir)
          result = LibInotify.inotify_add_watch(fd, dir, MASK)
          watched = true if result >= 0
          break if seen.size >= MAX_DIRS
        end
        unless watched
          LibC.close(fd)
          return
        end

        # Crystal assumes an anonymous inotify descriptor is a blocking
        # regular file when it adopts it. Restore nonblocking mode so the
        # scheduler can enforce the polling deadline even in a quiet tree.
        io = IO::FileDescriptor.new(fd, close_on_finalize: false)
        IO::FileDescriptor.set_blocking(fd, false)
        io.read_timeout = interval
        io.close_on_finalize = true
        new(io)
      {% end %}
    rescue IO::Error
      {% if flag?(:linux) %}
        LibC.close(fd) if fd && fd >= 0
      {% end %}
      nil
    end

    def wait : Bool
      raise IO::EOFError.new if @io.read(@buffer) == 0
      true
    rescue IO::TimeoutError
      false
    end

    def close : Nil
      @io.close
    rescue IO::Error
      # Notification failures must not stop polling.
    end
  end
end
