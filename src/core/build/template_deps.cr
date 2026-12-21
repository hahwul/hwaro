# Static dependency graph between templates.
#
# Scans template sources for literal `{% extends %}`, `{% include %}`,
# `{% import %}`, and `{% from %}` references, plus shortcode invocations,
# and answers two questions the incremental machinery needs:
#
#   1. Which templates does a page's entry template transitively pull in?
#      (`closure_hash` — stored per page in the build cache so editing a
#      partial only invalidates the pages that actually render it)
#   2. Given a set of edited templates, which templates are affected?
#      (`dependents_closure` — drives selective re-render in `hwaro serve`)
#
# Correctness over cleverness: any reference the scanner cannot resolve
# statically (a variable include, a candidate list, …) marks the graph
# `dynamic?`, and callers fall back to the previous invalidate-everything
# behavior.

require "digest/md5"
require "../../utils/byte_scan"
require "set"

module Hwaro
  module Core
    module Build
      class TemplateDeps
        # `{% extends "base.html" %}`, `{% include 'partials/head.html' %}`,
        # `{% import "macros.html" as m %}`, `{% from "macros.html" import x %}`
        #
        # `\b\s*` (not `\s+`) after the keyword: Crinja happily parses
        # `{% include"x.html" %}` with no space, and a tag this regex fails
        # to see entirely never reaches the safe `dynamic?` fallback —
        # it just silently drops the dependency edge and the included
        # template's edits stop re-rendering its dependents during serve.
        REFERENCE_TAG_RE = /\{%-?\s*(extends|include|import|from)\b\s*(.+?)\s*-?%\}/m

        # Per-tag argument shapes where the template name is a plain string
        # literal. The literal must account for the ENTIRE argument (modulo
        # the tag's own keywords) — a leading literal in an expression like
        # `{% include "partials/" ~ name %}` must NOT count as static.
        INCLUDE_ARG_RE = /\A\s*(?:"([^"]+)"|'([^']+)')\s*(?:ignore\s+missing\s*)?(?:with(?:out)?\s+context\s*)?\z/
        IMPORT_ARG_RE  = /\A\s*(?:"([^"]+)"|'([^']+)')\s+as\s+\w+\s*(?:with(?:out)?\s+context\s*)?\z/
        FROM_ARG_RE    = /\A\s*(?:"([^"]+)"|'([^']+)')\s+import\s+.+\z/m

        # True when any reference could not be resolved statically — the
        # graph is incomplete and callers must treat every template change
        # as affecting every page.
        def dynamic? : Bool
          !@dynamic_templates.empty?
        end

        # The templates holding such a reference (see `reaches_dynamic?`).
        @dynamic_templates : Set(String)

        # Bare names of user shortcode templates (templates/shortcodes/*).
        getter shortcode_names : Array(String)

        # Markdown render-hook templates (templates/hooks/render-*). They
        # shape the body of every page, so their closures (a partial a hook
        # includes, too) belong to every page's `closure_hash`.
        @hook_templates : Array(String)

        # Literal references the snapshot loader cannot serve — `./`-prefixed
        # names, names that keep a non-template extension (never loadable by
        # the snapshot glob), and exact-extension refs to a shadowed variant
        # (`foo.j2` while `foo.html` won the snapshot slot). The render reads
        # these files from DISK via the loader fallback, so their edits are
        # invisible to both the snapshot templates hash and this graph. The
        # graph is marked dynamic whenever this set is non-empty; the builder
        # additionally folds these files' disk contents into the global
        # templates checksum so editing one invalidates the cache (see
        # `fold_snapshot_escaping_refs` in phases/initialize.cr).
        getter snapshot_escaping_refs : Set(String)

        @direct : Hash(String, Set(String))
        @content_hashes : Hash(String, String)
        @closures : Hash(String, Set(String))
        @closure_hashes : Hash(String, String)
        @shortcode_usage_patterns : Hash(String, Regex)
        # @closures and @closure_hashes fill lazily, and parallel render
        # workers reach them through cache.update → closure_hash — an
        # unsynchronized Hash insert under -Dpreview_mt.
        @lazy_mutex : Mutex

        # `template_paths` maps each snapshot name to the source file that
        # won its slot ("partials/nav" => "templates/partials/nav.html");
        # it's what detects shadowed-variant references. Callers without a
        # snapshot (tests) may omit it — shadow detection is then skipped.
        def initialize(templates : Hash(String, String), template_paths : Hash(String, String) = {} of String => String)
          @direct = {} of String => Set(String)
          @content_hashes = {} of String => String
          @closures = {} of String => Set(String)
          @closure_hashes = {} of String => String
          @lazy_mutex = Mutex.new
          @dynamic_templates = Set(String).new
          @snapshot_escaping_refs = Set(String).new

          @shortcode_names = templates.keys
            .select(&.starts_with?("shortcodes/"))
            .map(&.lchop("shortcodes/"))
          @hook_templates = templates.keys.select(&.starts_with?("hooks/render-")).sort!

          @shortcode_usage_patterns = {} of String => Regex
          @shortcode_names.each do |name|
            # Covers all three invocation syntaxes the shortcode processor
            # accepts: direct/paren block `name(...)`, explicit call
            # `shortcode("name", ...)`, and the paren-less block form
            # `{% name key="v" %}`. Loose on purpose — an over-match only
            # causes an unnecessary rebuild, never a stale page.
            escaped = Regex.escape(name)
            # `shortcode\s*\(` — the processor tolerates space before the
            # paren in the explicit-call form, so the scanner must too.
            @shortcode_usage_patterns[name] = /\b#{escaped}\s*\(|\bshortcode\s*\(\s*["']#{escaped}["']|\{%-?\s*#{escaped}\b/
          end

          templates.each do |name, source|
            @content_hashes[name] = Digest::MD5.hexdigest(source)
            deps = Set(String).new
            source.scan(REFERENCE_TAG_RE) do |match|
              literal = case match[1]
                        when "extends", "include" then INCLUDE_ARG_RE.match(match[2])
                        when "import"             then IMPORT_ARG_RE.match(match[2])
                        else                           FROM_ARG_RE.match(match[2])
                        end
              if literal
                reference = literal[1]? || literal[2]? || ""
                deps << normalize(reference)
                unless snapshot_resolvable?(reference, template_paths)
                  # The reference resolves through the loader's DISK
                  # fallback, whose content this graph cannot hash — degrade
                  # to whole-site invalidation (correctness over cleverness).
                  @dynamic_templates << name
                  @snapshot_escaping_refs << reference
                end
              else
                @dynamic_templates << name
              end
            end
            # Templates can invoke shortcodes too (process_shortcodes_in_text
            # runs over template bodies before compilation).
            shortcodes_used_in(source, deps)
            @direct[name] = deps
          end
        end

        def source_snapshot(paths : Hash(String, String)) : Hash(String, Tuple(String, String))
          paths.to_h { |name, path| {name, {Path[path].to_posix.to_s, @content_hashes[name]}} }
        end

        # Intersect only the changed sources with the same dependency
        # closures used by closure_hash, including render hooks.
        def changed_sources(roots : Array(String), changed : Hash(String, String)) : Array(String)
          roots.concat(@hook_templates)
          files = Set(String).new
          roots.each do |root|
            closure(root).each { |name| changed[name]?.try { |path| files << path } }
          end
          files.to_a.sort!
        end

        # All three supported invocation forms contain a parenthesis or
        # a block opener. Plain prose needs no per-page memo or lock.
        def possible_shortcode?(text : String) : Bool
          text.includes?('(') || Utils::ByteScan.includes?(text, "{%")
        end

        # Templates the page's content references via shortcode calls.
        def shortcodes_used_in(text : String, used : Set(String) = Set(String).new) : Set(String)
          return used if @shortcode_names.empty?
          return used unless possible_shortcode?(text)
          @shortcode_names.each do |name|
            used << "shortcodes/#{name}" if text.matches?(@shortcode_usage_patterns[name])
          end
          used
        end

        # True when `name`'s closure holds a reference the scanner could not
        # resolve, so what `name` reaches is unknown. Narrower than `dynamic?`:
        # a computed include in a template `name` never pulls in leaves its
        # closure complete.
        def reaches_dynamic?(name : String) : Bool
          closure(name).any? { |template| @dynamic_templates.includes?(template) }
        end

        # Transitive dependency set of a template, including itself.
        # Unknown references stay in the set: they hash as "absent", so a
        # template appearing later changes the closure hash and re-renders.
        def closure(name : String) : Set(String)
          @lazy_mutex.synchronize { closure_unlocked(name) }
        end

        private def closure_unlocked(name : String) : Set(String)
          if cached = @closures[name]?
            return cached
          end

          result = Set(String).new
          stack = [name]
          while current = stack.pop?
            next unless result.add?(current)
            @direct[current]?.try(&.each { |dep| stack << dep })
          end
          @closures[name] = result
          result
        end

        # Stable fingerprint of everything that influences a page's rendered
        # template output: the entry template's closure plus the closures of
        # every shortcode template the page content invokes and of every
        # render-hook template. The hook registry fingerprint the caller folds
        # in covers only the hook sources themselves, so a partial a hook
        # `{% include %}`s left `--cache` pages stale when it was edited.
        #
        # Memoized: sites have a handful of distinct (entry template,
        # shortcode set) combinations but compute this once or twice per
        # page on cached builds. The memo lives for this instance's
        # lifetime, which is exactly one template (re)load — invalidation
        # is automatic.
        def closure_hash(entry_template : String, shortcode_templates : Set(String) = Set(String).new) : String
          memo_key = entry_template
          unless shortcode_templates.empty?
            memo_key = String.build do |io|
              io << entry_template
              shortcode_templates.to_a.sort!.each { |sc| io << '|' << sc }
            end
          end

          @lazy_mutex.synchronize do
            if cached = @closure_hashes[memo_key]?
              return cached
            end

            names = closure_unlocked(entry_template).dup
            shortcode_templates.each { |sc| names.concat(closure_unlocked(sc)) }
            @hook_templates.each { |hook| names.concat(closure_unlocked(hook)) }

            digest = Digest::MD5.new
            names.to_a.sort!.each do |name|
              digest.update(name)
              digest.update("=")
              digest.update(@content_hashes[name]? || "<missing>")
              digest.update(";")
            end
            @closure_hashes[memo_key] = digest.final.hexstring
          end
        end

        # All templates whose closure intersects `changed` — i.e. every
        # template that (transitively) extends, includes, or imports one of
        # the changed templates, plus the changed templates themselves.
        def dependents_closure(changed : Set(String)) : Set(String)
          affected = Set(String).new
          @direct.each_key do |name|
            affected << name unless (closure(name) & changed).empty?
          end
          # Changed templates that nothing references (and that aren't in
          # @direct, e.g. deleted-then-readded) still count as affected.
          affected.concat(changed)
          affected
        end

        private def normalize(reference : String) : String
          reference.sub(Builder::TEMPLATE_EXTENSION_REGEX, "")
        end

        # True when the snapshot loader can serve `reference` from the same
        # source this graph hashed. Three ways it cannot (see
        # SnapshotTemplateLoader#get_source, which falls back to disk):
        #   (i)   `./`-prefixed refs never match a snapshot key;
        #   (ii)  a name that keeps a non-template extension after
        #         normalization ("foo.txt") was never loadable by the
        #         snapshot glob;
        #   (iii) an exact-extension ref whose snapshot slot was won by a
        #         DIFFERENT file (`include "foo.j2"` while foo.html won) —
        #         the loader reads foo.j2 from disk but this graph hashed
        #         foo.html.
        private def snapshot_resolvable?(reference : String, template_paths : Hash(String, String)) : Bool
          return false if reference.starts_with?("./")

          normalized = normalize(reference)
          if normalized == reference
            # No template extension was stripped. A basename that still
            # carries an extension names a file outside the snapshot glob.
            return false if File.basename(reference).includes?('.')
            # Extension-less ref: when the snapshot is known and lacks the
            # key, the loader serves a literal extension-less file
            # (templates/partials/nav) from DISK — content this graph never
            # hashed. Mark it escaping; refs to genuinely missing templates
            # error at render anyway, so over-invalidation is safe.
            return false if !template_paths.empty? && !template_paths.has_key?(normalized)
          elsif path = template_paths[normalized]?
            return false unless path == File.join("templates", reference)
          end

          true
        end
      end
    end
  end
end
