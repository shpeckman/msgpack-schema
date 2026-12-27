require "./spec_helper"

def stream(*parts : Bytes) : IO::Memory
  io = IO::Memory.new
  parts.each { |part| io.write(part) }
  io.rewind
end

describe "streams" do
  it "deserializes every record" do
    source = stream(Closed.new(1).to_msgpack, Closed.new(2).to_msgpack)
    records = [] of MessagePack::Schema::Record(Closed)
    validator(Closed).each_record(source, as: Closed) { |record| records << record }
    records.map(&.number).should eq([1, 2])
    records.map(&.value.try(&.id)).should eq([1, 2])
  end

  it "continues after an extension value and stops at a truncated tail" do
    source = stream(1.to_msgpack, EXT, "a".to_msgpack, 2.to_msgpack, Bytes[0xcd, 1])
    failures = validator({type: "integer"}).validate_stream(source)
    failures.map(&.number).should eq([2, 3, 5])
    failures.map(&.errors.first.keyword).should eq(["parse", "type", "parse"])
  end

  {
    "an array cut between elements" => Bytes[0x92, 0x01],
    "a map cut after a key"         => Bytes[0x81, 0xa1, 0x61],
    "a string cut short"            => Bytes[0xa3, 0x61],
    "a byte MessagePack never uses" => Bytes[0xc1],
  }.each do |name, bytes|
    it "reports #{name}" do
      subject = validator({} of String => String)
      subject.validate(bytes).map(&.keyword).should eq(["parse"])

      records = [] of MessagePack::Schema::Record(MessagePack::Any)
      subject.each_record(stream(1.to_msgpack, bytes)) { |record| records << record }
      records.map(&.valid?).should eq([true, false])
      records.last.errors.map(&.keyword).should eq(["parse"])
    end
  end

  it "continues after an extension nested inside a record" do
    packed = Bytes[0x92] + EXT + 1.to_msgpack + 2.to_msgpack
    records = [] of MessagePack::Schema::Record(MessagePack::Any)
    validator({type: "integer"}).each_record(stream(packed)) { |record| records << record }
    records.map(&.number).should eq([1, 2])
    records.map(&.valid?).should eq([false, true])
    records.last.value.try(&.raw).should eq(2)
  end

  it "accepts an empty stream" do
    validator({type: "integer"}).valid_stream?(Bytes.empty).should be_true
  end

  it "reads what write_stream wrote" do
    io = IO::Memory.new
    MessagePack::Schema.write_stream(io, [Closed.new(1), Closed.new(2)], validator(Closed))
    validator(Closed).valid_stream?(io.to_slice).should be_true
  end

  it "refuses to write an invalid record" do
    io = IO::Memory.new
    error = expect_raises(MessagePack::Schema::InvalidRecordError) do
      MessagePack::Schema.write_stream(io, [2, 1, 3], validator({minimum: 2}))
    end
    error.record.number.should eq(2)
    io.to_slice.should eq(2.to_msgpack)
  end

  it "writes one document per type" do
    io = IO::Memory.new
    MessagePack::Schema.to_stream(io, Closed, Tree)
    validator({type: "object", required: ["$ref"]}).valid_stream?(io.to_slice).should be_true
  end
end
