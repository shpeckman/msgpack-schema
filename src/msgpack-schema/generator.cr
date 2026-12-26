module MessagePack::Schema
  # The schema arguments of a `@[MessagePack::Field]` annotation.
  #
  # :nodoc:
  struct Field
    NUMBERS = {"multipleOf", "minimum", "exclusiveMinimum", "maximum", "exclusiveMaximum"}

    # Schema type => the keywords that concern it.
    KEYWORDS = {
      "string"  => {"pattern", "minLength", "maxLength"},
      "binary"  => {"minLength", "maxLength"},
      "integer" => NUMBERS,
      "number"  => NUMBERS,
    }

    # Annotation argument => keyword.
    ARGUMENTS = {
      pattern:           "pattern",
      min_length:        "minLength",
      max_length:        "maxLength",
      multiple_of:       "multipleOf",
      minimum:           "minimum",
      exclusive_minimum: "exclusiveMinimum",
      maximum:           "maximum",
      exclusive_maximum: "exclusiveMaximum",
    }

    getter type : String?
    getter format : String?
    getter description : String?

    def initialize(@type = nil, @format = nil, @description = nil, **arguments)
      @keywords = {} of String => Type
      arguments.each { |name, value| @keywords[ARGUMENTS[name]] = value }
    end

    # Returns *schema* with the arguments that concern a value of *type*.
    def constrain(schema : Hash(Type, Type), type : String, format : Bool) : Hash(Type, Type)
      if format && (hint = @format)
        schema["format"] = hint
      end
      KEYWORDS[type]?.try &.each do |keyword|
        schema[keyword] = @keywords[keyword] if @keywords.has_key?(keyword)
      end
      schema
    end

    # Returns the schema given by the arguments alone.
    def standalone : Hash(Type, Type)
      schema = {} of Type => Type
      @type.try { |type| schema["type"] = type }
      @format.try { |format| schema["format"] = format }
      @keywords.each { |keyword, value| schema[keyword] = value }
      schema
    end

    # Returns which of a union's members, given by their `Generator#slot`, the format is meant for.
    def format_slots(slots : Array(String)) : Array(String)
      wanted = if @format.try(&.matches?(/\A(u?int\d*|float\d*|double|decimal)\z/i))
                 {"integer", "number"}
               else
                 { {"string", "time", "binary"}.find("string") { |slot| slots.includes?(slot) } }
               end
      chosen = slots.select { |slot| wanted.includes?(slot) }
      chosen.empty? ? slots : chosen
    end
  end

  # Builds schemas from types.
  #
  # :nodoc:
  class Generator
    # The types being expanded inline.
    @open = [] of String

    def initialize(@refs : Definitions? = nil)
    end

    # Returns the schema of *type* where it is used; named types are referenced if there are refs.
    #
    # *nullable* accepts null too, whether or not the type does.
    def schema(type : T.class, field : Field = Field.new, nullable : Bool = false) : Hash(Type, Type) forall T
      {% begin %}
        {% types = T.union? ? T.union_types : [T] %}
        {% members = types.reject { |member| member <= ::Nil } %}
        {% dynamic = ::Hash(::MessagePack::Type, ::MessagePack::Type).resolve %}
        nullable ||= {{ members.size < types.size }}

        {% if members.any? { |member| member <= ::MessagePack::Any } || (T.union? && members.includes?(dynamic)) %}
          finish([field.standalone] of Type, field, nullable && !field.type.nil?)
        {% else %}
          slots = [{{ members.map { |member| "slot(#{member})".id }.splat }}] of String

          # A `type` that only repeats what the type already is changes nothing.
          if (override = field.type) && !(slots.size == 1 && json_type(slots[0]) == override)
            return finish([field.standalone] of Type, field, nullable)
          end

          format_slots = field.format_slots(slots)
          branches = [] of Type
          {% for member, index in members %}
            slot = slots[{{ index }}]
            branches << field.constrain(plain({{ member }}), json_type(slot), format_slots.includes?(slot) && scalar?(slot))
          {% end %}
          finish(branches, field, nullable)
        {% end %}
      {% end %}
    end

    # Returns the expanded schema of *type*, without a reference to itself.
    def definition(type : T.class) : Hash(Type, Type) forall T
      return schema(type) unless named?(type)

      name = T.to_s
      if @open.includes?(name)
        raise ArgumentError.new("#{name} contains itself, use MessagePack::Schema.document or pass refs")
      end
      @open << name
      begin
        expand(type)
      ensure
        @open.pop
      end
    end

    private def expand(type : T.class) : Hash(Type, Type) forall T
      {% if ([T] + T.ancestors).any? { |owner| owner != ::Object && owner.class.methods.any? { |method| method.name.stringify == "msgpack_schema" } } %}
        raw = Schema.raw(T.msgpack_schema)
        # Copied, since callers add keywords to the result.
        raw.as?(Hash(Type, Type)).try(&.dup) || raise ArgumentError.new("#{T}.msgpack_schema must return a map")
      {% elsif T < ::Enum %}
        {% if T.annotation(::Flags) %}
          {"type" => "integer", "minimum" => 0, "maximum" => T::All.value} of Type => Type
        {% else %}
          values = T.values.map(&.value.as(Type)).uniq!
          {"type" => "integer", "enum" => values} of Type => Type
        {% end %}
      {% elsif T.ancestors.includes?(::MessagePack::ArraySerializable) %}
        positional(type)
      {% elsif T.ancestors.includes?(::MessagePack::Serializable) %}
        keyed(type)
      {% else %}
        {} of Type => Type
      {% end %}
    end

    # Joins the *branches* a value may match, and adds what concerns the value as a whole.
    private def finish(branches : Array(Type), field : Field, nullable : Bool) : Hash(Type, Type)
      branches << ({"type" => "null"} of Type => Type) if nullable
      schema = branches.size == 1 ? branches[0].as(Hash(Type, Type)) : {"anyOf" => branches} of Type => Type
      field.description.try { |description| schema["description"] = description }
      schema
    end

    # Returns whether *type* gets a definition of its own.
    private def named?(type : T.class) : Bool forall T
      {% if T.union? %}
        false
      {% else %}
        {{ T < ::Enum || T.ancestors.includes?(::MessagePack::Serializable) || T.ancestors.includes?(::MessagePack::ArraySerializable) ||
             ([T] + T.ancestors).any? { |owner| owner != ::Object && owner.class.methods.any? { |method| method.name.stringify == "msgpack_schema" } } }}
      {% end %}
    end

    # Returns the schema type of *type*, or `"time"`, or `"unknown"`.
    private def slot(type : T.class) : String forall T
      {% if T <= ::String || T <= ::Symbol %}
        "string"
      {% elsif T <= ::Time %}
        "time"
      {% elsif T <= ::Bytes %}
        "binary"
      {% elsif T <= ::Bool %}
        "boolean"
      {% elsif T <= ::Int || T < ::Enum %}
        "integer"
      {% elsif T <= ::Float %}
        "number"
      {% elsif T <= ::Array || T <= ::Set || T <= ::Tuple || T.ancestors.includes?(::MessagePack::ArraySerializable) %}
        "array"
      {% elsif T <= ::Hash || T <= ::NamedTuple || T.ancestors.includes?(::MessagePack::Serializable) %}
        "object"
      {% else %}
        "unknown"
      {% end %}
    end

    private def json_type(slot : String) : String
      slot == "time" ? "string" : slot
    end

    private def scalar?(slot : String) : Bool
      !slot.in?("array", "object", "unknown")
    end

    # Returns the schema of a type that is not a union, without field arguments.
    private def plain(type : T.class) : Hash(Type, Type) forall T
      if named?(type)
        refs = @refs
        return refs ? refs.reference(type).raw.as(Hash(Type, Type)) : definition(type)
      end

      schema = {} of Type => Type
      {% if T <= ::Array || T <= ::Set %}
        {% collection = ([T] + T.ancestors).find { |owner| owner.name(generic_args: false) == "Array" || owner.name(generic_args: false) == "Set" } %}
        schema["type"] = "array"
        schema["items"] = schema(::Union({{ collection.type_vars[0] }}))
      {% elsif T <= ::Hash %}
        {% collection = ([T] + T.ancestors).find { |owner| owner.name(generic_args: false) == "Hash" } %}
        schema["type"] = "object"
        schema["propertyNames"] = schema(::Union({{ collection.type_vars[0] }}))
        schema["additionalProperties"] = schema(::Union({{ collection.type_vars[1] }}))
      {% elsif T <= ::Tuple %}
        schema["type"] = "array"
        items = [] of Type
        {% for member in T.type_vars %}
          items << schema(::Union({{ member }}))
        {% end %}
        schema["prefixItems"] = items unless items.empty?
        schema["minItems"] = items.size
      {% elsif T <= ::NamedTuple %}
        properties = {} of Type => Type
        required = [] of Type
        {% for key in T.keys %}
          properties[{{ key.stringify }}] = schema(::Union({{ T[key] }}))
          {% unless T[key].resolve.nilable? %} required << {{ key.stringify }} {% end %}
        {% end %}
        schema["type"] = "object"
        schema["properties"] = properties
        schema["required"] = required unless required.empty?
      {% else %}
        slot = slot(type)
        schema["type"] = json_type(slot) unless slot == "unknown"
        {% if T <= ::Int || T <= ::Float %}
          schema["format"] = {{ T.stringify }}
        {% elsif T <= ::Time %}
          schema["format"] = "date-time"
        {% end %}
      {% end %}
      schema
    end

    # Returns the schema of a `MessagePack::Serializable` type.
    private def keyed(type : T.class) : Hash(Type, Type) forall T
      properties = {} of Type => Type
      required = [] of Type
      {% for ivar in T.instance_vars %}
        {% ann = ivar.annotation(::MessagePack::Field) %}
        {% unless ann && ann[:ignore] %}
          {% key = ((ann && ann[:key]) || ivar).id.stringify %}
          {% optional = ivar.type.nilable? || ivar.has_default_value? %}
          properties[{{ key }}] = field_schema({{ ivar.type }}, {{ ann && !ann.named_args.empty? ? ann.named_args : nil }}, {{ optional }})
          {% unless optional %} required << {{ key }} {% end %}
        {% end %}
      {% end %}

      schema = {"type" => "object"} of Type => Type
      schema["properties"] = properties unless properties.empty?
      schema["required"] = required unless required.empty?
      {% if T.ancestors.includes?(::MessagePack::Serializable::Strict) %}
        schema["additionalProperties"] = false
      {% end %}
      schema
    end

    # Returns the schema of a `MessagePack::ArraySerializable` type.
    private def positional(type : T.class) : Hash(Type, Type) forall T
      slots = {} of Int32 => Type
      # One macro expression, as macro variables end with the expression they are in.
      {% begin %}
      {% position = 0 %}
      {% for ivar in T.instance_vars %}
        {% ann = ivar.annotation(::MessagePack::Field) %}
        {% unless ann && ann[:ignore] %}
          slots[{{ (ann && ann[:id]) || position }}] =
            field_schema({{ ivar.type }}, {{ ann && !ann.named_args.empty? ? ann.named_args : nil }}, {{ ivar.type.nilable? || ivar.has_default_value? }})
          {% position = position + 1 %}
        {% end %}
      {% end %}
      {% end %}

      size = {{ (T.annotation(::MessagePack::ArraySerializable::Options) || {variables: nil})[:variables] }} || (slots.keys.max? || -1) + 1
      # Positions without a variable hold anything.
      items = Array(Type).new(size) { |index| slots[index]? || ({} of Type => Type) }

      schema = {"type" => "array", "prefixItems" => items, "minItems" => size} of Type => Type
      {% if T.ancestors.includes?(::MessagePack::ArraySerializable::Strict) %}
        schema["maxItems"] = size
      {% end %}
      schema
    end

    # Returns the schema of an instance variable, *args* being its annotation's arguments.
    private macro field_schema(type, args, nullable)
      {% names = [:type, :format, :description] + ::MessagePack::Schema::Field::ARGUMENTS.keys %}
      {% given = args ? names.select { |name| args[name] != nil } : [] of Nil %}
      {% converter = args && args[:converter] %}
      %field = Field.new({% for name in given %} {{ name.id }}: {{ args[name] }}, {% end %})
      {% if converter && !args[:type] %}
        converted(::Union({{ type }}), %field, {{ nullable }}) { |value, packer| {{ converter }}.to_msgpack(value, packer) }
      {% else %}
        schema(::Union({{ type }}), %field, {{ nullable }})
      {% end %}
    end

    # Returns the schema of a variable with a converter, which writes a value to a packer.
    #
    # What a converter writes is only known for the finite set of members of an enum.
    private def converted(type : T.class, field : Field, nullable : Bool, & : _, Packer ->) : Hash(Type, Type) forall T
      {% begin %}
        {% members = (T.union? ? T.union_types : [T]).reject { |member| member <= ::Nil } %}
        {% if members.size == 1 && members[0] < ::Enum && !members[0].annotation(::Flags) %}
          values = {{ members[0] }}.values.map do |value|
            packer = Packer.new
            yield value, packer
            Any.from_msgpack(packer.to_slice).raw
          end
          values.uniq!
          values << nil if nullable
          finish([{"enum" => values} of Type => Type] of Type, field, false)
        {% else %}
          finish([field.standalone] of Type, field, false)
        {% end %}
      {% end %}
    end
  end
end
