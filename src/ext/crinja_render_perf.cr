# Render-path performance patches for the vendored Crinja runtime — kept
# here so we don't fork the library, mirroring ext/crinja_resolve_fix.cr.
#
# Every patch here is byte-compat: they change how the rendered string is
# assembled, never which bytes come out. Verified by diff -r of full output
# trees on the harsh-5000 and public-5000 benchmark corpora.
#
# Motivation (sampled on an M4 Max, harsh-5000 corpus, release build): with
# templates that iterate site-wide collections, render time is dominated by
# per-iteration allocations inside Crinja — a String.build copy per printed
# expression, a re-trim of every static text fragment on every iteration,
# and an intermediate String per nested OutputList when the page is joined.

class Crinja::Renderer
  # === 1. PrintStatement fast path ======================================
  # Upstream stringifies every printed value through Finalizer via
  # String.build, which copies the string even in the overwhelmingly common
  # case: a String (or SafeString) value, which Finalizer writes verbatim
  # (`quote` only adds quotes inside structs, never at the top level) or,
  # with autoescape on, HTML-escaped. Return the string itself (or its
  # escaped form) instead of copying it. Non-string values keep the
  # original path.
  private EMPTY_OUTPUT = RenderedOutput.new("")

  def render(node : AST::EndTagNode)
    EMPTY_OUTPUT
  end

  def render(node : AST::Note)
    EMPTY_OUTPUT
  end

  def render(node : AST::PrintStatement)
    expr = node.expression
    if expr.is_a?(AST::CallExpression) &&
       (id = expr.identifier) && id.is_a?(AST::IdentifierLiteral) &&
       id.as(AST::IdentifierLiteral).name == "super"
      return render_super(expr.as(AST::CallExpression))
    end

    result = env.evaluate(expr)
    text = print_string(result) || env.stringify(result)
    text.empty? ? EMPTY_OUTPUT : RenderedOutput.new(text)
  rescue ex : Crinja::Error
    ex.at(node) unless ex.has_location?
    raise ex
  end

  # Shared with the simple listing loop below. Non-strings need the full
  # finalizer and, for undefined values, the evaluator's error location.
  def print_string(result : Value) : String?
    case raw = result.raw
    when SafeString
      raw.to_s
    when String
      env.context.autoescape? ? Crinja::Markup.escape(raw) : raw
    end
  end

  # === 2. FixedString trim memoization ==================================
  # Static template text is re-trimmed (allocating a fresh String) every
  # time its node renders — for a loop body that means once per iteration,
  # for a listing template once per page per item. The trim result depends
  # only on the node and the two config flags, so cache the RenderedOutput
  # on the node keyed by those flags. RenderedOutput is immutable, so
  # sharing one instance across OutputLists (and across fibers — the write
  # is an idempotent benign race) is safe.
  def render(node : AST::FixedString)
    trim_blocks = env.config.trim_blocks
    lstrip_blocks = env.config.lstrip_blocks

    if (cached = node.__trim_cache) && cached[0] == trim_blocks && cached[1] == lstrip_blocks
      return cached[2]
    end

    output = RenderedOutput.new Crinja::Renderer.trim_text(node, trim_blocks, lstrip_blocks)
    node.__trim_cache = {trim_blocks, lstrip_blocks, output}
    output
  rescue ex : Crinja::Error
    ex.at(node) unless ex.has_location?
    raise ex
  end

  # === 3. Streaming OutputList join =====================================
  # Upstream joins nested lists with `io << node.value`, which builds the
  # entire nested subtree (e.g. a for-loop's whole output) into an
  # intermediate String before copying it into the parent — every level of
  # nesting re-copies the page. Recurse with the IO instead so bytes are
  # written exactly once. BlockOutput#value must still be called eagerly
  # (it raises on unresolved placeholders), which `else` covers.
  abstract class Output
    def rendered_bytesize : Int32
      value.bytesize
    end
  end

  # Each child contributes one output, including empty delimiters.
  def render(nodes : Array(AST::TemplateNode))
    OutputList.new(nodes.size).tap do |output|
      nodes.each { |node| output << render(node) }
    end
  end

  class OutputList < Output
    def initialize(size : Int32 = 0)
      @nodes = Array(Output).new(size)
    end

    def rendered_bytesize : Int32
      nodes.sum(0, &.rendered_bytesize)
    end

    def value : String
      return "" if nodes.empty?
      return nodes.first.value if nodes.size == 1
      String.build(rendered_bytesize) { |io| value(io) }
    end

    def value(io : IO)
      # Every Output subclass defines `value(io)`, so dispatching to it
      # streams uniformly: OutputList recurses, RenderedOutput writes its
      # string, and BlockOutput either streams its resolved subtree (patch 7)
      # or raises through `value` exactly as upstream does when unresolved.
      nodes.each(&.value(io))
    end

    # === 4. Block-free subtree pruning ==================================
    # `resolve_block_stubs` walks the entire nested output tree of every
    # rendered page via `each_block`, even though block placeholders only
    # exist where `{% block %}` tags rendered — never inside a for-loop's
    # thousands of per-iteration lists. Track transitively whether a list
    # (or any descendant) holds a BlockOutput at append time, and skip
    # block-free subtrees during the walk. Appends only happen while a
    # subtree is being built (outputs are returned upward fully formed),
    # so the flag is final by the time each_block runs.
    @has_blocks = false

    def has_blocks? : Bool
      @has_blocks
    end

    def <<(output)
      nodes << output.not_nil! # ameba:disable Lint/NotNil -- mirrors the upstream `<<`

      case output
      when BlockOutput
        blocks << output
        @has_blocks = true
      when OutputList
        @has_blocks ||= output.has_blocks?
      end
    end

    def each_block(&iterator : BlockOutput -> _)
      return unless @has_blocks

      blocks.each do |block|
        iterator.call(block)
      end

      nodes.each do |node|
        if node.is_a?(OutputList)
          node.each_block(&iterator)
        end
      end
    end
  end
end

class Crinja::AST::FixedString
  # See "FixedString trim memoization" in ext/crinja_render_perf.cr.
  # `::Tuple` — inside the Crinja namespace a bare `Tuple` resolves to
  # `Crinja::Tuple`, which is not generic.
  property __trim_cache : ::Tuple(Bool, Bool, Crinja::Renderer::RenderedOutput)?
end

# === 5+6. Loop-invariant fragment caching & iteration scope reuse =========
#
# Both patches key off the same static property of a for-loop, which we call
# a *closed* body: every identifier the body (and the optional `if`
# condition) reads is bound by the loop itself (the item variables or
# `loop`), the body contains no nested tags other than `if`/`elif`/`else`
# with equally closed conditions, and no calls/filters/tests.
# Such a body can neither observe per-page state nor capture the iteration
# context (no `{% block scoped %}`, no macro definitions, no callables), so:
#
# 5. Fragment cache — the loop's entire output is a pure function of
#    (loop AST node, collection contents, autoescape). Listing templates
#    like `{% for p in site.pages %}<li>{{ p.title }}</li>{% endfor %}`
#    re-render byte-identical output once per page; on the harsh-5000
#    corpus that loop alone accounts for most of the render phase. Cache
#    the flattened output per (tag node, collection object, autoescape) on
#    the environment. Correctness leans on two facts: hwaro converts
#    site/section collections to Crinja arrays once per build (stable
#    object identity ⇒ stable contents — the site is frozen during
#    render), and each render worker owns its env exclusively (no
#    concurrent mutation; the env — and so the cache — lives for a single
#    render pass). Entries pin their tag node and collection array, so an
#    object_id can never be recycled into a false hit. The cache is
#    size-capped: loops over per-page collections (`{% for t in p.tags %}`)
#    insert entries that never hit again, so past the cap we render
#    normally instead of inserting.
#
# 6. Scope reuse — upstream run_loop allocates a fresh Context (scope Hash,
#    macros Hash, four CallStacks) plus a bindings Hash per iteration. For
#    a closed body nothing can retain the iteration context beyond its
#    iteration, so one Context reused across iterations (item vars simply
#    overwritten by unpack) is observationally identical. Non-closed
#    bodies keep the allocating path.
#
# Byte-compat verified like patches 1-4: diff -r of full output trees on
# harsh-5000, public-5000 and docs, plus a loop-shape torture site.
class Crinja
  # Only the builder's immutable section lists opt in. A new array for
  # each sibling defeats the whole-loop cache, but its rows are identical
  # to those in the shared source, except for the omitted current page.
  record SectionPages, items : Array(Value), source : Array(Value), omitted : Int32
  property __section_pages : SectionPages?

  # One scratch buffer per render worker, never shared with imports or
  # nested render calls. A large outlier must not pin its storage in serve.
  @page_buffer : IO::Memory?

  def page_buffer : IO::Memory
    if (buffer = @page_buffer) && buffer.bytesize <= 1_048_576
      buffer.clear
      return buffer
    end
    @page_buffer = IO::Memory.new(4096)
  end

  # Retain only the last simple section loop per worker. Pin the source
  # and tag themselves so a rebuilt section or template cannot hit by ID.
  class SectionRows
    getter source : Array(Value)
    getter tag : AST::TagNode
    getter escape : Bool
    getter rows : Array(String?)
    getter total_bytes : Int64?
    getter packed : String?
    getter offsets : Array(Int32)?

    # Once every row exists, two writes can emit any sibling's listing.
    # Bound the extra copy and avoid it for small or sparse sections.
    def complete(total : Int64) : Nil
      @total_bytes = total
      return unless 16 <= @rows.size <= 16_384 && total <= 1_048_576
      offsets = Array(Int32).new(@rows.size + 1)
      offsets << 0
      @packed = String.build(total.to_i) do |io|
        @rows.each do |row|
          io << row
          offsets << io.bytesize
        end
      end
      @offsets = offsets
    end

    def initialize(@source, @tag, @escape)
      @rows = Array(String?).new(@source.size, nil)
    end
  end

  @section_rows : SectionRows?

  def section_rows(source : Array(Value), tag : AST::TagNode) : SectionRows
    escape = context.autoescape?
    if cached = @section_rows
      return cached if cached.source.same?(source) && cached.tag.same?(tag) && cached.escape == escape
    end
    @section_rows = SectionRows.new(source, tag, escape)
  end

  # Fragment cache: {tag node id, collection array id, autoescape} →
  # flattened output. Lazy so envs that never render a cacheable loop pay
  # nothing.
  getter __for_fragment_cache : Hash(::Tuple(UInt64, UInt64, Bool), Crinja::Tag::For::FragmentEntry) do
    Hash(::Tuple(UInt64, UInt64, Bool), Crinja::Tag::For::FragmentEntry).new
  end
end

class Crinja::AST::TagNode
  # Memoized closed-body verdict for for-loops (see ext/crinja_render_perf.cr).
  # The verdict is a pure function of this node's own subtree and arguments,
  # so computing it once is safe.
  property __closed_body : Bool?
end

class Crinja::Tag::For
  # Insert-stop cap for the fragment cache. Site-wide listing loops need a
  # handful of entries; loops over per-page collections would otherwise
  # insert one dead entry per page.
  FRAGMENT_CACHE_MAX = 128

  # An entry pins `tag` and `collection` so their object_ids stay valid for
  # the cache's lifetime (a single render pass).
  record FragmentEntry,
    tag : Crinja::AST::TagNode,
    collection : Array(Crinja::Value),
    output : Crinja::Renderer::RenderedOutput

  def interpret_output(renderer : Renderer, tag_node : TagNode)
    env = renderer.env
    item_vars, collection_expr, if_expr, recursive = parsed_for_arguments(tag_node, env.config)

    collection = env.evaluator.value(collection_expr)

    closed = !recursive && closed_loop?(tag_node, item_vars, if_expr, env.config)

    cache = nil
    key = {0_u64, 0_u64, false}
    raw = collection.raw
    if closed && raw.is_a?(Array(Value))
      key = {tag_node.object_id, raw.object_id, env.context.autoescape?}
      cache = env.__for_fragment_cache
      if entry = cache[key]?
        return entry.output
      end
      cache = nil if cache.size >= FRAGMENT_CACHE_MAX

      if !if_expr && item_vars.size == 1 && !raw.empty? && raw.first.raw.is_a?(Dictionary)
        section = env.__section_pages
        section = nil unless section && section.items.same?(raw)
        runner = Runner.new(renderer, tag_node, item_vars)
        if listing = runner.render_listing(raw, section)
          cache[key] = FragmentEntry.new(tag_node, raw, listing) if cache && listing.is_a?(Renderer::RenderedOutput)
          return listing
        end
      end
    end

    runner ||= Runner.new(renderer, tag_node, item_vars)
    if if_expr
      collection = ConditionalIterator.new(collection.each, if_expr, env, item_vars)
    end

    if recursive
      looper = ForLoop::Recursive.new runner, collection
    else
      looper = ForLoop.new collection
    end

    result = closed ? runner.run_loop_with_reused_scope(looper) : runner.run_loop(looper)

    output = if looper.index == 0
               # no items were processed, render else branch (a closed body
               # has no `else` tag, so for `closed` this renders empty —
               # deterministic, and safe to cache like any other output)
               runner.render_else
             else
               result
             end

    if cache
      flat = Renderer::RenderedOutput.new(output.value)
      cache[key] = FragmentEntry.new(tag_node, raw.as(Array(Value)), flat)
      return flat
    end

    output
  end

  # A loop is closed when its body and `if` condition read nothing but the
  # loop's own bindings. Memoized on the tag node.
  private def closed_loop?(tag_node : TagNode, item_vars : Array(String), if_expr : AST::ExpressionNode?, config : Config) : Bool
    cached = tag_node.__closed_body
    return cached unless cached.nil?

    bound = item_vars.dup << LOOP_VARIABLE
    verdict = closed_nodes?(tag_node.block.children, bound, config) &&
              (if_expr.nil? || closed_expression?(if_expr, bound))
    tag_node.__closed_body = verdict
    verdict
  end

  private def closed_nodes?(nodes : Array(AST::TemplateNode), bound : Array(String), config : Config) : Bool
    nodes.all? { |node| closed_node?(node, bound, config) }
  end

  private def closed_node?(node : AST::TemplateNode, bound : Array(String), config : Config) : Bool
    case node
    when AST::FixedString, AST::Note, AST::EndTagNode
      true
    when AST::NodeList
      closed_nodes?(node.children, bound, config)
    when AST::PrintStatement
      closed_expression?(node.expression, bound)
    when AST::TagNode
      # `if` only reads its conditions and renders a branch: it binds and
      # captures nothing, so it is closed when its conditions and branches
      # are (`{% if loop.index <= 10 %}<li>{{ p.title }}</li>{% endif %}`).
      # Every other tag (for/set/block/macro/filter/include/…) can bind or
      # mutate state, capture the context or reach other templates, and
      # disqualifies the loop.
      node.name == "if" && closed_if?(node, bound, config)
    else
      false
    end
  end

  # `elif`/`else` are children of the `if` node, so they are only accepted
  # here: a for-loop's own `else` still disqualifies (see interpret_output).
  private def closed_if?(node : TagNode, bound : Array(String), config : Config) : Bool
    return false unless closed_condition?(node, bound, config)

    node.block.children.all? do |child|
      if child.is_a?(TagNode) && child.name == "elif"
        closed_condition?(child, bound, config)
      elsif child.is_a?(TagNode) && child.name == "else"
        true
      else
        closed_node?(child, bound, config)
      end
    end
  end

  private def closed_condition?(node : TagNode, bound : Array(String), config : Config) : Bool
    closed_expression?(Tag::If.parsed_condition(node, config), bound)
  rescue Crinja::Error
    # A malformed condition raises when (if ever) its branch is reached;
    # the analysis must not raise it earlier, so the loop just stays open.
    false
  end

  private def closed_expression?(expr : AST::ExpressionNode, bound : Array(String)) : Bool
    case expr
    when AST::IdentifierLiteral
      bound.includes?(expr.name)
    when AST::StringLiteral, AST::IntegerLiteral, AST::FloatLiteral,
         AST::BooleanLiteral, AST::NullLiteral, AST::Empty
      true
    when AST::MemberExpression
      # `.member` names are not variable reads — only the receiver is.
      closed_expression?(expr.identifier, bound)
    when AST::IndexExpression
      closed_expression?(expr.identifier, bound) && closed_expression?(expr.argument, bound)
    when AST::SliceExpression
      closed_expression?(expr.identifier, bound) &&
        {expr.start, expr.stop, expr.step}.all? { |part| part.nil? || closed_expression?(part, bound) }
    when AST::BinaryExpression
      closed_expression?(expr.left, bound) && closed_expression?(expr.right, bound)
    when AST::ComparisonExpression
      closed_expression?(expr.left, bound) && closed_expression?(expr.right, bound)
    when AST::UnaryExpression
      closed_expression?(expr.right, bound)
    when AST::SplashOperator
      closed_expression?(expr.right, bound)
    when AST::Expressions, AST::ExpressionList, AST::IdentifierList,
         AST::ArrayLiteral, AST::TupleLiteral
      expr.children.all? { |child| closed_expression?(child, bound) }
    when AST::DictLiteral
      expr.children.all? { |k, v| closed_expression?(k, bound) && closed_expression?(v, bound) }
    when AST::ConditionalExpression
      closed_expression?(expr.test, bound) && closed_expression?(expr.if_true, bound) &&
        ((if_false = expr.if_false).nil? || closed_expression?(if_false, bound))
    else
      # CallExpression / FilterExpression / TestExpression may reach
      # functions, filters or macros (free names, possibly impure).
      # ValuePlaceholder is mutated by the filter-tag machinery. Unknown
      # node kinds fail closed.
      false
    end
  end

  # The rows live for the whole pass. The one unrendered slot can be
  # filled by a later page, so keep the omission with this output.
  class SectionOutput < Renderer::Output
    getter rendered_bytesize : Int32

    def initialize(@cache : Crinja::SectionRows, @omitted : Int32, @rendered_bytesize : Int32)
    end

    def value : String
      String.build(rendered_bytesize) { |io| value(io) }
    end

    def value(io : IO)
      if (packed = @cache.packed) && (offsets = @cache.offsets)
        io.write(packed.to_slice[0, offsets[@omitted]])
        io.write(packed.to_slice[offsets[@omitted + 1]..])
        return
      end
      @cache.rows.each_with_index do |row, index|
        io << row if index != @omitted && row
      end
    end
  end

  class Runner
    # Each page's section.pages excludes that page, so the collection cache
    # misses even when only one row differs. For literal text interleaved
    # with {{ item.field }} strings, write straight into one buffer. Only
    # plain dictionaries and string values are read here: no callbacks or
    # scope changes to replay if a later row needs the normal evaluator.
    def render_listing(items : Array(Value), section : SectionPages?) : (Renderer::RenderedOutput | SectionOutput)?
      if section
        return unless section.source.size == items.size + 1
        cache = @renderer.env.section_rows(section.source, @tag_node)
        omitted = cache.rows[section.omitted]
        # A complete cache already proved this loop is a simple listing.
        if omitted && (total = cache.total_bytes)
          return SectionOutput.new(cache, section.omitted, (total - omitted.bytesize).to_i)
        end
      end

      parts = Array(String | Renderer::RenderedOutput).new(@tag_node.block.children.size)
      @tag_node.block.children.each do |node|
        case node
        when AST::FixedString
          parts << @renderer.render(node)
        when AST::PrintStatement
          expr = node.expression
          return unless expr.is_a?(AST::MemberExpression)
          receiver = expr.identifier
          return unless receiver.is_a?(AST::IdentifierLiteral) && receiver.name == @item_vars.first
          parts << expr.member.name
        when AST::Note, AST::EndTagNode
          # Both render as empty strings.
        else
          return
        end
      end

      if section && cache
        rows = cache.rows
        size = 0
        items.each_with_index do |item, i|
          return unless item.raw.is_a?(Dictionary)
          # Only evaluate rows that occur in this listing. The omitted
          # item may lack a field that the template requires.
          index = i < section.omitted ? i : i + 1
          row = rows[index] ||= String.build do |io|
            return unless write_listing_row(io, item, parts)
          end
          size += row.bytesize
        end
        # A successful pass covers every row except this page. Only
        # publish the sum once a sibling has supplied that last row.
        cache.complete(size.to_i64 + omitted.bytesize) if omitted
        return SectionOutput.new(cache, section.omitted, size)
      end

      text = String.build do |io|
        items.each do |item|
          return unless item.raw.is_a?(Dictionary)
          return unless write_listing_row(io, item, parts)
        end
      end
      Renderer::RenderedOutput.new(text)
    end

    private def write_listing_row(io, item, parts) : Bool
      parts.each do |part|
        if part.is_a?(String)
          value = Resolver.resolve_attribute(part, item)
          io << (@renderer.print_string(value) || return false)
        else
          io << part.value
        end
      end
      true
    end

    # Allocation-light run_loop for closed bodies: one Context for the
    # whole loop instead of one per iteration. `unpack` overwrites the
    # item variables in place; nothing in a closed body can retain the
    # context beyond its iteration (no blocks, macros or callables), and
    # the iterator advances outside the scope exactly as upstream does.
    def run_loop_with_reused_scope(looper)
      env = @renderer.env
      iteration_scope = Context.new(env.context)
      iteration_scope[LOOP_VARIABLE] = Value.new(looper)

      Renderer::OutputList.new.tap do |output|
        looper.each do |value|
          env.with_scope(iteration_scope) do |context|
            context.unpack @item_vars, value
            output << render_children
          end
        end
      end
    end
  end
end

# === 7. Block placeholders hold their subtree, not a materialized String ===
# `resolve_block_stubs` rendered each `{% block %}` and immediately flattened
# it with `output.value` — a String.build of the ENTIRE block. For a page
# whose body is one `{% block body %}` (what `{% extends %}` layouts always
# produce) that is a full copy of the page, allocated and thrown away purely
# so the parent list could copy it again into the final page string. On the
# harsh-5000 corpus, where each page is ~400 KB, that was ~2 GB of pointless
# allocation and memcpy per build.
#
# Keeping the rendered `Output` and streaming it at join time removes the
# intermediate entirely. Deferring is safe because the block's output is inert
# by then: `resolve_block_stubs` recurses into it first, so its own nested
# placeholders are already resolved, and nothing in `value(io)` reads the
# render scope the block was produced under.
class Crinja::Renderer
  class BlockOutput < Output
    @resolved_output : Output?

    # Overload of the upstream `resolve(String)`; `resolve("")` still lands
    # on that one.
    def resolve(output : Output)
      @resolved_output = output
    end

    def resolved?
      !@output.nil? || !@resolved_output.nil?
    end

    def rendered_bytesize : Int32
      if resolved = @resolved_output
        resolved.rendered_bytesize
      else
        value.bytesize
      end
    end

    def value : String
      if resolved = @resolved_output
        return resolved.value
      end
      raise "block placeholder not resolved #{name}" unless resolved?

      @output.not_nil! # ameba:disable Lint/NotNil -- mirrors the upstream accessor
    end

    def value(io)
      if resolved = @resolved_output
        resolved.value(io)
      else
        io << value
      end
    end
  end

  # Upstream body, with `placeholder.resolve(output.value)` replaced by the
  # streaming `placeholder.resolve(output)`. Everything else — including the
  # deliberate rebinding of `output` inside the loop — is verbatim.
  private def resolve_block_stubs(output, block_names = Array(String).new)
    output.each_block do |placeholder|
      name = placeholder.name
      unless block_names.includes?(name)
        block_chain = @blocks[name]

        if block_chain.size > 0
          block = block_chain.first

          scope = env.context
          unless (original_scope = placeholder.scope).nil?
            scope = original_scope
          end

          env.with_scope(scope) do
            env.context.block_context = {name: name, index: 0}

            output = render(block)

            block_names << name
            resolve_block_stubs(output, block_names)

            block_names.pop

            env.context.block_context = nil
          end

          placeholder.resolve(output)
        end
      end

      placeholder.resolve("") unless placeholder.resolved?
    end
  end
end

# === 8. Presized page buffer ==========================================
# Use the resolved tree to size this page instead of guessing from the last
# page rendered by the template. The IO overload still streams directly.
class Crinja::Template
  def render(bindings = nil) : String
    # Passing the environment directly already supplies the active scope.
    return render_string if bindings.is_a?(Crinja)
    env.with_scope(bindings) { render_string }
  end

  private def render_string : String
    Renderer.new(self).render(self)
  rescue ex : Crinja::Error
    ex.template ||= self
    raise ex
  end
end

# Per-render hash construction without the growth ladder.
#
# Every page render copied its ~100 template variables into the new
# context's scope with `merge!` — insert by insert into an empty Hash, which
# reallocates its entry table at 8, 16, 32, 64 and 128 entries. The last two
# tables are past bdwgc's small-object limit, so each one takes the global
# allocation lock and counts toward the next collection: with N render
# workers that lock is where they queue. `Hash#dup` copies the finished
# table in one allocation; same entries, same order.
#
# `Crinja.dictionary` (every `Value.new(hash)`: the `page`, `section`,
# `toc`… objects built per page) had the same ladder with 72-byte entries.
# Sized up front it allocates once. Small dictionaries keep the stock path:
# a presized Hash starts at 8 entries, twice what a 3-key one needs.
class Crinja
  # A freshly built page scope can be consumed once.
  record OwnedBindings, values : Variables

  def with_scope(bindings : OwnedBindings, &)
    ctx = Context.new(context)
    ctx.adopt_scope(bindings.values)
    with_scope(ctx) { |c| yield c }
  end

  # The page owns these bindings and keeps them stable for the duration
  # of a synchronous shortcode or layout render. Ordinary callers still get
  # an eager copy, since they may change their hash while rendering.
  record BorrowedBindings, values : Variables

  def with_scope(bindings : BorrowedBindings, &)
    ctx = Context.new(context)
    ctx.borrow_scope(bindings.values)
    with_scope(ctx) { |c| yield c }
  end

  def with_scope(bindings : Variables, &)
    ctx = Context.new(context)
    ctx.adopt_scope(bindings.dup)
    with_scope(ctx) { |c| yield c }
  end

  def self.dictionary(object : Hash) : Dictionary
    dict = object.size > 8 ? Dictionary.new(initial_capacity: object.size) : Dictionary.new
    object.each { |key, value| dict[Value.new(key)] = Value.new value }
    dict
  end
end

class Crinja::Util::ScopeMap(K, V)
  # Replace this (still empty) scope's table with `scope`, which the caller
  # hands over: it must not be shared with anything else.
  def adopt_scope(scope : Hash(K, V)) : Nil
    @scope = scope
  end
end

class Crinja::Context
  @borrowed = false

  def borrow_scope(bindings : Variables) : Nil
    @scope = bindings
    @borrowed = true
  end

  # ScopeMap delegates all mutations (including merge!, delete and clear)
  # to scope. Detach there, since scope and session_bindings also expose
  # the mutable hash directly. Reads during resolution need only @scope.
  def scope : Variables
    if @borrowed
      @scope = @scope.dup
      @borrowed = false
    end
    @scope
  end

  def [](key : String) : Value
    @scope.fetch(key) { parent.try(&.[key]) || undefined }
  end

  def has_key?(key : String)
    @scope.has_key?(key) || parent.try(&.has_key?(key))
  end
end
