module MessagePack::Schema
  # Raised when a record written to a stream does not match the schema.
  class InvalidRecordError < Exception
    # Returns the rejected record, numbered from the first record of the call.
    getter record : Record(Any)

    def initialize(@record)
      super(@record.to_s)
    end
  end

  # Holds the outcome of reading one record of a stream as a *T*.
  struct Record(T)
    # Returns the 1-based position in the stream.
    getter number : Int64

    # Returns the record, or `nil` if it could not be read as a *T*.
    #
    # A MessagePack nil read as `MessagePack::Any` is an `Any` holding `nil`.
    getter value : T?

    # Returns the errors, empty if the record is valid.
    #
    # Bytes that are not MessagePack, or hold an extension type, give a single error with the
    # keyword `"parse"`. A record that matches the schema but cannot be deserialized gives a
    # single error with the keyword `"deserialize"`. Both have an empty `Error#schema_location`.
    getter errors : Array(Error)

    def initialize(@number, @value, @errors = [] of Error)
    end

    def valid? : Bool
      @errors.empty?
    end

    # Appends one `record N: /path: message` row per error, or `record N: valid`.
    def to_s(io : IO) : Nil
      return io << "record " << @number << ": valid" if valid?

      @errors.join(io, '\n') do |error, out_io|
        out_io << "record " << @number << ": " << error
      end
    end
  end

  # Writes the `.document` of each of *types* to *io*, one after another.
  def self.to_stream(io : IO, *types : *T) : Nil forall T
    {% for type in T %}
      document({{ type.instance }}).to_msgpack(io)
    {% end %}
  end

  # Writes each of *records* to *io*, one after another.
  #
  # With a *validator*, every record is checked before it is written. Raises
  # `InvalidRecordError` at the first record that does not match; the records before it are
  # already written.
  #
  # ```
  # MessagePack::Schema.write_stream(io, people, MessagePack::Schema::Validator.new(Person))
  # ```
  def self.write_stream(io : IO, records : Enumerable, validator : Validator? = nil) : Nil
    buffer = IO::Memory.new
    number = 0_i64
    records.each do |record|
      number += 1
      buffer.clear
      record.to_msgpack(buffer)
      if validator
        value, errors = validator.read(buffer.to_slice)
        raise InvalidRecordError.new(Record(Any).new(number, value, errors)) unless errors.empty?
      end
      io.write(buffer.to_slice)
    end
  end

  class Validator
    # Returns every failure of the single value in *packed*; empty when it is valid.
    #
    # Bytes that are not exactly one MessagePack value, or hold an extension type, give a
    # single error with the keyword `"parse"`.
    #
    # ```
    # MessagePack::Schema::Validator.new(String).validate(1.to_msgpack).first.to_s # => "/: Expected string"
    # ```
    def validate(packed : Bytes) : Array(Error)
      read(packed)[1]
    end

    # Returns `true` when *packed* is exactly one MessagePack value and that value is valid.
    def valid?(packed : Bytes) : Bool
      decode_valid(packed)
    end

    # Yields the outcome of every record in the concatenated MessagePack values of *source*,
    # valid or not.
    #
    # Records are read one at a time. Corrupt or truncated bytes are yielded as a failed
    # `Record` and end the iteration, since the next record cannot be located.
    #
    # ```
    # validator = MessagePack::Schema::Validator.new({type: "integer"})
    # File.open("numbers.msgpack") do |file|
    #   validator.each_record(file) do |record|
    #     record.valid? ? puts(record.value) : STDERR.puts(record)
    #   end
    # end
    # ```
    def each_record(source : IO | Bytes, & : Record(Any) ->) : Nil
      each_value(source) do |value, number|
        decoded, errors = check(value)
        yield Record(Any).new(number, decoded, errors)
      end
    end

    # Yields the outcome of every record of *source*, with the records that match the schema
    # deserialized as *type*.
    #
    # A record that fails, in the schema or in deserialization, has a `nil` value. Corrupt or
    # truncated bytes end the iteration.
    #
    # ```
    # validator = MessagePack::Schema::Validator.new(Person)
    # validator.each_record(file, as: Person) do |record|
    #   if person = record.value
    #     puts person.name
    #   else
    #     STDERR.puts record
    #   end
    # end
    # ```
    def each_record(source : IO | Bytes, as type : T.class, & : Record(T) ->) : Nil forall T
      each_node(source) do |node, number|
        _, errors = check_node(node)
        if errors.empty? && node.is_a?(MessagePack::Node)
          yield deserialize(node, number, type)
        else
          yield Record(T).new(number, nil, errors)
        end
      end
    end

    # Returns the failing records of *source*.
    #
    # Corrupt or truncated bytes are the last record returned.
    def validate_stream(source : IO | Bytes) : Array(Record(Any))
      failed = [] of Record(Any)
      each_record(source) { |record| failed << record unless record.valid? }
      failed
    end

    # Returns `true` if every record of *source* is valid.
    #
    # Reading stops at the first failing record.
    def valid_stream?(source : IO | Bytes) : Bool
      valid_values(source)
    end

    # Returns the single value in *packed* and its errors.
    protected def read(packed : Bytes) : {Any?, Array(Error)}
      check(decode(packed))
    end

    private def decode(packed : Bytes) : Any | Error
      unpacker = BytesUnpacker.new(packed)
      raw = read_value(unpacker) || return parse_error("Empty input")
      value = raw.is_a?(Token::ExtT) ? parse_error("Extension type #{raw.type_id} is not supported") : raw
      return parse_error("Unexpected data after the value at byte #{unpacker.pos}") if value.is_a?(Any) && unpacker.pos < packed.size
      value
    end

    private def decode_valid(packed : Bytes) : Bool
      unpacker = BytesUnpacker.new(packed, raw_strings: true)
      unpacker.current_token
      valid_unpacker(unpacker) && unpacker.pos == packed.size
    rescue MessagePack::EofError | IO::EOFError | UnpackError | ArgumentError | OverflowError
      false
    end

    private def valid_values(source : IO | Bytes) : Bool
      unpacker = source.is_a?(Bytes) ? BytesUnpacker.new(source, raw_strings: true) : IOUnpacker.new(source)
      valid_values(unpacker)
    end

    private def valid_values(unpacker : MessagePack::Unpacker) : Bool
      loop do
        begin
          unpacker.current_token
        rescue MessagePack::EofError
          return true
        end
        return false unless valid_unpacker(unpacker)
      end
    rescue MessagePack::EofError | IO::EOFError | UnpackError | ArgumentError | OverflowError
      false
    end

    private def check_node(node : MessagePack::Node | Error) : {Any?, Array(Error)}
      check(unpack(node))
    end

    private def check(value : Any | Error) : {Any?, Array(Error)}
      value.is_a?(Any) ? {value, validate(value)} : {nil, [value]}
    end

    private def unpack(node : MessagePack::Node | Error) : Any | Error
      return node if node.is_a?(Error)
      node.tokens.each do |token|
        # `MessagePack::Type` cannot hold them.
        return parse_error("Extension type #{token.type_id} is not supported") if token.is_a?(Token::ExtT)
      end
      Any.new(node.to_unpacker.read)
    end

    private def each_value(source : IO | Bytes, & : Union(Any, Error), Int64 ->) : Nil
      number = 0_i64
      if source.is_a?(Bytes)
        unpacker = BytesUnpacker.new(source)
        offset = 0
        while offset < source.size
          unpacker.reset(source[offset..])
          raw = read_value(unpacker)
          offset += unpacker.pos
          next unless raw
          number += 1
          value = raw.is_a?(Token::ExtT) ? parse_error("Extension type #{raw.type_id} is not supported") : raw
          yield value, number
          break if value.is_a?(Error) && !raw.is_a?(Token::ExtT)
        end
      else
        while raw = read_value(source)
          number += 1
          value = raw.is_a?(Token::ExtT) ? parse_error("Extension type #{raw.type_id} is not supported") : raw
          yield value, number
          break if value.is_a?(Error) && !raw.is_a?(Token::ExtT)
        end
      end
    end

    # Reads and materializes the next value, or returns `nil` at the end of *io*.
    private def read_value(io : IO) : Union(Any, Error, Token::ExtT)?
      read_value(IOUnpacker.new(io))
    end

    private def read_value(unpacker : MessagePack::Unpacker) : Union(Any, Error, Token::ExtT)?
      begin
        begin
          unpacker.current_token
        rescue MessagePack::EofError
          return
        end
        Any.new(unpacker.read)
      rescue MessagePack::EofError | IO::EOFError
        parse_error("Unexpected end of input")
      rescue ex : MessagePack::ExtensionError
        ex.token
      rescue ex : MessagePack::TypeCastError
        token = unpacker.current_token
        if token.is_a?(Token::ExtT)
          token
        else
          parse_error("Invalid MessagePack: #{ex.message}")
        end
      rescue ex : UnpackError | ArgumentError | OverflowError
        parse_error("Invalid MessagePack: #{ex.message}")
      end
    end

    private def each_node(source : IO | Bytes, & : Union(MessagePack::Node, Error), Int64 ->) : Nil
      number = 0_i64
      if source.is_a?(Bytes)
        unpacker = BytesUnpacker.new(source)
        offset = 0
        while offset < source.size
          unpacker.reset(source[offset..])
          node = read_node(unpacker)
          offset += unpacker.pos
          next unless node
          number += 1
          yield node, number
          break if node.is_a?(Error)
        end
      else
        while node = read_node(source)
          number += 1
          yield node, number
          break if node.is_a?(Error)
        end
      end
    end

    # Reads the tokens of the next value, or returns `nil` at the end of *io*.
    private def read_node(io : IO) : Union(MessagePack::Node, Error)?
      read_node(IOUnpacker.new(io))
    end

    private def read_node(unpacker : MessagePack::Unpacker) : Union(MessagePack::Node, Error)?
      # One unpacker per value: it reads no further than the value, and counts bytes in an `Int32`.
      begin
        unpacker.current_token
      rescue MessagePack::EofError
        # Only a missing first byte raises this one, a token cut short raises `IO::EOFError`.
        return
      end
      unpacker.read_node
    rescue MessagePack::EofError | IO::EOFError
      parse_error("Unexpected end of input")
    rescue ex : UnpackError | ArgumentError | OverflowError
      # The last two are a safeguard against sizes that overflow.
      parse_error("Invalid MessagePack: #{ex.message}")
    end

    # Rescues everything: converters and `after_initialize` may raise any type.
    private def deserialize(node : MessagePack::Node, number : Int64, type : T.class) : Record(T) forall T
      Record(T).new(number, T.new(node.to_unpacker))
    rescue ex
      Record(T).new(number, nil, [Error.new("", "", "deserialize", "Can't deserialize as #{T}: #{ex.message}")])
    end

    private def parse_error(message : String) : Error
      Error.new("", "", "parse", message)
    end
  end
end
