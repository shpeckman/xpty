# xpty

[![CI](https://github.com/shpeckman/xpty/actions/workflows/ci.yml/badge.svg)](https://github.com/shpeckman/xpty/actions/workflows/ci.yml)

Pseudo-terminals (PTYs) for Crystal. A port of
[charmbracelet/x/xpty](https://github.com/charmbracelet/x/tree/main/xpty).

## Installation

```yaml
dependencies:
  xpty:
    github: shpeckman/xpty
```

## Usage

To run a command on a terminal and collect what it prints:

```crystal
require "xpty"

output, status = Xpty.capture("ls", ["--color=auto"])
Xpty.run("make", output: STDOUT) # streams instead, returns the status
Xpty.capture("git", ["log"], timeout: 10.seconds) # raises IO::TimeoutError if a pager starts
```

Both return once the command has exited and no process has its terminal open.

**The command gets no input.** One that reads input or starts a pager, as
`git log` does, never returns unless you pass `timeout:`. Turn pagers off where
you can, for example with `env: {"PAGER" => "cat"}`.

When the time runs out, both raise `IO::TimeoutError`. Then, and if writing to
`output:` raises, the command is sent `Signal::TERM`, but its children are not,
and the error is raised without waiting for the command to exit.

For full control, open a PTY and spawn into it:

```crystal
Xpty.open(80, 24) do |pty|
  process = pty.spawn("sh", ["-c", "stty size"])
  pty.gets # => "24 80"
  process.wait
  pty.resize(120, 40)
  pty.size # => {120, 40}
end
```

`Pty#spawn` connects the child's standard streams to the PTY and makes the
child a session leader with the PTY as its controlling terminal, so job control
and Ctrl+C work. It returns a regular `Process`; use `Process#wait`.

`input:`, `output:` and `error:` default to the PTY and accept anything
`Process.new` does (`Process::Redirect::Pipe`, any `IO`, …). The child only
gets the PTY as controlling terminal when its stdin is the PTY.

The child side stays open until the PTY is closed, so reads block after the
child exits. Call `Pty#close_slave` after spawning to read to end of file,
which comes once no child has the terminal open. A child that closes its
standard streams can cause that before it exits. To keep what it writes to
`/dev/tty` later, call `close_slave` after `Process#wait`, while another fiber
reads.

On macOS, read the child's output before or during `Process#wait`: a session
leader cannot finish exiting until its terminal output has been read. macOS also
revokes the PTY when that child exits, so spawning a second session on the
same PTY raises; open a new PTY per session. macOS discards unread output when
the child side of a PTY closes, so `close_slave` keeps it open until `close`
once a session exists; children spawned without the PTY as stdin can still
lose their last output there.

### Interactive sessions

```crystal
Xpty.open do |pty|
  pty.follow_size(STDIN) # track the host terminal size via SIGWINCH
  process = pty.spawn(ENV.fetch("SHELL", "sh"))
  pty.close_slave
  STDIN.raw do
    spawn { IO.copy(STDIN, pty) }
    pty.each_output { |chunk| STDOUT.write(chunk) }
  end
  process.wait
end
```

`Pty#signal_foreground` sends a signal to the job in the PTY's foreground, the
way a terminal delivers Ctrl+C (`Signal::INT`) or Ctrl+Z (`Signal::TSTP`).
`Process#signal` only reaches the shell, not the job it runs.

`Pty#each_output` yields output chunks until end of file or until another
fiber closes the PTY. `Pty#follow_size` takes over the `Signal::WINCH` handler
while any PTY follows a size; `Pty#unfollow_size` and `IO#close` release it.

## Differences from the Go package

- Errors are raised, not returned.
- `Start(*exec.Cmd)` is `spawn(command, args, env:, clear_env:, shell:, chdir:, input:, output:, error:)`.
- `WaitProcess` is `Process#wait`.
- `Control(fn)` is gone; use `UnixPty#fd`.
- ConPTY (Windows) is not implemented; `Xpty.open` raises `Xpty::UnsupportedError` there.

`spawn` extends Crystal's internal process spawning (`Crystal::System::Process`)
to set up the session between `fork` and `exec`, so it is tied to Crystal
`>= 1.19`.

## License

MIT
