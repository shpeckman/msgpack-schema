# Validating values and streams

`MessagePack::Schema::Validator` checks `MessagePack::Any` values, packed bytes and concatenated MessagePack streams.

## Values

```crystal
validator = MessagePack::Schema::Validator.new(Reading)

validator.valid?(Reading.new("a", 21.5).to_msgpack) # => true

validator.validate({sensor: "a", temperature: 200}.to_msgpack).each do |error|
  error.instance_location # => "/temperature"
  error.keyword           # => "maximum"
end
```

A validator also accepts a schema literal, `MessagePack::Any` or packed `Bytes`:

```crystal
MessagePack::Schema::Validator.new({type: "integer", minimum: 0})
```

`Validator#validate` returns an array of errors; `#valid?` returns a boolean. Each error has `instance_location`, `schema_location`, `keyword` and `message`.

`integer` rejects floats, including `1.0`. String `minLength` and `maxLength` count characters; binary lengths count bytes. `format` is checked only with `assert_formats: true`.

## Registries and references

Use `MessagePack::Schema::Registry` for schemas that reference each other:

```crystal
registry = MessagePack::Schema::Registry.new
registry.add({type: "string", minLength: 1}, "urn:name")
registry.add({type: "array", items: {"$ref": "urn:name"}}, "urn:names")

registry.validator("urn:names").valid?(["a", ""].to_msgpack) # => false
```

`#add` accepts an optional URI; otherwise the schema's `$id` identifies it.

## Streams

A stream contains MessagePack values written one after another, the counterpart of JSON Lines.

```crystal
io = IO::Memory.new
validator = MessagePack::Schema::Validator.new(Reading)

MessagePack::Schema.write_stream(
  io,
  [Reading.new("a", 21.5), Reading.new("b", 22.0)],
  validator
)
io.rewind

validator.each_record(io, as: Reading) do |record|
  if record.valid?
    record.value # => Reading
  else
    puts record # For example: record 7: /temperature: Expected at most 150
  end
end
```

`#each_record` accepts an `IO` or bytes. With `as: T`, it validates and deserializes each value. Each `Record(T)` has `number`, `value`, `errors` and `valid?`.

`#validate_stream` returns failing records; `#valid_stream?` reports whether there are none.

The validator passed to `MessagePack::Schema.write_stream` is optional. With one, the first mismatch raises `InvalidRecordError`; earlier records remain written.

A record that does not match, or that contains an extension type, fails alone and reading continues. Truncated or corrupt bytes produce one final record with a `parse` error because the start of the next value is unknown.

## Supported keywords

- Any type: `type`, `enum`, `const`, `format`
- Numbers: `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf`
- Strings and binary: `minLength`, `maxLength`, `pattern` (strings only)
- Arrays: `prefixItems`, `items`, `contains`, `minContains`, `maxContains`, `minItems`, `maxItems`, `uniqueItems`, `unevaluatedItems`
- Maps: `properties`, `patternProperties`, `additionalProperties`, `unevaluatedProperties`, `propertyNames`, `required`, `dependentRequired`, `dependentSchemas`, `minProperties`, `maxProperties`
- Composition: `allOf`, `anyOf`, `oneOf`, `not`, `if`, `then`, `else`
- References: `$ref`, `$id`, `$anchor`, `$defs`, `definitions`

Formats checked with `assert_formats: true`: `date-time`, `date`, `time`, `email`, `uri`, `uri-reference`, `uuid`, `ipv4`, `ipv6`, `hostname`, `regex`, and integer types from `Int8` to `UInt64`.

## Limitations

- Extension types, including timestamps, are not supported.
- Decoded arrays and maps take several times the memory of their encoded form, and there is no input size limit. Limit untrusted input before validation.
- Values nested deeper than 512 levels are rejected as invalid MessagePack.
