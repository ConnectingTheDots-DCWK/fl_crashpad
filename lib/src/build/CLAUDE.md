# The artifact cache and the build hook

How an app's build gets the native half without compiling it: the hook, the
cache and the lock's three readers, in `lib/src/build/` (with `hook/`,
`cmake/` and `macos/Scripts/`). Root: `../../../CLAUDE.md`.

See also:
- `../../../native/CLAUDE.md` (mandatory before changing the lock): what the
  lock is and how a native release fills it

## The decisions, and why

**A hook cannot ship an executable**, so the handler travels through
package-owned platform files and the library through the hook (see
`handler_location.dart` for where each lands). This was checked in
flutter_tools 3.41.9:
- **macOS:** every code asset goes through `otool -D … .single` and
  `install_name_tool -id`, which throws for an `MH_EXECUTE`.
- **Linux:** the runner's `install(DIRECTORY native_assets)` makes files 0644.
- **Windows:** the only platform where it would have worked.

**Flutter only, by pub's rules rather than ours** (2026-10-11). The code is
pure Dart, and a Dart app could use it — proved from a standalone Dart SDK
with the constraint removed, a handler-copying `bundle` command and a
cache fallback under `dart run` (`51d9f61`, reverted). But pub refuses to
publish a package with `flutter: plugin: platforms:` and no Flutter
constraint, and a standalone SDK refuses any package with one, so one
package cannot be both. The user chose Flutter only for now. If Dart users
are ever worth it, the way is a split: a pure-Dart core package (API,
sanitiser, hook, prefetch, `bundle`) and `fl_crashpad` as the thin plugin
re-exporting it, as sqlite3 and sqlite3_flutter_libs do. **`pana` does not
run that check — `dart pub publish --dry-run` does, and its whole output is
read before a cut.**

**One artifact cache, three readers.** The layout and resolution order are
written three times, and all three change together:
- `lib/src/build/native_artifacts.dart` (the hook and `prefetch`). This one is
  the reference.
- `cmake/fetch_artifact.cmake` (Linux and Windows).
- `macos/Scripts/embed_handler.sh` (the pod).

**How the three coordinate:**
- **Location:** the cache root derives from `HOME`/`USERPROFILE` only, because
  hooks_runner filters every other variable. For the same reason the hook's
  override is a user-define, while CMake and the pod read an env var.
- **Downloads:** each writes into a private staging directory beside the
  destination, `rename`s it into place, and stamps it `.complete`. Parallel
  builds race, and a loser keeps the winner's copy.
- **The lock:** CMake and the pod cannot parse JSON, so `tool/update_lock.dart`
  writes `.cmake` and `.txt` copies of it. `artifacts_test.dart` fails if the
  three disagree.
- **Ordering:** CMake fetches at *build* time in an `ALL` custom target, and
  the pod fetches in its own script phase. Neither waits for the hook, because
  nothing orders them.

**The lock and the cache grew, not changed.** Four targets were added (`android-x64`,
`android-arm64`, `ios-arm64`, `ios-simulator` universal). A mobile archive
holds `lib/` only. The cache root now comes from the *host* OS

## Traps already paid for

- **Never `dart run` a child of the test runner in this package.** `dart run`
  re-runs the hook, which rewrites `.dart_tool/lib/libfl_crashpad_native.so`
  in place while the runner has it mapped. A page not yet written is then read
  back without its relocations, and the *runner* segfaults, calling
  `0xe3c6`-style addresses. The crasher is its own package (`test/crasher/`),
  built once with `dart build cli` into a bundle with its own copy.
- **A hook's dependency must not be dated by the build that runs it.** The
  hooks runner reruns a hook — and prints "File modified during build. Build
  must be rerun." — when a dependency is newer than the build's start. The
  hook depended on the `.complete` stamp and the library, both written by the
  download it had just done, so every first build ran it twice. Unpacked
  files now keep the archive's dates, as tar's do (`artifacts_test`, proved
  red), and the stamp is a dependency only when nothing was found.
- **archive 4's `extractArchiveToDisk` is async.** Un-awaited, it unpacked one
  file and reported success. `unawaited_futures` is on for that reason.
- **Don't depend on `meta` above Flutter's pin** (1.17.0): every Flutter
  consumer's resolution fails. The package does not use it.
- **A `.pubignore` pattern is anchored or it matches at any depth.** 1.0.0
  went to pub.dev without `lib/src/build/native_artifacts.dart`, because the
  `.pubignore` said `build/` where the `.gitignore` said `/build/`: every
  consumer's build hook failed, pub.dev scored the package 0/50 for analysis
  and 0/20 for platforms, and `pub publish --dry-run` said 0 warnings — it
  does not resolve imports. `test/pubignore_test.dart` asks git, with the
  `.pubignore` as the only ignore file, whether any tracked file under
  `lib/`, `hook/` or `bin/` would be left out.

## Not yet verified

`native-v0.1.0` (2026-09-29, `b473820`) is the first native release: the
whole matrix green in one tagged run — the native build and `dart test` (real
crashes, sanitised, uploaded to a local server) on linux-x64, linux-arm64,
windows-x64, windows-arm64 and macos-universal; the example's headless crash
on Linux and Windows x64; the macOS app built and `codesign --verify`'d; the
iOS builds; the Android e2e on an emulator — and the release job, whose
digests were recomputed from the downloaded archives before the draft was
published.

From the live release, into an empty cache: `prefetch
--all-targets` on Linux, the whole `dart test` against the downloaded
linux-x64 library, and `cmake/fetch_artifact.cmake` for the handler.

Still unproved:

- **iOS at run time**: the in-process start, `ProcessIntermediateDumps` and
  the upload. CI builds the library and the example but runs nothing; an
  end-to-end check like `tool/android_e2e.dart` is still to be written, on a
  Mac. The example takes `--crash=` only through Android's intent so far.
- A Developer ID–signed macOS app. (Windows fast-fail through WER has a
  test on the Windows runners since 2026-09-30.)
- android-arm64 on hardware (x86_64 on an emulator is verified end to end).
- The download path on macOS (the pod's `embed_handler.sh`) and on Windows
  against the live release; the Linux hook, `prefetch` and CMake are proved.
