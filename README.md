# msgpack-schema

Schemas for [MessagePack](https://github.com/shpeckman/msgpack-crystal) types in Crystal: generate them from your types, and validate packed data and streams against them.

MessagePack has no schema standard. Schemas here use the vocabulary of [JSON Schema 2020-12](https://json-schema.org/draft/2020-12) with two additions:

- `type: "binary"` for `Bytes`, with `minLength` and `maxLength` counted in bytes
- map keys of any type, which `propertyNames` checks

A schema is itself a MessagePack value (`MessagePack::Any`), so it can be packed and sent along with the data.

## Installation

```yaml
dependencies:
  msgpack-schema:
    github: shpeckman/msgpack-schema
```

This uses [a fork](https://github.com/shpeckman/msgpack-crystal) of [msgpack-crystal](https://github.com/crystal-community/msgpack-crystal). If your project or another shard depends on the original, `shards install` reports ambiguous sources for `msgpack`. Select the fork in `shard.override.yml`:

```yaml
dependencies:
  msgpack:
    github: shpeckman/msgpack-crystal
```

## Usage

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
#     "temperature" => {"type" => "number", "format" => "Float64", "minimum" => -50, "maximum" => 150, "description" => "Degrees Celsius"},
#     "raw" => {"anyOf" => [{"type" => "binary"}, {"type" => "null"}]},
#   },
#   "required" => ["sensor", "temperature"],
# }
```

Schemas describe what `to_msgpack` writes:

| Crystal | Schema |
| --- | --- |
| `Bytes` | `binary` |
| enum | `integer` with `enum` |
| `@[Flags]` enum | `integer` from 0 to `All` |
| `Hash(K, V)` | `object` with `propertyNames` and `additionalProperties` |
| `Tuple` | `array` with `prefixItems` |
| `MessagePack::ArraySerializable` | `array` with `prefixItems`, ordered by `id` |
| `MessagePack::Serializable::Strict` | no additional properties |
| `Time` | `string` with format `date-time` |
| `MessagePack::Any` | `{}`, which accepts anything |

Variables that are nilable or have a default are not required and accept null.

### Field arguments

`@[MessagePack::Field]` takes `type`, `format`, `description`, `pattern`, `min_length`, `max_length`, `multiple_of`, `minimum`, `exclusive_minimum`, `maximum` and `exclusive_maximum`.

A variable with a `converter` accepts anything unless `type` says what the converter writes.

## Referencing nested types

`MessagePack::Schema.document` puts every nested type under `$defs`. Types that contain themselves need it.

```crystal
MessagePack::Schema.document(Reading)
# {"$ref" => "#/$defs/Reading", "$defs" => {"Reading" => {...}}}
```

Pass your own `Definitions` to share them between schemas:

```crystal
refs = MessagePack::Schema::Definitions.new("#/shapes/")
Array(Reading).msgpack_schema(refs) # {"type" => "array", "items" => {"$ref" => "#/shapes/Reading"}}
refs.resolve                        # {"Reading" => {...}}
```

## Validation

```crystal
validator = MessagePack::Schema::Validator.new(Reading)

validator.valid?(Reading.new("a", 21.5).to_msgpack) # => true

validator.validate({sensor: "a", temperature: 200}.to_msgpack).each do |error|
  error.instance_location # => "/temperature"
  error.keyword           # => "maximum"
end
```

A validator also takes a schema as a literal, a `MessagePack::Any` or packed `Bytes`:

```crystal
MessagePack::Schema::Validator.new({type: "integer", minimum: 0})
```

`integer` rejects floats, `1.0` included, because `Int32.from_msgpack` does too. `format` is only checked with `assert_formats: true`.

Use a `Registry` for schemas that reference each other:

```crystal
registry = MessagePack::Schema::Registry.new
registry.add({type: "string", minLength: 1}, "urn:name")
registry.add({type: "array", items: {"$ref": "urn:name"}}, "urn:names")
registry.validator("urn:names").valid?(["a", ""].to_msgpack) # => false
```

## Streams

A stream is MessagePack values written one after another, the counterpart of JSON Lines.

```crystal
io = IO::Memory.new
validator = MessagePack::Schema::Validator.new(Reading)

# Raises `InvalidRecordError` at the first record that does not match.
MessagePack::Schema.write_stream(io, [Reading.new("a", 21.5), Reading.new("b", 22.0)], validator)
io.rewind

validator.each_record(io, as: Reading) do |record|
  if record.valid?
    record.value # => Reading
  else
    puts record # for example "record 7: /temperature: Expected at most 150"
  end
end
```

`#validate_stream` returns the failing records and `#valid_stream?` tells whether there are none.

A record that does not match, or that contains an extension type, fails alone and reading goes on. Truncated or corrupt bytes give one last record with a `parse` error, since the start of the next value is unknown.

## Limitations

- Extension types, timestamps included, are not supported.
- There is no size limit, and decoded arrays and maps take several times the memory of their encoded form. Limit the size of untrusted input.
- Values nested deeper than 512 levels are rejected as invalid MessagePack.

## Supported keywords

- Any type: `type`, `enum`, `const`, `format`
- Numbers: `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf`
- Strings and binary: `minLength`, `maxLength`, `pattern` (strings only)
- Arrays: `prefixItems`, `items`, `contains`, `minContains`, `maxContains`, `minItems`, `maxItems`, `uniqueItems`, `unevaluatedItems`
- Maps: `properties`, `patternProperties`, `additionalProperties`, `unevaluatedProperties`, `propertyNames`, `required`, `dependentRequired`, `dependentSchemas`, `minProperties`, `maxProperties`
- Combining: `allOf`, `anyOf`, `oneOf`, `not`, `if`, `then`, `else`
- References: `$ref`, `$id`, `$anchor`, `$defs`, `definitions`

Formats checked with `assert_formats: true`: `date-time`, `date`, `time`, `email`, `uri`, `uri-reference`, `uuid`, `ipv4`, `ipv6`, `hostname`, `regex`, and the integer types from `Int8` to `UInt64`.

## License

MIT
