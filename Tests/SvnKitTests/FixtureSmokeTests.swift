import Foundation
import SvnDockShared
import SvnKit
import Testing
import TestSupport

struct FixtureSmokeTests {
    @Test func eolNoise() async throws {
        struct Expected: Decodable {
            let modified: Int
            let eolOnly: Int
            let contentChanged: [String]
            let added: [String]
            let unversioned: [String]
        }
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let expected: Expected = try fixture.expected()
        let entries = try await status(fixture)
        #expect(entries.count { $0.status == .modified } == expected.modified)
        #expect(Set(entries.filter { $0.status == .added }.map(\.path)) == Set(expected.added))
        #expect(Set(entries.filter { $0.status == .unversioned }.map(\.path)) == Set(expected.unversioned))
        #expect(expected.modified - expected.contentChanged.count == expected.eolOnly)
        for path in expected.contentChanged {
            #expect(entries.contains { $0.path == path && $0.status == .modified })
        }
    }

    @Test func conflicts() async throws {
        struct Expected: Decodable {
            let textConflicts: [String]
            let binaryConflicts: [String]
            let propertyConflicts: [String]
            let treeConflicts: [String]
        }
        let fixture = try await Sandbox().fixture(.conflicts)
        let expected: Expected = try fixture.expected()
        let entries = try await status(fixture)
        #expect(Set(entries.filter { $0.status == .conflicted }.map(\.path)) ==
            Set(expected.textConflicts + expected.binaryConflicts))
        #expect(Set(entries.filter { $0.propertyStatus == .conflicted }.map(\.path)) == Set(expected.propertyConflicts))
        #expect(Set(entries.filter(\.isTreeConflicted).map(\.path)) == Set(expected.treeConflicts))
    }

    @Test func missing() async throws {
        struct Expected: Decodable {
            let missingVersionedRoots: [String]
            let missingVersionedItems: Int
            let missingAdditions: [String]
        }
        let fixture = try await Sandbox().fixture(.missing)
        let expected: Expected = try fixture.expected()
        let missing = try await status(fixture).filter { $0.status == .missing }
        #expect(missing.count == expected.missingVersionedItems + expected.missingAdditions.count)
        for path in expected.missingVersionedRoots + expected.missingAdditions {
            #expect(missing.contains { $0.path == path })
        }
    }

    @Test func unicode() async throws {
        struct Expected: Decodable {
            let modifiedNames: [String]
            let gb18030: [String]
            let utf8WithBOM: [String]
        }
        let fixture = try await Sandbox().fixture(.unicode)
        let expected: Expected = try fixture.expected()
        let modified = try await status(fixture).filter { $0.status == .modified }.map { Data($0.path.utf8) }
        #expect(Set(modified) == Set(expected.modifiedNames.map { Data($0.utf8) }))
        for path in expected.gb18030 {
            let data = try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path))
            #expect(try SVNTextDecoder.decode(data).encoding == .gb18030)
        }
        for path in expected.utf8WithBOM {
            let data = try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path))
            #expect(data.starts(with: [0xef, 0xbb, 0xbf]))
        }
    }

    @Test func incoming() async throws {
        struct Expected: Decodable {
            let incoming: [String: [String]]
        }
        let fixture = try await Sandbox().fixture(.incoming)
        let entries = try await status(fixture, remote: true)
        let expected: Expected = try fixture.expected()
        for (key, paths) in expected.incoming {
            // SVN also flags existing parent directories when their children change.
            let matching = entries.filter {
                $0.repositoryStatus?.svnValue == key
                    && (key != "modified" || !$0.isDirectory || $0.repositoryPropertyStatus == .modified)
            }
            #expect(Set(matching.map(\.path)) == Set(paths))
        }
    }

    @Test func defaultApplicationPathsTrapInTests() async {
        await #expect(processExitsWith: .failure) {
            _ = AppPaths.standard()
        }
    }

    @Test func waitsForAnEventAlreadySent() async throws {
        let (stream, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(17)
        #expect(try await firstEvent(in: stream) == 17)
        continuation.finish()
    }

    private func status(_ fixture: Fixture, remote: Bool = false) async throws -> [StatusEntry] {
        let options = remote ? ["--show-updates"] : []
        let result = try await fixture.svn(["status", "--xml"] + options)
        return try SVNXMLParser.parseStatus(result.standardOutput, workingCopyURL: fixture.workingCopy)
    }
}
