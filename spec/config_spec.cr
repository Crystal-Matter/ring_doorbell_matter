require "./spec_helper"

private def parse(yaml : String) : RingDoorbellMatter::Config
  RingDoorbellMatter::Config.parse(yaml)
end

describe RingDoorbellMatter::Config do
  it "parses the example configuration" do
    config = parse(File.read("#{__DIR__}/../config.example.yaml"))
    config.motion_hold.should eq(30)
    config.battery_poll.should eq(3600)
    config.motion_triggers?.should be_false
    config.login_token.should be_nil
  end

  it "keeps the example within the schema" do
    schema = JSON.parse(File.read("#{__DIR__}/../config.schema.json"))
    schema["required"]?.should be_nil
    example = YAML.parse(File.read("#{__DIR__}/../config.example.yaml")).as_h.keys.map(&.as_s)
    (example - schema["properties"].as_h.keys).should be_empty
    schema["properties"]["refresh_token"]["x-secret"].as_bool.should be_true
  end

  it "needs no settings at all" do
    {"", "\n", "# nothing set\n", "{}"}.each do |yaml|
      config = parse(yaml)
      config.motion_hold.should eq(30)
      config.battery_poll.should eq(3600)
      config.motion_triggers?.should be_false
    end
  end

  it "takes an empty login token as none" do
    parse(%(refresh_token: "")).login_token.should be_nil
    parse(%(refresh_token: " abc ")).login_token.should eq("abc")
  end

  it "rejects unknown keys" do
    expect_raises(ArgumentError, "Invalid configuration") { parse("password: secret") }
  end

  it "validates each setting" do
    expect_raises(ArgumentError, "refresh_token must be") { parse(%(refresh_token: "two words")) }
    expect_raises(ArgumentError, "motion_hold must be") { parse("motion_hold: 0") }
    expect_raises(ArgumentError, "motion_hold must be") { parse("motion_hold: 3601") }
    expect_raises(ArgumentError, "battery_poll must be") { parse("battery_poll: 59") }
  end
end
