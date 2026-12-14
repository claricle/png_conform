# frozen_string_literal: true

require "stringio"
require "zlib"

module PngConform
  # The raster input model: a typed, walkable representation of a PNG file
  # that reads a file's bytes and writes the same bytes back.
  #
  # The validator answers the question "does this file conform?". The model
  # answers the question "what is in this file?", so that raster content can be
  # parsed, inspected, placed and re-emitted instead of only validated.
  #
  # A parsed file is a Document of Chunks in file order. Every chunk is kept,
  # including chunks the model does not decode, so Document#to_bytes returns the
  # bytes that were parsed. Chunks whose data section has a known layout are
  # decoded on demand into a typed view (see VIEWS); every other chunk stays
  # opaque, which means it is present with its type, data, CRC and offset and is
  # never interpreted.
  #
  # The model reads chunks with the validator's reader and verifies chunk CRCs
  # with the validator's CRC implementation, so the two never disagree about
  # framing or checksums. The model is stricter than the validator in one
  # respect: a file that the validator reports as non-conforming because of a
  # bad CRC, a cut-off chunk or trailing junk raises a Model::Error instead of
  # producing a Document.
  #
  # @example Reading a file and writing it back unchanged
  #   document = PngConform::Model.parse(File.binread("image.png"))
  #   document.width                       # => 32
  #   document.physical_dimensions.dpi_x   # => 72
  #   document.to_bytes                    # => the bytes that were parsed
  module Model
    # The one compression method the text and profile chunks define, which is
    # zlib deflate.
    DEFLATE_METHOD = 0

    # Every error the model raises. All of them are also PngConform::ParseError,
    # so a consumer that already rescues the gem's parse failures keeps working.
    class Error < PngConform::ParseError
      CODE = :model_error

      # Machine-readable identity of the failure, for example
      # :unsupported_container or :crc_mismatch.
      #
      # @return [Symbol]
      def code
        self.class::CODE
      end
    end

    # The bytes do not carry a PNG, MNG or JNG signature.
    class InvalidSignatureError < Error
      CODE = :invalid_signature

      attr_reader :signature

      def initialize(signature)
        @signature = signature
        super("not a PNG file: signature is #{Signature.describe(signature)}")
      end
    end

    # The bytes carry a container the model does not cover.
    #
    # MNG and JNG files validate through PngConform's validator, but their
    # container structure differs from PNG's, so the model refuses them instead
    # of misreading a multiple-image stream as a single image.
    class UnsupportedContainerError < Error
      CODE = :unsupported_container

      attr_reader :container

      def initialize(format)
        @container = format.key
        super("#{format.name} is not modeled: the input model covers PNG only")
      end
    end

    # A chunk's declared extent does not fit in the bytes that follow it.
    class TruncatedError < Error
      CODE = :truncated

      attr_reader :rule, :byte_offset, :chunk_index, :declared_length

      def initialize(violation)
        @rule = violation.rule
        @byte_offset = violation.offset
        @chunk_index = violation.chunk_index
        @declared_length = violation.declared_length
        super("truncated file: #{violation.rule} at byte offset #{violation.offset} " \
              "in chunk #{violation.chunk_index}")
      end
    end

    # The chunk stream ends without an IEND chunk.
    class MissingTerminatorError < Error
      CODE = :missing_terminator

      def initialize
        super("truncated file: the chunk stream ends without IEND")
      end
    end

    # Bytes follow IEND, which the model has no field to carry.
    class TrailingDataError < Error
      CODE = :trailing_data

      attr_reader :byte_offset, :byte_count

      def initialize(byte_offset:, byte_count:)
        @byte_offset = byte_offset
        @byte_count = byte_count
        super("#{byte_count} byte(s) follow IEND at byte offset #{byte_offset}")
      end
    end

    # A chunk's stored CRC differs from the CRC computed over its type and data.
    class CrcMismatchError < Error
      CODE = :crc_mismatch

      attr_reader :chunk_type, :byte_offset, :stored_crc, :computed_crc

      def initialize(chunk_type:, byte_offset:, stored_crc:, computed_crc:)
        @chunk_type = chunk_type
        @byte_offset = byte_offset
        @stored_crc = stored_crc
        @computed_crc = computed_crc
        super("CRC error in #{chunk_type} chunk at byte offset #{byte_offset} " \
              "(stored #{format('0x%08x', stored_crc)}, " \
              "computed #{format('0x%08x', computed_crc)})")
      end
    end

    # A chunk's data section cannot be decoded as its typed view, or a typed
    # field carries a value the format does not define.
    class FieldError < Error
      CODE = :invalid_field

      attr_reader :field

      # @param message [String] what is wrong with the field
      # @param field [Symbol, nil] the field name, when the failure belongs to one field
      def initialize(message, field: nil)
        @field = field
        super(message.to_s)
      end
    end

    # Compressed data could not be inflated within its limit.
    class InflateError < Error
      CODE = :inflate_failed
    end

    # Renders a signature for an error message without assuming its length.
    module Signature
      module_function

      def describe(signature)
        return "(none)" unless signature.is_a?(::String) && !signature.empty?

        hex = signature.bytes.map { |byte| format("%02X", byte) }.join(" ")
        "#{signature.bytesize} byte(s) #{hex}"
      end
    end

    # Chunk types that decode into a typed view, mapped to the view class name.
    #
    # The map names constants instead of classes so that a view is loaded when a
    # chunk of that type is first decoded.
    VIEWS = {
      "IHDR" => :Ihdr,
      "PLTE" => :Plte,
      "tRNS" => :Trns,
      "IDAT" => :Idat,
      "IEND" => :Iend,
      "tEXt" => :Text,
      "zTXt" => :Ztxt,
      "iTXt" => :Itxt,
      "pHYs" => :Phys,
      "iCCP" => :Iccp,
      "gAMA" => :Gama,
      "cHRM" => :Chrm,
      "sRGB" => :Srgb,
      "bKGD" => :Bkgd,
      "sBIT" => :Sbit,
      "hIST" => :Hist,
      "tIME" => :Time,
      "eXIf" => :Exif,
      "acTL" => :Actl,
      "fcTL" => :Fctl,
      "fdAT" => :Fdat,
    }.freeze

    autoload :View, "png_conform/model/view"
    autoload :Chunk, "png_conform/model/chunk"
    autoload :Document, "png_conform/model/document"
    autoload :Frame, "png_conform/model/apng"

    autoload :Ihdr, "png_conform/model/critical"
    autoload :Plte, "png_conform/model/critical"
    autoload :Trns, "png_conform/model/critical"
    autoload :Idat, "png_conform/model/critical"
    autoload :Iend, "png_conform/model/critical"

    autoload :Text, "png_conform/model/text"
    autoload :Ztxt, "png_conform/model/text"
    autoload :Itxt, "png_conform/model/text"

    autoload :Gama, "png_conform/model/color"
    autoload :Chrm, "png_conform/model/color"
    autoload :Srgb, "png_conform/model/color"
    autoload :Iccp, "png_conform/model/color"
    autoload :Bkgd, "png_conform/model/color"
    autoload :Sbit, "png_conform/model/color"
    autoload :Hist, "png_conform/model/color"

    autoload :Phys, "png_conform/model/metadata"
    autoload :Time, "png_conform/model/metadata"
    autoload :Exif, "png_conform/model/metadata"

    autoload :Actl, "png_conform/model/apng"
    autoload :Fctl, "png_conform/model/apng"
    autoload :Fdat, "png_conform/model/apng"

    module_function

    # The typed view class for a chunk type, or nil when the chunk stays opaque.
    #
    # @param type [String] four-byte chunk type
    # @return [Class, nil]
    def view_class_for(type)
      view_name = VIEWS[type]
      const_get(view_name) if view_name
    end

    # The chunk types the model decodes into typed views.
    #
    # @return [Array<String>]
    def typed_chunk_types
      VIEWS.keys
    end

    # Read a PNG file into a Document.
    #
    # @param bytes [String, IO] the file's bytes, or a readable IO
    # @return [PngConform::Model::Document]
    # @raise [Model::InvalidSignatureError] when the signature is not a PNG, MNG or JNG signature
    # @raise [Model::UnsupportedContainerError] when the signature is MNG or JNG
    # @raise [Model::TruncatedError] when a chunk's declared extent exceeds the bytes that follow it
    # @raise [Model::MissingTerminatorError] when the stream ends without IEND
    # @raise [Model::TrailingDataError] when bytes follow IEND
    # @raise [Model::CrcMismatchError] when a chunk's stored CRC differs from the computed CRC
    def parse(bytes)
      Document.parse(bytes)
    end

    # Inflate a compressed payload with the gem's bounded inflater, which never
    # retains output beyond +limit+.
    #
    # @param data [String] zlib stream
    # @param limit [Integer] most output bytes to retain
    # @return [String] binary output
    # @raise [Model::InflateError] when the stream is not zlib data or exceeds +limit+
    def inflate(data, limit:)
      Services::BoundedInflate.inflate(data, limit: limit)
    rescue Services::BoundedInflate::LimitExceeded, ::Zlib::Error => e
      raise InflateError, "cannot inflate compressed data: #{e.message}"
    end

    # Inflate a compressed text or profile payload, bounded by the gem's
    # ancillary-chunk policy.
    #
    # @param data [String] zlib stream
    # @return [String] binary output
    # @raise [Model::InflateError] when the stream is not zlib data or exceeds the policy
    def inflate_ancillary(data)
      inflate(data, limit: Services::BoundedInflate::ANCILLARY_LIMIT)
    end

    # Verify that a compressed chunk names the one compression method the format
    # defines, which is deflate.
    #
    # @param chunk [String] chunk type, for the error message
    # @param method_value [Integer] the chunk's compression method field
    # @raise [Model::FieldError] when the method is not deflate
    def require_deflate(chunk, method_value)
      return if method_value == DEFLATE_METHOD

      raise FieldError.new(
        "#{chunk} compression method #{method_value.inspect} is not #{DEFLATE_METHOD}",
        field: :compression_method,
      )
    end
  end
end
