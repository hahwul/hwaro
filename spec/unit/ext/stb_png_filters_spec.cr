require "../../spec_helper"
require "compress/zlib"

describe "stb PNG filtering" do
  it "preserves filter tie order for repeated rows and ignores stride padding" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "rows.png")
      # Two grayscale pixels per row, one padding byte. Up and Paeth
      # tie on repeated nonzero rows. None wins on all-zero rows.
      pixels = Bytes[0, 0, 1, 0, 0, 2, 0, 7, 3, 0, 7, 4, 0, 0, 5, 0, 0, 6]
      LibStb.stbi_write_png(path, 2, 6, 1, pixels.to_unsafe.as(Void*), 3).should_not eq(0)

      # Compare scanline bytes before deflate so this works across zlib versions.
      png = File.read(path)
      idat = png.byte_index("IDAT").not_nil!
      rows = Compress::Zlib::Reader.open(IO::Memory.new(png.to_slice[idat + 4..]), &.gets_to_end)
      rows.to_slice.should eq(Bytes[0, 0, 0, 0, 0, 0, 0, 0, 7, 2, 0, 0, 0, 0, 0, 0, 0, 0])
    end
  end
end
