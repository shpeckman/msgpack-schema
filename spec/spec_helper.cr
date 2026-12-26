require "spec"
require "../src/msgpack-schema"

enum Color
  Red
  Green
  Blue
end

@[Flags]
enum Access
  Read
  Write
  Admin
end

class Tree
  include MessagePack::Serializable

  getter name : String
  getter children : Array(Tree)
  getter parent : Tree?

  def initialize(@name, @children = [] of Tree, @parent = nil)
  end
end

struct Point
  include MessagePack::ArraySerializable

  @[MessagePack::Field(id: 0)]
  getter x : Int32

  @[MessagePack::Field(id: 2)]
  getter label : String?

  def initialize(@x, @label = nil)
  end
end

struct Closed
  include MessagePack::Serializable
  include MessagePack::Serializable::Strict

  getter id : Int32

  def initialize(@id)
  end
end

struct Everything
  include MessagePack::Serializable

  getter color : Color
  getter access : Access
  getter data : Bytes
  getter codes : Hash(Int32, String)
  getter big : UInt64
  getter small : Int8
  getter ratio : Float64
  getter? flag : Bool
  getter pair : Tuple(Int32, String)
  getter named : NamedTuple(a: Int32, b: String)
  getter either : Int32 | String
  getter at : Time
  getter point : Point
  getter tree : Tree
  getter note : String?
  getter retries : Int32 = 3

  def initialize(@color, @access, @data, @codes, @big, @small, @ratio, @flag, @pair, @named, @either, @at, @point, @tree, @note = nil)
  end

  def self.sample : self
    new(
      Color::Blue, Access::Read | Access::Admin, Bytes[0, 255, 128], {-1 => "a", 70_000 => "b"},
      UInt64::MAX, Int8::MIN, 1.5, true, {1, "one"}, {a: 1, b: "two"}, "either",
      Time.utc(2026, 1, 2, 3, 4, 5), Point.new(4, "p"), Tree.new("root", [Tree.new("leaf")])
    )
  end
end

struct Retry
  include MessagePack::Serializable

  getter retries : Int32 = 3
end

struct Constrained
  include MessagePack::Serializable

  @[MessagePack::Field(key: "user_name", description: "Login name", pattern: "^[a-z]+$", min_length: 2, max_length: 5)]
  getter name : String

  @[MessagePack::Field(minimum: 1, maximum: 10, multiple_of: 2)]
  getter count : Int32

  @[MessagePack::Field(min_length: 2)]
  getter token : Bytes

  @[MessagePack::Field(ignore: true)]
  getter hidden : Int32 = 0

  def initialize(@name, @count, @token)
  end
end

def any(value) : MessagePack::Any
  MessagePack::Any.from_msgpack(value.to_msgpack)
end

def validator(schema, assert_formats = false) : MessagePack::Schema::Validator
  MessagePack::Schema::Validator.new(schema, assert_formats: assert_formats)
end

# Bytes of a timestamp extension value, which the shard cannot read.
EXT = Bytes[0xd6, 0xff, 0, 0, 0, 1]

# `MessagePack::Any#==` does not compare two `Any`, so specs compare what they hold.
def raw(value) : MessagePack::Type
  any(value).raw
end
