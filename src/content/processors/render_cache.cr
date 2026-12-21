# Process-wide render memos shared by parallel workers. Limit both the
# retained string bytes and the number of hash entries: even an empty
# render or a failed tokenization needs a key and a slot.
class Hwaro::Content::Processors::RenderCache(T)
  @entries = {} of String => T
  @bytes = 0_i64
  @mutex = Mutex.new

  def initialize(@max_entries : Int32, @max_bytes : Int64)
  end

  def clear : Nil
    @mutex.synchronize do
      @entries.clear
      @bytes = 0_i64
    end
  end

  # A nil key bypasses the memo. A nil result is a valid cache hit.
  def fetch(key : String?, & : -> T) : T
    return yield unless key && @max_entries > 0
    @mutex.synchronize do
      return @entries[key] if @entries.has_key?(key)
    end

    # Never hold the lock while rendering. Two workers may miss the same
    # key, but only the first insertion should count towards the budget.
    value = yield
    size = entry_bytes(key, value)
    return value if size > @max_bytes
    @mutex.synchronize do
      return value if @entries.has_key?(key)
      while @entries.size >= @max_entries || @bytes + size > @max_bytes
        oldest, previous = @entries.shift
        @bytes -= entry_bytes(oldest, previous)
      end
      @entries[key] = value
      @bytes += size
    end
    value
  end

  private def entry_bytes(key : String, value : T) : Int64
    key.bytesize.to_i64 + (value.try(&.bytesize) || 0)
  end
end
