#!/bin/bash
set -euo pipefail

svndock_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$svndock_root"
python3 Scripts/check-test-registration.py
export CLANG_MODULE_CACHE_PATH="$svndock_root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"

svndock_bin="$(mktemp -d "${TMPDIR:-/tmp}/svndock-app-regressions.XXXXXX")"
svndock_target="$(uname -m)-apple-macosx14.0"
trap 'rm -rf "$svndock_bin"' EXIT
source "$svndock_root/Scripts/lib/build-contracts.sh"
svndock_build_contracts "$svndock_target" "$(xcrun --sdk macosx --show-sdk-path)" "$svndock_bin"

# Build a normal module boundary without depending on SwiftPM's private object
# layout or its selected build backend. Full App compilation is checked by CI
# separately; this entry point exercises production models, stores and diff UI.
swiftc -parse-as-library -O -whole-module-optimization -swift-version 6 \
    -target "$svndock_target" \
    -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -module-name SvnDockCore -emit-module -emit-library \
    -I "$svndock_bin" "$svndock_bin/SvnDockContracts.o" \
    -emit-module-path "$svndock_bin/SvnDockCore.swiftmodule" \
    SvnDockCore/*.swift \
    -Xlinker -install_name -Xlinker @rpath/libSvnDockCore.dylib \
    -o "$svndock_bin/libSvnDockCore.dylib"
svndock_checks=(SvnDockAppTests/RegressionWait.swift SvnDockAppTests/*Checks.swift)
svndock_test_flags=(-D SVNDOCK_APP_SMOKE)
if [[ "${1:-}" == "--svn-safety" ]]; then
    svndock_checks=(SvnDockAppTests/SVNSafetyRegressionChecks.swift)
    svndock_test_flags+=(-D SVNDOCK_SAFETY_SMOKE)
fi

# Exercise the production store and service without requiring XCTest or
# launching the GUI. XCTest invokes these same checks on full Xcode installs.
swiftc -parse-as-library -O -whole-module-optimization -swift-version 6 \
    -target "$svndock_target" \
    -strict-concurrency=complete -warnings-as-errors \
    "${svndock_test_flags[@]}" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$svndock_bin" -L "$svndock_bin" -lSvnDockCore \
    -Xlinker -rpath -Xlinker "$svndock_bin" \
    -framework AppKit -framework SwiftUI \
    SvnDockApp/Models/*.swift SvnDockApp/Store/*.swift \
    SvnDockApp/Views/Diff*.swift SvnDockApp/Views/StatusVisuals.swift \
    "${svndock_checks[@]}" SvnDockAppTests/SmokeMain.swift \
    -o "$svndock_bin/SvnDockAppRegressionSmoke"
"$svndock_bin/SvnDockAppRegressionSmoke" "$@"
