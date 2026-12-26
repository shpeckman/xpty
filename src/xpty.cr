require "./xpty/pty"
require "./xpty/unix_pty"
require "./xpty/unsupported_pty"
require "./xpty/size_follower"

# Platform-independent pseudo-terminals (PTYs).
#
# ```
# Xpty.open(80, 24) do |pty|
#   process = pty.spawn("sh", ["-c", "echo hello"])
#   pty.gets # => "hello"
#   process.wait
# end
# ```
module Xpty
  VERSION = {{ `shards version #{__DIR__}`.chomp.stringify }}

  # Raised when a feature is not available on the current platform.
  class UnsupportedError < Exception
  end

  # Opens a PTY of *width* columns by *height* rows.
  #
  # Returns a `UnixPty` on Unix. A negative *width* or *height* leaves the size
  # at the system default. The caller must `IO#close` the PTY. Raises
  # `UnsupportedError` on Windows.
  def self.open(width : Int32 = -1, height : Int32 = -1) : Pty
    {% if flag?(:unix) %}
      UnixPty.new(width, height)
    {% else %}
      raise UnsupportedError.new("Xpty: ConPTY is not implemented yet")
    {% end %}
  end

  # Opens a PTY like `.open`, yields it, closes it when the block returns and
  # returns the block's value.
  def self.open(width : Int32 = -1, height : Int32 = -1, & : Pty -> T) : T forall T
    pty = open(width, height)
    begin
      yield pty
    ensure
      pty.close
    end
  end

  # Runs *command* in a new PTY of *width* columns by *height* rows, copies
  # everything it writes to *output* and returns its exit status.
  #
  # *command*, *args*, *env*, *clear_env*, *shell* and *chdir* behave as in
  # `Process.new`. Output keeps terminal line endings (`"\r\n"`). Returns once
  # the command has exited and no process has the terminal open.
  #
  # The child gets no input, so a command that waits for input or starts a
  # pager only ends with a *timeout*. If that much time passes before `.run`
  # can return, raises `IO::TimeoutError`. A write to *output* that blocks is
  # not interrupted.
  #
  # On a timeout, or if writing to *output* raises, sends `Signal::TERM` to the
  # command, but not to its children, and raises without waiting for the
  # command to exit.
  #
  # Raises `File::NotFoundError` or `File::AccessDeniedError` if *command*
  # cannot be executed, and `UnsupportedError` on Windows.
  #
  # ```
  # Xpty.run("ls", ["--color=auto"], output: STDOUT)
  # Xpty.run("make", output: STDOUT, timeout: 5.minutes)
  # ```
  def self.run(command : String, args : Enumerable(String)? = nil, *, output : IO,
               width : Int32 = 80, height : Int32 = 24,
               env : Process::Env = nil, clear_env : Bool = false, shell : Bool = false,
               chdir : Path | String? = nil, timeout : Time::Span? = nil) : Process::Status
    deadline = Time.instant + timeout if timeout
    open(width, height) do |pty|
      process = pty.spawn(command, args, env: env, clear_env: clear_env, shell: shell, chdir: chdir)
      status = Channel(Process::Status).new(1)
      # The child side stays open until the command has exited. Otherwise Linux
      # reports end of file as soon as the command closes its standard streams,
      # although it can still write to /dev/tty. Reading goes on during the
      # wait, because a macOS session leader cannot exit while its output is
      # unread.
      spawn do
        status.send process.wait
      ensure
        status.close
        pty.close_slave
      end
      begin
        limit_read(pty, deadline)
        pty.each_output do |chunk|
          output.write(chunk)
          limit_read(pty, deadline)
        end
      rescue ex
        terminate(process)
        raise ex
      end
      status.receive
    end
  end

  # Makes the next read of *pty* time out at *deadline*. Raises if that has
  # passed, because a read that finds output waiting never times out.
  private def self.limit_read(pty : Pty, deadline : Time::Instant?) : Nil
    return unless deadline
    remaining = deadline - Time.instant
    raise IO::TimeoutError.new("Read timed out") unless remaining.positive?
    pty.read_timeout = remaining
  end

  # Terminates *process* unless it has already exited, which must not replace
  # the error the caller is about to raise.
  private def self.terminate(process : Process) : Nil
    process.terminate unless process.terminated?
  rescue RuntimeError
    # It exited in between, or runs as another user.
  end

  # Runs *command* like `.run` and returns its output and exit status.
  #
  # The output is lost if *timeout* runs out. To keep it, pass an `IO::Memory`
  # to `.run`.
  #
  # ```
  # output, status = Xpty.capture("sh", ["-c", "test -t 1 && echo tty"])
  # output # => "tty\r\n"
  # ```
  def self.capture(command : String, args : Enumerable(String)? = nil, *,
                   width : Int32 = 80, height : Int32 = 24,
                   env : Process::Env = nil, clear_env : Bool = false, shell : Bool = false,
                   chdir : Path | String? = nil, timeout : Time::Span? = nil) : {String, Process::Status}
    output = IO::Memory.new
    status = run(command, args, output: output, width: width, height: height,
      env: env, clear_env: clear_env, shell: shell, chdir: chdir, timeout: timeout)
    {output.to_s, status}
  end
end
