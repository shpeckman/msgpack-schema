# msgpack-schema

Generates schemas (JSON Schema 2020-12 vocabulary plus `type: "binary"`) from Crystal types and validates MessagePack values and streams.

## Install

```yaml
dependencies:
  msgpack-schema:
    github: shpeckman/msgpack-schema
```

```crystal
require "msgpack-schema"
```

## Generate

- `T.msgpack_schema(refs = nil) : MessagePack::Any`: inline schema, or `$ref`s into *refs*.
- `MessagePack::Schema.document(T) : MessagePack::Any`: schema with nested types under `$defs`.
- `MessagePack::Schema::Definitions.new(prefix = "#/$defs/", &namer)`: `#resolve` builds and returns the definitions.
- `@[MessagePack::Field(...)]`: `type`, `format`, `description`, `pattern`, `min_length`, `max_length`, `multiple_of`, `minimum`, `exclusive_minimum`, `maximum`, `exclusive_maximum`.
- Define `self.msgpack_schema` on a type to describe it by hand; return a map.

## Validate

- `Validator.new(schema_or_type, assert_formats = false)`: schema as literal, `MessagePack::Any` or packed `Bytes`.
- `Validator#validate(value) : Array(Error)`, `#valid?(value) : Bool`: value as `MessagePack::Any` or `Bytes`.
- `Error`: `instance_location`, `schema_location`, `keyword`, `message`.
- `Registry#add(schema, uri = nil)`, `#validator(uri)`: schemas that reference each other.
- `Validator#each_record(io_or_bytes, as: T) { |record| }`, `#validate_stream`, `#valid_stream?`: concatenated values.
- `Record(T)`: `number`, `value`, `errors`, `valid?`.
- `MessagePack::Schema.write_stream(io, records, validator = nil)`: raises `InvalidRecordError`; earlier records are already written.
- `MessagePack::Schema.to_stream(io, *types)`: writes the document of each type.

## Gotchas

- Depends on the fork `shpeckman/msgpack-crystal`. Next to a dependency on `crystal-community/msgpack-crystal`, `shards install` fails with ambiguous sources; select the fork in `shard.override.yml`.
- `MessagePack::Any == MessagePack::Any` is false in msgpack 1.3.5. Compare `#raw`.
- `Definitions#schemas` is empty until `#resolve`.
- Types that contain themselves raise `ArgumentError` without *refs*; use `document`.
- `MessagePack::Type.msgpack_schema` does not compile (recursive alias). Variables and type arguments of that type work.
- Enums are integers, never names.
- `integer` rejects `1.0`.
- `minLength`/`maxLength` count characters for strings, bytes for binary.
- `format` is only checked with `assert_formats: true`.
- A `converter` without `type:` accepts anything.
- Extension types (timestamps included) fail the record that contains them. Truncated or corrupt bytes end the stream with a `parse` error.
