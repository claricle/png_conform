# frozen_string_literal: true

require_relative "../bindata/png_file"
require_relative "format_dispatch"
require_relative "chunk_framing"
require "stringio"

module PngConform
  module Readers
    # Full-file PNG reader
    #
    # This reader loads the entire PNG file into memory at once, providing
    # fast random access to chunks but using more memory. Suitable for
    # small to medium files or when you need to access chunks non-sequentially.
    #
    # @example Reading an entire PNG file
    #   File.open("image.png", "rb") do |f|
    #     reader = FullLoadReader.new(f)
    #     png = reader.read
    #
    #     puts "Signature valid: #{png.valid_signature?}"
    #     puts "Chunks: #{png.chunk_sequence.join(', ')}"
    #     puts "Structurally valid: #{png.structurally_valid?}"
    #   end
    #
    class FullLoadReader
      attr_reader :io, :png, :total_bytes_read

      # Initialize a new full-load reader
      #
      # @param filepath_or_io [String, IO] File path or IO object to read from
      # @param options [Hash] Options for reading behavior
      # @option options [Boolean] :validate_crc (true) Calculate CRC during reading
      def initialize(filepath_or_io, options = {})
        if filepath_or_io.is_a?(String)
          # File path provided
          @filepath = filepath_or_io
          @io = File.open(filepath_or_io, "rb")
          @owns_io = true
        else
          # IO object provided
          @io = filepath_or_io
          @owns_io = false
        end
        @png = nil
        @total_bytes_read = 0
        @framing_error = nil
        @validate_crc = options.fetch(:validate_crc, true)
      end

      # Read the entire PNG file structure
      #
      # @return [BinData::PngFile] the complete PNG file structure
      def read
        return @png if @png

        rewind_source
        @png = BinData::PngFile.read(bounded_source)

        # Calculate total bytes from chunks
        @total_bytes_read = @png.chunks.sum { |c| 12 + c.data_length }

        @png
      end

      # The first chunk whose declared length exceeds the format limit or the
      # remaining bytes. Chunks before it are still read; nothing is
      # allocated for it.
      #
      # @return [ChunkFraming::Violation, nil]
      def framing_error
        read unless @png
        @framing_error
      end

      # Get PNG signature
      #
      # @return [String] 8-byte PNG signature
      def signature
        read unless @png
        @png.signature.to_s
      end

      # Detected format of the file signature
      #
      # @return [FormatDispatch::Format, nil] nil for an unknown signature
      def format
        FormatDispatch.detect(signature)
      end

      # Iterate over each chunk
      #
      # @yield [chunk] Each chunk in the file
      def each_chunk(&block)
        read unless @png
        @png.chunks.each(&block)
      end

      # Get file size
      #
      # @return [Integer] File size in bytes
      def file_size
        if @filepath
          File.size(@filepath)
        elsif @io.respond_to?(:stat)
          @io.stat.size
        else
          # Use cached total bytes from chunks
          read unless @png
          8 + @total_bytes_read
        end
      end

      # Close the IO if we own it
      def close
        @io.close if @owns_io && @io && !@io.closed?
      end

      # Read file from path and return PNG structure
      #
      # @param path [String] path to PNG file
      # @return [BinData::PngFile] the PNG file structure
      def self.read_file(path)
        File.open(path, "rb") do |f|
          new(f).read
        end
      end

      # Read file from path and yield PNG structure to block
      #
      # @param path [String] path to PNG file
      # @yield [png] The PNG file structure
      # @yieldparam png [BinData::PngFile] the PNG structure
      # @return [Object] result of the block
      def self.open(path)
        File.open(path, "rb") do |f|
          png = new(f).read
          yield png
        end
      end

      private

      # Walk the chunk framing and stop at the first invalid declared length,
      # so BinData only ever sees the well-framed prefix.
      #
      # @return [StringIO] the well-framed prefix
      def bounded_source
        bytes = ChunkFraming.read_bytes(@io, 8)
        terminator = (FormatDispatch.detect(bytes) || FormatDispatch::PNG).terminator
        last_type = nil
        index = 0
        loop do
          frame, @framing_error = ChunkFraming.read_frame(
            @io, offset: bytes.bytesize, chunk_index: index
          )
          break unless frame

          bytes << frame
          last_type = frame.byteslice(4, 4)
          index += 1
        end
        # A short tail after the outer terminator is junk, not a chunk header.
        # Keep reading complete trailing chunks for the existing ordering checks.
        if last_type == terminator && @framing_error&.rule == :truncated_header
          @framing_error = nil
        end
        StringIO.new(bytes)
      end

      def rewind_source
        @io.rewind if @io.respond_to?(:rewind)
      rescue Errno::ESPIPE, IOError
        # Pipes are already positioned at the signature and cannot rewind.
        nil
      end
    end
  end
end
