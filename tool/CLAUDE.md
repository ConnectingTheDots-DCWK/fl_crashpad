# Building the native half

How `tool/build_native.dart` builds Crashpad and the shim, and the choices
that build makes on each platform, in `tool/`. Root: `../CLAUDE.md`.

See also:
- `../native/CLAUDE.md` (mandatory before a native release): what the lock is,
  and why the shim is ours rather than crashpad-rs
- `../lib/src/build/CLAUDE.md` (optional): how an app's build finds what this
  produces

## Environment

**The tests need the native half.** Before anything else, once per machine and
again after touching `native/` or the lock:

```sh
dart run tool/build_native.dart --install
```

It wants git, python3, clang 17 or newer (the first to accept
`-std=c++23`, which mini_chromium builds with), and libcurl's and zlib's headers
(`libcurl4-openssl-dev zlib1g-dev`). Without root, fetch the curl headers with
`apt-get download libcurl4-openssl-dev`, unpack with `dpkg-deb -x`, and pass
`--extra-cflags -I<root>/usr/include/x86_64-linux-gnu --extra-ldflags
-L<dir with a libcurl.so symlink to /lib/x86_64-linux-gnu/libcurl.so.4>`.
The handler only needs them to compile: it `dlopen`s libcurl at run time.

**Android** builds from here with the SDK's NDK (`~/Android/Sdk/ndk/*`, the
newest wins; `--ndk` or `ANDROID_NDK_HOME` to choose):
`dart run tool/build_native.dart --target android-x64 --install`, and
`android-arm64` likewise. **iOS** builds only on a Mac with Xcode.

**A Flutter with Android or iOS disabled globally**
(`flutter config --no-enable-android --no-enable-ios`, as on a machine set up
for desktop work) makes `flutter create --platforms=android` write *nothing*
— it says "Wrote 0 files" — and `flutter build apk` refuse. Enable them for
mobile work and put the setting back afterwards.

**After rebuilding, clear the hook caches** or the tests load the previous
library: the hooks runner keeps its last output while the lock is unchanged.

```sh
find . test/crasher -maxdepth 4 -path '*/.dart_tool/*' -type d \
  \( -name hooks_runner -o -name native_assets \) -exec rm -rf {} +
```

## The decisions, and why

**The GN overlay.** `tool/build_native.dart` copies `native/` into the
Crashpad checkout as `//third_party/fl_crashpad/` and runs `gn gen --root=…
--dotfile=native/fl_crashpad.gn`, whose only addition to Crashpad's `.gn` is
`root = "//third_party/fl_crashpad:root"`. Upstream is never patched.
- **The toolchain is Crashpad's own.** The library is compiled with exactly
  the toolchain, flags and runtime library that compile the handler.
- **Build `:root` by name.** GN still loads Crashpad's test targets, so a bare
  `ninja` goes looking for googletest.
- **The library is a `crashpad_loadable_module`.** mini_chromium has no
  `solink` tool, only `solink_module`, which names every POSIX module `.so`.
  So `output_extension` is set to `dylib` on macOS.

**Only `fl_crashpad_*` is exported.** The mechanism differs by platform:
- **Linux:** a version script plus `--exclude-libs,ALL -Bsymbolic`, with
  libstdc++ linked statically.
- **macOS:** an exported-symbols list.
- **Windows:** a `.def` file.

The three lists in `native/exports/` change together. Annotations still reach
the handler, because it finds each module's `CrashpadInfo` through an ELF
note, a Mach-O section or a PE section (`CPADinfo`), not through a symbol.

**Windows uses `/MD`.** mini_chromium passes no CRT flag, so MSVC's default
static runtime would apply. Crashpad catches `abort()` through the CRT's
`signal(SIGABRT)`, and with a private static CRT it would see no abort but its
own.

**Windows builds with Visual Studio's cl.exe only**
(`mini_chromium_is_clang=false`), the compiler Flutter's own Windows builds
use. clang-cl was dropped: mini_chromium writes `clang_path` into its ninja
commands unquoted and relative to the build directory, so the runner's
`C:/Program Files/LLVM` on a build on `D:` became
`../../../../C:/Program`. Any LLVM in its default place breaks the same way.

**Windows on Arm CI** has no Flutter archive, so it clones the release tag and
precaches; that Flutter's Dart is the x64 fallback, which cannot load an arm64
library, so the tests run on the native arm64 Dart SDK of the same release.
The example is built on x64 only, since the x64 tool builds an x64 app.
Linux on Arm has no archive either and clones the same way (`flutter-git` in
the matrix); its Dart is native.

**macOS deployment target 12.0**, not Flutter's 10.15: at the pinned revision
`//util/mac/mac_util.cc` uses `kIOMainPortDefault` unguarded, which IOKit marks
12.0, so `-Werror` rejects any lower target. CI selects the newest stable
Xcode, because macos-14's default (15.4) has a clang that rejects
`-std=c++23`. iOS is 13.0.

**The macOS framework is signed ad hoc, inside out**, handler first, by
`embed_handler.sh`, so a release built with no signing identity still signs
over it; a Developer ID build re-signs both. Nothing but code may sit in
`Helpers/`, which is why macOS has no `crashpad_handler.rev`.

**Linux builds against the host.** The glibc floor is the build machine's, so
CI uses ubuntu-22.04 (2.35), with clang 18 from apt.llvm.org because the
image's own is 14. mini_chromium runs whichever `clang` is first on `PATH`.
- **The sysroot doesn't work.** Crashpad's own 2021 sysroot has glibc 2.31,
  but its libstdc++ (gcc 10) has no `std::bit_cast`, which current
  mini_chromium needs.
- **Upstream gets away with it** only because its CI also pulls the Fuchsia
  clang and that clang's libc++.
- `--sysroot` remains for anybody with a suitable one.

## Traps already paid for

- **Windows runners:** the first `tar` on PATH is Git's GNU tar, which reads
  `C:\…` as a host, so the script calls System32's bsdtar. `python3` may not
  exist, so the overlay copy of the dotfile says `python` when it doesn't.

**Android traps, each paid for on 2026-09-29:**
- **`am start --esa` crashes FlutterActivity**: it reads
  `dart_entrypoint_args` as a list, so it is `--esal`.
- **`run-as` needs a debuggable app**, so the e2e check builds debug.
- **`adb shell` joins its arguments into one remote command line.** A
  `sh -c '…'` has to be passed as a single, already-quoted string.
- **An `am start` too soon after a crash starts nothing**, and without
  `-S -f 0x10008000` (new task, clear task) Android may recreate the activity
  from the task's *first* intent: the app then ran with an earlier launch's
  `--upload` port. The e2e tool waits for `pidof` to go empty and clears the
  task.
- **An idle emulator's screen goes off, and Android cuts a background app's
  network**: the upload fails with `ECONNABORTED`, which looks like a
  firewall. `dumpsys netpolicy` shows `blocked=DOZE|APP_BACKGROUND` on the
  uid. It is *not* Android 17's local-network permission: an app targeting
  36 has `ACCESS_LOCAL_NETWORK` granted implicitly, and *declaring* it makes
  it a runtime permission that starts denied. `adb reverse` carried no
  traffic at all on this emulator, even from the shell. The e2e tool wakes
  the device and keeps it on.
