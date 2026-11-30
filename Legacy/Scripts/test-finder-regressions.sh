#!/bin/bash
# Run Finder cache, menu and badge regressions with Command Line Tools.
set -euo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$repository_root/Scripts/lib/common.sh"
test_directory="$(mktemp -d "${TMPDIR:-/tmp}/svndock-finder-tests.XXXXXX")"
trap 'rm -rf "$test_directory"' EXIT
svndock_build_contracts "$(uname -m)-apple-macosx14.0" "$(xcrun --sdk macosx --show-sdk-path)" "$test_directory/contracts"

# Reuse the XCTest cases unchanged; these small assertion adapters allow the
# same cases to run on machines with Command Line Tools and no Xcode/XCTest.
for source in "$repository_root"/FinderExtensionTests/*Tests.swift; do
    # The portable configuration has its own compile-and-run entry point.
    [[ "$(basename "$source")" != PortableDirectoryTests.swift ]] || continue
    sed '/^import XCTest$/d; /^@testable import SvnDockFinderExtension$/d' \
        "$source" > "$test_directory/$(basename "$source")"
done

cat > "$test_directory/Assertions.swift" <<'SWIFT'
import Foundation

class XCTestCase {}

func XCTAssertEqual<T: Equatable>(
    _ actual: T, _ expected: T, file: StaticString = #file, line: UInt = #line
) {
    precondition(actual == expected, "Expected \(expected), found \(actual)", file: file, line: line)
}

func XCTAssertTrue(_ value: Bool, file: StaticString = #file, line: UInt = #line) {
    precondition(value, "Expected true", file: file, line: line)
}

func XCTAssertNil<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) {
    precondition(value == nil, "Expected nil", file: file, line: line)
}

@main
struct FinderRegressionMain {
    static func main() throws {
__GENERATED_TEST_CALLS__
    }
}
SWIFT

# Discover each supported no-argument XCTest method instead of maintaining a
# second list. New signatures fail explicitly so no test is silently skipped.
python3 - "$test_directory" <<'PYTHON'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
calls = []
count = 0
for path in sorted(root.glob('*Tests.swift')):
    text = path.read_text()
    classes = re.findall(r'final class (\w+): XCTestCase', text)
    if len(classes) != 1:
        raise SystemExit(f'Expected one XCTest class in {path.name}')
    methods = re.findall(r'^    func (test\w+)([^\n{]*)\{', text, re.M)
    if not methods:
        raise SystemExit(f'No tests discovered in {path.name}')
    variable = 'tests' + str(count)
    calls.append(f'        let {variable} = {classes[0]}()')
    for name, signature in methods:
        if not re.fullmatch(r'\(\)\s*(throws\s*)?', signature):
            raise SystemExit(f'Unsupported Finder test signature: {name}{signature}')
        prefix = 'try ' if 'throws' in signature else ''
        calls.append(f'        {prefix}{variable}.{name}()')
        count += 1
calls.append(f'        print("Passed {count} Finder shared-state, menu, badge and image regression tests")')
runner = root / 'Assertions.swift'
runner.write_text(runner.read_text().replace('__GENERATED_TEST_CALLS__', '\n'.join(calls)))
PYTHON

xcrun swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -D SVNDOCK_LOCAL_SIGNED_BUILD \
    -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$test_directory/ModuleCache" \
    -framework AppKit -framework FinderSync \
    -I "$test_directory/contracts" "$test_directory/contracts/SvnDockContracts.o" \
    "${SVNDOCK_FINDER_SOURCES[@]}" \
    "$test_directory"/*Tests.swift \
    "$test_directory/Assertions.swift" \
    -o "$test_directory/FinderRegressionTests"
"$test_directory/FinderRegressionTests"
