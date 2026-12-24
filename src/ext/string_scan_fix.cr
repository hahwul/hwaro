# Patch for the stdlib's string search — kept here with the other vendored
# fixes. Only Crystal 1.22.0 has the bug (1.22.1 fixed it).
#
# `gsub(String, …)` and `scan(String)` step over a match by its length without
# checking that the text goes on that far. A match near the end made them read
# as many bytes past the string as the pattern is long: a long pattern (the
# path in an I/O error) could end the process, and a second match in that
# memory would have been copied into the result.
{% if compare_versions(Crystal::VERSION, "1.22.0") == 0 %}
  class String
    private def scan_byte_index(search : String, offset = 0, & : Int32 ->) : Nil
      pointer = head_pointer = to_unsafe + offset
      hash_end_pointer = pointer + search.bytesize
      end_pointer = to_unsafe + bytesize
      hash = 0u32
      return if hash_end_pointer > end_pointer
      while pointer < hash_end_pointer
        hash = hash &* PRIME_RK &+ pointer.value
        pointer += 1
      end

      search_hash = 0u32
      search.each_byte do |b|
        search_hash = search_hash &* PRIME_RK &+ b
      end
      pow = PRIME_RK &** search.bytesize

      while true
        if hash == search_hash && head_pointer.memcmp(search.to_unsafe, search.bytesize) == 0
          yield offset
          offset += search.bytesize

          return unless pointer + search.bytesize <= end_pointer
          search.bytesize.times do
            hash = hash &* PRIME_RK &+ pointer.value &- pow &* head_pointer.value
            pointer += 1
            head_pointer += 1
          end

          next
        end

        return if pointer >= end_pointer

        hash = hash &* PRIME_RK &+ pointer.value &- pow &* head_pointer.value
        pointer += 1
        head_pointer += 1
        offset += 1
      end
    end
  end
{% end %}
