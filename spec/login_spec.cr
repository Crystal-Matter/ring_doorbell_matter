require "./spec_helper"

private alias Login = RingDoorbellMatter::Login

private def with_token_file(&)
  directory = File.tempname("ring-login")
  Dir.mkdir_p(directory)
  begin
    yield File.join(directory, "ring.token")
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def state(refresh_token : String?, hardware_id : String = "hardware-a") : RingDoorbell::StateFile
  state = RingDoorbell::StateFile.new
  state.refresh_token = refresh_token
  state.hardware_id = hardware_id
  state
end

describe RingDoorbellMatter::Login do
  it "has no login token for a state without a login" do
    Login.token(state(nil)).should be_nil
  end

  it "copies a login token into the token file, with the hardware ID it was made as" do
    with_token_file do |path|
      token = Login.token(state("refresh-1", "hardware-b")).as(String)
      token.should_not contain("refresh-1")

      Login.seed(token, path).should be_true
      saved = RingDoorbell::StateFile.load(path)
      saved.refresh_token.should eq("refresh-1")
      saved.hardware_id.should eq("hardware-b")
      File.info(path).permissions.value.should eq(0o600)
    end
  end

  it "copies a login token once, so the token Ring replaced it with is kept" do
    with_token_file do |path|
      token = Login.token(state("refresh-1")).as(String)
      Login.seed(token, path).should be_true

      # Ring replaced the refresh token while the bridge ran
      running = RingDoorbell::StateFile.load(path)
      running.refresh_token = "refresh-2"
      running.save(path)

      Login.seed(token, path).should be_false
      RingDoorbell::StateFile.load(path).refresh_token.should eq("refresh-2")
    end
  end

  it "copies a new login token over the one in use" do
    with_token_file do |path|
      Login.seed(Login.token(state("refresh-1")).as(String), path)
      Login.seed(Login.token(state("refresh-9")).as(String), path).should be_true
      RingDoorbell::StateFile.load(path).refresh_token.should eq("refresh-9")
    end
  end

  it "takes a bare Ring refresh token, keeping the hardware ID" do
    with_token_file do |path|
      state("old", "hardware-a").save(path)
      Login.seed("bare-refresh-token", path).should be_true
      saved = RingDoorbell::StateFile.load(path)
      saved.refresh_token.should eq("bare-refresh-token")
      saved.hardware_id.should eq("hardware-a")
    end
  end

  it "fails the login command without an email" do
    with_token_file do |path|
      output = IO::Memory.new
      Login.run(path, IO::Memory.new("\n"), output).should eq(1)
      output.to_s.should contain("An email is required")
      File.exists?(path).should be_false
    end
  end
end
