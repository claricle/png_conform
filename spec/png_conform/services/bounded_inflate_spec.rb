# frozen_string_literal: true

require "spec_helper"
require "png_conform/services/bounded_inflate"

RSpec.describe PngConform::Services::BoundedInflate do
  it "accepts binary output exactly at the byte limit" do
    data = "\xFF\x00".b * 20_000
    expect(described_class.inflate(Zlib.deflate(data), limit: data.bytesize)).to eq(data)
  end

  it "accepts an empty stream with a zero limit" do
    expect(described_class.inflate(Zlib.deflate(""), limit: 0)).to eq("")
  end

  it "rejects even one byte beyond the limit" do
    expect { described_class.inflate(Zlib.deflate("ab"), limit: 1) }
      .to raise_error(described_class::LimitExceeded, /1 byte limit/)
  end

  it "counts streamed output without returning the raster" do
    received = +"".b
    size = described_class.inflate(Zlib.deflate("abc"), limit: 3) do |part|
      received << part
    end
    expect(received).to eq("abc")
    expect(size).to eq(3)
  end

  it "stops a bomb within one zlib output buffer and closes the inflater" do
    compressed = Zlib.deflate("a" * (2 * described_class::ANCILLARY_LIMIT))
    inflater = Zlib::Inflate.new
    allow(Zlib::Inflate).to receive(:new).and_return(inflater)
    produced = nil
    allow(inflater).to receive(:close).and_wrap_original do |close|
      produced = inflater.total_out
      close.call
    end
    delivered = 0
    limit = 17_000

    expect do
      described_class.inflate(compressed, limit: limit) { |part| delivered += part.bytesize }
    end.to raise_error(described_class::LimitExceeded)

    expect(delivered).to be <= limit
    expect(produced).to be <= limit + (16 * 1024)
    expect(inflater).to be_closed
  end

  it "reads incompressible data across multiple input slices" do
    data = Random.new(42).bytes(100_000)
    expect(described_class.inflate(Zlib.deflate(data), limit: data.bytesize)).to eq(data)
  end

  it "preserves zlib errors for corrupt and truncated streams and closes them" do
    ["garbage", Zlib.deflate("abc")[0...-1], ""].each do |data|
      inflater = Zlib::Inflate.new
      allow(Zlib::Inflate).to receive(:new).and_return(inflater)
      expect { described_class.inflate(data) }.to raise_error(Zlib::Error)
      expect(inflater).to be_closed
      allow(Zlib::Inflate).to receive(:new).and_call_original
    end
  end

  it "ignores trailing data like the one-shot zlib inflater" do
    expect(described_class.inflate("#{Zlib.deflate('abc')}trailing", limit: 3)).to eq("abc")
  end

  describe "IDAT integration" do
    let(:context) { PngConform::Validators::ValidationContext.new }

    def build_image(width:, height:, depth:, color:, interlace:, size:, options: {})
      ihdr = [width, height, depth, color, 0, 0, interlace].pack("NNC5")
      compressed = Zlib.deflate("\0" * size)
      offset = 8
      # Split the zlib stream across IDAT chunks as it may be in a PNG.
      chunks = [["IHDR", ihdr], ["IDAT", compressed[0, 3]], ["IDAT", compressed[3..]]].map do |type, data|
        chunk = PngConform::BinData::ChunkStructure.new(
          chunk_type: type, chunk_data: data, data_length: data.bytesize,
          crc: Zlib.crc32(type + data)
        )
        chunk.source_offset = offset
        offset += 12 + data.bytesize
        chunk
      end
      context.record_chunk("IHDR")
      PngConform::Services::ResultBuilder.new(double("reader"), "bomb.png", context, chunks, options).build
    end

    it "catalogs an IDAT bomb using the IHDR bound and first IDAT offset" do
      analysis = build_image(width: 1, height: 1, depth: 8, color: 2, interlace: 0,
                             size: 2 * 1024 * 1024)
      result = analysis.validation_result
      expect(result.valid).to be false
      expect(result.compression_ratio).to eq(0.0)
      expect(result.errors).to contain_exactly(have_attributes(
                                                 requirement_id: "png.zlib.output-limit", severity: "error",
                                                 chunk_type: "IDAT", chunk_offset: 33,
                                                 message: "Decompressed data exceeds 4 byte limit"
                                               ))
    end

    it "rejects oversized IDAT output in quiet mode" do
      result = build_image(width: 1, height: 1, depth: 8, color: 2, interlace: 0,
                           size: 2 * 1024 * 1024, options: { quiet: true }).validation_result

      expect(result.valid).to be false
      expect(result.errors.map(&:requirement_id)).to eq(["png.zlib.output-limit"])
    end

    it "keeps the compression ratio lazy in quiet mode for valid IDAT" do
      result = build_image(width: 1, height: 1, depth: 8, color: 2, interlace: 0,
                           size: 4, options: { quiet: true }).validation_result

      expect(result.valid).to be true
      expect(result.compression_ratio).to eq(0.0)
    end

    # Includes row padding, all channel counts, 16-bit samples, Adam7 padding
    # per pass, and tiny images with empty passes (no filter byte for those).
    [[9, 2, 1, 0, 0, 6], [9, 2, 2, 3, 0, 8],
     [2, 2, 16, 2, 0, 26], [2, 2, 8, 4, 0, 10],
     [2, 2, 16, 6, 0, 34], [1, 1, 8, 2, 1, 4],
     [8, 8, 1, 0, 1, 30], [8, 8, 8, 2, 1, 207]].each do |width, height, depth, color, interlace, size|
      it "bounds #{width}x#{height} depth #{depth} color #{color} interlace #{interlace} at #{size} bytes" do
        options = { width: width, height: height, depth: depth, color: color, interlace: interlace }
        valid = build_image(**options, size: size).validation_result
        expect(valid.errors).to be_empty
        compressed_size = valid.chunks.select { |chunk| chunk.type == "IDAT" }.sum(&:length)
        expect(valid.compression_ratio).to eq((((compressed_size.to_f / size) - 1) * 100).round(1))

        overflow = build_image(**options, size: size + 1).validation_result
        expect(overflow.errors.map(&:requirement_id)).to eq(["png.zlib.output-limit"])
      end
    end
  end
end
