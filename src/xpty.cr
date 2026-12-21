require "./xpty/pty"
require "./xpty/unix_pty"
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
end
