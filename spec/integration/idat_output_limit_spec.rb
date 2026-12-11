# frozen_string_literal: true

require "spec_helper"
require "tempfile"

RSpec.describe "IDAT output limits with binary IHDR dimensions" do
  def chunk(type, data = "".b)
    [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
  end

  [[16, 16, 272], [128, 16, 2064], [16, 128, 2176], [200, 200, 40_200]].each do |width, height, limit|
    it "rejects a #{width}x#{height} IDAT bomb at #{limit} bytes" do
      ihdr = [width, height, 8, 0, 0, 0, 0].pack("NNC5")
      compressed = Zlib.deflate("\0" * 20_000_000, 9)
      png = "\x89PNG\r\n\x1a\n".b + chunk("IHDR", ihdr) +
        chunk("IDAT", compressed) + chunk("IEND")

      Tempfile.create(["idat-bomb", ".png"]) do |file|
        file.binmode
        file.write(png)
        file.flush
        analysis = PngConform::Services::ValidationService.validate_file(file.path)

        expect(analysis.errors).to include(have_attributes(
                                             requirement_id: "png.zlib.output-limit",
                                             severity: "error", chunk_type: "IDAT", chunk_offset: 33,
                                             message: "Decompressed data exceeds #{limit} byte limit"
                                           ))
        expect(analysis).not_to be_valid
      end
    end
  end
end
