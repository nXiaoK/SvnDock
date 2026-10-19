#!/bin/bash

# Compile the value-only module as one object for hand-assembled executables.
# Static linking keeps the portable App and extension free of extra dylibs.
svndock_build_contracts() {
    local target="$1" sdk="$2" output="$3"
    local root
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
    mkdir -p "$output"
    xcrun swiftc -parse-as-library -application-extension -swift-version 6 -strict-concurrency=complete \
        -warnings-as-errors -O -whole-module-optimization -target "$target" -sdk "$sdk" \
        -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$output/ModuleCache}" \
        -module-name SvnDockContracts -emit-module -emit-object \
        -emit-module-path "$output/SvnDockContracts.swiftmodule" \
        "$root"/SvnDockContracts/*.swift -o "$output/SvnDockContracts.o"
}
