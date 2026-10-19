#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: package-dist.sh [--arch arm64|x64] [--output-root directory] [--keep N]
       package-dist.sh --prune-only --keep N [--output-root directory]

Package clean, committed source as SvnDock-<version>-<revision>-<arch>/.
The directory contains the App, a ditto ZIP, SHA256SUMS and package.json.
Existing packages are preserved. --keep explicitly removes older packages
created by this script, retaining the latest N; unrecognized directories stay.
EOF
}

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source_directory="$(cd "$script_directory/.." && pwd -P)"
architecture="$(uname -m)"
output_root="$source_directory/dist"
keep=""
prune_only=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch|--output-root|--keep)
            [[ $# -ge 2 ]] || { usage >&2; exit 2; }
            case "$1" in
                --arch) architecture="$2" ;;
                --output-root) output_root="$2" ;;
                --keep) keep="$2" ;;
            esac
            shift 2
            ;;
        --prune-only) prune_only=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
case "$architecture" in
    arm64) asset_architecture=arm64 ;;
    x64|x86_64) architecture=x86_64; asset_architecture=x64 ;;
    *) echo "error: unsupported architecture: $architecture" >&2; exit 2 ;;
esac
if [[ -n "$keep" && ! "$keep" =~ ^[1-9][0-9]*$ ]]; then
    echo "error: --keep must be a positive integer" >&2
    exit 2
fi
if [[ "$prune_only" == true && -z "$keep" ]]; then
    echo "error: --prune-only requires --keep" >&2
    exit 2
fi
mkdir -p "$output_root"
output_root="$(cd "$output_root" && pwd -P)"
lock="$output_root/.package-dist.lock"
if ! mkdir "$lock" 2>/dev/null; then
    echo "error: another packaging operation holds $lock" >&2
    exit 1
fi
stage=""
cleanup() {
    local status=$?
    trap - EXIT
    [[ -z "$stage" ]] || rm -rf "$stage"
    rmdir "$lock"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [[ "$prune_only" == false ]]; then
    if [[ -n "$(git -C "$source_directory" status --porcelain --untracked-files=normal)" ]]; then
        echo "error: package committed source from a clean checkout; preserve changes in an isolated checkout" >&2
        exit 1
    fi
    revision="$(git -C "$source_directory" rev-parse HEAD)"
    version="$(python3 - "$source_directory/project.yml" <<'PY'
import pathlib, re, sys
match = re.search(r'^\s*MARKETING_VERSION:\s*"?([0-9]+\.[0-9]+\.[0-9]+)"?\s*$', pathlib.Path(sys.argv[1]).read_text(), re.M)
if not match:
    raise SystemExit('Missing semantic MARKETING_VERSION')
print(match[1])
PY
)"
    package_name="SvnDock-$version-${revision:0:12}-$asset_architecture"
    destination="$output_root/$package_name"
    if [[ -e "$destination" || -L "$destination" ]]; then
        echo "error: package already exists: $destination" >&2
        exit 1
    fi
    stage="$(mktemp -d "$output_root/.svndock-package.XXXXXX")"
    "$script_directory/build-release-app.sh" "$asset_architecture" "$stage"
    app="$stage/SvnDock.app"
    extension="$app/Contents/PlugIns/SvnDock Finder.appex"
    for bundle in "$app" "$extension"; do
        codesign --verify --deep --strict --verbose=2 "$bundle"
        [[ "$(plutil -extract SvnDockSourceRevision raw -o - "$bundle/Contents/Info.plist")" == "$revision" ]]
        [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$bundle/Contents/Info.plist")" == "$version" ]]
        [[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$bundle/Contents/Info.plist")" == "14.0" ]]
    done
    [[ "$(xcrun lipo -archs "$app/Contents/MacOS/SvnDock")" == "$architecture" ]]
    [[ "$(xcrun lipo -archs "$extension/Contents/MacOS/SvnDock Finder")" == "$architecture" ]]
    zip_name="$package_name.zip"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$zip_name"
    unzip -tq "$stage/$zip_name"
    mkdir "$stage/zip-verification"
    ditto -x -k "$stage/$zip_name" "$stage/zip-verification"
    codesign --verify --deep --strict --verbose=2 "$stage/zip-verification/SvnDock.app"
    diff -qr "$app" "$stage/zip-verification/SvnDock.app"
    rm -rf "$stage/zip-verification"
    (cd "$stage" && shasum -a 256 "$zip_name" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
    python3 - "$stage/package.json" "$version" "$revision" "$asset_architecture" "$zip_name" <<'PY'
import json, pathlib, sys
path, version, revision, architecture, archive = sys.argv[1:]
pathlib.Path(path).write_text(json.dumps({
    'formatVersion': 1, 'version': version, 'revision': revision,
    'architecture': architecture, 'archive': archive,
    'minimumMacOS': '14.0', 'signature': 'ad-hoc',
}, indent=2) + '\n')
PY
    if [[ "$(git -C "$source_directory" rev-parse HEAD)" != "$revision" || -n "$(git -C "$source_directory" status --porcelain --untracked-files=normal)" ]]; then
        echo "error: source changed while packaging; refusing to publish" >&2
        exit 1
    fi
    python3 - "$stage" "$destination" <<'PY'
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
# macOS RENAME_EXCL makes publication atomic without replacing a package that
# appeared after the initial existence check.
if libc.renamex_np(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 4) != 0:
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), sys.argv[2])
PY
    stage=""
    echo "App: $destination/SvnDock.app"
    echo "ZIP: $destination/$zip_name"
    echo "Revision: $revision; architecture: $architecture; macOS 14.0+"
fi

if [[ -n "$keep" ]]; then
    python3 - "$output_root" "$keep" <<'PY'
import json, pathlib, re, shutil, sys
root, keep = pathlib.Path(sys.argv[1]), int(sys.argv[2])
packages = []
for directory in root.iterdir():
    if directory.is_symlink() or not directory.is_dir():
        continue
    manifest = directory / 'package.json'
    if manifest.is_symlink() or not manifest.is_file():
        continue
    try:
        data = json.loads(manifest.read_text())
        version, revision, arch = data['version'], data['revision'], data['architecture']
        if data.get('formatVersion') != 1 or not re.fullmatch(r'\d+\.\d+\.\d+', version) or not re.fullmatch(r'[0-9a-f]{40}', revision) or arch not in ('arm64', 'x64'):
            continue
        if directory.name != f'SvnDock-{version}-{revision[:12]}-{arch}':
            continue
        if data.get('archive') != directory.name + '.zip':
            continue
        packages.append(directory)
    except (OSError, ValueError, KeyError, TypeError):
        continue
packages.sort(key=lambda path: (path.stat().st_mtime_ns, path.name), reverse=True)
for directory in packages[keep:]:
    print(f'Removing older package: {directory}')
    shutil.rmtree(directory)
PY
fi
