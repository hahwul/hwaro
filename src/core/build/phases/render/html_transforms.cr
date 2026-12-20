# Render phase — post-render HTML transforms (responsive images, TOC, error overlay).
#
# Reopens `Phases::Render`; the part require order lives in ../render.cr,
# next to the phase's tuning constants. Parts only reopen the module: no
# requires, no load-time statements (scripts/check_no_toplevel_effects.sh).
module Hwaro::Core::Build::Phases::Render
  # Rewrite content <img> tags to add `srcset`/`sizes` when the image has
  # generated width variants (see ImageHooks). Only runs when image_processing
  # is enabled and at least one variant exists. A relative `src` is resolved
  # against the page URL to match the resize map keys (which are site-absolute,
  # e.g. `/posts/foo/photo.png`); absolute `src` is used as-is. External
  # (http/protocol-relative/data:) sources and tags that already carry a
  # `srcset` (e.g. emitted by the `resize_image()` helper) are left untouched.
  #
  # With `[image_processing] dimensions = true` (independent of `enabled`),
  # the same pass also stamps the original's intrinsic `width`/`height` on
  # every local image that sets neither, so the browser reserves its box
  # before the bytes arrive (no layout shift).
  #
  # With `formats = ["webp"]`, an image that gets a srcset is also wrapped in
  # `<picture>` with a `<source type="image/webp">` listing the WebP copies,
  # so browsers that support WebP fetch those and the rest keep the <img>,
  # unless a width the <img> offers has no WebP copy (wider than WebP's
  # 16383px canvas): WebP browsers would never get it, so no <picture>.
  # An <img> already inside an authored <picture> still gets its srcset (an
  # art-direction fallback benefits from the widths) but is not wrapped.
  #
  # Quote-aware, like IMG_LAZY_REGEX: a `>` inside an attribute value
  # (`alt="Home > Docs"`) is not the end of the tag. Possessive, so a long
  # unquoted value (an inline `src=data:…`) does not exhaust the PCRE JIT
  # stack one backtrack frame per character.
  IMG_TAG_RE = /<img(?=[\s>\/])#{Utils::TextUtils::HTML_TAG_ATTRS}>/
  # A comment (an unterminated `<!--` is not one, as in html_comment_spans),
  # or a <picture> open/close tag.
  PICTURE_TOKEN_RE = /<!--[\s\S]*?-->|<picture(?=[\s>\/])|<\/picture\s*>/i

  private def apply_responsive_images(html : String, page : Models::Page, config : Models::Config) : String
    dimensions = config.image_processing.dimensions
    return html unless config.image_processing.enabled || dimensions
    return html unless Utils::ByteScan.includes?(html, "<img")

    # Read-only view: apply_responsive_images only looks up keys, never
    # mutates. Using the live map avoids a per-page full-map copy plus a
    # contended global mutex on the parallel render hot path.
    resize_map = config.image_processing.enabled ? Content::Hooks::ImageHooks.resize_map_readonly : {} of String => Hash(Int32, String)
    return html if resize_map.empty? && !dimensions
    webp_map = Content::Hooks::ImageHooks.format_map_readonly("webp") if config.image_processing.enabled
    base_path = config.base_path
    encoded_base_path = Utils::TextUtils.encode_url_path(base_path)
    srcset_for = ->(variants : Hash(Int32, String)) do
      # Prefix each candidate with the subpath (base_path) so responsive
      # images resolve on subpath deployments; the resize map stores bare
      # root-relative paths. Mirrors the resize_image() template helper.
      variants.to_a.sort_by { |(w, _)| w }.map { |(w, url)| "#{encoded_base_path}#{URI.encode_path(url)} #{w}w" }.join(", ")
    end

    # An `<img>` inside <script>/<style>/<textarea> is text, not an image:
    # rewriting it splices double-quoted attributes into JS strings and
    # changes visible textarea text. The lazy-loading pass skips them too.
    Content::Processors::MarkdownExtensions.outside_raw_text(html) do |chunk|
      # Per chunk: the `match.begin` checked against these is a chunk offset.
      pictures = picture_spans(chunk) if webp_map
      chunk.gsub(IMG_TAG_RE) do |tag, match|
        src = nil
        sizes_attribute = nil
        has_srcset = has_dimensions = false
        tag.scan(Utils::TextUtils::HTML_ATTRIBUTE_RE) do |attr|
          name = attr[1].downcase
          case name
          when "src"             then src ||= attr[2]? || attr[3]? || attr[4]?
          when "width", "height" then has_dimensions = true
          when "sizes"           then sizes_attribute ||= attr[0].strip
          else
            # A lazy-loader's data-srcset also owns its variants.
            has_srcset ||= name == "srcset" || name.ends_with?("-srcset")
          end
        end
        next tag if has_srcset && !dimensions
        next tag unless src
        # The lookup key is the FILE the attribute names: entities decoded as a
        # browser would, and the `?query` / `#fragment` cut off before the
        # percent-decode (a literal `?` in a filename arrives as `%3F`).
        src = HTML.unescape(src)
        src = src[0, src.index(/[?#]/) || src.size]
        next tag if src.empty? || src.includes?('\0')
        next tag if src.starts_with?("http://") || src.starts_with?("https://") ||
                    src.starts_with?("//") || src.starts_with?("data:")

        key = if src.starts_with?("/")
                # The link pass prefixes root-relative URLs before this
                # lookup. Remove that prefix while its escapes still match.
                Utils::PathUtils.strip_url_base_path(src, base_path)
              else
                base = page.url.ends_with?("/") ? page.url : "#{page.url}/"
                # normalize: `./hero.png` and `../other/x.png` name the same
                # files the map keys by their plain path.
                Path.posix("#{base}#{src}".gsub("//", "/")).normalize.to_s
              end
        # Markdown emits percent-encoded URLs (spaces/unicode), but the resize map
        # is keyed by the decoded filesystem path — decode before the lookup.
        key = URI.decode(key)
        next tag if key.includes?('\0') # a `%00`: not a file, never measurable

        additions = ""
        widths = resize_map[key]?
        if Content::Hooks::ImageHooks.processing_active?
          # The variant set (clamped to the source's width) and the srcset
          # printed from it follow the image's bytes, so a cached page or a
          # serve session must re-render when it is replaced; an image that
          # does not exist yet is watched at its static/ location.
          Content::Hooks::ImageHooks.watch_render_source(key) { |source| Content::Processors::TemplateEngine.record_file_read(source) }
        end
        if widths && !widths.empty? && !has_srcset
          additions = %( srcset="#{srcset_for.call(widths)}")
          additions += %( sizes="100vw") unless sizes_attribute
        end
        webp = webp_map.try(&.[key]?) unless has_srcset
        webp = nil if webp && (webp.empty? || webp.keys.max < (widths.try(&.keys.max?) || 0) ||
                      pictures.try(&.any?(&.includes?(match.begin(0)))))
        if dimensions && !has_dimensions && (source = Content::Hooks::ImageHooks.resolve_source(key, config))
          # The bytes decide the size, so a cached page must re-render when
          # they change.
          Content::Processors::TemplateEngine.record_file_read(source)
          if size = Content::Hooks::ImageHooks.intrinsic_size(source)
            additions += %( width="#{size[0]}" height="#{size[1]}")
          end
        end
        img = additions.empty? ? tag : tag.sub("<img", "<img#{additions}")
        next img unless webp
        sizes = sizes_attribute || %(sizes="100vw")
        %(<picture><source type="image/webp" srcset="#{srcset_for.call(webp)}" #{sizes}>#{img}</picture>)
      end
    end
  end

  # Character ranges of the authored `<picture>…</picture>` elements. Tags
  # inside `<!-- … -->` do not count, and an unclosed <picture> covers
  # nothing.
  private def picture_spans(html : String) : Array(Range(Int32, Int32))
    spans = [] of Range(Int32, Int32)
    open = nil
    html.scan(PICTURE_TOKEN_RE) do |m|
      token = m[0]
      next if token.starts_with?("<!--")
      if token[1] == '/'
        spans << (open...m.begin(0)) if open
        open = nil
      else
        open ||= m.begin(0)
      end
    end
    spans
  end

  private def generate_toc_html(headers : Array(Models::TocHeader)) : String
    return "" if headers.empty?

    String.build { |io| write_toc_html(io, headers) }
  end

  private def write_toc_html(io : IO, headers : Array(Models::TocHeader)) : Nil
    io << "<ul>"
    headers.each do |header|
      io << %(<li><a href=") << header.permalink << %(">) << header.title << "</a>"
      write_toc_html(io, header.children) unless header.children.empty?
      io << "</li>"
    end
    io << "</ul>"
  end

  private def toc_object(html : Crinja::Value, headers : Array(Models::TocHeader), autoescape : Bool) : Crinja::Value
    Crinja::Value.new({
      Crinja::Value.new("html")    => html,
      Crinja::Value.new("headers") => Crinja::Value.new(toc_headers_to_crinja(headers, autoescape)),
    })
  end

  # Convert TocHeader tree to Crinja-compatible array for toc_obj.headers.
  # `id`, `title` and `permalink` are TEXT (the heading's markup with its
  # tags removed, or an existing id attribute) — escaped for Markdown
  # headings, raw for a raw-HTML one. Promote them as pre-escaped values,
  # normalised to fully escaped text under `[templates] autoescape`, so a
  # `"` or `'` can't leave a quoted attribute.
  private def toc_headers_to_crinja(headers : Array(Models::TocHeader), autoescape : Bool = false) : Array(Crinja::Value)
    headers.map do |h|
      Crinja::Value.new({
        Crinja::Value.new("level")     => Crinja::Value.new(h.level),
        Crinja::Value.new("id")        => Utils::CrinjaUtils.preescaped_value(h.id, autoescape),
        Crinja::Value.new("title")     => Utils::CrinjaUtils.preescaped_value(h.title, autoescape),
        Crinja::Value.new("permalink") => Utils::CrinjaUtils.preescaped_value(h.permalink, autoescape),
        Crinja::Value.new("children")  => Crinja::Value.new(toc_headers_to_crinja(h.children, autoescape)),
      })
    end
  end

  # Inject a dismissible error overlay into the HTML page for development feedback.
  # The overlay shows build warnings collected during rendering so developers
  # can spot template issues directly in the browser.
  private def inject_error_overlay(html : String, warnings : Array(String)) : String
    return html if warnings.empty?

    escaped_warnings = warnings.map { |w| HTML.escape(w) }
    list_items = escaped_warnings.map { |w|
      "<li style=\"margin-bottom:8px;line-height:1.5;\">#{w}</li>"
    }.join("\n")

    overlay = <<-OVERLAY
      <div id="hwaro-error-overlay" style="position:fixed;inset:0;z-index:99999;background:rgba(0,0,0,0.65);display:flex;align-items:center;justify-content:center;font-family:-apple-system,BlinkMacSystemFont,sans-serif;">
        <div style="background:#1e1e2e;color:#cdd6f4;border-radius:8px;padding:24px;max-width:720px;width:90%;max-height:80vh;overflow-y:auto;box-shadow:0 8px 32px rgba(0,0,0,0.4);">
          <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">
            <h2 style="margin:0;color:#f38ba8;font-size:18px;">Build Warning</h2>
            <button onclick="document.getElementById('hwaro-error-overlay').remove()" style="background:none;border:none;color:#cdd6f4;font-size:24px;cursor:pointer;padding:0 4px;">&times;</button>
          </div>
          <ul style="margin:0;padding:0 0 0 20px;">
            #{list_items}
          </ul>
        </div>
      </div>
      OVERLAY

    # Inject before </body> if present, otherwise append
    if idx = html.rindex("</body>")
      html.insert(idx, overlay)
    else
      html + overlay
    end
  end
end
