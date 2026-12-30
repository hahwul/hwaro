# Pandoc-style `{#id .class key=val}` attribute blocks (F9) — v1 scope is
# headings and inline images.
#
# The grammar is a whitespace-separated token list (commas are NOT
# separators, unlike fence options): `#id`, `.class`, and `key=value` /
# `key="quoted value"` tokens in any order/count. Any single invalid token
# invalidates the WHOLE block — the source text is then left untouched by
# the caller, exactly as if the block had never been written. Parsing never
# raises: it's regex-driven with explicit fallbacks, no `to_i`/indexing that
# could throw.
#
# Because the block can appear inside a larger Markdown construct
# (a heading line, an image's trailing text), it can't be resolved directly
# in `preprocess` — the parser would see raw `{...}` text and pass it through
# untouched, or (worse) mangle it. So — mirroring the existing `{#id}` /
# `<!--HID:...-->` mechanism — a block that parses successfully is replaced
# by a `<!--HATTR:HEXPAYLOAD-->` or `<!--HATTR:iHEXPAYLOAD-->` comment
# (hex-encoded to keep `-->` out of the payload),
# which survives rendering untouched and is resolved into real
# attributes by `postprocess_attributes` in `markdown_extensions.cr`.
require "html"
require "../../utils/text_utils"

module Hwaro
  module Content
    module Processors
      module MarkdownAttributes
        extend self

        # A successfully parsed `{...}` attribute block.
        # `attrs` preserves insertion order (last-value-wins per key), so
        # HTML generation is deterministic across runs.
        record Parsed, id : String?, classes : Array(String), attrs : Array({String, String})

        # One token: `#id`, `.class`, or `key=value`/`key="quoted value"`.
        # `\G` anchors each successive match at the end of the previous one
        # (via the `pos` argument to `match`), so a run of intervening
        # whitespace is consumed but any OTHER leftover text — a token that
        # matches none of the three forms — breaks the chain and shows up
        # as residue, which invalidates the whole block.
        #
        # Capture groups: 1 = `#id` token (with `#`), 2 = `.class` token
        # (with `.`), 3 = kv key, 4 = kv value (quotes included if quoted),
        # 5 = kv value's inner text when quoted (nil when bare).
        # The `#id` charset matches `HEADING_ID_RE`'s exactly (`[\w][\w:-]*`)
        # so `{#1-intro}` means the same thing whichever of the two
        # mechanisms consumes it. A leading digit is fine for an HTML5 id;
        # `.class` and `key=` keep their letter/underscore start, where a
        # leading digit would need CSS escaping / isn't a valid attribute
        # name.
        TOKEN_RE = /\G\s*(?:(\#[\w][\w:-]*)|(\.[A-Za-z_][\w-]*)|([A-Za-z_][\w-]*)=("([^"{}]*)"|[^\s"'`=<>{}]+))/

        # Parses the inside of a `{...}` block (braces already stripped).
        # Returns `nil` when the block is empty, contains a token matching
        # none of the three forms, or has unconsumed non-whitespace residue
        # between/after valid tokens.
        def parse(block_inner : String) : Parsed?
          id : String? = nil
          classes = [] of String
          attrs = [] of {String, String}
          found_any = false

          pos = 0
          len = block_inner.size
          while pos < len
            m = TOKEN_RE.match(block_inner, pos)
            break unless m
            new_pos = m.end
            break unless new_pos > pos
            pos = new_pos
            found_any = true

            if id_token = m[1]?
              id = id_token[1..] # strip leading '#'
            elsif class_token = m[2]?
              add_class(classes, class_token[1..]) # strip leading '.'
            elsif key = m[3]?
              value = m[5]? || m[4]
              case key
              when "id"
                id = value
              when "class"
                add_class(classes, value)
              else
                # An event handler is script, not an attribute of the text:
                # dropped without invalidating the rest of the block.
                next if key.size > 2 && key[0, 2].compare("on", case_insensitive: true) == 0
                attrs.reject! { |(k, _)| k == key }
                attrs << {key, value}
              end
            end
          end

          residue = block_inner[pos..]
          return unless residue.strip.empty?
          return unless found_any

          Parsed.new(id: id, classes: classes, attrs: attrs)
        end

        private def add_class(classes : Array(String), name : String) : Nil
          classes << name unless classes.includes?(name)
        end

        # Hex-encodes `block_inner` (the RAW, still-unparsed `{...}` contents)
        # so it can ride through rendering inside an HTML comment
        # without needing its own comment-safe escaping — hex is immune to
        # `-->`/`<`/`&` entirely.
        def encode(block_inner : String) : String
          block_inner.to_slice.hexstring
        end

        # Inverse of `encode`. `nil` on any malformed (odd-length / non-hex)
        # payload — never raises.
        def decode(payload : String) : String?
          bytes = payload.hexbytes?
          return unless bytes
          str = String.new(bytes)
          # Author-typed `<!--HATTR:ff-->` comments reach here in non-safe
          # mode; invalid UTF-8 would make the caller's Regex#match raise, so
          # reject it (upholding the "never raises" contract of `parse`).
          return unless str.valid_encoding?
          str
        end

        # Scan complete attributes from the beginning. A string like
        # `id="demo"` inside a title or alt is just part of that value.
        def find_attribute(attrs : String, key : String) : Regex::MatchData?
          attrs.scan(Utils::TextUtils::HTML_ATTRIBUTE_RE) do |match|
            return match if match[1].compare(key, case_insensitive: true) == 0
          end
          nil
        end

        # The source value is already entity-escaped, but a single-quoted
        # attribute can contain a literal double quote. Our targets (href,
        # merged attributes and TOC links) use double quotes.
        def attribute_value(match : Regex::MatchData) : String
          value = match[2]? || match[3]? || match[4]? || ""
          value.includes?('"') ? value.gsub('"', "&quot;") : value
        end

        # `value` is ready to write between double quotes. Splice by byte
        # offset to preserve author text such as literal backreferences.
        def set_attribute(attrs : String, key : String, value : String, existing = find_attribute(attrs, key)) : String
          return %(#{attrs.rstrip} #{key}="#{value}") unless existing
          String.build do |io|
            io.write(attrs.to_slice[0...existing.byte_begin(1)])
            io << key << %(=") << value << '"'
            io.write(attrs.to_slice[existing.byte_end(0)..])
          end
        end

        # Merge a parsed block into heading attributes or the opening portion
        # of an image tag, preserving source order and existing classes.
        def merge_attrs(attrs : String, parsed : Parsed) : String
          result = attrs
          if id = parsed.id
            result = set_attribute(result, "id", HTML.escape(id))
          end
          unless parsed.classes.empty?
            classes = parsed.classes.map { |c| HTML.escape(c) }.join(" ")
            existing = find_attribute(result, "class")
            classes = "#{attribute_value(existing)} #{classes}".strip if existing
            result = set_attribute(result, "class", classes, existing)
          end
          parsed.attrs.each do |key, value|
            result = set_attribute(result, key, HTML.escape(value))
          end
          result
        end
      end
    end
  end
end
