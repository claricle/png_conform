# frozen_string_literal: true

require_relative "../../support/format_file_builder"

RSpec.describe "PngConform::Model inspection" do
  let(:fixtures) { File.expand_path("../../fixtures", __dir__) }
  let(:builder) { PngConform::Spec::FormatFileBuilder }

  def parse(relative)
    PngConform::Model.parse(File.binread(File.join(fixtures, relative)))
  end

  def first_fixture_with(*types)
    Dir.glob(File.join(fixtures, "**", "*.png")).sort.find do |path|
      PngConform::Model.parse(File.binread(path)).chunk_types.include?(types.first)
    rescue PngConform::Model::Error
      false
    end
  end

  describe "palette and transparency" do
    it "decodes the palette as red, green, blue triplets" do
      palette = parse("pngsuite/transparency/simple/tp0n3p08.png").palette

      expect(palette.size).to eq(245)
      expect(palette.colors.first(3)).to eq([[20, 20, 109], [128, 86, 86], [181, 181, 184]])
      expect(palette.colors.flatten(1).map(&:class).uniq).to eq([Integer])
    end

    it "decodes per-entry alpha for a palette image" do
      transparency = parse("pngsuite/transparency/with_background/tbbn3p08.png").transparency

      expect(transparency.color_type).to eq(3)
      expect(transparency.alpha).to eq([0])
      expect(transparency.samples).to be_nil
      expect(transparency.transparent_index).to eq(0)
    end

    it "decodes the transparent color for a truecolor image" do
      transparency = parse("pngsuite/transparency/with_background/tbrn2c08.png").transparency

      expect(transparency.samples).to eq([255, 255, 255])
      expect(transparency.alpha).to be_nil
      expect(transparency.transparent_index).to be_nil
    end

    it "decodes the transparent gray of a 16-bit truecolor image" do
      transparency = parse("pngsuite/transparency/with_background/tbgn2c16.png").transparency

      expect(transparency.samples).to eq([65_535] * 3)
    end

    it "reports no transparency when the image declares none" do
      expect(parse("pngsuite/basic/non_interlaced/basn0g01.png").transparency).to be_nil
    end

    it "decodes the background color in the layout the color type asks for" do
      palette_background = parse("pngsuite/transparency/with_background/tbbn3p08.png").background
      truecolor_background = parse("pngsuite/transparency/with_background/tbrn2c08.png").background

      expect(palette_background.palette_index).to eq(245)
      expect(truecolor_background.to_a).to eq([nil, nil, 255, 0, 0, 2])
    end

    it "decodes the significant bits of a truecolor image" do
      bits = parse("pngsuite/ancillary/physical_dims/cdun2c08.png").significant_bits

      expect(bits.to_a).to eq([nil, 4, 4, 4, nil, 2])
    end

    it "decodes the palette histogram" do
      histogram = parse("pngsuite/ancillary/histogram/ch2n3p08.png").histogram

      expect(histogram.frequencies.size).to eq(256)
      expect(histogram.frequencies.sum).to eq(1024)
    end

    it "refuses a tRNS chunk it has no color type to read with" do
      chunk = PngConform::Model::Chunk.new(type: "tRNS", data: "\x00\x00".b, crc: 0, offset: 0)

      expect { chunk.view }
        .to raise_error(PngConform::Model::FieldError, /which the header must supply/)
    end
  end

  describe "physical dimensions" do
    it "converts pixels per meter to dots per inch" do
      dimensions = parse("pngsuite/ancillary/physical_dims/cdun2c08.png").physical_dimensions

      expect(dimensions.to_a).to eq([1000, 1000, 1])
      expect(dimensions.known_unit?).to be(true)
      expect(dimensions.dpi_x).to eq(25)
      expect(dimensions.aspect_ratio).to eq(1.0)
    end

    it "reports the 144 dots per inch of the Apple screenshot" do
      document = parse("idot/iphone-180x181-screenshot.png")

      expect(document.physical_dimensions.to_a).to eq([5669, 5669, 1])
      expect(document.physical_dimensions.dpi_x).to eq(144)
      expect(document.dpi).to eq(144)
    end

    it "reports no resolution when the unit is unknown" do
      dimensions = parse("pngsuite/ancillary/physical_dims/cdfn2c08.png").physical_dimensions

      expect(dimensions.unit).to eq(PngConform::Model::Phys::UNIT_UNKNOWN)
      expect(dimensions.known_unit?).to be(false)
      expect(dimensions.dpi_x).to be_nil
      expect(dimensions.aspect_ratio).to eq(0.25)
    end

    it "reports no resolution when the image declares none" do
      expect(parse("pngsuite/basic/non_interlaced/basn0g01.png").dpi).to be_nil
    end
  end

  describe "textual metadata" do
    it "decodes tEXt and zTXt keyword and text pairs in file order" do
      metadata = parse("pngsuite/ancillary/text/ctzn0g04.png").text_metadata

      expect(metadata.map(&:class)).to eq([PngConform::Model::Text] * 2 +
                                           [PngConform::Model::Ztxt] * 4)
      expect(metadata.map(&:keyword))
        .to eq(%w[Title Author Copyright Description Software Disclaimer])
      expect(metadata.first.text).to eq("PngSuite")
      expect(metadata.last.text).to eq("Freeware.")
    end

    it "inflates the text of a compressed zTXt chunk" do
      metadata = parse("pngsuite/ancillary/text/ctzn0g04.png").text_metadata
      description = metadata[3]
      disclaimer = metadata.last

      expect(description.compression_method).to eq(0)
      expect(description.compressed_text.bytesize).to be < description.text.bytesize
      expect(description.text.bytesize).to eq(239)
      expect(disclaimer.text).to eq("Freeware.")
    end

    it "reads an uncompressed iTXt chunk with its language tag" do
      entry = parse("idot/iphone-180x181-screenshot.png").text_metadata.first

      expect(entry).to be_a(PngConform::Model::Itxt)
      expect(entry.compressed?).to be(false)
      expect(entry.keyword).to eq("XML:com.adobe.xmp")
      expect(entry.language_tag).to eq("")
      expect(entry.text).to start_with("<x:xmpmeta")
    end

    it "reports no metadata when the image declares none" do
      expect(parse("pngsuite/basic/non_interlaced/basn0g01.png").text_metadata).to eq([])
    end
  end

  describe "color metadata" do
    it "reports the gamma the chunk declares" do
      gamma = parse("pngsuite/ancillary/text/ct1n0g04.png").gamma

      expect(gamma.gamma).to eq(100_000)
      expect(gamma.to_f).to eq(1.0)
    end

    it "reports the chromaticity coordinates as scaled integers" do
      chromaticity = parse("pngsuite/ancillary/chromaticity/ccwn2c08.png").chromaticity

      expect(chromaticity.white_x).to eq(31_270)
      expect(chromaticity.coordinate(:white_x)).to eq(0.3127)
    end

    it "names the rendering intent of an sRGB image" do
      srgb = parse("idot/name-screenshot.png").srgb

      expect(srgb.rendering_intent).to eq(0)
      expect(srgb.rendering_intent_name).to eq("perceptual")
    end

    it "inflates an embedded ICC profile and checks its signature" do
      document = parse("idot/iphone-180x181-screenshot.png")

      expect(document.profile?).to be(true)
      expect(document.profile.profile_name).to eq("kCGColorSpaceDisplayP3")
      expect(document.profile.compressed_profile.bytesize).to be < 536
      expect(document.profile.profile_bytes.bytesize).to eq(536)
      expect(document.profile.icc_signature?).to be(true)
    end

    it "reports no profile when the image declares none" do
      expect(parse("pngsuite/basic/non_interlaced/basn0g01.png").profile?).to be(false)
    end

    it "reports the modification time the chunk declares" do
      path = first_fixture_with("tIME")
      time = PngConform::Model.parse(File.binread(path)).time

      expect(time.to_a.map(&:class).uniq).to eq([Integer])
      expect(time.to_time).to be_a(::Time)
    end
  end

  describe "the Exif payload" do
    it "carries the payload bytes without interpreting them" do
      exif = parse("pngsuite/misc/exif/exif2c08.png").exif

      expect(exif.data.bytesize).to eq(978)
      expect(exif.tiff?).to be(true)
    end
  end

  describe "walking the document" do
    it "enumerates the chunks in file order" do
      document = parse("pngsuite/ancillary/text/ct1n0g04.png")

      expect(document.each_chunk.map(&:type).first(2)).to eq(%w[IHDR gAMA])
      expect(document.chunks.select(&:critical?).map(&:type)).to eq(%w[IHDR IDAT IEND])
      expect(document.each_chunk.to_a.size).to eq(document.chunks.size)
    end

    it "finds the chunks of one type in file order" do
      document = parse("pngsuite/ancillary/text/ct1n0g04.png")

      expect(document.chunks_of("tEXt").size).to eq(6)
      expect(document.chunk("IDAT").view.data).to eq(document.image_data)
    end

    it "concatenates the payload of every IDAT chunk" do
      document = parse("idot/iphone-180x181-screenshot.png")

      expect(document.image_data.bytesize)
        .to eq(document.chunks_of("IDAT").sum(&:length))
    end

    it "answers the geometry of an image without a palette" do
      document = parse("pngsuite/basic/non_interlaced/basn0g01.png")

      expect(document.width).to eq(32)
      expect(document.height).to eq(32)
      expect(document.bit_depth).to eq(1)
      expect(document.color_type_name).to eq("grayscale")
      expect(document.palette).to be_nil
    end

    it "reports a static image as not animated" do
      document = parse("pngsuite/basic/non_interlaced/basn0g01.png")

      expect(document.animated?).to be(false)
      expect(document.animation).to be_nil
      expect(document.frames).to eq([])
    end
  end
end
