#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/lib/rebuild-environment.sh

# Release CI sets SVNDOCK_MARKETING_VERSION to override project.yml's version.
if [[ -n "${SVNDOCK_MARKETING_VERSION:-}" && ! "$SVNDOCK_MARKETING_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "SVNDOCK_MARKETING_VERSION must be MAJOR.MINOR.PATCH." >&2
  exit 1
fi
export SVNDOCK_MARKETING_VERSION="${SVNDOCK_MARKETING_VERSION:-}"
Scripts/check-source.py
svndock_locate_xcode
svndock_isolated /bin/bash -euo pipefail -c '
  source Scripts/lib/rebuild-environment.sh
  svndock_verify_xcode

  revision="$(git rev-parse HEAD)"
  build="$(git rev-list --count HEAD)"
  derived="$PWD/.build/app"
  arch="$(uname -m)"
  version=()
  if [[ -n "$SVNDOCK_MARKETING_VERSION" ]]; then version=(MARKETING_VERSION="$SVNDOCK_MARKETING_VERSION"); fi
  # Keep the task runner inside the same sandbox as the xcodebuild process.
  export SWIFTBUILD_LAUNCH_IN_PROCESS=YES DisableExecutionPolicyExceptionRegistration=YES
  xcodegen generate --spec project.yml
  log="$(mktemp "$TMPDIR/svndock-xcodebuild.XXXXXXXX")"
  result=0
  # Keep manifest evaluation and Swift macro expansion inside the outer
  # sandbox. macOS cannot apply nested sandboxes to those subprocesses.
  LC_ALL=en_US.UTF-8 xcodebuild -IDEPackageSupportDisableManifestSandbox=YES build -project SvnDock.xcodeproj -scheme SvnDock -configuration Release \
    -destination "platform=macOS,arch=$arch" -derivedDataPath "$derived" \
    ARCHS="$arch" ONLY_ACTIVE_ARCH=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    OTHER_SWIFT_FLAGS="\$(inherited) -Xfrontend -disable-sandbox" \
    CURRENT_PROJECT_VERSION="$build" SVNDOCK_SOURCE_REVISION="$revision" ${version[@]+"${version[@]}"} > "$log" 2>&1 || result=$?
  cat "$log"
  if (( result != 0 )); then
    # Xcode 27 schedules Launch Services registration after signing. Accept
    # only its expected sandbox denial, and verify the actual bundle below.
    python3 - "$log" <<"PYBUILD"
from pathlib import Path
import re
import sys

log = Path(sys.argv[1]).read_text()
errors = [line for line in log.splitlines() if "error:" in line]
summary = log.rpartition("The following build commands failed:")[2]
commands = [line.strip() for line in summary.splitlines() if line.startswith(("\t", "  "))]
registration_denied = (
    len(errors) == 1
    and re.fullmatch(r"error: unable to spawn process .*/lsregister. \(Operation not permitted\).*", errors[0])
    and sum(command.startswith("RegisterWithLaunchServices ") for command in commands) == 1
    and all(command.startswith(("RegisterWithLaunchServices ", "Building project ")) for command in commands)
)
if not registration_denied:
    sys.exit(1)
print("The sandbox blocked only Launch Services registration. Verifying the signed build product.")
PYBUILD
  fi

  if [[ -s "$derived/Build/Intermediates.noindex/XCBuildData/registered-launchservices.txt" ]]; then
    echo "Unexpected Launch Services registration in the isolated build." >&2
    exit 1
  fi
  app="$derived/Build/Products/Release/SvnDock.app"
  test -x "$app/Contents/MacOS/SvnDock"
  python3 Scripts/verify-app.py "$app" "$revision" "$arch"
  printf "%s\n" "$app"
'
