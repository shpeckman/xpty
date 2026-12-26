{% skip_file if flag?(:unix) %}

require "./pty"

module Xpty
  # :nodoc:
  #
  # Tells the compiler what the methods of `Pty` return on platforms without an
  # implementation. Programs that need such a type, for example inside `map`,
  # would not compile there otherwise. No instance is ever created, because
  # `Xpty.open` raises.
  class UnsupportedPty < Pty
    def fd : IO::FileDescriptor::Handle
      unsupported.as(IO::FileDescriptor::Handle)
    end

    def name : String
      unsupported.as(String)
    end

    def read(slice : Bytes) : Int32
      unsupported.as(Int32)
    end

    def read_timeout=(value : Time::Span?)
      unsupported.as(Time::Span?)
    end

    def write(slice : Bytes) : Nil
      unsupported.as(Nil)
    end

    def resize(width : Int32, height : Int32) : Nil
      unsupported.as(Nil)
    end

    def size : {Int32, Int32}
      unsupported.as({Int32, Int32})
    end

    def close_slave : Nil
      unsupported.as(Nil)
    end

    def foreground_process_group : Int64
      unsupported.as(Int64)
    end

    def signal_foreground(signal : Signal) : Nil
      unsupported.as(Nil)
    end

    def spawn(command : String, args : Enumerable(String)? = nil, *,
              env : Process::Env = nil, clear_env : Bool = false, shell : Bool = false,
              chdir : Path | String? = nil,
              input : Process::Stdio = self, output : Process::Stdio = self,
              error : Process::Stdio = self) : Process
      unsupported.as(Process)
    end

    # Callers cast the result: a method that only raises has the type
    # `NoReturn`, whatever its signature says.
    private def unsupported : NoReturn
      raise UnsupportedError.new
    end
  end
end
