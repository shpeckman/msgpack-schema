# msgpack-schema

Generate schemas from Crystal types and validate MessagePack values and streams. Schemas use JSON Schema 2020-12 vocabulary plus `type: "binary"` and arbitrary map-key types.

## Installation

```yaml
dependencies:
  msgpack-schema:
    github: shpeckman/msgpack-schema
```

This shard uses [a fork](https://github.com/shpeckman/msgpack-crystal) of `msgpack-crystal`. If another dependency selects the original, resolve the ambiguous source in `shard.override.yml`:

```yaml
dependencies:
  msgpack:
    github: shpeckman/msgpack-crystal
```

## Quick start

```crystal
require "msgpack-schema"

struct Reading
  include MessagePack::Serializable
  getter sensor : String
  getter temperature : Float64

  def initialize(@sensor, @temperature)
  end
end

Reading.msgpack_schema # => {"type" => "object", ...}

validator = MessagePack::Schema::Validator.new(Reading)
validator.valid?(Reading.new("a", 21.5).to_msgpack) # => true
```

## Guides

- [Generating schemas](guides/generation.md): type mappings, annotations, custom schemas and definitions
- [Validating values and streams](guides/validation.md): registries, errors, typed records and supported keywords

## License

MIT
