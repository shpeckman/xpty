{% skip_file unless flag?(:unix) %}

require "./lib_xpty"
require "./pty"
require "./system/process"

module Xpty
  # A classic Unix pseudo-terminal: a master side read and written by this
  # process and a slave side handed to child processes.
  #
  # ```
  # pty = Xpty::UnixPty.new(80, 24)
  # process = pty.spawn("sh", ["-c", "echo hello"])
  # pty.gets # => "hello"
  # process.wait
  # pty.close
  # ```
  #
  # The slave stays open in this process until `#close`, so reads block rather
  # than report end of file once a child exits. Call `#close_slave` after
  # spawning the last child to read to end of file instead.
  class UnixPty < Pty
    # `ptsname` returns a static buffer.
    @@ptsname_lock = Mutex.new

    # Returns the master side, read and written by this process.
    getter master : IO::FileDescriptor

    # Returns the slave side, connected to spawned processes.
    getter slave : IO::FileDescriptor

    # Returns the device path of the slave side, as seen by child processes
    # (for example in `$SSH_TTY`).
    getter slave_name : String

    # Set once a child took the PTY as its controlling terminal.
    @session_started = false

    # Set by `#close_slave` when the close is deferred to `#close` (macOS).
    @slave_released = false

    # Opens a new PTY of *width* columns by *height* rows.
    #
    # A negative *width* or *height* leaves the size at the system default.
    # Raises `IO::Error` if no PTY can be allocated or sized.
    def initialize(width : Int32 = -1, height : Int32 = -1)
      @master, @slave, @slave_name = self.class.open_pair
      @master.sync = true
      begin
        resize(width, height) if width >= 0 && height >= 0
      rescue ex
        close
        raise ex
      end
    end

    protected def self.open_pair : {IO::FileDescriptor, IO::FileDescriptor, String}
      fd = LibXpty.posix_openpt(Sys::OPENPT_FLAGS)
      raise IO::Error.from_errno("posix_openpt") if fd == -1

      master = IO::FileDescriptor.new(fd)
      begin
        master.close_on_exec = true
        raise IO::Error.from_errno("grantpt") unless LibXpty.grantpt(fd) == 0
        raise IO::Error.from_errno("unlockpt") unless LibXpty.unlockpt(fd) == 0

        name = @@ptsname_lock.synchronize do
          ptr = LibXpty.ptsname(fd)
          raise IO::Error.from_errno("ptsname") if ptr.null?
          String.new(ptr)
        end

        slave_fd = LibC.open(name, LibC::O_RDWR | Sys::O_NOCTTY | LibC::O_CLOEXEC)
        raise IO::Error.from_errno("open #{name}") if slave_fd == -1

        {master, IO::FileDescriptor.new(slave_fd), name}
      rescue ex
        master.close
        raise ex
      end
    end

    def fd : Int32
      @master.fd
    end

    def name : String
      "/dev/ptmx"
    end

    def tty? : Bool
      true
    end

    def read(slice : Bytes) : Int32
      @master.read(slice)
    rescue ex : IO::Error
      # Linux reports a hung-up slave as EIO rather than end of file.
      raise ex unless ex.os_error == Errno::EIO
      0
    end

    # :nodoc:
    def read_timeout=(value : Time::Span?)
      @master.read_timeout = value
    end

    def write(slice : Bytes) : Nil
      @master.write(slice)
    end

    def flush : Nil
      @master.flush
    end

    # Closes both sides of the PTY and stops `#follow_size`.
    def close : Nil
      unfollow_size
      @master.close
    ensure
      @slave.close
    end

    def closed? : Bool
      @master.closed?
    end

    def resize(width : Int32, height : Int32) : Nil
      set_winsize(width, height, 0, 0)
    end

    # Sets the terminal size to *width* columns by *height* rows, and the
    # pixel size to *x* by *y*.
    #
    # Raises `IO::Error` if the size cannot be set.
    def set_winsize(width : Int32, height : Int32, x : Int32, y : Int32) : Nil
      ws = LibXpty::Winsize.new(ws_row: height.to_u16, ws_col: width.to_u16, ws_xpixel: x.to_u16, ws_ypixel: y.to_u16)
      if LibXpty.ioctl(fd, Sys::TIOCSWINSZ, pointerof(ws)) == -1
        raise IO::Error.from_errno("ioctl TIOCSWINSZ")
      end
    end

    def size : {Int32, Int32}
      Sys.winsize(fd)
    end

    # Closes this process's handle to the child side of the PTY, so reads
    # return end of file once no child has the terminal open.
    #
    # A child that closes its standard streams can cause that before it exits.
    # To keep what it writes to the terminal later, call this after
    # `Process#wait`, while another fiber reads. Spawning with the default
    # streams afterwards raises `IO::Error`.
    #
    # On macOS, once a child has the PTY as controlling terminal, `#slave`
    # stays open until `#close`: macOS discards unread output when the child
    # side closes, and that child's exit already ends the output.
    def close_slave : Nil
      {% if flag?(:darwin) %}
        # The session leader's exit revokes the slave, so reads still report
        # end of file, without the output loss of a last close.
        if @session_started
          @slave_released = true
          return
        end
      {% end %}
      @slave.close
    end

    def foreground_process_group : Int64
      pgrp = LibXpty.tcgetpgrp(fd)
      raise IO::Error.from_errno("tcgetpgrp") if pgrp == -1
      # Linux and the BSDs report 0 when no session controls the PTY; kill(-0)
      # would signal our own group.
      raise IO::Error.new("PTY has no foreground process group") if pgrp == 0
      pgrp.to_i64
    end

    def signal_foreground(signal : Signal) : Nil
      if LibC.kill(-foreground_process_group.to_i32, signal.value) == -1
        raise RuntimeError.from_errno("kill")
      end
    end

    # Starts *command* with its standard streams connected to the PTY and
    # returns the running `Process`.
    #
    # *input*, *output* and *error* default to `#slave` and otherwise accept
    # anything `Process.new` does, such as `Process::Redirect::Pipe` or an
    # `IO`. When *input* is `#slave`, the child becomes a session leader with
    # the PTY as its controlling terminal, so job control and signals such as
    # Ctrl+C reach it. The other arguments behave as in `Process.new`.
    #
    # On macOS, such a child cannot finish exiting until its output has been
    # read, and its exit revokes the PTY, so a second session on the same PTY
    # raises `RuntimeError`.
    #
    # Raises `IO::Error` if a stream is `#slave` after `#close_slave`, and
    # `File::NotFoundError` or `File::AccessDeniedError` if *command* cannot
    # be executed.
    def spawn(command : String, args : Enumerable(String)? = nil, *,
              env : Process::Env = nil, clear_env : Bool = false, shell : Bool = false,
              chdir : Path | String? = nil,
              input : Process::Stdio = @slave, output : Process::Stdio = @slave,
              error : Process::Stdio = @slave) : Process
      if (@slave.closed? || @slave_released) && {input, output, error}.any? { |io| io.is_a?(IO) && io.same?(@slave) }
        raise IO::Error.new("Closed PTY slave")
      end
      process = Process.new(command, args, env, clear_env, shell, input, output, error, chdir, xpty_ctty: @slave)
      @session_started = true if input.is_a?(IO) && input.same?(@slave)
      process
    end
  end
end
