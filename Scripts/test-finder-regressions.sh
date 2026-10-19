#!/bin/bash
# Run Finder cache, menu and badge regressions with Command Line Tools.
set -euo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
test_directory="$(mktemp -d "${TMPDIR:-/tmp}/svndock-finder-tests.XXXXXX")"
trap 'rm -rf "$test_directory"' EXIT

# Reuse the XCTest cases unchanged; these small assertion adapters allow the
# same cases to run on machines with Command Line Tools and no Xcode/XCTest.
sed '/^import XCTest$/d; /^@testable import SvnDockFinderExtension$/d' \
    "$repository_root/FinderExtensionTests/SharedStateStoreTests.swift" \
    > "$test_directory/SharedStateStoreTests.swift"
sed '/^import XCTest$/d; /^@testable import SvnDockFinderExtension$/d' \
    "$repository_root/FinderExtensionTests/FinderMenuSelectionResolverTests.swift" \
    > "$test_directory/FinderMenuSelectionResolverTests.swift"
sed '/^import XCTest$/d; /^@testable import SvnDockFinderExtension$/d' \
    "$repository_root/FinderExtensionTests/FinderBadgePresentationTests.swift" \
    > "$test_directory/FinderBadgePresentationTests.swift"
sed '/^import XCTest$/d; /^@testable import SvnDockFinderExtension$/d' \
    "$repository_root/FinderExtensionTests/FinderBadgeImageTests.swift" \
    > "$test_directory/FinderBadgeImageTests.swift"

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
    -framework AppKit \
    "$repository_root/FinderExtension/SharedModels.swift" \
    "$repository_root/FinderExtension/SharedContainer.swift" \
    "$repository_root/FinderExtension/FinderMenuSelectionResolver.swift" \
    "$repository_root/FinderExtension/FinderBadgeImages.swift" \
    "$test_directory/SharedStateStoreTests.swift" \
    "$test_directory/FinderMenuSelectionResolverTests.swift" \
    "$test_directory/FinderBadgePresentationTests.swift" \
    "$test_directory/FinderBadgeImageTests.swift" \
    "$test_directory/Assertions.swift" \
    -o "$test_directory/FinderRegressionTests"
"$test_directory/FinderRegressionTests"
