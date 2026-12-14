# frozen_string_literal: true

require_relative "../../support/format_file_builder"

RSpec.describe "PngConform::Model IHDR decoding" do
  let(:fixtures) { File.expand_path("../../fixtures", __dir__) }
  let(:builder) { PngConform::Spec::FormatFileBuilder }
  # pngcheck describes an image as "32x32, 24-bit RGB, non-interlaced, static",
  # where the bit count covers every sample of a pixel. The color type and the
  # per-sample depth come from the description.
  let(:pngcheck_types) do
    {
      "grayscale" => [0, 1],
      "palette" => [3, 1],
      "palette+trns" => [3, 1],
      "RGB" => [2, 3],
      "grayscale+alpha" => [4, 2],
      "RGB+alpha" => [6, 4],
    }.freeze
  end

  def png_fixtures
    Dir.glob(File.join(fixtures, "**", "*.png"))
  end

  def parse(path)
    PngConform::Model.parse(File.binread(path))
  end

  # The header pngcheck reports for one OK line of its output.
  def pngcheck_expectation(line)
    match = line.match(/^OK: .*?([\w.-]+\.png) \((\d+)x(\d+), (\d+)-bit ([a-z+]+), (non-interlaced|interlaced), (static|animated)/)
    return unless match

    name, width, height, bits, kind, interlace = match.captures
    color_type, samples = pngcheck_types.fetch(kind)
    { name: name, width: width.to_i, height: height.to_i,
      bit_depth: bits.to_i / samples, color_type: color_type,
      interlaced: interlace == "interlaced" }
  end

  it "decodes the header every pngcheck OK line describes" do
    outputs = Dir.glob(File.join(fixtures, "pngcheck-pngsuite-output", "*.out"))
    expectations = outputs.flat_map { |out| File.readlines(out).filter_map { |line| pngcheck_expectation(line) } }

    # Several fixtures share a file name across the corpus directories, so one
    # fixture stands for every expectation of that name.
    by_name = png_fixtures.to_h { |path| [File.basename(path), path] }
    compared = expectations.filter_map { |expectation| by_name[expectation[:name]] && expectation }

    expect(compared.size).to eq(expectations.map { |expectation| expectation[:name] }.uniq.size)
    expect(compared.size).to be > 100

    compared.each do |expectation|
      document = parse(by_name[expectation[:name]])
      expect(document.width).to eq(expectation[:width]), expectation[:name]
      expect(document.height).to eq(expectation[:height]), expectation[:name]
      expect(document.bit_depth).to eq(expectation[:bit_depth]), expectation[:name]
      expect(document.color_type).to eq(expectation[:color_type]), expectation[:name]
      expect(document.interlaced?).to eq(expectation[:interlaced]), expectation[:name]
    end
  end

  it "decodes the palette image of the transparency fixture set" do
    header = parse(File.join(fixtures, "pngsuite/transparency/simple/tp0n3p08.png")).ihdr

    expect(header.to_a).to eq([32, 32, 8, 3, 0, 0, 0])
    expect(header.color_type_name).to eq("palette")
    expect(header).to be_valid
  end

  it "names every color type the format defines" do
    expect(PngConform::Model::Ihdr::COLOR_TYPES.values)
      .to eq(%w[grayscale truecolor palette grayscale+alpha truecolor+alpha])
  end

  it "re-encodes a header into the bytes it was decoded from" do
    bytes = builder.ihdr
    data = bytes.byteslice(8, 13)

    expect(PngConform::Model::Ihdr.from_bytes(data).to_bytes).to eq(data)
  end

  describe "field values the format does not define" do
    it "reports an invalid sample depth without refusing the file" do
      %w[xd0n2c08 xd3n2c08 xd9n2c08].each do |name|
        document = parse(File.join(fixtures, "pngsuite/corrupted/#{name}.png"))

        expect(document.ihdr).not_to be_valid
        expect(document.ihdr.errors.map(&:field)).to include(:bit_depth)
        expect(document.to_bytes).to eq(File.binread(File.join(fixtures, "pngsuite/corrupted/#{name}.png")))
      end
    end

    it "reports an invalid color type" do
      %w[xc1n0g08 xc9n2c08].each do |name|
        document = parse(File.join(fixtures, "pngsuite/corrupted/#{name}.png"))

        expect(document.ihdr.errors.map(&:field)).to include(:color_type)
        expect(document.color_type_name).to eq("unknown")
      end
    end

    it "reports a zero dimension and a non-zero method" do
      table = PngConform::Model::Ihdr
      zero = table.new(width: 0, height: 1, bit_depth: 8, color_type: 0,
                       compression_method: 0, filter_method: 0, interlace_method: 0)
      methods = table.new(width: 1, height: 1, bit_depth: 8, color_type: 0,
                          compression_method: 7, filter_method: 7, interlace_method: 7)

      expect(zero.errors.map(&:field)).to eq([:width])
      expect(methods.errors.map(&:field))
        .to eq(%i[compression_method filter_method interlace_method])
    end
  end

  describe "raw scanline length" do
    it "equals the inflated IDAT length of every parseable corpus fixture" do
      checked = png_fixtures.count do |path|
        document = parse(path)
        next false unless document.ihdr&.valid?

        expect(document.decompressed_image_data.bytesize).to eq(document.ihdr.raw_size), path
        true
      rescue PngConform::Model::Error
        false
      end

      expect(checked).to be > 150
    end

    it "counts the Adam7 passes of an interlaced image" do
      interlaced = parse(File.join(fixtures, "pngsuite/basic/interlaced/basi0g01.png"))
      plain = parse(File.join(fixtures, "pngsuite/basic/non_interlaced/basn0g01.png"))

      expect(interlaced.interlaced?).to be(true)
      expect(interlaced.ihdr.raw_size).to be > plain.ihdr.raw_size
      expect(interlaced.decompressed_image_data.bytesize).to eq(interlaced.ihdr.raw_size)
    end

    it "refuses to inflate when the header does not describe a raster" do
      document = parse(File.join(fixtures, "pngsuite/corrupted/xd0n2c08.png"))

      expect { document.decompressed_image_data }
        .to raise_error(PngConform::Model::FieldError, /does not describe a decodable raster/) do |error|
          expect(error.code).to eq(:invalid_field)
        end
    end

    it "raises InflateError when the IDAT stream is not zlib data" do
      document = PngConform::Model.parse(builder.valid_png)
      document.chunk("IDAT").data = "not zlib".b

      expect { document.decompressed_image_data }
        .to raise_error(PngConform::Model::InflateError) do |error|
          expect(error.code).to eq(:inflate_failed)
        end
    end
  end
end
