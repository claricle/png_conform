# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "objspace"
require_relative "../support/chunk_mutator"

RSpec.describe "Bounded chunk walking" do
  readers = [PngConform::Readers::FullLoadReader,
             PngConform::Readers::StreamingReader]
  seeds = ENV.key?("FUZZ_SEED") ? [Integer(ENV.fetch("FUZZ_SEED"))] : [29, 46]
  iterations = Integer(ENV.fetch("FUZZ_ITERATIONS", "32"))
  raise ArgumentError, "FUZZ_ITERATIONS must be positive" unless iterations.positive?

  fixtures = PngConform::Spec::ChunkMutator::FIXTURES.keys.to_h do |format|
    [format, PngConform::Spec::ChunkMutator.fixture(format)]
  end

  def analyze(reader_class, bytes)
    io = StringIO.new(bytes)
    reader = reader_class.new(io)
    reader.read_signature if reader.respond_to?(:read_signature)
    PngConform::Services::ValidationOrchestrator.new(reader).validate
  ensure
    io&.close
  end

  def memory_limit(bytes)
    (4 * 1024 * 1024) + (256 * bytes.bytesize)
  end

  # Include temporary Ruby objects, not just objects retained by FileAnalysis.
  # Pausing GC prevents a collection from hiding growth or resetting malloc's
  # counter. This measures Ruby-managed memory, not native-library peak RSS.
  def measure_memory
    disabled = GC.disable
    before_heap = ObjectSpace.memsize_of_all
    before_malloc = GC.stat(:malloc_increase_bytes)
    result = yield
    malloc_growth = GC.stat(:malloc_increase_bytes) - before_malloc
    heap_growth = ObjectSpace.memsize_of_all - before_heap
    [result, [heap_growth, malloc_growth].max]
  ensure
    GC.enable unless disabled
  end

  def expect_bounded_analysis(reader_class, bytes)
    analysis, growth = measure_memory { analyze(reader_class, bytes) }
    expect(analysis).to be_a(PngConform::Models::FileAnalysis)
    expect(growth).to be < memory_limit(bytes)
    # FileAnalysis#errors contains all severities, including info and warnings.
    expect(analysis.errors.map(&:requirement_id)).to all(
      satisfy("be a registered catalog ID") do |id|
        PngConform::Diagnostics::Catalog.default.key?(id)
      end,
    )
  end

  before do
    PngConform::Diagnostics::Catalog.default
  end

  it "detects an allocation larger than the empty-file budget" do
    allocation, growth = measure_memory { "x" * (memory_limit("") + 1024) }
    expect(growth).to be > memory_limit("")
    expect(allocation.bytesize).to be > memory_limit("")
  end

  it "replays the same mutations independently of global random state" do
    original = PngConform::Spec::ChunkMutator.fixture(:apng)
    first = PngConform::Spec::ChunkMutator.new(original, seed: 29)
    second = PngConform::Spec::ChunkMutator.new(original, seed: 29)
    expect(Array.new(32) { first.random_mutation }).to eq(
      Array.new(32) { second.random_mutation },
    )
    expect(first.bytes).to eq(original)
  end

  (0...8).each do |length|
    it "reports the same invalid signature under both readers at #{length} bytes" do
      signature = PngConform::Readers::StreamingReader::PNG_SIGNATURE
      bytes = signature.byteslice(0, length)
      full = analyze(PngConform::Readers::FullLoadReader, bytes)
      stream = analyze(PngConform::Readers::StreamingReader, bytes)

      expect(full).to be_a(PngConform::Models::FileAnalysis)
      expect(full).not_to be_valid
      expect(full.errors.map(&:requirement_id)).to eq(["all.signature.unknown"])
      expect(full.to_h).to eq(stream.to_h)
    end
  end

  it "reports the same result for the original failure (FUZZ_SEED=46 FUZZ_ITERATIONS=31)" do
    bytes = PngConform::Spec::ChunkMutator.fixture(:mng)
    generator = PngConform::Spec::ChunkMutator.new(bytes, seed: 46)
    mutant = Array.new(8) { generator.random_mutation }.last
    full = analyze(PngConform::Readers::FullLoadReader, mutant.bytes)
    stream = analyze(PngConform::Readers::StreamingReader, mutant.bytes)

    expect(mutant.label).to eq("truncate at 2")
    expect(full.to_h).to eq(stream.to_h)
  end

  readers.each do |reader_class|
    context reader_class.to_s do
      it "returns FileAnalysis for an empty file (signature truncation regression)" do
        expect_bounded_analysis(reader_class, "".b)
      end

      fixtures.each do |format, bytes|
        context "#{format} exhaustive boundaries" do
          it "starts with a valid fixture" do
            expect(analyze(reader_class, bytes)).to be_valid
          end

          PngConform::Spec::ChunkMutator.new(bytes, seed: 0).boundaries.each do |mutation|
            it mutation.label do
              expect_bounded_analysis(reader_class, mutation.bytes)
            end
          end
        end
      end

      seeds.each do |seed|
        generators = fixtures.transform_values do |bytes|
          PngConform::Spec::ChunkMutator.new(bytes, seed: seed)
        end
        iterations.times do |iteration|
          format = fixtures.keys[iteration % fixtures.size]
          mutation = generators.fetch(format).random_mutation
          replay = "FUZZ_SEED=#{seed} FUZZ_ITERATIONS=#{iteration + 1}"
          it "#{replay} #{format}: #{mutation.label}", bytes: mutation.bytes do |example|
            expect_bounded_analysis(reader_class, example.metadata.fetch(:bytes))
          end
        end
      end
    end
  end
end
