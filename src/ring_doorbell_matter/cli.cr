module RingDoorbellMatter
  module CLI
    DEFAULT_CONFIG  = "config.yaml"
    DEFAULT_STORAGE = "data/ring-doorbell-matter.yml"

    private NETWORK_RETRY_INTERVAL = 1.second

    HELP = <<-TEXT
      Usage: ring-doorbell-matter [login | --version]

      login   Asks for your Ring email, password and verification code, saves
              the login and prints a login token for the bridge's settings

      RING_CONFIG_FILE      Bridge configuration (default: #{DEFAULT_CONFIG})
      RING_TOKEN_FILE       The Ring login (default: ring.token beside the Matter state)
      MATTER_STORAGE_FILE   Persistent Matter state (default: #{DEFAULT_STORAGE})
      MATTER_PORT           Matter UDP port (default: #{Matter::Device::DEFAULT_PORT})
      LOG_LEVEL             Minimum log level (default: info)
      TEXT

    def self.run(args : Array(String) = ARGV) : Int32
      if args == ["--help"] || args == ["-h"]
        puts HELP
        return 0
      end
      if args == ["--version"]
        puts VERSION
        return 0
      end
      return Login.run(token_file) if args == ["login"]
      raise ArgumentError.new("Use --help for configuration") unless args.empty?

      serve
    rescue error : ArgumentError | IO::Error | Matter::Error | RingDoorbell::Error
      STDERR.puts "ring-doorbell-matter: #{error.message}"
      1
    end

    private def self.serve : Int32
      level = ::Log::Severity.parse(ENV["LOG_LEVEL"]? || "info")
      ::Log.setup("*", level)
      config = Config.parse(File.read(ENV["RING_CONFIG_FILE"]? || DEFAULT_CONFIG))
      storage_path = storage_file
      token_path = token_file
      port = matter_port(ENV["MATTER_PORT"]?)
      Log.info { "ring-doorbell-matter #{VERSION}" }

      stopping = Channel(Nil).new
      Process.on_terminate { stopping.close }
      return 0 unless ip_addresses = wait_for_network(stopping)

      Dir.mkdir_p(File.dirname(storage_path), mode: 0o700)
      storage = Matter::Storage::YamlFile.new(storage_path)
      if (token = config.login_token) && Login.seed(token, token_path)
        Log.info { "Using the Ring login from the settings" }
      end
      connector = -> { Controller.new(token_path).as(Controller::Control) }
      bridge = Bridge.new(config, storage, connector, port: port, ip_addresses: ip_addresses)

      bridge.start
      return 1 unless bridge.running?

      spawn do
        stopping.receive?
        bridge.shutdown!
      end
      bridge.await_shutdown
      0
    ensure
      storage.try { |backend| backend.close if backend.open? }
    end

    private def self.storage_file : String
      ENV["MATTER_STORAGE_FILE"]? || DEFAULT_STORAGE
    end

    private def self.token_file : String
      ENV["RING_TOKEN_FILE"]? || File.join(File.dirname(storage_file), "ring.token")
    end

    private def self.wait_for_network(stopping : Channel(Nil)) : Array(Socket::IPAddress)?
      addresses = Matter::Network.local_ip_addresses_by_interface.values.flatten
      if addresses.empty?
        Log.warn { "Waiting for a usable LAN address before starting Matter" }
        while addresses.empty?
          select
          when stopping.receive?
            return
          when timeout(NETWORK_RETRY_INTERVAL)
            addresses = Matter::Network.local_ip_addresses_by_interface.values.flatten
          end
        end
      end
      Matter::Network.select_local_ip_addresses(addresses)
    end

    private def self.matter_port(value : String?) : Int32
      return Matter::Device::DEFAULT_PORT unless value

      port = value.to_i?
      raise ArgumentError.new("MATTER_PORT must be an integer between 0 and 65535") unless port && (0..65_535).includes?(port)
      port
    end
  end
end
