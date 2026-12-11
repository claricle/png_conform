# frozen_string_literal: true

require "spec_helper"
require "png_conform/validators/ancillary/ztxt_validator"

RSpec.describe PngConform::Validators::Ancillary::ZtxtValidator do
  let(:context) { PngConform::Validators::ValidationContext.new }

  before do
    context.width = 100
    context.height = 100
    context.color_type = 2
    context.bit_depth = 8
  end

  describe "#validate" do
    context "with valid ZTXT chunk" do
      it "accepts valid data" do
        chunk = create_chunk("ztxt",
                             "Author\u0000\u0000#{Zlib::Deflate.deflate('John Doe')}")
        described_class.new(chunk, context).validate

        expect(context.has_errors?).to be false
      end
    end

    context "with invalid chunk data" do
      it "rejects invalid data format" do
        chunk = create_chunk("ztxt", "NoNull")
        described_class.new(chunk, context).validate

        expect(context.has_errors?).to be true
      end
    end

    it "accepts and stores a compressed payload exactly at the limit" do
      payload = "a" * PngConform::Services::BoundedInflate::ANCILLARY_LIMIT
      chunk = create_chunk("zTXt", "Author\0\0".b + Zlib.deflate(payload))

      expect(described_class.new(chunk, context).validate).to be true
      expect(context.all_errors).to be_empty
      expect(context.retrieve(:text_chunks).first[:text]).to eq(payload)
    end

    context "with a decompression bomb" do
      it "reports the output limit without storing the expanded payload" do
        limit = PngConform::Services::BoundedInflate::ANCILLARY_LIMIT
        compressed = Zlib::Deflate.deflate("a" * (limit + 1))
        expect(compressed.bytesize).to be < 2048
        chunk = create_chunk("zTXt", "Author\0\0".b + compressed)

        expect(described_class.new(chunk, context).validate).to be false
        expect(context.all_errors).to contain_exactly(have_attributes(
                                                        requirement_id: "png.zlib.output-limit", severity: "error",
                                                        chunk_type: "zTXt", chunk_offset: 0,
                                                        message: "Decompressed data exceeds #{limit} byte limit",
                                                        citation_label: a_string_including("13.4")
                                                      ))
        expect(context.retrieve(:text_chunks)).to be_nil
      end
    end

    context "with an undecompressible payload" do
      it "reports png.zTXt.decompress with its citation and location" do
        chunk = create_chunk("zTXt", "Author\0\0garbage")
        described_class.new(chunk, context).validate

        expect(context.all_errors.first).to have_attributes(
          requirement_id: "png.zTXt.decompress", severity: "error", error_type: "encoding",
          chunk_type: "zTXt", chunk_offset: 0,
          citation_label: a_string_including("ISO/IEC 15948")
        )
      end
    end
  end

  def create_chunk(type, data)
    PngConform::Models::ChunkInfo.new(
      type: type,
      length: data.bytesize,
      data: data,
      crc: 0,
      offset: 0,
      crc_valid: true,
    )
  end
end
