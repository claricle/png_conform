# frozen_string_literal: true

module PngConform
  module Model
    Gama = Struct.new(:gamma, keyword_init: true)

    # gAMA, the file's gamma, stored multiplied by GAMMA_SCALE.
    class Gama
      include View

      field :gamma, :uint32

      # The factor the chunk stores gamma multiplied by.
      GAMMA_SCALE = 100_000

      # The gamma the chunk declares, as a Float.
      #
      # @return [Float]
      def to_f
        gamma / GAMMA_SCALE.to_f
      end
    end

    Chrm = Struct.new(:white_x, :white_y, :red_x, :red_y, :green_x, :green_y, :blue_x, :blue_y, keyword_init: true)

    # cHRM, the chromaticity primaries and white point, stored multiplied by
    # CHRM_SCALE.
    class Chrm
      include View

      field :white_x, :uint32
      field :white_y, :uint32
      field :red_x, :uint32
      field :red_y, :uint32
      field :green_x, :uint32
      field :green_y, :uint32
      field :blue_x, :uint32
      field :blue_y, :uint32

      # The factor the chunk stores each coordinate multiplied by.
      CHRM_SCALE = 100_000

      # One coordinate as a Float.
      #
      # @param name [Symbol] a member of this view
      # @return [Float]
      def coordinate(name)
        public_send(name) / CHRM_SCALE.to_f
      end
    end

    Srgb = Struct.new(:rendering_intent, keyword_init: true)

    # sRGB, the rendering intent the image was rendered for.
    class Srgb
      include View

      field :rendering_intent, :uint8

      RENDERING_INTENTS = {
        0 => "perceptual",
        1 => "relative colorimetric",
        2 => "saturation",
        3 => "absolute colorimetric",
      }.freeze

      # The rendering intent's name.
      #
      # @return [String]
      def rendering_intent_name
        RENDERING_INTENTS.fetch(rendering_intent, "unknown")
      end
    end

    Iccp = Struct.new(:profile_name, :compression_method, :compressed_profile, keyword_init: true)

    # iCCP, an embedded ICC profile: its name and its deflate-compressed bytes.
    class Iccp
      include View

      field :profile_name, :cstring
      field :compression_method, :uint8
      field :compressed_profile, :rest

      # The first four bytes of every ICC profile.
      PROFILE_SIGNATURE = "acsp".b.freeze

      # The profile's bytes, inflated.
      #
      # @return [String] binary profile bytes
      # @raise [PngConform::Model::FieldError] when the chunk names a method the format does not define
      # @raise [PngConform::Model::InflateError] when the compressed profile is not zlib data
      def profile_bytes
        Model.require_deflate("iCCP", compression_method)
        Model.inflate_ancillary(compressed_profile)
      end

      # Whether the inflated profile carries the ICC profile signature.
      #
      # @return [Boolean]
      def icc_signature?
        profile_bytes.byteslice(36, 4) == PROFILE_SIGNATURE
      end
    end

    Bkgd = Struct.new(:palette_index, :gray, :red, :green, :blue, :color_type, keyword_init: true)

    # bKGD, the suggested background color, whose layout depends on the color
    # type: a palette index, a gray sample, or red, green and blue samples.
    class Bkgd
      include View

      depends_on_color_type

      def self.layout_for(color_type)
        case color_type
        when 3
          [%i[palette_index uint8]]
        when 0, 4
          [%i[gray uint16]]
        when 2, 6
          [%i[red uint16], %i[green uint16], %i[blue uint16]]
        else
          raise FieldError.new(
            "bKGD is not defined for color type #{color_type.inspect}, which the header must supply",
            field: :color_type,
          )
        end
      end
    end

    Sbit = Struct.new(:gray, :red, :green, :blue, :alpha, :color_type, keyword_init: true)

    # sBIT, the significant bits of the original samples, whose layout depends on
    # the color type.
    class Sbit
      include View

      depends_on_color_type

      def self.layout_for(color_type)
        case color_type
        when 0
          [%i[gray uint8]]
        when 2, 3
          [%i[red uint8], %i[green uint8], %i[blue uint8]]
        when 4
          [%i[gray uint8], %i[alpha uint8]]
        when 6
          [%i[red uint8], %i[green uint8], %i[blue uint8], %i[alpha uint8]]
        else
          raise FieldError.new(
            "sBIT is not defined for color type #{color_type.inspect}, which the header must supply",
            field: :color_type,
          )
        end
      end
    end

    Hist = Struct.new(:frequencies, keyword_init: true)

    # hIST, the number of pixels that use each palette entry.
    class Hist
      include View

      field :frequencies, :uint16s
    end
  end
end
