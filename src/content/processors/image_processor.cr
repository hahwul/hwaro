# Image processor for Hwaro
#
# Resizes images using stb libraries (statically linked, zero runtime dependencies):
# - stb_image.h        (decode JPG/PNG/BMP/GIF/TGA/PSD/HDR/PIC)
# - stb_image_write.h  (encode JPG/PNG/BMP)
# - stb_image_resize2.h (high-quality resize)
# and WebpEncoder (pure Crystal) for the optional `.webp` copies.
#
# Sources are JPG/PNG/BMP: what stb can both read and write back.
# GIF/TGA/PSD/HDR can be decoded but not written back, and stb cannot
# decode WebP at all, so they are excluded from IMAGE_EXTENSIONS.
#
# Usage in templates:
#   {{ resize_image(path="images/photo.jpg", width=800, height=600) }}
#
# Config (config.toml):
#   [image_processing]
#   enabled = true
#   widths = [320, 640, 1024, 1280]
#   quality = 85

require "base64"
require "../../ext/stb_bindings"
require "./webp_encoder"
require "../../models/config"

module Hwaro
  module Content
    module Processors
      module ImageProcessor
        extend self

        # Only formats that stb can both read AND write back correctly.
        IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".bmp"}

        # Maximum pixel count to prevent excessive memory allocation (64 megapixels)
        MAX_PIXELS = 64_000_000_i64

        # Most decoded bytes a source may claim per byte of file. No real
        # image comes close (deflate tops out near 1032:1, so even a 1-bit
        # palette PNG decoded to RGBA is ~33,000:1), but stb decodes a
        # truncated JPEG or BMP from zero padding: a 54-byte BMP whose header
        # says 26000x26000 made the build allocate 2 GB and write black
        # variants, one such file per image worker.
        MAX_DECODE_RATIO = 100_000_i64

        # Tighter ceilings for the formats that cannot compress that far. A
        # BMP is stored uncompressed (stb rejects RLE), so the most a real one
        # decodes to is a 1-bit palette image as RGBA: 32 bytes per byte. A
        # JPEG of one flat colour (the best case) decodes to ~700 per byte.
        # The PNG-sized ratio above let a 6 KB BMP claiming 16777216x3 pixels
        # and a 31 KB JPEG claiming 32767x16383 through to a 1.6 GB and a
        # 3.7 GB build.
        DECODE_RATIOS    = {".bmp" => 64_i64, ".jpg" => 5_000_i64}
        MIN_DECODE_RATIO = 64_i64 # the smallest of the above: below it no format needs a look

        # Longest side a source may have. stb_image_resize2 asserts (aborting
        # the whole build) once a side runs into the millions: a valid 72 KB
        # PNG of 8323327x3 pixels brought down every build, and so does any
        # 1-pixel-high image wider than about 3 million pixels, when it is
        # scaled to a few pixels. No real picture is near this.
        MAX_RESIZE_SIDE = 1 << 20

        # Most pixels a source may have. A flat 16000x16000 PNG is a few
        # hundred KB and took 1.3 GB to decode. The largest phone cameras
        # write 16320x12240.
        MAX_SOURCE_PIXELS = 200_000_000_i64

        # Largest width or height `dimensions` reports: stb refuses anything
        # bigger (STBI_MAX_DIMENSIONS), so a header claiming more is corrupt
        # and must not reach a page as `width="2147483647"`.
        MAX_DIMENSION = 1 << 24

        # Files (path + version) already warned about: an OG logo is decoded
        # again for every page, and must not print once per page.
        @@implausible_warned = Set(String).new
        @@implausible_mutex = Mutex.new

        # True (with a warning) when `path`'s header claims far more pixels
        # than the file could hold, more than a build should decode, or a side
        # stb cannot resize, so it must not be handed to `stbi_load`.
        # `desired` is the channel count the caller decodes to (0 = stored).
        def implausible_size?(path : String, desired : Int32 = 0) : Bool
          w = uninitialized LibC::Int
          h = uninitialized LibC::Int
          comp = uninitialized LibC::Int
          return false if LibStb.stbi_info(path, pointerof(w), pointerof(h), pointerof(comp)) == 0
          return false unless info = File.info?(path)
          # A BMP stored top-down has a negative height.
          rows = h.to_i64.abs
          reason = if w > MAX_RESIZE_SIDE || rows > MAX_RESIZE_SIDE
                     "#{w}x#{rows} is past the #{MAX_RESIZE_SIDE} pixels a side that can be resized"
                   elsif over_claimed?(path, w.to_i64 * rows * (desired > 0 ? desired : comp), info.size)
                     "its header claims #{w}x#{rows} pixels but the file is only #{info.size} bytes (truncated or corrupt)"
                   elsif w.to_i64 * rows > MAX_SOURCE_PIXELS
                     "#{w}x#{rows} is past the #{MAX_SOURCE_PIXELS // 1_000_000} megapixels a source image may have"
                   end
          return false unless reason
          if @@implausible_mutex.synchronize { @@implausible_warned.add?("#{path}:#{info.size}:#{info.modification_time.to_unix_ms}") }
            Logger.warn "#{path}: not processed, #{reason}"
          end
          true
        end

        # True when `claimed` decoded bytes are more than a file of `size` bytes
        # can hold in its format.
        private def over_claimed?(path : String, claimed : Int64, size : Int64) : Bool
          return false unless claimed > size * MIN_DECODE_RATIO
          head = Bytes.new(8)
          kind = sniff(head[0, read_header(path, head)])
          claimed > size * ((kind && DECODE_RATIOS[kind]?) || MAX_DECODE_RATIO)
        end

        # Decoded pixels held at once, over all image workers. A picture larger
        # than this on its own is processed alone.
        DECODE_SLOTS      = 8
        DECODE_SLOT_BYTES = 128_i64 * 1024 * 1024
        @@decode_slots = Channel(Nil).new(DECODE_SLOTS)
        @@decode_gate = Mutex.new

        # Waits for the share of the memory above that decoding `path` takes,
        # and returns it for `release_decode_memory`. A small file can decode
        # to a gigabyte (a flat PNG compresses 1,000:1), and every worker did
        # that at the same time.
        def hold_decode_memory(path : String, desired : Int32 = 0) : Int32
          w = uninitialized LibC::Int
          h = uninitialized LibC::Int
          comp = uninitialized LibC::Int
          return 0 if LibStb.stbi_info(path, pointerof(w), pointerof(h), pointerof(comp)) == 0
          bytes = w.to_i64 * h.to_i64.abs * (desired > 0 ? desired : comp)
          slots = (bytes // DECODE_SLOT_BYTES + 1).clamp(1, DECODE_SLOTS).to_i32
          # One fiber at a time collects slots: two holding half each would
          # wait for each other.
          @@decode_gate.synchronize { slots.times { @@decode_slots.send(nil) } }
          slots
        end

        def release_decode_memory(slots : Int32?) : Nil
          slots.try &.times { @@decode_slots.receive }
        end

        # Check if a file is a resizable image based on extension
        def image?(path : String) : Bool
          ext = File.extname(path).downcase
          IMAGE_EXTENSIONS.includes?(ext)
        end

        # Read the intrinsic {width, height} of an image from its file header
        # without decoding pixel data (pure Crystal, no stb round-trip).
        # Supports the formats `image?` accepts (PNG/JPEG/BMP) plus GIF, WebP
        # and SVG (read-only formats, measured for content `<img>` sizes);
        # returns nil for anything unreadable so callers can fall back to
        # other heuristics. Used by the warm-build variant-reuse check: inferring
        # the source width from the largest on-disk variant silently ignored
        # newly configured LARGER widths (the variant set "matched" after
        # clamping to the stale inferred width).
        #
        # The format comes from the file's leading bytes, the way stb picks a
        # decoder, so a PNG saved as `x.jpg` is measured like the PNG it is;
        # the extension only decides what has no magic number (SVG).
        def dimensions(path : String) : {Int32, Int32}?
          return unless File.file?(path)
          header = Bytes.new(30)
          head = header[0, read_header(path, header)]
          size = case sniff(head) || File.extname(path).downcase
                 when ".png"          then png_dimensions(head)
                 when ".jpg", ".jpeg" then jpeg_dimensions(path)
                 when ".bmp"          then bmp_dimensions(head)
                 when ".gif"          then gif_dimensions(head)
                 when ".webp"         then webp_dimensions(head)
                 when ".svg"          then svg_dimensions(path)
                 end
          size if size && size.max <= MAX_DIMENSION
        rescue ex
          # A best-effort probe: a hostile or truncated header must never
          # fail the page that asked (callers fall back to no size).
          Logger.debug "image dimensions: #{path}: #{ex.message}"
          nil
        end

        # True for an animated PNG (an `acTL` chunk ahead of the first `IDAT`),
        # by content, whatever the extension. stb decodes only its default
        # frame, so a variant cut from it would be a still: such a file is
        # published as is, like a GIF.
        def animated_png?(path : String) : Bool
          File.open(path) do |io|
            io.read_buffering = false
            sig = Bytes.new(8)
            return false unless io.read(sig) == 8 && sig == PNG_SIGNATURE
            chunk = Bytes.new(8)
            # Chunks before IDAT are a handful; the cap bounds a hostile file.
            256.times do
              return false unless io.read(chunk) == 8
              case String.new(chunk[4, 4])
              when "acTL"         then return true
              when "IDAT", "IEND" then return false
              end
              io.skip(IO::ByteFormat::BigEndian.decode(UInt32, chunk[0, 4]).to_i64 + 4)
            end
          end
          false
        rescue IO::Error
          false
        end

        # `resize_image(op=…)` operations and crop anchors.
        RESIZE_OPS = {"fit", "fill", "crop"}
        ANCHORS    = {"center", "top", "bottom", "left", "right", "top_left", "top_right", "bottom_left", "bottom_right"}

        # One `fill` / `crop` variant of `source` written to `dest`.
        #   fill: scale to cover width×height, then crop to exactly that box
        #         around `anchor` (may upscale — the box is the contract).
        #   crop: no scaling; cut a width×height region at `anchor`, clamped
        #         to the source size.
        # Returns the written {width, height}, or nil when the source cannot
        # be decoded or the variant cannot be written.
        def transform(source : String, dest : String, width : Int32, height : Int32,
                      op : String, anchor : String, quality : Int32 = 85) : {Int32, Int32}?
          return unless width > 0 && height > 0
          src_w = uninitialized LibC::Int
          src_h = uninitialized LibC::Int
          channels = uninitialized LibC::Int
          return if animated_png?(source) || implausible_size?(source)
          held = hold_decode_memory(source)
          pixels = LibStb.stbi_load(source, pointerof(src_w), pointerof(src_h), pointerof(channels), 0)
          return if pixels.null?

          begin
            return if src_w <= 0 || src_h <= 0 || channels <= 0
            # Cut from the picture as it is DISPLAYED (EXIF-oriented).
            return unless upright = reorient(pixels, src_w, src_h, channels, orientation(source))
            pixels, src_w, src_h = upright
            # Source region to read, and the output size it maps onto.
            if op == "fill"
              scale = Math.max(width / src_w, height / src_h)
              region_w = (width / scale).round.to_i32.clamp(1, src_w)
              region_h = (height / scale).round.to_i32.clamp(1, src_h)
              out_w, out_h = width, height
            else
              region_w = out_w = Math.min(width, src_w.to_i32)
              region_h = out_h = Math.min(height, src_h.to_i32)
            end
            return if out_w.to_i64 * out_h.to_i64 > MAX_PIXELS

            x, y = anchor_offset(anchor, src_w - region_w, src_h - region_h)
            stride = src_w * channels
            region = pixels + (y.to_i64 * stride + x.to_i64 * channels)
            out_pixels = LibC.malloc(out_w.to_i64 * out_h * channels).as(UInt8*)
            return if out_pixels.null?

            begin
              if region_w == out_w && region_h == out_h
                row = out_w * channels
                out_h.times { |r| (out_pixels + r.to_i64 * row).copy_from(region + r.to_i64 * stride, row) }
              else
                resized = LibStb.stbir_resize_uint8_srgb(
                  region, region_w, region_h, stride,
                  out_pixels, out_w, out_h, 0,
                  stbir_layout(channels)
                )
                return if resized.null?
              end
              Hwaro::Utils::FileSafe.mkdir_p(File.dirname(dest))
              return unless write_image(dest, File.extname(dest).downcase, out_w, out_h, channels.to_i32, out_pixels, quality.clamp(1, 100))
              {out_w, out_h}
            ensure
              LibC.free(out_pixels.as(Void*))
            end
          ensure
            LibStb.stbi_image_free(pixels.as(Void*))
          end
        ensure
          release_decode_memory(held)
        end

        # Top-left corner of a region inside `slack_x`×`slack_y` spare pixels.
        private def anchor_offset(anchor : String, slack_x : Int32, slack_y : Int32) : {Int32, Int32}
          x = anchor.ends_with?("left") ? 0 : anchor.ends_with?("right") ? slack_x : slack_x // 2
          y = anchor.starts_with?("top") ? 0 : anchor.starts_with?("bottom") ? slack_y : slack_y // 2
          {x, y}
        end

        # Generate LQIP data URI and dominant color from the thumbnail in one pass.
        # Returns {data_uri, dominant_color_hex} or nil on failure.
        def generate_lqip_with_color(pixels : UInt8*, src_w : Int32, src_h : Int32, channels : Int32,
                                     lqip_width : Int32 = 32, quality : Int32 = 20) : {String, String}?
          return if lqip_width <= 0
          return if src_w <= 0 || src_h <= 0 || channels <= 0

          # Don't upscale — cap thumbnail width to source width
          effective_width = Math.min(lqip_width, src_w)
          out_w, out_h = calculate_dimensions(src_w, src_h, effective_width)
          return if out_w <= 0 || out_h <= 0

          pixel_count = out_w.to_i64 * out_h.to_i64
          return if pixel_count > MAX_PIXELS
          buf_size = pixel_count * channels.to_i64

          thumb_pixels = LibC.malloc(buf_size).as(UInt8*)
          return if thumb_pixels.null?

          begin
            resized = LibStb.stbir_resize_uint8_srgb(
              pixels, src_w, src_h, 0,
              thumb_pixels, out_w, out_h, 0,
              stbir_layout(channels)
            )
            return if resized.null?

            # Compute dominant color from the tiny thumbnail (cheap)
            dom_color = dominant_color(thumb_pixels, out_w, out_h, channels)
            flatten_onto_white(thumb_pixels, pixel_count, channels)

            jpg_buf = Pointer(UInt8).null
            jpg_len = 0_i32
            ok = LibStb.hwaro_write_jpg_to_mem(
              thumb_pixels, out_w, out_h, channels,
              quality, pointerof(jpg_buf), pointerof(jpg_len)
            )
            return if ok == 0 || jpg_buf.null? || jpg_len <= 0

            begin
              bytes = Bytes.new(jpg_buf, jpg_len)
              b64 = Base64.strict_encode(bytes)
              {"data:image/jpeg;base64,#{b64}", dom_color}
            ensure
              LibC.free(jpg_buf.as(Void*))
            end
          ensure
            LibC.free(thumb_pixels.as(Void*))
          end
        end

        # Compute dominant color as a hex string (e.g., "#a3b2c1").
        # Channels: 1=gray, 2=gray+alpha, 3=RGB, 4=RGBA
        #
        # Pixels are weighted by alpha: a transparent pixel's color bytes are
        # invisible (usually black), so averaging them in darkened every logo
        # on a transparent background. A fully transparent image has no color
        # and gets the white its LQIP is flattened onto.
        def dominant_color(pixels : UInt8*, w : Int32, h : Int32, channels : Int32) : String
          return "#000000" if w <= 0 || h <= 0 || channels <= 0

          total = w.to_i64 * h.to_i64
          return "#000000" if total == 0

          sum_r = 0_i64
          sum_g = 0_i64
          sum_b = 0_i64
          weight = 0_i64

          is_rgb = channels >= 3 # 3=RGB, 4=RGBA
          has_alpha = channels == 2 || channels == 4

          total.times do |i|
            offset = i * channels
            a = has_alpha ? pixels[offset + channels - 1].to_i64 : 1_i64
            weight += a
            sum_r += pixels[offset].to_i64 * a
            if is_rgb
              sum_g += pixels[offset + 1].to_i64 * a
              sum_b += pixels[offset + 2].to_i64 * a
            end
          end
          return "#ffffff" if weight == 0

          r = (sum_r // weight).clamp(0, 255)
          g = is_rgb ? (sum_g // weight).clamp(0, 255) : r
          b = is_rgb ? (sum_b // weight).clamp(0, 255) : r

          "#%02x%02x%02x" % {r, g, b}
        end

        # Composite gray+alpha / RGBA pixels onto white in place. JPEG has no
        # alpha, so the LQIP kept the (usually black) color bytes under
        # transparent pixels. White, not the dominant color: the documented
        # blur-up keeps the LQIP as the <img> background, so it shows through
        # the loaded image's transparent areas, and a flat dominant-color fill
        # would swallow a one-color logo drawn over it. Opaque pixels are
        # left untouched.
        private def flatten_onto_white(pixels : UInt8*, count : Int64, channels : Int32) : Nil
          return unless channels == 2 || channels == 4
          alpha_at = channels - 1
          count.times do |i|
            px = pixels + i * channels
            a = px[alpha_at].to_i32
            next if a == 255
            alpha_at.times do |c|
              px[c] = ((px[c].to_i32 * a + 255 * (255 - a) + 127) // 255).to_u8
            end
          end
        end

        # Combined resize + LQIP in a single decode pass.
        # Returns {width_map, lqip_data_uri_or_nil, dominant_color_hex}
        #
        # `authored` (when given) is asked about each `<name>_<w>w.<ext>` this
        # would write: true means a file the site itself publishes under that
        # name, which is left alone — that width is simply not generated.
        #
        # `extra` names further output formats by its keys (`"webp"`); each
        # width is then also written as `<name>_<w>w.<format>` from the same
        # resized pixels, and the format's `width => path` map is filled in.
        def resize_and_lqip(
          source : String,
          dest_dir : String,
          widths : Array(Int32),
          quality : Int32 = 85,
          lqip_width : Int32 = 32,
          lqip_quality : Int32 = 20,
          authored : Proc(String, Bool)? = nil,
          extra : Hash(String, Hash(Int32, String))? = nil,
        ) : {Hash(Int32, String), String?, String}
          result_map = {} of Int32 => String
          lqip_uri = nil
          dom_color = "#000000"

          return {result_map, lqip_uri, dom_color} unless File.exists?(source)
          return {result_map, lqip_uri, dom_color} if animated_png?(source) || implausible_size?(source)
          quality = quality.clamp(1, 100)
          held = hold_decode_memory(source)

          src_w = uninitialized LibC::Int
          src_h = uninitialized LibC::Int
          channels = uninitialized LibC::Int
          pixels = LibStb.stbi_load(source, pointerof(src_w), pointerof(src_h), pointerof(channels), 0)

          if pixels.null?
            Logger.debug "Image load failed '#{source}'"
            return {result_map, lqip_uri, dom_color}
          end

          # Declare outside begin so ensure always has a valid pointer to free
          smallest_pixels : UInt8* = Pointer(UInt8).null
          smallest_w = 0_i32
          smallest_h = 0_i32

          begin
            return {result_map, lqip_uri, dom_color} if src_w <= 0 || src_h <= 0 || channels <= 0
            # Variants are cut from the picture as it is DISPLAYED (EXIF-oriented).
            unless upright = reorient(pixels, src_w, src_h, channels, orientation(source))
              return {result_map, lqip_uri, dom_color}
            end
            pixels, src_w, src_h = upright

            ext = File.extname(source).downcase
            # A variant is a name hwaro makes up, so it is spelled NFC like
            # the page URLs whatever form the source name is stored in.
            basename = Hwaro::Utils::PathUtils.nfc(File.basename(source, File.extname(source)))
            Hwaro::Utils::FileSafe.mkdir_p(dest_dir)

            # Resize variants (sorted ascending so smallest is processed first)
            sorted_widths = widths.sort
            sorted_widths.each do |width|
              out_w, out_h = calculate_dimensions(src_w.to_i32, src_h.to_i32, width)
              next if out_w <= 0 || out_h <= 0

              if out_w >= src_w && out_h >= src_h
                # Source is smaller than the requested width — don't upscale.
                # Key the variant by the TRUE intrinsic width (src_w) and write a
                # single copy reused across all larger requested widths, so the
                # srcset descriptor is honest (never a "1280w" pointing at a
                # 500px file) and no byte-identical duplicates are emitted.
                actual = src_w.to_i32
                unless result_map.has_key?(actual) || authored.try(&.call("#{basename}_#{actual}w#{ext}"))
                  dest = File.join(dest_dir, "#{basename}_#{actual}w#{ext}")
                  # Atomic: a serve rebuild must never expose a truncated
                  # variant to an in-flight request for that path.
                  Hwaro::Utils::FileSafe.atomic_copy(source, dest)
                  result_map[actual] = dest
                end
                # Another format cannot be copied: encode the source as is.
                extra.try &.each do |format, map|
                  name = "#{basename}_#{actual}w.#{format}"
                  next if map.has_key?(actual) || authored.try(&.call(name))
                  dest = File.join(dest_dir, name)
                  map[actual] = dest if write_image(dest, ".#{format}", src_w, src_h, channels.to_i32, pixels, quality)
                end
                next
              end

              want = !authored.try(&.call("#{basename}_#{width}w#{ext}"))
              formats = extra.try(&.keys.reject { |format| authored.try(&.call("#{basename}_#{width}w.#{format}")) }) || [] of String
              next unless want || formats.present?
              dest = File.join(dest_dir, "#{basename}_#{width}w#{ext}")
              pixel_count = out_w.to_i64 * out_h.to_i64
              next if pixel_count > MAX_PIXELS
              buf_size = pixel_count * channels.to_i64

              out_pixels = LibC.malloc(buf_size).as(UInt8*)
              next if out_pixels.null?

              begin
                resized = LibStb.stbir_resize_uint8_srgb(
                  pixels, src_w, src_h, 0,
                  out_pixels, out_w, out_h, 0,
                  stbir_layout(channels)
                )
                unless resized.null?
                  if want && write_image(dest, ext, out_w, out_h, channels.to_i32, out_pixels, quality)
                    result_map[width] = dest
                  end
                  formats.each do |format|
                    format_dest = File.join(dest_dir, "#{basename}_#{width}w.#{format}")
                    if extra && write_image(format_dest, ".#{format}", out_w, out_h, channels.to_i32, out_pixels, quality)
                      extra[format][width] = format_dest
                    end
                  end

                  # Keep the smallest variant alive as LQIP source (one the
                  # source format writes, so extra formats never move it)
                  if want && lqip_width > 0 && smallest_pixels.null?
                    smallest_pixels = out_pixels
                    smallest_w = out_w
                    smallest_h = out_h
                    out_pixels = Pointer(UInt8).null
                  end
                end
              ensure
                LibC.free(out_pixels.as(Void*)) unless out_pixels.null?
              end
            end

            # LQIP generation — use smallest resize variant as source when available
            # (e.g. 320px → 32px is ~155× cheaper than 4000px → 32px)
            if lqip_width > 0
              lqip_src = smallest_pixels.null? ? pixels : smallest_pixels
              lqip_src_w = smallest_pixels.null? ? src_w.to_i32 : smallest_w
              lqip_src_h = smallest_pixels.null? ? src_h.to_i32 : smallest_h

              lqip_result = generate_lqip_with_color(lqip_src, lqip_src_w, lqip_src_h, channels.to_i32, lqip_width, lqip_quality)
              if lqip_result
                lqip_uri = lqip_result[0]
                dom_color = lqip_result[1]
              end
            end
          ensure
            LibC.free(smallest_pixels.as(Void*)) unless smallest_pixels.null?
            LibStb.stbi_image_free(pixels.as(Void*)) unless pixels.null?
          end

          {result_map, lqip_uri, dom_color}
        ensure
          release_decode_memory(held)
        end

        # --- Private helpers ---

        PNG_SIGNATURE = Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

        # Read the start of `path` into `header`; the byte count read.
        # Unbuffered: a buffered File allocates a 32 KiB read buffer for this
        # one small read, per image per build (6 MiB of garbage for 200).
        private def read_header(path : String, header : Bytes) : Int32
          File.open(path) do |io|
            io.read_buffering = false
            io.read(header)
          end
        end

        # The extension (".png", ".jpg", ".gif", ".bmp", ".webp") a file's
        # leading bytes announce; nil when they match none of those.
        private def sniff(head : Bytes) : String?
          if head.size >= 8 && head[0, 8] == PNG_SIGNATURE
            ".png"
          elsif head.size >= 2 && head[0] == 0xFF && head[1] == 0xD8
            ".jpg"
          elsif head.size >= 6 && (head[0, 6] == "GIF87a".to_slice || head[0, 6] == "GIF89a".to_slice)
            ".gif"
          elsif head.size >= 2 && head[0] == 0x42 && head[1] == 0x4D
            ".bmp"
          elsif head.size >= 12 && head[0, 4] == "RIFF".to_slice && head[8, 4] == "WEBP".to_slice
            ".webp"
          end
        end

        # PNG: width/height are big-endian UInt32s at offsets 16/20 (IHDR).
        private def png_dimensions(header : Bytes) : {Int32, Int32}?
          return if header.size < 24
          return unless header[0, 8] == PNG_SIGNATURE
          width = IO::ByteFormat::BigEndian.decode(UInt32, header[16, 4])
          height = IO::ByteFormat::BigEndian.decode(UInt32, header[20, 4])
          return if width == 0 || height == 0 || width > Int32::MAX || height > Int32::MAX
          {width.to_i32, height.to_i32}
        end

        # JPEG: the DISPLAYED size. The SOF frame header holds the stored
        # pixel size; an EXIF Orientation of 5-8 (a phone photo held upright)
        # turns the picture a quarter turn, so the stored width is the shown
        # height — the size a browser lays the original out at and the one
        # the rotated variants (see `reorient`) come out at.
        private def jpeg_dimensions(path : String) : {Int32, Int32}?
          return unless frame = jpeg_frame(path)
          width, height, orientation = frame
          orientation >= 5 ? {height, width} : {width, height}
        end

        # EXIF Orientation (1-8) of the picture a decoder returns for `path`:
        # 1 (upright, or no tag) for everything but a JPEG that carries one.
        def orientation(path : String) : Int32
          jpeg_frame(path).try(&.[2]) || 1
        rescue
          1
        end

        # Scan the marker stream for the first SOF frame header (C0–CF,
        # excluding the non-frame C4/C8/CC markers; height/width are
        # big-endian UInt16s at offsets 3/5 of its payload), noting the EXIF
        # Orientation of an APP1 segment on the way. {stored width, stored
        # height, orientation}.
        private def jpeg_frame(path : String) : {Int32, Int32, Int32}?
          orientation = 1
          File.open(path) do |io|
            return unless io.read_byte == 0xFF && io.read_byte == 0xD8
            loop do
              byte = io.read_byte
              return if byte.nil?
              next unless byte == 0xFF
              marker = io.read_byte
              return if marker.nil?
              next if marker == 0xFF               # fill bytes
              next if marker == 0x00               # stuffed byte (not a marker)
              next if (0xD0..0xD9).covers?(marker) # RST/SOI/EOI: no payload
              length = io.read_bytes(UInt16, IO::ByteFormat::BigEndian)
              return if length < 2
              if (0xC0..0xCF).covers?(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
                return if length < 7
                io.read_byte # sample precision
                height = io.read_bytes(UInt16, IO::ByteFormat::BigEndian)
                width = io.read_bytes(UInt16, IO::ByteFormat::BigEndian)
                return if width == 0 || height == 0
                return {width.to_i32, height.to_i32, orientation}
              elsif marker == 0xE1 && length >= 16
                payload = Bytes.new(length - 2)
                io.read_fully(payload)
                orientation = exif_orientation(payload) || orientation
                next
              end
              io.skip(length - 2)
            end
          end
        end

        # The Orientation (1-8) in an APP1 payload ("Exif\0\0" + TIFF), or
        # nil when it is not Exif, has no such tag or is malformed.
        private def exif_orientation(payload : Bytes) : Int32?
          return unless payload.size >= 14 && payload[0, 6] == "Exif\0\0".to_slice
          tiff = payload + 6
          format = case String.new(tiff[0, 2])
                   when "II" then IO::ByteFormat::LittleEndian
                   when "MM" then IO::ByteFormat::BigEndian
                   else           return
                   end
          return unless format.decode(UInt16, tiff[2, 2]) == 42
          ifd = format.decode(UInt32, tiff[4, 4]).to_i64
          return unless ifd + 2 <= tiff.size
          count = format.decode(UInt16, tiff[ifd, 2]).to_i32
          count.times do |i|
            entry = ifd + 2 + i.to_i64 * 12
            return unless entry + 12 <= tiff.size
            next unless format.decode(UInt16, tiff[entry, 2]) == 0x0112
            # type SHORT, one value, stored in the entry's value field
            return unless format.decode(UInt16, tiff[entry + 2, 2]) == 3 && format.decode(UInt32, tiff[entry + 4, 4]) == 1
            value = format.decode(UInt16, tiff[entry + 8, 2]).to_i32
            return value if value.in?(1..8)
            return
          end
          nil
        end

        # Turn decoded `pixels` (w×h, `channels` interleaved) upright for
        # EXIF `orientation` 2-8, into a freshly allocated buffer, and free
        # the input. stb decodes the stored pixels and the encoders write no
        # EXIF, so a variant cut from them would show a phone photo on its
        # side. Orientation 1 (and anything unknown) hands the input back.
        # Returns {pixels, width, height}; nil if the new buffer cannot be
        # allocated (the input is then untouched).
        def reorient(pixels : UInt8*, w : Int32, h : Int32, channels : Int32, orientation : Int32) : {UInt8*, Int32, Int32}?
          return {pixels, w, h} unless orientation.in?(2..8)
          dw, dh = orientation >= 5 ? {h, w} : {w, h}
          out_pixels = LibC.malloc(dw.to_i64 * dh * channels).as(UInt8*)
          return if out_pixels.null?
          dh.times do |y|
            dw.times do |x|
              sx, sy = case orientation
                       when 2 then {w - 1 - x, y}
                       when 3 then {w - 1 - x, h - 1 - y}
                       when 4 then {x, h - 1 - y}
                       when 5 then {y, x}
                       when 6 then {y, h - 1 - x}
                       when 7 then {w - 1 - y, h - 1 - x}
                       else        {w - 1 - y, x}
                       end
              (out_pixels + (y.to_i64 * dw + x) * channels).copy_from(pixels + (sy.to_i64 * w + sx) * channels, channels)
            end
          end
          LibStb.stbi_image_free(pixels.as(Void*))
          {out_pixels, dw, dh}
        end

        # BMP: signature "BM"; the DIB header size at offset 14 decides the
        # layout. BITMAPCOREHEADER (12, OS/2): width/height are little-endian
        # UInt16s at 18/20. BITMAPINFOHEADER and its larger V4/V5 kin (>= 40):
        # little-endian Int32s at 18/22, where the height may be negative
        # (top-down rows) — the magnitude is the pixel height. Any other
        # header size is not measured.
        private def bmp_dimensions(header : Bytes) : {Int32, Int32}?
          return if header.size < 26
          return unless header[0] == 0x42 && header[1] == 0x4D
          dib_size = IO::ByteFormat::LittleEndian.decode(UInt32, header[14, 4])
          if dib_size == 12
            width = IO::ByteFormat::LittleEndian.decode(UInt16, header[18, 2]).to_i32
            height = IO::ByteFormat::LittleEndian.decode(UInt16, header[20, 2]).to_i32
          elsif dib_size >= 40
            width = IO::ByteFormat::LittleEndian.decode(Int32, header[18, 4])
            height = IO::ByteFormat::LittleEndian.decode(Int32, header[22, 4])
            return if height == Int32::MIN # .abs would overflow
            height = height.abs
          else
            return
          end
          return if width <= 0 || height == 0
          {width, height}
        end

        # GIF: "GIF87a"/"GIF89a"; logical screen width/height are
        # little-endian UInt16s at offsets 6/8.
        private def gif_dimensions(header : Bytes) : {Int32, Int32}?
          return if header.size < 10
          return unless String.new(header[0, 6]).in?("GIF87a", "GIF89a")
          width = IO::ByteFormat::LittleEndian.decode(UInt16, header[6, 2]).to_i32
          height = IO::ByteFormat::LittleEndian.decode(UInt16, header[8, 2]).to_i32
          return if width == 0 || height == 0
          {width, height}
        end

        # WebP: "RIFF"…"WEBP", then the first chunk decides the layout —
        #   VP8  (lossy):    14-bit LE width/height at 26/28;
        #   VP8L (lossless): 14-bit (value - 1) fields packed from offset 21;
        #   VP8X (extended): 24-bit LE (value - 1) canvas size at 24/27.
        private def webp_dimensions(header : Bytes) : {Int32, Int32}?
          return if header.size < 30
          return unless String.new(header[0, 4]) == "RIFF" && String.new(header[8, 4]) == "WEBP"
          width, height = case String.new(header[12, 4])
                          when "VP8 "
                            return unless header[23] == 0x9D && header[24] == 0x01 && header[25] == 0x2A
                            {IO::ByteFormat::LittleEndian.decode(UInt16, header[26, 2]).to_i32 & 0x3FFF,
                             IO::ByteFormat::LittleEndian.decode(UInt16, header[28, 2]).to_i32 & 0x3FFF}
                          when "VP8L"
                            return unless header[20] == 0x2F
                            bits = IO::ByteFormat::LittleEndian.decode(UInt32, header[21, 4])
                            {(bits & 0x3FFF).to_i32 + 1, ((bits >> 14) & 0x3FFF).to_i32 + 1}
                          when "VP8X"
                            {(header[24].to_i32 | header[25].to_i32 << 8 | header[26].to_i32 << 16) + 1,
                             (header[27].to_i32 | header[28].to_i32 << 8 | header[29].to_i32 << 16) + 1}
                          else
                            return
                          end
          return if width == 0 || height == 0
          {width, height}
        end

        SVG_TAG_RE     = /<(?:[\w.-]++:)?svg(?=[\s\/>])((?:[^"'<>]++|"[^"]*+"|'[^']*+')*+)>/i
        SVG_ATTR_RE    = /\s++([^\s=\/>]++)\s*+=\s*+(?:"([^"]*+)"|'([^']*+)')/
        SVG_NUMBER     = %q([+-]?(?:[0-9]++(?:\.[0-9]*+)?|\.[0-9]++)(?:[eE][+-]?[0-9]++)?)
        SVG_LENGTH_RE  = /\A\s*+(#{SVG_NUMBER})\s*+(?:px\s*+)?\z/i
        SVG_VIEWBOX_RE = /\A\s*+#{SVG_NUMBER}[\s,]++#{SVG_NUMBER}[\s,]++(#{SVG_NUMBER})[\s,]++(#{SVG_NUMBER})\s*+\z/

        # SVG: the root element's unitless/px `width`/`height`; a missing one
        # follows the `viewBox` aspect ratio, and with neither the viewBox
        # size itself is used. Percentages, ems and other units are skipped.
        # Only the first 64 KiB are read — the root tag sits at the top.
        private def svg_dimensions(path : String) : {Int32, Int32}?
          buf = Bytes.new(65_536)
          read = File.open(path, &.read(buf))
          text = strip_xml_comments(String.new(buf[0, read]).scrub)
          return unless text && (tag = text.match(SVG_TAG_RE))
          w = h = nil
          view_box = nil
          tag[1].scan(SVG_ATTR_RE) do |attribute|
            value = attribute[2]? || attribute[3]
            case attribute[1].downcase
            when "width"   then w = svg_pixel_length(value)
            when "height"  then h = svg_pixel_length(value)
            when "viewbox" then view_box = value
            end
          end
          if (!w || !h) && (vb = view_box.try(&.match(SVG_VIEWBOX_RE)))
            vb_w, vb_h = vb[1].to_f?, vb[2].to_f?
            if vb_w && vb_h && vb_w.finite? && vb_h.finite? && vb_w > 0 && vb_h > 0
              w ||= h ? h * vb_w / vb_h : vb_w
              h ||= w * vb_h / vb_w
            end
          end
          return unless w && h
          width, height = w.round, h.round
          return unless width.in?(1.0..Int32::MAX.to_f) && height.in?(1.0..Int32::MAX.to_f)
          {width.to_i32, height.to_i32}
        end

        private def svg_pixel_length(value : String) : Float64?
          length = value.match(SVG_LENGTH_RE).try(&.[1].to_f?)
          length if length && length >= 0
        end

        # `text` without its `<!-- … -->` comments, so a commented-out `<svg>`
        # tag is not mistaken for the root. nil when a comment never closes:
        # everything after it is comment (or cut off by the read limit), so
        # there is no root to measure. Linear scan — no backtracking regex.
        private def strip_xml_comments(text : String) : String?
          return text unless text.includes?("<!--")
          String.build do |io|
            pos = 0
            while start = text.index("<!--", pos)
              io << text[pos, start - pos]
              stop = text.index("-->", start + 4)
              return unless stop
              pos = stop + 3
            end
            io << text[pos..]
          end
        end

        # Calculate output dimensions preserving aspect ratio.
        # Returns {0, 0} for invalid inputs to signal caller to skip.
        # Map a decoded channel count to the stbir_pixel_layout the sRGB
        # resize entry point expects. Counts map 1:1 (1→1CHANNEL, 3→RGB,
        # 4→RGBA) EXCEPT gray+alpha: layout 2 (STBIR_2CHANNEL) declares "no
        # transparency channel", so the sRGB codepath would gamma-decode the
        # alpha bytes as if they were color, warping transparency gradients.
        # STBIR_RA (9) keeps alpha linear and alpha-weights the filter.
        private def stbir_layout(channels : Int32) : Int32
          channels == 2 ? 9 : channels
        end

        # Width-only proportional scaling (every caller passes a target width).
        private def calculate_dimensions(src_w : Int32, src_h : Int32, target_w : Int32) : {Int32, Int32}
          # Guard against zero source dimensions (prevents division by zero)
          return {0, 0} if src_w <= 0 || src_h <= 0
          return {src_w, src_h} unless target_w > 0

          scale = target_w.to_f / src_w
          {target_w, saturating_i32(src_h * scale)}
        end

        # Round a scaled dimension to at least 1, SATURATING at Int32::MAX.
        # `[image_processing] widths` is only bounded below (`> 0`), so an
        # absurd entry makes the proportional side exceed Int32 and the plain
        # `.round.to_i32` raised a bare `OverflowError` — an unclassified crash
        # of the whole build instead of a skipped variant. Saturating hands the
        # oversized size to the existing MAX_PIXELS guard, which declines it
        # with a debug line and moves on.
        private def saturating_i32(value : Float64) : Int32
          return 1 if value.nan? || value < 1
          return Int32::MAX if value >= Int32::MAX.to_f
          value.round.to_i32.clamp(1, Int32::MAX)
        end

        # Write image in the appropriate format based on extension.
        #
        # The encode goes to a same-directory temp file that is renamed into
        # place, mirroring `FileSafe.atomic_write`/`atomic_copy`. stb's writers
        # open the destination with O_TRUNC and then stream the encoded bytes,
        # so a variant being regenerated (serve rebuild, warm `--cache` build)
        # was observably 0 bytes and then every intermediate size while the
        # encoder ran — and `hwaro serve` answers requests for that very
        # `_640w.jpg` from fibers of this process, handing the browser a
        # truncated image that nothing retries. Rename is atomic within a
        # filesystem, so a reader sees the old variant or the new one. A failed
        # encode now also leaves the previous variant intact instead of a
        # half-written file. The output format still comes from `ext`, never
        # from the temp file's name, so the `.tmp` suffix changes nothing.
        private def write_image(path : String, ext : String, w : Int32, h : Int32, channels : Int32, data : UInt8*, quality : Int32) : Bool
          tmp = Utils::FileSafe.temp_path(path)
          begin
            ok = case ext
                 when ".png"
                   LibStb.stbi_write_png(tmp, w, h, channels, data.as(Void*), w * channels) != 0
                 when ".jpg", ".jpeg"
                   LibStb.stbi_write_jpg(tmp, w, h, channels, data.as(Void*), quality) != 0
                 when ".bmp"
                   LibStb.stbi_write_bmp(tmp, w, h, channels, data.as(Void*)) != 0
                 when ".webp"
                   # Always lossy (99 at most): `quality = 100` asks for the
                   # best JPEG, and lossless WebP of a photo is far larger.
                   pixels = Bytes.new(data, w.to_i64 * h * channels, read_only: true)
                   if webp = WebpEncoder.encode(pixels, w, h, channels, Math.min(quality, 99))
                     File.write(tmp, webp)
                     true
                   else
                     false
                   end
                 else
                   false
                 end
            return false unless ok

            File.rename(tmp, path)
            true
          rescue ex : File::Error
            # A destination that cannot be replaced (a stale directory sitting
            # on the variant's name, a read-only output tree) used to surface
            # as "the encoder returned 0". Keep that shape: callers already
            # treat false as "skip this variant" and log it, so the rename must
            # not turn it into a raw exception that aborts the build.
            Logger.debug "Failed to publish resized image '#{path}': #{ex.message}"
            false
          ensure
            # Removes the temp file on every path that did not rename it away
            # (unsupported extension, encoder failure, a rename that raised).
            # After a successful rename it is already gone, so this is a no-op.
            File.delete?(tmp)
          end
        end
      end
    end
  end
end
