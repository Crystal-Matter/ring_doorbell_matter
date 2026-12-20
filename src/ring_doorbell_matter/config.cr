module RingDoorbellMatter
  class Config
    include YAML::Serializable
    include YAML::Serializable::Strict

    DEFAULT_MOTION_HOLD  =   30
    DEFAULT_BATTERY_POLL = 3600

    # The login the `login` command printed. Only read when it changes: Ring
    # replaces the token as it's used, and the one in use is kept beside the
    # Matter state.
    getter refresh_token : String?
    # Seconds a doorbell's motion sensor stays triggered after a press
    getter motion_hold : Int32 = DEFAULT_MOTION_HOLD
    # Seconds between reads of the doorbells and their batteries
    getter battery_poll : Int32 = DEFAULT_BATTERY_POLL
    # Whether motion at a doorbell triggers its sensor, as a press does
    getter? motion_triggers : Bool = false

    def initialize
    end

    def self.parse(yaml : String) : Config
      # every setting is optional, so the file may hold none
      config = yaml.blank? || YAML.parse(yaml).raw.nil? ? new : from_yaml(yaml)
      config.validate
      config
    rescue error : YAML::ParseException
      raise ArgumentError.new("Invalid configuration: #{error.message}")
    end

    # The login token, nil when the setting is empty
    def login_token : String?
      @refresh_token.try(&.strip).presence
    end

    def validate : Nil
      if (token = login_token) && token.matches?(/\s/)
        raise ArgumentError.new("refresh_token must be the token the login command printed, on one line")
      end
      unless (1..3600).includes?(@motion_hold)
        raise ArgumentError.new("motion_hold must be between 1 and 3600 seconds")
      end
      unless (60..86_400).includes?(@battery_poll)
        raise ArgumentError.new("battery_poll must be between 60 and 86400 seconds")
      end
    end
  end
end
