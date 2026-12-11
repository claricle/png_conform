# frozen_string_literal: true

require "zlib"

module PngConform
  module Services
    # Limits retained output, with at most one additional zlib output buffer
    # (16 KiB) used to detect overflow. Input slicing alone cannot bound output.
    class BoundedInflate
      # Per-chunk resource policy for compressed text and ICC profiles: 1 MiB.
      # IDAT callers instead supply the filtered scanline size from IHDR.
      ANCILLARY_LIMIT = 1024 * 1024
      INPUT_SLICE_SIZE = 16 * 1024

      class LimitExceeded < StandardError
        def initialize(limit)
          super("Decompressed data exceeds #{limit} byte limit")
        end
      end

      # Returns binary output, or its byte count when a consumer block is given.
      # No output beyond the limit is retained or passed to the consumer.
      def self.inflate(data, limit: ANCILLARY_LIMIT, &consumer)
        raise ArgumentError, "limit must be nonnegative" if limit.negative?

        inflater = Zlib::Inflate.new
        output = +"".b unless consumer
        size = 0
        accept = lambda do |part|
          raise LimitExceeded, limit if size + part.bytesize > limit

          size += part.bytesize
          consumer ? yield(part) : output << part
        end

        offset = 0
        while offset < data.bytesize && !inflater.finished?
          inflater.inflate(data.byteslice(offset, INPUT_SLICE_SIZE), &accept)
          offset += INPUT_SLICE_SIZE
        end
        inflater.finish(&accept) unless inflater.finished?
        consumer ? size : output
      ensure
        inflater&.close
      end
    end
  end
end
