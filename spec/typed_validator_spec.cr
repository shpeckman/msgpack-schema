require "./spec_helper"

struct IntegerStringConverter
  def self.to_msgpack(value : String, packer : MessagePack::Packer) : Nil
    value.to_i.to_msgpack(packer)
  end

  def self.from_msgpack(pull : MessagePack::Unpacker) : String
    pull.read_int.to_s
  end
end

struct HandWrittenChild
  include MessagePack::Serializable

  def self.msgpack_schema
    {type: "string", maxLength: 1}
  end
end

struct HandWrittenParent
  include MessagePack::Serializable

  getter child : HandWrittenChild

  def initialize(@child)
  end
end

struct OverriddenValue
  include MessagePack::Serializable

  @[MessagePack::Field(converter: IntegerStringConverter, type: "string")]
  getter value : String

  def initialize(@value)
  end
end

struct DigitName
  include MessagePack::Serializable

  @[MessagePack::Field(pattern: "^[0-9]+$")]
  getter name : String

  def initialize(@name)
  end
end

private def check_typed(type : T.class, values : Array(MessagePack::Any)) forall T
  typed = MessagePack::Schema::Validator.new(T)
  generic = MessagePack::Schema::Validator.new(MessagePack::Schema.document(T))
  values.each do |value|
    expected = generic.valid?(value)
    typed.valid?(value).should(eq(expected), "#{T} decoded value #{value.inspect}")
    typed.valid?(value.to_msgpack).should(eq(expected), "#{T} packed value #{value.inspect}")
    typed.validate(value).map(&.to_s).should eq(generic.validate(value).map(&.to_s))
  end
end

describe "typed validators" do
  it "validates keyed objects and all field constraints" do
    check_typed(Constrained, [
      any(Constrained.new("abc", 4, Bytes[1, 2])),
      any({name: "A", count: 4, token: Bytes[1, 2]}),
      any({name: "a", count: 4, token: Bytes[1, 2]}),
      any({name: "abcdef", count: 4, token: Bytes[1, 2]}),
      any({name: "abc", count: 0, token: Bytes[1, 2]}),
      any({name: "abc", count: 3, token: Bytes[1, 2]}),
      any({name: "abc", count: 12, token: Bytes[1, 2]}),
      any({name: "abc", count: 4, token: Bytes[1]}),
      any({name: "abc", count: 4}),
      any({name: "abc", count: 4, token: Bytes[1, 2], retries: nil}),
    ])
  end

  it "validates strict objects and positional serializable types" do
    check_typed(Closed, [any(Closed.new(1)), any({id: "bad"}), any({id: 1, extra: true}), any({} of String => String)])
    check_typed(Point, [
      any(Point.new(4, "p")),
      any(Point.new(4)),
      any({4, "p", "extra"}),
      any(["bad", "p"]),
      any({4}),
    ])
  end

  it "validates recursive and heterogeneous generated schemas" do
    check_typed(Tree, [
      any(Tree.new("root", [Tree.new("leaf")])),
      any({name: "root", children: [{name: 1, children: [] of Tree, parent: nil}], parent: nil}),
      any({name: "root", children: [] of Tree, parent: nil}),
    ])
    check_typed(Everything, [any(Everything.sample)])
  end

  it "keeps compiled patterns isolated by type" do
    check_typed(Constrained, [any(Constrained.new("abc", 4, Bytes[1, 2])), any(Constrained.new("123", 4, Bytes[1, 2]))])
    check_typed(DigitName, [any(DigitName.new("123")), any(DigitName.new("abc"))])
  end

  it "falls back for converters and type overrides" do
    check_typed(OverriddenValue, [any(OverriddenValue.new("42")), any({value: "anything"}), any({value: nil})])
  end

  it "falls back for handwritten nested schemas" do
    check_typed(HandWrittenParent, [any({child: "a"}), any({child: "ab"}), any({child: 1})])
  end

  it "validates primitive and collection types" do
    check_typed(String, [any("a"), any(""), any(1)])
    check_typed(Bytes, [any(Bytes[1]), any("a"), any(1)])
    check_typed(Int32, [any(1), any(1.0), any("1")])
    check_typed(Float64, [any(1), any(1.5), any("1")])
    check_typed(Color, [any(0), any(2), any(3), any("Red")])
    check_typed(Access, [any(0), any(7), any(8), any(-1)])
    check_typed(Array(Int32), [any([1, 2]), any([1, "bad"]), any(1)])
    check_typed(Hash(String, Int32), [any({"a" => 1}), any({"a" => "bad"}), any({1 => 1})])
    check_typed(Tuple(Int32, String), [any([1, "a"]), any([1]), any(["bad", "a"])])
    check_typed(NamedTuple(a: Int32, b: String), [any({a: 1, b: "x"}), any({a: 1}), any({a: "bad", b: "x"})])
  end
end
