require "spec"
require "../src/xpty"

# Reads from *pty* in a fiber until *marker* shows up or the PTY ends, and
# fails after *timeout* (which also proves reads don't block the scheduler).
private def read_until(pty : IO, marker : String, timeout = 5.seconds) : String
  done = Channel(String).new(1)
  spawn do
    buf = IO::Memory.new
    chunk = Bytes.new(256)
    until buf.to_s.includes?(marker)
      n = pty.read(chunk)
      break if n == 0
      buf.write(chunk[0, n])
    end
    done.send(buf.to_s)
  rescue IO::Error
    done.send("")
  end

  select
  when out = done.receive
    out
  when timeout(timeout)
    fail "timed out waiting for #{marker.inspect}"
  end
end

describe Xpty do
  describe ".open" do
    it "returns a UnixPty with the requested size" do
      Xpty.open(80, 24) do |pty|
        pty.should be_a(Xpty::UnixPty)
        pty.size.should eq({80, 24})
      end
    end

    it "closes the PTY after the block" do
      pty = Xpty.open { |p| p }
      pty.closed?.should be_true
    end
  end
end

describe Xpty::UnixPty do
  it "resizes" do
    pty = Xpty::UnixPty.new(80, 24)
    pty.resize(132, 43)
    pty.size.should eq({132, 43})
    pty.set_winsize(100, 30, 800, 600)
    pty.size.should eq({100, 30})
  ensure
    pty.try &.close
  end

  it "names both sides" do
    pty = Xpty::UnixPty.new
    pty.name.should eq("/dev/ptmx")
    pty.slave_name.should start_with("/dev/")
    pty.tty?.should be_true
  ensure
    pty.try &.close
  end

  it "gives the child a controlling terminal" do
    pty = Xpty::UnixPty.new(80, 24)
    # Opening /dev/tty only works with a controlling terminal.
    process = pty.spawn("sh", ["-c", "exec 3</dev/tty && echo CTTY-OK || echo CTTY-FAIL"])
    read_until(pty, "CTTY-").should contain("CTTY-OK")
    process.wait.success?.should be_true
  ensure
    pty.try &.close
  end

  it "makes the child a session leader" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", %(echo "SID=$(ps -o sid= -p $$ | tr -d ' ') PID=$$")])
    out = read_until(pty, "\n")
    process.wait
    out.should match(/SID=(\d+) PID=\1/)
  ensure
    pty.try &.close
  end

  it "reports the child's size from the PTY" do
    pty = Xpty::UnixPty.new(91, 37)
    process = pty.spawn("stty", ["size"])
    read_until(pty, "91").should contain("37 91")
    process.wait
  ensure
    pty.try &.close
  end

  it "passes input to the child" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", "read line && echo \"GOT:$line\""])
    pty.puts "ping"
    read_until(pty, "GOT:ping").should contain("GOT:ping")
    process.wait
  ensure
    pty.try &.close
  end

  it "returns the child's exit status" do
    pty = Xpty::UnixPty.new
    status = pty.spawn("sh", ["-c", "exit 3"]).wait
    status.exit_code.should eq(3)
  ensure
    pty.try &.close
  end

  it "passes env and chdir" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", "echo \"$XPTY_VAR:$(pwd)\""], env: {"XPTY_VAR" => "v"}, chdir: "/")
    read_until(pty, "v:/").should contain("v:/")
    process.wait
  ensure
    pty.try &.close
  end

  it "skips session setup when input is not the slave" do
    pty = Xpty::UnixPty.new
    File.open(File::NULL) do |null|
      process = pty.spawn("sh", ["-c", %(echo "SID=$(ps -o sid= -p $$ | tr -d ' ') PID=$$")], input: null)
      out = read_until(pty, "\n")
      process.wait
      out.should_not match(/SID=(\d+) PID=\1/)
    end
  ensure
    pty.try &.close
  end

  it "reads to end of file once the slave is closed and the child exits" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("echo", ["done"])
    pty.close_slave
    process.wait
    read_until(pty, "\0never").should contain("done")
  ensure
    pty.try &.close
  end

  it "raises when the command does not exist" do
    pty = Xpty::UnixPty.new
    expect_raises(File::NotFoundError) do
      pty.spawn("xpty-no-such-command")
    end
  ensure
    pty.try &.close
  end

  it "pipes output to the caller with Process::Redirect::Pipe" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", "echo out; echo err >&2"], output: Process::Redirect::Pipe)
    process.output.gets_to_end.should eq("out\n")
    read_until(pty, "err").should contain("err")
    process.wait.success?.should be_true
  ensure
    pty.try &.close
  end

  it "copies output into an arbitrary IO" do
    pty = Xpty::UnixPty.new
    buf = IO::Memory.new
    pty.spawn("echo", ["into-memory"], output: buf).wait
    buf.to_s.should eq("into-memory\n")
  ensure
    pty.try &.close
  end

  it "feeds input from an arbitrary IO without a controlling terminal" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", "read line && echo \"GOT:$line\""], input: IO::Memory.new("fed\n"))
    read_until(pty, "GOT:fed").should contain("GOT:fed")
    process.wait.success?.should be_true
  ensure
    pty.try &.close
  end

  it "refuses to spawn on a closed slave" do
    pty = Xpty::UnixPty.new
    pty.close_slave
    expect_raises(IO::Error, "Closed PTY slave") { pty.spawn("true") }
    expect_raises(IO::Error, "Closed PTY slave") { pty.spawn("true", input: Process::Redirect::Close, output: pty.slave) }
  ensure
    pty.try &.close
  end

  it "spawns without the slave after it is closed" do
    pty = Xpty::UnixPty.new
    pty.close_slave
    status = pty.spawn("true", input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close).wait
    status.success?.should be_true
  ensure
    pty.try &.close
  end

  it "closes both sides" do
    pty = Xpty::UnixPty.new
    pty.close
    pty.master.closed?.should be_true
    pty.slave.closed?.should be_true
    pty.close
  end
end
