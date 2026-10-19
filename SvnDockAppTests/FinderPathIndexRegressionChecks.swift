import Foundation
#if !SVNDOCK_APP_SMOKE
@testable import SvnDockApp
#endif

enum FinderPathIndexRegressionChecks {
    static func run() throws {
        let copyID = UUID()
        let entries = (0..<100_000).map {
            SvnDockStatusEntry(workingCopyID: copyID, relativePath: "module-\($0 % 1_000)/file-\($0).txt",
                               nodeKind: .file, status: .modified)
        }
        let index = SvnDockStatusPathIndex(entries: entries)
        let paths = (0..<100).map { "module-\($0)" }
        let start = ContinuousClock.now
        let selected = index.entryIDs(under: paths)
        let elapsed = start.duration(to: .now)
        try check(selected.count == 10_000, "100 selected directories identify their exact 10,000 descendants")
        let leafStart = ContinuousClock.now
        let leaves = index.entryIDs(under: Array(entries.prefix(100).map(\.relativePath)))
        let leafElapsed = leafStart.duration(to: .now)
        try check(leaves.count == 100, "100 exact file targets do not select their sibling paths")
        try check(index.entryIDs(under: ["module-1", "module-1/file-1.txt"]).count == 100,
                  "parent and child selections collapse without duplicate work or prefix collisions")
        try check(index.entryIDs(under: ["."]).count == entries.count,
                  "the registered root intentionally covers the complete snapshot")
        try check(index.exactID(for: entries[42].relativePath) == entries[42].id
                    && index.exactID(for: "missing") == nil,
                  "exact lookup preserves identity and fails closed for obsolete targets")
        let unicode = SvnDockStatusEntry(workingCopyID: copyID, relativePath: "café/文件.txt", nodeKind: .file, status: .modified)
        let unicodeIndex = SvnDockStatusPathIndex(entries: [unicode])
        try check(unicodeIndex.exactID(for: unicode.relativePath.decomposedStringWithCanonicalMapping) == unicode.id,
                  "canonical Unicode spellings retain the prior Swift path equality")
        print("Finder path index: 100,000 entries / 100 directories / 10,000 matches: \(elapsed); 100 exact targets: \(leafElapsed)")
    }
    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }
    private struct Failure: Error { let message: String }
}
