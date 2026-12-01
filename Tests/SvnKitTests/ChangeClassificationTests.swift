import Foundation
@testable import SvnKit
import Testing
import TestSupport

struct ChangeClassificationTests {
    @Test func fullFixtureMeetsBudgetAndInvalidatesOnlyTheEditedFile() async throws {
        struct Expected: Decodable {
            let eolOnly: Int
            let modified: Int
            let contentChanged: [String]
        }
        let fixture = try await Sandbox().fixture(.eolNoise)
        let expected: Expected = try fixture.expected()
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log)
        let id = UUID()
        let state = fixture.sandbox.paths.state.appendingPathComponent(id.uuidString + ".json")
        let engine = WorkingCopyEngine(root: fixture.workingCopy, id: id, client: client, stateFile: state)
        let status = try await engine.status()
        let paths = status.entries.filter { $0.status == .modified }.compactMap(\.relativePath)
        #expect(paths.count == expected.modified)

        let clock = ContinuousClock()
        let beforeCold = await log.entries().count
        let coldStart = clock.now
        let cold = try await engine.classify(paths)
        let coldDuration = coldStart.duration(to: clock.now)
        let coldEntries = await log.entries()
        let beforeWarm = coldEntries.count
        print("eol-noise classification subprocess seconds \(coldEntries.dropFirst(beforeCold).map(\.duration))")
        if PerformanceBudget.isIsolated { #expect(coldDuration <= .seconds(3)) }
        #expect(beforeWarm - beforeCold == 6)
        #expect(cold.values.filter { $0 == .lineEndingsOnly }.count == 1_970)
        #expect(cold.values.filter { $0 == .lineEndingsOnly }.count == expected.eolOnly)
        #expect(Set(cold.filter { $0.value == .content }.keys.map(\.value)) == Set(expected.contentChanged))

        let warmStart = clock.now
        let warm = try await engine.classify(paths)
        let warmDuration = warmStart.duration(to: clock.now)
        print("eol-noise classification cold \(coldDuration) hit \(warmDuration)")
        #expect(warm == cold)
        #expect(await log.entries().count == beforeWarm)

        let reopened = WorkingCopyEngine(root: fixture.workingCopy, id: id, client: client, stateFile: state)
        #expect(await reopened.cachedStatus()?.entries.count == status.entries.count)
        _ = try await reopened.status()
        let beforeDiskHit = await log.entries().count
        #expect(try await reopened.classify(paths) == cold)
        #expect(await log.entries().count == beforeDiskHit)

        let edited = try #require(paths.first { cold[$0] == .lineEndingsOnly })
        let location = fixture.workingCopy.appendingPathComponent(edited.value)
        let bytes = try Data(contentsOf: location)
        try (bytes + Data("// substantive edit\n".utf8)).write(to: location)
        let refreshed = try await reopened.classify(paths)
        #expect(refreshed[edited] == .content)
        #expect(refreshed.filter { cold[$0.key] != $0.value }.count == 1)
        let diffRuns = await log.entries().dropFirst(beforeDiskHit)
        #expect(diffRuns.count == 2)
        #expect(diffRuns.allSatisfy { $0.command == "diff" && $0.arguments.last == edited.value })
    }

    @Test func separatesWhitespacePropertiesAndUnclassifiableFiles() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let engine = try makeEngine(fixture)
        let status = try await engine.status()
        let paths = status.entries.filter { $0.status == .modified }.compactMap(\.relativePath)
        let whitespace = paths[0]
        let properties = paths[1]
        let binary = paths[2]
        let symlink = paths[3]
        let whitespaceFile = fixture.workingCopy.appendingPathComponent(whitespace.value)
        let text = try String(contentsOf: whitespaceFile, encoding: .utf8)
        try Data(text.replacingOccurrences(of: "public class", with: "public  class").utf8).write(to: whitespaceFile)
        _ = try await fixture.svn(["propset", "fixture-label", "value", "--", properties.value])
        _ = try await fixture.svn(["propset", "svn:mime-type", "application/octet-stream", "--", binary.value])
        try Data([0, 12, 255, 9]).write(to: fixture.workingCopy.appendingPathComponent(binary.value))

        let link = fixture.workingCopy.appendingPathComponent(symlink.value)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: whitespaceFile)
        _ = try await engine.status()
        let classified = try await engine.classify([whitespace, properties, binary, symlink])
        #expect(classified[whitespace] == .whitespaceOnly)
        #expect(classified[properties] == .propertiesOnly)
        #expect(classified[binary] == .unknown)
        #expect(classified[symlink] == nil || classified[symlink] == .unknown)
    }
}
