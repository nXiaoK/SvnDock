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

real_home="$(python3 -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')"
temp="$(mktemp -d "${TMPDIR:-/tmp}/svndock-tests.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
temp="$(cd "$temp" && pwd -P)"
mkdir -p "$temp/home" "$temp/tmp" "$temp/probe"
printf 'sandbox probe\n' > "$temp/probe/existing"
export HOME="$temp/home" CFFIXED_USER_HOME="$temp/home" TMPDIR="$temp/tmp"
export SVNDOCK_TESTING=1 SVNDOCK_SANDBOX_PROBE="$temp/probe"

cat > "$temp/isolated.sb" <<'PROFILE'
(version 1)
(allow default)
(deny file-read* file-write*
    (subpath (string-append (param "REAL_HOME") "/Library/Application Support/SvnDock"))
    (subpath (string-append (param "REAL_HOME") "/Library/Preferences"))
    (subpath (string-append (param "REAL_HOME") "/Library/Keychains"))
    (subpath (string-append (param "REAL_HOME") "/.subversion"))
    (subpath (param "PROBE")))
(deny mach-lookup
    (global-name "com.apple.cfprefsd.agent")
    (global-name "com.apple.cfprefsd.daemon")
    (global-name "com.apple.securityd")
    (global-name "com.apple.securityd.xpc"))
PROFILE

sandbox-exec -D "REAL_HOME=$real_home" -D "PROBE=$SVNDOCK_SANDBOX_PROBE" -f "$temp/isolated.sb" \
  /bin/bash -eu -o pipefail -c '
    if cat "$SVNDOCK_SANDBOX_PROBE/existing" >/dev/null 2>&1 ||
        (printf "changed" > "$SVNDOCK_SANDBOX_PROBE/existing") 2>/dev/null ||
        (printf "new" > "$SVNDOCK_SANDBOX_PROBE/new") 2>/dev/null; then
      echo "Test isolation probe unexpectedly succeeded." >&2
      exit 1
    fi
    echo "Test isolation active (protected read, update and creation denied)."
    if [[ "$(xcodebuild -version)" != $'\''Xcode 27.2\nBuild version 27B52'\'' ]]; then
      echo "SvnDock tests require Xcode 27.2 (27B52). Set DEVELOPER_DIR to its Developer directory." >&2
      exit 1
    fi
    exec swift test --disable-sandbox "$@"
  ' svndock-test "$@"
