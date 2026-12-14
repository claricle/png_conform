# frozen_string_literal: true

module PngConform
  module Model
    Chunk = Struct.new(:type, :data, :crc, :offset, keyword_init: true)
    # One chunk of a PNG file: its four-byte type, its data bytes, the CRC the
    # file stored for it and the byte offset the chunk starts at.
    #
    # A Chunk is complete even when the model does not decode its data section,
    # which is what keeps an unknown or unmodeled chunk in the file: it is
    # carried as type, data, CRC and offset and written back unchanged.
    #
    # @example Reading a chunk's typed view
    #   chunk = document.chunk("IHDR")
    #   chunk.type           # => "IHDR"
    #   chunk.length         # => 13
    #   chunk.crc_valid?     # => true
    #   chunk.view.width     # => 32
    class Chunk
      # Build a Chunk from a chunk the reader produced.
      #
      # @param read [BinData::ChunkStructure] a chunk read by the validator's reader
      # @return [PngConform::Model::Chunk]
      def self.from_reader_chunk(read)
        new(type: read.type.to_s.b, data: read.data.to_s.b, crc: read.crc,
            offset: read.abs_offset)
      end

      # Length of the data section, which the written chunk declares.
      #
      # @return [Integer]
      def length
        data.bytesize
      end

      # CRC-32 of the chunk's type and data, computed by the gem's CRC implementation.
      #
      # @return [Integer]
      def computed_crc
        Readers::ChunkFraming.crc32(type, data)
      end

      # Whether the CRC the file stored equals the computed CRC.
      #
      # @return [Boolean]
      def crc_valid?
        crc == computed_crc
      end

      # The typed view of the chunk's data section, or nil when the model keeps
      # this chunk opaque.
      #
      # @param color_type [Integer, nil] IHDR color type, which tRNS, bKGD and
      #   sBIT need because their layout depends on it
      # @return [PngConform::Model::View, nil]
      # @raise [PngConform::Model::FieldError] when the data does not carry the view's layout
      def view(color_type: nil)
        view_class = Model.view_class_for(type)
        return nil unless view_class

        view_class.from_bytes(data, color_type: color_type)
      end

      # Whether the model decodes this chunk's data section.
      #
      # @return [Boolean]
      def opaque?
        Model.view_class_for(type).nil?
      end

      # Whether the chunk is critical, which the first type byte's bit 5 says.
      #
      # @return [Boolean]
      def critical?
        type.bytes.first.to_i.nobits?(0x20)
      end

      # Whether the chunk is ancillary, which means it is not critical.
      #
      # @return [Boolean]
      def ancillary?
        !critical?
      end

      # Whether the chunk may be copied into another image unchanged, which the
      # fourth type byte's bit 5 says.
      #
      # @return [Boolean]
      def safe_to_copy?
        type.bytes[3].to_i.anybits?(0x20)
      end

      # The chunk's bytes: length, type, data and the computed CRC.
      #
      # The CRC is computed from the type and data the chunk holds now, so a
      # chunk whose data was edited is written with the CRC that matches it.
      #
      # @return [String] binary chunk bytes
      # @raise [PngConform::Model::FieldError] when the type is not four bytes
      def to_bytes
        raise FieldError.new("chunk type #{type.inspect} is not four bytes", field: :type) unless type.bytesize == 4

        [data.bytesize].pack("N") + type + data + [computed_crc].pack("N")
      end
    end
  end
end
