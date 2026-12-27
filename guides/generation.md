# Generating schemas

`msgpack-schema` generates schemas from Crystal types using the JSON Schema 2020-12 vocabulary, plus MessagePack-specific `type: "binary"` and map keys of any type. A schema is a `MessagePack::Any`, so it can be packed and sent with data.

## Types

```crystal
require "msgpack-schema"

struct Reading
  include MessagePack::Serializable

  getter sensor : String

  @[MessagePack::Field(minimum: -50, maximum: 150, description: "Degrees Celsius")]
  getter temperature : Float64

  getter raw : Bytes?

  def initialize(@sensor, @temperature, @raw = nil)
  end
end

Reading.msgpack_schema
# {
#   "type" => "object",
#   "properties" => {
#     "sensor" => {"type" => "string"},
#     "temperature" => {
#       "type" => "number", "format" => "Float64",
#       "minimum" => -50, "maximum" => 150,
#       "description" => "Degrees Celsius"
#     },
#     "raw" => {"anyOf" => [{"type" => "binary"}, {"type" => "null"}]}
#   },
#   "required" => ["sensor", "temperature"]
# }
```

Schemas describe what `to_msgpack` writes:

| Crystal                             | Schema                                                   |
|-------------------------------------|----------------------------------------------------------|
| `Bytes`                             | `binary`; lengths count bytes                            |
| enum                                | `integer` with `enum`, never names                       |
| `@[Flags]` enum                     | `integer` from 0 to `All`                                |
| `Hash(K, V)`                        | `object` with `propertyNames` and `additionalProperties` |
| `Tuple`                             | `array` with `prefixItems`                               |
| `MessagePack::ArraySerializable`    | `array` with `prefixItems`, ordered by `id`              |
| `MessagePack::Serializable::Strict` | no additional properties                                 |
| `Time`                              | `string` with format `date-time`                         |
| `MessagePack::Any`                  | `{}`, which accepts anything                             |

Nilable variables and variables with defaults are not required and accept null.

`MessagePack::Type.msgpack_schema` does not compile because it is a recursive alias. Variables and type arguments of that type work.

## Field annotations

`@[MessagePack::Field]` accepts `type`, `format`, `description`, `pattern`, `min_length`, `max_length`, `multiple_of`, `minimum`, `exclusive_minimum`, `maximum` and `exclusive_maximum`.

A variable with a `converter` accepts anything unless `type` says what the converter writes.

Define `self.msgpack_schema` on a type to describe it by hand; return a map.

## Definitions and references

By default, `T.msgpack_schema` returns an inline schema. Pass `MessagePack::Schema::Definitions` to emit nested types as references:

```crystal
refs = MessagePack::Schema::Definitions.new("#/shapes/")
Array(Reading).msgpack_schema(refs)
# => {"type" => "array", "items" => {"$ref" => "#/shapes/Reading"}}

refs.resolve # => {"Reading" => {...}}
```

The default prefix is `#/$defs/`. Pass a block to `Definitions.new` to customize names. `#schemas` is empty until `#resolve` builds the definitions.

`MessagePack::Schema.document(T)` returns a standalone schema with nested types under `$defs`:

```crystal
MessagePack::Schema.document(Reading)
# => {"$ref" => "#/$defs/Reading", "$defs" => {"Reading" => {...}}}
```

Types that contain themselves raise `ArgumentError` without references; use `.document` or `Definitions` for them.

`MessagePack::Schema.to_stream(io, *types)` writes one standalone document per type as concatenated MessagePack values.
