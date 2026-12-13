# The native half

The C++ shim over Crashpad, its C ABI and its releases, in `native/`. Root:
`../CLAUDE.md`.

See also:
- `../tool/CLAUDE.md` (mandatory before building): how the build makes it,
  and the per-platform flags
- `../lib/src/ffi/CLAUDE.md` (optional): the Dart side of the mobile and
  Windows paths

## The decisions, and why

**Why not crashpad-rs and flutter_rust_bridge**, which was the starting idea
(checked 2026-09-28):
- **crashpad-rs is abandoned.**
  - Its last release was 0.2.7 on 2025-08-28; it has 2 stars and about 50
    unmerged weekly bot PRs.
  - It pins Crashpad `811b0429`.
  - Its C++ wrapper sets annotations only at start. It has no runtime
    annotations, no attachments and no database or consent API.
  - Its prebuilts lack macOS x64 and arm64 Linux/Windows, whatever its
    README says.
  - Its handler bundler copies into cargo's `target/`, which is no use to a
    Flutter bundle.
- **FRB would make every consumer install rustup** and pin our exact
  `flutter_rust_bridge` version.
- The user chose instead: a C++ shim over upstream Crashpad, a C ABI
  (`native/include/fl_crashpad.h`), and `dart:ffi` `@Native` through a build
  hook.
- An in-process Rust engine is covered all the same. Crashpad's handlers are
  process-wide.

**Errors come back from the call that failed** — a status code, plus a
malloc'd message freed with `fl_crashpad_free`. There is no thread-local
`last_error`.

## Mobile: the decisions, and why

Added 2026-09-29, from reading Crashpad's Android and iOS paths at the pinned
revision before planning. The user approved the one real decision — **mobile
reports are uploaded by Dart** — with the plan.

**Neither mobile platform has a handler executable, so both travel entirely
as code assets** — no `android/`, no Gradle, no Kotlin, no pod. flutter_tools
3.41.9 copies an Android code asset into `jniLibs/lib/<abi>/` under its own
file name and does nothing else to it
(`package:flutter_tools/src/isolated/native_assets/android/native_assets.dart`).
iOS code assets become frameworks, which is fine for a dylib.

**Android: the library is the handler.**
- Upstream's answer to W^X and to libraries that stay inside the APK is
  `StartHandlerWithLinkerAtCrash` (Android 10+). At a crash,
  `/system/bin/linker64` runs `libcrashpad_handler_trampoline.so` (a PIE
  named `.so`), which `dlopen`s a library exporting `CrashpadHandlerMain` and
  calls it.
- That library is **ours**: on Android `fl_crashpad_native` also links
  `//handler` and `crashpad_handler_main`, and `exports/android.map` adds
  `CrashpadHandlerMain`. One library, so the client and the handler cannot
  come from different builds, and there is no `.rev` check to make.
- The shim finds both through `dladdr` on itself — the path is
  `…/base.apk!/lib/x86_64/libfl_crashpad_native.so` when the app keeps its
  libraries in the APK, which is the default — and passes
  `LD_LIBRARY_PATH=<that directory>` so the trampoline finds us by name.
- **At crash, not persistent.** No process idles in the background. A
  persistent handler (`…WithLinkerForClient`) would only have been needed for
  Crashpad's upload thread, which Dart replaces.
- Attachments go in as `--attachment=` arguments: the linker entry points
  drop them.
- **API 29 is checked at `start`** (`FL_CRASHPAD_UNSUPPORTED`); the library
  is built for **API 26**, the lowest Crashpad compiles for
  (`__system_property_read_callback`). Below 26 it does not load, which
  `isAvailable` reports as false.

**No 32-bit Android.** mini_chromium's toolchain sets `tool_prefix` and never
uses it for `target_cpu="arm"`, and GN fails the unused assignment. The fix is
a patch upstream, which this package never makes.

## Traps already paid for

- **bionic's `std::mutex` has a destructor**, so `-Wexit-time-destructors`
  fails the globals that compiled on Linux; they are leaked singletons now.

## Releasing the native half

**Two versions, released separately.** The pubspec's `version` is the Dart
package on pub.dev. `artifacts` in `native/artifacts.lock.json` is the native
half: the compiled library, handler and trampoline for nine targets. They
start equal (0.1.0) and need not stay so.
- **A Dart-only change** — the API, the sanitiser, the uploader, docs — is a
  package release that keeps the lock as it is, and every app keeps
  downloading the same archives.
- **A change to what the native half is** — anything under `native/`, the
  Crashpad pin or its dependencies in the lock, the gn args or flags in
  `tool/build_native.dart` — needs a new `artifacts` version, a native
  release, and then a package release carrying the new lock. An old package
  keeps pointing at its old archives, which is what lets both coexist in the
  cache.
- `FL_CRASHPAD_ABI_VERSION` in `fl_crashpad.h` guards the pairing at run
  time: a library speaking another ABI makes `isAvailable` false and `start`
  throw, rather than being misread. Bump it (and `abiVersion` in
  `lib/src/ffi/bindings.dart`) with any change to the header; a native
  release that leaves the header alone keeps it.

**What the lock is.** The package's whole contract with its binaries: what
they are built from (the Crashpad revision, each dependency, gn and ninja),
the `artifacts` version, `release.baseUrl`, and one sha256 per target. It is
spelled once in JSON and generated as `artifacts.lock.cmake` and
`artifacts.lock.txt` for CMake and the pod by `tool/update_lock.dart`;
`artifacts_test` fails if the three disagree. `baseUrl` says
`native-v{artifacts}`, which `ArtifactLock.releaseBaseUrl` fills in, so the
tag in the URL cannot be left behind by a bump — `artifacts_test` fails a
URL with the tag written out by hand.

**What an app's build does with it.** Nothing is compiled. The hook, CMake
and the pod each look for their target in `artifacts_dir` /
`FL_CRASHPAD_ARTIFACTS_DIR`, then in the per-user cache under
`<artifacts>/<target>/` (complete only with its `.complete` stamp), and
otherwise download `fl_crashpad-native-<artifacts>-<target>.tar.gz` from
`baseUrl`. A download that does not match the lock's digest is unpacked
nowhere, and a target whose digest is still `null` stops the build with the
from-source instructions. `dart run fl_crashpad:prefetch` fills the cache
ahead of time.

**The procedure:**
1. Bump `artifacts` if the native half changed, run
   `dart run tool/update_lock.dart` to regenerate the copies, and land that on
   `main` with a green `native.yml` dispatch.
2. Tag `native-v<artifacts>` and push the tag. `native.yml` builds every
   target, tests each, and drafts a release with the archives, `SHA256SUMS`,
   and the exact `dart run tool/update_lock.dart target=sha …` command. The
   release job refuses a tag whose version isn't the archives' (the lock's
   `artifacts`).
3. **Publish the draft.** A draft's files are private, so until then every
   download the lock makes 404s. It is left a draft so that somebody looks at
   it first, not so that it stays one.
4. Run the command, commit the three lock files, and release the Dart half
   as the root CLAUDE.md says. The digests are recorded by hand, so no digest is trusted that
   nobody looked at.

**Never re-tag or replace an archive** of a published `native-v`: the digest
in every released lock pins those exact bytes, and a changed file fails every
build that has not cached it. A fix is a new `artifacts` version.
