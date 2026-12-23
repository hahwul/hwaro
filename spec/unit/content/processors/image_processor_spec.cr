require "../../../spec_helper"
require "../../../../src/content/processors/image_processor"

# One variant through the build's resize path (`resize_and_lqip`, no LQIP),
# written next to the source as `<name>_<width>w.<ext>`.
private def resize_variant(src : String, width : Int32, quality : Int32 = 85) : String?
  Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, File.dirname(src), [width], quality, 0)[0].values.first?
end

describe Hwaro::Content::Processors::ImageProcessor do
  describe ".image?" do
    it "returns true for supported image extensions" do
      Hwaro::Content::Processors::ImageProcessor.image?("photo.jpg").should be_true
      Hwaro::Content::Processors::ImageProcessor.image?("photo.jpeg").should be_true
      Hwaro::Content::Processors::ImageProcessor.image?("icon.png").should be_true
      Hwaro::Content::Processors::ImageProcessor.image?("scan.bmp").should be_true
    end

    it "returns false for unsupported formats" do
      Hwaro::Content::Processors::ImageProcessor.image?("anim.gif").should be_false
      Hwaro::Content::Processors::ImageProcessor.image?("pic.webp").should be_false
      Hwaro::Content::Processors::ImageProcessor.image?("raw.tiff").should be_false
      Hwaro::Content::Processors::ImageProcessor.image?("photo.tga").should be_false
    end

    it "returns false for non-image files" do
      Hwaro::Content::Processors::ImageProcessor.image?("style.css").should be_false
      Hwaro::Content::Processors::ImageProcessor.image?("script.js").should be_false
      Hwaro::Content::Processors::ImageProcessor.image?("page.md").should be_false
      Hwaro::Content::Processors::ImageProcessor.image?("data.json").should be_false
    end

    it "is case insensitive" do
      Hwaro::Content::Processors::ImageProcessor.image?("PHOTO.JPG").should be_true
      Hwaro::Content::Processors::ImageProcessor.image?("Image.PNG").should be_true
    end

    it "returns false for empty string" do
      Hwaro::Content::Processors::ImageProcessor.image?("").should be_false
    end

    it "returns false for extensionless file" do
      Hwaro::Content::Processors::ImageProcessor.image?("Makefile").should be_false
    end
  end

  describe ".resize_and_lqip variants" do
    it "resizes a PNG image and verifies dimensions" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "test.png")
        dest = File.join(dir, "test_2w.png")

        pixels = Bytes.new(4 * 4 * 3, 255_u8)
        LibStb.stbi_write_png(src, 4, 4, 3, pixels.to_unsafe.as(Void*), 4 * 3)

        result = resize_variant(src, 2, 85)
        result.should eq(dest)
        File.exists?(dest).should be_true

        w = uninitialized LibC::Int
        h = uninitialized LibC::Int
        c = uninitialized LibC::Int
        out_pixels = LibStb.stbi_load(dest, pointerof(w), pointerof(h), pointerof(c), 0)
        out_pixels.null?.should be_false
        w.should eq(2)
        h.should eq(2)
        LibStb.stbi_image_free(out_pixels.as(Void*))
      end
    end

    it "leaves a width variant alone when the site publishes a file under its name" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "hero.png")
        pixels = Bytes.new(8 * 4 * 3, 128_u8)
        LibStb.stbi_write_png(src, 8, 4, 3, pixels.to_unsafe.as(Void*), 8 * 3)
        File.write(File.join(dir, "hero_2w.png"), "authored")

        authored = ->(name : String) { name == "hero_2w.png" || name == "hero_8w.png" }
        map, _, _ = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, dir, [2, 4, 16], 85, 0, 20, authored)

        map.keys.should eq([4])
        File.read(File.join(dir, "hero_2w.png")).should eq("authored")
        # The no-upscale copy (named after the true width) is guarded too.
        File.exists?(File.join(dir, "hero_8w.png")).should be_false
      end
    end

    it "resizes a JPG image" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "test.jpg")
        dest = File.join(dir, "test_2w.jpg")

        pixels = Bytes.new(4 * 4 * 3, 128_u8)
        LibStb.stbi_write_jpg(src, 4, 4, 3, pixels.to_unsafe.as(Void*), 90)

        result = resize_variant(src, 2, 85)
        result.should eq(dest)
        File.exists?(dest).should be_true
      end
    end

    it "resizes a BMP image" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "test.bmp")
        dest = File.join(dir, "test_2w.bmp")

        pixels = Bytes.new(4 * 4 * 3, 100_u8)
        LibStb.stbi_write_bmp(src, 4, 4, 3, pixels.to_unsafe.as(Void*))

        result = resize_variant(src, 2, 85)
        result.should eq(dest)
        File.exists?(dest).should be_true
      end
    end

    it "handles RGBA (4-channel) images" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "rgba.png")
        dest = File.join(dir, "rgba_2w.png")

        # 4 channels (RGBA)
        pixels = Bytes.new(4 * 4 * 4, 200_u8)
        LibStb.stbi_write_png(src, 4, 4, 4, pixels.to_unsafe.as(Void*), 4 * 4)

        result = resize_variant(src, 2, 85)
        result.should eq(dest)

        w = uninitialized LibC::Int
        h = uninitialized LibC::Int
        c = uninitialized LibC::Int
        out_pixels = LibStb.stbi_load(dest, pointerof(w), pointerof(h), pointerof(c), 0)
        out_pixels.null?.should be_false
        w.should eq(2)
        h.should eq(2)
        c.should eq(4) # channels preserved
        LibStb.stbi_image_free(out_pixels.as(Void*))
      end
    end

    # Regression: stb's writers open the destination with O_TRUNC and then
    # stream the encoded bytes, so a variant being regenerated (serve rebuild,
    # warm `--cache` build) was observably 0 bytes and then every intermediate
    # size — and `hwaro serve` streams that very `_32w.png` to the browser from
    # a fiber of the same process. The window is not deterministic in a spec, so
    # assert the property behind it: a reader holding the old variant open
    # across the regeneration must keep seeing it whole. The second run encodes
    # different pixels, so a truncate-in-place writer would hand the reader the
    # new bytes.
    it "replaces an existing variant atomically instead of truncating it" do
      posix_only!("Windows can't rename over a file that is open")
      Dir.mktmpdir do |dir|
        src = File.join(dir, "photo.png")
        dest = File.join(dir, "photo_32w.png")

        white = Bytes.new(64 * 64 * 3, 255_u8)
        LibStb.stbi_write_png(src, 64, 64, 3, white.to_unsafe.as(Void*), 64 * 3)
        resize_variant(src, 32, 85).should eq(dest)
        first = File.open(dest, &.getb_to_end)

        reader = File.open(dest)
        begin
          black = Bytes.new(64 * 64 * 3, 0_u8)
          LibStb.stbi_write_png(src, 64, 64, 3, black.to_unsafe.as(Void*), 64 * 3)
          resize_variant(src, 32, 85).should eq(dest)

          reader.getb_to_end.should eq(first)
        ensure
          reader.close
        end

        File.open(dest, &.getb_to_end).should_not eq(first)
        Dir.glob(File.join(dir, "*.tmp")).should be_empty
      end
    end

    # Same invariant for the no-upscale branch, which copies the source
    # verbatim instead of encoding.
    it "replaces a copied too-small variant atomically" do
      posix_only!("Windows can't rename over a file that is open")
      Dir.mktmpdir do |dir|
        src = File.join(dir, "small.png")
        dest = File.join(dir, "small_8w.png")

        white = Bytes.new(8 * 8 * 3, 255_u8)
        LibStb.stbi_write_png(src, 8, 8, 3, white.to_unsafe.as(Void*), 8 * 3)
        resize_variant(src, 1000, 85).should eq(dest)
        first = File.open(dest, &.getb_to_end)

        reader = File.open(dest)
        begin
          black = Bytes.new(8 * 8 * 3, 0_u8)
          LibStb.stbi_write_png(src, 8, 8, 3, black.to_unsafe.as(Void*), 8 * 3)
          resize_variant(src, 1000, 85).should eq(dest)

          reader.getb_to_end.should eq(first)
        ensure
          reader.close
        end

        Dir.glob(File.join(dir, "*.tmp")).should be_empty
      end
    end

    it "clamps quality to valid range" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "test.jpg")
        dest = File.join(dir, "test_2w.jpg")

        pixels = Bytes.new(4 * 4 * 3, 100_u8)
        LibStb.stbi_write_jpg(src, 4, 4, 3, pixels.to_unsafe.as(Void*), 90)

        # quality = 0 should be clamped to 1, not crash
        result = resize_variant(src, 2, 0)
        result.should eq(dest)
      end
    end

    it "preserves aspect ratio with width-only resize" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "wide.png")
        dest = File.join(dir, "wide_5w.png")

        # Create 10x4 image
        pixels = Bytes.new(10 * 4 * 3, 150_u8)
        LibStb.stbi_write_png(src, 10, 4, 3, pixels.to_unsafe.as(Void*), 10 * 3)

        result = resize_variant(src, 5, 85)
        result.should eq(dest)

        w = uninitialized LibC::Int
        h = uninitialized LibC::Int
        c = uninitialized LibC::Int
        out_pixels = LibStb.stbi_load(dest, pointerof(w), pointerof(h), pointerof(c), 0)
        out_pixels.null?.should be_false
        w.should eq(5)
        h.should eq(2) # 4 * (5/10) = 2
        LibStb.stbi_image_free(out_pixels.as(Void*))
      end
    end
  end

  describe ".resize_and_lqip extra formats" do
    it "cuts the LQIP from the same variant whether or not extra formats are written" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "p.png")
        rng = Random.new(7)
        pixels = Bytes.new(64 * 48 * 3) { rng.rand(256).to_u8 }
        LibStb.stbi_write_png(src, 64, 48, 3, pixels.to_unsafe.as(Void*), 64 * 3)
        # The site ships its own p_16w.png: that width is not generated.
        authored = ->(name : String) { name == "p_16w.png" }
        plain = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, dir, [16, 32], 85, 8, 20, authored)
        extra = {"webp" => {} of Int32 => String}
        with_webp = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, dir, [16, 32], 85, 8, 20, authored, extra)
        plain[1].should_not be_nil
        with_webp[1].should eq(plain[1])
        extra["webp"].keys.sort!.should eq([16, 32])
      end
    end
  end

  describe ".resize_and_lqip widths" do
    it "decodes once and generates all widths" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "photo.png")
        pixels = Bytes.new(100 * 80 * 3, 150_u8)
        LibStb.stbi_write_png(src, 100, 80, 3, pixels.to_unsafe.as(Void*), 100 * 3)

        out_dir = File.join(dir, "out")
        result = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, out_dir, [20, 50], 85, 0)[0]

        result.size.should eq(2)
        result.has_key?(20).should be_true
        result.has_key?(50).should be_true
        File.exists?(result[20]).should be_true
        File.exists?(result[50]).should be_true
      end
    end

    it "returns empty hash for non-existent source" do
      result = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip("/nonexistent.png", "/tmp", [100], 85, 0)[0]
      result.should be_empty
    end

    it "refuses a header that claims far more pixels than the file holds" do
      Dir.mktmpdir do |dir|
        # 54-byte BMP whose header says 3000x3000 24-bit and has no pixel
        # data: stb would decode it from zero padding into 27 MB.
        src = File.join(dir, "bomb.bmp")
        File.write(src, Base64.decode("Qk02AAAAAAAAADYAAAAoAAAAuAsAALgLAAABABgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
        result = nil
        log = with_captured_log do
          result = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, dir, [100], 85, 32)
        end
        result.not_nil![0].should be_empty
        result.not_nil![1].should be_nil
        Hwaro::Content::Processors::ImageProcessor.transform(src, File.join(dir, "out.bmp"), 10, 10, "fill", "center").should be_nil
        log.should contain("claims 3000x3000 pixels but the file is only 54 bytes")
      end
    end

    it "returns empty hash for corrupted file" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "corrupt.png")
        File.write(src, "not an image")
        result = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, dir, [100], 85, 0)[0]
        result.should be_empty
      end
    end

    it "keys an upscale-clamped variant by the true source width, not the requested width" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "tiny.png")
        pixels = Bytes.new(4 * 4 * 3, 150_u8)
        LibStb.stbi_write_png(src, 4, 4, 3, pixels.to_unsafe.as(Void*), 4 * 3)

        out_dir = File.join(dir, "out")
        result = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, out_dir, [2, 1000], 85, 0)[0]

        # width=2 downscales; width=1000 exceeds the 4px source, so rather than a
        # dishonest "1000w" copy it is keyed at the true intrinsic width (4) — no
        # false srcset descriptor, no byte-identical duplicate.
        result.size.should eq(2)
        result.has_key?(2).should be_true
        result.has_key?(1000).should be_false
        File.size(result[4]).should eq(File.size(src)) # full-size copy keyed by src width
      end
    end

    it "handles RGBA images" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "rgba.png")
        pixels = Bytes.new(20 * 20 * 4, 200_u8)
        LibStb.stbi_write_png(src, 20, 20, 4, pixels.to_unsafe.as(Void*), 20 * 4)

        out_dir = File.join(dir, "out")
        result = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(src, out_dir, [10], 85, 0)[0]

        result.size.should eq(1)
        # Verify output dimensions
        w = uninitialized LibC::Int
        h = uninitialized LibC::Int
        c = uninitialized LibC::Int
        out_pixels = LibStb.stbi_load(result[10], pointerof(w), pointerof(h), pointerof(c), 0)
        out_pixels.null?.should be_false
        w.should eq(10)
        h.should eq(10)
        c.should eq(4)
        LibStb.stbi_image_free(out_pixels.as(Void*))
      end
    end
  end
end

# Exposes the private dimension math so the saturation guard can be asserted
# without producing a multi-gigapixel image.
module Hwaro::Content::Processors
  module ImageProcessor
    def self.calculate_dimensions_for_test(src_w, src_h, target_w)
      calculate_dimensions(src_w, src_h, target_w)
    end
  end
end

describe "ImageProcessor#calculate_dimensions overflow" do
  # `[image_processing] widths` is only bounded below (`> 0`), so an absurd
  # entry made the proportional side exceed Int32 and `.round.to_i32` raised a
  # bare OverflowError — an unclassified crash of the whole build rather than a
  # skipped variant. It now saturates so the MAX_PIXELS guard can decline it.
  it "saturates instead of raising for an oversized target width" do
    w, h = Hwaro::Content::Processors::ImageProcessor
      .calculate_dimensions_for_test(200, 500, 2_000_000_000)
    w.should eq(2_000_000_000)
    h.should eq(Int32::MAX)
  end

  it "saturates instead of raising for an extreme source aspect ratio" do
    Hwaro::Content::Processors::ImageProcessor
      .calculate_dimensions_for_test(1, 2_000_000_000, 2_000_000_000)
      .last.should eq(Int32::MAX)
  end

  it "leaves ordinary proportional scaling unchanged" do
    Hwaro::Content::Processors::ImageProcessor
      .calculate_dimensions_for_test(200, 500, 100).should eq({100, 250})
  end

  it "never returns a dimension below 1" do
    w, h = Hwaro::Content::Processors::ImageProcessor
      .calculate_dimensions_for_test(10_000, 3, 1)
    w.should eq(1)
    h.should eq(1)
  end
end

describe Hwaro::Content::Hooks::ImageHooks do
  # Helper to set up and tear down test resize map
  before_each do
    Hwaro::Content::Hooks::ImageHooks.set_resize_map({
      "/images/photo.jpg" => {
         320 => "/images/photo_320w.jpg",
         640 => "/images/photo_640w.jpg",
        1024 => "/images/photo_1024w.jpg",
      } of Int32 => String,
    } of String => Hash(Int32, String))
  end

  after_each do
    Hwaro::Content::Hooks::ImageHooks.set_resize_map({} of String => Hash(Int32, String))
  end

  describe ".find_closest_variant" do
    it "returns exact match when available" do
      Hwaro::Content::Hooks::ImageHooks.find_closest_variant("/images/photo.jpg", 640).try(&.[1]).should eq("/images/photo_640w.jpg")
    end

    it "returns smallest width >= requested" do
      # Request 500 -> should get 640 (smallest >= 500)
      Hwaro::Content::Hooks::ImageHooks.find_closest_variant("/images/photo.jpg", 500).try(&.[1]).should eq("/images/photo_640w.jpg")
    end

    it "returns smallest width >= requested (boundary)" do
      # Request 321 -> should get 640 (320 < 321, so 640 is smallest >=)
      Hwaro::Content::Hooks::ImageHooks.find_closest_variant("/images/photo.jpg", 321).try(&.[1]).should eq("/images/photo_640w.jpg")
    end

    it "falls back to largest when nothing >= requested" do
      # Request 2000 -> nothing >= 2000, fall back to largest (1024)
      Hwaro::Content::Hooks::ImageHooks.find_closest_variant("/images/photo.jpg", 2000).try(&.[1]).should eq("/images/photo_1024w.jpg")
    end

    it "returns smallest width for very small request" do
      # Request 1 -> should get 320 (smallest >= 1)
      Hwaro::Content::Hooks::ImageHooks.find_closest_variant("/images/photo.jpg", 1).try(&.[1]).should eq("/images/photo_320w.jpg")
    end

    it "returns nil for unknown URL" do
      Hwaro::Content::Hooks::ImageHooks.find_closest_variant("/nonexistent.jpg", 800).should be_nil
    end
  end
end

describe Hwaro::Content::Processors::ImageProcessor do
  describe ".generate_lqip_with_color" do
    it "generates a base64 data URI from pixel data" do
      # Create a 20x20 RGB image in memory
      w = 20_i32
      h = 20_i32
      channels = 3_i32
      pixel_data = Bytes.new(w * h * channels, 128_u8)

      result = Hwaro::Content::Processors::ImageProcessor.generate_lqip_with_color(
        pixel_data.to_unsafe, w, h, channels, 8, 20
      )
      result.should_not be_nil
      result.not_nil![0].starts_with?("data:image/jpeg;base64,").should be_true
    end

    it "returns nil for invalid dimensions" do
      pixels = Bytes.new(1, 0_u8)
      result = Hwaro::Content::Processors::ImageProcessor.generate_lqip_with_color(
        pixels.to_unsafe, 0, 0, 3, 8, 20
      )
      result.should be_nil
    end

    it "returns nil when lqip_width is zero" do
      pixel_data = Bytes.new(20 * 20 * 3, 128_u8)
      result = Hwaro::Content::Processors::ImageProcessor.generate_lqip_with_color(
        pixel_data.to_unsafe, 20, 20, 3, 0, 20
      )
      result.should be_nil
    end

    it "handles RGBA images" do
      w = 16_i32
      h = 16_i32
      channels = 4_i32
      pixel_data = Bytes.new(w * h * channels, 200_u8)

      result = Hwaro::Content::Processors::ImageProcessor.generate_lqip_with_color(
        pixel_data.to_unsafe, w, h, channels, 8, 20
      )
      result.should_not be_nil
      result.not_nil![0].starts_with?("data:image/jpeg;base64,").should be_true
    end

    # JPEG has no alpha: the placeholder used to keep the black color bytes
    # under transparent pixels, so a logo's transparent border went black.
    it "flattens transparent pixels onto white and weights the color by alpha" do
      w = 16_i32
      h = 16_i32
      pixel_data = Bytes.new(w * h * 4, 0_u8) # transparent black
      (4...12).each do |y|
        (4...12).each do |x|
          o = (y * w + x) * 4
          pixel_data[o] = 255_u8     # R
          pixel_data[o + 3] = 255_u8 # A
        end
      end

      result = Hwaro::Content::Processors::ImageProcessor.generate_lqip_with_color(
        pixel_data.to_unsafe, w, h, 4, 16, 90
      ).not_nil!
      result[1].should eq("#ff0000")

      Dir.mktmpdir do |dir|
        jpg = File.join(dir, "lqip.jpg")
        File.write(jpg, Base64.decode(result[0].lchop("data:image/jpeg;base64,")))
        jw = uninitialized LibC::Int
        jh = uninitialized LibC::Int
        jc = uninitialized LibC::Int
        decoded = LibStb.stbi_load(jpg, pointerof(jw), pointerof(jh), pointerof(jc), 3)
        begin
          3.times { |c| decoded[c].should be > 240 } # top-left corner is white
        ensure
          LibStb.stbi_image_free(decoded.as(Void*))
        end
      end
    end
  end

  describe ".dominant_color" do
    it "computes average color as hex string" do
      w = 2_i32
      h = 2_i32
      channels = 3_i32
      # All pixels are (100, 150, 200)
      pixel_data = Bytes.new(w * h * channels)
      (w * h).times do |i|
        pixel_data[i * 3] = 100_u8
        pixel_data[i * 3 + 1] = 150_u8
        pixel_data[i * 3 + 2] = 200_u8
      end

      result = Hwaro::Content::Processors::ImageProcessor.dominant_color(
        pixel_data.to_unsafe, w, h, channels
      )
      result.should eq("#6496c8")
    end

    it "returns #000000 for invalid dimensions" do
      pixels = Bytes.new(1, 0_u8)
      result = Hwaro::Content::Processors::ImageProcessor.dominant_color(
        pixels.to_unsafe, 0, 0, 3
      )
      result.should eq("#000000")
    end

    it "handles grayscale images" do
      w = 2_i32
      h = 2_i32
      channels = 1_i32
      pixel_data = Bytes.new(w * h * channels, 128_u8)

      result = Hwaro::Content::Processors::ImageProcessor.dominant_color(
        pixel_data.to_unsafe, w, h, channels
      )
      result.should eq("#808080")
    end

    it "treats 2-channel (gray+alpha) as grayscale" do
      w = 2_i32
      h = 2_i32
      channels = 2_i32
      pixel_data = Bytes.new(w * h * channels)
      (w * h).times do |i|
        pixel_data[i * 2] = 100_u8     # gray
        pixel_data[i * 2 + 1] = 255_u8 # alpha
      end

      result = Hwaro::Content::Processors::ImageProcessor.dominant_color(
        pixel_data.to_unsafe, w, h, channels
      )
      result.should eq("#646464") # 100 = 0x64, all RGB channels same
    end

    it "leaves the RGBA average unchanged under uniform alpha" do
      w = 2_i32
      h = 2_i32
      channels = 4_i32
      pixel_data = Bytes.new(w * h * channels)
      (w * h).times do |i|
        pixel_data[i * 4] = 100_u8     # R
        pixel_data[i * 4 + 1] = 150_u8 # G
        pixel_data[i * 4 + 2] = 200_u8 # B
        pixel_data[i * 4 + 3] = 50_u8  # A
      end

      result = Hwaro::Content::Processors::ImageProcessor.dominant_color(
        pixel_data.to_unsafe, w, h, channels
      )
      result.should eq("#6496c8")
    end
  end

  describe ".resize_and_lqip" do
    it "resizes and generates LQIP in one pass" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "photo.png")
        pixels = Bytes.new(100 * 80 * 3, 150_u8)
        LibStb.stbi_write_png(src, 100, 80, 3, pixels.to_unsafe.as(Void*), 100 * 3)

        out_dir = File.join(dir, "out")
        result_map, lqip_uri, dom_color = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(
          src, out_dir, [20, 50], 85, 16, 20
        )

        result_map.size.should eq(2)
        result_map.has_key?(20).should be_true
        result_map.has_key?(50).should be_true

        lqip_uri.should_not be_nil
        lqip_uri.not_nil!.starts_with?("data:image/jpeg;base64,").should be_true

        dom_color.should eq("#969696") # 150 = 0x96
      end
    end

    it "skips LQIP when lqip_width is 0" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "photo.png")
        pixels = Bytes.new(20 * 20 * 3, 150_u8)
        LibStb.stbi_write_png(src, 20, 20, 3, pixels.to_unsafe.as(Void*), 20 * 3)

        out_dir = File.join(dir, "out")
        result_map, lqip_uri, dom_color = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(
          src, out_dir, [10], 85, 0, 20
        )

        result_map.size.should eq(1)
        lqip_uri.should be_nil
        dom_color.should eq("#000000")
      end
    end

    it "returns empty results for non-existent source" do
      result_map, lqip_uri, _dom_color = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(
        "/nonexistent.png", "/tmp", [100], 85, 16, 20
      )
      result_map.should be_empty
      lqip_uri.should be_nil
    end

    it "handles RGBA (4-channel) images with LQIP" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "rgba.png")
        pixels = Bytes.new(40 * 40 * 4, 180_u8)
        LibStb.stbi_write_png(src, 40, 40, 4, pixels.to_unsafe.as(Void*), 40 * 4)

        out_dir = File.join(dir, "out")
        result_map, lqip_uri, dom_color = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(
          src, out_dir, [20], 85, 16, 20
        )

        result_map.size.should eq(1)
        lqip_uri.should_not be_nil
        lqip_uri.not_nil!.starts_with?("data:image/jpeg;base64,").should be_true
        dom_color.should_not eq("#000000")
      end
    end

    it "handles grayscale (1-channel) images with LQIP" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "gray.png")
        pixels = Bytes.new(40 * 40 * 1, 100_u8)
        LibStb.stbi_write_png(src, 40, 40, 1, pixels.to_unsafe.as(Void*), 40 * 1)

        out_dir = File.join(dir, "out")
        result_map, lqip_uri, dom_color = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(
          src, out_dir, [20], 85, 16, 20
        )

        result_map.size.should eq(1)
        lqip_uri.should_not be_nil
        lqip_uri.not_nil!.starts_with?("data:image/jpeg;base64,").should be_true
        dom_color.should eq("#646464") # 100 = 0x64
      end
    end

    it "does not upscale when source is smaller than lqip_width" do
      Dir.mktmpdir do |dir|
        src = File.join(dir, "tiny.png")
        pixels = Bytes.new(8 * 8 * 3, 200_u8)
        LibStb.stbi_write_png(src, 8, 8, 3, pixels.to_unsafe.as(Void*), 8 * 3)

        out_dir = File.join(dir, "out")
        _result_map, lqip_uri, _dom_color = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(
          src, out_dir, [4], 85, 32, 20 # lqip_width=32 > src=8
        )

        # Should still produce LQIP (at src width, not upscaled to 32)
        lqip_uri.should_not be_nil
      end
    end
  end
end

describe Hwaro::Content::Hooks::ImageHooks do
  describe ".find_lqip" do
    it "returns LQIP data when set" do
      Hwaro::Content::Hooks::ImageHooks.set_lqip_map({
        "/images/photo.jpg" => {
          "lqip"           => "data:image/jpeg;base64,abc",
          "dominant_color" => "#ff0000",
        },
      })

      result = Hwaro::Content::Hooks::ImageHooks.find_lqip("/images/photo.jpg")
      result.should_not be_nil
      result.not_nil!["lqip"].should eq("data:image/jpeg;base64,abc")
      result.not_nil!["dominant_color"].should eq("#ff0000")

      Hwaro::Content::Hooks::ImageHooks.set_lqip_map({} of String => Hash(String, String))
    end

    it "returns nil for unknown URL" do
      Hwaro::Content::Hooks::ImageHooks.set_lqip_map({} of String => Hash(String, String))
      Hwaro::Content::Hooks::ImageHooks.find_lqip("/nonexistent.jpg").should be_nil
    end
  end
end

describe Hwaro::Models::ImageProcessingConfig do
  it "has sensible defaults" do
    config = Hwaro::Models::ImageProcessingConfig.new
    config.enabled.should be_false
    config.widths.should eq([] of Int32)
    config.quality.should eq(85)
    config.lqip_enabled.should be_false
    config.lqip_width.should eq(32)
    config.lqip_quality.should eq(20)
  end
end

describe "Config.load image_processing" do
  it "loads image_processing from TOML" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing]
        enabled = true
        widths = [320, 640, 1024]
        quality = 90
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.enabled.should be_true
      config.image_processing.widths.should eq([320, 640, 1024])
      config.image_processing.quality.should eq(90)
    end
  end

  it "uses defaults when not specified" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", "title = \"Test\"")
      config = Hwaro::Models::Config.load
      config.image_processing.enabled.should be_false
      config.image_processing.widths.should eq([] of Int32)
      config.image_processing.quality.should eq(85)
    end
  end

  it "filters out zero and negative widths" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing]
        enabled = true
        widths = [0, -100, 320, 640]
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.widths.should eq([320, 640])
    end
  end

  it "clamps quality to 1-100" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing]
        quality = 0
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.quality.should eq(1)
    end
  end

  it "clamps quality over 100 down to 100" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing]
        quality = 200
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.quality.should eq(100)
    end
  end

  it "loads LQIP config from TOML" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing]
        enabled = true
        widths = [320]
        [image_processing.lqip]
        enabled = true
        width = 48
        quality = 30
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.lqip_enabled.should be_true
      config.image_processing.lqip_width.should eq(48)
      config.image_processing.lqip_quality.should eq(30)
    end
  end

  it "clamps LQIP width to 8-128" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing.lqip]
        enabled = true
        width = 2
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.lqip_width.should eq(8)
    end
  end

  it "uses LQIP defaults when not specified" do
    Dir.cd(Dir.tempdir) do
      File.write("config.toml", <<-TOML
        title = "Test"
        [image_processing]
        enabled = true
        TOML
      )
      config = Hwaro::Models::Config.load
      config.image_processing.lqip_enabled.should be_false
      config.image_processing.lqip_width.should eq(32)
      config.image_processing.lqip_quality.should eq(20)
    end
  end
end

private def write_bytes(dir : String, name : String, bytes : Bytes) : String
  path = File.join(dir, name)
  File.write(path, bytes)
  path
end

private def le16(v : Int32) : Array(UInt8)
  [(v & 0xFF).to_u8, ((v >> 8) & 0xFF).to_u8]
end

private def le24(v : Int32) : Array(UInt8)
  le16(v) + [((v >> 16) & 0xFF).to_u8]
end

private def le32(v : Int32) : Array(UInt8)
  le24(v) + [((v >> 24) & 0xFF).to_u8]
end

private def webp_header(chunk : String, payload : Array(UInt8)) : Bytes
  bytes = "RIFF".bytes + [0_u8, 0_u8, 0_u8, 0_u8] + "WEBP".bytes + chunk.bytes + [0_u8, 0_u8, 0_u8, 0_u8] + payload
  bytes += [0_u8] * (30 - bytes.size) if bytes.size < 30
  Bytes.new(bytes.size) { |i| bytes[i] }
end

# 4×2 RGB image: left half red, right half blue.
private def write_halves_png(path : String) : Nil
  pixels = Bytes.new(4 * 2 * 3)
  2.times do |y|
    4.times do |x|
      o = (y * 4 + x) * 3
      if x < 2
        pixels[o] = 255_u8
      else
        pixels[o + 2] = 255_u8
      end
    end
  end
  LibStb.stbi_write_png(path, 4, 2, 3, pixels.to_unsafe.as(Void*), 4 * 3)
end

# {width, height, first pixel RGB} of a decoded image.
private def probe(path : String) : {Int32, Int32, {UInt8, UInt8, UInt8}}
  w = uninitialized LibC::Int
  h = uninitialized LibC::Int
  c = uninitialized LibC::Int
  px = LibStb.stbi_load(path, pointerof(w), pointerof(h), pointerof(c), 3)
  raise "decode failed" if px.null?
  begin
    {w.to_i32, h.to_i32, {px[0], px[1], px[2]}}
  ensure
    LibStb.stbi_image_free(px.as(Void*))
  end
end

describe "ImageProcessor.dimensions (read-only formats)" do
  it "reads GIF logical screen size" do
    Dir.mktmpdir do |dir|
      path = write_bytes(dir, "a.gif", Bytes.new(10) { |i| ("GIF89a".bytes + le16(300) + le16(70))[i] })
      Hwaro::Content::Processors::ImageProcessor.dimensions(path).should eq({300, 70})
    end
  end

  it "reads lossy (VP8), lossless (VP8L) and extended (VP8X) WebP" do
    Dir.mktmpdir do |dir|
      vp8 = webp_header("VP8 ", [0_u8, 0_u8, 0_u8, 0x9D_u8, 0x01_u8, 0x2A_u8] + le16(640) + le16(480))
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "a.webp", vp8)).should eq({640, 480})

      bits = (1316 - 1) | ((483 - 1) << 14)
      vp8l = webp_header("VP8L", [0x2F_u8] + le16(bits & 0xFFFF) + le16(bits >> 16))
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "b.webp", vp8l)).should eq({1316, 483})

      vp8x = webp_header("VP8X", [0_u8, 0_u8, 0_u8, 0_u8] + le24(5000 - 1) + le24(20 - 1))
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "c.webp", vp8x)).should eq({5000, 20})
    end
  end

  it "reads SVG width/height, falling back to the viewBox" do
    Dir.mktmpdir do |dir|
      dims = ->(svg : String) {
        File.write(File.join(dir, "x.svg"), svg)
        Hwaro::Content::Processors::ImageProcessor.dimensions(File.join(dir, "x.svg"))
      }
      dims.call(%(<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40px" viewBox="0 0 12 4">)).should eq({120, 40})
      dims.call(%(<svg viewBox="0 0 24 12" stroke-width="2"></svg>)).should eq({24, 12})
      dims.call(%(<svg width="100" viewBox="0 0 24 12"></svg>)).should eq({100, 50})
      dims.call(%(<svg width="100%" height="100%"></svg>)).should be_nil
      dims.call(%(<html></html>)).should be_nil
    end
  end

  it "ignores an <svg> tag inside a comment before the real root" do
    Dir.mktmpdir do |dir|
      dims = ->(svg : String) {
        File.write(File.join(dir, "x.svg"), svg)
        Hwaro::Content::Processors::ImageProcessor.dimensions(File.join(dir, "x.svg"))
      }
      dims.call(%(<?xml version="1.0"?>\n<!-- <svg width="1" height="1"> -->\n<svg viewBox="0 0 24 12">)).should eq({24, 12})
      dims.call(%(<!-- a --><!-- <svg width="2" height="2"> --><svg width="30" height="20">)).should eq({30, 20})
      # A comment that never closes swallows the rest: no root, no guess.
      dims.call(%(<!-- <svg width="1" height="1">)).should be_nil
    end
  end

  it "reads SVG dimensions after a quoted greater-than sign" do
    Dir.mktmpdir do |dir|
      svg = %(<svg aria-label='a > b width="999"' width="120" height="40px"></svg>)
      path = write_bytes(dir, "x.svg", svg.to_slice)
      Hwaro::Content::Processors::ImageProcessor.dimensions(path).should eq({120, 40})
    end
  end

  it "reads SVG lengths and viewBox coordinates in decimal and scientific notation" do
    Dir.mktmpdir do |dir|
      processor = Hwaro::Content::Processors::ImageProcessor
      explicit = %(<svg width="+1.2e2" height=".5e2px"></svg>)
      processor.dimensions(write_bytes(dir, "explicit.svg", explicit.to_slice)).should eq({120, 50})

      inferred = %(<svg width="1e2" viewBox="+0, -2.5e0, 1e1, .5e1"></svg>)
      processor.dimensions(write_bytes(dir, "inferred.svg", inferred.to_slice)).should eq({100, 50})
    end
  end

  it "reads the OS/2 (BITMAPCOREHEADER) BMP size from its 16-bit fields" do
    Dir.mktmpdir do |dir|
      core = Bytes.new(26) { |i| (("BM".bytes + [0_u8] * 12 + le32(12) + le16(123) + le16(77) + le16(1) + le16(24))[i]) }
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "core.bmp", core)).should eq({123, 77})
      # An unknown DIB header size is not measured.
      odd = Bytes.new(26) { |i| (("BM".bytes + [0_u8] * 12 + le32(20) + le16(123) + le16(77) + le16(1) + le16(24))[i]) }
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "odd.bmp", odd)).should be_nil
    end
  end

  it "returns nil for truncated or mislabelled headers" do
    Dir.mktmpdir do |dir|
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "a.gif", Bytes[0x47, 0x49])).should be_nil
      Hwaro::Content::Processors::ImageProcessor.dimensions(write_bytes(dir, "a.webp", Bytes.new(40))).should be_nil
    end
  end
end

describe "ImageProcessor.transform" do
  it "crops an unscaled region at the anchor" do
    Dir.mktmpdir do |dir|
      src = File.join(dir, "h.png")
      write_halves_png(src)
      left = File.join(dir, "l.png")
      right = File.join(dir, "r.png")
      Hwaro::Content::Processors::ImageProcessor.transform(src, left, 2, 2, "crop", "left").should eq({2, 2})
      Hwaro::Content::Processors::ImageProcessor.transform(src, right, 2, 2, "crop", "top_right").should eq({2, 2})
      probe(left).should eq({2, 2, {255_u8, 0_u8, 0_u8}})
      probe(right).should eq({2, 2, {0_u8, 0_u8, 255_u8}})
    end
  end

  it "clamps a crop box larger than the source" do
    Dir.mktmpdir do |dir|
      src = File.join(dir, "h.png")
      write_halves_png(src)
      dest = File.join(dir, "c.png")
      Hwaro::Content::Processors::ImageProcessor.transform(src, dest, 10, 10, "crop", "center").should eq({4, 2})
    end
  end

  it "fills the exact box, upscaling to cover it" do
    Dir.mktmpdir do |dir|
      src = File.join(dir, "h.png")
      write_halves_png(src)
      dest = File.join(dir, "f.png")
      Hwaro::Content::Processors::ImageProcessor.transform(src, dest, 8, 8, "fill", "right").should eq({8, 8})
      probe(dest).should eq({8, 8, {0_u8, 0_u8, 255_u8}})
    end
  end

  it "returns nil for an undecodable source" do
    Dir.mktmpdir do |dir|
      src = write_bytes(dir, "bad.png", Bytes[1, 2, 3])
      Hwaro::Content::Processors::ImageProcessor.transform(src, File.join(dir, "o.png"), 2, 2, "fill", "center").should be_nil
    end
  end
end

describe "[image_processing] dimensions" do
  it "defaults to off and loads independently of enabled" do
    load_config(%(title = "T"\n)).image_processing.dimensions.should be_false
    config = load_config(%(title = "T"\n[image_processing]\ndimensions = true\n))
    config.image_processing.dimensions.should be_true
    config.image_processing.enabled.should be_false
  end
end

describe "ImageProcessor.dimensions on hostile SVG" do
  it "returns nil instead of raising for a backtracking-heavy length attribute" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "x.svg")
      File.write(path, %(<svg width="1#{" " * 6000}x" height="2">))
      Hwaro::Content::Processors::ImageProcessor.dimensions(path).should be_nil
    end
  end

  it "returns nil instead of raising for a number too long to parse" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "x.svg")
      File.write(path, %(<svg width="#{"9" * 400}" height="5">))
      Hwaro::Content::Processors::ImageProcessor.dimensions(path).should be_nil
    end
  end
end

# A 32x16 JPEG whose quadrants are red (top-left), green (top-right), blue
# (bottom-left) and yellow (bottom-right), carrying an EXIF APP1 Orientation
# tag when `orientation` is given.
private def write_quadrant_jpeg(path : String, orientation : Int32? = nil) : Nil
  w, h = 32, 16
  colors = [{255_u8, 0_u8, 0_u8}, {0_u8, 255_u8, 0_u8}, {0_u8, 0_u8, 255_u8}, {255_u8, 255_u8, 0_u8}]
  pixels = Bytes.new(w * h * 3)
  h.times do |y|
    w.times do |x|
      r, g, b = colors[(y < h // 2 ? 0 : 2) + (x < w // 2 ? 0 : 1)]
      o = (y * w + x) * 3
      pixels[o] = r
      pixels[o + 1] = g
      pixels[o + 2] = b
    end
  end
  LibStb.stbi_write_jpg(path, w, h, 3, pixels.to_unsafe.as(Void*), 100)
  return unless orientation

  jpeg = File.open(path, &.getb_to_end)
  tiff = "II".bytes + [0x2A_u8, 0_u8] + le32(8) + le16(1) + le16(0x0112) + le16(3) + le32(1) + le16(orientation) + [0_u8, 0_u8] + le32(0)
  payload = "Exif\0\0".bytes + tiff
  app1 = [0xFF_u8, 0xE1_u8] + [((payload.size + 2) >> 8).to_u8, ((payload.size + 2) & 0xFF).to_u8] + payload
  merged = Bytes.new(jpeg.size + app1.size)
  merged[0, 2].copy_from(jpeg[0, 2])
  app1.each_with_index { |byte, i| merged[2 + i] = byte }
  (merged + 2 + app1.size).copy_from(jpeg + 2)
  File.write(path, merged)
end

# The quadrant a pixel belongs to, by its dominant colour.
private def quadrant_color(rgb : {UInt8, UInt8, UInt8}) : Symbol
  r, g, b = rgb
  if r > 150 && g > 150 && b < 100
    :yellow
  elsif r > 150 && g < 100 && b < 100
    :red
  elsif g > 150 && r < 100 && b < 100
    :green
  elsif b > 150 && r < 100 && g < 100
    :blue
  else
    :other
  end
end

# Colours at the four corners of a decoded image (a few pixels in, clear of
# the chroma-subsampled block edges): {top-left, top-right, bottom-left, bottom-right}.
private def corner_colors(path : String)
  w = uninitialized LibC::Int
  h = uninitialized LibC::Int
  c = uninitialized LibC::Int
  px = LibStb.stbi_load(path, pointerof(w), pointerof(h), pointerof(c), 3)
  raise "decode failed" if px.null?
  begin
    at = ->(x : Int32, y : Int32) { o = (y * w + x) * 3; quadrant_color({px[o], px[o + 1], px[o + 2]}) }
    {w.to_i32, h.to_i32, {at.call(2, 2), at.call(w - 3, 2), at.call(2, h - 3), at.call(w - 3, h - 3)}}
  ensure
    LibStb.stbi_image_free(px.as(Void*))
  end
end

describe "EXIF-oriented JPEGs" do
  # {orientation => {displayed width, height, corners of the upright image}}
  upright = {
    1 => {32, 16, {:red, :green, :blue, :yellow}},
    2 => {32, 16, {:green, :red, :yellow, :blue}},
    3 => {32, 16, {:yellow, :blue, :green, :red}},
    4 => {32, 16, {:blue, :yellow, :red, :green}},
    5 => {16, 32, {:red, :blue, :green, :yellow}},
    6 => {16, 32, {:blue, :red, :yellow, :green}},
    7 => {16, 32, {:yellow, :green, :blue, :red}},
    8 => {16, 32, {:green, :yellow, :red, :blue}},
  }

  it "reports the displayed size (swapped for orientations 5-8)" do
    Dir.mktmpdir do |dir|
      upright.each do |orientation, (w, h, _)|
        path = File.join(dir, "o#{orientation}.jpg")
        write_quadrant_jpeg(path, orientation)
        Hwaro::Content::Processors::ImageProcessor.dimensions(path).should eq({w, h})
      end
      plain = File.join(dir, "plain.jpg")
      write_quadrant_jpeg(plain)
      Hwaro::Content::Processors::ImageProcessor.dimensions(plain).should eq({32, 16})
    end
  end

  it "bakes the orientation into fill/crop variants" do
    Dir.mktmpdir do |dir|
      upright.each do |orientation, (w, h, corners)|
        path = File.join(dir, "o#{orientation}.jpg")
        write_quadrant_jpeg(path, orientation)
        dest = File.join(dir, "o#{orientation}_crop.jpg")
        Hwaro::Content::Processors::ImageProcessor.transform(path, dest, 100, 100, "crop", "center", 100).should eq({w, h})
        corner_colors(dest).should eq({w, h, corners})
      end
    end
  end

  it "bakes the orientation into resized width variants" do
    Dir.mktmpdir do |dir|
      upright.each do |orientation, (w, h, corners)|
        path = File.join(dir, "o#{orientation}.jpg")
        write_quadrant_jpeg(path, orientation)
        map, _, _ = Hwaro::Content::Processors::ImageProcessor.resize_and_lqip(path, dir, [w // 2], 100, 0)
        dest = map[w // 2]
        w2, h2, found = corner_colors(dest)
        {w2, h2}.should eq({w // 2, h // 2})
        found.should eq(corners)
      end
    end
  end
end

# Regression: stb ignores EXIF orientation and the encoder writes no tag, so
# srcset variants and the LQIP of a phone photo were sideways next to the
# original (which browsers rotate), and `dimensions = true` stamped the
# unrotated box on the original.
describe "ImageProcessor EXIF orientation" do
  processor = Hwaro::Content::Processors::ImageProcessor

  it "reads the Orientation tag in both byte orders and defaults to 1" do
    Dir.mktmpdir do |dir|
      le = File.join(dir, "le.jpg")
      be = File.join(dir, "be.jpg")
      plain = File.join(dir, "plain.jpg")
      write_exif_jpeg(le, 8, 4, 6)
      write_exif_jpeg(be, 8, 4, 8, little: false)
      write_exif_jpeg(plain, 8, 4, nil)
      processor.orientation(le).should eq(6)
      processor.orientation(be).should eq(8)
      processor.orientation(plain).should eq(1)
      processor.orientation(File.join(dir, "missing.jpg")).should eq(1)

      write_exif_jpeg(File.join(dir, "bad.jpg"), 8, 4, 9) # out of range
      processor.orientation(File.join(dir, "bad.jpg")).should eq(1)

      File.write(File.join(dir, "junk.jpg"), "\xFF\xD8\xFF\xE1\x00\x20Exif")
      processor.orientation(File.join(dir, "junk.jpg")).should eq(1)
    end
  end

  it "reports the displayed size: width and height swap for orientations 5..8" do
    Dir.mktmpdir do |dir|
      {1 => {40, 20}, 3 => {40, 20}, 5 => {20, 40}, 6 => {20, 40}, 7 => {20, 40}, 8 => {20, 40}}.each do |orientation, size|
        path = File.join(dir, "o#{orientation}.jpg")
        write_exif_jpeg(path, 40, 20, orientation)
        processor.dimensions(path).should eq(size)
      end
    end
  end

  it "cuts srcset variants and the LQIP from upright pixels" do
    Dir.mktmpdir do |dir|
      photo = File.join(dir, "photo.jpg")
      write_exif_jpeg(photo, 40, 20, 6)
      map, lqip, _ = processor.resize_and_lqip(photo, dir, [10], 85, 8)
      processor.dimensions(map[10]).should eq({10, 20})
      processor.orientation(map[10]).should eq(1)
      lqip.should_not be_nil

      upright = File.join(dir, "upright.jpg")
      write_exif_jpeg(upright, 40, 20, nil)
      map, _, _ = processor.resize_and_lqip(upright, dir, [10], 85, 0)
      processor.dimensions(map[10]).should eq({10, 5})
    end
  end

  it "applies the orientation to fill/crop variants" do
    Dir.mktmpdir do |dir|
      photo = File.join(dir, "photo.jpg")
      write_exif_jpeg(photo, 40, 20, 6)
      dest = File.join(dir, "crop.jpg")
      # Upright the photo is 20x40, so a 20x40 crop is the whole image.
      processor.transform(photo, dest, 20, 40, "crop", "center").should eq({20, 40})
    end
  end
end

# 1x1 RGB PNG, and the same file with an `acTL` chunk ahead of IDAT (APNG).
private PNG_1X1  = "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de0000000c49444154789c63606060000000040001f61738550000000049454e44ae426082".hexbytes
private APNG_1X1 = "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de000000086163544c0000000200000000f38d93700000000c49444154789c63606060000000040001f61738550000000049454e44ae426082".hexbytes

describe "ImageProcessor content sniffing" do
  processor = Hwaro::Content::Processors::ImageProcessor

  it "measures an image by its bytes, not its extension" do
    Dir.mktmpdir do |dir|
      processor.dimensions(write_bytes(dir, "png_as.jpg", PNG_1X1)).should eq({1, 1})
      processor.dimensions(write_bytes(dir, "gif_as.png", Bytes.new(10) { |i| ("GIF89a".bytes + le16(300) + le16(70))[i] })).should eq({300, 70})
      # SOI + SOF0 (8-bit, 2 high, 3 wide)
      jpeg = "ffd8ffc0000b0800020003".hexbytes
      processor.dimensions(write_bytes(dir, "jpg_as.png", jpeg)).should eq({3, 2})
      processor.dimensions(write_bytes(dir, "webp_as.gif", webp_header("VP8X", [0_u8] * 4 + le24(639) + le24(479)))).should eq({640, 480})
    end
  end

  it "still measures SVG text by extension" do
    Dir.mktmpdir do |dir|
      processor.dimensions(write_bytes(dir, "a.svg", %(<svg width="12" height="7"/>).to_slice)).should eq({12, 7})
    end
  end

  it "applies the EXIF orientation of a JPEG whatever it is named" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "photo.png")
      write_quadrant_jpeg(path, 6)
      processor.orientation(path).should eq(6)
      processor.dimensions(path).should eq({16, 32})
    end
  end
end

describe "ImageProcessor animated PNG" do
  processor = Hwaro::Content::Processors::ImageProcessor

  it "tells an APNG from a still PNG by its acTL chunk" do
    Dir.mktmpdir do |dir|
      processor.animated_png?(write_bytes(dir, "a.png", APNG_1X1)).should be_true
      processor.animated_png?(write_bytes(dir, "b.png", PNG_1X1)).should be_false
      processor.animated_png?(write_bytes(dir, "c.png", Bytes.new(5))).should be_false
      processor.animated_png?(File.join(dir, "missing.png")).should be_false
      processor.dimensions(File.join(dir, "a.png")).should eq({1, 1})
    end
  end

  it "does not cut variants or a crop from an APNG" do
    Dir.mktmpdir do |dir|
      still = File.join(dir, "still.png")
      pixels = Bytes.new(100 * 80 * 3, 150_u8)
      LibStb.stbi_write_png(still, 100, 80, 3, pixels.to_unsafe.as(Void*), 100 * 3)
      png = File.open(still, &.getb_to_end)
      actl = "000000086163544c0000000200000000f38d9370".hexbytes
      apng = Bytes.new(png.size + actl.size)
      apng.copy_from(png[0, 33])
      (apng + 33).copy_from(actl)
      (apng + 33 + actl.size).copy_from(png + 33)
      anim = write_bytes(dir, "anim.png", apng)

      processor.animated_png?(anim).should be_true
      map, lqip, _ = processor.resize_and_lqip(anim, File.join(dir, "out"), [20, 50], 85, 16, 20)
      map.should be_empty
      lqip.should be_nil
      processor.transform(anim, File.join(dir, "crop.png"), 10, 10, "crop", "center").should be_nil
      processor.resize_and_lqip(still, File.join(dir, "out"), [20], 85, 0, 20)[0].size.should eq(1)
    end
  end
end

describe "ImageProcessor.hold_decode_memory" do
  it "makes large pictures wait for each other and small ones share" do
    processor = Hwaro::Content::Processors::ImageProcessor
    header = ->(side : Int32) { "BM".bytes + le32(0) + le32(0) + le32(54) + le32(40) + le32(side) + le32(side) + le16(1) + le16(24) + le32(0) + le32(0) + le32(0) + le32(0) + le32(0) + le32(0) }
    Dir.mktmpdir do |dir|
      small = write_bytes(dir, "s.bmp", header.call(10).to_unsafe.to_slice(54))
      large = write_bytes(dir, "l.bmp", header.call(30_000).to_unsafe.to_slice(54))
      first = processor.hold_decode_memory(small)
      first.should eq(1)
      processor.hold_decode_memory(write_bytes(dir, "x.bmp", Bytes[1, 2])).should eq(0)
      done = Channel(Int32).new(1)
      spawn { done.send(processor.hold_decode_memory(large)) }
      select
      when done.receive then fail "did not wait"
      when timeout(100.milliseconds)
      end
      processor.release_decode_memory(first)
      held = select
      when slots = done.receive then slots
      when timeout(5.seconds) then fail "never got its share"
      end
      held.should eq(Hwaro::Content::Processors::ImageProcessor::DECODE_SLOTS)
      processor.release_decode_memory(held)
      processor.release_decode_memory(nil)
    end
  end
end

describe "ImageProcessor.implausible_size? by format" do
  processor = Hwaro::Content::Processors::ImageProcessor

  # A 24-bit BMP header claiming `w`x`h` in a file of `size` bytes.
  bmp = ->(w : Int32, h : Int32, size : Int32) do
    head = "BM".bytes + le32(size) + le32(0) + le32(54) + le32(40) + le32(w) + le32(h) + le16(1) + le16(24) + le32(0) + le32(0) + le32(2835) + le32(2835) + le32(0) + le32(0)
    Bytes.new(size) { |i| head[i]? || 0_u8 }
  end

  it "rejects a BMP that claims more than uncompressed pixels can account for" do
    Dir.mktmpdir do |dir|
      # 6 KB claiming 36 MB: far past what a BMP holds, well inside the PNG ratio
      processor.implausible_size?(write_bytes(dir, "t.bmp", bmp.call(4000, 3000, 6000))).should be_true
      # the same bytes saved under another name are still a BMP to stb
      processor.implausible_size?(write_bytes(dir, "t.png", bmp.call(4000, 3000, 6000))).should be_true
    end
  end

  it "rejects a JPEG that claims far more pixels than a JPEG can code" do
    Dir.mktmpdir do |dir|
      # SOI + SOF0 (8-bit, 16383 high, 32767 wide, 3 components), zero padded to 31 KB
      sof = "ffd8ffc00011083fff7fff0301220002110103110100".hexbytes
      jpeg = Bytes.new(31_358) { |i| i < sof.size ? sof[i] : 0_u8 }
      processor.implausible_size?(write_bytes(dir, "t.jpg", jpeg)).should be_true
      # a real photo-sized JPEG is fine
      real = File.join(dir, "real.jpg")
      LibStb.stbi_write_jpg(real, 100, 80, 3, Bytes.new(100 * 80 * 3, 150_u8).to_unsafe.as(Void*), 85)
      processor.implausible_size?(real).should be_false
    end
  end

  it "keeps a complete BMP and a lightly truncated one" do
    Dir.mktmpdir do |dir|
      processor.implausible_size?(write_bytes(dir, "ok.bmp", bmp.call(40, 30, 54 + 40 * 30 * 3))).should be_false
      processor.implausible_size?(write_bytes(dir, "cut.bmp", bmp.call(400, 300, 54 + 400 * 300 * 3 // 2))).should be_false
    end
  end
end

describe "ImageProcessor.implausible_size? for pictures too large to decode" do
  it "refuses a valid file past the pixel limit and keeps the largest phone photo" do
    processor = Hwaro::Content::Processors::ImageProcessor
    png = ->(w : UInt32, h : UInt32) do
      bytes = Bytes.new(300_000)
      PNG_1X1.copy_to(bytes)
      IO::ByteFormat::BigEndian.encode(w, bytes[16, 4])
      IO::ByteFormat::BigEndian.encode(h, bytes[20, 4])
      bytes
    end
    Dir.mktmpdir do |dir|
      processor.implausible_size?(write_bytes(dir, "phone.png", png.call(16_320_u32, 12_240_u32)), 4).should be_false
      large = write_bytes(dir, "large.png", png.call(16_000_u32, 16_000_u32))
      log = with_captured_log { processor.implausible_size?(large).should be_true }
      log.should contain("16000x16000 is past the 200 megapixels")
      processor.resize_and_lqip(large, File.join(dir, "out"), [20], 85, 0, 20)[0].should be_empty
    end
  end
end

describe "ImageProcessor.dimensions on absurd header sizes" do
  processor = Hwaro::Content::Processors::ImageProcessor

  it "reports nothing for a size stb would refuse" do
    Dir.mktmpdir do |dir|
      png = ->(w : UInt32) do
        bytes = PNG_1X1.dup
        IO::ByteFormat::BigEndian.encode(w, bytes[16, 4])
        bytes
      end
      processor.dimensions(write_bytes(dir, "ok.png", png.call(16_777_216_u32))).should eq({16_777_216, 1})
      processor.dimensions(write_bytes(dir, "big.png", png.call(16_777_217_u32))).should be_nil
      processor.dimensions(write_bytes(dir, "max.png", png.call(Int32::MAX.to_u32))).should be_nil
      bmp = "BM".bytes + le32(54) + le32(0) + le32(54) + le32(40) + le32(Int32::MAX) + le32(1) + le16(1) + le16(24) + [0_u8] * 24
      processor.dimensions(write_bytes(dir, "big.bmp", Bytes.new(bmp.size) { |i| bmp[i] })).should be_nil
      processor.dimensions(write_bytes(dir, "big.svg", %(<svg width="2000000000" height="5"/>).to_slice)).should be_nil
    end
  end
end

describe "ImageProcessor.implausible_size? for very long images" do
  processor = Hwaro::Content::Processors::ImageProcessor

  # PNG_1X1 with `w` in its IHDR (the rest of the file is untouched)
  png_wide = ->(w : UInt32) do
    bytes = PNG_1X1.dup
    IO::ByteFormat::BigEndian.encode(w, bytes[16, 4])
    bytes
  end

  it "refuses a side stb_image_resize2 cannot scale" do
    Dir.mktmpdir do |dir|
      processor.implausible_size?(write_bytes(dir, "ok.png", png_wide.call(1_048_576_u32))).should be_false
      processor.implausible_size?(write_bytes(dir, "long.png", png_wide.call(1_048_577_u32))).should be_true
    end
  end

  it "builds no variants from a valid 8-million-pixel strip instead of aborting the process" do
    Dir.mktmpdir do |dir|
      # stb_image_resize2 asserts on this size at a scale of 1 pixel or so
      src = File.join(dir, "strip.png")
      pixels = Bytes.new(8_006_708 * 3, 200_u8)
      LibStb.stbi_write_png(src, 8_006_708, 1, 3, pixels.to_unsafe.as(Void*), 0)
      map, lqip, _ = processor.resize_and_lqip(src, File.join(dir, "out"), [1, 3, 16], 85, 32, 20)
      map.should be_empty
      lqip.should be_nil
    end
  end
end
