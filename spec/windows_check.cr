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
