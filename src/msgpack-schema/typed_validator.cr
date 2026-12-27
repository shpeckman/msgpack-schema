module MessagePack::Schema
  # Macro-generated predicates used by `Validator.new(T)` when formats are annotations.
  # :nodoc:
  module TypedValidation
    extend self

    def fallback(value : Type, type : U.class) : Bool forall U
      Validator.new(Schema.document(U)).valid?(Any.new(value))
    end

    def field(value : Type, type : U.class, pattern : Regex? = nil, min_length = nil, max_length = nil,
              minimum = nil, maximum = nil, multiple_of = nil, exclusive_minimum = nil, exclusive_maximum = nil) : Bool forall U
      {% if ([U] + U.ancestors).any? { |owner| owner != ::Object && owner.class.methods.any? { |method| method.name.stringify == "msgpack_schema" } } ||
              U.instance_vars.any? { |ivar| (ann = ivar.annotation(::MessagePack::Field)) && (ann[:converter] || ann[:type]) } %}
        fallback(value, U)
      {% elsif U.union? %}
        {% for member in U.union_types %}
          if field(value, {{ member }}, pattern, min_length, max_length, minimum, maximum, multiple_of, exclusive_minimum, exclusive_maximum)
            return true
          end
        {% end %}
        false
      {% elsif U <= ::Nil %}
        value.nil?
      {% elsif U < ::Enum %}
        return false unless value.is_a?(Int)
        {% if U.annotation(::Flags) %}
          0 <= value <= {{ U }}::All.value
        {% else %}
          {{ U }}.values.any? { |member| value == member.value }
        {% end %}
      {% elsif U.ancestors.includes?(::MessagePack::ArraySerializable) %}
        array = value.as?(Array(Type)) || return false
        {% begin %}
          {% position = 0 %}
          {% slots = [] of Nil %}
          {% for ivar in U.instance_vars %}
            {% ann = ivar.annotation(::MessagePack::Field) %}
            {% unless ann && ann[:ignore] %}
              {% slots << {ivar, ann, (ann && ann[:id]) || position} %}
              {% position = position + 1 %}
            {% end %}
          {% end %}
          {% max_position = -1 %}
          {% for slot in slots %}
            {% max_position = slot[2] if slot[2] > max_position %}
          {% end %}
          size = {{ (U.annotation(::MessagePack::ArraySerializable::Options) || {variables: nil})[:variables] }} || {{ max_position + 1 }}
          return false if array.size < size
          {% if U.ancestors.includes?(::MessagePack::ArraySerializable::Strict) %}
            return false if array.size > size
          {% end %}
          {% for slot in slots %}
            {% ivar, ann, index = slot %}
            if {{ index }} < size
              item = array[{{ index }}]
              {% optional = ivar.type.nilable? || ivar.has_default_value? %}
              unless {{ optional }} && item.nil?
                return false unless field(item, {{ ivar.type }},
                  pattern: {{ ann && ann[:pattern] ? "TypedValidator(#{U}).pattern(#{U.instance_vars.index(ivar)})".id : nil }},
                  min_length: {{ ann && ann[:min_length] }}, max_length: {{ ann && ann[:max_length] }},
                  minimum: {{ ann && ann[:minimum] }}, maximum: {{ ann && ann[:maximum] }},
                  multiple_of: {{ ann && ann[:multiple_of] }}, exclusive_minimum: {{ ann && ann[:exclusive_minimum] }},
                  exclusive_maximum: {{ ann && ann[:exclusive_maximum] }})
              end
            end
          {% end %}
          true
        {% end %}
      {% elsif U.ancestors.includes?(::MessagePack::Serializable) %}
        hash = value.as?(Hash(Type, Type)) || return false
        {% for ivar, index in U.instance_vars %}
          {% ann = ivar.annotation(::MessagePack::Field) %}
          {% unless ann && ann[:ignore] %}
            {% key = ((ann && ann[:key]) || ivar).id.stringify %}
            {% optional = ivar.type.nilable? || ivar.has_default_value? %}
            present = hash.has_key?({{ key }})
            return false unless present || {{ optional }}
            if present
              item = hash[{{ key }}]
              unless {{ optional }} && item.nil?
                return false unless field(item, {{ ivar.type }},
                  pattern: {{ ann && ann[:pattern] ? "TypedValidator(#{U}).pattern(#{index})".id : nil }},
                  min_length: {{ ann && ann[:min_length] }}, max_length: {{ ann && ann[:max_length] }},
                  minimum: {{ ann && ann[:minimum] }}, maximum: {{ ann && ann[:maximum] }},
                  multiple_of: {{ ann && ann[:multiple_of] }}, exclusive_minimum: {{ ann && ann[:exclusive_minimum] }},
                  exclusive_maximum: {{ ann && ann[:exclusive_maximum] }})
              end
            end
          {% end %}
        {% end %}
        {% if U.ancestors.includes?(::MessagePack::Serializable::Strict) %}
          hash.each_key do |key|
            {% for ivar in U.instance_vars %}
              {% ann = ivar.annotation(::MessagePack::Field) %}
              {% unless ann && ann[:ignore] %}
                next if key == {{ ((ann && ann[:key]) || ivar).id.stringify }}
              {% end %}
            {% end %}
            return false
          end
        {% end %}
        true
      {% elsif U <= ::String || U <= ::Symbol || U <= ::Time %}
        return false unless value.is_a?(String)
        return false if min_length && value.size < min_length
        return false if max_length && value.size > max_length
        return false if pattern && !pattern.matches?(value)
        true
      {% elsif U <= ::Bytes %}
        return false unless value.is_a?(Bytes)
        return false if min_length && value.size < min_length
        return false if max_length && value.size > max_length
        true
      {% elsif U <= ::Bool %}
        value.is_a?(Bool)
      {% elsif U <= ::Int %}
        value.is_a?(Int) && numeric_constraints(value, minimum, maximum, multiple_of, exclusive_minimum, exclusive_maximum)
      {% elsif U <= ::Float %}
        (value.is_a?(Int) || value.is_a?(Float64)) && numeric_constraints(value, minimum, maximum, multiple_of, exclusive_minimum, exclusive_maximum)
      {% elsif U <= ::Array || U <= ::Set %}
        {% collection = ([U] + U.ancestors).find { |owner| owner.name(generic_args: false) == "Array" || owner.name(generic_args: false) == "Set" } %}
        array = value.as?(Array(Type)) || return false
        array.all? { |item| field(item, ::Union({{ collection.type_vars[0] }})) }
      {% elsif U <= ::Hash %}
        {% collection = ([U] + U.ancestors).find { |owner| owner.name(generic_args: false) == "Hash" } %}
        hash = value.as?(Hash(Type, Type)) || return false
        hash.all? do |key, item|
          field(key, ::Union({{ collection.type_vars[0] }})) && field(item, ::Union({{ collection.type_vars[1] }}))
        end
      {% elsif U <= ::Tuple %}
        array = value.as?(Array(Type)) || return false
        return false if array.size < {{ U.type_vars.size }}
        {% for member, index in U.type_vars %}
          return false unless field(array[{{ index }}], {{ member }})
        {% end %}
        true
      {% elsif U <= ::NamedTuple %}
        hash = value.as?(Hash(Type, Type)) || return false
        {% for key in U.keys %}
          present = hash.has_key?({{ key.stringify }})
          return false unless present || {{ U[key].resolve.nilable? }}
          if present
            item = hash[{{ key.stringify }}]
            unless {{ U[key].resolve.nilable? }} && item.nil?
              return false unless field(item, {{ U[key] }})
            end
          end
        {% end %}
        true
      {% else %}
        true
      {% end %}
    end

    private def numeric_constraints(value : Type, minimum, maximum, multiple_of, exclusive_minimum, exclusive_maximum) : Bool
      number = numeric(value)
      return false if minimum && number < minimum
      return false if maximum && number > maximum
      return false if exclusive_minimum && number <= exclusive_minimum
      return false if exclusive_maximum && number >= exclusive_maximum
      return false if multiple_of && !multiple_of?(number, numeric(multiple_of))
      true
    end

    private def numeric(value) : Int128 | Float64
      value.is_a?(Int) ? value.to_i128 : value.to_f64
    end

    private def multiple_of?(number : Int128 | Float64, multiple : Int128 | Float64) : Bool
      return number.remainder(multiple).zero? if number.is_a?(Int128) && multiple.is_a?(Int128)
      quotient = number.to_f / multiple.to_f
      (quotient - quotient.round).abs <= 1e-9 * quotient.abs.clamp(1.0, nil)
    end
  end

  # :nodoc:
  class TypedValidator(T) < Validator
    @@patterns = Atomic(Hash(String, Regex)).new({} of String => Regex)
    @@patterns_lock = Mutex.new

    def self.pattern(index : Int32) : Regex
      {% for ivar, current in T.instance_vars %}
        if index == {{ current }}
          {% ann = ivar.annotation(::MessagePack::Field) %}
          {% if ann && ann[:pattern] %}
            source = {{ ann[:pattern] }}
            return @@patterns.get[source]? || begin
              @@patterns_lock.synchronize do
                @@patterns.get[source]? || begin
                  regex = Regex.new(source)
                  updated = @@patterns.get.dup
                  updated[source] = regex
                  @@patterns.set(updated)
                  regex
                end
              end
            end
          {% end %}
        end
      {% end %}
      raise ArgumentError.new("No pattern at index #{index}")
    rescue ex : ArgumentError
      raise InvalidSchemaError.new("Invalid pattern at urn:msgpack-schema:typed/#{T}: #{ex.message}")
    end

    def self.compile_patterns : Nil
      {% for ivar, index in T.instance_vars %}
        {% ann = ivar.annotation(::MessagePack::Field) %}
        {% if ann && ann[:pattern] %}
          pattern({{ index }})
        {% end %}
      {% end %}
    end

    def initialize
      super
      self.class.compile_patterns
    end

    def self.valid_value?(value : Type) : Bool
      TypedValidation.field(value, T)
    end

    def valid?(value : Any) : Bool
      self.class.valid_value?(value.raw)
    end

    def validate(value : Any) : Array(Error)
      generic.validate(value)
    end

    protected def valid_unpacker(pull : MessagePack::Unpacker) : Bool
      generic.valid_unpacker(pull)
    end

    private def generic : Validator
      @generic ||= Validator.new(Schema.document(T))
    end
  end
end
