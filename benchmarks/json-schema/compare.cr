require "benchmark"
require "json"
require "msgpack-schema"
require "json-schema"

struct Event
  include JSON::Serializable
  include MessagePack::Serializable

  getter id : Int64
  getter name : String
  getter active : Bool
  getter score : Float64
  getter tags : Array(String)
  getter metadata : Hash(String, String)
  getter note : String?

  def initialize(@id, @name, @active, @score, @tags, @metadata, @note = nil)
  end
end

private def to_msgpack_any(value : JSON::Any) : MessagePack::Any
  case raw = value.raw
  when Array(JSON::Any)
    MessagePack::Any.new(raw.map { |item| to_msgpack_any(item).raw })
  when Hash(String, JSON::Any)
    converted = {} of MessagePack::Type => MessagePack::Type
    raw.each { |key, item| converted[key] = to_msgpack_any(item).raw }
    MessagePack::Any.new(converted)
  else
    MessagePack::Any.new(raw)
  end
end

private def invalid_value : JSON::Any
  value = JSON.parse(VALID_JSON_TEXT)
  hash = value.as_h
  hash["id"] = JSON::Any.new(-1_i64)
  hash["name"] = JSON::Any.new("")
  hash["score"] = JSON::Any.new(-1.0)
  hash["tags"] = JSON::Any.new([] of JSON::Any)
  hash["metadata"] = JSON::Any.new({} of String => JSON::Any)
  hash["note"] = JSON::Any.new(42_i64)
  hash["unexpected"] = JSON::Any.new(false)
  value
end

private def msgpack_stream(events : Array(Event)) : Bytes
  io = IO::Memory.new
  events.each &.to_msgpack(io)
  io.to_slice
end

private def jsonl_stream(events : Array(Event)) : String
  String.build do |io|
    events.each do |event|
      event.to_json(io)
      io << '\n'
    end
  end
end

module Sink
  @@bool = false
  @@number = 0_i64
  @@event : Event? = nil
  @@json_validator : JSON::Schema::Validator? = nil
  @@msgpack_validator : MessagePack::Schema::Validator? = nil
  @@json : JSON::Any? = nil
  @@msgpack : MessagePack::Any? = nil

  def self.keep(value : Bool) : Nil
    @@bool = value
  end

  def self.keep(value : Int) : Nil
    @@number = value.to_i64
  end

  def self.keep(value : Event) : Nil
    @@event = value
  end

  def self.keep(value : JSON::Schema::Validator) : Nil
    @@json_validator = value
  end

  def self.keep(value : MessagePack::Schema::Validator) : Nil
    @@msgpack_validator = value
  end

  def self.keep(value : JSON::Any) : Nil
    @@json = value
  end

  def self.keep(value : MessagePack::Any) : Nil
    @@msgpack = value
  end
end

SCHEMA_TEXT = <<-JSON
{"type":"object","properties":{"id":{"type":"integer","minimum":0,"maximum":1000000000},"name":{"type":"string","minLength":3,"maxLength":64,"pattern":"^sensor-[0-9]+$"},"active":{"type":"boolean"},"score":{"type":"number","minimum":0,"maximum":1000000000},"tags":{"type":"array","items":{"type":"string","minLength":1},"minItems":1,"maxItems":8,"uniqueItems":true},"metadata":{"type":"object","propertyNames":{"type":"string","pattern":"^[a-z-]+$"},"additionalProperties":{"type":"string","minLength":1},"minProperties":1,"maxProperties":4},"note":{"anyOf":[{"type":"string","maxLength":128},{"type":"null"}]}},"required":["id","name","active","score","tags","metadata"],"additionalProperties":false}
JSON

EVENT = Event.new(
  42_i64,
  "sensor-42",
  true,
  21.5,
  ["alpha", "beta"],
  {"region" => "eu-west", "tier" => "production"},
  "normal"
)
EVENTS = Array.new(128) do |index|
  Event.new(
    index.to_i64,
    "sensor-#{index}",
    index.even?,
    index * 0.25,
    ["alpha", "beta-#{index % 7}"],
    {"region" => "eu-west", "tier" => "tier-#{index % 3}"},
    index % 4 == 0 ? "normal" : nil
  )
end

VALID_JSON_TEXT     = EVENT.to_json
VALID_MSGPACK       = EVENT.to_msgpack
VALID_JSON_VALUE    = JSON.parse(VALID_JSON_TEXT)
VALID_MSGPACK_VALUE = MessagePack::Any.from_msgpack(VALID_MSGPACK)

INVALID_JSON_VALUE    = invalid_value
INVALID_JSON_TEXT     = INVALID_JSON_VALUE.to_json
INVALID_MSGPACK_VALUE = to_msgpack_any(INVALID_JSON_VALUE)
INVALID_MSGPACK       = INVALID_MSGPACK_VALUE.to_msgpack

JSONL          = jsonl_stream(EVENTS)
MSGPACK_STREAM = msgpack_stream(EVENTS)

JSON_SCHEMA             = JSON.parse(SCHEMA_TEXT)
MSGPACK_SCHEMA          = to_msgpack_any(JSON_SCHEMA)
JSON_VALIDATOR          = JSON::Schema::Validator.new(JSON_SCHEMA)
MSGPACK_VALIDATOR       = MessagePack::Schema::Validator.new(MSGPACK_SCHEMA)
TYPED_JSON_VALIDATOR    = JSON::Schema::Validator.new(Event)
TYPED_MSGPACK_VALIDATOR = MessagePack::Schema::Validator.new(Event)

QUICK       = ARGV.includes?("--quick")
REVERSE     = ARGV.includes?("--reverse")
WARMUP      = QUICK ? 250.milliseconds : 2.seconds
CALCULATION = QUICK ? 500.milliseconds : 5.seconds
FILTER      = ARGV.find(&.starts_with?("--case=")).try do |argument|
  argument.split('=', 2)[1].downcase
end

private def compare(title : String, msgpack : Proc(Nil), json : Proc(Nil)) : Nil
  if filter = FILTER
    return unless title.downcase.includes?(filter)
  end

  puts "\n#{title}"
  Benchmark.ips(calculation: CALCULATION, warmup: WARMUP) do |job|
    if REVERSE
      job.report("json-schema", &json)
      job.report("msgpack-schema", &msgpack)
    else
      job.report("msgpack-schema", &msgpack)
      job.report("json-schema", &json)
    end
  end
end

private def check_typed_streams : Nil
  expected_ids = EVENTS.sum(&.id)

  json_count = 0
  json_ids = 0_i64
  JSON_VALIDATOR.each_jsonl(JSONL, as: Event) do |line|
    if event = line.value
      json_count += 1
      json_ids &+= event.id
    end
  end
  raise "typed JSONL decoding failed" unless json_count == EVENTS.size && json_ids == expected_ids

  msgpack_count = 0
  msgpack_ids = 0_i64
  MSGPACK_VALIDATOR.each_record(MSGPACK_STREAM, as: Event) do |record|
    if event = record.value
      msgpack_count += 1
      msgpack_ids &+= event.id
    end
  end
  raise "typed MessagePack decoding failed" unless msgpack_count == EVENTS.size && msgpack_ids == expected_ids
end

private def check_fixtures : Nil
  raise "valid JSON value rejected" unless JSON_VALIDATOR.valid?(VALID_JSON_VALUE)
  raise "valid MessagePack value rejected" unless MSGPACK_VALIDATOR.valid?(VALID_MSGPACK_VALUE)
  raise "valid MessagePack value rejected by typed validator" unless TYPED_MSGPACK_VALIDATOR.valid?(VALID_MSGPACK_VALUE)
  raise "invalid JSON value accepted" if JSON_VALIDATOR.validate(INVALID_JSON_VALUE).empty?
  raise "invalid MessagePack value accepted" if MSGPACK_VALIDATOR.validate(INVALID_MSGPACK_VALUE).empty?
  raise "JSONL stream rejected" unless JSON_VALIDATOR.valid_jsonl?(JSONL)
  raise "MessagePack stream rejected" unless MSGPACK_VALIDATOR.valid_stream?(MSGPACK_STREAM)
  check_typed_streams
end

private def git_output(path : String, arguments : Array(String)) : String?
  output = IO::Memory.new
  status = Process.run("git", ["-C", path] + arguments, output: output, error: IO::Memory.new)
  status.success? ? output.to_s.strip : nil
end

private def source_state(path : String) : String
  return "unknown (no Git metadata)" unless File.exists?(File.join(path, ".git"))
  revision = git_output(path, ["rev-parse", "--short=12", "HEAD"]) || return "unknown"
  changes = git_output(path, ["status", "--porcelain"]) || return revision
  "#{revision}#{changes.empty? ? "" : "+dirty"}"
end

private def shard_version(path : String) : String
  File.each_line(File.join(path, "shard.yml")) do |line|
    return line.split(':', 2)[1].strip if line.starts_with?("version:")
  end
  "unknown"
end

MSGPACK_SOURCE     = File.expand_path("../..", __DIR__)
JSON_SOURCE        = File.expand_path("../../../json-schema", __DIR__)
MSGPACK_DEPENDENCY = File.join(__DIR__, "lib/msgpack")

check_fixtures

puts "Crystal #{Crystal::VERSION} | LLVM #{Crystal::LLVM_VERSION} | #{EVENTS.size} stream records | warmup #{WARMUP.total_seconds}s | calculation #{CALCULATION.total_seconds}s"
puts "Sources: msgpack-schema #{source_state(MSGPACK_SOURCE)} | json-schema #{source_state(JSON_SOURCE)} | msgpack-crystal #{shard_version(MSGPACK_DEPENDENCY)}"
puts "Order: #{REVERSE ? "json-schema first" : "msgpack-schema first"}"
puts "Single record: #{VALID_JSON_TEXT.bytesize} JSON bytes, #{VALID_MSGPACK.size} MessagePack bytes"
puts "Stream: #{JSONL.bytesize} JSONL bytes, #{MSGPACK_STREAM.size} MessagePack bytes"

compare("Decoded value: valid? (valid input)",
  -> { Sink.keep(MSGPACK_VALIDATOR.valid?(VALID_MSGPACK_VALUE)) },
  -> { Sink.keep(JSON_VALIDATOR.valid?(VALID_JSON_VALUE)) }
)

compare("Typed decoded value: valid? (valid input)",
  -> { Sink.keep(TYPED_MSGPACK_VALIDATOR.valid?(VALID_MSGPACK_VALUE)) },
  -> { Sink.keep(TYPED_JSON_VALIDATOR.valid?(VALID_JSON_VALUE)) }
)

compare("Decoded value: validate (invalid input, all errors)",
  -> { Sink.keep(MSGPACK_VALIDATOR.validate(INVALID_MSGPACK_VALUE).size) },
  -> { Sink.keep(JSON_VALIDATOR.validate(INVALID_JSON_VALUE).size) }
)

compare("Encoded value: decode + valid? (valid input)",
  -> { Sink.keep(MSGPACK_VALIDATOR.valid?(VALID_MSGPACK)) },
  -> { Sink.keep(JSON_VALIDATOR.valid?(JSON.parse(VALID_JSON_TEXT))) }
)

compare("Encoded value: decode + validate (invalid input, all errors)",
  -> { Sink.keep(MSGPACK_VALIDATOR.validate(INVALID_MSGPACK).size) },
  -> { Sink.keep(JSON_VALIDATOR.validate(JSON.parse(INVALID_JSON_TEXT)).size) }
)

compare("Stream: valid_stream? / valid_jsonl? (#{EVENTS.size} valid records)",
  -> { Sink.keep(MSGPACK_VALIDATOR.valid_stream?(MSGPACK_STREAM)) },
  -> { Sink.keep(JSON_VALIDATOR.valid_jsonl?(JSONL)) }
)

compare("Stream: validate + typed deserialization (#{EVENTS.size} valid records)",
  -> {
    count = 0
    MSGPACK_VALIDATOR.each_record(MSGPACK_STREAM, as: Event) do |record|
      if event = record.value
        Sink.keep(event)
        count += 1
      end
    end
    Sink.keep(count)
  },
  -> {
    count = 0
    JSON_VALIDATOR.each_jsonl(JSONL, as: Event) do |line|
      if event = line.value
        Sink.keep(event)
        count += 1
      end
    end
    Sink.keep(count)
  }
)

compare("Validator compilation from a decoded schema",
  -> { Sink.keep(MessagePack::Schema::Validator.new(MSGPACK_SCHEMA)) },
  -> { Sink.keep(JSON::Schema::Validator.new(JSON_SCHEMA)) }
)

compare("Validator construction from Event",
  -> { Sink.keep(MessagePack::Schema::Validator.new(Event)) },
  -> { Sink.keep(JSON::Schema::Validator.new(Event)) }
)

compare("Native schema generation from Event (library-specific output)",
  -> { Sink.keep(MessagePack::Schema.document(Event)) },
  -> { Sink.keep(JSON::Schema.document(Event)) }
)
