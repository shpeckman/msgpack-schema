module MessagePack::Schema
  # Collects the definitions of the types referenced while introspecting.
  #
  # ```
  # refs = MessagePack::Schema::Definitions.new
  # MyType.msgpack_schema(refs) # nested types are {"$ref" => "#/$defs/Nested"}
  # refs.resolve                # => {"Nested" => {"type" => "object", ...}}
  # ```
  #
  # Definitions are named by type, never by shape, so two enums with the same members
  # remain distinct.
  class Definitions
    # Returns the start of every `$ref`.
    getter prefix : String

    # Returns the definitions built so far, by name.
    getter schemas = {} of String => Any

    @namer : String -> String
    @names = {} of String => String
    @type_names = {} of String => String
    @pending = Deque({String, Proc(Any)}).new

    # Creates an empty collection that names each definition with the block, given the type name.
    def initialize(@prefix : String = "#/$defs/", &namer : String -> String)
      @namer = namer
    end

    # Creates an empty collection that names definitions with `.normalise`.
    def self.new(prefix : String = "#/$defs/") : self
      new(prefix) { |type_name| normalise(type_name) }
    end

    private ESCAPES = {"::" => ".", "(" => "-o", ")" => "-c", ", " => "-n", " | " => "-p"}

    # Returns the definition name for *type_name*, using only `[a-zA-Z0-9._-]`.
    #
    # Distinct types never share a name.
    #
    # ```
    # MessagePack::Schema::Definitions.normalise("Page(Api::User)") # => "Page-oApi.User-c"
    # ```
    def self.normalise(type_name : String) : String
      type_name.gsub(/::|, | \| |[^0-9a-zA-Z_]/) do |match|
        ESCAPES[match]? || "-u%06X" % match[0].ord
      end
    end

    # Registers *type* and returns a `$ref` to its definition.
    #
    # Raises `ArgumentError` when another type already has the same definition name.
    def reference(type : T.class) : Any forall T
      type_name = T.to_s
      name = @names[type_name]? || begin
        # Built later, so a type that contains itself does not recurse.
        register(type_name, -> { Any.new(Generator.new(self).definition(T)) })
      end
      Any.new({"$ref" => "#{prefix}#{name}"} of Type => Type)
    end

    # Builds the definitions of all referenced types and returns `#schemas`.
    def resolve : Hash(String, Any)
      while entry = @pending.shift?
        name, build = entry
        @schemas[name] = build.call
      end
      @schemas
    end

    # Returns the definition name of a referenced type.
    def name_for(type_name : String) : String?
      @names[type_name]?
    end

    # Returns the type name of a definition.
    def type_name(name : String) : String?
      @type_names[name]?
    end

    # Returns `true` when *schema* is only a `$ref` to one of these definitions.
    def reference?(schema : Any) : Bool
      hash = schema.as_h?
      return false unless hash && hash.size == 1
      hash["$ref"]?.as?(String).try(&.starts_with?(prefix)) || false
    end

    # Queues the definition of a type not seen before and returns its name.
    private def register(type_name : String, build : Proc(Any)) : String
      definition_name = @namer.call(type_name)
      if existing = @type_names[definition_name]?
        raise ArgumentError.new("Definition name #{definition_name.inspect} is used by both #{existing} and #{type_name}")
      end
      @type_names[definition_name] = type_name
      @pending << {definition_name, build}
      @names[type_name] = definition_name
    end
  end
end
