{% skip_file unless flag?(:unix) %}

require "c/fcntl"

# :nodoc:
lib LibXpty
  struct Winsize
    ws_row : UInt16
    ws_col : UInt16
    ws_xpixel : UInt16
    ws_ypixel : UInt16
  end

  fun posix_openpt(flags : LibC::Int) : LibC::Int
  fun grantpt(fd : LibC::Int) : LibC::Int
  fun unlockpt(fd : LibC::Int) : LibC::Int
  fun ptsname(fd : LibC::Int) : LibC::Char*
  fun setsid : LibC::PidT
  fun tcgetpgrp(fd : LibC::Int) : LibC::PidT
  fun ioctl(fd : LibC::Int, request : LibC::ULong, ...) : LibC::Int
end

module Xpty
  # :nodoc:
  #
  # Platform constants missing from the stdlib `LibC` bindings. The ioctl
  # numbers below are the asm-generic values used by every Linux target
  # Crystal supports, and the `_IOW`/`_IOR`/`_IO('t', …)` encodings shared by
  # Darwin and the BSDs.
  module Sys
    {% if flag?(:linux) %}
      O_NOCTTY   = 0o400
      TIOCGWINSZ = LibC::ULong.new(0x5413)
      TIOCSWINSZ = LibC::ULong.new(0x5414)
      TIOCSCTTY  = LibC::ULong.new(0x540E)
      # glibc and musl forward O_CLOEXEC to open(2), closing the fork race.
      OPENPT_FLAGS = LibC::O_RDWR | O_NOCTTY | LibC::O_CLOEXEC
    {% elsif flag?(:darwin) || flag?(:bsd) %}
      O_NOCTTY   = {{ flag?(:darwin) ? 0x20000 : 0x8000 }}
      TIOCGWINSZ = LibC::ULong.new(0x40087468)
      TIOCSWINSZ = LibC::ULong.new(0x80087467)
      TIOCSCTTY  = LibC::ULong.new(0x20007461)
      # Darwin rejects O_CLOEXEC here; the caller sets FD_CLOEXEC afterwards.
      OPENPT_FLAGS = LibC::O_RDWR | O_NOCTTY
    {% else %}
      {% raise "xpty: unsupported Unix target" %}
    {% end %}

    # Returns the `{width, height}` of the terminal behind *fd*.
    def self.winsize(fd : LibC::Int) : {Int32, Int32}
      ws = LibXpty::Winsize.new
      if LibXpty.ioctl(fd, TIOCGWINSZ, pointerof(ws)) == -1
        raise IO::Error.from_errno("ioctl TIOCGWINSZ")
      end
      {ws.ws_col.to_i32, ws.ws_row.to_i32}
    end
  end
end
