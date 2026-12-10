# Per-platform paths through the native calls

The paths that differ by platform behind the bindings in `lib/src/ffi/`: the
Dart uploader mobile uses, an app's own uploads, iOS in process, Windows
fast-fail and Linux thread stacks. Root: `../../../CLAUDE.md`.

See also:
- `../../../native/CLAUDE.md` (optional): the native half of the mobile
  decisions, and the ABI

## Mobile: the Dart half

**Android's handler cannot upload over https.** Its transport is `socket`,
and BoringSSL is wired up only inside Chromium or Fuchsia
(`//util/net/tls.gni`). Hence the Dart uploader (`lib/src/uploader.dart`):
- **The handler is never given a URL on mobile.** Every report is parked;
  `start` runs `processReports(decide: true)` and then `uploadPending` on the
  backlog isolate. iOS does the same, although NSURLSession could upload, so
  that mobile has one upload path, the one proved here.
- **Byte parity with `CrashReportUploadThread::UploadReport`**, checked
  against the source: fields from `BreakpadHTTPFormParametersFromMinidump`
  through `fl_crashpad_report_upload_fields`, sorted; files in one sorted map
  (the minidump is *among* the attachments, keyed `upload_file_minidump`);
  `EncodeMIMEField` escapes `%` `"` CR LF with lowercase hex on the part name
  only; `---MultipartBoundary-<32>---`; gzip; `product`/`version`/`guid` on
  the URL; a 200 records the body as the remote id.
- **Outcomes go back into Crashpad's database** through
  `fl_crashpad_database_record_upload`: sent (`RecordUploadComplete`),
  failed (released, which records an attempt; skipped after five, Crashpad's
  iOS policy), or skipped — what Crashpad's handler does to a report when
  uploads are off, so `held` reports read the same as on desktop.
- The fields call is in the desktop library too, which is why
  `test/uploader_test.dart` runs under `dart test` against real crashes.

**An app may upload its own way** (`CrashReportDatabase.recordUpload`, added
2026-09-30 for ripple_effect, which sends to object storage through its own
client). It is a record, not a transport: the package still sends nothing an
app did not hand it, and the files it hands over are the sanitised ones.
- **Crashpad records an upload only of a pending report**
  (`GetReportForUploading`), and a held report is completed. So
  `recordOwnUpload` asks for it first (`RequestUpload`, which moves it back),
  then records `SENT` — no new native entry point, and the ABI stays 2.
- **A report already uploaded is refused**, as `reportNotFound`: Crashpad's
  `RequestUpload` refuses one too, but as a database error, which reads as a
  broken disk rather than a second call.
- **The race is documented, not closed.** A desktop handler given a URL can
  send a report between the app reading it and recording it. An app
  uploading its own way gives it none, and the doc comment says so.

**iOS: in process.** `StartCrashpadInProcessHandler(db, "", annotations)`.
The empty URL means no upload thread. `fl_crashpad_process_pending_dumps`
(`ProcessIntermediateDumps`, which blocks) runs first on the backlog isolate,
turning last session's intermediate dump into a report. The 500 ms pre-start
sanitise is skipped on mobile: nothing sends a report unattended.

## Windows and Linux

**Non-main native threads on Linux need `fl_crashpad_initialize_signal_stack_for_thread()`**
to report a stack overflow. This is proved by breaking it: without the call,
`crash_test.dart`'s `stackOverflowOnThread` goes red. The shim is loaded too
late for Crashpad's `pthread_create` wrapper to help.

**Windows fast-fail** goes through `crashpad_wer.dll`, which WER loads only
if the process registered it (`RegisterWerModule`, in the shim) **and** it is
listed under HKCU's `RuntimeExceptionHelperModules`. `start` writes that value
itself (`lib/src/wer_registration.dart`, Dart FFI to advapi32, so no native
change and no ABI bump), every start, before the handler launches:
- **The package, not the installer**, because HKCU needs no elevation and an
  installer step misses a zip, a portable copy, `flutter run` and a moved
  app. It was the installer's until 2026-09-30, and ripple_effect had not
  written it: fast-fail crashes went unreported there.
- **Written, not checked**: one idempotent write, never stale after a move.
- **Never removed** — the package has no uninstall hook. A value naming a DLL
  that is gone is inert. An installer may still add it with
  `uninsdeletevalue` to tidy up, and the README shows how.
- **A refusal is swallowed.** A locked-down profile costs the fast-fail
  crashes, not `start`.
- **The error mode is the other half, and it was found the hard way.** With
  the value written, the Windows runners still produced no report. The
  process's error mode was `0x8003`: the Dart runtime sets
  `SEM_NOGPFAULTERRORBOX`, which means Windows *does not invoke WER at all*,
  and a child inherits it. With it cleared in the crasher, the report
  appeared. So `start` clears it too (`letWerSeeFastFails`). What the bit was
  there for was no crash dialog, so when it was set, `start` also calls
  `WerSetFlags(WER_FAULT_REPORTING_NO_UI)`, and nobody sees a difference.
  A crash Crashpad's filter catches never reaches WER, so this changes
  nothing for them.
- **Proved by `crash_test.dart`** on the Windows runners: the crasher's
  `fastfail` kind calls `RaiseFailFastException` from kernel32 directly, and
  the test expects the HKCU value and a sanitised report. Everywhere else
  it is skipped.
