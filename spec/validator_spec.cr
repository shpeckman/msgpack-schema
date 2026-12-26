require "./spec_helper"

CASES = {
  "integer"           => { {type: "integer"}, [1, UInt64::MAX, Int64::MIN], [1.0, "1", nil] },
  "number"            => { {type: "number"}, [1, 1.5], ["1", true] },
  "string or null"    => { {type: ["string", "null"]}, ["a", nil], [1, Bytes[1]] },
  "binary"            => { {type: "binary"}, [Bytes[1]], ["a", [1]] },
  "enum"              => { {enum: [1, "a", nil]}, [1, "a", nil], [2, "b"] },
  "const"             => { {const: [1, 2]}, [[1, 2]], [[2, 1]] },
  "range"             => { {minimum: 1, exclusiveMaximum: 3}, [1, 2, 2.9, "x"], [0, 3, Float64::NAN] },
  "64-bit bounds"     => { {maximum: UInt64::MAX - 1}, [UInt64::MAX - 1], [UInt64::MAX] },
  "multipleOf"        => { {multipleOf: 3}, [9, 0], [10] },
  "characters"        => { {minLength: 2, maxLength: 2}, ["éé", Bytes[1, 2]], ["é", Bytes[1]] },
  "pattern"           => { {pattern: "^a"}, ["ab", 1], ["ba"] },
  "items"             => { {items: {type: "integer"}, minItems: 1}, [[1]], [["a"], [] of Int32] },
  "prefixItems"       => { {prefixItems: [{type: "string"}], items: {type: "integer"}}, [["a", 1]], [[1], ["a", "b"]] },
  "uniqueItems"       => { {uniqueItems: true}, [[1, 2]], [[1, 1]] },
  "unevaluatedItems"  => { {prefixItems: [true], contains: {const: 7}, unevaluatedItems: false}, [[7], [1, 7]], [[7, 2], [1, 7, 2]] },
  "dependentSchemas"  => { {dependentSchemas: {a: {required: ["b"]}}}, [{"b" => 1}, {"a" => 1, "b" => 1}], [{"a" => 1}] },
  "contains"          => { {contains: {const: 1}, maxContains: 1}, [[1, 2]], [[2], [1, 1]] },
  "propertyNames"     => { {propertyNames: {type: "integer"}}, [{1 => 2}], [{"a" => 2}] },
  "patternProperties" => { {patternProperties: {"^n": {type: "integer"}}}, [{"n" => 1}, {"x" => "a"}], [{"n" => "a"}] },
  "required"          => { {required: ["a"]}, [{"a" => nil}], [{"b" => 1}] },
  "closed map"        => { {properties: {a: true}, additionalProperties: false}, [{"a" => 1}], [{"b" => 1}, {1 => 1}] },
  "oneOf"             => { {oneOf: [{type: "integer"}, {minimum: 5}]}, [1], [6] },
  "not"               => { {not: {type: "null"}}, [1], [nil] },
  "conditional"       => { {if: {type: "integer"}, then: {minimum: 5}, else: {type: "string"}}, [5, "a"], [4, true] },
}

describe MessagePack::Schema::Validator do
  {% for name, parts in CASES %}
    it "checks {{ name.id }}" do
      subject = validator({{ parts[0] }})
      {% for value in parts[1] %}
        subject.validate(any({{ value }})).should be_empty
        subject.validate(({{ value }}).to_msgpack).should be_empty
      {% end %}
      {% for value in parts[2] %}
        subject.valid?(any({{ value }})).should be_false
        subject.validate(any({{ value }})).should_not be_empty
      {% end %}
    end
  {% end %}

  it "tracks unevaluatedItems through applicators" do
    v = validator({
      "$defs":          {pair: {prefixItems: [true, true]}},
      "$ref":           "#/$defs/pair",
      anyOf:            [{prefixItems: [true, true, {type: "string"}]}, true],
      if:               {minItems: 5},
      then:             {items: true},
      unevaluatedItems: {type: "boolean"},
    })
    v.valid?(any([1, 2])).should be_true
    v.valid?(any([1, 2, "a", true])).should be_true
    v.valid?(any([1, 2, "a", 4])).should be_false
    v.valid?(any([1, 2, 3, 4, 5])).should be_true

    error = v.validate(any([1, 2, 3])).first
    error.instance_location.should eq("/2")
    error.keyword.should eq("unevaluatedItems")
    error.message.should eq("Item 2 is not allowed")

    v = validator({prefixItems: [{items: true}], unevaluatedItems: false})
    v.valid?(any([[1, 2, 3]])).should be_true
    v.valid?(any([[1, 2, 3], 4])).should be_false
  end

  it "applies dependentSchemas to maps with keys of any type" do
    v = validator({
      dependentSchemas:      {1 => {properties: {"b" => {type: "string"}}}},
      properties:            {1 => true},
      unevaluatedProperties: false,
    })
    v.valid?(any({1 => 0, "b" => "x"})).should be_true
    v.valid?(any({"b" => "x"})).should be_false
    v.validate(any({1 => 0, "b" => 2})).map(&.instance_location).should eq(["/b"])
  end

  it "locates errors" do
    error = validator({properties: {a: {items: {type: "integer"}}}}).validate(any({"a" => [1, "x"]})).first
    error.instance_location.should eq("/a/1")
    error.keyword.should eq("type")
    error.message.should eq("Expected integer")
  end

  it "applies the arguments of a type's fields" do
    subject = validator(Constrained)
    subject.valid?(Constrained.new("bob", 4, Bytes[1, 2]).to_msgpack).should be_true
    subject.validate(Constrained.new("Bob", 11, Bytes[1]).to_msgpack).map(&.instance_location).uniq!.sort!
      .should eq(["/count", "/token", "/user_name"])
  end

  it "checks formats only when asked" do
    schema = {type: "integer", format: "Int8"}
    validator(schema).valid?(300.to_msgpack).should be_true
    validator(schema, assert_formats: true).valid?(300.to_msgpack).should be_false
    validator(schema, assert_formats: true).valid?(-128.to_msgpack).should be_true
  end

  it "reports unreadable bytes as an error" do
    subject = validator({type: "integer"})
    {Bytes.empty, Bytes[0xcd, 1], Bytes[1, 2], EXT}.each do |bytes|
      subject.validate(bytes).map(&.keyword).should eq(["parse"])
      subject.valid?(bytes).should be_false
    end
  end

  it "rejects invalid schemas" do
    { {type: "integr"}, {multipleOf: 0}, {pattern: "("}, {"$ref": "#/$defs/None"} }.each do |schema|
      expect_raises(MessagePack::Schema::InvalidSchemaError) { validator(schema) }
    end
  end
end

describe MessagePack::Schema::Registry do
  it "resolves references between schemas" do
    registry = MessagePack::Schema::Registry.new
    registry.add({"$id": "urn:a", items: {"$ref": "urn:b"}})
    registry.add({type: "integer"}, "urn:b")
    subject = registry.validator("urn:a")
    subject.valid?([1].to_msgpack).should be_true
    subject.valid?(["a"].to_msgpack).should be_false
  end

  it "keeps failing until a missing reference is added" do
    registry = MessagePack::Schema::Registry.new
    registry.add({"$id": "urn:a", items: {"$ref": "urn:b"}})
    2.times { expect_raises(MessagePack::Schema::InvalidSchemaError) { registry.validator("urn:a") } }
    registry.add({type: "integer"}, "urn:b")
    registry.validator("urn:a").valid?([1].to_msgpack).should be_true
  end
end
