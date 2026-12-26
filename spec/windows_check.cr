# CI type-checks this program for Windows. The library only raises
# `Xpty::UnsupportedError` there, but programs that call it must compile.
# Crystal checks only methods that are called, so every entry point is called
# here. `crystal spec` does not run this file.
#
#   crystal build --no-codegen --cross-compile --target x86_64-windows-msvc spec/windows_check.cr
require "../src/xpty"

private def report_unsupported(&) : Nil
  yield
rescue ex : Xpty::UnsupportedError
  puts ex.message
end

report_unsupported { Xpty.open(80, 24).close }
report_unsupported { Xpty.open(80, 24) { |pty| pty.spawn("cmd").wait } }
report_unsupported { Xpty.run("cmd", output: STDOUT) }
report_unsupported { Xpty.capture("cmd") }
report_unsupported { Xpty.capture("cmd", timeout: 1.second) }

# `map` compiles only if the type of its block is known, so these also check
# the types that the block form of `Xpty.open` and the methods of `Pty` have.
report_unsupported { p [1].map { Xpty.open(80, 24) { |pty| pty.size[0] } } }
report_unsupported { p [1].map { Xpty.open(80, 24) { |pty| pty.spawn("cmd").wait } } }

ptys = [] of Xpty::Pty
p ptys.map(&.fd.to_s)
p ptys.map(&.name.size)
p ptys.map(&.size[0])
p ptys.map(&.foreground_process_group.abs)
p ptys.map(&.read(Bytes.new(1)).abs)
p ptys.map(&.spawn("cmd", input: Process::Redirect::Close).wait)
