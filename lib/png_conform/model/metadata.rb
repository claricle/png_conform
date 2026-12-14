# frozen_string_literal: true

module PngConform
  module Model
    Phys = Struct.new(:pixels_per_unit_x, :pixels_per_unit_y, :unit, keyword_init: true)

    # pHYs, the intended physical size of a pixel, which is pixels per unit on
    # each axis together with the unit.
    class Phys
      include View

      field :pixels_per_unit_x, :uint32
      field :pixels_per_unit_y, :uint32
      field :unit, :uint8

      UNIT_UNKNOWN = 0
      UNIT_METER = 1

      # Inches in a meter, which converts pixels per meter to dots per inch.
      INCHES_PER_METER = 0.0254

      def known_unit?
        unit == UNIT_METER
      end

      # Dots per inch on the x axis, rounded as the gem's resolution analysis
      # rounds it, or nil when the unit is unknown or the axis is zero.
      #
      # @return [Integer, nil]
      def dpi_x
        dpi_of(pixels_per_unit_x)
      end

      # Dots per inch on the y axis, or nil when the unit is unknown or the axis
      # is zero.
      #
      # @return [Integer, nil]
      def dpi_y
        dpi_of(pixels_per_unit_y)
      end

      # Ratio of the x axis to the y axis, or nil when either axis is zero. A
      # ratio other than 1.0 means the pixels are not square.
      #
      # @return [Float, nil]
      def aspect_ratio
        return unless pixels_per_unit_x.positive? && pixels_per_unit_y.positive?

        pixels_per_unit_x.to_f / pixels_per_unit_y
      end

      private

      def dpi_of(pixels_per_unit)
        return unless known_unit? && pixels_per_unit.positive?

        (pixels_per_unit * INCHES_PER_METER).round
      end
    end

    Time = Struct.new(:year, :month, :day, :hour, :minute, :second, keyword_init: true)

    # tIME, the last modification time of the image.
    class Time
      include View

      field :year, :uint16
      field :month, :uint8
      field :day, :uint8
      field :hour, :uint8
      field :minute, :uint8
      field :second, :uint8

      # The time as a UTC Time, or nil when a field is outside the range the
      # calendar defines, which the validator reports as a non-conformance.
      #
      # @return [Time, nil]
      def to_time
        ::Time.utc(year, month, day, hour, minute, second)
      rescue ArgumentError
        nil
      end
    end

    Exif = Struct.new(:data, keyword_init: true)

    # eXIf, the Exif payload of the image.
    #
    # The payload is a TIFF structure that this version of the model carries
    # without interpreting: #data is the chunk's byte sequence, kept exactly as
    # the file stored it, which preserves the payload through a round trip.
    class Exif
      include View

      field :data, :rest

      # The byte-order mark that starts a TIFF header, in either byte order.
      TIFF_MARKS = ["II*\x00".b, "MM\x00*".b].freeze

      # Whether the payload starts with a TIFF header.
      #
      # @return [Boolean]
      def tiff?
        TIFF_MARKS.any? { |mark| data&.start_with?(mark) }
      end
    end
  end
end
