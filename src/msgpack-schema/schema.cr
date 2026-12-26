# Schemas for MessagePack values.
#
# The schema language is JSON Schema 2020-12 with the additional type `"binary"` and map
# keys of any type. Schemas are MessagePack values themselves.
module MessagePack::Schema
  # Returns the schema of *type*.
  #
  # With *refs*, nested serializable types and enums, *type* included, become `$ref`s to
  # definitions collected in *refs*. Without it, raises `ArgumentError` for a type that
  # contains itself.
  #
  # ```
  # MessagePack::Schema.introspect(Array(Int32)) # => {"type" => "array", "items" => {"type" => "integer", "format" => "Int32"}}
  # ```
  def self.introspect(type : T.class, refs : Definitions? = nil) : Any forall T
    Any.new(Generator.new(refs).schema(type))
  end

  # Returns the standalone schema of *type*, with nested types under `$defs`.
  #
  # Works for types that contain themselves.
  def self.document(type : T.class) : Any forall T
    refs = Definitions.new
    root = Generator.new(refs).schema(type)
    definitions = refs.resolve
    unless definitions.empty?
      root["$defs"] = definitions.each_with_object({} of Type => Type) { |(name, schema), defs| defs[name] = schema.raw }
    end
    Any.new(root)
  end

  # Converts a schema written as a literal, as packed bytes or as `MessagePack::Any`.
  protected def self.raw(schema) : Type
    case schema
    when Any   then schema.raw
    when Bytes then Any.from_msgpack(schema).raw
    else            Any.from_msgpack(schema.to_msgpack).raw
    end
  end
end

# Returns the schema of the type.
#
# With *refs*, nested serializable types and enums become `$ref`s to definitions collected
# in *refs*. Without it, raises `ArgumentError` for a type that contains itself.
#
# A type that defines its own `self.msgpack_schema`, callable without arguments, is
# described by that method wherever it is used.
def Object.msgpack_schema(refs : MessagePack::Schema::Definitions? = nil) : MessagePack::Any
  MessagePack::Any.new(MessagePack::Schema::Generator.new(refs).definition(self))
end
