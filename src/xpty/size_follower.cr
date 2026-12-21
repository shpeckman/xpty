{% skip_file unless flag?(:unix) %}

require "./lib_xpty"
require "./pty"

module Xpty
  # :nodoc:
  #
  # Process-wide `Signal::WINCH` fan-out: a signal has a single handler, so
  # every PTY that follows a terminal size shares this one. Entries hold the
  # PTY strongly until `Pty#unfollow_size` or `IO#close`.
  module SizeFollower
    @@lock = Mutex.new
    @@sources = {} of Pty => IO::FileDescriptor

    def self.add(pty : Pty, source : IO::FileDescriptor) : Nil
      # Sync first so a non-terminal source raises before registering.
      sync(pty, source)
      @@lock.synchronize do
        Signal::WINCH.trap { resize_all } if @@sources.empty?
        @@sources[pty] = source
      end
    end

    def self.remove(pty : Pty) : Nil
      @@lock.synchronize do
        if @@sources.delete(pty) && @@sources.empty?
          Signal::WINCH.reset
        end
      end
    end

    private def self.resize_all : Nil
      entries = @@lock.synchronize { @@sources.to_a }
      entries.each do |pty, source|
        sync(pty, source)
      rescue IO::Error
        # Source or PTY went away; stop following instead of failing every signal.
        remove(pty)
      end
    end

    private def self.sync(pty : Pty, source : IO::FileDescriptor) : Nil
      width, height = Sys.winsize(source.fd)
      pty.resize(width, height)
    end
  end
end
