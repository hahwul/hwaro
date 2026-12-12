require "../../spec_helper"
require "compress/zlib"

# Compare scanline bytes before deflate so this works across zlib versions.
private def grayscale_scanlines(pixels : Bytes, width : Int32, stride : Int32) : Bytes
  Dir.mktmpdir do |dir|
    path = File.join(dir, "rows.png")
    LibStb.stbi_write_png(path, width, pixels.size // stride, 1, pixels.to_unsafe.as(Void*), stride).should_not eq(0)

    png = File.read(path)
    idat = png.byte_index("IDAT").not_nil!
    Compress::Zlib::Reader.open(IO::Memory.new(png.to_slice[idat + 4..]), &.gets_to_end).to_slice
  end
end

describe "stb PNG filtering" do
  it "preserves filter tie order for repeated rows and ignores stride padding" do
    # Two grayscale pixels per row, one padding byte. Up and Paeth
    # tie on repeated nonzero rows. None wins on all-zero rows.
    pixels = Bytes[0, 0, 1, 0, 0, 2, 0, 7, 3, 0, 7, 4, 0, 0, 5, 0, 0, 6]
    grayscale_scanlines(pixels, 2, 3).should eq(Bytes[0, 0, 0, 0, 0, 0, 0, 0, 7, 2, 0, 0, 0, 0, 0, 0, 0, 0])
  end

  it "includes the final byte of a wide row when scoring signed filter differences" do
    # Only the last pixel changes. Up wins on row two. On row three
    # that last difference (-128 as a signed byte) brings Up's score
    # to 128, tying Sub, which is tried first.
    pixels = Bytes.new(3 * 65, 128_u8)
    pixels[2 * 65 - 1] = 0
    expected = Bytes.new(3 * 66)
    expected[0] = expected[132] = 1 # Sub
    expected[1] = expected[133] = 128
    expected[66] = 2 # Up
    expected[131] = 128
    grayscale_scanlines(pixels, 65, 65).should eq(expected)
  end
end
