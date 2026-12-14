# frozen_string_literal: true

require_relative "../../support/format_file_builder"

RSpec.describe "PngConform::Model round trip" do
  let(:fixtures) { File.expand_path("../../fixtures", __dir__) }
  let(:builder) { PngConform::Spec::FormatFileBuilder }

  def png_fixtures
    Dir.glob(File.join(fixtures, "**", "*.png")).sort
  end

  describe "byte-identical re-emission over the committed corpus" do
    it "re-emits every parseable PNG fixture byte for byte" do
      mismatches = png_fixtures.reject do |path|
        bytes = File.binread(path)
        PngConform::Model.parse(bytes).to_bytes == bytes
      rescue PngConform::Model::Error
        true
      end

      expect(mismatches).to eq([])
    end

    it "parses and re-emits 172 of the 180 PNG fixtures" do
      re_emitted = png_fixtures.count do |path|
        bytes = File.binread(path)
        PngConform::Model.parse(bytes).to_bytes == bytes
      rescue PngConform::Model::Error
        false
      end

      expect(png_fixtures.size).to eq(180)
      expect(re_emitted).to eq(172)
    end

    it "keeps the chunk order the file had" do
      path = File.join(fixtures, "pngsuite/ancillary/text/ct1n0g04.png")
      document = PngConform::Model.parse(File.binread(path))

      expect(document.chunk_types).to eq(%w[IHDR gAMA tEXt IDAT IEND])
      expect(document.chunks.map(&:length)).to eq(document.chunks.map(&:data).map(&:bytesize))
    end

    it "keeps every chunk offset the file had" do
      path = File.join(fixtures, "pngsuite/basic/non_interlaced/basn0g01.png")
      document = PngConform::Model.parse(File.binread(path))

      expect(document.chunks.map(&:offset)).to eq([8, 33, 49, 152])
      expect(document.to_bytes.bytesize).to eq(164)
    end
  end

  describe "CRC verification" do
    it "stores the CRC the file held and reports it valid" do
      path = File.join(fixtures, "pngsuite/basic/non_interlaced/basn0g01.png")
      bytes = File.binread(path)
      document = PngConform::Model.parse(bytes)
      first = document.chunks.first

      stored = bytes.byteslice(first.offset + 8 + first.length, 4).unpack1("N")

      expect(first.crc).to eq(stored)
      expect(first.crc_valid?).to be(true)
      expect(first.computed_crc).to eq(Zlib.crc32(first.type + first.data))
    end

    it "raises CrcMismatchError for a chunk whose CRC does not match" do
      path = File.join(fixtures, "pngsuite/corrupted/xcsn0g01.png")

      expect { PngConform::Model.parse(File.binread(path)) }
        .to raise_error(PngConform::Model::CrcMismatchError, /CRC error in IDAT/) do |error|
          expect(error.code).to eq(:crc_mismatch)
          expect(error.chunk_type).to eq("IDAT")
          expect(error.computed_crc).to eq(0xd02f14c9)
        end
    end

    it "reports the computed CRC pngcheck reports for the corrupted IHDR" do
      path = File.join(fixtures, "pngsuite/corrupted/xhdn0g08.png")

      expect { PngConform::Model.parse(File.binread(path)) }
        .to raise_error(PngConform::Model::CrcMismatchError) do |error|
          expect(error.chunk_type).to eq("IHDR")
          expect(error.computed_crc).to eq(0x56112528)
        end
    end

    it "writes a chunk with the CRC that matches its current data" do
      document = PngConform::Model.parse(builder.valid_png)
      document.chunks.last.data = "\x01\x02".b

      bytes = document.to_bytes
      tail = document.chunks.last
      stored = bytes.byteslice(bytes.bytesize - 4, 4).unpack1("N")

      expect(tail.crc_valid?).to be(false)
      expect(stored).to eq(Zlib.crc32("IEND" + "\x01\x02".b))
    end
  end

  describe "chunks the model does not decode" do
    let(:unknown) { "prVt".b }

    it "keeps an unknown ancillary chunk with its data and CRC" do
      bytes = builder.png(builder.ihdr, builder.chunk(unknown, "\xDE\xAD\xBE\xEF".b),
                          builder.idat, builder.iend)
      document = PngConform::Model.parse(bytes)
      kept = document.chunk(unknown)

      expect(kept).not_to be_nil
      expect(kept.opaque?).to be(true)
      expect(kept.view).to be_nil
      expect(kept.data).to eq("\xDE\xAD\xBE\xEF".b)
      expect(document.to_bytes).to eq(bytes)
    end

    it "keeps every chunk type of the corpus, including the ones it does not decode" do
      path = File.join(fixtures, "idot/iphone-180x181-screenshot.png")
      document = PngConform::Model.parse(File.binread(path))

      expect(document.chunk_types)
        .to eq(%w[IHDR iCCP cICP eXIf pHYs iTXt IDAT IEND])
      expect(document.chunks.select(&:opaque?).map(&:type)).to eq(["cICP"])
    end
  end

  describe "input the model refuses" do
    it "raises InvalidSignatureError for a file without a PNG signature" do
      bytes = builder.png(builder.ihdr, builder.idat, builder.iend).sub("\x89".b, "\x78".b)

      expect { PngConform::Model.parse(bytes) }
        .to raise_error(PngConform::Model::InvalidSignatureError) do |error|
          expect(error.code).to eq(:invalid_signature)
          expect(error.signature.bytesize).to eq(8)
        end
    end

    it "raises InvalidSignatureError for the six corrupted-signature fixtures" do
      names = %w[xcrn0g04 xlfn0g04 xs1n0g01 xs2n0g01 xs4n0g01 xs7n0g01 xcsn0g01 xhdn0g08]
      paths = names.map { |name| File.join(fixtures, "pngsuite/corrupted", "#{name}.png") }
      codes = paths.map do |path|
        PngConform::Model.parse(File.binread(path)).class
      rescue PngConform::Model::Error => e
        e.code
      end

      expect(paths.size).to eq(8)
      expect(codes.count(:invalid_signature)).to eq(6)
      expect(codes.count(:crc_mismatch)).to eq(2)
    end

    it "raises UnsupportedContainerError for an MNG file" do
      expect { PngConform::Model.parse(builder.valid_mng) }
        .to raise_error(PngConform::Model::UnsupportedContainerError, /MNG is not modeled/) do |error|
          expect(error.code).to eq(:unsupported_container)
          expect(error.container).to eq(:mng)
        end
    end

    it "raises UnsupportedContainerError for a JNG file" do
      expect { PngConform::Model.parse(builder.valid_jng) }
        .to raise_error(PngConform::Model::UnsupportedContainerError) do |error|
          expect(error.container).to eq(:jng)
        end
    end

    it "raises UnsupportedContainerError for every committed MNG and JNG fixture" do
      paths = Dir.glob(File.join(fixtures, "mng", "*.mng")) +
              Dir.glob(File.join(fixtures, "jng", "*.jng"))
      codes = paths.map do |path|
        PngConform::Model.parse(File.binread(path)).class
      rescue PngConform::Model::Error => e
        e.code
      end

      expect(paths.size).to eq(12)
      expect(codes.uniq).to eq([:unsupported_container])
    end

    it "raises TruncatedError when a chunk's declared length exceeds the bytes that follow" do
      bytes = builder.valid_png.sub([builder.idat.bytesize - 12].pack("N"), [999].pack("N"))

      expect { PngConform::Model.parse(bytes) }
        .to raise_error(PngConform::Model::TruncatedError) do |error|
          expect(error.code).to eq(:truncated)
          expect(error.chunk_index).to eq(1)
        end
    end

    it "raises MissingTerminatorError when the stream ends without IEND" do
      bytes = builder.png(builder.ihdr, builder.idat)

      expect { PngConform::Model.parse(bytes) }
        .to raise_error(PngConform::Model::MissingTerminatorError) do |error|
          expect(error.code).to eq(:missing_terminator)
        end
    end

    it "raises TrailingDataError when bytes follow IEND" do
      bytes = builder.valid_png + "junk".b

      expect { PngConform::Model.parse(bytes) }
        .to raise_error(PngConform::Model::TrailingDataError) do |error|
          expect(error.code).to eq(:trailing_data)
          expect(error.byte_count).to eq(4)
        end
    end

    it "reads a file from an IO as it does from a String" do
      bytes = builder.valid_png

      require "stringio"
      expect(PngConform::Model.parse(StringIO.new(bytes)).to_bytes).to eq(bytes)
    end

    it "reports every model error as a PngConform::ParseError with a code" do
      expect(PngConform::Model::Error.superclass).to eq(PngConform::ParseError)
    end
  end
end
