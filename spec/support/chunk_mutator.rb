# frozen_string_literal: true

require "zlib"

module PngConform
  module Spec
    # Mutates real fixtures without trusting a mutated length to locate chunks.
    # Each mutation starts from the original; no global random state is used.
    class ChunkMutator
      Mutation = Struct.new(:label, :bytes)
      OPERATIONS = %i[truncate crc length type duplicate reorder].freeze
      FIXTURES = {
        png: "pngsuite/basic/non_interlaced/basn0g01.png",
        apng: "pngsuite/basic/non_interlaced/basn0g01.png",
        mng: "mng/valid-embedded-png.mng",
        jng: "jng/valid-minimal.jng",
      }.freeze

      attr_reader :bytes, :chunks

      def self.fixture(format)
        bytes = File.binread(File.expand_path("../fixtures/#{FIXTURES.fetch(format)}", __dir__))
        return bytes unless format == :apng

        # There is no APNG fixture on disk. Wrap the PNG fixture as two
        # identical frames, preserving its IHDR, compressed data and CRCs.
        source = new(bytes, seed: 0)
        width, height = source.chunks.first.byteslice(8, 8).unpack("NN")
        control = [width, height, 0, 0, 1, 10, 0, 0]
        first = frame("fcTL", [0, *control].pack("N5n2C2"))
        second = frame("fcTL", [1, *control].pack("N5n2C2"))
        image = source.chunks.select { |chunk| chunk.byteslice(4, 4) == "IDAT" }
          .map { |chunk| chunk.byteslice(8, chunk.unpack1("N")) }.join
        body = source.chunks.dup
        body.insert(1, frame("acTL", [2, 0].pack("N2")), first)
        body.insert(-2, second, frame("fdAT", [2].pack("N") + image))
        bytes.byteslice(0, 8) + body.join
      end

      def self.frame(type, data)
        [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
      end

      def initialize(bytes, seed:)
        @bytes = bytes.b.freeze
        @random = Random.new(seed)
        @chunks = []
        offset = 8
        while offset < bytes.bytesize
          size = bytes.byteslice(offset, 4).unpack1("N") + 12
          @chunks << bytes.byteslice(offset, size).freeze
          offset += size
        end
        @chunks.freeze
      end

      def lengths
        [0, (2**31) - 1, 2**31, 0xFFFFFFFF, bytes.bytesize - 1, bytes.bytesize + 1]
      end

      # Exhaust every cut (including the signature), every chunk's length
      # boundaries and CRC bytes, and all bits of its four-byte type.
      def boundaries
        return enum_for(:boundaries) unless block_given?

        bytes.bytesize.times do |offset|
          yield Mutation.new("truncate at #{offset}", bytes.byteslice(0, offset))
        end
        chunks.each_index do |index|
          lengths.each { |length| yield change_length(index, length) }
          4.times { |byte| yield flip(index, :crc, byte, 0) }
          32.times { |bit| yield flip(index, :type, bit / 8, bit % 8) }
          yield duplicate(index)
          yield reorder(index, (index + 1) % chunks.size)
        end
      end

      def random_mutation
        index = @random.rand(chunks.size)
        operation = OPERATIONS.sample(random: @random)
        case operation
        when :truncate
          offset = @random.rand(bytes.bytesize)
          Mutation.new("truncate at #{offset}", bytes.byteslice(0, offset))
        when :crc, :type
          flip(index, operation, @random.rand(4), @random.rand(8))
        when :length
          change_length(index, lengths.sample(random: @random))
        when :duplicate
          duplicate(index)
        when :reorder
          other = (index + @random.rand(1...chunks.size)) % chunks.size
          reorder(index, other)
        end
      end

      private

      def replace(index, chunk, label)
        body = chunks.dup
        body[index] = chunk
        Mutation.new(label, bytes.byteslice(0, 8) + body.join)
      end

      def change_length(index, length)
        chunk = chunks[index].dup
        chunk[0, 4] = [length].pack("N")
        replace(index, chunk, "length chunk #{index} = #{length}")
      end

      def flip(index, field, byte, bit)
        chunk = chunks[index].dup
        offset = (field == :crc ? chunk.bytesize - 4 : 4) + byte
        chunk.setbyte(offset, chunk.getbyte(offset) ^ (1 << bit))
        replace(index, chunk, "#{field} chunk #{index} byte #{byte} bit #{bit}")
      end

      def duplicate(index)
        replace(index, chunks[index] * 2, "duplicate chunk #{index}")
      end

      def reorder(index, other)
        body = chunks.dup
        body[index], body[other] = body[other], body[index]
        Mutation.new("reorder chunks #{index},#{other}", bytes.byteslice(0, 8) + body.join)
      end
    end
  end
end
