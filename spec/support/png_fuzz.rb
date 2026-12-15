# frozen_string_literal: true

require "objspace"
require "stringio"
require_relative "chunk_mutator"

module PngConform
  module Spec
    module PngFuzz
      def reader_for(klass, bytes)
        reader = klass.new(StringIO.new(bytes))
        reader.read_signature if reader.respond_to?(:read_signature)
        reader
      end

      # Count temporary Ruby allocations even when the reader raises.
      # Native zlib allocations are outside ObjectSpace's accounting.
      def bounded_result(bytes)
        disabled = GC.disable
        heap = ObjectSpace.memsize_of_all
        malloc = GC.stat(:malloc_increase_bytes)
        result = begin
          yield
        rescue PngConform::Error => e
          e
        end
        growth = [GC.stat(:malloc_increase_bytes) - malloc,
                  ObjectSpace.memsize_of_all - heap].max
        expect(growth).to be < (4 * 1024 * 1024) + (256 * bytes.bytesize)
        result
      ensure
        GC.enable unless disabled
      end

      def expect_violation(klass, bytes, rule, index, offset)
        result = bounded_result(bytes) do
          reader = reader_for(klass, bytes)
          reader.each_chunk { |_| nil }
          reader.framing_error
        end
        return if result.is_a?(PngConform::Error)

        expect(result).to be_a(PngConform::Readers::ChunkFraming::Violation)
        expect(result).to have_attributes(rule: rule, chunk_index: index, offset: offset)
      end

      def expect_diagnostic(klass, bytes, id)
        result = bounded_result(bytes) do
          reader = reader_for(klass, bytes)
          PngConform::Services::ValidationOrchestrator.new(reader).validate
        end
        return result.class if result.is_a?(PngConform::Error)

        expect(result).to be_a(PngConform::Models::FileAnalysis)
        expect(result.errors.map(&:requirement_id)).to include(id)
        result.to_h
      end
    end
  end
end
