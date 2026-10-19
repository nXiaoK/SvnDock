#!/bin/bash
# Shared settings and bundle assembly primitives for both local build paths.

SVNDOCK_SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SVNDOCK_FINDER_SOURCES=("$SVNDOCK_SOURCE_ROOT"/FinderExtension/*.swift)
source "$SVNDOCK_SOURCE_ROOT/Scripts/lib/build-contracts.sh"

svndock_project_setting() {
    python3 - "$SVNDOCK_SOURCE_ROOT/project.yml" "$1" <<'PY'
import pathlib, re, sys
match = re.search(r'^\s*' + re.escape(sys.argv[2]) + r':\s*"?([^"\s]+)"?\s*$', pathlib.Path(sys.argv[1]).read_text(), re.M)
if not match:
    raise SystemExit(f'Missing project setting: {sys.argv[2]}')
print(match[1])
PY
}

svndock_source_revision() {
    local revision
    revision="$(git -C "$SVNDOCK_SOURCE_ROOT" rev-parse HEAD)"
    if [[ -n "$(git -C "$SVNDOCK_SOURCE_ROOT" status --porcelain --untracked-files=normal)" ]]; then
        revision="$revision-dirty"
    fi
    printf '%s' "$revision"
}

svndock_build_number() {
    git -C "$SVNDOCK_SOURCE_ROOT" rev-list --count HEAD
}

svndock_sign_bundle() {
    local bundle="$1"
    local options=(--force --sign - --timestamp=none --options runtime --generate-entitlement-der)
    if [[ $# -eq 2 ]]; then
        options+=(--entitlements "$2")
    fi
    codesign "${options[@]}" "$bundle"
}

# Preserve source time for tools that honor reproducible-build conventions.
# This does not claim that the signed Mach-O output is byte-reproducible.
if svndock_source_epoch="$(git -C "$SVNDOCK_SOURCE_ROOT" show -s --format=%ct HEAD 2>/dev/null)"; then
    export SOURCE_DATE_EPOCH="$svndock_source_epoch"
fi
