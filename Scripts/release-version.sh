#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Prints the next release version: the patch after the newest v* tag, or
# project.yml's MARKETING_VERSION when that is newer (a manual minor or major bump).
base="$(sed -nE "s/^    MARKETING_VERSION: '([0-9]+\.[0-9]+\.[0-9]+)'$/\1/p" project.yml)"
test -n "$base"
git tag --list 'v[0-9]*' | python3 -c '
import re
import sys

def parse(text):
    match = re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", text)
    return tuple(map(int, match.groups())) if match else None

base = parse(sys.argv[1])
released = [version for version in (parse(tag.strip()[1:]) for tag in sys.stdin) if version]
latest = max(released, default=None)
major, minor, patch = base if latest is None or base > latest else (*latest[:2], latest[2] + 1)
print(f"{major}.{minor}.{patch}")
' "$base"
