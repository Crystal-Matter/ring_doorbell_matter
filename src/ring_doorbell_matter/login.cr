module RingDoorbellMatter
  # The Ring login. Ring replaces the refresh token as it's used, so the one in
  # use is in the token file, beside the Matter state. It gets there from the
  # `login` command, or from a login token in the settings.
  module Login
    # A login token is this as URL-safe base64. The hardware ID is what the
    # login was made as, and Ring expects it with the refresh token.
    private struct Token
      include JSON::Serializable

      getter refresh_token : String
      getter hardware_id : String?

      def initialize(@refresh_token : String, @hardware_id : String? = nil)
      end
    end

    # The login in *state*, for the settings. Nil when it holds none.
    def self.token(state : RingDoorbell::StateFile) : String?
      state.refresh_token.try do |refresh_token|
        Base64.urlsafe_encode(Token.new(refresh_token, state.hardware_id).to_json, padding: false)
      end
    end

    # Where the login token that was last copied into *token_file* is noted
    def self.seed_file(token_file : String) : String
      "#{token_file}.seed"
    end

    # Copies a login token from the settings into the token file, once for each
    # token: the refresh token in it stops working as Ring replaces it. Also
    # takes a bare Ring refresh token. Returns whether it was copied.
    def self.seed(login_token : String, token_file : String) : Bool
      digest = Digest::SHA256.hexdigest(login_token)
      seed_file = seed_file(token_file)
      return false if File.exists?(seed_file) && File.read(seed_file).strip == digest

      token = parse(login_token)
      state = RingDoorbell::StateFile.load(token_file)
      if (hardware_id = token.hardware_id) && hardware_id != state.hardware_id
        state.hardware_id = hardware_id
        # push messages were registered for the other hardware ID
        state.fcm = nil
      end
      state.refresh_token = token.refresh_token
      save(state, token_file)
      File.write(seed_file, digest, perm: 0o600)
      true
    end

    # Saves *state* for the owner only, it holds the login
    def self.save(state : RingDoorbell::StateFile, token_file : String) : Nil
      Dir.mkdir_p(File.dirname(token_file), mode: 0o700)
      File.touch(token_file)
      File.chmod(token_file, 0o600)
      state.save(token_file)
    end

    private def self.parse(login_token : String) : Token
      Token.from_json(Base64.decode_string(login_token))
    rescue Base64::Error | JSON::ParseException | JSON::SerializableError
      Token.new(login_token)
    end

    # Asks for the Ring email, password and verification code, saves the login
    # to *token_file* and prints the login token. Returns the exit code.
    def self.run(token_file : String, input : IO = STDIN, output : IO = STDOUT) : Int32
      client = RingDoorbell::Client.new(token_file: token_file)
      email = ask(input, output, "Ring email: ") || return failed(output, "An email is required")
      password = ask(input, output, "Password: ", secret: true) || return failed(output, "A password is required")

      begin
        client.login(email, password)
      rescue error : RingDoorbell::TwoFactorRequired
        output.puts error.message
        code = ask(input, output, "Verification code: ") || return failed(output, "A verification code is required")
        client.login(email, password, code)
      end

      state = RingDoorbell::StateFile.load(token_file)
      File.chmod(token_file, 0o600)
      output.puts "Logged in. The login is saved to #{token_file}"
      output.puts
      output.puts "If the bridge doesn't keep its data there, paste this login token into its settings."
      output.puts "It's as good as your password, so don't keep it anywhere else:"
      output.puts
      output.puts token(state)
      0
    rescue error : RingDoorbell::Error | IO::Error
      failed(output, error.message || error.class.name)
    end

    private def self.failed(output : IO, message : String) : Int32
      output.puts "Login failed. #{message}"
      1
    end

    private def self.ask(input : IO, output : IO, prompt : String, secret : Bool = false) : String?
      output.print prompt
      output.flush
      answer = if secret && input.is_a?(IO::FileDescriptor) && input.tty?
                 line = input.noecho(&.gets)
                 output.puts
                 line
               else
                 input.gets
               end
      answer.try(&.strip).presence
    end
  end
end
