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
    # return end of file once every spawned child has exited.
    #
    # Spawning with the default streams afterwards raises `IO::Error`.
    abstract def close_slave : Nil

    # Starts *command* with its standard streams connected to the PTY and
    # returns the running `Process`.
    #
    # *command*, *args*, *env*, *clear_env*, *shell* and *chdir* behave as in
    # `Process.new`. Raises `File::NotFoundError` or `File::AccessDeniedError`
    # if *command* cannot be executed.
    abstract def spawn(command : String, args : Enumerable(String)? = nil, *,
                       env : Process::Env = nil, clear_env : Bool = false, shell : Bool = false,
                       chdir : Path | String? = nil) : Process
  end
end
