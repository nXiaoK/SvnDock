import XCTest
import SvnDockCore
@testable import SvnDockApp

final class RevisionPathPresentationTests: XCTestCase {
    func testCommonPrefixAndDirectoryChangesRemainSelectable() {
        let changes: [SVNChangedPath] = [
            .init(path: "/trunk/src/domain/Foo.java", action: .modified, kind: .file),
            .init(path: "/trunk/src/mapper/Bar.java", action: .added, kind: .file),
            .init(path: "/trunk/src/domain", action: .modified, kind: .directory)
        ]
        let presentation = RevisionPathPresentation(changes: changes)
        XCTAssertEqual(presentation.commonDirectory, "/trunk/src")
        XCTAssertEqual(presentation.roots.map(\.name), ["domain", "mapper"])
        XCTAssertEqual(presentation.roots.first?.change?.kind, .directory)
        XCTAssertEqual(presentation.roots.first?.children?.first?.change?.path, changes[0].path)
    }

    func testUnrelatedRootsAndOriginalUnicodeSpelling() {
        let name = "Caf\u{00e9}.swift"
        let presentation = RevisionPathPresentation(changes: [
            .init(path: "/trunk/" + name, action: .added, kind: .file),
            .init(path: "/branches/sample/Other.swift", action: .modified, kind: .file)
        ])
        XCTAssertEqual(presentation.commonDirectory, "/")
        let leaf = presentation.roots.first { $0.name == "trunk" }?.children?.first
        XCTAssertEqual(leaf.map { Array($0.name.utf8) }, Array(name.utf8))
    }
}
