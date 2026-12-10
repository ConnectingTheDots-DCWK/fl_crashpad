# Working on fl_crashpad

Native crash reporting for Flutter apps over Google Crashpad — desktop,
Android and iOS. A standalone package, meant for pub.dev and to be consumed by `ripple_effect` as
a git submodule; it knows nothing about any app, any logger or any backend.

The module files beside the code are the reasoning; this one is the map.

## Environment

**`flutter` and `dart` are not on PATH.** The toolchain is pinned in `.fvmrc`
and reached through FVM — `fvm dart …`, as the hooks run it, or the SDK on
PATH for a session, which is what the bare `dart run` lines in these files
assume:

```sh
export PATH="$HOME/fvm/versions/$(jq -r .flutter .fvmrc)/bin:$PATH"
```

**The rest of the toolchain is `mise.toml`'s**: the Python `build_native.dart`
runs Crashpad's scripts with, the JDK the example's Android build needs, and
pre-commit. `mise install` puts them on a machine, and `mise run doctor`
(`tool/doctor.sh`) checks everything these files name — clang, the curl and
zlib headers, the native half in the cache, the NDK — and says how to fix what
is missing. `native.yml` reads the Python minor and the JDK major from the same
pins through `tool/mise_pin.sh`. None of these files reaches the published
package: `.pubignore` names them.

## Where things live

| Path | What its CLAUDE.md holds |
|---|---|
| `tool/` | Building the native half: environment, GN overlay, per-platform flags, Android traps |
| `native/` | The shim, its ABI, why not crashpad-rs, Android's handler, releasing the native half |
| `lib/src/` | What `start` checks; sanitising and consent |
| `lib/src/ffi/` | Mobile upload, an app's own uploads, iOS in process, Windows fast-fail |
| `lib/src/build/` | The hook, the artifact cache and its three readers, what is not yet verified |
| `example/` | The end-to-end check and its minidump reader |

A change to `native/`, the lock or the build tooling: read `tool/CLAUDE.md`
and `native/CLAUDE.md`, and spend a `native.yml` run on it (below).

## Verifying a change

`bash tool/check.sh` is green or it is not done: format, analyze, the
no-Flutter check, `dart test` (real crashes, in child processes), and the
example's analyze and tests. CI runs the same script. Beyond it, on Linux:

```sh
cd example && flutter build linux
build/linux/x64/release/bundle/fl_crashpad_example --database=/tmp/db --crash=segfault
```

Android, on an emulator or device (Android 10+) once the build for its ABI is
in the cache — it was first proved on an x86_64 API 37 image with 16 KB pages:

```sh
~/Android/Sdk/emulator/emulator -avd <avd> -no-snapshot-save &
dart run tool/android_e2e.dart
```

`native.yml` (dispatch-only, see `native/CLAUDE.md`) builds every
target from source and runs the same `dart test` on each desktop one, the
example on Linux, Windows x64, macOS and iOS, and the Android check on an
emulator. Spend a run on it for any change to `native/`, the lock, the build
tooling or the platform files.

## House style

The same as `fl_nodes_v2`'s, which is where it is written out at length.

Tests: local factory closures at the top of `main()`, `addTearDown` for what a
test creates, `reason:` on anything non-obvious, helpers declared before first
use.

`lints`, not `flutter_lints`, and a `no-flutter` hook as in `dart_read_time`:
`lib/` reaches no Flutter, which is what keeps `dart test` and the build hook
working.

## Releasing the Dart half

Bump `version` in `pubspec.yaml`, turn `## Unreleased` into `## <version>` in
the CHANGELOG, merge, then run **Actions → publish** on the default branch. It
tags `v<version>`, cuts the GitHub release with that CHANGELOG section as its
notes, and publishes to pub.dev with GitHub's OIDC token, so no credential
lives anywhere. Pushing a `v*` tag, or creating a release in the UI, only
publishes. `.github/workflows/publish.yml` says why it dispatches itself on
the tag, and what pub.dev's admin page must allow for that.

The native half is released separately (`native/CLAUDE.md`), and a Dart
release never rebuilds it.
