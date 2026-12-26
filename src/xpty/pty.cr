module Xpty
  # A pseudo-terminal: an `IO` connected to the terminal side that child
  # processes see as their console.
  #
  # Use `Xpty.open` to create the PTY type native to the platform.
  abstract class Pty < IO
    # Returns the OS handle of the side this process reads and writes.
    abstract def fd

    # Returns the name of the PTY device.
    abstract def name : String

    # Sets the terminal size to *width* columns by *height* rows.
    #
    # Raises `IO::Error` if the size cannot be set.
    abstract def resize(width : Int32, height : Int32) : Nil

    # Returns the terminal size as `{width, height}`.
    #
    # Raises `IO::Error` if the size cannot be read.
    abstract def size : {Int32, Int32}

    # Closes this process's handle to the child side of the PTY, so reads
    # return end of file once no child has the terminal open.
    #
    # A child that closes its standard streams can cause that before it exits.
    # To keep what it writes to the terminal later, call this after
    # `Process#wait`, while another fiber reads. Spawning with the default
    # streams afterwards raises `IO::Error`.
    abstract def close_slave : Nil

    # :nodoc:
    #
    # Limits how long each `#read` waits for output before it raises
    # `IO::TimeoutError`.
    abstract def read_timeout=(value : Time::Span?)

    # Returns the ID of the process group in the foreground of the PTY: the
    # job a terminal would send Ctrl+C to.
    #
    # Raises `IO::Error` if no child has made the PTY its controlling
    # terminal.
    abstract def foreground_process_group : Int64

    # Sends *signal* to every process in the `#foreground_process_group`,
    # the way a terminal delivers Ctrl+C or Ctrl+Z.
    #
    # Unlike `Process#signal`, this also reaches the job a shell is running.
    # Raises `IO::Error` if the PTY has no foreground process group, and
    # `RuntimeError` if the signal cannot be sent.
    #
    # ```
    # pty.signal_foreground(Signal::INT)
    # ```
    abstract def signal_foreground(signal : Signal) : Nil

    # Starts *command* with its standard streams connected to the PTY and
    # returns the running `Process`.
    #
    # *command*, *args*, *env*, *clear_env*, *shell* and *chdir* behave as in
    # `Process.new`. Raises `File::NotFoundError` or `File::AccessDeniedError`
    # if *command* cannot be executed.
    abstract def spawn(command : String, args : Enumerable(String)? = nil, *,
                       env : Process::Env = nil, clear_env : Bool = false, shell : Bool = false,
                       chdir : Path | String? = nil) : Process

    # Reads the PTY until end of file and yields each chunk of output.
    #
    # The yielded slice is reused between chunks and only valid inside the
    # block. Returns once the PTY reports end of file (see `#close_slave`) or
    # is closed by another fiber.
    #
    # ```
    # pty.each_output { |chunk| STDOUT.write(chunk) }
    # ```
    def each_output(buffer_size : Int32 = 4096, & : Bytes ->) : Nil
      buffer = Bytes.new(buffer_size)
      loop do
        n = begin
          read(buffer)
        rescue ex : IO::Error
          raise ex unless closed?
          0
        end
        break if n == 0
        yield buffer[0, n]
      end
    end

    # Resizes the PTY to match the terminal behind *source*, now and whenever
    # this process receives `Signal::WINCH`, until `#unfollow_size` or
    # `IO#close`.
    #
    # While any PTY follows a size, xpty owns the `Signal::WINCH` handler and
    # replaces any handler set with `Signal#trap`. Raises `IO::Error` if
    # *source* is not a terminal, and `UnsupportedError` on Windows.
    #
    # ```
    # pty.follow_size(STDIN)
    # ```
    def follow_size(source : IO::FileDescriptor = STDIN) : Nil
      {% if flag?(:unix) %}
        SizeFollower.add(self, source)
      {% else %}
        raise UnsupportedError.new("Xpty: SIGWINCH is not available on this platform")
      {% end %}
    end

    # Stops `#follow_size`. Does nothing if the PTY does not follow a size.
    def unfollow_size : Nil
      {% if flag?(:unix) %}
        SizeFollower.remove(self)
      {% end %}
    end
  end
end
