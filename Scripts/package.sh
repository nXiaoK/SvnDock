#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -n "$(git status --porcelain)" ]]; then
  echo 'Package from a clean checkout of the intended revision.' >&2
  exit 1
fi

revision="$(git rev-parse HEAD)"
short="$(git rev-parse --short "$revision")"
arch="$(uname -m)"
build_log="$(mktemp "${TMPDIR:-/tmp}/svndock-package-build.XXXXXXXX")"
staging=''
package=''
finished=false
cleanup() {
  rm -f "$build_log"
  if [[ -n "$staging" ]]; then rm -rf "$staging"; fi
  if [[ "$finished" == false && -n "$package" ]]; then rm -rf "$package"; fi
}
trap cleanup EXIT

Scripts/build.sh | tee "$build_log"
app="$(tail -1 "$build_log")"
info="$app/Contents/Info.plist"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print SvnDockIdentityPhase' "$info")" != production ]]; then
  echo 'Only the production identity can be packaged.' >&2
  exit 1
fi
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$info")"
minimum="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$info")"
test "$(/usr/libexec/PlistBuddy -c 'Print SvnDockSourceRevision' "$info")" = "$revision"
test "$(git rev-parse HEAD)" = "$revision"
test -z "$(git status --porcelain)"

dist="$PWD/dist"
mkdir -p "$dist"
output="$dist/SvnDock-$version-$short-$arch"
if [[ -e "$output" || -L "$output" ]]; then
  echo "Package already exists at $output" >&2
  exit 1
fi
staging="$(mktemp -d "$dist/.svndock-package.XXXXXXXX")"
archive="SvnDock-$version-$short-$arch.zip"
ditto "$app" "$staging/SvnDock.app"
python3 Scripts/verify-app.py "$staging/SvnDock.app" "$revision" "$arch"
ditto -c -k --sequesterRsrc --keepParent "$staging/SvnDock.app" "$staging/$archive"
ditto -x -k "$staging/$archive" "$staging/expanded"
python3 Scripts/verify-app.py "$staging/expanded/SvnDock.app" "$revision" "$arch"

(
  cd "$staging"
  shasum -a 256 "$archive" > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
  python3 - "$version" "$revision" "$arch" "$minimum" "$archive" <<'PY'
from pathlib import Path
import json
import sys

version, revision, arch, minimum, archive = sys.argv[1:]
metadata = dict(version=version, sourceRevision=revision, architecture=arch, minimumMacOS=minimum, archive=archive)
Path("package.json").write_text(json.dumps(metadata, indent=2, sort_keys=True) + "\n")
PY
)

mkdir "$output"
package="$output"
for component in SvnDock.app "$archive" SHA256SUMS package.json; do
  mv "$staging/$component" "$package/$component"
done
finished=true
printf '%s\n' "$package"
