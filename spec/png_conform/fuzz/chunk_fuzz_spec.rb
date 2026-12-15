# frozen_string_literal: true

require "spec_helper"
require "yaml"
require_relative "../../support/png_fuzz"

RSpec.describe "PNG chunk boundaries" do
  include PngConform::Spec::PngFuzz

  let(:png) { PngConform::Spec::ChunkMutator.fixture(:png) }
  let(:signature) { png.byteslice(0, 8) }
  let(:chunks) { PngConform::Spec::ChunkMutator.new(png, seed: 0).chunks }
  let(:pixel_header) { PngConform::Spec::ChunkMutator.frame("IHDR", [1, 1, 1, 0, 0, 0, 0].pack("NNC5")) }

  before { PngConform::Diagnostics::Catalog.default }

  it "runs the seeded spec nightly and on changes to that spec" do
    path = File.expand_path("../../../.github/workflows/fuzz.yml", __dir__)
    workflow = YAML.safe_load_file(path)
    triggers = workflow.fetch("on")
    expect(triggers.fetch("schedule")).not_to be_empty
    spec = "spec/fuzz/chunk_walk_fuzz_spec.rb"
    expect(triggers.dig("pull_request", "paths")).to include(
      satisfy { |pattern| File.fnmatch?(pattern, spec) },
    )
    steps = workflow.fetch("jobs").fetch("chunk-boundaries").fetch("steps")
    commands = steps.reject { |step| step.key?("if") }.filter_map { |step| step["run"] }
    expect(commands).to include(satisfy { |command| command.split.include?(spec) })
  end

  (0...8).each do |size|
    it "agrees on a #{size}-byte signature" do
      bytes = signature.byteslice(0, size)
      results = [PngConform::Readers::FullLoadReader, PngConform::Readers::StreamingReader].map do |klass|
        expect_diagnostic(klass, bytes, "all.signature.unknown")
      end
      expect(results.first).to eq(results.last)
    end
  end

  names = %w[basn0g01 basn3p04 basn6a08]

  it "validates a long tail after IEND without rescanning preceding chunks for offsets" do
    frame = PngConform::Spec::ChunkMutator.frame("tEXt", "a\0b")
    bytes = png + (frame * 1000)
    reader = reader_for(PngConform::Readers::FullLoadReader, bytes)
    records = reader.read.chunks
    allow(records).to receive(:offset_of).and_call_original

    analysis = PngConform::Services::ValidationOrchestrator.new(reader).validate
    expect(records).not_to have_received(:offset_of)
    expect(analysis.chunks.size).to eq(chunks.size + 1000)
    expect(analysis.chunks.last.offset).to eq(bytes.bytesize - frame.bytesize)
  end

  it "replays the same framing cases for a seed and varies them across seeds" do
    idat = chunks.find { |frame| frame.byteslice(4, 4) == "IDAT" }
    original = framing_cases(idat, seed: 29)
    expect(framing_cases(idat, seed: 46).sort).not_to eq(original.sort)
    expect(framing_cases(idat, seed: 29)).to eq(original)
  end

  [PngConform::Readers::FullLoadReader, PngConform::Readers::StreamingReader].each do |klass|
    context klass.to_s do
      names.each do |name|
        it "reports the first incomplete IDAT in #{name}" do
          path = "../../fixtures/pngsuite/basic/non_interlaced/#{name}.png"
          source = File.binread(File.expand_path(path, __dir__))
          frames = PngConform::Spec::ChunkMutator.new(source, seed: 0).chunks
          index = frames.index { |frame| frame.byteslice(4, 4) == "IDAT" }
          prefix = signature + frames.take(index).join
          idat = frames.fetch(index)
          framing_cases(idat, seed: Integer(ENV.fetch("FUZZ_SEED", "29"))).each do |partial|
            expect_violation(klass, prefix + partial, :exceeds_data, index, prefix.bytesize)
          end
        end
      end

      it "reports IDAT output exceeding a one-pixel image" do
        bytes = signature + pixel_header + chunks.drop(1).join
        expect_diagnostic(klass, bytes, "png.zlib.output-limit")
      end
    end
  end

  { 0x7FFFFFFF => :exceeds_data, 0x80000000 => :exceeds_limit }.each do |length, rule|
    context "with declared length #{length}" do
      let(:header) { [length, "IDAT"].pack("Na4") }
      let(:prefix) { png + (PngConform::Spec::ChunkMutator.frame("tEXt", "key\0value") * 32) }

      it "checks the IDAT length before reading its data" do
        bytes = signature + chunks.first + header
        [PngConform::Readers::FullLoadReader, PngConform::Readers::StreamingReader].each { |klass| expect_violation(klass, bytes, rule, 1, 33) }
      end

      it "keeps complete chunks after IEND and reports the next bad frame" do
        bytes = prefix + header
        reader = reader_for(PngConform::Readers::FullLoadReader, bytes)
        result = bounded_result(bytes) { reader.read }
        next if result.is_a?(PngConform::Error)

        expect(result.chunks.map(&:type).last(33)).to eq(Array.new(32, "tEXt").prepend("IEND"))
        expect(reader.framing_error).to be_a(PngConform::Readers::ChunkFraming::Violation)
        expect(reader.framing_error).to have_attributes(
          rule: rule, chunk_index: chunks.size + 32, offset: prefix.bytesize,
        )
      end

      it "stops streaming at IEND without consuming the tail" do
        bytes = prefix + header
        reader = reader_for(PngConform::Readers::StreamingReader, bytes)
        types = bounded_result(bytes) { reader.each_chunk.map(&:type) }
        expect(types).to be_an(Array)
        expect(types.last).to eq("IEND")
        expect(reader.position).to eq(png.bytesize)
        expect(reader.framing_error).to be_nil
      end
    end
  end
end
