module RingDoorbellMatter
  # The doorbells of a Ring account. Each is two bridged Matter devices: a
  # doorbell, and a motion sensor that a press triggers, for home apps that
  # don't show doorbells yet. The sensor reports the battery level.
  class Bridge < Matter::Device
    AGGREGATOR_ENDPOINT = 1_u16
    FIRST_BELL_ENDPOINT = AGGREGATOR_ENDPOINT + 1
    STORAGE_COLLECTION  = "ring_doorbell"
    VENDOR_NAME         = "Ring"

    # Bump when a release changes a template's device types, clusters, features
    # or fixed attributes, so controllers read the bridge again
    STRUCTURE_REVISION = 1

    # What's added to a doorbell's name for its motion sensor
    SENSOR_SUFFIX = " Motion"
    # A Matter NodeLabel holds 32 bytes, and the sensor's one has the suffix
    MAX_NAME_BYTES = 32 - SENSOR_SUFFIX.bytesize

    # Battery percentages at and under which Matter is told the level is low
    BATTERY_WARNING  = 20
    BATTERY_CRITICAL = 10

    # The switch positions of a doorbell's button
    RELEASED = 0_u8
    PRESSED  = 1_u8

    # Matter::Device has a Log of its own, which this class would otherwise use
    private Log = RingDoorbellMatter::Log

    private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
    private alias Switch = Matter::Cluster::Switch
    private alias Occupancy = Matter::Cluster::OccupancySensing
    private alias PowerSource = Matter::Cluster::PowerSource
    private alias Identify = Matter::Cluster::Identify
    private alias DoorbellInfo = Controller::DoorbellInfo
    private record Identity, discriminator : UInt16, pin : UInt32, unique_id : String

    # A doorbell's endpoints
    private class Bell
      getter id : Int64
      getter doorbell : Matter::Endpoint
      getter sensor : Matter::Endpoint
      # Counts triggers, so only the last one's timer clears the sensor
      property trigger = 0

      def initialize(@id : Int64, @doorbell : Matter::Endpoint, @sensor : Matter::Endpoint)
      end

      def name : String
        doorbell.get_cluster!(Info).node_label || "Doorbell #{id}"
      end

      def button : Switch
        doorbell.get_cluster!(Switch)
      end

      def occupancy : Occupancy
        sensor.get_cluster!(Occupancy)
      end

      def power : PowerSource?
        sensor.get_cluster(PowerSource)
      end

      def infos : Array(Info)
        [doorbell.get_cluster!(Info), sensor.get_cluster!(Info)]
      end
    end

    private BUTTON_FEATURES = Switch::Feature::MomentarySwitch | Switch::Feature::MomentarySwitchRelease

    endpoint AGGREGATOR_ENDPOINT, device_type: Matter::DeviceType::AGGREGATOR

    # The doorbell as Matter describes one: a button that reports each press,
    # for a chime to answer
    endpoint_template :doorbell,
      device_type: [Matter::DeviceType::DOORBELL, Matter::DeviceType::BRIDGED_NODE],
      parameters: {name: String, unique_id: String, serial: String} do
      cluster Info, vendor_name: VENDOR_NAME, product_name: "Ring Doorbell", node_label: name,
        unique_id: unique_id, serial_number: serial, reachable: true
      cluster Switch, feature_map: BUTTON_FEATURES
      cluster Identify, identify_type: :none
      client_cluster Matter::Cluster::Chime::CLUSTER_ID
    end

    # A wired doorbell's motion sensor
    endpoint_template :sensor,
      device_type: [Matter::DeviceType::OCCUPANCY_SENSOR, Matter::DeviceType::BRIDGED_NODE],
      parameters: {name: String, unique_id: String, serial: String} do
      cluster Info, vendor_name: VENDOR_NAME, product_name: "Ring Doorbell Motion", node_label: name,
        unique_id: unique_id, serial_number: serial, reachable: true
      cluster Occupancy
      cluster Identify, identify_type: :none
    end

    # A battery doorbell's motion sensor. *battery* is in half percent.
    endpoint_template :battery_sensor,
      device_type: [Matter::DeviceType::OCCUPANCY_SENSOR, Matter::DeviceType::POWER_SOURCE,
                    Matter::DeviceType::BRIDGED_NODE],
      parameters: {name: String, unique_id: String, serial: String, battery: Int64} do
      cluster Info, vendor_name: VENDOR_NAME, product_name: "Ring Doorbell Motion", node_label: name,
        unique_id: unique_id, serial_number: serial, reachable: true
      cluster Occupancy
      cluster PowerSource,
        bat_percent_remaining: battery.to_u8,
        bat_charge_level: PowerSource::BatChargeLevel::Ok,
        bat_replacement_needed: false,
        bat_replaceability: PowerSource::BatReplaceability::UserReplaceable,
        bat_present: true
      cluster Identify, identify_type: :none
    end

    # The Ring name cut to what fits a Matter name with the sensor's suffix,
    # at a character
    def self.name_of(bell : DoorbellInfo) : String
      name = bell.name.strip
      while name.bytesize > MAX_NAME_BYTES
        name = name.rchop
      end
      name.strip.presence || "Doorbell"
    end

    def self.unique_id(id : Int64) : String
      Digest::SHA256.hexdigest("ring:#{id}")[0, 32]
    end

    def self.sensor_unique_id(id : Int64) : String
      Digest::SHA256.hexdigest("ring:#{id}/motion")[0, 32]
    end

    # Matter counts a battery in half percent
    def self.half_percent(level : Int32) : UInt8
      (level.clamp(0, 100) * 2).to_u8
    end

    def self.charge_level(level : Int32) : PowerSource::BatChargeLevel
      if level <= BATTERY_CRITICAL
        PowerSource::BatChargeLevel::Critical
      elsif level <= BATTERY_WARNING
        PowerSource::BatChargeLevel::Warning
      else
        PowerSource::BatChargeLevel::Ok
      end
    end

    getter account : Account

    @identity : Identity
    @bridge_storage : Matter::Storage::Backend
    @shutdown_started = Atomic(Bool).new(false)
    @bells = {} of Int64 => Bell
    @motion_hold : Time::Span

    # *connector* builds the Ring client from the saved login
    def initialize(config : Config, storage : Matter::Storage::Backend, connector : -> Controller::Control,
                   *, port : Int32 = DEFAULT_PORT, ip_addresses : Array(Socket::IPAddress)? = nil,
                   motion_hold : Time::Span = config.motion_hold.seconds, tick : Time::Span = Account::TICK,
                   retry : Time::Span = Account::RETRY)
      storage.open
      @bridge_storage = storage
      @identity = load_identity(storage)
      @motion_hold = motion_hold
      super(storage, ip_addresses: ip_addresses, port: port)
      @account = uninitialized Account
      @account = Account.new(config, self, connector, tick, retry)
      restore_bells
    end

    def device_name : String
      "Ring Doorbell Bridge"
    end

    def primary_device_type_id : UInt32
      Matter::DeviceType::ROOT_NODE
    end

    def vendor_id : UInt16
      Matter::SetupPayload::TEST_VENDOR_ID_MINIMUM
    end

    def product_id : UInt16
      0xE008_u16
    end

    def software_version : UInt32
      SOFTWARE_VERSION
    end

    def software_version_string : String
      VERSION
    end

    def discriminator : UInt16
      @identity.discriminator
    end

    def setup_pin : UInt32
      @identity.pin
    end

    def unique_id : String
      @identity.unique_id
    end

    def running? : Bool
      @started
    end

    # Whether a home app has the bridge
    def commissioned? : Bool
      !fabric_table.empty?
    end

    # The Ring IDs of the doorbells that are bridged
    def doorbell_ids : Array(Int64)
      @bells.keys.sort!
    end

    def shutdown! : Nil
      return if @shutdown_started.swap(true)

      begin
        @account.stop
      ensure
        super
      end
    end

    # Makes the bridged doorbells those of the account: adds new ones, renames
    # and removes the others. Call under the protocol lock.
    def sync(doorbells : Array(DoorbellInfo)) : Nil
      # Ring answering with no doorbells is far more often a fault than an
      # emptied account, and removing them would undo what a home has set up
      if doorbells.empty?
        Log.warn { "Ring lists no doorbells, #{@bells.empty? ? "there's nothing to bridge" : "keeping the ones it listed before"}" }
        return
      end

      wanted = doorbells.map(&.id).to_set
      @bells.reject { |id, _| wanted.includes?(id) }.each_value do |bell|
        Log.info { "Doorbell #{bell.name} left the Ring account, removing it" }
        remove(bell, notify: true)
      end

      doorbells.sort_by(&.id).each do |info|
        name = Bridge.name_of(info)
        bell = @bells[info.id]?
        # a doorbell whose battery appeared or went needs a different sensor
        if bell && bell.power.nil? != info.battery.nil?
          remove(bell, notify: true)
          bell = nil
        end

        if bell
          rename(bell, name)
        else
          bell = add(info, name)
          Log.info { "Bridged doorbell #{name} (Ring #{info.id}) on Matter endpoints #{bell.doorbell.number} and #{bell.sensor.number}" }
        end
        bell.infos.each { |cluster| cluster.reachable = info.online? unless cluster.reachable? == info.online? }
      end
      store_structure
    end

    # Shows a doorbell's battery as a percentage. Call under the protocol lock.
    def battery(id : Int64, level : Int32?) : Nil
      return unless level && (power = @bells[id]?.try(&.power))

      power.update_bat_percent_remaining(Bridge.half_percent(level))
      power.update_bat_charge_level(Bridge.charge_level(level))
    end

    # The doorbell was pressed: its button reports the press and its sensor is
    # triggered. *id* is nil when Ring left it out, which can only mean the
    # only doorbell. Call under the protocol lock.
    def pressed(id : Int64?) : Nil
      return unless bell = triggered(id, "Press")

      bell.button.initial_press(PRESSED)
      bell.button.short_release(RELEASED)
    end

    # Triggers the doorbell's sensor for the hold time, starting it over when
    # it's already triggered. Call under the protocol lock.
    def triggered(id : Int64?, source : String) : Bell?
      bell = id ? @bells[id]? : (@bells.first_value if @bells.size == 1)
      unless bell
        Log.debug { "#{source} at a doorbell that isn't bridged, Ring #{id.inspect}" }
        return
      end

      Log.info { "#{source} at #{bell.name}" }
      bell.occupancy.update_occupancy(true)
      trigger = bell.trigger += 1
      spawn(name: "ring motion #{bell.id}") do
        sleep @motion_hold
        with_protocol_lock do
          # not when it was triggered again, or removed, in the meantime
          bell.occupancy.update_occupancy(false) if bell.trigger == trigger && @bells[bell.id]? == bell
        end
      end
      bell
    end

    # Shows every doorbell as not responding, until Ring lists them again.
    # Call under the protocol lock.
    def offline : Nil
      @bells.each_value do |bell|
        bell.infos.each { |cluster| cluster.reachable = false if cluster.reachable? }
      end
    end

    protected def started_commissioning_mode : Nil
      payload = Matter::SetupPayload::QRCode.generate_qr_code(discriminator, setup_pin, vendor_id, product_id,
        capabilities: Matter::SetupPayload::QRCode::DiscoveryCapability::OnNetwork)
      puts "Matter QR payload: #{payload}"
      puts "Matter manual pairing code: #{Matter::SetupPayload.generate_manual_code(discriminator, setup_pin)}"
      STDOUT.flush
    end

    # Bumps ConfigurationVersion when the endpoints restored from storage
    # differ from the last run's, as after an upgrade that stores them
    # differently. The library counts the changes made while it runs itself.
    # Returns true when it bumped.
    def record_structure : Bool
      stored = @bridge_storage.read(STORAGE_COLLECTION, "structure").try { |record| record["fingerprint"]?.as?(String) }
      return false if stored == fingerprint

      basic_info.increase_configuration_version if stored
      store_structure
      !stored.nil?
    end

    protected def on_started : Nil
      if record_structure
        Log.info { "Bridge structure changed, ConfigurationVersion is now #{basic_info.configuration_version}" }
      end
      @account.start
    end

    private def store_structure : Nil
      @bridge_storage.write(STORAGE_COLLECTION, "structure", Matter::Storage::Document{"fingerprint" => fingerprint})
    end

    # Every bridged device's endpoint, in endpoint order
    private def fingerprint : String
      devices = endpoint_ids.sort.compact_map do |id|
        node.endpoint!(id).get_cluster(Info).try { |info| "#{id}=#{info.unique_id}" }
      end
      "#{STRUCTURE_REVISION}:#{devices.join(',')}"
    end

    # The library restores endpoints from storage. They're found again by the
    # Ring ID kept as their serial number, so a doorbell keeps its endpoints
    # when it's renamed, or when other doorbells come and go.
    private def restore_bells : Nil
      doorbells = {} of Int64 => Matter::Endpoint
      sensors = {} of Int64 => Matter::Endpoint
      stray = [] of Matter::Endpoint

      endpoint_ids.map { |id| node.endpoint!(id) }.each do |endpoint|
        next unless info = endpoint.get_cluster(Info)

        id = info.serial_number.try(&.to_i64?)
        if id && endpoint.get_cluster(Switch) && info.unique_id == Bridge.unique_id(id)
          doorbells[id] = endpoint
        elsif id && endpoint.get_cluster(Occupancy) && info.unique_id == Bridge.sensor_unique_id(id)
          sensors[id] = endpoint
        else
          stray << endpoint
        end
      end

      doorbells.each do |id, doorbell|
        if sensor = sensors.delete(id)
          @bells[id] = Bell.new(id, doorbell, sensor)
        else
          stray << doorbell
        end
      end
      # half a doorbell, or what an older version stored differently
      (stray + sensors.values).each { |endpoint| remove_endpoint(endpoint.number, notify_subscribers: false) }

      @bells.each_value do |bell|
        Log.info { "Restored doorbell #{bell.name} (Ring #{bell.id}) on Matter endpoints #{bell.doorbell.number} and #{bell.sensor.number}" }
      end
    end

    private def add(info : DoorbellInfo, name : String) : Bell
      serial = info.id.to_s
      doorbell = add_endpoint(:doorbell, new_endpoint_id, parent_endpoint: AGGREGATOR_ENDPOINT,
        name: name, unique_id: Bridge.unique_id(info.id), serial: serial)
      sensor = if battery = info.battery
                 add_endpoint(:battery_sensor, new_endpoint_id, parent_endpoint: AGGREGATOR_ENDPOINT,
                   name: "#{name}#{SENSOR_SUFFIX}", unique_id: Bridge.sensor_unique_id(info.id), serial: serial,
                   battery: Bridge.half_percent(battery).to_i64)
               else
                 add_endpoint(:sensor, new_endpoint_id, parent_endpoint: AGGREGATOR_ENDPOINT,
                   name: "#{name}#{SENSOR_SUFFIX}", unique_id: Bridge.sensor_unique_id(info.id), serial: serial)
               end
      @bells[info.id] = Bell.new(info.id, doorbell, sensor)
    end

    private def remove(bell : Bell, notify : Bool) : Nil
      @bells.delete(bell.id)
      remove_endpoint(bell.doorbell.number, notify_subscribers: notify)
      remove_endpoint(bell.sensor.number, notify_subscribers: notify)
    end

    private def rename(bell : Bell, name : String) : Nil
      doorbell, sensor = bell.infos
      return if doorbell.node_label == name

      Log.info { "Doorbell #{doorbell.node_label} is now #{name}" }
      doorbell.node_label = name
      sensor.node_label = "#{name}#{SENSOR_SUFFIX}"
    end

    # An endpoint number no device has had before. The library reuses a removed
    # endpoint's number, and a controller would take a new device on it for
    # the removed one, so the highest number handed out is stored.
    private def new_endpoint_id : UInt16
      stored = @bridge_storage.read(STORAGE_COLLECTION, "endpoints").try { |record| record["next"]?.as?(Int64) }
      id = {stored.try(&.to_u16) || FIRST_BELL_ENDPOINT, endpoint_ids.max + 1}.max
      @bridge_storage.write(STORAGE_COLLECTION, "endpoints", Matter::Storage::Document{"next" => id.to_i64 + 1})
      id
    end

    private def load_identity(storage : Matter::Storage::Backend) : Identity
      if record = storage.read(STORAGE_COLLECTION, "identity")
        return Identity.new(record["discriminator"].as(Int64).to_u16, record["pin"].as(Int64).to_u32,
          record["unique_id"].as(String))
      end

      identity = Identity.new(Matter::SetupPayload.generate_random_discriminator,
        Matter::SetupPayload.generate_random_pin, Matter::SetupPayload.generate_unique_id)
      storage.write(STORAGE_COLLECTION, "identity", Matter::Storage::Document{
        "discriminator" => identity.discriminator.to_i64, "pin" => identity.pin.to_i64,
        "unique_id" => identity.unique_id,
      })
      identity
    end
  end
end
