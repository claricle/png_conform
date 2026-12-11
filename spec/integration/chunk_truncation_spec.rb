# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "zlib"

RSpec.describe "Chunk truncation" do
  let(:signature) { PngConform::Readers::StreamingReader::PNG_SIGNATURE }
  let(:prefix) do
    signature + chunk("IHDR", [1, 1, 8, 0, 0, 0, 0].pack("NNCCCCC")) +
      chunk("IDAT", Zlib.deflate("\x00\x00"))
  end

  def chunk(type, data = "")
    [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
  end

  def analyze(reader_class, bytes, source)
    io = if source == :pipe
           input, output = IO.pipe
           output.write(bytes)
           output.close
           input
         else
           StringIO.new(bytes)
         end
    reader = reader_class.new(io)
    reader.read_signature if reader.respond_to?(:read_signature)
    analysis = PngConform::Services::ValidationOrchestrator.new(reader).validate
    [analysis, reader]
  ensure
    io&.close
  end

  def findings(analysis)
    analysis.errors.select { |error| error.requirement_id.start_with?("all.chunk.") }
  end

  it "preserves absolute chunk offsets on seekable streams" do
    leading_bytes = "prefix"
    io = StringIO.new(leading_bytes + prefix + chunk("IEND"))
    io.seek(leading_bytes.bytesize)
    reader = PngConform::Readers::StreamingReader.new(io)
    reader.read_signature

    expect(reader.read_chunk.abs_offset).to eq(leading_bytes.bytesize + signature.bytesize)
  end

  sources = %i[stringio pipe]
  [PngConform::Readers::StreamingReader,
   PngConform::Readers::FullLoadReader].each do |reader_class|
    it "bounds the header on a read-only IO with #{reader_class}" do
      io = double("non-seekable IO")
      allow(io).to receive(:read).with(8)
        .and_return(signature, "#{[2**31].pack('N')}IDAT")
      reader = reader_class.new(io)
      reader.read_signature if reader.respond_to?(:read_signature)
      analysis = PngConform::Services::ValidationOrchestrator.new(reader).validate

      expect(findings(analysis).map(&:requirement_id))
        .to eq(["all.chunk.length-exceeds-limit"])
      expect(io).to have_received(:read).with(8).twice
    end

    sources.each do |source|
      context "with #{reader_class} on #{source}" do
        (1..7).each do |count|
          it "ignores #{count} trailing bytes after a complete IEND" do
            analysis, reader = analyze(reader_class,
                                       prefix + chunk("IEND") + ("x" * count), source)

            expect(analysis.errors).to be_empty
            expect(reader.framing_error).to be_nil
            expect(analysis.chunks.map(&:type)).to eq(%w[IHDR IDAT IEND])
          end
        end

        (1..11).each do |count|
          it "reports exactly one framing error #{count} bytes into IEND" do
            analysis, reader = analyze(reader_class,
                                       prefix + chunk("IEND").byteslice(0, count), source)
            expected = count < 8 ? "all.chunk.truncated" : "all.chunk.length-exceeds-data"
            expect(findings(analysis).map(&:requirement_id)).to eq([expected])
            expect(findings(analysis).first.chunk_offset).to eq(prefix.bytesize)
            expect(reader.framing_error.chunk_index).to eq(2)
            expect(analysis.chunks.map(&:type)).to eq(%w[IHDR IDAT])
          end
        end

        it "reports a chunk cut off inside its data" do
          bytes = prefix + chunk("tEXt", "Key\x00value").byteslice(0, 10)
          analysis, = analyze(reader_class, bytes, source)
          expect(findings(analysis).map(&:requirement_id))
            .to eq(["all.chunk.length-exceeds-data"])
        end

        it "rejects 2^31 before reading the chunk body" do
          bytes = "#{prefix}#{[2**31].pack('N')}IDAT"
          analysis, = analyze(reader_class, bytes, source)
          expect(findings(analysis).map(&:requirement_id))
            .to eq(["all.chunk.length-exceeds-limit"])
        end

        it "does not report truncation at a clean chunk boundary" do
          analysis, = analyze(reader_class, prefix, source)
          expect(findings(analysis)).to be_empty
        end

        it "reads a complete PNG" do
          analysis, = analyze(reader_class, prefix + chunk("IEND"), source)
          expect(findings(analysis)).to be_empty
          expect(analysis.chunks.map(&:type)).to eq(%w[IHDR IDAT IEND])
        end
      end
    end
  end
end
