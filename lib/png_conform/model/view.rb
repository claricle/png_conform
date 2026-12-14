# frozen_string_literal: true

module PngConform
  module Model
    # Byte codec and field declarations shared by the typed chunk views.
    #
    # A view declares the layout of its chunk's data section once, as an
    # ordered list of field name and field type pairs, and gains a reader and a
    # writer for that section. Nothing else in the model knows how a chunk is
    # laid out: a new chunk type is a new set of field declarations.
    #
    # The declared field types are:
    #
    # * +:uint8+, +:uint16+, +:uint32+:: one big-endian unsigned integer
    # * +:uint8s+, +:uint16s+:: the remaining bytes as unsigned integers, which
    #   must be a whole number of fields wide
    # * +:rgb8s+:: the remaining bytes as red, green, blue triplets
    # * +:cstring+:: bytes up to the next null byte, returned without the null
    # * +:rest+:: the remaining bytes
    #
    # Text fields carry the bytes that were in the file, in ASCII-8BIT encoding,
    # because a tEXt keyword is Latin-1 and a UTF-8 coercion would drop bytes
    # and break the byte-identical round trip.
    module View
      def self.included(base)
        base.extend(ClassMethods)
      end

      module ClassMethods
        # Declare one field of the chunk's data section, in byte order.
        #
        # @param name [Symbol] field name, which is also the accessor name
        # @param type [Symbol] one of the field types this module documents
        # @return [Array<Array(Symbol, Symbol)>] the layout so far
        def field(name, type)
          layout << [name, type].freeze
        end

        # Declared layout, in byte order.
        #
        # @return [Array<Array(Symbol, Symbol)>]
        def layout
          @layout ||= []
        end

        # Layout to use for a chunk in an image of a given color type.
        #
        # Views whose layout does not depend on the color type inherit this
        # method unchanged. tRNS, bKGD and sBIT override it.
        #
        # @param _color_type [Integer, nil] IHDR color type
        # @return [Array<Array(Symbol, Symbol)>]
        def layout_for(_color_type)
          layout
        end

        # Declare that the view decodes only in the context of an IHDR color
        # type, which the view then carries in its +color_type+ member so that
        # it can be written back.
        def depends_on_color_type
          @depends_on_color_type = true
        end

        # Whether the view's layout depends on the IHDR color type.
        #
        # @return [Boolean]
        def depends_on_color_type?
          !!@depends_on_color_type
        end

        # Decode a chunk's data section.
        #
        # @param data [String] the chunk's data bytes
        # @param color_type [Integer, nil] IHDR color type, which the views
        #   whose layout depends on it require
        # @return [View]
        # @raise [Model::FieldError] when the bytes do not carry exactly the layout
        def from_bytes(data, color_type: nil)
          data = data.to_s.b
          fields = layout_for(color_type)
          values = {}
          offset = 0
          fields.each do |field_name, field_type|
            values[field_name], offset =
              Codec.read(data, offset, field_type, field: field_name, owner: self)
          end
          unless offset == data.bytesize
            raise FieldError.new(
              "#{self} data is #{data.bytesize} byte(s) and the layout reads #{offset}",
              field: nil,
            )
          end
          values[:color_type] = color_type if depends_on_color_type?
          new(**values)
        end
      end

      # Encode the view back into its chunk's data section.
      #
      # @return [String] binary data bytes
      # @raise [Model::FieldError] when a declared field is unset or out of range
      def to_bytes
        fields = self.class.layout_for(conditional_color_type)
        fields.map do |name, type|
          Codec.write(public_send(name), type, field: name, owner: self.class)
        end.join
      end

      private

      # The IHDR color type this view was decoded with, if the view's layout
      # depends on it.
      def conditional_color_type
        self.class.depends_on_color_type? ? color_type : nil
      end

      # Reads and writes the field types the views declare.
      module Codec
        WIDTHS = { uint8: 1, uint16: 2, uint32: 4 }.freeze
        PACKS = { uint8: "C", uint16: "n", uint32: "N" }.freeze
        MAXIMA = {
          uint8: 0xFF,
          uint16: 0xFFFF,
          uint32: 0xFFFF_FFFF,
        }.freeze

        module_function

        # @return [Array(Object, Integer)] the field value and the next offset
        def read(data, offset, type, field:, owner:)
          case type
          when :uint8, :uint16, :uint32
            read_uint(data, offset, type, field: field, owner: owner)
          when :uint8s, :uint16s
            read_uints(data, offset, type, field: field, owner: owner)
          when :rgb8s
            read_triplets(data, offset, field: field, owner: owner)
          when :cstring
            read_cstring(data, offset, field: field, owner: owner)
          when :rest
            [data.byteslice(offset, data.bytesize - offset) || "".b, data.bytesize]
          else
            raise ArgumentError, "unknown field type #{type.inspect} in #{owner}"
          end
        end

        # @return [String] the encoded field bytes
        def write(value, type, field:, owner:)
          case type
          when :uint8, :uint16, :uint32
            write_uint(value, type, field: field, owner: owner)
          when :uint8s, :uint16s
            write_uints(value, type, field: field, owner: owner)
          when :rgb8s
            write_triplets(value, field: field, owner: owner)
          when :cstring
            write_cstring(value, field: field, owner: owner)
          when :rest
            write_bytes(value, field: field, owner: owner)
          else
            raise ArgumentError, "unknown field type #{type.inspect} in #{owner}"
          end
        end

        def read_uint(data, offset, type, field:, owner:)
          width = WIDTHS.fetch(type)
          missing(data, offset, width, field: field, owner: owner)
          [data.byteslice(offset, width).unpack1(PACKS.fetch(type)), offset + width]
        end

        def read_uints(data, offset, type, field:, owner:)
          element = element_type(type)
          width = WIDTHS.fetch(element)
          rest = data.byteslice(offset, data.bytesize - offset) || "".b
          unless (rest.bytesize % width).zero?
            raise FieldError.new(
              "#{owner} field #{field} is #{rest.bytesize} byte(s), " \
              "which is not a whole number of #{width}-byte values",
              field: field,
            )
          end
          [rest.unpack("#{PACKS.fetch(element)}*"), data.bytesize]
        end

        def read_triplets(data, offset, field:, owner:)
          rest = data.byteslice(offset, data.bytesize - offset) || "".b
          unless (rest.bytesize % 3).zero?
            raise FieldError.new(
              "#{owner} field #{field} is #{rest.bytesize} byte(s), " \
              "which is not a whole number of red, green, blue triplets",
              field: field,
            )
          end
          [(0...(rest.bytesize / 3)).map { |i| rest.byteslice(i * 3, 3).unpack("C3") },
           data.bytesize]
        end

        def read_cstring(data, offset, field:, owner:)
          terminator = data.index("\x00", offset)
          unless terminator
            raise FieldError.new(
              "#{owner} field #{field} has no null terminator", field: field
            )
          end
          [data.byteslice(offset, terminator - offset), terminator + 1]
        end

        def write_uint(value, type, field:, owner:)
          unless value.is_a?(Integer)
            raise FieldError.new("#{owner} field #{field} is not an Integer", field: field)
          end
          if value.negative? || value > MAXIMA.fetch(type)
            raise FieldError.new(
              "#{owner} field #{field} is #{value}, which does not fit in " \
              "#{WIDTHS.fetch(type)} byte(s)", field: field
            )
          end
          [value].pack(PACKS.fetch(type))
        end

        def write_uints(value, type, field:, owner:)
          unless value.is_a?(Array)
            raise FieldError.new("#{owner} field #{field} is not an Array", field: field)
          end

          value.map do |element|
            write_uint(element, element_type(type), field: field, owner: owner)
          end.join
        end

        def write_triplets(value, field:, owner:)
          unless value.is_a?(Array)
            raise FieldError.new("#{owner} field #{field} is not an Array", field: field)
          end

          value.map do |entry|
            unless entry.is_a?(Array) && entry.size == 3
              raise FieldError.new(
                "#{owner} field #{field} holds #{entry.inspect}, which is not a " \
                "red, green, blue triplet", field: field
              )
            end
            entry.map { |sample| write_uint(sample, :uint8, field: field, owner: owner) }.join
          end.join
        end

        def write_cstring(value, field:, owner:)
          bytes = write_bytes(value, field: field, owner: owner)
          if bytes.include?("\x00")
            raise FieldError.new(
              "#{owner} field #{field} contains a null byte, which would end the field early",
              field: field,
            )
          end
          bytes + "\x00".b
        end

        def write_bytes(value, field:, owner:)
          unless value.is_a?(String)
            raise FieldError.new("#{owner} field #{field} is not a String", field: field)
          end

          value.b
        end

        def missing(data, offset, width, field:, owner:)
          return if offset + width <= data.bytesize

          raise FieldError.new(
            "#{owner} field #{field} needs #{width} byte(s) at offset #{offset}, " \
            "and #{data.bytesize - offset} remain", field: field
          )
        end

        # The integer type a repeated field holds, for example :uint8 for :uint8s.
        def element_type(type)
          type.to_s.chomp("s").to_sym
        end
      end
    end
  end
end
