# msgpack-schema

Crystal shard that generates schemas from Crystal types and validates MessagePack values and streams. Schemas use JSON Schema 2020-12 vocabulary plus `type: "binary"`.

## Documentation

- [Schema generation](guides/generation.md): mappings, annotations and definitions
- [Validation](guides/validation.md): registries, errors, streams, limitations and supported keywords

## Development

```sh
shards install
crystal spec
```

Keep generated schemas aligned with what `MessagePack::Serializable` reads and writes. Update the relevant guide when changing public behavior.
