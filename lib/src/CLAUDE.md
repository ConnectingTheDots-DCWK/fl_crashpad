# Sanitising, consent and starting

What `start` checks, and how every report is sanitised and handed out, in
`lib/src/`. Root: `../../CLAUDE.md`.

See also:
- `ffi/CLAUDE.md` (mandatory when touching `uploader.dart` or
  `wer_registration.dart`): the mobile upload and the Windows fast-fail paths
- `build/CLAUDE.md` (optional): where the library and handler come from

## Starting

**The handler is checked before `start` trusts it**:
- it exists, and is executable;
- its `crashpad_handler.rev` matches `fl_crashpad_crashpad_revision()`, where
  there is one — not on macOS (see `../../tool/CLAUDE.md`), where the handler and the library
  are two files of one universal artifact and it is taken on trust;
- on Linux, `--version` runs within five seconds.

Crashpad's Linux `StartHandler` double-forks and cannot tell a failed exec
from a running handler.

**Static Dart API**, because there is one Crashpad per process and no `stop`.
`start` is synchronous on purpose: a start that returned is a covered process.

## Sanitising: the rules, and when they run

**Every report is sanitised before anything can read or send it**, and that is
a feature of the package, not an option an app has to remember. The user asked
for it on 2026-09-29, with the rules copied from ripple_telemetry.

**The rules are ripple_telemetry's `Redactor`, copied rule for rule and in the
same order** (`lib/src/sanitizer.dart`). `test/fixtures/redaction.json` is its
fixture **copied verbatim**, so a diff against
`ripple_effect:packages/ripple_telemetry/test/fixtures/redaction.json` must stay empty. When
that fixture changes, copy it again and make `sanitizer_test.dart` pass. The
one deliberate difference is a token: a project root there is a sensitive root
here, and a general-purpose package says `<private>`. Three rules are added,
each for something a log line never carries:
- **Secret-named environment variables.** `\b` cannot find `TOKEN` inside
  `GITHUB_TOKEN`, so the log rules miss every conventional name.
- **Literal `secrets`** an app names.
- **`sensitiveRoots`**, the project-root equivalent.

**The one rule that removes less than the log redactor's:** an email whose
domain is a version and `.so` — `android.hardware.drm@1.4.so` — is kept. The
first Android report had every HIDL library in its module list masked as
`<email>***`, and the module names are what symbols are found by. Pinned in
`sanitizer_test.dart`, proved able to fail; `rulesVersion` went to 2.

Swapping the email and username rules turns `ada@example.com` into
`<user>@example.com`; the fixture catches it, and was proved to.

**One implementation, two outputs.** `_Tracked` replays the redactor
faithfully, one rule after another, with each rule seeing what the previous
ones left. It also remembers which *original* characters each replacement
covered, using the prefix and suffix the replacement kept: `Bearer ` in front,
the basename behind. That gives:
- **`sanitizeText`**: the log redactor's exact string, used for text
  attachments.
- **`sanitizeBytes`**: every masked span overwritten in place with
  `<kind>***` of the *same length*. It works over UTF-8 runs and over UTF-16LE
  runs at both alignments, skipping mostly-CJK "runs" (UTF-8 misread two bytes
  at a time). Nothing moves, so the minidump still parses — checked on real
  dumps, where the crashing function is still found.

**In place, never via a temporary file and a rename.** macOS keeps a report's
metadata in extended attributes on the `.dmp` itself, and a rename would drop
them. `FileMode.append` opens for reading and writing without truncating;
only changed ranges are written.

**Why consent moved out of Crashpad** (`lib/src/report_store.dart`, which
carries the full argument):
- **The handler uploads from its own process right after the crash**, before
  any Dart can run.
- **So Crashpad's "uploads enabled" setting stays off while sanitising is
  on**, and the handler parks every report as skipped.
- **The package's consent lives in `<db>/fl_crashpad/settings.json`.** A
  marker per report, `<db>/fl_crashpad/reports/<id>.json`, records the rules
  version and the decision.
- **The next `start` sanitises before launching the handler**, within a 500 ms
  budget with the backlog finished on an isolate, then calls `RequestUpload`.
- **`RequestUpload` moves a skipped report back to pending as explicitly
  requested** (generic, macOS and Windows databases all do). An explicit
  upload bypasses both the setting and the rate limit.
- **The new handler's first pass sends it**, because its upload thread starts
  with an immediate pass. Anything requested later through Crashpad alone
  would wait for the next 15-minute pass, so `requestUpload` in a process
  `start`ed with an endpoint sends the report from Dart (`uploadNow`, the
  mobile uploader's `_post`). It sends while the report is still *completed*,
  which the handler never touches, and only then `RequestUpload`s it to
  record the outcome, so a handler pass cannot take it mid-send and send it
  twice. A report already pending is the handler's and is left to it.
  `crash_test`'s `requestUpload sends at once` was red without it.
- **A refused upload is asked for again by the next start**, up to five
  attempts (`uploadAttemptLimit`, the shim's `kAttempts`). Crashpad's desktop
  handler gives up after one and files the report completed, unsent — it
  retries only on iOS — and the README promised five everywhere. Only while
  somebody still wants it: decision `asked` (the app named it in
  `requestUpload`) always, `requested` (a start, under consent) only while
  consent stands. `uploader_test` pins both halves and the retry, each proved
  red; `crash_test` proves it against a real handler and a server that
  refuses once.
- **The upload's form fields are read back out of the minidump**
  (`BreakpadHTTPFormParametersFromMinidump`), so they are sanitised too.

**Proved end to end, and proved able to fail.** In `crash_test.dart`:
- Every crash test first requires the **raw** dump to hold `$HOME` and the
  planted email, then requires `reports()` to hand back neither.
- The upload test runs a local HTTP server. With consent on, a crash sends
  nothing from the dying process. The next start sends it, and what the server
  receives holds neither.
- With `disableSanitization: true` in the crasher, all five go red, the upload test with
  "sent from the crashed process".

**Measured**: a 16.8 MB dump (a thread stack overflow) takes 200–500 ms and
masks about 1,100 bytes. After it, no copy of the home directory or the account
name is left anywhere in the file. Typical dumps are 100–400 KB and take
milliseconds.

**What it cannot do**: know what a stack held of the user's *documents*. The
README says so. It errs towards taking too much: `PWD=` loses its value,
because `pwd` also means password in the copied rules, and a four-part version
string reads as an IP.

## Traps already paid for

- **A report being uploaded is missing from Crashpad's listing.** The
  generic database (Linux, Android) skips a report whose `<id>.lock` it cannot
  take, and a handler holds it for the whole upload. `_forgetVanished` once
  took the listing for the truth and deleted the marker, so the next
  `reports()` sanitised the report again under the handler and lost its
  decision. A marker is forgotten only when the `.dmp` is gone from disk;
  `uploader_test` fakes the lock and was proved red without it.
