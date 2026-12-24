require "file_utils"
require "uri"
require "../../models/config"
require "../../models/page"
require "../../utils/logger"
require "../../utils/path_utils"
require "../../utils/text_utils"
require "../processors/internal_link_resolver"

module Hwaro
  module Content
    module Seo
      class Amp
        # Font providers AMP allows via `<link rel="stylesheet">`. Every other
        # external stylesheet is disallowed and is stripped during conversion.
        AMP_FONT_PROVIDERS = %w[
          cloud.typography.com
          fast.fonts.net
          fonts.googleapis.com
          use.typekit.net
          maxcdn.bootstrapcdn.com
          use.fontawesome.com
          fonts.bunny.net
        ]

        # Generate AMP versions of rendered pages.
        # Reads the already-rendered HTML files, converts to AMP-compliant HTML,
        # and writes them under the configured path prefix.
        def self.generate(
          pages : Array(Models::Page),
          config : Models::Config,
          output_dir : String,
          verbose : Bool = false,
          builder : Core::Build::Builder? = nil,
        )
          return unless config.amp.enabled

          amp_config = config.amp
          prefix = effective_prefix(config, warn: true)
          return unless prefix
          generated = 0

          pages.each do |page|
            next if page.draft
            next if page.generated
            next unless page.render
            # A `redirect_to` stub is a meta-refresh bounce, not content.
            next if page.has_redirect?
            next unless amp_config.section_enabled?(page.section)

            # Read the canonical rendered HTML
            canonical_path = output_path_for(page, output_dir)
            next unless canonical_path && File.exists?(canonical_path)

            html = File.read(canonical_path)
            # A `--cache` hit still carries the policy `<meta>` the last
            # build injected (meta mode, or headers mode for a page no rule
            # can match); AMP pages get none (see Core::Build::Csp).
            html = Core::Build::Csp.strip_meta(html) if config.csp.enabled
            amp_html = convert_to_amp(html, page, config)

            # Write AMP version
            amp_output = mirror_path(canonical_path, output_dir, prefix)
            unless Utils::OutputGuard.within_output_dir?(amp_output, output_dir)
              Logger.warn "Skipping AMP output outside output directory: #{amp_output}"
              next
            end
            # Last line of defence behind the prefix guards above: a containment
            # check passes for a path that collapses ONTO the canonical file (it
            # really is inside the output dir), so compare the resolved paths as
            # well. Writing there would destroy the page this conversion was
            # just read from.
            if File.expand_path(amp_output) == File.expand_path(canonical_path)
              Logger.warn "Skipping AMP output that resolves onto the canonical page: #{canonical_path}"
              next
            end
            dir = File.dirname(amp_output)
            Hwaro::Utils::FileSafe.mkdir_p(dir) unless Dir.exists?(dir)
            Hwaro::Utils::FileSafe.atomic_write(amp_output, amp_html)
            # A mirror has no content file of its own, so nothing else records
            # that this build still wants it. Claiming it lets the Finalize
            # phase drop the mirrors of pages that are gone — and, because this
            # generator walks every page on every build and claims nothing at
            # all when `[amp]` is off or its prefix is refused, the whole tree
            # when AMP stops publishing.
            builder.try(&.claim_generated_output(amp_output))

            # Inject <link rel="amphtml"> into the canonical page
            inject_amphtml_link(canonical_path, page, config, prefix)

            generated += 1
            Logger.debug "  AMP: #{amp_output}" if verbose
          end

          Logger.info "  Generated #{generated} AMP page(s)" if generated > 0
        end

        # Default `sandbox` for a converted iframe.
        #
        # AMP: "An amp-iframe must not be in the same origin as the container
        # unless they do not allow allow-same-origin in the sandbox
        # attribute." Third-party embeds (YouTube, CodePen, Gist) are
        # cross-origin and need `allow-same-origin` to function, but adding it
        # unconditionally makes any iframe pointing back at the site itself
        # fail AMP validation outright.
        def self.sandbox_for(src : String, base_url : String) : String
          if same_origin_src?(src, base_url)
            %( sandbox="allow-scripts allow-popups")
          else
            %( sandbox="allow-scripts allow-same-origin allow-popups")
          end
        end

        # True when `src` resolves to the same origin as the AMP document.
        #
        # Unknown means same-origin. An empty or unreadable src is the one
        # case we must not guess cross-origin on: guessing wrong there hands
        # `allow-same-origin` to a same-origin frame, which is precisely the
        # AMP violation this function exists to prevent. Guessing the other
        # way only drops a privilege.
        def self.same_origin_src?(src : String, base_url : String) : Bool
          trimmed = src.strip
          return true if trimmed.empty?

          uri = URI.parse(trimmed)
          scheme = uri.scheme.try(&.downcase)
          # data:/blob:/about: frames get an opaque origin — never the
          # container's, so `allow-same-origin` stays allowed for them.
          return false if scheme && scheme != "http" && scheme != "https"

          host = uri.host
          # No host component means a document-relative reference ("/a/",
          # "a/"), which by definition resolves against this document's
          # own origin.
          return true if host.nil? || host.empty?

          base = URI.parse(base_url)
          base_host = base.host
          return false if base_host.nil? || base_host.empty?
          return false unless host.compare(base_host, case_insensitive: true) == 0

          # A protocol-relative src ("//host/x") inherits the document's
          # scheme but NOT its port, so the port still has to match.
          if trimmed.starts_with?("//")
            return (uri.port || default_port(base)) == default_port(base)
          end

          scheme == base.scheme.try(&.downcase) && default_port(uri) == default_port(base)
        rescue URI::Error | OverflowError
          # An unparseable src can't be shown to be cross-origin; assume
          # same-origin, which only ever drops a privilege.
          true
        end

        # Port with the scheme's default filled in, so `https://x` and
        # `https://x:443` compare equal.
        private def self.default_port(uri : URI) : Int32?
          return uri.port if uri.port
          case uri.scheme.try(&.downcase)
          when "https" then 443
          when "http"  then 80
          end
        end

        # Attributes that are legal on the HTML element but not on the AMP
        # element it becomes, so they have to be dropped during conversion
        # rather than carried through with the rest of the attribute string.
        #
        # `loading` is the one hwaro emits itself: the built-in youtube /
        # vimeo / codepen / figure shortcodes hard-code `loading="lazy"`, the
        # image pipeline adds it, and `[markdown] lazy_loading` adds it to
        # every content image. None of `amp-img`, `amp-iframe` or `amp-video`
        # accepts it — AMP does its own lazy loading — so every AMP page
        # carrying an image or an embed failed validation on a DISALLOWED_ATTR
        # the author never wrote. Scoped to the converted tag's attribute
        # string (not a document-wide gsub) so a `loading=` appearing inside
        # `<style amp-custom>` or JSON-LD text is untouched. `decoding` and
        # `fetchpriority` are the image hints themes write on hero/card
        # images; amp-img rejects both the same way.
        AMP_DISALLOWED_ATTR_RE = /\s+(?:loading|decoding|fetchpriority)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+)/i

        # Quote-aware tag scans: `media="(width >= 600px)"` or
        # `title="a > b"` does not end the tag.
        AMP_LINK_TAG_RE = /<link\b#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}>/i
        # What follows an end tag's name, through its `>`, in any form
        # (`</iframe >`, `</iframe x="a>b">`): an exact one ran on to the next
        # element's. A quote opens a value only after `=`, as in a start tag.
        # Neither runs past a `<`: every `</iframe` before an unclosed tail
        # rescanned to the end of the page (quadratic).
        AMP_END_TAG_TAIL = %q((?:[\s\/](?:[^<>=]++|=\s*+"[^"<]*+"|=\s*+'[^'<]*+'|=)*+)?>)

        private def self.amp_skip(names : Array(String) = [] of String) : String
          bodies = names.map { |name| "|<#{name}(?:\\s[^>]*+)?+(?<!\\/)>[\\s\\S]*?(?:<\\/#{name}(?=[\\s\\/>])|\\z)" }.join
          "(?:<!--(?:-?>|[\\s\\S]*?(?:--!?>|\\z))#{bodies})(*SKIP)(*F)"
        end

        # `(*SKIP)(*F)`: with no end tag after this start tag there is none
        # after a later one either, so the scan ends here instead of running
        # to the end of the page for each. A script that may stay is skipped
        # with its body, where a `<script>` is text. So is a comment, and the
        # text of the elements named to `amp_skip`.
        AMP_COMMENT    = amp_skip
        AMP_VIDEO_RE   = /#{AMP_COMMENT}|<video(#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES})>(.*?)<\/video#{AMP_END_TAG_TAIL}|<video[\s\S]*+(*SKIP)(*F)/mi
        AMP_IFRAME_RE  = /#{AMP_COMMENT}|<iframe(#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES})>(.*?)<\/iframe#{AMP_END_TAG_TAIL}|<iframe[\s\S]*+(*SKIP)(*F)/mi
        AMP_SCRIPT_RE  = /#{amp_skip(["style", "textarea", "title"])}|<script(?=[\s\/>])(?:(?=[^>]*(?:type=["']application\/ld\+json["']|src=["']https:\/\/cdn\.ampproject\.org))[^>]*+(?:>[\s\S]*?(?:<\/script#{AMP_END_TAG_TAIL}|\z))?+(*SKIP)(*F)|[^>]*+>[\s\S]*?<\/script#{AMP_END_TAG_TAIL}|[\s\S]*+(*SKIP)(*F))/mi
        AMP_STYLE_RE   = /#{amp_skip(["script", "textarea", "title"])}|<style(?=[\s\/>])(?:(?=[^>]*amp-(?:boilerplate|custom))[^>]*+(*SKIP)(*F)|[^>]*+>([\s\S]*?)<\/style#{AMP_END_TAG_TAIL}|[\s\S]*+(*SKIP)(*F))/mi
        AMP_PICTURE_RE = /#{AMP_COMMENT}|<picture\b(?:[^>"']++|"[^"]*+"|'[^']*+')*+>(?:([\s\S]*?)<\/picture\s*>|[\s\S]*+(*SKIP)(*F))/i

        AMP_COMMENT_OR_TAG_RE = /<!--(?:-?>|[\s\S]*?(?:--!?>|\z))|<[a-zA-Z][^\s\/<>]*+#{Utils::TextUtils::HTML_TAG_ATTRS_QUOTED_VALUES}>/
        # One attribute with the space before it: name in $1, value in $2.
        AMP_ATTRIBUTE_RE   = /[\s\/]*+(=?[^\s\/>=]++)(?:\s*+=\s*+("[^"]*+"|'[^']*+'|[^\s>]*+))?/
        AMP_INLINE_CODE_RE = /\A(?:style|on\w+)\z/i

        # Drop `style` and event handler attributes, reading each tag one
        # attribute at a time. A match on the whole page also began inside
        # another value (`alt="pic style='b"`) and ran to the next `'` of the
        # text, taking the quote that ends the value with it: the text after
        # it then became attributes, `onerror` included.
        private def self.strip_inline_code_attributes(html : String) : String
          Processors::MarkdownExtensions.outside_raw_text(html) do |chunk|
            chunk.gsub(AMP_COMMENT_OR_TAG_RE) do |tag|
              next tag if tag.starts_with?("<!--") || !tag.matches?(/[\s\/"'](?:style|on\w+)\s*+=/i)
              name = tag.match!(/\A<[^\s\/>]+/)[0]
              attrs = tag.byte_slice(name.bytesize, tag.bytesize - name.bytesize - 1)
              attrs = attrs.gsub(AMP_ATTRIBUTE_RE) { |attr| $2? && $1.matches?(AMP_INLINE_CODE_RE) ? "" : attr }
              # `<p style="x"class="y">` must not become `<pclass="y">`.
              "#{name}#{" " unless attrs.empty? || attrs[0].in?(' ', '\t', '\n', '\r', '\f', '/')}#{attrs}>"
            end
          end
        end

        private def self.strip_non_amp_attributes(attrs : String) : String
          attrs.gsub(AMP_DISALLOWED_ATTR_RE, "")
        end

        # amp-iframe accepts `allowfullscreen`/`allowtransparency` only as bare
        # boolean attributes and `frameborder` only as 0/1; the values embed
        # snippets carry (`allowfullscreen="true"`, `frameborder="no"`) fail
        # validation.
        private def self.normalize_iframe_attributes(attrs : String) : String
          attrs
            .gsub(/(\s)(allowfullscreen|allowtransparency)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+)/i) { "#{$1}#{$2}" }
            .gsub(/(\s)frameborder\s*=\s*(["']?)(no|yes)\2(?=[\s>]|\z)/i) { %(#{$1}frameborder="#{$3.downcase == "no" ? 0 : 1}") }
        end

        # At-rules AMP accepts inside `<style amp-custom>`. Anything else
        # (`@view-transition`, `@starting-style`, `@layer`, `@import`, …) is a
        # CSS syntax error that fails the whole page.
        AMP_CSS_AT_RULES = {"font-face", "keyframes", "-webkit-keyframes", "-moz-keyframes",
                            "-o-keyframes", "-ms-keyframes", "media", "supports", "page"}

        # Drop every at-rule (statement or block, at any nesting depth) whose
        # name AMP disallows. Comments and quoted strings are copied verbatim
        # so an `@name` inside them is never mistaken for a rule.
        private def self.strip_disallowed_at_rules(css : String) : String
          return css unless css.includes?('@')
          String.build(css.bytesize) do |io|
            reader = Char::Reader.new(css)
            while reader.has_next?
              c = reader.current_char
              if c == '/' && reader.peek_next_char == '*'
                start = reader.pos
                close = css.byte_index("*/", start + 2)
                stop = close ? close + 2 : css.bytesize
                io << css.byte_slice(start, stop - start)
                reader.pos = stop
              elsif c == '"' || c == '\''
                start = reader.pos
                reader.next_char
                while reader.has_next? && reader.current_char != c
                  reader.next_char if reader.current_char == '\\'
                  reader.next_char if reader.has_next?
                end
                reader.next_char if reader.has_next?
                io << css.byte_slice(start, reader.pos - start)
              elsif c == '@' && (name = css.byte_slice(reader.pos + 1).match(/\A[-\w]+/).try(&.[0])) &&
                    !AMP_CSS_AT_RULES.includes?(name.downcase)
                reader = skip_at_rule(reader)
              else
                io << c
                reader.next_char
              end
            end
          end
        end

        # `reader` advanced past the at-rule it sits on: up to the `;` ending
        # a statement, or past the `}` closing its block. (Char::Reader is a
        # struct, so the advanced copy is returned.)
        private def self.skip_at_rule(reader : Char::Reader) : Char::Reader
          depth = 0
          while reader.has_next?
            c = reader.current_char
            reader.next_char
            case c
            when '{' then depth += 1
            when '}'
              depth -= 1
              break if depth <= 0
            when ';' then break if depth == 0
            end
          end
          reader
        end

        # Convert standard HTML to AMP-compliant HTML
        def self.convert_to_amp(html : String, page : Models::Page, config : Models::Config) : String
          # The mirror lives one prefix deeper than the page it was rendered
          # for, so a document-relative `cover.png` / `../b2/` (page-bundle
          # images and links) would resolve under `/amp/…` and 404. Resolve
          # those against the canonical URL first; everything else is
          # untouched.
          base_url = config.base_url.rstrip('/')
          page_path = page.url.starts_with?('/') ? page.url : "/#{page.url}"
          result = Processors::InternalLinkResolver.absolutize_links(
            html, Utils::TextUtils.encode_url_path(base_url + page_path), document_relative_only: true)

          # Strip any self-referencing <link rel="amphtml"> left over from a
          # prior build (the on-disk canonical HTML may already carry one). An
          # AMP page must never reference an amphtml variant of itself, so make
          # the conversion idempotent across repeat/cached builds.
          result = result.gsub(/<link\b[^>]*rel=["']amphtml["'][^>]*>\s*/i, "")

          # Add AMP boilerplate to <html> tag
          result = result.sub(/<html([^>]*)>/i, %(<html amp\\1>))

          # Remove disallowed tags: <script> (except application/ld+json and
          # the AMP runtime/extension scripts, which all load from
          # cdn.ampproject.org). Use [\s\S]*? instead of .*? to match across
          # newlines. An `async` attribute is NOT an exemption: it let every
          # third-party async script (analytics, the tweet shortcode's
          # widgets.js) through, and AMP forbids all of them. A script ends at
          # its end tag in any form (`</script >`) — an exact `</script>` ran
          # on through the page to the next one — and `<script-loader>` is
          # not one.
          result = result.gsub(AMP_SCRIPT_RE, "")

          # Remove disallowed external stylesheets. AMP forbids
          # `<link rel="stylesheet">` except from allowlisted font providers;
          # all other CSS must live in a single `<style amp-custom>`. Without
          # this the site CSS and highlight.js/KaTeX CDN links make every AMP
          # page fail validation.
          result = result.gsub(AMP_LINK_TAG_RE) do |tag|
            if tag =~ /rel=["']stylesheet["']/i
              href = tag.match(/href=["']([^"']*)["']/i).try(&.[1]) || ""
              AMP_FONT_PROVIDERS.any? { |provider| href.includes?(provider) } ? tag : ""
            else
              tag
            end
          end

          # Remove style attributes and JS event handlers BEFORE element conversion
          # (so that container divs added by amp-img conversion aren't affected).
          result = strip_inline_code_attributes(result)

          # Element conversions skip `<script>`/`<style>`/`<textarea>` bodies:
          # they are text, and an `<img>` sample in a textarea (or a JS
          # string) must not turn into visible `<amp-img>` markup.
          needs_amp_video = false
          needs_amp_iframe = false
          result = Processors::MarkdownExtensions.outside_raw_text(result) do |chunk|
            # <picture>/<source> are not AMP elements: keep only the <img>
            # fallback (the WebP sources `formats = ["webp"]` adds, or an
            # author's own picture), which the next step turns into amp-img.
            # Quote-aware like the <img> scan below (`media="(width > 600px)"`).
            chunk = chunk.gsub(AMP_PICTURE_RE) do |_, m|
              m[1].gsub(/<source\b(?:[^>"']++|"[^"]*+"|'[^']*+')*+>/i, "")
            end

            # Convert <img> to <amp-img>. Quote-aware attribute scan (same
            # pattern as IMG_LAZY_REGEX in markdown.cr): a `>` inside a quoted
            # attribute value (legal HTML5, e.g. alt="Home > Docs") must not be
            # treated as the tag end, or the conversion emits a broken
            # `<amp-img … alt="Home ></amp-img> Docs" />`. Possessive (same
            # matches as the lazy `(?:…)*?\s*\/?>` it replaces), so a long
            # unquoted `src=data:…` does not exhaust the PCRE JIT stack.
            chunk = chunk.gsub(/<img((?:[^>"'\s\/]++|\s++(?!\/?>)|\/(?!>)|"[^"]*+"|'[^']*+')*+)\s*\/?>/mi) do
              # `[^>]*` greedily swallows the self-closing slash from `<img … />`,
              # which would otherwise be appended mid-tag as
              # `<amp-img … / layout="…">` — invalid AMP. Strip a trailing slash.
              attrs = strip_non_amp_attributes($1.sub(/\s*\/\s*$/, ""))
              has_width = attrs.includes?("width=")
              has_height = attrs.includes?("height=")

              if has_width && has_height
                # Explicit dimensions: use responsive layout
                unless attrs.includes?("layout=")
                  attrs += %( layout="responsive")
                end
                %(<amp-img#{attrs}></amp-img>)
              else
                # No dimensions: use fill layout inside a positioned container.
                # The container is a <span> (made a block by the amp-custom
                # CSS): an image sits in phrasing content (a paragraph with
                # text, a link, a heading), where a <div> would close the
                # enclosing <p> early and leave the rest of it mis-nested.
                attrs += %( layout="fill") unless attrs.includes?("layout=")
                %(<span class="amp-img-container"><amp-img#{attrs}></amp-img></span>)
              end
            end

            # Unwrap a <p> whose sole child is that container (Markdown wraps a
            # standalone image in a paragraph), so the image block carries no
            # paragraph margins. The container body never holds `</span>`, so
            # the match cannot run on into a later paragraph's container.
            chunk = chunk.gsub(/<p>(\s*<span class="amp-img-container">(?:(?!<\/span>)[\s\S])*+<\/span>\s*)<\/p>/mi) { $1 }

            # Convert <video> to <amp-video>
            chunk = chunk.gsub(AMP_VIDEO_RE) do
              needs_amp_video = true
              %(<amp-video#{strip_non_amp_attributes($1)} layout="responsive">#{$2}</amp-video>)
            end

            # Convert <iframe> to <amp-iframe>
            chunk = chunk.gsub(AMP_IFRAME_RE) do
              needs_amp_iframe = true
              # Capture both groups before any inner match: `$~` is per-scope,
              # so the src lookup below would otherwise clobber `$2`.
              attrs = normalize_iframe_attributes(strip_non_amp_attributes($1))
              inner = $2
              unless attrs.includes?("layout=")
                # `responsive` needs both dimensions. A height-only embed (the
                # codepen shortcode, CodePen's own embed snippet) is full-width
                # by design, which is what `fixed-height` means.
                height_only = !attrs.matches?(/\swidth\s*=/i) && attrs.matches?(/\sheight\s*=/i)
                attrs += height_only ? %( layout="fixed-height") : %( layout="responsive")
              end
              # amp-iframe requires a sandbox attribute; add a sane default when
              # the source <iframe> didn't carry one.
              unless attrs.includes?("sandbox=")
                # Matches quoted and unquoted (legal HTML5) attribute values.
                # A miss yields "", which same_origin_src? treats as
                # same-origin — the conservative direction.
                src = attrs.match(/\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/i)
                  .try { |m| m[1]? || m[2]? || m[3]? } || ""
                attrs += sandbox_for(src, config.base_url)
              end
              %(<amp-iframe#{attrs}>#{inner}</amp-iframe>)
            end
            chunk
          end

          # Mandatory extension scripts for amp-iframe / amp-video. These must be
          # present in <head> whenever the corresponding element is used.
          amp_iframe_script = %(<script async custom-element="amp-iframe" src="https://cdn.ampproject.org/v0/amp-iframe-0.1.js"></script>)
          amp_video_script = %(<script async custom-element="amp-video" src="https://cdn.ampproject.org/v0/amp-video-0.1.js"></script>)
          extension_scripts = ""
          extension_scripts += "\n#{amp_iframe_script}" if needs_amp_iframe
          extension_scripts += "\n#{amp_video_script}" if needs_amp_video

          # Inject AMP boilerplate CSS in <head> if not already present
          if result.includes?("amp-boilerplate")
            # Boilerplate already present (e.g. theme-supplied). The mandatory
            # amp-iframe / amp-video extension scripts may still be missing —
            # inject any that are needed but not already declared.
            missing = ""
            if needs_amp_iframe && !result.includes?(%(custom-element="amp-iframe"))
              missing += "\n#{amp_iframe_script}"
            end
            if needs_amp_video && !result.includes?(%(custom-element="amp-video"))
              missing += "\n#{amp_video_script}"
            end
            unless missing.empty?
              if result.matches?(/<\/head>/i)
                result = result.sub(/<\/head>/i) { "#{missing}\n</head>" }
              elsif result.matches?(/<\/body>/i)
                result = result.sub(/<\/body>/i) { "#{missing}\n</body>" }
              else
                result = "#{result}#{missing}"
              end
            end
          else
            # AMP permits exactly one <style amp-custom> (plus the two mandatory
            # <style amp-boilerplate> blocks). Theme templates inline a bare
            # <style> in <head>; left in place it becomes a second custom
            # stylesheet and fails AMP validation. Extract that CSS, drop the
            # blocks, and fold it into the single amp-custom injected below.
            # Done only on this path so the CSS is never stripped without being
            # re-injected (a theme that already ships its own boilerplate keeps
            # its <style> blocks untouched). A block ends at its end tag in any
            # form (`</style >`), and `<style-x>` is not one.
            theme_css = [] of String
            result = result.gsub(AMP_STYLE_RE) do
              theme_css << $1
              ""
            end
            # `!important` is disallowed inside amp-custom.
            extracted_css = strip_disallowed_at_rules(theme_css.join("\n").gsub(/(?<!\s)\s*+!important/i, ""))

            amp_boilerplate = <<-HTML
              <style amp-boilerplate>body{-webkit-animation:-amp-start 8s steps(1,end) 0s 1 normal both;-moz-animation:-amp-start 8s steps(1,end) 0s 1 normal both;-ms-animation:-amp-start 8s steps(1,end) 0s 1 normal both;animation:-amp-start 8s steps(1,end) 0s 1 normal both}@-webkit-keyframes -amp-start{from{visibility:hidden}to{visibility:visible}}@-moz-keyframes -amp-start{from{visibility:hidden}to{visibility:visible}}@-ms-keyframes -amp-start{from{visibility:hidden}to{visibility:visible}}@-o-keyframes -amp-start{from{visibility:hidden}to{visibility:visible}}@keyframes -amp-start{from{visibility:hidden}to{visibility:visible}}</style><noscript><style amp-boilerplate>body{-webkit-animation:none;-moz-animation:none;-ms-animation:none;animation:none}</style></noscript>
              <style amp-custom>.amp-img-container{display:block;position:relative;width:100%;min-height:200px}#{extracted_css}</style>
              <script async src="https://cdn.ampproject.org/v0.js"></script>#{extension_scripts}
              HTML
            # The AMP runtime/boilerplate is mandatory. If the theme rendered no
            # </head>, fall back to </body> (then end-of-doc) and warn rather than
            # silently emitting an invalid AMP page.
            if result.matches?(/<\/head>/i)
              result = result.sub(/<\/head>/i) { "#{amp_boilerplate}\n</head>" }
            elsif result.matches?(/<\/body>/i)
              Logger.warn "AMP: no </head> in #{page.url}; injecting AMP boilerplate before </body>."
              result = result.sub(/<\/body>/i) { "#{amp_boilerplate}\n</body>" }
            else
              Logger.warn "AMP: no </head> or </body> in #{page.url}; AMP page may be invalid."
              result = "#{result}\n#{amp_boilerplate}"
            end
          end

          # Add canonical link to the original page — percent-encoded like
          # the `canonical_tag` the page itself carries.
          base_url = config.base_url.rstrip('/')
          canonical_url = Utils::TextUtils.escape_xml(Utils::TextUtils.encode_url_path("#{base_url}#{page.url}"))
          if !result.includes?("rel=\"canonical\"") && result.matches?(/<\/head>/i)
            result = result.sub(/<\/head>/i) { %(<link rel="canonical" href="#{canonical_url}">\n</head>) }
          end

          result
        end

        # Inject <link rel="amphtml"> into the canonical page's HTML
        private def self.inject_amphtml_link(
          canonical_path : String,
          page : Models::Page,
          config : Models::Config,
          prefix : String,
        )
          html = File.read(canonical_path)
          return if html.includes?("rel=\"amphtml\"")

          base_url = config.base_url.rstrip('/')
          # Percent-encoded like every other page URL hwaro emits: a raw
          # space or non-ASCII slug is not a valid href.
          amp_url = Utils::TextUtils.escape_xml(Utils::TextUtils.encode_url_path("#{base_url}/#{prefix}#{page.url}"))
          link_tag = %(<link rel="amphtml" href="#{amp_url}">)

          if html.matches?(/<\/head>/i)
            updated = html.sub(/<\/head>/i) { "#{link_tag}\n</head>" }
            Hwaro::Utils::FileSafe.atomic_write(canonical_path, updated)
          else
            Logger.warn "AMP: no </head> in #{canonical_path}; cannot inject rel=amphtml link."
          end
        end

        # The `path_prefix` AMP will actually publish under, or nil when it
        # must not publish at all. Both refusals below would otherwise let an
        # AMP variant overwrite the very page it was converted from:
        #
        #   * a "."/".." prefix is not empty, so the emptiness guard never
        #     fires for it, yet File.join resolves it straight back to the
        #     canonical path — with a rel="amphtml" pointing at itself. Refuse
        #     outright, the way every other emitter refuses a traversing
        #     output path, rather than reinterpreting the author's intent. The
        #     prefix itself is left verbatim (it is also a URL segment, so a
        #     literal percent-encoded directory name must survive unchanged);
        #     only the decision to proceed is taken on the traversal-safe
        #     reading of it;
        #   * a blank/slash-only prefix makes mirror_path collapse onto the
        #     canonical path (File.join drops empty components).
        #
        # Public because the stale-output prune has to resolve the same prefix
        # to find the mirror of a page that no longer exists; `warn:` keeps the
        # log lines on the generating call only.
        def self.effective_prefix(config : Models::Config, warn : Bool = false) : String?
          return unless config.amp.enabled
          prefix = config.amp.path_prefix.strip('/')
          _prefix_segments, refused = Utils::PathUtils.split_safe_segments(prefix)
          if refused
            Logger.warn "AMP path_prefix '#{config.amp.path_prefix}' resolves onto the canonical output path; skipping AMP generation to avoid overwriting canonical pages." if warn
            return
          end
          if prefix.empty?
            Logger.warn "AMP path_prefix resolves to empty; skipping AMP generation to avoid overwriting canonical pages." if warn
            return
          end
          prefix
        end

        # The AMP mirror of a canonical output file: the same path with
        # `prefix` inserted directly after the output directory. The one
        # spelling of the AMP layout — `generate` mirrors each page through it,
        # and the Finalize phase's stale-output prune mirrors the recorded
        # output path of a page that is gone, so the two cannot disagree about
        # where a mirror lives.
        # Both sides are expanded first: a page's recorded output path is
        # absolute (OutputGuard resolves it) while `output_dir` is whatever the
        # caller passed, usually the relative "public" — and `relative_to`
        # across those two spellings raises instead of matching, which silently
        # left every AMP mirror behind. The result is rejoined onto the
        # caller's own spelling so it stays comparable with the paths around it.
        def self.mirror_path(canonical_output : String, output_dir : String, prefix : String) : String
          root = File.expand_path(output_dir)
          relative = Path[File.expand_path(canonical_output)].relative_to(root).to_s
          File.join(output_dir, prefix, relative)
        rescue ArgumentError
          canonical_output
        end

        # The mirror `generate` writes for `page`, or nil when it writes none
        # (AMP off, section not enabled, draft/generated/unrendered/redirect page, or
        # a refused prefix). Same gates as `generate`, so the builder can
        # count the mirror among the files a page owns — and delete it with
        # the page.
        def self.mirror_output_for(page : Models::Page, config : Models::Config, output_dir : String) : String?
          return unless config.amp.enabled
          return if page.draft || page.generated || !page.render || page.has_redirect?
          return unless config.amp.section_enabled?(page.section)
          prefix = effective_prefix(config)
          return unless prefix
          output_path_for(page, output_dir).try { |path| mirror_path(path, output_dir, prefix) }
        end

        # The file the render phase wrote for `page`, or nil when it wrote
        # none. Same decoding as the render phase's `url_output_path`: a page
        # URL carries `#`/`?` as `%23`/`%3F` (Page#url=), while the file sits
        # in the decoded `a#b/` directory — joining the raw URL looked for
        # `a%23b/` and silently skipped the page.
        private def self.output_path_for(page : Models::Page, output_dir : String) : String?
          segments, refused = Utils::PathUtils.split_safe_segments(page.url.lchop("/"))
          return if refused
          File.join(output_dir, segments.join("/"), "index.html")
        end
      end
    end
  end
end
