# frozen_string_literal: true

module PngConform
  module Model
    Actl = Struct.new(:num_frames, :num_plays, keyword_init: true)

    # acTL, the animation control chunk, which must precede the first frame's
    # control chunk.
    class Actl
      include View

      field :num_frames, :uint32
      field :num_plays, :uint32

      # Whether the animation plays forever, which a play count of zero means.
      #
      # @return [Boolean]
      def infinite_loop?
        num_plays.zero?
      end
    end

    Fctl = Struct.new(:sequence_number, :width, :height, :x_offset, :y_offset,
                      :delay_num, :delay_den, :dispose_op, :blend_op,
                      keyword_init: true)

    # fcTL, the control chunk of one frame of an animation.
    class Fctl
      include View

      field :sequence_number, :uint32
      field :width, :uint32
      field :height, :uint32
      field :x_offset, :uint32
      field :y_offset, :uint32
      field :delay_num, :uint16
      field :delay_den, :uint16
      field :dispose_op, :uint8
      field :blend_op, :uint8

      DISPOSE_OP_NAMES = {
        0 => "none",
        1 => "background",
        2 => "previous",
      }.freeze

      BLEND_OP_NAMES = {
        0 => "source",
        1 => "over",
      }.freeze

      # A delay denominator of zero means the frame is shown for 1/100 second,
      # which the APNG specification defines.
      DEFAULT_DELAY_DENOMINATOR = 100

      # Delay in seconds of a frame with the given delay numerator and
      # denominator.
      #
      # @param delay_num [Integer] delay numerator
      # @param delay_den [Integer] delay denominator
      # @return [Rational]
      def self.delay_seconds(delay_num, delay_den)
        Rational(delay_num, delay_den.zero? ? DEFAULT_DELAY_DENOMINATOR : delay_den)
      end

      # The frame's delay in seconds.
      #
      # @return [Rational]
      def delay_seconds
        self.class.delay_seconds(delay_num, delay_den)
      end
    end

    Fdat = Struct.new(:sequence_number, :data, keyword_init: true)

    # fdAT, one piece of a frame's zlib stream, which follows the frame's
    # sequence number.
    class Fdat
      include View

      field :sequence_number, :uint32
      field :data, :rest
    end

    Frame = Struct.new(:sequence_number, :width, :height, :x_offset, :y_offset,
                       :delay_num, :delay_den, :dispose_op, :blend_op, :data,
                       keyword_init: true)

    # One frame of an animation: the control fields of its fcTL chunk together
    # with the image data that belongs to it.
    #
    # A Frame is not a chunk view. PngConform::Model::Document#frames builds the
    # frames by walking the chunk sequence, which is the only place that knows
    # which fdAT and IDAT payloads belong to which frame.
    class Frame
      # Build a Frame from a decoded fcTL chunk, with no image data yet.
      #
      # @param fctl [PngConform::Model::Fctl]
      # @return [PngConform::Model::Frame]
      def self.from_fctl(fctl)
        new(
          sequence_number: fctl.sequence_number,
          width: fctl.width,
          height: fctl.height,
          x_offset: fctl.x_offset,
          y_offset: fctl.y_offset,
          delay_num: fctl.delay_num,
          delay_den: fctl.delay_den,
          dispose_op: fctl.dispose_op,
          blend_op: fctl.blend_op,
          data: "".b,
        )
      end

      # Append a piece of the frame's image data.
      #
      # @param bytes [String] an fdAT or IDAT payload
      # @return [String] the frame's image data so far
      def append_data(bytes)
        self.data = data + bytes.to_s.b
      end

      # The frame's delay in seconds.
      #
      # @return [Rational]
      def delay_seconds
        Fctl.delay_seconds(delay_num, delay_den)
      end

      # The name of the frame's dispose operation.
      #
      # @return [String]
      def dispose_op_name
        Fctl::DISPOSE_OP_NAMES.fetch(dispose_op, "unknown")
      end

      # The name of the frame's blend operation.
      #
      # @return [String]
      def blend_op_name
        Fctl::BLEND_OP_NAMES.fetch(blend_op, "unknown")
      end
    end
  end
end
