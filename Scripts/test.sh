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

temp="$(mktemp -d "${TMPDIR:-/tmp}/svndock-tests.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp/home" "$temp/tmp"
export HOME="$temp/home" CFFIXED_USER_HOME="$temp/home" TMPDIR="$temp/tmp"

swift test "$@"
