#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  for candidate in /Applications/Xcode_27.2.app /Applications/Xcode.app; do
    if [[ -d "$candidate/Contents/Developer" ]]; then
      DEVELOPER_DIR="$candidate/Contents/Developer"
      break
    fi
  done
fi
export DEVELOPER_DIR
if [[ "$(xcodebuild -version)" != $'Xcode 27.2\nBuild version 27B52' ]]; then
  echo 'SvnDock tests require Xcode 27.2 (27B52). Set DEVELOPER_DIR to its Developer directory.' >&2
  exit 1
fi

# While the old package is still in place, run only the tests being carried
# forward. The old application tests use persistent macOS preferences.
filter='SvnDockCoreTests\.(ModelsTests|ProcessRunner[^.]*Tests|SVN[^.]*Tests|UnifiedDiffParserTests)'
temp="$(mktemp -d "${TMPDIR:-/tmp}/svndock-tests.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp/home" "$temp/tmp"
export HOME="$temp/home" CFFIXED_USER_HOME="$temp/home" TMPDIR="$temp/tmp"

swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors --filter "$filter" "$@"
