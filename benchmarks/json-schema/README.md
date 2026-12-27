# msgpack-schema vs json-schema benchmark

Compares `msgpack-schema` with the sibling `json-schema` checkout using the same JSON Schema and equivalent records. `shard.override.yml` selects the sibling `msgpack-crystal` checkout so coordinated decoder and schema changes are measured together.

## Run

From this directory:

```console
shards install
crystal run --release compare.cr
```

Each case reports iterations/second, mean iteration time, relative standard deviation, allocated bytes/operation, and speed relative to the faster implementation. The default warmup is 2 seconds and the measurement is 5 seconds per implementation: about 14 seconds per title, or 140 seconds for all ten titles. The output includes Crystal and LLVM versions, source revisions and dirty states, and the MessagePack dependency version.

For a short smoke run:

```console
crystal run --release compare.cr -- --quick
```

To run only titles containing a case-insensitive substring:

```console
crystal run --release compare.cr -- --case=stream
```

Run both measurement orders when collecting results. This limits bias from CPU frequency changes, cache state, and background-load drift:

```console
crystal run --release compare.cr
crystal run --release compare.cr -- --reverse
```

## Allocation tracing

`trace.cr` uses [`allocations_tracer.cr`](https://github.com/OrelSokolov/allocations_tracer.cr), pinned by commit, to attribute allocations to call chains. It is a development-only dependency of this benchmark, not of either schema library.

Build once with optimization and debug symbols:

```console
crystal build --release --debug -o bin/trace trace.cr
```

Run each mode for a fixed 1,000 iterations and symbolize the logs offline:

```console
mkdir -p /tmp/msgpack-alloc
for mode in none json any read node node-any schema decoded; do
  ./bin/trace "$mode" 1000 2>"/tmp/msgpack-alloc/$mode.log"
  ruby lib/allocations_tracer/resolve.rb "/tmp/msgpack-alloc/$mode.log" bin/trace --top 40 >"/tmp/msgpack-alloc/$mode.txt"
done
```

Modes:

- `none`: startup and fixture setup only; subtract this baseline when calculating per-operation costs.
- `json`: `JSON.parse`, providing a raw JSON decoding baseline.
- `any`: `MessagePack::Any.from_msgpack`.
- `read`: direct `IOUnpacker#read` without the `Any` wrapper.
- `node`: `IOUnpacker#read_node`.
- `node-any`: node construction followed by `Node#to_unpacker` and `Any` materialization.
- `schema`: the complete packed-byte `msgpack-schema` validation path.
- `decoded`: validation of an already decoded `MessagePack::Any`.

The tracer is always on, so totals include runtime startup and fixture setup. Subtract the `none` baseline and inspect call chains rather than treating raw process totals as per-operation costs. Do not use traced runs for timing. The resolver output truncates long call chains; logs and resolved tables remain available for further inspection.

The pinned tracer overrides `GC.malloc`, `GC.malloc_atomic`, and `GC.realloc`. Crystal 1.23-dev's stdlib versions also perform OOM checks that the tracer omits. This does not affect ordinary profiling, but the override is not behavior-identical and must remain profiling-only.

## Workloads

- `valid?` on an already decoded valid value, isolating schema traversal.
- Macro-generated typed `valid?` on the same decoded value.
- `validate` on an already decoded invalid value, including complete error construction.
- Decoding plus `valid?` for one valid encoded value.
- Decoding plus `validate` for one invalid encoded value.
- `valid_stream?` versus `valid_jsonl?` over 128 valid records.
- Stream validation plus typed deserialization over 128 valid records.
- Validator compilation from an already decoded schema.
- Validator construction from `Event`, including generation and compilation.
- Native schema generation from `Event`, using each library's own output.

The JSON and MessagePack values are built from the same data. The MessagePack schema is converted from the parsed JSON schema, so both validators compile identical keywords. All fixtures are checked before measurement, including successful typed deserialization of every stream record.

The generation case is not identical document construction: `msgpack-schema` emits `propertyNames` for the `Hash` property and the generators order the nilable `anyOf` branches differently. It measures the public native generation APIs rather than shared-schema construction.

Results are specific to the machine, Crystal version, schema, data shape, and input sizes. In particular, decoded-value cases measure the validators alone, while encoded and stream cases also include the different JSON and MessagePack parsers and representations.
