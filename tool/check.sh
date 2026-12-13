#!/usr/bin/env bash
# The one definition of green, run by CI and by hand: `bash tool/check.sh`.
# `bash tool/check.sh no-flutter` runs only the dependency check.
#
# Locally the SDK is `fvm dart` / `fvm flutter` (pinned in .fvmrc). CI installs
# that same version and has no fvm, so there it is the one on PATH.
#
# The tests need the native half in the per-user cache. The build hook
# downloads the lock's archive when it is missing; after touching native/ or
# the lock, build it with `fvm dart run tool/build_native.dart --install`
# (CLAUDE.md).
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -n "${CI:-}" ]; then
  dart=(dart)
  flutter=(flutter)
else
  dart=(bash "$PWD/tool/hook.sh" fvm dart)
  flutter=(bash "$PWD/tool/hook.sh" fvm flutter)
fi

# lib/ reaches no Flutter although this is a Flutter plugin: that is what keeps
# `dart test` and the build hook working. Only the `- package version` lines
# are searched: Flutter's Dart, under fvm and in CI alike, prints a "Flutter
# SDK x.y.z" banner first, which would otherwise make the check fail, or with
# `grep -v`, pass, for the wrong reason.
no_flutter() {
  local hits
  hits="$("${dart[@]}" pub deps --style=list | grep -iE '^[[:space:]]*- .*flutter' || true)"
  if [ -n "$hits" ]; then
    echo "check: a dependency path reaches package:flutter:" >&2
    echo "$hits" >&2
    return 1
  fi
}

# The example is a Flutter app, analysed and tested with Flutter's tooling.
example() {
  (cd example && "${flutter[@]}" pub get && "${flutter[@]}" analyze --fatal-infos && "${flutter[@]}" test)
}

case "${1:-}" in
  no-flutter) no_flutter; exit ;;
  example) example; exit ;;
  '') ;;
  *) echo "usage: tool/check.sh [no-flutter|example]" >&2; exit 2 ;;
esac

"${dart[@]}" pub get
"${dart[@]}" format --output=none --set-exit-if-changed .
"${dart[@]}" analyze --fatal-infos lib test hook bin tool
no_flutter
"${dart[@]}" test
example
