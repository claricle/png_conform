# frozen_string_literal: true

require "spec_helper"
require "png_conform/validators/ancillary/iccp_validator"

RSpec.describe PngConform::Validators::Ancillary::IccpValidator do
  let(:context) { PngConform::Validators::ValidationContext.new }

  before do
    context.width = 100
    context.height = 100
    context.color_type = 2
    context.bit_depth = 8
  end

  describe "#validate" do
    context "with valid ICCP chunk" do
      it "accepts valid data" do
        # Create minimal valid ICC profile (128 bytes minimum)
        profile_data = "\x00" * 128 # Start with 128 null bytes
        profile_data[36, 4] = "acsp" # Add signature at offset 36
        chunk = create_chunk("iccp", "sRGB\u0000\u0000#{Zlib::Deflate.deflate(profile_data)}")
        described_class.new(chunk, context).validate

        expect(context.has_errors?).to be false
      end
    end

    context "with invalid chunk data" do
      it "rejects invalid data format" do
        chunk = create_chunk("iccp", "NoNull")
        described_class.new(chunk, context).validate

        expect(context.has_errors?).to be true
      end
    end

    context "chunk ordering" do
      it "must appear before IDAT" do
        context.record_chunk("IDAT")
        chunk = create_chunk("iccp",
                             "sRGB\u0000\u0000#{Zlib::Deflate.deflate('ICC Profile Data')}")
        described_class.new(chunk, context).validate

        expect(context.has_errors?).to be true
        expect(context.all_errors.first[:message]).to match(/IDAT/i)
      end
    end

    context "multiple ICCP chunks" do
      before do
        context.record_chunk("iCCP")
      end

      it "rejects multiple ICCP chunks" do
        profile_data = "\x00" * 128
        profile_data[36, 4] = "acsp"

        # First iCCP chunk - should succeed
        chunk1 = create_chunk("iCCP", "sRGB\u0000\u0000#{Zlib::Deflate.deflate(profile_data)}")
        validator1 = described_class.new(chunk1, context)
        validator1.validate

        # Second iCCP chunk - should fail
        chunk2 = create_chunk("iCCP", "Adobe RGB\u0000\u0000#{Zlib::Deflate.deflate(profile_data)}")
        validator2 = described_class.new(chunk2, context)
        validator2.validate

        expect(context.has_errors?).to be true
        expect(context.all_errors.first[:message]).to match(/multiple.*iCCP/i)
      end
    end

    it "accepts and stores a compressed payload exactly at the limit" do
      payload = ("\0" * PngConform::Services::BoundedInflate::ANCILLARY_LIMIT).tap { |value| value[36, 4] = "acsp" }
      chunk = create_chunk("iCCP", "sRGB\0\0".b + Zlib.deflate(payload))

      expect(described_class.new(chunk, context).validate).to be true
      expect(context.all_errors).to be_empty
      expect(context.retrieve(:icc_profile_size)).to eq(payload.bytesize)
    end

    context "with a decompression bomb" do
      it "reports the output limit without storing the expanded payload" do
        limit = PngConform::Services::BoundedInflate::ANCILLARY_LIMIT
        compressed = Zlib::Deflate.deflate("a" * (limit + 1))
        expect(compressed.bytesize).to be < 2048
        chunk = create_chunk("iCCP", "sRGB\0\0".b + compressed)

        expect(described_class.new(chunk, context).validate).to be false
        expect(context.all_errors).to contain_exactly(have_attributes(
                                                        requirement_id: "png.zlib.output-limit", severity: "error",
                                                        chunk_type: "iCCP", chunk_offset: 0,
                                                        message: "Decompressed data exceeds #{limit} byte limit",
                                                        citation_label: a_string_including("13.4")
                                                      ))
        expect(context.retrieve(:has_icc_profile)).to be_nil
      end
    end

    context "with an undecompressible payload" do
      it "reports png.iCCP.decompress with its citation and location" do
        chunk = create_chunk("iCCP", "sRGB\0\0garbage")
        described_class.new(chunk, context).validate

        expect(context.all_errors.first).to have_attributes(
          requirement_id: "png.iCCP.decompress", severity: "error", error_type: "encoding",
          chunk_type: "iCCP", chunk_offset: 0,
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
