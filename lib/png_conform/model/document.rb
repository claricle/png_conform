# frozen_string_literal: true

module PngConform
  module Model
    Document = Struct.new(:signature, :chunks, keyword_init: true)

    # A parsed PNG file: its signature and its chunks in file order.
    #
    # Document is the entry point of the input model. It reads a file with the
    # validator's reader, verifies every chunk CRC while reading, and keeps every
    # chunk, so Document#to_bytes returns the bytes that were parsed.
    #
    # The inspection methods answer the questions a consumer of a raster asks:
    # the image's geometry and color type, its palette and transparency, its
    # physical resolution, its textual metadata and its embedded profile.
    #
    # @example Reading, inspecting and re-emitting a file
    #   document = PngConform::Model.parse(File.binread("image.png"))
    #   document.width                    # => 32
    #   document.palette&.colors         # => [[255, 0, 0], ...]
    #   document.dpi                      # => 72
    #   document.to_bytes == File.binread("image.png")  # => true
    class Document
      # The chunk the file must end with.
      TERMINATOR = "IEND"

      # Read a PNG file into a Document.
      #
      # @param bytes [String, IO] the file's bytes, or a readable IO
      # @return [PngConform::Model::Document]
      # @raise [PngConform::Model::InvalidSignatureError] when the signature is not a PNG, MNG or JNG signature
      # @raise [PngConform::Model::UnsupportedContainerError] when the signature is MNG or JNG
      # @raise [PngConform::Model::CrcMismatchError] when a chunk's stored CRC differs from the computed CRC
      # @raise [PngConform::Model::TruncatedError] when a chunk's declared extent exceeds the bytes that follow it
      # @raise [PngConform::Model::MissingTerminatorError] when the stream ends without IEND
      # @raise [PngConform::Model::TrailingDataError] when bytes follow IEND
      def self.parse(bytes)
        source = bytes.is_a?(::String) ? StringIO.new(bytes.b) : bytes
        reader = Readers::StreamingReader.new(source)
        reader.read_signature
        format = reader.format
        raise InvalidSignatureError.new(reader.signature) unless format
        raise UnsupportedContainerError.new(format) unless format.key == :png

        parsed = []
        reader.each_chunk do |read|
          chunk = Chunk.from_reader_chunk(read)
          verify_crc(chunk)
          parsed << chunk
        end
        raise TruncatedError.new(reader.framing_error) if reader.framing_error
        raise MissingTerminatorError unless parsed.last&.type == TERMINATOR

        verify_no_trailing_data(reader, source)
        new(signature: format.signature, chunks: parsed)
      end

      # Verify that the CRC the file stored matches the chunk's type and data.
      #
      # @param chunk [PngConform::Model::Chunk]
      # @raise [PngConform::Model::CrcMismatchError]
      def self.verify_crc(chunk)
        return if chunk.crc_valid?

        raise CrcMismatchError.new(
          chunk_type: chunk.type, byte_offset: chunk.offset,
          stored_crc: chunk.crc, computed_crc: chunk.computed_crc
        )
      end

      # Verify that the stream ends with IEND and not with trailing bytes.
      #
      # @param reader [PngConform::Readers::StreamingReader]
      # @param source [IO] the source the reader reads
      # @raise [PngConform::Model::TrailingDataError]
      def self.verify_no_trailing_data(reader, source)
        total = Readers::ChunkFraming.size_of(source)
        return unless total && reader.position < total

        raise TrailingDataError.new(
          byte_offset: reader.position, byte_count: total - reader.position,
        )
      end

      # The file's bytes: signature followed by every chunk in order.
      #
      # @return [String] binary file bytes
      def to_bytes
        signature.to_s.b + chunks.map(&:to_bytes).join
      end

      # Yield each chunk in file order, which makes a Document enumerable.
      #
      # @yield [chunk] each chunk of the file
      # @yieldparam chunk [PngConform::Model::Chunk]
      # @return [Enumerator] when no block is given
      def each_chunk(&block)
        return enum_for(:each_chunk) unless block

        chunks.each(&block)
        self
      end
      alias each each_chunk

      # The first chunk of a type.
      #
      # @param type [String] four-byte chunk type
      # @return [PngConform::Model::Chunk, nil]
      def chunk(type)
        chunks.find { |candidate| candidate.type == type }
      end

      # Every chunk of the given types, in file order.
      #
      # @param types [Array<String>] four-byte chunk types
      # @return [Array<PngConform::Model::Chunk>]
      def chunks_of(*types)
        chunks.select { |candidate| types.include?(candidate.type) }
      end

      # The chunk types present, in file order and without repetition.
      #
      # @return [Array<String>]
      def chunk_types
        chunks.map(&:type).uniq
      end

      # The image header, or nil when the file has no IHDR chunk.
      #
      # @return [PngConform::Model::Ihdr, nil]
      def ihdr
        chunk("IHDR")&.view
      end

      def width
        ihdr&.width
      end

      def height
        ihdr&.height
      end

      def bit_depth
        ihdr&.bit_depth
      end

      def color_type
        ihdr&.color_type
      end

      # The color type's name, for example "palette".
      #
      # @return [String, nil]
      def color_type_name
        ihdr&.color_type_name
      end

      def interlaced?
        ihdr&.interlaced? || false
      end

      # The palette, or nil when the image is not a palette image.
      #
      # @return [PngConform::Model::Plte, nil]
      def palette
        chunk("PLTE")&.view
      end

      # The transparency chunk, or nil when the image declares none.
      #
      # @return [PngConform::Model::Trns, nil]
      # @raise [PngConform::Model::FieldError] when the file has no IHDR color type to read tRNS with
      def transparency
        chunk("tRNS")&.view(color_type: color_type)
      end

      # The suggested background color, or nil when the image declares none.
      #
      # @return [PngConform::Model::Bkgd, nil]
      def background
        chunk("bKGD")&.view(color_type: color_type)
      end

      # The significant bits of the original samples, or nil when the image declares none.
      #
      # @return [PngConform::Model::Sbit, nil]
      def significant_bits
        chunk("sBIT")&.view(color_type: color_type)
      end

      # The physical pixel dimensions, or nil when the image declares none.
      #
      # @return [PngConform::Model::Phys, nil]
      def physical_dimensions
        chunk("pHYs")&.view
      end

      # Dots per inch on the x axis, or nil when the image declares no resolution
      # in a known unit.
      #
      # @return [Integer, nil]
      def dpi
        physical_dimensions&.dpi_x
      end

      # The file's gamma, or nil when the image declares none.
      #
      # @return [PngConform::Model::Gama, nil]
      def gamma
        chunk("gAMA")&.view
      end

      # The chromaticity primaries and white point, or nil when the image declares none.
      #
      # @return [PngConform::Model::Chrm, nil]
      def chromaticity
        chunk("cHRM")&.view
      end

      # The sRGB rendering intent chunk, or nil when the image declares none.
      #
      # @return [PngConform::Model::Srgb, nil]
      def srgb
        chunk("sRGB")&.view
      end

      # The embedded ICC profile, or nil when the image declares none.
      #
      # @return [PngConform::Model::Iccp, nil]
      def profile
        chunk("iCCP")&.view
      end

      # Whether the image carries an embedded ICC profile.
      #
      # @return [Boolean]
      def profile?
        !profile.nil?
      end

      # The palette histogram, or nil when the image declares none.
      #
      # @return [PngConform::Model::Hist, nil]
      def histogram
        chunk("hIST")&.view
      end

      # The last modification time, or nil when the image declares none.
      #
      # @return [PngConform::Model::Time, nil]
      def time
        chunk("tIME")&.view
      end

      # The Exif payload, or nil when the image declares none.
      #
      # @return [PngConform::Model::Exif, nil]
      def exif
        chunk("eXIf")&.view
      end

      # The textual metadata, in file order, as tEXt, zTXt and iTXt views. Each
      # of the three exposes +keyword+ and +text+, where +text+ is decompressed
      # when the chunk stored it compressed.
      #
      # @return [Array<PngConform::Model::View>]
      def text_metadata
        chunks_of("tEXt", "zTXt", "iTXt").map(&:view)
      end

      # The animation control chunk, or nil when the image is not animated.
      #
      # @return [PngConform::Model::Actl, nil]
      def animation
        chunk("acTL")&.view
      end

      def animated?
        !animation.nil?
      end

      # The frames of an animated image, in sequence order, each carrying the
      # control fields of its fcTL chunk and the image data that belongs to it.
      #
      # The first frame is the default image when its fcTL chunk precedes the
      # first IDAT chunk, which the Animation Control chunk in the APNG
      # specification requires for that case; its data is then the IDAT stream.
      #
      # @return [Array<PngConform::Model::Frame>] empty when the image is not animated
      def frames
        return [] unless animation

        current = nil
        list = []
        chunks.each do |candidate|
          case candidate.type
          when "fcTL"
            current = Frame.from_fctl(candidate.view)
            list << current
          when "fdAT"
            current&.append_data(candidate.view.data)
          when "IDAT"
            current&.append_data(candidate.data)
          end
        end
        list
      end

      # The concatenated payload of every IDAT chunk, which is the zlib stream
      # that inflates to the image's scanlines.
      #
      # @return [String] binary bytes, empty when the file has no IDAT chunk
      def image_data
        chunks_of("IDAT").map(&:data).join
      end

      # Inflate the IDAT stream into the raw scanline buffer, which still carries
      # the per-scanline filter byte of each row.
      #
      # The output is bounded by the byte length that IHDR implies, so a
      # corrupted stream cannot retain more than the image can hold. Interlaced
      # images inflate to the seven Adam7 passes in pass order; the passes are
      # not reassembled into display order, and no scanline is unfiltered, in
      # this version of the model.
      #
      # @param limit [Integer, nil] most output bytes to retain, IHDR's implied
      #   length when nil
      # @return [String] binary scanline bytes
      # @raise [PngConform::Model::FieldError] when IHDR does not describe a decodable raster
      # @raise [PngConform::Model::InflateError] when the stream is not zlib data or exceeds the limit
      def decompressed_image_data(limit: nil)
        raw_size = ihdr&.raw_size
        unless raw_size
          raise FieldError.new(
            "IHDR does not describe a decodable raster, so IDAT cannot be bounded", field: :ihdr
          )
        end

        Model.inflate(image_data, limit: limit || raw_size)
      end
    end
  end
end
