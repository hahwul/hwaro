# Patch for the stdlib YAML parser: what an alias may refer to, and how much
# all of them together may add.
#
# - An alias inside the node it names (`x: &a [*a]`) builds a cyclic value.
#   `Utils::Nesting` stops hwaro's own walks over one, but the parser itself
#   compares mapping keys with `YAML::Any#==`, which has no cycle check:
#   `{*a : 1, *b : 2}` over two such values overflowed the stack inside
#   `YAML.parse`. Crystal cannot rescue that, so 40 bytes of front matter
#   killed every command that read the page.
# - The stdlib limits aliases to ten per anchor, whatever they stand for, and
#   unused anchors raise that limit. 50 KB of `{<<: *m}` over one big map
#   copied it thousands of times and took gigabytes.
#
# So the parser weighs every anchored node (its nodes and scalar bytes, its
# own aliases expanded) and charges that weight for each alias. Documents
# without aliases are never limited.
#
# Remove when: upstream rejects cyclic aliases and limits by expanded size.

require "yaml"

class YAML::PullParser
  # Ten megabytes of text, or a million small nodes.
  HWARO_MAX_ALIASED_WEIGHT = 10_000_000_i64
  HWARO_NODE_WEIGHT        =         10_i64

  @hwaro_weight : Int64 = 0_i64
  @hwaro_aliased : Int64 = 0_i64
  @hwaro_open = [] of {String?, Int64}
  # Weight per anchor; nil while its node is still open.
  @hwaro_weights = {} of String => Int64?

  def read_next : EventKind
    kind = previous_def
    hwaro_weigh(kind)
    kind
  end

  private def hwaro_weigh(kind : EventKind) : Nil
    case kind
    when .sequence_start?, .mapping_start?
      name = @anchor
      @hwaro_open << {name, @hwaro_weight}
      @hwaro_weights[name] = nil if name
      @hwaro_weight += HWARO_NODE_WEIGHT
    when .sequence_end?, .mapping_end?
      name, start = @hwaro_open.pop
      @hwaro_weights[name] = @hwaro_weight - start if name
    when .scalar?
      weight = HWARO_NODE_WEIGHT + @event.data.scalar.length
      @hwaro_weight += weight
      @anchor.try { |anchor| @hwaro_weights[anchor] = weight.to_i64 }
    when .alias?
      name = @anchor
      return unless name && @hwaro_weights.has_key?(name)
      weight = @hwaro_weights[name]
      raise "Alias '*#{name}' refers to the node that contains it" unless weight
      @hwaro_weight += weight
      @hwaro_aliased += weight
      raise "Aliases expand to too much data" if @hwaro_aliased > HWARO_MAX_ALIASED_WEIGHT
    end
  end
end
