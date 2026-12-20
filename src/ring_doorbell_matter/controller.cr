module RingDoorbellMatter
  # A Ring account, reached through Ring's cloud
  class Controller
    # A doorbell as Ring describes it. *battery* is a percentage, nil for a
    # doorbell that's wired or doesn't say.
    record DoorbellInfo, id : Int64, name : String, battery : Int32?, online : Bool = true do
      def online? : Bool
        online
      end
    end

    # What the worker asks of Ring. Specs stand in for Ring with one.
    module Control
      # Whether there's a login to try
      abstract def authenticated? : Bool
      # The account's doorbells
      abstract def doorbells : Array(DoorbellInfo)
      # A doorbell's battery as a percentage, read fresh
      abstract def battery_level(id : Int64) : Int32?
      # Starts receiving presses and motion as they happen. Does nothing when
      # it already is, and reconnects by itself.
      abstract def listen : Nil
      abstract def stop : Nil
      # A press, or an intercom's buzz. The ID is nil when Ring left it out.
      abstract def on_ding(&block : Int64? -> Nil) : Nil
      abstract def on_motion(&block : Int64? -> Nil) : Nil
    end

    include Control

    @client : RingDoorbell::Client

    def initialize(token_file : String)
      Dir.mkdir_p(File.dirname(token_file), mode: 0o700)
      @client = RingDoorbell::Client.new(token_file: token_file)
    end

    def authenticated? : Bool
      @client.authenticated?
    end

    def doorbells : Array(DoorbellInfo)
      @client.doorbells.map do |bell|
        DoorbellInfo.new(bell.id, bell.name.presence || "Doorbell #{bell.id}", bell.battery_level, bell.online?)
      end
    end

    def battery_level(id : Int64) : Int32?
      @client.battery_level(id)
    end

    def listen : Nil
      @client.listen
    end

    def stop : Nil
      @client.stop
    end

    def on_ding(&block : Int64? -> Nil) : Nil
      @client.on_ding { |event| block.call(event.device_id) }
    end

    def on_motion(&block : Int64? -> Nil) : Nil
      @client.on_motion { |event| block.call(event.device_id) }
    end
  end
end
