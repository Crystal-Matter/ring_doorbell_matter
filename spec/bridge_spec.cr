require "./spec_helper"

private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
private alias Switch = Matter::Cluster::Switch
private alias Occupancy = Matter::Cluster::OccupancySensing
private alias PowerSource = Matter::Cluster::PowerSource
private alias Descriptor = Matter::Cluster::Descriptor
private alias Bridge = RingDoorbellMatter::Bridge
private alias DoorbellInfo = RingDoorbellMatter::Controller::DoorbellInfo

# A Ring account that answers from what it's given
private class FakeRing
  include RingDoorbellMatter::Controller::Control

  property doorbell_list = [DoorbellInfo.new(111_i64, "Front Entrance", 62)]
  property batteries = {} of Int64 => Int32
  property? authenticated : Bool = true
  # what Ring fails every request with
  property failure : Exception?
  getter listens = 0
  getter stops = 0

  @ding : Proc(Int64?, Nil)?
  @motion : Proc(Int64?, Nil)?

  def doorbells : Array(DoorbellInfo)
    @failure.try { |error| raise error }
    @doorbell_list
  end

  def battery_level(id : Int64) : Int32?
    @batteries[id]?
  end

  def listen : Nil
    @listens += 1
  end

  def stop : Nil
    @stops += 1
  end

  def on_ding(&block : Int64? -> Nil) : Nil
    @ding = block
  end

  def on_motion(&block : Int64? -> Nil) : Nil
    @motion = block
  end

  # Ring pushes a press, or motion
  def press(id : Int64?) : Nil
    @ding.try(&.call(id))
  end

  def move(id : Int64?) : Nil
    @motion.try(&.call(id))
  end
end

# A bridge that a home app has, or hasn't, without commissioning it
private class SpecBridge < RingDoorbellMatter::Bridge
  property? commissioned : Bool = false
end

private def bridge_for(fake : FakeRing = FakeRing.new, storage : Matter::Storage::Backend = Matter::Storage::Memory.new,
                       yaml : String = "", motion_hold : Time::Span = 40.milliseconds,
                       connector : (-> RingDoorbellMatter::Controller::Control)? = nil) : SpecBridge
  connector ||= -> { fake.as(RingDoorbellMatter::Controller::Control) }
  SpecBridge.new(RingDoorbellMatter::Config.parse(yaml), storage, connector, port: 0,
    ip_addresses: [Socket::IPAddress.new("127.0.0.1", 0)], motion_hold: motion_hold)
end

# A bridge that has read the account's doorbells once
private def front(fake : FakeRing = FakeRing.new, **options) : {SpecBridge, FakeRing}
  bridge = bridge_for(fake, **options)
  bridge.account.process
  {bridge, fake}
end

private def device(bridge : Bridge, name : String) : Matter::Endpoint
  bridge.endpoint_ids.each do |id|
    endpoint = bridge.node.endpoint!(id)
    return endpoint if endpoint.get_cluster(Info).try(&.node_label) == name
  end
  raise "no device named #{name}"
end

private def device_types(endpoint : Matter::Endpoint) : Array(UInt32)
  endpoint.get_cluster!(Descriptor).device_type_list.map(&.device_type)
end

private def sensor(bridge : Bridge, name : String = "Front Entrance") : Occupancy
  device(bridge, "#{name} Motion").get_cluster!(Occupancy)
end

private def power(bridge : Bridge, name : String = "Front Entrance") : PowerSource
  device(bridge, "#{name} Motion").get_cluster!(PowerSource)
end

private def wait_until(timeout : Time::Span = 2.seconds, &) : Nil
  deadline = Time.instant + timeout
  until yield
    raise "condition not met within #{timeout}" if Time.instant > deadline
    sleep 1.millisecond
  end
end

describe RingDoorbellMatter::Bridge do
  it "bridges each doorbell as a doorbell and a motion sensor" do
    fake = FakeRing.new
    fake.doorbell_list = [DoorbellInfo.new(222_i64, "Back Door", nil), DoorbellInfo.new(111_i64, "Front Entrance", 62)]
    bridge, _ = front(fake)
    bridge.doorbell_ids.should eq([111_i64, 222_i64])

    {"Front Entrance", "Back Door"}.each do |name|
      doorbell = device(bridge, name)
      doorbell.parent_endpoint_id.should eq(Bridge::AGGREGATOR_ENDPOINT)
      device_types(doorbell).should contain(Matter::DeviceType::DOORBELL)
      device_types(doorbell).should contain(Matter::DeviceType::BRIDGED_NODE)
      button = doorbell.get_cluster!(Switch)
      button.feature_map.momentary_switch?.should be_true
      button.current_position.should eq(Bridge::RELEASED)
      doorbell.get_cluster!(Descriptor).client_list.should contain(Matter::Cluster::Chime::CLUSTER_ID)

      motion = device(bridge, "#{name} Motion")
      motion.parent_endpoint_id.should eq(Bridge::AGGREGATOR_ENDPOINT)
      device_types(motion).should contain(Matter::DeviceType::OCCUPANCY_SENSOR)
      device_types(motion).should contain(Matter::DeviceType::BRIDGED_NODE)
      motion.get_cluster!(Info).unique_id.should_not eq(doorbell.get_cluster!(Info).unique_id)
    end
    bridge.node.endpoint!(Bridge::AGGREGATOR_ENDPOINT).get_cluster!(Descriptor).parts_list.size.should eq(4)
  end

  it "reports a battery for a doorbell that has one, and none for a wired one" do
    fake = FakeRing.new
    fake.doorbell_list = [DoorbellInfo.new(111_i64, "Front Entrance", 62), DoorbellInfo.new(222_i64, "Back Door", nil)]
    bridge, _ = front(fake)

    battery = device(bridge, "Front Entrance Motion")
    device_types(battery).should contain(Matter::DeviceType::POWER_SOURCE)
    source = battery.get_cluster!(PowerSource)
    source.feature_map.battery?.should be_true
    # Matter counts in half percent
    source.bat_percent_remaining.should eq(124_u8)
    source.bat_charge_level.should eq(PowerSource::BatChargeLevel::Ok)

    wired = device(bridge, "Back Door Motion")
    wired.get_cluster(PowerSource).should be_nil
    device_types(wired).should_not contain(Matter::DeviceType::POWER_SOURCE)
  end

  it "keeps its pairing code across restarts" do
    storage = Matter::Storage::Memory.new
    first = bridge_for(storage: storage)
    code = {first.discriminator, first.setup_pin, first.unique_id}
    second = bridge_for(storage: storage)
    {second.discriminator, second.setup_pin, second.unique_id}.should eq(code)
  end

  it "presses the doorbell's button and triggers its sensor, which clears after the hold time" do
    bridge, fake = front
    motion = sensor(bridge)
    motion.occupied?.should be_false

    fake.press(111_i64)
    motion.occupied?.should be_true
    device(bridge, "Front Entrance").get_cluster!(Switch).current_position.should eq(Bridge::RELEASED)
    wait_until { !motion.occupied? }
  end

  it "starts the hold time over when the doorbell is pressed again" do
    bridge, fake = front(motion_hold: 120.milliseconds)
    motion = sensor(bridge)

    fake.press(111_i64)
    sleep 70.milliseconds
    fake.press(111_i64)
    # past the first press's time, inside the second's
    sleep 80.milliseconds
    motion.occupied?.should be_true
    wait_until { !motion.occupied? }
  end

  it "triggers only the doorbell that was pressed" do
    fake = FakeRing.new
    fake.doorbell_list = [DoorbellInfo.new(111_i64, "Front Entrance", 62), DoorbellInfo.new(222_i64, "Back Door", 90)]
    bridge, _ = front(fake)

    fake.press(222_i64)
    sensor(bridge, "Back Door").occupied?.should be_true
    sensor(bridge, "Front Entrance").occupied?.should be_false

    # without an ID it could be either
    fake.press(nil)
    sensor(bridge, "Front Entrance").occupied?.should be_false
  end

  it "takes a press without an ID as the only doorbell's, and ignores one it doesn't know" do
    bridge, fake = front
    fake.press(999_i64)
    sensor(bridge).occupied?.should be_false
    fake.press(nil)
    sensor(bridge).occupied?.should be_true
  end

  it "triggers the sensor on motion only when that's turned on" do
    bridge, fake = front
    fake.move(111_i64)
    sensor(bridge).occupied?.should be_false

    bridge, fake = front(yaml: "motion_triggers: true")
    fake.move(111_i64)
    sensor(bridge).occupied?.should be_true
    # motion isn't a press
    device(bridge, "Front Entrance").get_cluster!(Switch).current_position.should eq(Bridge::RELEASED)
  end

  it "shows the battery read fresh, and how low it is" do
    fake = FakeRing.new
    fake.batteries[111_i64] = 15
    bridge, _ = front(fake)
    power(bridge).bat_percent_remaining.should eq(30_u8)
    power(bridge).bat_charge_level.should eq(PowerSource::BatChargeLevel::Warning)

    bridge.with_protocol_lock { bridge.battery(111_i64, 8) }
    power(bridge).bat_percent_remaining.should eq(16_u8)
    power(bridge).bat_charge_level.should eq(PowerSource::BatChargeLevel::Critical)

    # a level that wasn't read leaves the last one
    bridge.with_protocol_lock { bridge.battery(111_i64, nil) }
    power(bridge).bat_percent_remaining.should eq(16_u8)
  end

  it "reads the doorbells again only when that's due" do
    fake = FakeRing.new
    bridge, _ = front(fake)
    fake.doorbell_list = [DoorbellInfo.new(111_i64, "Renamed", 62)]
    bridge.account.process
    device(bridge, "Front Entrance").number.should be > Bridge::AGGREGATOR_ENDPOINT
  end

  it "shows a doorbell that Ring says is offline as not responding" do
    fake = FakeRing.new
    fake.doorbell_list = [DoorbellInfo.new(111_i64, "Front Entrance", 62, online: false)]
    bridge, _ = front(fake)
    device(bridge, "Front Entrance").get_cluster!(Info).reachable?.should be_false
    device(bridge, "Front Entrance Motion").get_cluster!(Info).reachable?.should be_false

    bridge.with_protocol_lock { bridge.sync([DoorbellInfo.new(111_i64, "Front Entrance", 62)]) }
    device(bridge, "Front Entrance").get_cluster!(Info).reachable?.should be_true
  end

  it "renames a doorbell that was renamed in Ring, on the same endpoints" do
    bridge, _ = front
    endpoints = {device(bridge, "Front Entrance").number, device(bridge, "Front Entrance Motion").number}

    bridge.with_protocol_lock { bridge.sync([DoorbellInfo.new(111_i64, "Front Gate", 62)]) }
    {device(bridge, "Front Gate").number, device(bridge, "Front Gate Motion").number}.should eq(endpoints)
  end

  it "cuts a long Ring name to fit a Matter name" do
    long = DoorbellInfo.new(111_i64, "The doorbell at the front entrance gate", 62)
    Bridge.name_of(long).should eq("The doorbell at the front")
    Bridge.name_of(DoorbellInfo.new(1_i64, "Portão da frente número cinquenta", nil)).bytesize.should be <= 25
    Bridge.name_of(DoorbellInfo.new(1_i64, "  ", nil)).should eq("Doorbell")

    bridge, _ = front
    bridge.with_protocol_lock { bridge.sync([long]) }
    device(bridge, "The doorbell at the front Motion").get_cluster!(Info).node_label.as(String).bytesize.should be <= 32
  end

  it "removes a doorbell that left the account and never reuses its endpoints" do
    fake = FakeRing.new
    fake.doorbell_list = [DoorbellInfo.new(111_i64, "Front Entrance", 62), DoorbellInfo.new(222_i64, "Back Door", 90)]
    bridge, _ = front(fake)
    highest = bridge.endpoint_ids.max

    bridge.with_protocol_lock { bridge.sync([DoorbellInfo.new(111_i64, "Front Entrance", 62)]) }
    bridge.doorbell_ids.should eq([111_i64])
    # the aggregator and the one doorbell's two devices
    bridge.endpoint_ids.size.should eq(3)

    bridge.with_protocol_lock { bridge.sync(fake.doorbell_list) }
    device(bridge, "Back Door").number.should be > highest
    device(bridge, "Back Door Motion").number.should be > highest
  end

  it "keeps the doorbells when Ring lists none" do
    bridge, _ = front
    bridge.with_protocol_lock { bridge.sync([] of DoorbellInfo) }
    bridge.doorbell_ids.should eq([111_i64])
  end

  it "swaps the sensor when a doorbell's battery appears" do
    fake = FakeRing.new
    fake.doorbell_list = [DoorbellInfo.new(111_i64, "Front Entrance", nil)]
    bridge, _ = front(fake)
    device(bridge, "Front Entrance Motion").get_cluster(PowerSource).should be_nil

    bridge.with_protocol_lock { bridge.sync([DoorbellInfo.new(111_i64, "Front Entrance", 80)]) }
    power(bridge).bat_percent_remaining.should eq(160_u8)
  end

  it "restores the doorbells on the same endpoints before Ring answers" do
    storage = Matter::Storage::Memory.new
    first, _ = front(storage: storage)
    first.record_structure
    endpoints = {device(first, "Front Entrance").number, device(first, "Front Entrance Motion").number}

    offline = FakeRing.new
    offline.authenticated = false
    second = bridge_for(offline, storage: storage)
    second.doorbell_ids.should eq([111_i64])
    {device(second, "Front Entrance").number, device(second, "Front Entrance Motion").number}.should eq(endpoints)
    second.record_structure.should be_false

    # presses reach a restored doorbell
    second.with_protocol_lock { second.pressed(111_i64) }
    sensor(second).occupied?.should be_true
  end
end

describe RingDoorbellMatter::Account do
  it "waits for a login, reading it again each time" do
    fake = FakeRing.new
    fake.authenticated = false
    connects = 0
    connector = -> do
      connects += 1
      fake.as(RingDoorbellMatter::Controller::Control)
    end
    bridge = bridge_for(fake, connector: connector)

    bridge.account.process.should eq(RingDoorbellMatter::Account::RETRY)
    bridge.account.process.should eq(RingDoorbellMatter::Account::RETRY)
    connects.should eq(2)
    bridge.doorbell_ids.should be_empty

    fake.authenticated = true
    bridge.account.process.should eq(RingDoorbellMatter::Account::TICK)
    bridge.doorbell_ids.should eq([111_i64])
  end

  it "listens for presses once a home app has the bridge" do
    bridge, fake = front
    fake.listens.should eq(0)

    bridge.commissioned = true
    3.times { bridge.account.process }
    fake.listens.should eq(1)
  end

  it "shows the doorbells as not responding when Ring rejects the login, and waits before trying again" do
    storage = Matter::Storage::Memory.new
    front(storage: storage)

    fake = FakeRing.new
    fake.failure = RingDoorbell::AuthError.new("authentication failed: invalid_grant")
    bridge = bridge_for(fake, storage: storage)
    bridge.account.process.should eq(RingDoorbellMatter::Account::LOGIN_RETRY)
    device(bridge, "Front Entrance").get_cluster!(Info).reachable?.should be_false
    device(bridge, "Front Entrance Motion").get_cluster!(Info).reachable?.should be_false
    fake.stops.should eq(1)

    # somebody logged in again
    fake.failure = nil
    bridge.account.process.should eq(RingDoorbellMatter::Account::TICK)
    device(bridge, "Front Entrance").get_cluster!(Info).reachable?.should be_true
  end

  it "keeps the doorbells as they are when Ring doesn't answer, and tries again soon" do
    fake = FakeRing.new
    fake.failure = RingDoorbell::ConnectionError.new("could not reach api.ring.com")
    storage = Matter::Storage::Memory.new
    front(storage: storage)

    bridge = bridge_for(fake, storage: storage)
    bridge.account.process.should eq(RingDoorbellMatter::Account::RETRY)
    bridge.doorbell_ids.should eq([111_i64])
    device(bridge, "Front Entrance").get_cluster!(Info).reachable?.should be_true
  end
end
