# The example

The end-to-end check and the demo, in `example/`. Root: `../CLAUDE.md`.

`example/` is the end-to-end check and the demo: start, annotate, crash in
each way `CrashpadTestCrash` names, and open any report — the exception and
the module it happened in, both kinds of annotation, the system, the
attachments and every module. `example/lib/minidump.dart` is the reader behind
that page. It lives in the example rather than the package on purpose: the
package writes and ships reports, and does not claim to read them; if a host
wants a consent screen that shows what would be sent, promoting it is the
obvious next step.

Its offsets are pinned by `example/test/minidump_test.dart`
against a minidump built byte by byte, and were checked against real dumps:
a `segfault` lands in `libfl_crashpad_native.so` at an offset inside
`fl_crashpad_crash_for_testing`, an `abort` in libc's `raise`.

On Linux a minidump's exception *address* is the faulting data address — 0 for
a write through null — so "where" comes from the crashing thread's instruction
pointer in its register context, not from the exception record.

The report page shows where a report is stored through the same sanitiser,
and "Sent as `<id>.dmp`" beside it, because a path on screen next to "what
would be sent" reads as though the path is sent. It never is:
- **The minidump** travels under `<report id>.dmp`.
- **An attachment** travels under its file name alone. The Linux handler
  takes `BaseName()` when it copies one in, and that name is not sanitised,
  so an app should not name attachment files after the user.
- **Paths inside the dump** are masked like everything else.
