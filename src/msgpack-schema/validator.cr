require "uri"

module MessagePack::Schema
  # Raised when a schema is malformed or references a schema the registry does not hold.
  class InvalidSchemaError < Exception
  end

  # A single failure reported by `Validator#validate`.
  struct Error
    # JSON Pointer to the failing value inside the validated instance; empty for the root.
    getter instance_location : String
    # Absolute URI of the failing schema keyword.
    getter schema_location : String
    # Name of the failing keyword, such as `"required"` or `"type"`.
    getter keyword : String
    getter message : String

    def initialize(@instance_location : String, @schema_location : String, @keyword : String, @message : String)
    end

    # Appends `/path: message`.
    def to_s(io : IO) : Nil
      io << (@instance_location.empty? ? "/" : @instance_location) << ": " << @message
    end
  end

  # Holds schema documents by URI and compiles validators from them.
  #
  # Every `$ref` resolves against the documents in the registry; nothing is fetched.
  #
  # ```
  # registry = MessagePack::Schema::Registry.new
  # registry.add({"$id": "https://example.com/a", type: "string"})
  # registry.validator("https://example.com/a").valid?(MessagePack::Any.new("x")) # => true
  # ```
  class Registry
    @resources = {} of String => {String, Type}
    @rules = {} of String => Rule

    # Returns `true` when `format` is asserted rather than treated as an annotation.
    getter? assert_formats : Bool

    # Creates an empty registry; *assert_formats* makes `format` fail on malformed values.
    #
    # Asserted formats: `date-time`, `date`, `time`, `email`, `uri`, `uri-reference`, `uuid`,
    # `ipv4`, `ipv6`, `hostname` and `regex` for strings, `Int8` to `Int64` and `UInt8` to
    # `UInt64` for integers. Other formats are ignored.
    def initialize(@assert_formats : Bool = false)
    end

    # Creates a registry holding the same documents as *other*.
    def initialize(other : Registry, @assert_formats : Bool = other.assert_formats?)
      @resources = other.@resources.dup
    end

    # Adds the document *schema* under *uri*, or under its `$id` when *uri* is `nil`.
    #
    # *schema* is a `MessagePack::Any`, packed `Bytes`, or anything with `#to_msgpack`, such
    # as a named tuple. Raises `InvalidSchemaError` when there is neither a *uri* nor an `$id`.
    def add(schema, uri : String? = nil) : self
      root = Schema.raw(schema)
      base = uri || Schema.id(root) || raise InvalidSchemaError.new("Schema has no $id and no uri was given")
      base = Schema.strip_fragment(base)
      @resources[base] = {base, root}
      index(root, base, top: true)
      @rules.clear
      self
    end

    # Returns `true` when a document is registered under *uri*.
    def includes?(uri : String) : Bool
      @resources.has_key?(Schema.strip_fragment(uri))
    end

    # Returns a validator for the schema at *uri*, which may carry a JSON Pointer or `$anchor` fragment.
    #
    # Raises `InvalidSchemaError` when the schema, or any schema it references, is missing or malformed.
    def validator(uri : String) : Validator
      Validator.new(resolve(uri))
    rescue ex
      # Rules left half built must not be found by the next call.
      @rules.clear
      raise ex
    end

    protected def resolve(uri : String) : Rule
      document, _, fragment = uri.partition('#')
      if fragment.empty? || fragment.starts_with?('/')
        base, root = @resources[document]? || raise InvalidSchemaError.new("Unknown schema #{document}")
        compile(Schema.pointer(root, fragment, uri), base, "#{document}##{fragment}")
      else
        base, schema = @resources[uri]? || raise InvalidSchemaError.new("Unknown anchor #{uri}")
        compile(schema, base, uri)
      end
    end

    protected def compile(schema : Type, base : String, location : String) : Rule
      @rules[location]? || begin
        rule = Rule.new(location)
        # Stored before it is built, so a schema that references itself finds it.
        @rules[location] = rule
        rule.build(self, schema, base)
        rule
      end
    end

    private SCHEMA_MAPS   = {"$defs", "definitions", "properties", "patternProperties", "dependentSchemas"}
    private SCHEMA_LISTS  = {"allOf", "anyOf", "oneOf", "prefixItems", "items"}
    private SCHEMA_SINGLE = {"items", "additionalProperties", "unevaluatedProperties", "unevaluatedItems",
                             "contains", "propertyNames", "not", "if", "then", "else"}

    # Records embedded `$id` resources and `$anchor`s.
    private def index(schema : Type, base : String, top = false) : Nil
      return unless schema.is_a?(Hash)
      if !top && (id = Schema.id(schema))
        base = Schema.strip_fragment(Schema.resolve_uri(base, id))
        @resources[base] = {base, schema}
      end
      if anchor = schema["$anchor"]?.as?(String)
        @resources["#{base}##{anchor}"] = {base, schema}
      end
      schema.each do |key, value|
        if value.is_a?(Hash) && SCHEMA_MAPS.includes?(key)
          value.each_value { |sub| index(sub, base) }
        elsif value.is_a?(Array) && SCHEMA_LISTS.includes?(key)
          value.each { |sub| index(sub, base) }
        elsif SCHEMA_SINGLE.includes?(key)
          index(value, base)
        end
      end
    end
  end

  # Checks MessagePack values against a compiled schema.
  class Validator
    protected def initialize(@rule : Rule)
    end

    protected def initialize
      @rule = Rule.new("urn:msgpack-schema:typed")
    end

    # Returns a validator for the standalone schema *schema*, in any form `Registry#add` takes.
    #
    # Raises `InvalidSchemaError` when *schema* is malformed or references other documents.
    #
    # ```
    # MessagePack::Schema::Validator.new({type: "binary", maxLength: 16})
    # ```
    def self.new(schema, assert_formats : Bool = false) : Validator
      root = Schema.raw(schema)
      uri = Schema.id(root) || "urn:msgpack-schema:root"
      Registry.new(assert_formats).add(Any.new(root), uri).validator(uri)
    end

    # Returns a validator for the schema generated from *type*, see `Schema.document`.
    #
    # ```
    # MessagePack::Schema::Validator.new(Array(Int32)).valid?([1, 2].to_msgpack) # => true
    # ```
    def self.new(type : T.class, assert_formats : Bool = false) : Validator forall T
      return new(Schema.document(type), assert_formats) if assert_formats
      {% if ([T] + T.ancestors).any? { |owner| owner != ::Object && owner.class.methods.any? { |method| method.name.stringify == "msgpack_schema" } } ||
              T.instance_vars.any? { |ivar| (ann = ivar.annotation(::MessagePack::Field)) && (ann[:converter] || ann[:type]) } %}
        return new(Schema.document(type), assert_formats)
      {% end %}
      TypedValidator(T).new
    end

    # Returns every failure of *value*; empty when *value* is valid.
    def validate(value : Any) : Array(Error)
      errors = [] of Error
      @rule.check(value.raw, Path.new, errors, nil)
      errors
    end

    # Returns `true` when *value* is valid.
    def valid?(value : Any) : Bool
      @rule.check(value.raw, Path::NONE, nil, nil)
    end

    protected def valid_unpacker(pull : MessagePack::Unpacker) : Bool
      @rule.valid_pull(pull)
    end
  end

  protected def self.id(schema : Type) : String?
    schema["$id"]?.as?(String) if schema.is_a?(Hash)
  end

  protected def self.strip_fragment(uri : String) : String
    uri.partition('#')[0]
  end

  protected def self.resolve_uri(base : String, ref : String) : String
    return "#{strip_fragment(base)}#{ref}" if ref.starts_with?('#')
    return ref if ref.matches?(/\A[A-Za-z][A-Za-z0-9+.\-]*:/)
    URI.parse(base).resolve(ref).to_s
  end

  # Returns the JSON Pointer token of a map key or an array index.
  protected def self.token(key : Type) : String
    case key
    when String, Int then key.to_s.gsub('~', "~0").gsub('/', "~1")
    else                  key.inspect.gsub('~', "~0").gsub('/', "~1")
    end
  end

  protected def self.pointer(root : Type, fragment : String, uri : String) : Type
    return root if fragment.empty?
    fragment.lchop('/').split('/').reduce(root) do |schema, raw|
      token = URI.decode(raw).gsub("~1", "/").gsub("~0", "~")
      found = case schema
              when Hash  then schema.fetch(token) { token.to_i64?.try { |key| schema[key]? } }
              when Array then token.to_i?.try { |index| schema[index]? }
              end
      # `false` is a schema.
      raise InvalidSchemaError.new("Unresolvable reference #{uri}") if found.nil?
      found
    end
  end

  # Location in the instance as a stack of map keys and array indexes.
  private class Path
    NONE = new(enabled: false)

    @keys : Array(Type)?

    def initialize(*, enabled : Bool = true)
      @keys = enabled ? [] of Type : nil
    end

    def push(key : Type) : Nil
      @keys.try { |keys| keys << key }
    end

    def pop : Nil
      @keys.try &.pop
    end

    def to_s(io : IO) : Nil
      @keys.try &.each { |key| io << '/' << Schema.token(key) }
    end
  end

  # What a schema type name accepts.
  @[Flags]
  private enum Kind
    Null
    Boolean
    Integer
    Float
    String
    Binary
    Array
    Object

    def self.named(name : ::String) : self?
      case name
      when "null"    then Null
      when "boolean" then Boolean
      when "integer" then Integer
      when "number"  then Integer | Float
      when "string"  then String
      when "binary"  then Binary
      when "array"   then Array
      when "object"  then Object
      end
    end

    def self.of(value : Type) : self
      case value
      in Nil                                                      then Null
      in Bool                                                     then Boolean
      in Int8, Int16, Int32, Int64, UInt8, UInt16, UInt32, UInt64 then Integer
      in Float64                                                  then Float
      in ::String                                                 then String
      in Bytes                                                    then Binary
      in ::Array(Type)                                            then Array
      in ::Hash(Type, Type)                                       then Object
      end
    end
  end

  # Wide enough for every integer, so nothing is rounded.
  private alias Number = Int128 | Float64

  protected def self.number(value : Type) : Union(Int128, Float64)?
    case value
    when Int     then value.to_i128
    when Float64 then value
    end
  end

  # A compiled schema.
  private struct UniqueValue
    getter value : Type
    getter? raw_string : Bool

    def initialize(@value : Type, @raw_string : Bool)
    end
  end

  private class Rule
    @keywords = [] of Keyword
    @accept : Bool? = nil
    @unevaluated_properties : Rule? = nil
    @unevaluated_items : Rule? = nil

    def initialize(@location : String)
    end

    def rejects_all? : Bool
      @accept == false
    end

    def build(registry : Registry, schema : Type, base : String) : Nil
      case schema
      when Bool
        @accept = schema
      when Hash
        if id = Schema.id(schema)
          base = Schema.resolve_uri(base, id)
        end
        compiler = Compiler.new(registry, schema, base, @location)
        @keywords = compiler.keywords
        @unevaluated_properties = compiler.unevaluated_properties
        @unevaluated_items = compiler.unevaluated_items
      else
        raise InvalidSchemaError.new("Schema at #{@location} must be a map or boolean")
      end
    end

    # Returns whether *value* is valid, stopping at the first failure without *errors*.
    #
    # *seen* collects the keys or indexes of *value* that a keyword evaluated.
    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      if accept = @accept
        return accept
      elsif accept == false
        errors << Error.new(path.to_s, @location, "false", "Value is not allowed") if errors
        return false
      end

      rule = value.is_a?(Hash) ? @unevaluated_properties : value.is_a?(Array) ? @unevaluated_items : nil
      local = rule ? Set(Type).new : seen
      ok = true
      @keywords.each do |keyword|
        next if keyword.check(value, path, errors, local)
        return false unless errors
        ok = false
      end

      if rule && local
        case value
        when Hash
          value.each do |key, item|
            next if check_unevaluated(rule, "unevaluatedProperties", "Property", key, item, path, errors, local)
            return false unless errors
            ok = false
          end
        when Array
          value.each_with_index do |item, index|
            next if check_unevaluated(rule, "unevaluatedItems", "Item", index, item, path, errors, local)
            return false unless errors
            ok = false
          end
        end
        seen.concat(local) if seen && ok
      end
      ok
    end

    # Validates and consumes one value without materializing containers when the rules allow it.
    def valid_pull(pull : MessagePack::Unpacker) : Bool
      if accept = @accept
        skip_pull(pull)
        return accept
      elsif accept == false
        skip_pull(pull)
        return false
      end

      case pull.current_token
      when Token::ArrayT
        return check(pull.read, Path::NONE, nil, nil) unless streamable_array?
        valid_array_pull(pull)
      when Token::HashT
        return check(pull.read, Path::NONE, nil, nil) unless streamable_object?
        valid_object_pull(pull)
      else
        token = pull.current_token
        if token.is_a?(Token::RawStringT)
          result = valid_raw_string?(token.value)
          unless result.nil?
            pull.read_token
            return result
          end
        end
        check(pull.read, Path::NONE, nil, nil)
      end
    end

    protected def valid_raw_string?(bytes : Bytes) : Bool?
      return @accept unless @accept.nil?
      ok = true
      @keywords.each do |keyword|
        valid = case keyword
                when TypeKeyword
                  keyword.valid_kind?(Kind::String)
                when SizeKeyword
                  keyword.valid_string_bytes?(bytes)
                when EnumKeyword
                  keyword.valid_raw_string?(bytes)
                when ConstKeyword
                  keyword.valid_raw_string?(bytes)
                when RefKeyword
                  keyword.rule.valid_raw_string?(bytes)
                when CombinatorKeyword
                  keyword.valid_raw_string?(bytes)
                when NotKeyword
                  keyword.valid_raw_string?(bytes)
                when ConditionKeyword
                  keyword.valid_raw_string?(bytes)
                when PatternKeyword
                  keyword.valid_raw_string?(bytes)
                when PropertiesKeyword, RequiredKeyword, DependentRequiredKeyword, DependentSchemasKeyword,
                     PropertyNamesKeyword, ItemsKeyword, ContainsKeyword, UniqueKeyword, RangeKeyword, IntegerFormatKeyword
                  true
                else
                  return nil
                end
        return nil if valid.nil?
        ok = false unless valid
      end
      ok
    end

    private def streamable_array? : Bool
      return false if @unevaluated_items
      items = refs = unique = 0
      @keywords.each do |keyword|
        case keyword
        when TypeKeyword, SizeKeyword
        when ItemsKeyword  then items += 1
        when RefKeyword    then refs += 1
        when UniqueKeyword then unique += 1
        else                    return false
        end
      end
      items + refs <= 1 && (refs == 0 || unique == 0)
    end

    private def streamable_object? : Bool
      return false if @unevaluated_properties
      structural = refs = 0
      @keywords.each do |keyword|
        case keyword
        when TypeKeyword, SizeKeyword
        when PropertiesKeyword
          return false unless keyword.streamable?
          structural += 1
        when RequiredKeyword
          return false unless keyword.streamable?
          structural += 1
        when PropertyNamesKeyword
          structural += 1
        when RefKeyword
          refs += 1
        else
          return false
        end
      end
      refs == 0 || (refs == 1 && structural == 0)
    end

    private def valid_array_pull(pull : MessagePack::Unpacker) : Bool
      token = pull.current_token.as(Token::ArrayT)
      ok = valid_container_header?(Kind::Array, SizeKeyword::Subject::Items, token.size.to_i64)
      if rule = container_ref
        return rule.valid_pull(pull) && ok
      end

      items = @keywords.find(&.is_a?(ItemsKeyword)).as(ItemsKeyword?)
      unique = @keywords.find(&.is_a?(UniqueKeyword)).as(UniqueKeyword?)
      if unique && token.size > UniqueKeyword::PAIRWISE_LIMIT
        return check(pull.read, Path::NONE, nil, nil)
      end

      if unique
        values = uninitialized UniqueValue[UniqueKeyword::PAIRWISE_LIMIT]
        pull.read_token
        pull.nest(token) do
          token.size.times do |index|
            value_token = pull.current_token
            rule = items.try(&.rule(index.to_i))
            if value_token.is_a?(Token::RawStringT)
              raw = rule ? rule.valid_raw_string?(value_token.value) : true
              unless raw.nil?
                pull.read_token
                values[index] = UniqueValue.new(value_token.value, true)
                ok = false unless raw
              else
                value = pull.read
                values[index] = UniqueValue.new(value, true)
                ok = false if rule && !rule.check(value, Path::NONE, nil, nil)
              end
            else
              value = pull.read
              values[index] = UniqueValue.new(value, false)
              ok = false if rule && !rule.check(value, Path::NONE, nil, nil)
            end
            index.times do |first|
              ok = false if unique_equal?(values[first], values[index])
            end
          end
        end
        return ok
      end

      pull.read_token
      pull.nest(token) do
        token.size.times do |index|
          if rule = items.try(&.rule(index.to_i))
            ok = false unless rule.valid_pull(pull)
          else
            skip_pull(pull)
          end
        end
      end
      ok
    end

    private def unique_equal?(first : UniqueValue, second : UniqueValue) : Bool
      if first.raw_string?
        if second.raw_string?
          first_bytes = first.value
          second_bytes = second.value
          case {first_bytes, second_bytes}
          when {String, String}
            first_bytes == second_bytes
          when {String, Bytes}
            first_bytes.to_slice == second_bytes
          when {Bytes, String}
            first_bytes == second_bytes.to_slice
          when {Bytes, Bytes}
            first_bytes == second_bytes
          else
            false
          end
        else
          false
        end
      elsif second.raw_string?
        false
      else
        first.value == second.value
      end
    end

    private def valid_object_pull(pull : MessagePack::Unpacker) : Bool
      token = pull.current_token.as(Token::HashT)
      ok = valid_container_header?(Kind::Object, SizeKeyword::Subject::Properties, token.size.to_i64, check_size: false)
      if rule = container_ref
        return rule.valid_pull(pull) && ok
      end

      properties = @keywords.find(&.is_a?(PropertiesKeyword)).as(PropertiesKeyword?)
      property_size = @keywords.any? { |keyword| keyword.is_a?(SizeKeyword) && keyword.property_size? }
      additional_needs_values = properties.try(&.additional_rule).try(&.rejects_all?) == false
      if (property_size || additional_needs_values) && token.size > 8
        return check(pull.read, Path::NONE, nil, nil)
      end
      required = @keywords.find(&.is_a?(RequiredKeyword)).as(RequiredKeyword?)
      property_names = @keywords.find(&.is_a?(PropertyNamesKeyword)).as(PropertyNamesKeyword?)
      additional_keys = uninitialized UniqueValue[8]
      additional_valid = uninitialized Bool[8]
      additional_count = 0
      size_keys = uninitialized UniqueValue[8]
      property_count = 0
      present = 0_u64
      valid = 0_u64
      required_seen = 0_u64

      pull.read_token
      pull.nest(token) do
        token.size.times do
          key_token = pull.current_token
          raw_string = key_token.is_a?(Token::RawStringT)
          key = key_token.is_a?(Token::RawStringT) ? (pull.read_token; key_token.value) : pull.read
          if property_names
            if raw_string
              valid_name = property_names.valid_raw_string?(key.as(Bytes))
              if valid_name.nil?
                key = String.new(key.as(Bytes))
                raw_string = false
                ok = false unless property_names.valid_key?(key)
              else
                ok = false unless valid_name
              end
            else
              ok = false unless property_names.valid_key?(key)
            end
          end
          if property_size
            candidate = UniqueValue.new(key, key_token.is_a?(Token::RawStringT))
            key_index = 0
            while key_index < property_count && !unique_equal?(size_keys[key_index], candidate)
              key_index += 1
            end
            if key_index == property_count
              size_keys[key_index] = candidate
              property_count += 1
            end
          end
          if required && (index = raw_string ? required.index_string_bytes(key.as(Bytes)) : required.index(key))
            required_seen |= 1_u64 << index
          end

          found = properties && (raw_string ? properties.stream_string_bytes(key.as(Bytes)) : properties.stream_property(key))
          if found
            index, rule = found
            bit = 1_u64 << index
            present |= bit
            if rule.valid_pull(pull)
              valid |= bit
            else
              valid &= ~bit
            end
          elsif properties && (additional = properties.additional_rule)
            if additional.rejects_all?
              skip_pull(pull)
              ok = false
            else
              additional_index = 0
              candidate = UniqueValue.new(key, key_token.is_a?(Token::RawStringT))
              while additional_index < additional_count && !unique_equal?(additional_keys[additional_index], candidate)
                additional_index += 1
              end
              if additional_index == additional_count
                additional_keys[additional_index] = candidate
                additional_count += 1
              end
              additional_valid[additional_index] = additional.valid_pull(pull)
            end
          else
            skip_pull(pull)
          end
        end
      end

      additional_count.times do |index|
        ok = false unless additional_valid[index]
      end
      if property_size
        ok = false unless valid_property_size?(property_count.to_i64)
      end
      ok && present == valid && (!required || required_seen == required.full_mask)
    end

    private def valid_property_size?(size : Int64) : Bool
      @keywords.each do |keyword|
        if keyword.is_a?(SizeKeyword) && keyword.property_size?
          return false unless keyword.valid_size?(SizeKeyword::Subject::Properties, size)
        end
      end
      true
    end

    private def valid_container_header?(kind : Kind, subject : SizeKeyword::Subject, size : Int64, check_size = true) : Bool
      @keywords.each do |keyword|
        case keyword
        when TypeKeyword
          return false unless keyword.valid_kind?(kind)
        when SizeKeyword
          return false if check_size && !keyword.valid_size?(subject, size)
        end
      end
      true
    end

    private def container_ref : Rule?
      found = nil
      @keywords.each do |keyword|
        case keyword
        when TypeKeyword, SizeKeyword
        when RefKeyword
          return nil if found
          found = keyword.rule
        else
          return nil
        end
      end
      found
    end

    private def skip_pull(pull : MessagePack::Unpacker) : Nil
      token = pull.read_token
      case token
      when Token::ArrayT
        pull.nest(token) { token.size.times { skip_pull(pull) } }
      when Token::HashT
        pull.nest(token) { token.size.times { skip_pull(pull); skip_pull(pull) } }
      when Token::ExtT
        pull.unexpected_token(token)
      end
    end

    private def check_unevaluated(rule : Rule, keyword : String, label : String, key : Type, item : Type, path : Path, errors : Array(Error)?, seen : Set(Type)) : Bool
      return true if seen.includes?(key)
      path.push(key)
      good = rule.check(item, path, nil, nil)
      if good
        seen << key
      elsif errors
        errors << Error.new(path.to_s, "#{@location}/#{keyword}", keyword, "#{label} #{key.inspect} is not allowed")
      end
      path.pop
      good
    end
  end

  class ::Regex
    # Matches a borrowed UTF-8 byte slice without constructing a String.
    # :nodoc:
    def matches_bytes?(bytes : Bytes) : Bool
      match_data = Regex::PCRE2.current_match_data.value
      count = LibPCRE2.match(@re, bytes.to_unsafe, bytes.bytesize, 0,
        pcre2_match_options(Regex::MatchOptions::None), match_data, PCRE2.match_context)
      return true if count >= 0

      error = LibPCRE2::Error.new(count)
      return false if error.nomatch? || error.utf8_validity?
      message = PCRE2.get_error_message(error)
      raise ArgumentError.new("Regex match error: #{message}") if error.badutfoffset?
      raise Regex::Error.new("Regex match error: #{message}")
    end
  end

  private class Compiler
    getter keywords = [] of Keyword
    getter unevaluated_properties : Rule? = nil
    getter unevaluated_items : Rule? = nil

    def initialize(@registry : Registry, @schema : Hash(Type, Type), @base : String, @location : String)
      compile_type
      compile_values
      compile_object
      compile_array
      compile_number
      compile_length
      compile_format
      compile_applicators
    end

    private def malformed(key : String, expected : String) : NoReturn
      raise InvalidSchemaError.new("#{@location}/#{key} must be #{expected}")
    end

    private def sub(key : String, schema : Type) : Rule
      @registry.compile(schema, @base, "#{@location}/#{key}")
    end

    # Compiles the schema under *key*, which may be `false`.
    private def rule(key : String) : Rule?
      sub(key, @schema[key]) if @schema.has_key?(key)
    end

    private def list(key : String) : Array(Type)?
      return unless @schema.has_key?(key)
      @schema[key].as?(Array(Type)) || malformed(key, "an array")
    end

    private def map(key : String) : Hash(Type, Type)?
      return unless @schema.has_key?(key)
      @schema[key].as?(Hash(Type, Type)) || malformed(key, "a map")
    end

    private def string(key : String) : String?
      return unless @schema.has_key?(key)
      @schema[key].as?(String) || malformed(key, "a string")
    end

    private def number(key : String) : Number?
      return unless @schema.has_key?(key)
      Schema.number(@schema[key]) || malformed(key, "a number")
    end

    private def count(key : String) : Int64?
      return unless number = number(key)
      malformed(key, "a non-negative integer") unless number.is_a?(Int128) && 0 <= number <= Int64::MAX
      number.to_i64
    end

    private def compile_type : Nil
      return unless @schema.has_key?("type")
      type = @schema["type"]
      names = type.is_a?(Array) ? type : [type] of Type
      kinds = names.reduce(Kind::None) do |all, name|
        all | (name.as?(String).try { |known| Kind.named(known) } || malformed("type", "a known type, not #{name.inspect}"))
      end
      @keywords << TypeKeyword.new(@location, kinds, names.join(" or "))
    end

    private def compile_values : Nil
      if values = list("enum")
        @keywords << EnumKeyword.new(@location, values)
      end
      if @schema.has_key?("const")
        @keywords << ConstKeyword.new(@location, @schema["const"])
      end
    end

    private def compile_object : Nil
      properties = map("properties").try(&.to_h { |key, schema| {key, sub("properties/#{Schema.token(key)}", schema)} })
      patterns = map("patternProperties").try(&.map do |key, schema|
        source = key.as?(String) || malformed("patternProperties", "keyed by strings")
        {regex(source), sub("patternProperties/#{Schema.token(key)}", schema)}
      end)
      additional = rule("additionalProperties")
      if properties || patterns || additional
        @keywords << PropertiesKeyword.new(@location, properties || {} of Type => Rule, patterns || [] of {Regex, Rule}, additional)
      end
      if required = list("required")
        @keywords << RequiredKeyword.new(@location, required)
      end
      map("dependentRequired").try &.each do |key, names|
        names = names.as?(Array(Type)) || malformed("dependentRequired/#{Schema.token(key)}", "an array")
        @keywords << DependentRequiredKeyword.new(@location, key, names)
      end
      map("dependentSchemas").try &.each do |key, schema|
        @keywords << DependentSchemasKeyword.new(@location, key, sub("dependentSchemas/#{Schema.token(key)}", schema))
      end
      if names = rule("propertyNames")
        @keywords << PropertyNamesKeyword.new(@location, names)
      end
      add_size(:properties, "minProperties", "maxProperties")
      @unevaluated_properties = rule("unevaluatedProperties")
    end

    private def compile_array : Nil
      prefix = list("prefixItems").try &.map_with_index { |schema, index| sub("prefixItems/#{index}", schema) }
      if rest = rule("items")
        @keywords << ItemsKeyword.new(@location, prefix || [] of Rule, rest)
      elsif prefix
        @keywords << ItemsKeyword.new(@location, prefix, nil)
      end
      if contains = rule("contains")
        @keywords << ContainsKeyword.new(@location, contains, count("minContains") || 1_i64, count("maxContains"))
      end
      add_size(:items, "minItems", "maxItems")
      @keywords << UniqueKeyword.new(@location) if @schema["uniqueItems"]? == true
      @unevaluated_items = rule("unevaluatedItems")
    end

    private def compile_number : Nil
      min, max = number("minimum"), number("maximum")
      above, below = number("exclusiveMinimum"), number("exclusiveMaximum")
      multiple = number("multipleOf")
      malformed("multipleOf", "greater than 0") if multiple && !(multiple > 0)
      if min || max || above || below || multiple
        @keywords << RangeKeyword.new(@location, min, max, above, below, multiple)
      end
    end

    private def compile_length : Nil
      add_size(:length, "minLength", "maxLength")
      if pattern = string("pattern")
        @keywords << PatternKeyword.new(@location, regex(pattern))
      end
    end

    private def compile_format : Nil
      return unless @registry.assert_formats? && (format = string("format"))
      if range = IntegerFormatKeyword::RANGES[format.downcase]?
        @keywords << IntegerFormatKeyword.new(@location, format, range)
      elsif FormatKeyword.known?(format)
        @keywords << FormatKeyword.new(@location, format)
      end
    end

    private def compile_applicators : Nil
      if ref = string("$ref")
        @keywords << RefKeyword.new(@location, @registry.resolve(Schema.resolve_uri(@base, ref)))
      end
      {"allOf", "anyOf", "oneOf"}.each do |key|
        next unless schemas = list(key)
        rules = schemas.map_with_index { |schema, index| sub("#{key}/#{index}", schema) }
        @keywords << CombinatorKeyword.new(@location, key, rules)
      end
      if negated = rule("not")
        @keywords << NotKeyword.new(@location, negated)
      end
      if condition = rule("if")
        @keywords << ConditionKeyword.new(@location, condition, rule("then"), rule("else"))
      end
    end

    private def add_size(subject : SizeKeyword::Subject, min_key : String, max_key : String) : Nil
      min, max = count(min_key), count(max_key)
      @keywords << SizeKeyword.new(@location, subject, min, max, min_key, max_key) if min || max
    end

    private def regex(pattern : String) : Regex
      Regex.new(pattern)
    rescue ex : ArgumentError
      raise InvalidSchemaError.new("Invalid pattern #{pattern.inspect} at #{@location}: #{ex.message}")
    end
  end

  private abstract class Keyword
    def initialize(@location : String)
    end

    abstract def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool

    protected def fail(path : Path, errors : Array(Error)?, keyword : String, message : String) : Bool
      errors << Error.new(path.to_s, "#{@location}/#{keyword}", keyword, message) if errors
      false
    end

    protected def child(rule : Rule, value : Type, key : Type, path : Path, errors : Array(Error)?) : Bool
      path.push(key)
      ok = rule.check(value, path, errors, nil)
      path.pop
      ok
    end
  end

  private class TypeKeyword < Keyword
    def initialize(location : String, @kinds : Kind, @names : String)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true if @kinds.includes?(Kind.of(value))
      fail(path, errors, "type", "Expected #{@names}")
    end

    def valid_kind?(kind : Kind) : Bool
      @kinds.includes?(kind)
    end
  end

  private class EnumKeyword < Keyword
    def initialize(location : String, @values : Array(Type))
      super(location)
      @index = Set(Type).new(@values)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true if @index.includes?(value)
      fail(path, errors, "enum", "Expected one of #{@values.join(", ", &.inspect)}")
    end

    def valid_raw_string?(bytes : Bytes) : Bool
      @values.any? { |value| value.is_a?(String) && value.to_slice == bytes }
    end
  end

  private class ConstKeyword < Keyword
    def initialize(location : String, @value : Type)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true if value == @value
      fail(path, errors, "const", "Expected #{@value.inspect}")
    end

    def valid_raw_string?(bytes : Bytes) : Bool
      value = @value
      value.is_a?(String) && value.to_slice == bytes
    end
  end

  private class PropertiesKeyword < Keyword
    @string_properties : Hash(String, Rule)
    @stream_indexes : Hash(Type, Int32)

    def initialize(location : String, @properties : Hash(Type, Rule), @patterns : Array({Regex, Rule}), @additional : Rule?)
      super(location)
      @string_properties = @properties.compact_map do |key, rule|
        {key, rule} if key.is_a?(String)
      end.to_h
      @stream_rules = @properties.values
      @stream_indexes = @properties.each_with_index.to_h { |(key, _), index| {key, index} }
    end

    def streamable? : Bool
      @patterns.empty? && @properties.size <= 64
    end

    def stream_property(key : Type) : {Int32, Rule}?
      if index = @stream_indexes[key]?
        {index, @stream_rules[index]}
      end
    end

    def stream_string_bytes(key : Bytes) : {Int32, Rule}?
      @properties.each_with_index do |(name, rule), index|
        return {index, rule} if name.is_a?(String) && name.to_slice == key
      end
      nil
    end

    def additional_rule : Rule?
      @additional
    end

    def additional_rejects? : Bool
      !!@additional.try(&.rejects_all?)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Hash)
      ok = true
      value.each do |key, item|
        matched = false
        rule = key.is_a?(String) ? @string_properties[key]? : @properties[key]?
        if rule
          matched = true
          ok = false unless child(rule, item, key, path, errors)
        end
        if key.is_a?(String)
          @patterns.each do |(regex, pattern_rule)|
            next unless regex.matches?(key)
            matched = true
            ok = false unless child(pattern_rule, item, key, path, errors)
          end
        end
        if !matched && (additional = @additional)
          matched = true
          ok = false unless check_additional(additional, item, key, path, errors)
        end
        seen << key if matched && seen
        return false if !ok && errors.nil?
      end
      ok
    end

    private def check_additional(rule : Rule, item : Type, key : Type, path : Path, errors : Array(Error)?) : Bool
      return true if child(rule, item, key, path, nil)
      return false unless errors
      path.push(key)
      fail(path, errors, "additionalProperties", "Property #{key.inspect} is not allowed")
      rule.check(item, path, errors, nil) unless rule.rejects_all?
      path.pop
      false
    end
  end

  private class RequiredKeyword < Keyword
    def initialize(location : String, @names : Array(Type))
      super(location)
      @stream_names = [] of Type
      @names.each { |name| @stream_names << name unless @stream_names.includes?(name) }
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Hash)
      ok = true
      @names.each do |name|
        next if value.has_key?(name)
        return false unless errors
        ok = fail(path, errors, "required", "Missing required property #{name.inspect}")
      end
      ok
    end

    def streamable? : Bool
      @stream_names.size <= 64
    end

    def index(key : Type) : Int32?
      @stream_names.index(key)
    end

    def index_string_bytes(key : Bytes) : Int32?
      @stream_names.each_with_index do |name, index|
        return index if name.is_a?(String) && name.to_slice == key
      end
      nil
    end

    def full_mask : UInt64
      @stream_names.size == 64 ? UInt64::MAX : (1_u64 << @stream_names.size) - 1
    end
  end

  private class DependentRequiredKeyword < Keyword
    def initialize(location : String, @key : Type, @names : Array(Type))
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Hash) && value.has_key?(@key)
      missing = nil
      @names.each do |name|
        next if value.has_key?(name)
        return false unless errors
        (missing ||= [] of Type) << name
      end
      return true unless missing
      fail(path, errors, "dependentRequired", "Property #{@key.inspect} requires #{missing.join(", ", &.inspect)}")
    end
  end

  private class DependentSchemasKeyword < Keyword
    def initialize(location : String, @key : Type, @rule : Rule)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Hash) && value.has_key?(@key)
      @rule.check(value, path, errors, seen)
    end
  end

  private class PropertyNamesKeyword < Keyword
    def initialize(location : String, @rule : Rule)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Hash)
      bad = nil
      value.each_key do |key|
        next if @rule.check(key, path, nil, nil)
        return false unless errors
        (bad ||= [] of Type) << key
      end
      return true unless bad
      fail(path, errors, "propertyNames", "Invalid property name #{bad.join(", ", &.inspect)}")
    end

    def valid_key?(key : Type) : Bool
      @rule.check(key, Path::NONE, nil, nil)
    end

    def valid_raw_string?(bytes : Bytes) : Bool?
      @rule.valid_raw_string?(bytes)
    end
  end

  private class SizeKeyword < Keyword
    enum Subject
      Properties
      Items
      Length
    end

    def initialize(location : String, @subject : Subject, @min : Int64?, @max : Int64?, @min_key : String, @max_key : String)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      size, noun = case @subject
                   in .properties? then {value.as?(Hash(Type, Type)).try(&.size), "properties"}
                   in .items?      then {value.as?(Array(Type)).try(&.size), "items"}
                   in .length?
                     case value
                     when String then {value.size, "characters"}
                     when Bytes  then {value.size, "bytes"}
                     else             {nil, ""}
                     end
                   end
      return true unless size
      if (min = @min) && size < min
        return fail(path, errors, @min_key, "Expected at least #{min} #{noun}")
      end
      if (max = @max) && size > max
        return fail(path, errors, @max_key, "Expected at most #{max} #{noun}")
      end
      true
    end

    def valid_size?(subject : Subject, size : Int64) : Bool
      return true unless @subject == subject
      return false if (min = @min) && size < min
      return false if (max = @max) && size > max
      true
    end

    def property_size? : Bool
      @subject == Subject::Properties
    end

    def valid_string_bytes?(bytes : Bytes) : Bool?
      return true unless @subject == Subject::Length
      return nil unless bytes.all? { |byte| byte < 0x80 }
      valid_size?(Subject::Length, bytes.size.to_i64)
    end
  end

  private class ItemsKeyword < Keyword
    def initialize(location : String, @prefix : Array(Rule), @rest : Rule?)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Array)
      ok = true
      value.each_with_index do |item, index|
        rule = @prefix[index]? || @rest || break
        seen << index if seen
        next if child(rule, item, index, path, errors)
        return false unless errors
        ok = false
      end
      ok
    end

    def rule(index : Int32) : Rule?
      @prefix[index]? || @rest
    end
  end

  private class ContainsKeyword < Keyword
    def initialize(location : String, @rule : Rule, @min : Int64, @max : Int64?)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Array)
      matches = 0
      value.each_with_index do |item, index|
        next unless @rule.check(item, path, nil, nil)
        matches += 1
        seen << index if seen
      end
      return fail(path, errors, "contains", "Expected at least #{@min} matching items") if matches < @min
      if (max = @max) && matches > max
        return fail(path, errors, "maxContains", "Expected at most #{max} matching items")
      end
      true
    end
  end

  private class UniqueKeyword < Keyword
    PAIRWISE_LIMIT = 16

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(Array)
      return pairwise(value, path, errors) if value.size <= PAIRWISE_LIMIT

      positions = Hash(Type, Int32).new(initial_capacity: value.size)
      value.each_with_index do |item, index|
        if first = positions[item]?
          return fail(path, errors, "uniqueItems", "Items #{first} and #{index} are equal")
        end
        positions[item] = index
      end
      true
    end

    private def pairwise(value : Array(Type), path : Path, errors : Array(Error)?) : Bool
      value.each_with_index do |item, index|
        index.times do |first|
          if value[first] == item
            return fail(path, errors, "uniqueItems", "Items #{first} and #{index} are equal")
          end
        end
      end
      true
    end
  end

  private class RangeKeyword < Keyword
    def initialize(location : String, @min : Number?, @max : Number?, @above : Number?, @below : Number?, @multiple : Number?)
      super(location)
    end

    # Comparisons are written so that NaN, which compares to nothing, fails them.
    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless number = Schema.number(value)
      if (min = @min) && !(number >= min)
        return fail(path, errors, "minimum", "Expected at least #{min}")
      end
      if (max = @max) && !(number <= max)
        return fail(path, errors, "maximum", "Expected at most #{max}")
      end
      if (above = @above) && !(number > above)
        return fail(path, errors, "exclusiveMinimum", "Expected more than #{above}")
      end
      if (below = @below) && !(number < below)
        return fail(path, errors, "exclusiveMaximum", "Expected less than #{below}")
      end
      if (multiple = @multiple) && !multiple_of?(number, multiple)
        return fail(path, errors, "multipleOf", "Expected a multiple of #{multiple}")
      end
      true
    end

    private def multiple_of?(number : Number, multiple : Number) : Bool
      return number.remainder(multiple).zero? if number.is_a?(Int128) && multiple.is_a?(Int128)
      quotient = number.to_f / multiple.to_f
      (quotient - quotient.round).abs <= 1e-9 * quotient.abs.clamp(1.0, nil)
    end
  end

  private class PatternKeyword < Keyword
    def initialize(location : String, @regex : Regex)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(String)
      # MessagePack does not guarantee UTF-8, which a regex needs.
      return true if value.valid_encoding? && @regex.matches?(value)
      fail(path, errors, "pattern", "Expected to match #{@regex.source.inspect}")
    end

    def valid_raw_string?(bytes : Bytes) : Bool
      @regex.matches_bytes?(bytes)
    end
  end

  private class IntegerFormatKeyword < Keyword
    {% begin %}
      RANGES = {
        {% for type in [Int8, Int16, Int32, Int64, UInt8, UInt16, UInt32, UInt64] %}
          {{ type.stringify.downcase }} => {{ type }}::MIN.to_i128..{{ type }}::MAX.to_i128,
        {% end %}
      }
    {% end %}

    def initialize(location : String, @name : String, @range : Range(Int128, Int128))
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true if !value.is_a?(Int) || @range.includes?(value.to_i128)
      fail(path, errors, "format", "Expected a valid #{@name}")
    end
  end

  private class FormatKeyword < Keyword
    private DATE     = /\A(\d{4})-(\d{2})-(\d{2})\z/
    private TIME     = /\A(\d{2}):(\d{2}):(\d{2})(\.\d+)?([Zz]|[+-](\d{2}):(\d{2}))\z/
    private EMAIL    = /\A[^@\s]+@[^@\s]+\z/
    private SCHEME   = /\A[A-Za-z][A-Za-z0-9+.\-]*:[^\s]*\z/
    private URI_REF  = /\A[^\s<>"{}|\\^`]*\z/
    private UUID     = /\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/
    private IPV4     = /\A(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}\z/
    private HOSTNAME = /\A(?=.{1,253}\z)[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z/
    private NAMES    = {"date-time", "date", "time", "email", "uri", "uri-reference", "uuid", "ipv4", "ipv6", "hostname", "regex"}

    def self.known?(name : String) : Bool
      NAMES.includes?(name)
    end

    def initialize(location : String, @name : String)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless value.is_a?(String)
      return true if value.valid_encoding? && well_formed?(value)
      fail(path, errors, "format", "Expected a valid #{@name}")
    end

    private def well_formed?(string : String) : Bool
      case @name
      when "date-time"
        date, separator, time = string.partition(/[Tt ]/)
        !separator.empty? && date?(date) && time?(time)
      when "date"          then date?(string)
      when "time"          then time?(string)
      when "email"         then EMAIL.matches?(string)
      when "uri"           then SCHEME.matches?(string) && URI_REF.matches?(string)
      when "uri-reference" then URI_REF.matches?(string)
      when "uuid"          then UUID.matches?(string)
      when "ipv4"          then IPV4.matches?(string)
      when "ipv6"          then ipv6?(string)
      when "hostname"      then HOSTNAME.matches?(string)
      when "regex"         then Regex.error?(string).nil?
      else                      true
      end
    end

    private def date?(string : String) : Bool
      return false unless match = DATE.match(string)
      year, month, day = match[1].to_i, match[2].to_i, match[3].to_i
      return false unless 1 <= month <= 12
      1 <= day <= Time.days_in_month(year.clamp(1, 9999), month)
    end

    private def time?(string : String) : Bool
      return false unless match = TIME.match(string)
      hour, minute, second = match[1].to_i, match[2].to_i, match[3].to_i
      offset_ok = match[6]?.nil? || (match[6].to_i <= 23 && match[7].to_i <= 59)
      hour <= 23 && minute <= 59 && second <= 60 && offset_ok
    end

    private def ipv6?(string : String) : Bool
      head, compressed, tail = string.partition("::")
      return false if tail.includes?("::")
      parts = {head, tail}.flat_map { |part| part.empty? ? [] of String : part.split(':') }
      if (last = parts.last?) && last.includes?('.')
        return false unless IPV4.matches?(last)
        parts[-1] = "0"
        parts << "0"
      end
      return false unless parts.all?(&.matches?(/\A[0-9a-fA-F]{1,4}\z/))
      compressed.empty? ? parts.size == 8 : parts.size < 8
    end
  end

  private class RefKeyword < Keyword
    getter rule : Rule

    def initialize(location : String, @rule : Rule)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      @rule.check(value, path, errors, seen)
    end
  end

  private class CombinatorKeyword < Keyword
    def initialize(location : String, @name : String, @rules : Array(Rule))
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      @name == "allOf" ? all_of(value, path, errors, seen) : some_of(value, path, errors, seen)
    end

    def valid_raw_string?(bytes : Bytes) : Bool?
      case @name
      when "allOf"
        @rules.each do |rule|
          valid = rule.valid_raw_string?(bytes)
          return nil if valid.nil?
          return false unless valid
        end
        true
      when "anyOf"
        @rules.each do |rule|
          valid = rule.valid_raw_string?(bytes)
          return nil if valid.nil?
          return true if valid
        end
        false
      else
        passed = 0
        @rules.each do |rule|
          valid = rule.valid_raw_string?(bytes)
          return nil if valid.nil?
          passed += 1 if valid
          return false if passed > 1
        end
        passed == 1
      end
    end

    private def all_of(value, path, errors, seen) : Bool
      ok = true
      @rules.each do |rule|
        next if rule.check(value, path, errors, seen)
        return false unless errors
        ok = false
      end
      ok
    end

    private def some_of(value, path, errors, seen) : Bool
      one = @name == "oneOf"
      passed = 0
      found = seen && Set(Type).new
      @rules.each do |rule|
        branch = found && Set(Type).new
        next unless rule.check(value, path, nil, branch)
        passed += 1
        found.concat(branch) if found && branch
        break if one ? passed > 1 : seen.nil?
      end
      if passed == 1 || (!one && passed > 0)
        seen.concat(found) if seen && found
        return true
      end
      return false unless errors
      if passed > 1
        return fail(path, errors, @name, "Matches several schemas, expected exactly one")
      end
      report_closest(value, path, errors)
      false
    end

    # Reports the errors of the branch that came closest to matching.
    private def report_closest(value, path, errors : Array(Error)) : Nil
      best = nil
      best_score = {Int32::MAX, 0, Int32::MAX}
      here = path.to_s
      @rules.each do |rule|
        branch = [] of Error
        rule.check(value, path, branch, nil)
        mismatches = branch.count { |error| mismatch?(error, here) }
        depth = branch.max_of?(&.instance_location.count('/')) || 0
        score = {mismatches, -depth, branch.size}
        if (score <=> best_score) < 0
          best, best_score = branch, score
        end
      end
      fail(path, errors, @name, "Does not match any allowed schema")
      # A branch meant for other values would only mislead.
      errors.concat(best) if best && best_score[0].zero?
    end

    # Returns whether *error* shows the branch is meant for other values: the value at *here*
    # has another type, or it or one of its properties fails a `const`. Errors deeper down mean
    # the branch fits and a nested value is wrong.
    private def mismatch?(error : Error, here : String) : Bool
      location = error.instance_location
      case error.keyword
      when "type"  then location == here
      when "const" then location == here || location.rpartition('/')[0] == here
      else              false
      end
    end
  end

  private class NotKeyword < Keyword
    def initialize(location : String, @rule : Rule)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      return true unless @rule.check(value, path, nil, nil)
      fail(path, errors, "not", "Must not match the excluded schema")
    end

    def valid_raw_string?(bytes : Bytes) : Bool?
      valid = @rule.valid_raw_string?(bytes)
      valid.nil? ? nil : !valid
    end
  end

  private class ConditionKeyword < Keyword
    def initialize(location : String, @if : Rule, @then : Rule?, @else : Rule?)
      super(location)
    end

    def check(value : Type, path : Path, errors : Array(Error)?, seen : Set(Type)?) : Bool
      branch = seen && Set(Type).new
      if @if.check(value, path, nil, branch)
        ok = @then.try(&.check(value, path, errors, branch)) != false
      else
        branch.try &.clear
        ok = @else.try(&.check(value, path, errors, branch)) != false
      end
      seen.concat(branch) if ok && seen && branch
      ok
    end

    def valid_raw_string?(bytes : Bytes) : Bool?
      condition = @if.valid_raw_string?(bytes)
      return nil if condition.nil?
      rule = condition ? @then : @else
      rule ? rule.valid_raw_string?(bytes) : true
    end
  end
end
