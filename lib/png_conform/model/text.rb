# frozen_string_literal: true

module PngConform
  module Model
    Text = Struct.new(:keyword, :text, keyword_init: true)

    # tEXt, an uncompressed keyword and text pair.
    #
    # The keyword and text carry the bytes the file stored, in ASCII-8BIT
    # encoding, because the chunk defines the keyword as Latin-1.
    class Text
      include View

      field :keyword, :cstring
      field :text, :rest
    end

    # zTXt, a deflate-compressed keyword and text pair.
    Ztxt = Struct.new(:keyword, :compression_method, :compressed_text,
                      keyword_init: true) do
      include View

      field :keyword, :cstring
      field :compression_method, :uint8
      field :compressed_text, :rest

      # The chunk's text, inflated.
      #
      # @return [String] binary text bytes
      # @raise [PngConform::Model::FieldError] when the chunk names a method the format does not define
      # @raise [PngConform::Model::InflateError] when the compressed text is not zlib data
      def text
        Model.require_deflate("zTXt", compression_method)
        Model.inflate_ancillary(compressed_text)
      end
    end

    # iTXt, a keyword and text pair with a language tag and a translated keyword.
    #
    # The text is stored as UTF-8, and it is deflate compressed when
    # #compression_flag is 1.
    Itxt = Struct.new(:keyword, :compression_flag, :compression_method,
                      :language_tag, :translated_keyword, :data,
                      keyword_init: true) do
      include View

      field :keyword, :cstring
      field :compression_flag, :uint8
      field :compression_method, :uint8
      field :language_tag, :cstring
      field :translated_keyword, :cstring
      field :data, :rest

      def compressed?
        compression_flag == 1
      end

      # The chunk's text, inflated when the chunk stored it compressed.
      #
      # @return [String] binary text bytes
      # @raise [PngConform::Model::FieldError] when the chunk names a method the format does not define
      # @raise [PngConform::Model::InflateError] when the compressed text is not zlib data
      def text
        return data unless compressed?

        Model.require_deflate("iTXt", compression_method)
        Model.inflate_ancillary(data)
      end
    end
  end
end
