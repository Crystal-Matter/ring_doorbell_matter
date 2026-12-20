module RingDoorbellMatter
  # The Ring account's worker. It reads the doorbells and their batteries,
  # and passes on presses as Ring pushes them.
  #
  # Ring is only ever asked from this fiber and the Ring client's own, never
  # under the protocol lock: a request can take seconds and would hold up
  # every Matter request.
  class Account
    private alias Control = Controller::Control

    # How often the worker looks at what's due
    TICK = 5.seconds
    # How long to wait after Ring fails, or while there's no login
    RETRY = 15.seconds
    # How long to wait after Ring rejects the login. Asking again sooner
    # doesn't help, and Ring limits how often it's asked.
    LOGIN_RETRY = 10.minutes
    # How long shutdown waits for a request to Ring to finish
    STOP_TIMEOUT = 2.seconds

    @control : Control?
    @listening = false
    @next_read = Time.instant
    @problem : String?
    @waiting_for_commissioning = false

    @stopping = Channel(Nil).new
    @worker_done : Channel(Nil)?

    # *connector* builds the Ring client from the saved login. It's called
    # again after a login that didn't work, to read one made since.
    def initialize(@config : Config, @device : Bridge, @connector : -> Control,
                   @tick : Time::Span = TICK, @retry : Time::Span = RETRY,
                   @login_retry : Time::Span = LOGIN_RETRY)
    end

    def start : Nil
      done = Channel(Nil).new
      @worker_done = done
      spawn(name: "ring account") do
        work
      ensure
        done.close
      end
    end

    def stop : Nil
      return if @stopping.closed?

      @stopping.close
      if done = @worker_done
        select
        when done.receive?
        when timeout(STOP_TIMEOUT)
        end
      end
      disconnect
    end

    # One pass of the worker: reads the doorbells and their batteries when
    # that's due, and starts listening for presses once a home app has the
    # bridge. Returns how long to wait before the next. Run without the
    # protocol lock.
    def process : Time::Span
      control = @control ||= connect
      unless control.authenticated?
        # the login is read again next time, once somebody has made one
        @control = nil
        problem("There's no Ring login. Run the login command, or put a login token in the settings")
        return @retry
      end

      read(control) if Time.instant >= @next_read
      listen(control)
      working
      @tick
    rescue error : RingDoorbell::AuthError
      disconnect
      @device.with_protocol_lock { @device.offline }
      problem("Ring rejected the login, log in again. #{error.message}")
      @login_retry
    rescue error
      problem("Ring isn't answering. #{error.message || error.class.name}. Trying again every #{@retry.total_seconds.to_i} seconds")
      @retry
    end

    private def work : Nil
      until @stopping.closed?
        wait = process
        select
        when @stopping.receive?
          break
        when timeout(wait)
        end
      end
    end

    private def connect : Control
      control = @connector.call
      control.on_ding { |id| @device.with_protocol_lock { @device.pressed(id) } }
      control.on_motion do |id|
        @device.with_protocol_lock { @device.triggered(id, "Motion") } if @config.motion_triggers?
      end
      control
    end

    private def disconnect : Nil
      @listening = false
      @next_read = Time.instant
      @control.try(&.stop)
    rescue error
      Log.debug(exception: error) { "Ring didn't close cleanly" }
    ensure
      @control = nil
    end

    private def read(control : Control) : Nil
      doorbells = control.doorbells
      @device.with_protocol_lock { @device.sync(doorbells) }

      doorbells.each do |bell|
        # the list's battery level can be hours old
        level = begin
          control.battery_level(bell.id) || bell.battery
        rescue error : RingDoorbell::AuthError
          raise error
        rescue error : RingDoorbell::Error
          Log.debug { "Battery of #{bell.name} wasn't read. #{error.message}" }
          bell.battery
        end
        @device.with_protocol_lock { @device.battery(bell.id, level) }
      end
      @next_read = Time.instant + @config.battery_poll.seconds
    end

    # Presses are listened for once a home app has the bridge, there's nobody
    # to tell before
    private def listen(control : Control) : Nil
      return if @listening

      unless @device.commissioned?
        unless @waiting_for_commissioning
          Log.info { "Presses are listened for once the bridge is added to a home" }
          @waiting_for_commissioning = true
        end
        return
      end

      control.listen
      @listening = true
      Log.info { "Listening for presses" }
    end

    private def working : Nil
      Log.info { "Ring is answering again" } if @problem
      @problem = nil
    end

    private def problem(message : String) : Nil
      return if message == @problem

      Log.warn { message }
      @problem = message
    end
  end
end
