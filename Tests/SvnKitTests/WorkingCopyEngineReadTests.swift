import Foundation
@testable import SvnKit
import Testing
import TestSupport

struct WorkingCopyEngineReadTests {
    @Test func incomingDiffsContentAndHistoryUseTheCorrectRevision() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let engine = try makeEngine(fixture)
        let info = try await engine.info()
        #expect(info.revision == 1)
        #expect(info.repositoryUUID != nil)

        let path = try RelativePath("docs/page0.md")
        let entries = try await engine.status().entries
        #expect(entries.first { $0.relativePath == path }?.status == .modified)
        #expect(String(decoding: try await engine.baseContent(of: path), as: UTF8.self) == "# page 0\n\nline\n")
        #expect(String(decoding: try await engine.rawDiff(of: path), as: UTF8.self).contains("+line changed locally"))

        let incoming = try await engine.incoming()
        #expect(incoming.repositoryRevision == 2)
        #expect(Set(incoming.entries.map(\.path)) == ["docs/page0.md", "docs/page9.md", "docs/page5.md"])
        let remote = try await engine.content(of: .init(repositoryRoot: fixture.repository, path: path, revision: .number(2)))
        #expect(String(decoding: remote, as: UTF8.self).contains("changed upstream"))

        let page = try await engine.log(.init(limit: 1))
        #expect(page.entries.map(\.revision) == [2])
        #expect(page.nextBeforeRevision == 2)
        let next = try await engine.log(.init(limit: 1, beforeRevision: page.nextBeforeRevision))
        #expect(next.entries.map(\.revision) == [1])
        #expect(next.nextBeforeRevision == nil)
        #expect(try await engine.log(.init(search: "*upstream*")).entries.map(\.revision) == [2])

        let removed = try RelativePath("docs/page5.md")
        let history = try await engine.log(.init(path: removed))
        #expect(history.entries.map(\.revision) == [1])
        let detail = try await engine.revision(2)
        #expect(Set(detail.changes.map(\.path)) == ["/docs/page0.md", "/docs/page9.md", "/docs/page5.md"])
        let blame = try await engine.blame(of: path, at: .base)
        #expect(blame.map(\.number) == [1, 2, 3])
        #expect(blame.allSatisfy { $0.revision == 1 && $0.author == "fixture" })
        try FileManager.default.moveItem(at: fixture.repository, to: fixture.root.appendingPathComponent("offline-repo"))
        let offline = try await engine.baseContent(of: path)
        #expect(String(decoding: offline, as: UTF8.self) == "# page 0\n\nline\n")
    }

    @Test func everyUnicodePathKeepsItsSpellingInStatusContentDiffAndHistory() async throws {
        struct Expected: Decodable { let modifiedNames: [String] }
        let fixture = try await Sandbox().fixture(.unicode)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let engine = try makeEngine(fixture, log: log)
        let expected: Expected = try fixture.expected()
        let entries = try await engine.status().entries
        #expect(await log.entries().map(\.command) == ["info", "status"])
        #expect(Set(entries.map { Data($0.path.utf8) }) == Set(expected.modifiedNames.map { Data($0.utf8) }))
        for name in expected.modifiedNames {
            let path = try RelativePath(name)
            let base = try await engine.baseContent(of: path)
            #expect(!base.isEmpty)
            let target = try RepositoryTarget(repositoryRoot: fixture.repository, path: path, revision: .number(1))
            #expect(try await engine.content(of: target) == base)
            #expect(try await engine.log(.init(path: path)).entries.map(\.revision) == [1])
            #expect(!((try await engine.rawDiff(of: path)).isEmpty))
        }
    }

    @Test func distinguishesTextBinaryPropertyAndTreeConflicts() async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let engine = try makeEngine(fixture)
        let text = try await engine.conflict(at: RelativePath("src/Invoice.java"))
        #expect(text.kinds == [.text])
        let artifacts = try #require(text.fileArtifacts)
        #expect(String(decoding: try Data(contentsOf: artifacts.mine), as: UTF8.self).contains("// mine"))
        #expect(String(decoding: try Data(contentsOf: artifacts.theirs), as: UTF8.self).contains("// theirs"))
        #expect(try await engine.conflict(at: RelativePath("assets/logo.bin")).kinds == [.binary])
        let property = try await engine.conflict(at: RelativePath("config/app.properties"))
        #expect(property.kinds == [.property])
        #expect(property.propertyArtifact?.pathExtension == "prej")
        let tree = try await engine.conflict(at: RelativePath("src/Removed.java"))
        #expect(tree.kinds == [.tree])
        #expect(tree.sources.first?.action == "delete")
        #expect(tree.sources.first?.incoming?.revision == 2)
    }

    @Test func hidesReportedConflictCopiesAndRejectsUnversionedWritesToThem() async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let engine = try makeEngine(fixture)
        let ordinary = "src/notes.mine"
        try Data("ordinary file".utf8).write(to: fixture.workingCopy.appendingPathComponent(ordinary))
        let raw = try await fixture.svn(["status", "--xml"])
        let entries = try SVNXMLParser.parseStatus(raw.standardOutput, workingCopyURL: fixture.workingCopy)
        let copies = Set(entries.filter { $0.status == .unversioned }.map(\.path)).subtracting([ordinary])
        #expect(copies.count == 6)

        let filtered = try await engine.status(includeIgnored: true)
        #expect(Set(filtered.entries.filter { $0.status == .unversioned }.map(\.path)) == [ordinary])
        for name in copies.sorted() {
            let target = try RelativePath(name)
            await #expect(throws: SvnError.self) { try await engine.add([target]) }
            await #expect(throws: SvnError.self) { try await engine.ignore(.init(path: target, scope: .item)) }
        }
        let afterRejectedWrites = try await fixture.svn(["status", "--xml"])
        #expect(try Set(SVNXMLParser.parseStatus(afterRejectedWrites.standardOutput,
                                               workingCopyURL: fixture.workingCopy)) == Set(entries))

        let path = try RelativePath("src/Invoice.java")
        let artifact = try #require(try await engine.conflict(at: path).fileArtifacts?.mine)
        let artifactName = "src/" + artifact.lastPathComponent
        #expect(copies.contains(artifactName))
        try await engine.resolve(.init(path: path, choice: .accept(.mineFull)))
        try Data("a new ordinary file".utf8).write(to: artifact)
        let reopened = try await engine.status()
        #expect(reopened.entries.contains { $0.path == artifactName && $0.status == .unversioned })
        try await engine.add([RelativePath(artifactName)])
        #expect(try await engine.status().entries.contains { $0.path == artifactName && $0.status == .added })
    }

    @Test func relativePathsKeepCanonicalSpellingsDistinctAndRejectEscapes() throws {
        let precomposed = try RelativePath("caf\u{e9}.txt")
        let decomposed = try RelativePath("cafe\u{301}.txt")
        #expect(Set([precomposed, decomposed]).count == 2)
        #expect(try JSONDecoder().decode(RelativePath.self, from: JSONEncoder().encode(precomposed)) == precomposed)
        for invalid in ["", "/", "a//b", "../b", "a/./b", ".svn/wc.db", "bad\0name"] {
            #expect(throws: SVNCommandBuilderError.self) { try RelativePath(invalid) }
        }
    }
}

func makeEngine(_ fixture: Fixture, log: (any SvnLog)? = nil) throws -> WorkingCopyEngine {
    try WorkingCopyEngine(root: fixture.workingCopy, id: UUID(),
                          client: makeClient(fixture.sandbox, log: log ?? DefaultSvnLog(directory: fixture.sandbox.paths.logs)))
}
