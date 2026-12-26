require "./spec_helper"

macro it_describes(type, schema)
  it "describes {{ type }}" do
    ({{ type }}).msgpack_schema.raw.should eq(raw({{ schema }}))
  end
end

describe "Object.msgpack_schema" do
  it_describes Int32, {type: "integer", format: "Int32"}
  it_describes String, {type: "string"}
  it_describes Bool, {type: "boolean"}
  it_describes Nil, {type: "null"}
  it_describes Bytes, {type: "binary"}
  it_describes Color, {type: "integer", enum: [0, 1, 2]}
  it_describes Access, {type: "integer", minimum: 0, maximum: 7}
  it_describes Array(Bool), {type: "array", items: {type: "boolean"}}
  it_describes MessagePack::Any, {} of String => String
  it_describes Array(MessagePack::Type), {type: "array", items: {} of String => String}
  it_describes Union(Bool, Nil), {anyOf: [{type: "boolean"}, {type: "null"}]}
  it_describes Tuple(Bool, String), {type: "array", prefixItems: [{type: "boolean"}, {type: "string"}], minItems: 2}
  it_describes NamedTuple(a: Bool), {type: "object", properties: {a: {type: "boolean"}}, required: ["a"]}

  it "describes the keys of a hash" do
    schema = Hash(Bool, String).msgpack_schema
    schema["propertyNames"].raw.should eq(raw({type: "boolean"}))
    schema["additionalProperties"].raw.should eq(raw({type: "string"}))
  end

  it "places array fields at their ids" do
    schema = Point.msgpack_schema
    schema["type"].as_s.should eq("array")
    schema["prefixItems"].as_a.size.should eq(3)
    schema["prefixItems"][1].raw.should eq(raw({} of String => String))
    schema["minItems"].raw.should eq(raw(3))
  end

  it "closes strict types" do
    Closed.msgpack_schema["additionalProperties"].raw.should eq(raw(false))
  end

  it "applies field arguments" do
    properties = Constrained.msgpack_schema["properties"]
    properties["user_name"].raw.should eq(raw({
      type: "string", description: "Login name", pattern: "^[a-z]+$", minLength: 2, maxLength: 5,
    }))
    properties["count"]["multipleOf"].raw.should eq(raw(2))
    properties["token"]["type"].as_s.should eq("binary")
    properties.as_h.has_key?("hidden").should be_false
  end

  it "refuses to inline a type that contains itself" do
    expect_raises(ArgumentError, /contains itself/) { Tree.msgpack_schema }
  end
end

describe MessagePack::Schema do
  it "documents nested types as definitions" do
    document = MessagePack::Schema.document(Tree)
    document["$ref"].as_s.should eq("#/$defs/Tree")
    document["$defs"]["Tree"]["properties"]["children"]["items"].raw.should eq(raw({"$ref" => "#/$defs/Tree"}))
  end

  it "collects definitions under a custom prefix" do
    refs = MessagePack::Schema::Definitions.new("#/shapes/")
    Array(Tree).msgpack_schema(refs)["items"].raw.should eq(raw({"$ref" => "#/shapes/Tree"}))
    refs.resolve.keys.should eq(["Tree"])
  end

  it "validates what to_msgpack writes and reads it back" do
    packed = Everything.sample.to_msgpack
    validator(Everything, assert_formats: true).validate(packed).should be_empty
    validator(MessagePack::Schema.document(Everything)).validate(packed).should be_empty

    read = Everything.from_msgpack(packed)
    read.to_msgpack.should eq(packed)
    read.big.should eq(UInt64::MAX)
    read.access.should eq(Access::Read | Access::Admin)
    read.codes.should eq({-1 => "a", 70_000 => "b"})
  end

  it "survives being packed itself" do
    document = MessagePack::Schema.document(Everything)
    validator(document.to_msgpack).valid?(Everything.sample.to_msgpack).should be_true
  end

  it "accepts null and absence for a field with a default" do
    schema = validator(Retry)
    [{} of String => Int32, {"retries" => nil}, {"retries" => 1}].each do |value|
      schema.validate(value.to_msgpack).should be_empty
      Retry.from_msgpack(value.to_msgpack)
    end
    schema.valid?({"retries" => "a"}.to_msgpack).should be_false
  end
end
