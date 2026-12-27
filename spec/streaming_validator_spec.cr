require "./spec_helper"

private def check_packed(schema, values) : Nil
  subject = validator(schema)
  values.each do |value|
    expected = subject.valid?(any(value))
    actual = subject.valid?(value.to_msgpack)
    actual.should(eq(expected), "schema #{schema}, value #{value.inspect}: expected #{expected}, got #{actual}")
  end
end

private def concatenate(*parts : Bytes) : Bytes
  io = IO::Memory.new
  parts.each { |part| io.write(part) }
  io.to_slice
end

private def random_value(random : Random, depth = 0) : MessagePack::Type
  case random.rand(depth >= 3 ? 7 : 9)
  when 0 then nil
  when 1 then random.next_bool
  when 2 then random.rand(-3_i64..3_i64)
  when 3 then random.rand(3)
  when 4 then random.rand(3).to_f64
  when 5 then {"a", "b", "abc", "é"}[random.rand(4)]
  when 6 then random.rand(2) == 0 ? "a".to_slice : "abc".to_slice
  when 7
    Array(MessagePack::Type).new(random.rand(4)) { random_value(random, depth + 1) }
  else
    hash = {} of MessagePack::Type => MessagePack::Type
    random.rand(4).times do |index|
      hash[{"a", "b", "abc"}[random.rand(3)]] = random_value(random, depth + 1)
      hash[index] = random_value(random, depth + 1) if random.rand(4) == 0
    end
    hash
  end
end

describe "streaming validation" do
  it "matches decoded validation for containers and scalar rules" do
    schema = {
      type:       "object",
      properties: {
        id:   {type: "integer", minimum: 0},
        name: {type: "string", minLength: 2, pattern: "^[a-z]"},
        tags: {type: "array", items: {type: "string"}, minItems: 1, maxItems: 3},
        note: {anyOf: [{type: "string"}, {type: "null"}]},
      },
      required:             ["id", "name", "tags"],
      additionalProperties: false,
    }
    check_packed(schema, [
      {id: 1, name: "ab", tags: ["a", "b"], note: nil},
      {id: 1, name: "ab", tags: ["a"], note: "x"},
      {id: -1, name: "ab", tags: ["a"], note: nil},
      {id: 1, name: "A", tags: ["a"], note: nil},
      {id: 1, name: "ab", tags: [] of String, note: nil},
      {id: 1, name: "ab", tags: ["a", "b", "c", "d"], note: nil},
      {id: 1, name: "ab", tags: [1], note: nil},
      {id: 1, name: "ab", tags: ["a"], note: 1},
      {name: "ab", tags: ["a"], note: nil},
      {id: 1, name: "ab", tags: ["a"], note: nil, extra: true},
    ])
  end

  it "falls back for unique items, combinators, patterns, and additional property schemas" do
    check_packed({type: "array", items: {type: "integer"}, uniqueItems: true}, [[1, 2], [1, 1]])
    check_packed({anyOf: [{type: "object", required: ["a"]}, {type: "object", required: ["b"]}]}, [{a: 1}, {b: 1}, {} of String => Int32])
    check_packed({type: "object", patternProperties: {"^x" => {type: "integer"}}}, [{"x" => 1}, {"x" => "bad"}])
    check_packed({type: "object", additionalProperties: {type: "integer"}}, [{"a" => 1}, {"a" => "bad"}])
  end

  it "uses the last value for duplicate known properties" do
    schema = {properties: {1 => {type: "integer"}}, required: [1]}
    subject = validator(schema)
    first = Bytes[0x82] + 1.to_msgpack + "bad".to_msgpack + 1.to_msgpack + 2.to_msgpack
    last = Bytes[0x82] + 1.to_msgpack + 2.to_msgpack + 1.to_msgpack + "bad".to_msgpack
    subject.valid?(first).should be_true
    subject.valid?(last).should be_false
    subject.valid?(any({1 => 2})).should be_true
  end

  it "uses the last value for duplicate additional properties" do
    subject = validator({additionalProperties: {type: "integer"}})
    first = Bytes[0x82, 0xa1, 0x61] + "bad".to_msgpack + Bytes[0xa1, 0x61] + 2.to_msgpack
    last = Bytes[0x82, 0xa1, 0x61] + 2.to_msgpack + Bytes[0xa1, 0x61] + "bad".to_msgpack
    subject.valid?(first).should be_true
    subject.valid?(last).should be_false
  end

  it "validates raw strings, enums, constants, negation, and conditions" do
    check_packed({type: "string", minLength: 2, maxLength: 4}, ["ab", "a", "abcde", "éé"])
    check_packed({enum: ["a", "b", 1]}, ["a", "b", "c", 1])
    check_packed({const: "a"}, ["a", "b"])
    check_packed({not: {const: "a"}}, ["a", "b"])
    check_packed({if: {const: "a"}, then: {const: "a"}, else: {const: "b"}}, ["a", "b", "c"])
  end

  it "matches UTF-8 patterns on raw bytes and rejects invalid encoding" do
    check_packed({type: "string", pattern: "^é+$"}, ["é", "éé", "e", String.new(Bytes[0xff])])
    check_packed({propertyNames: {pattern: "^[a-z]+$"}}, [{"abc" => 1}, {"ABC" => 1}])
  end

  it "distinguishes raw strings from binary values during uniqueness checks" do
    subject = validator({uniqueItems: true})
    subject.valid?(["a", "a"].to_msgpack).should be_false
    subject.valid?(["a", "a".to_slice].to_msgpack).should be_true
    subject.valid?(["a".to_slice, "a".to_slice].to_msgpack).should be_false
  end

  it "does not confuse binary keys with string property names" do
    subject = validator({properties: {"a" => true}, required: ["a"]})
    subject.valid?({"a".to_slice => 1}.to_msgpack).should be_false
    subject.valid?({"a" => 1}.to_msgpack).should be_true
  end

  it "checks property names without changing their string semantics" do
    check_packed({propertyNames: {type: "string", pattern: "^[a-z]+$"}, additionalProperties: false}, [
      {"abc" => 1},
      {"ABC" => 1},
      {"a".to_slice => 1},
    ])
  end

  it "counts distinct decoded properties when maps contain duplicates" do
    packed = Bytes[0x82, 0xa1, 0x61] + 1.to_msgpack + Bytes[0xa1, 0x61] + 2.to_msgpack
    validator({maxProperties: 1}).valid?(packed).should be_true
    validator({minProperties: 2}).valid?(packed).should be_false

    packed = Bytes[0x82, 0xa1, 0x61] + 1.to_msgpack + Bytes[0xc4, 0x01, 0x61] + 2.to_msgpack
    validator({maxProperties: 1}).valid?(packed).should be_false
  end

  it "deduplicates required names for streaming bitsets" do
    subject = validator({required: ["a", "a"]})
    subject.valid?({"a" => 1}.to_msgpack).should be_true
    subject.valid?({"b" => 1}.to_msgpack).should be_false
  end

  it "enforces the decoder nesting limit" do
    subject = validator({items: true})
    subject.valid?(Bytes.new(512, 0x91_u8) + 1.to_msgpack).should be_true
    subject.valid?(Bytes.new(513, 0x91_u8) + 1.to_msgpack).should be_false
  end

  it "validates recursive references" do
    subject = validator(Tree)
    check_packed(Tree, [Tree.new("root", [Tree.new("leaf")])])
    subject.valid?({"name" => "root", "children" => [{"name" => 1, "children" => [] of String, "parent" => nil}], "parent" => nil}.to_msgpack).should be_false
  end

  it "rejects nested extensions even when a schema accepts or skips their container" do
    packed = Bytes[0x91] + EXT
    validator(true).valid?(packed).should be_false
    validator({type: "array"}).valid?(packed).should be_false
    validator({type: "object"}).valid?(Bytes[0x81, 0xa1, 0x61] + EXT).should be_false
  end

  it "rejects empty, trailing, truncated, and corrupt input" do
    subject = validator({type: "integer"})
    subject.valid?(Bytes.empty).should be_false
    subject.valid?(concatenate(1.to_msgpack, 2.to_msgpack)).should be_false
    subject.valid?(Bytes[0xcd, 1]).should be_false
    subject.valid?(Bytes[0xc1]).should be_false
    subject.valid?(EXT).should be_false
  end

  it "validates concatenated records with one unpacker" do
    subject = validator({type: "object", properties: {id: {type: "integer"}}, required: ["id"], additionalProperties: false})
    good = concatenate({id: 1}.to_msgpack, {id: 2}.to_msgpack)
    bad = concatenate({id: 1}.to_msgpack, {id: "bad"}.to_msgpack, {id: 3}.to_msgpack)
    subject.valid_stream?(good).should be_true
    subject.valid_stream?(bad).should be_false
    subject.valid_stream?(Bytes.empty).should be_true
  end

  it "matches decoded predicates for deterministic random values" do
    schemas = [
      true,
      {type: "object"},
      {type: "array"},
      {items: {type: "integer"}},
      {uniqueItems: true},
      {properties: {"a" => {type: "integer"}, "b" => {type: "string", minLength: 2}}, required: ["a"], additionalProperties: false},
      {additionalProperties: {type: "string", minLength: 2}},
      {propertyNames: {type: "string", pattern: "^[a-z]+$"}},
      {anyOf: [{type: "null"}, {type: "string", maxLength: 3}, {type: "array", items: {type: "integer"}}]},
      {not: {const: "a"}},
    ]
    random = Random::PCG32.new(0x5eed_u64)
    schemas.each do |schema|
      subject = validator(schema)
      200.times do
        value = random_value(random)
        packed = value.to_msgpack
        expected = subject.valid?(MessagePack::Any.new(value))
        subject.valid?(packed).should(eq(expected), "schema #{schema}, value #{value.inspect}")
      end
    end
  end

  it "falls back for objects with more than 64 tracked properties" do
    properties = (0..65).to_h { |index| {index.to_s, {type: "integer"}} }
    required = (0..65).map(&.to_s)
    value = (0..65).to_h { |index| {index.to_s, index} }
    check_packed({properties: properties, required: required}, [value])
  end
end
