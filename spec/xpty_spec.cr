require "spec"
require "../src/xpty"

lib LibSpecXpty
  fun getsid(pid : LibC::PidT) : LibC::PidT
  fun alarm(seconds : LibC::UInt) : LibC::UInt
end

# Waits for *process* while a fiber drains *pty*: on macOS a session leader
# cannot finish exiting until its output, down to a trailing newline, has been
# read. The fiber ends when the PTY is closed.
private def wait_draining(pty : Xpty::Pty, process : Process) : Process::Status
  spawn { pty.each_output { } }
  process.wait
end

# Kills the suite with SIGALRM when an example hangs, so CI fails instead of
# running into its job timeout. XPTY_SPEC_TRACE=1 names each example on
# STDERR first, because STDOUT is buffered when piped.
Spec.around_each do |example|
  STDERR.puts "> #{example.example.description}" if ENV["XPTY_SPEC_TRACE"]?
  LibSpecXpty.alarm(30)
  example.run
ensure
  LibSpecXpty.alarm(0)
end

# Returns the session ID of *process*, which must still be running.
private def session_of(process : Process) : Int64
  LibSpecXpty.getsid(process.pid.to_i32).to_i64
end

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

# An output that fails like a full disk: takes the child's process ID from the
# first line written to it, calls the block with the ID, then raises.
private class FullDisk < IO
  getter pid = 0_i64

  def initialize(&@on_pid : Int64 ->)
    @line = IO::Memory.new
  end

  def read(slice : Bytes) : Int32
    raise IO::Error.new("write only")
  end

  def write(slice : Bytes) : Nil
    @line.write(slice)
    return unless @line.to_s.ends_with?('\n')
    @pid = @line.to_s.to_i64
    @on_pid.call(@pid)
    raise IO::Error.new("disk full")
  end
end

# An output slower than a command that never stops writing, so that every read
# finds output waiting. Fails after 100 writes, at least a second.
private class SlowOutput < IO
  @writes = 0

  def read(slice : Bytes) : Int32
    raise IO::Error.new("write only")
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("still writing") if (@writes += 1) > 100
    sleep 10.milliseconds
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

describe "Xpty.capture" do
  it "returns the output and exit status" do
    output, status = Xpty.capture("sh", ["-c", "echo hello; exit 3"])
    output.should eq("hello\r\n")
    status.exit_code.should eq(3)
  end

  it "runs the command on a terminal of the given size" do
    output, status = Xpty.capture("sh", ["-c", "test -t 0 && test -t 1 && stty size"], width: 100, height: 30)
    output.should eq("30 100\r\n")
    status.success?.should be_true
  end

  it "defaults to 80 by 24" do
    Xpty.capture("stty", ["size"])[0].should eq("24 80\r\n")
  end

  it "passes env and chdir" do
    output, _ = Xpty.capture("sh", ["-c", "echo $XPTY_VAR; pwd"], env: {"XPTY_VAR" => "set"}, chdir: "/")
    output.should eq("set\r\n/\r\n")
  end

  it "keeps all output of a command that exits right after writing" do
    output, status = Xpty.capture("seq", ["1", "20000"])
    status.success?.should be_true
    lines = output.split("\r\n", remove_empty: true)
    lines.size.should eq(20000)
    lines.last.should eq("20000")
  end

  it "keeps what a command writes to the terminal after closing its standard streams" do
    output, status = Xpty.capture("sh", ["-c", "exec </dev/null >/dev/null 2>&1; sleep 0.2; seq 1 20000 >/dev/tty"])
    status.success?.should be_true
    lines = output.split("\r\n", remove_empty: true)
    lines.size.should eq(20000)
    lines.last.should eq("20000")
  end

  it "raises when the command does not exist" do
    expect_raises(File::NotFoundError) { Xpty.capture("xpty-no-such-command") }
  end

  it "raises when a command that waits for input runs out of time" do
    expect_raises(IO::TimeoutError) { Xpty.capture("cat", timeout: 200.milliseconds) }
  end

  it "returns the output of a command that exits in time" do
    output, status = Xpty.capture("sh", ["-c", "echo a; sleep 0.1; echo b"], timeout: 20.seconds)
    output.should eq("a\r\nb\r\n")
    status.success?.should be_true
  end
end

describe "Xpty.run" do
  it "streams output to an IO and returns the exit status" do
    io = IO::Memory.new
    Xpty.run("printf", ["a\nb\n"], output: io).success?.should be_true
    io.to_s.should eq("a\r\nb\r\n")
  end

  it "terminates the command when the output fails" do
    output = FullDisk.new { }
    expect_raises(IO::Error, "disk full") do
      # Closing the PTY hangs up the child, which this one ignores.
      Xpty.run("sh", ["-c", "trap '' HUP; echo $$; exec sleep 30"], output: output)
    end
    eventually { !Process.exists?(output.pid) }
  end

  it "raises the output's error when the command has already exited" do
    output = FullDisk.new { |pid| eventually { !Process.exists?(pid) } }
    expect_raises(IO::Error, "disk full") do
      Xpty.run("sh", ["-c", "echo $$"], output: output)
    end
  end

  it "terminates the command when the time runs out" do
    output = IO::Memory.new
    expect_raises(IO::TimeoutError) do
      Xpty.run("sh", ["-c", "trap '' HUP; echo $$; exec sleep 30"], output: output, timeout: 1.second)
    end
    pid = output.to_s.to_i64
    eventually { !Process.exists?(pid) }
  end

  it "stops a command that never stops writing when the time runs out" do
    expect_raises(IO::TimeoutError) do
      Xpty.run("yes", output: SlowOutput.new, timeout: 200.milliseconds)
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
    wait_draining(pty, process).success?.should be_true
  ensure
    pty.try &.close
  end

  it "makes the child a session leader" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sleep", ["30"])
    session_of(process).should eq(process.pid)
    pty.foreground_process_group.should eq(process.pid)
    process.terminate
    wait_draining(pty, process)
  ensure
    pty.try &.close
  end

  it "reports the child's size from the PTY" do
    pty = Xpty::UnixPty.new(91, 37)
    process = pty.spawn("stty", ["size"])
    read_until(pty, "91").should contain("37 91")
    wait_draining(pty, process)
  ensure
    pty.try &.close
  end

  it "passes input to the child" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", "read line && echo \"GOT:$line\""])
    pty.puts "ping"
    read_until(pty, "GOT:ping").should contain("GOT:ping")
    wait_draining(pty, process)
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
    wait_draining(pty, process)
  ensure
    pty.try &.close
  end

  it "skips session setup when input is not the slave" do
    pty = Xpty::UnixPty.new
    File.open(File::NULL) do |null|
      process = pty.spawn("sleep", ["30"], input: null)
      session_of(process).should_not eq(process.pid)
      expect_raises(IO::Error) { pty.foreground_process_group }
      process.terminate
      wait_draining(pty, process)
    end
  ensure
    pty.try &.close
  end

  it "reads to end of file once the slave is closed and the child exits" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("echo", ["done"])
    pty.close_slave
    read_until(pty, "\0never").should contain("done")
    wait_draining(pty, process)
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
    wait_draining(pty, process).success?.should be_true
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
    wait_draining(pty, process).success?.should be_true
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

  it "refuses to spawn on the slave once a session closed it" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("echo", ["x"])
    pty.close_slave
    expect_raises(IO::Error, "Closed PTY slave") { pty.spawn("true") }
    read_until(pty, "x")
    wait_draining(pty, process)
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

  it "has no foreground process group before a child takes the PTY" do
    pty = Xpty::UnixPty.new
    expect_raises(IO::Error) { pty.foreground_process_group }
    expect_raises(IO::Error) { pty.signal_foreground(Signal::INT) }
  ensure
    pty.try &.close
  end

  it "signals the foreground job, not just the shell" do
    pty = Xpty::UnixPty.new
    # Signalling only the shell would leave cat running. Shells defer
    # signals that arrive between commands, so wait until cat itself echoes
    # a line (after the terminal's own echo) before signalling.
    process = pty.spawn("sh", ["-c", %(trap 'echo TRAPPED' INT; cat; echo AFTER)])
    pty.puts "ping"
    read_until(pty, "ping\r\nping")
    pty.signal_foreground(Signal::INT)
    read_until(pty, "AFTER").should contain("TRAPPED")
    wait_draining(pty, process).success?.should be_true
  ensure
    pty.try &.close
  end

  it "interrupts the child like Ctrl+C" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("cat")
    pty.signal_foreground(Signal::INT)
    wait_draining(pty, process).exit_reason.interrupted?.should be_true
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

# Polls *block* until it returns true, failing after *timeout*.
private def eventually(timeout = 2.seconds, &block : -> Bool) : Nil
  deadline = Time.instant + timeout
  until block.call
    fail "condition not met within #{timeout}" if Time.instant > deadline
    sleep 10.milliseconds
  end
end

describe "Xpty::Pty#each_output" do
  it "yields output until end of file" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("sh", ["-c", "printf one; printf two"])
    pty.close_slave
    out = IO::Memory.new
    chunks = 0
    pty.each_output(4) do |chunk|
      chunk.size.should be <= 4
      chunks += 1
      out.write(chunk)
    end
    process.wait
    out.to_s.should eq("onetwo")
    chunks.should be >= 2
  ensure
    pty.try &.close
  end

  it "returns when another fiber closes the PTY" do
    pty = Xpty::UnixPty.new
    done = Channel(Nil).new
    spawn do
      pty.each_output { }
      done.send(nil)
    end
    Fiber.yield
    pty.close
    select
    when done.receive
    when timeout(2.seconds)
      fail "each_output did not return after close"
    end
  end

  it "propagates errors raised by the block" do
    pty = Xpty::UnixPty.new
    process = pty.spawn("echo", ["x"])
    expect_raises(IO::Error, "from block") do
      pty.each_output { raise IO::Error.new("from block") }
    end
    wait_draining(pty, process)
  ensure
    pty.try &.close
  end
end

describe "Xpty::Pty#follow_size" do
  it "copies the source size now and on SIGWINCH" do
    host = Xpty::UnixPty.new(100, 40)
    pty = Xpty::UnixPty.new(80, 24)
    pty.follow_size(host.slave)
    pty.size.should eq({100, 40})

    host.resize(120, 50)
    Process.signal(Signal::WINCH, Process.pid)
    eventually { pty.size == {120, 50} }
  ensure
    pty.try &.close
    host.try &.close
  end

  it "fans one signal out to every following PTY" do
    host = Xpty::UnixPty.new(90, 30)
    a = Xpty::UnixPty.new
    b = Xpty::UnixPty.new
    a.follow_size(host.master)
    b.follow_size(host.slave)
    host.resize(70, 20)
    Process.signal(Signal::WINCH, Process.pid)
    eventually { a.size == {70, 20} && b.size == {70, 20} }
  ensure
    a.try &.close
    b.try &.close
    host.try &.close
  end

  it "stops after unfollow_size" do
    host = Xpty::UnixPty.new(100, 40)
    pty = Xpty::UnixPty.new(80, 24)
    pty.follow_size(host.slave)
    pty.unfollow_size
    pty.unfollow_size
    host.resize(120, 50)
    Process.signal(Signal::WINCH, Process.pid)
    sleep 50.milliseconds
    pty.size.should eq({100, 40})
  ensure
    pty.try &.close
    host.try &.close
  end

  it "raises when the source is not a terminal" do
    pty = Xpty::UnixPty.new
    File.open(File::NULL) do |null|
      expect_raises(IO::Error) { pty.follow_size(null) }
    end
  ensure
    pty.try &.close
  end
end
