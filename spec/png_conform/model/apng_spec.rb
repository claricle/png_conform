# frozen_string_literal: true

require_relative "../../support/format_file_builder"

RSpec.describe "PngConform::Model APNG frame model" do
  let(:builder) { PngConform::Spec::FormatFileBuilder }
  let(:default_image) { builder.idat }
  let(:frame_data) { Zlib::Deflate.deflate("\x00\x01".b) }
  let(:bytes) do
    builder.png(
      builder.ihdr,
      builder.chunk("acTL", [2, 0].pack("NN")),
      fctl(0, delay_num: 1, delay_den: 0),
      default_image,
      fctl(1, dispose_op: 2, blend_op: 1),
      fdat(2, frame_data),
      builder.iend,
    )
  end

  def fctl(sequence, width: 1, height: 1, delay_num: 1, delay_den: 10,
           dispose_op: 1, blend_op: 0)
    builder.chunk(
      "fcTL",
      [sequence, width, height, 0, 0].pack("N5") + [delay_num, delay_den].pack("n2") +
        [dispose_op, blend_op].pack("C2"),
    )
  end

  def fdat(sequence, payload)
    builder.chunk("fdAT", [sequence].pack("N") + payload)
  end

  it "round-trips an animated file byte for byte" do
    expect(PngConform::Model.parse(bytes).to_bytes).to eq(bytes)
  end

  it "decodes the animation control chunk" do
    animation = PngConform::Model.parse(bytes).animation

    expect(animation.num_frames).to eq(2)
    expect(animation.num_plays).to eq(0)
    expect(animation.infinite_loop?).to be(true)
  end

  it "reports the image as animated" do
    expect(PngConform::Model.parse(bytes).animated?).to be(true)
  end

  it "builds one frame per fcTL chunk, in sequence order" do
    frames = PngConform::Model.parse(bytes).frames

    expect(frames.map(&:sequence_number)).to eq([0, 1])
    expect(frames.map(&:width)).to eq([1, 1])
    expect(frames.map(&:dispose_op_name)).to eq(%w[background previous])
    expect(frames.map(&:blend_op_name)).to eq(%w[source over])
  end

  it "gives the default image's data to the frame whose control chunk precedes IDAT" do
    frames = PngConform::Model.parse(bytes).frames
    idat_payload = default_image.byteslice(8, default_image.bytesize - 12)

    expect(frames.first.data).to eq(idat_payload)
    expect(frames.last.data).to eq(frame_data)
  end

  it "joins the fdAT payloads of one frame" do
    two_pieces = builder.png(
      builder.ihdr,
      builder.chunk("acTL", [1, 3].pack("NN")),
      builder.idat,
      fctl(0),
      fdat(1, "\xAA".b),
      fdat(2, "\xBB".b),
      builder.iend,
    )

    expect(PngConform::Model.parse(two_pieces).frames.last.data).to eq("\xAA\xBB".b)
    expect(PngConform::Model.parse(two_pieces).animation.infinite_loop?).to be(false)
  end

  it "reads a frame delay with the default denominator" do
    document = PngConform::Model.parse(bytes)

    expect(document.frames.first.delay_seconds).to eq(Rational(1, 100))
    expect(document.frames.map { |frame| frame.delay_seconds.to_f })
      .to eq([0.01, 0.1])
  end

  it "decodes a frame control chunk into the bytes it was decoded from" do
    chunk = PngConform::Model.parse(bytes).chunk("fcTL")

    expect(chunk.length).to eq(26)
    expect(chunk.view.to_bytes).to eq(chunk.data)
  end

  it "refuses a frame control chunk that is not 26 bytes" do
    short = builder.png(builder.ihdr, builder.chunk("acTL", [1, 0].pack("NN")),
                        builder.chunk("fcTL", "\x00".b * 20), builder.idat, builder.iend)

    expect { PngConform::Model.parse(short).frames }
      .to raise_error(PngConform::Model::FieldError, /delay_num/) do |error|
        expect(error.field).to eq(:delay_num)
      end
  end
end
