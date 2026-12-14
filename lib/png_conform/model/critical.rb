# frozen_string_literal: true

module PngConform
  module Model
    Ihdr = Struct.new(:width, :height, :bit_depth, :color_type,
                      :compression_method, :filter_method, :interlace_method,
                      keyword_init: true)

    # IHDR, the image header: geometry, sample depth and color type.
    #
    # The fields are decoded, and #errors reports the field values that the
    # format does not define, which is a query rather than a refusal: a file
    # with an invalid header still parses and still round-trips byte for byte.
    class Ihdr
      include View

      field :width, :uint32
      field :height, :uint32
      field :bit_depth, :uint8
      field :color_type, :uint8
      field :compression_method, :uint8
      field :filter_method, :uint8
      field :interlace_method, :uint8

      # Color type code to the name the format uses for it.
      COLOR_TYPES = {
        0 => "grayscale",
        2 => "truecolor",
        3 => "palette",
        4 => "grayscale+alpha",
        6 => "truecolor+alpha",
      }.freeze

      # Sample depths each color type allows.
      BIT_DEPTHS = {
        0 => [1, 2, 4, 8, 16].freeze,
        2 => [8, 16].freeze,
        3 => [1, 2, 4, 8].freeze,
        4 => [8, 16].freeze,
        6 => [8, 16].freeze,
      }.freeze

      # Samples per pixel, which does not count the palette index of a palette
      # image, because a palette image stores one index per pixel.
      SAMPLES_PER_PIXEL = { 0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4 }.freeze

      # Largest dimension the format defines.
      MAX_DIMENSION = (2**31) - 1

      # Adam7 pass origins and strides, as x, y, x stride, y stride.
      ADAM7_PASSES = [
        [0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4],
        [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]
      ].freeze

      # The color type's name, for example "palette".
      #
      # @return [String]
      def color_type_name
        COLOR_TYPES.fetch(color_type, "unknown")
      end

      def interlaced?
        interlace_method == 1
      end

      # The field values the format does not define.
      #
      # @return [Array<PngConform::Model::FieldError>]
      def errors
        found = []
        found << FieldError.new("width is 0", field: :width) if width.zero?
        found << FieldError.new("height is 0", field: :height) if height.zero?
        if width > MAX_DIMENSION
          found << FieldError.new("width #{width} exceeds #{MAX_DIMENSION}", field: :width)
        end
        if height > MAX_DIMENSION
          found << FieldError.new("height #{height} exceeds #{MAX_DIMENSION}", field: :height)
        end
        unless COLOR_TYPES.key?(color_type)
          found << FieldError.new(
            "color type #{color_type} is not one of 0, 2, 3, 4, 6", field: :color_type
          )
        end
        found.concat(bit_depth_errors)
        unless compression_method.zero?
          found << FieldError.new(
            "compression method #{compression_method} is not 0", field: :compression_method
          )
        end
        unless filter_method.zero?
          found << FieldError.new(
            "filter method #{filter_method} is not 0", field: :filter_method
          )
        end
        unless [0, 1].include?(interlace_method)
          found << FieldError.new(
            "interlace method #{interlace_method} is not 0 or 1", field: :interlace_method
          )
        end
        found
      end

      # Whether the header declares no field value the format does not define.
      #
      # @return [Boolean]
      def valid?
        errors.empty?
      end

      # Byte length of the raw scanline buffer that IDAT inflates to, or nil when
      # the header does not describe a decodable raster.
      #
      # Each scanline carries one filter byte before its packed samples, and an
      # interlaced image carries one scanline set per Adam7 pass. The length
      # mirrors the bound that PngConform::Services::ResultBuilder places on the
      # validator's inflation, so both agree on how large a raster may be.
      #
      # @return [Integer, nil]
      def raw_size
        return unless valid?

        bits_per_pixel = bit_depth * SAMPLES_PER_PIXEL.fetch(color_type)
        passes = interlaced? ? ADAM7_PASSES : [[0, 0, 1, 1]]
        passes.sum do |x, y, x_stride, y_stride|
          columns = (width - x + x_stride - 1) / x_stride
          rows = (height - y + y_stride - 1) / y_stride
          next 0 unless columns.positive? && rows.positive?

          rows * (1 + (((columns * bits_per_pixel) + 7) / 8))
        end
      end

      private

      def bit_depth_errors
        return [] unless COLOR_TYPES.key?(color_type)
        return [] if BIT_DEPTHS.fetch(color_type).include?(bit_depth)

        [FieldError.new(
          "bit depth #{bit_depth} is not one of " \
          "#{BIT_DEPTHS.fetch(color_type).join(', ')} for #{color_type_name}",
          field: :bit_depth,
        )]
      end
    end

    Plte = Struct.new(:colors, keyword_init: true)

    # PLTE, the palette: red, green, blue triplets in palette-index order.
    class Plte
      include View

      field :colors, :rgb8s

      # Number of palette entries.
      #
      # @return [Integer]
      def size
        colors.size
      end
    end

    Trns = Struct.new(:alpha, :samples, :color_type, keyword_init: true)

    # tRNS, the transparency chunk, whose layout depends on the color type.
    #
    # A palette image stores one alpha byte per transparent palette entry in
    # #alpha. A grayscale or truecolor image stores the sample values of the one
    # transparent color in #samples.
    class Trns
      include View

      depends_on_color_type

      # Layout of the chunk for an image of the given color type.
      #
      # @param color_type [Integer, nil] IHDR color type
      # @return [Array<Array(Symbol, Symbol)>]
      def self.layout_for(color_type)
        case color_type
        when 3
          [%i[alpha uint8s]]
        when 0, 2
          [%i[samples uint16s]]
        else
          raise FieldError.new(
            "tRNS is not defined for color type #{color_type.inspect}, which the header must supply",
            field: :color_type,
          )
        end
      end

      # First palette entry the chunk declares fully transparent, or nil when
      # every declared entry is partly opaque.
      #
      # @return [Integer, nil]
      def transparent_index
        alpha&.index(0)
      end
    end

    Idat = Struct.new(:data, keyword_init: true)

    # IDAT, one piece of the image's zlib stream. The stream is the
    # concatenation of every IDAT payload in file order, which
    # PngConform::Model::Document#image_data returns.
    class Idat
      include View

      field :data, :rest
    end

    Iend = Struct.new(nil, keyword_init: true)

    # IEND, the empty chunk that ends the file. Its data section carries no
    # field, so a non-empty section is not decodable.
    class Iend
      include View
    end
  end
end
