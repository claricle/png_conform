# frozen_string_literal: true

require "zlib"

module PngConform
  module Readers
    # Bounds a chunk's declared length before any reader allocates for it.
    #
    # A corrupted length field (for example a CR-LF converted to LF shifting
    # the framing) can declare gigabytes of data. Handing that to BinData
    # makes the failure depend on the host (Errno::EINVAL on macOS, other
    # errors or a huge allocation elsewhere). The check works on the 8-byte
    # header and the file size when known. Unknown-size input is consumed
    # in bounded reads, so a short stream never allocates its declared length.
    module ChunkFraming
      # ISO/IEC 15948 section 5.3: a chunk length is 0 to 2^31-1.
      MAX_LENGTH = (2**31) - 1
      HEADER_BYTES = 8
      CRC_BYTES = 4

      # A chunk whose declared extent is not valid.
      #
      # rule is :truncated_header, :exceeds_limit (above MAX_LENGTH), or :exceeds_data
      # (data and CRC do not fit in the bytes that follow the chunk header).
      Violation = Struct.new(:rule, :offset, :chunk_index, :declared_length,
                             :available, keyword_init: true)

      module_function

      # CRC-32 of a chunk's type and data fields, which is what the PNG chunk
      # CRC covers (ISO/IEC 15948 section 5.5).
      #
      # This is the single implementation of the chunk CRC: the validator's
      # BinData chunk record and the input model both call it, so a chunk can
      # never be written with a CRC that the validator would reject.
      #
      # @param type [String] four-byte chunk type
      # @param data [String] chunk data bytes
      # @return [Integer] CRC-32 value
      def crc32(type, data)
        ::Zlib.crc32(type + data)
      end

      def seekable?(io)
        return false unless io.respond_to?(:pos) && io.respond_to?(:seek)

        io.seek(io.pos)
        true
      rescue Errno::ESPIPE
        false
      end

      # Peek at the header without consuming it.
      def peek_header(io)
        pos = io.pos
        header = read_bytes(io, HEADER_BYTES)
        io.seek(pos)
        header
      end

      # Return the declared length without moving the IO.
      def peek_length(io)
        return unless seekable?(io)

        header = peek_header(io)
        header.unpack1("N") if header.bytesize == HEADER_BYTES
      end

      # Check the chunk whose length field is at the IO's position.
      def check(io, chunk_index)
        length = peek_length(io)
        return unless length

        violation(length, offset: io.pos, chunk_index: chunk_index,
                          total: size_of(io))
      end

      # Read a complete frame without seeking or allocating the declared length.
      # Only the bounded header is read before enforcing the format limit.
      # @return [Array(String, Violation)] frame bytes and any framing error
      def read_frame(io, offset:, chunk_index:)
        header = read_bytes(io, HEADER_BYTES)
        return [nil, nil] if header.empty?
        if header.bytesize < HEADER_BYTES
          return [nil, truncated(offset, chunk_index)]
        end

        length = header.unpack1("N")
        error = violation(length, offset: offset, chunk_index: chunk_index,
                                  total: size_of(io))
        return [nil, error] if error

        body = read_bytes(io, length + CRC_BYTES)
        if body.bytesize < length + CRC_BYTES
          error = violation(length, offset: offset, chunk_index: chunk_index,
                                    total: offset + HEADER_BYTES + body.bytesize)
          return [nil, error]
        end

        [header + body, nil]
      end

      def truncated(offset, chunk_index)
        Violation.new(rule: :truncated_header, offset: offset,
                      chunk_index: chunk_index)
      end

      # IO#read may return a short read before EOF (for example on a pipe).
      def read_bytes(io, count)
        bytes = +"".b
        while bytes.bytesize < count
          part = io.read([count - bytes.bytesize, 65_536].min)
          break if part.nil? || part.empty?

          bytes << part
        end
        bytes
      rescue EOFError
        bytes
      end

      # @param io [IO]
      # @return [Integer, nil] total byte size, nil when unknown
      def size_of(io)
        return io.size if io.respond_to?(:size)

        stat = io.stat if io.respond_to?(:stat)
        stat.size if stat&.file?
      end

      # @param length [Integer] declared chunk data length
      # @param offset [Integer] absolute offset of the length field
      # @param chunk_index [Integer] zero-based index of the chunk
      # @param total [Integer, nil] file size in bytes
      # @return [Violation, nil]
      def violation(length, offset:, chunk_index:, total:)
        available = total && (total - offset - HEADER_BYTES)
        rule = if length > MAX_LENGTH
                 :exceeds_limit
               elsif available && length + CRC_BYTES > available
                 :exceeds_data
               end
        return unless rule

        Violation.new(rule: rule, offset: offset, chunk_index: chunk_index,
                      declared_length: length, available: available)
      end
    end
  end
end
