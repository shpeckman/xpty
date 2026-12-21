{% skip_file unless flag?(:unix) %}

require "../lib_xpty"

# Additive extension of the stdlib process internals: it reuses the private
# fork/exec machinery of `Process.new` (signal reset, error pipe, PATH lookup)
# and adds the session setup that `Process.new` cannot express. Nothing here
# changes how the stdlib spawns other processes.
struct Crystal::System::Process
  # :nodoc:
  #
  # Spawns like `.spawn` but, when *ctty* is given, makes the child a session
  # leader with *ctty* as its controlling terminal before `exec`.
  def self.xpty_spawn(prepared_args, env, clear_env, input, output, error, chdir, ctty : LibC::Int?) : LibC::PidT
    r, w = FileDescriptor.system_pipe

    envp = Env.make_envp(env, clear_env)

    pid = fork_for_exec
    if !pid
      LibC.close(r)
      begin
        # Only async-signal-safe calls between fork and exec: no allocation.
        if ctty && (LibXpty.setsid == -1 || LibXpty.ioctl(ctty, Xpty::Sys::TIOCSCTTY, 0) == -1)
          byte = 2_u8
        else
          try_replace(prepared_args, envp, input, output, error, chdir)
          byte = 1_u8
        end
        errno = Errno.value.to_i32
        FileDescriptor.write_fully(w, pointerof(byte))
        FileDescriptor.write_fully(w, pointerof(errno))
      rescue ex
        byte = 0_u8
        message = ex.inspect_with_backtrace
        FileDescriptor.write_fully(w, pointerof(byte))
        FileDescriptor.write_fully(w, message.to_slice)
      ensure
        LibC.close(w)
        LibC._exit 127
      end
    end

    LibC.close(w)
    reader_pipe = IO::FileDescriptor.new(r)

    begin
      case reader_pipe.read_byte
      when nil
        # Pipe closed on exec: success.
      when 0
        message = reader_pipe.gets_to_end
        raise RuntimeError.new("Error executing process: '#{prepared_args[0]}': #{message}")
      when 1
        raise_exception_from_errno(prepared_args[0], read_errno(reader_pipe))
      when 2
        raise RuntimeError.from_os_error("Error setting controlling terminal for '#{prepared_args[0]}'", read_errno(reader_pipe))
      else
        raise RuntimeError.new("BUG: Invalid error response received from subprocess")
      end
    ensure
      reader_pipe.close
    end

    pid
  end

  # The child writes errno in native byte order, so read it back the same way.
  private def self.read_errno(io : IO) : Errno
    buf = uninitialized StaticArray(UInt8, 4)
    io.read_fully(buf.to_slice)
    Errno.new(buf.unsafe_as(Int32))
  end
end
