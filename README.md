# xpty

Pseudo-terminals (PTYs) for Crystal. A port of
[charmbracelet/x/xpty](https://github.com/charmbracelet/x/tree/main/xpty).

## Installation

```yaml
dependencies:
  xpty:
    github: shpeckman/xpty
```

## Usage

```crystal
require "xpty"

Xpty.open(80, 24) do |pty|
  process = pty.spawn("sh", ["-c", "stty size"])
  process.wait
  pty.gets # => "24 80"
  pty.resize(120, 40)
  pty.size # => {120, 40}
end
```

`Pty#spawn` connects the child's standard streams to the PTY and makes the
child a session leader with the PTY as its controlling terminal, so job control
and Ctrl+C work. It returns a regular `Process`; use `Process#wait`.

The slave side stays open until the PTY is closed, so reads block after the
child exits. Close `UnixPty#slave` after spawning to read to end of file.

## Differences from the Go package

- Errors are raised, not returned.
- `Start(*exec.Cmd)` is `spawn(command, args, env:, clear_env:, shell:, chdir:, input:, output:, error:)`.
- `WaitProcess` is `Process#wait`.
- `Control(fn)` is gone; use `UnixPty#fd`.
- ConPTY (Windows) is not implemented; `Xpty.open` raises `Xpty::UnsupportedError` there.

`spawn` extends Crystal's internal process spawning (`Crystal::System::Process`)
to set up the session between `fork` and `exec`, so it is tied to Crystal
`>= 1.23`.

## License

MIT
