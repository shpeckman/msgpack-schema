require "allocations_tracer"
require "json"
require "msgpack-schema"

VALUE = {
  id:       42_i64,
  name:     "sensor-42",
  active:   true,
  score:    21.5,
  tags:     ["alpha", "beta"],
  metadata: {region: "eu-west", tier: "production"},
  note:     "normal",
}

SCHEMA = {
  type:       "object",
  properties: {
    id:     {type: "integer", minimum: 0, maximum: 1_000_000_000},
    name:   {type: "string", minLength: 3, maxLength: 64, pattern: "^sensor-[0-9]+$"},
    active: {type: "boolean"},
    score:  {type: "number", minimum: 0, maximum: 1_000_000_000},
    tags:   {
      type:        "array",
      items:       {type: "string", minLength: 1},
      minItems:    1,
      maxItems:    8,
      uniqueItems: true,
    },
    metadata: {
      type:                 "object",
      propertyNames:        {type: "string", pattern: "^[a-z-]+$"},
      additionalProperties: {type: "string", minLength: 1},
      minProperties:        1,
      maxProperties:        4,
    },
    note: {anyOf: [{type: "string", maxLength: 128}, {type: "null"}]},
  },
  required:             ["id", "name", "active", "score", "tags", "metadata"],
  additionalProperties: false,
}

PACKED    = VALUE.to_msgpack
JSON_TEXT = VALUE.to_json
VALIDATOR = MessagePack::Schema::Validator.new(SCHEMA)
DECODED   = MessagePack::Any.from_msgpack(PACKED)

module TraceSink
  @@json : JSON::Any? = nil
  @@any : MessagePack::Any? = nil
  @@node : MessagePack::Node? = nil
  @@raw : MessagePack::Type = nil
  @@bool = false

  def self.keep(value : JSON::Any) : Nil
    @@json = value
  end

  def self.keep(value : MessagePack::Any) : Nil
    @@any = value
  end

  def self.keep(value : MessagePack::Node) : Nil
    @@node = value
  end

  def self.keep(value : MessagePack::Type) : Nil
    @@raw = value
  end

  def self.keep(value : Bool) : Nil
    @@bool = value
  end
end

private def trace_json(iterations : Int32) : Nil
  iterations.times { TraceSink.keep(JSON.parse(JSON_TEXT)) }
end

private def trace_any(iterations : Int32) : Nil
  iterations.times { TraceSink.keep(MessagePack::Any.from_msgpack(PACKED)) }
end

private def trace_read(iterations : Int32) : Nil
  iterations.times { TraceSink.keep(MessagePack::IOUnpacker.new(PACKED).read) }
end

private def trace_node(iterations : Int32) : Nil
  iterations.times { TraceSink.keep(MessagePack::IOUnpacker.new(PACKED).read_node) }
end

private def trace_node_any(iterations : Int32) : Nil
  iterations.times do
    node = MessagePack::IOUnpacker.new(PACKED).read_node
    TraceSink.keep(MessagePack::Any.new(node.to_unpacker.read))
  end
end

private def trace_schema(iterations : Int32) : Nil
  iterations.times { TraceSink.keep(VALIDATOR.valid?(PACKED)) }
end

private def trace_decoded(iterations : Int32) : Nil
  iterations.times { TraceSink.keep(VALIDATOR.valid?(DECODED)) }
end

mode = ARGV[0]? || abort("usage: trace MODE [ITERATIONS]\nmodes: none json any read node node-any schema decoded")
iterations = ARGV[1]?.try(&.to_i?) || 1000
abort("iterations must be positive") unless iterations > 0
abort("fixture rejected") unless VALIDATOR.valid?(DECODED)

case mode
when "none"     then nil
when "json"     then trace_json(iterations)
when "any"      then trace_any(iterations)
when "read"     then trace_read(iterations)
when "node"     then trace_node(iterations)
when "node-any" then trace_node_any(iterations)
when "schema"   then trace_schema(iterations)
when "decoded"  then trace_decoded(iterations)
else                 abort("unknown mode: #{mode}")
end
