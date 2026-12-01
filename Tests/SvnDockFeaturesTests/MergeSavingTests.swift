import Foundation
import SvnDockShared
import SvnKit
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct MergeSavingTests {
    enum Decision: String, CaseIterable, Sendable {
        case mine, theirs, mineThenTheirs, theirsThenMine, edit

        var choice: MergeChoice? {
            switch self {
            case .mine: .mine
            case .theirs: .theirs
            case .mineThenTheirs: .mineThenTheirs
            case .theirsThenMine: .theirsThenMine
            case .edit: nil
            }
        }

        var lines: [String] {
            let mine = "        return input.trim() + \"-1\"; // mine"
            let theirs = "        return input.toUpperCase() + \"-1\"; // theirs"
            return switch self {
            case .mine: [mine]
            case .theirs: [theirs]
            case .mineThenTheirs: [mine, theirs]
            case .theirsThenMine: [theirs, mine]
            case .edit: ["        return input.strip() + \"-1\"; // reviewed"]
            }
        }
    }

    @Test(arguments: Decision.allCases)
    func savesTextConflictChoicesByteForByte(_ decision: Decision) async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = "src/Invoice.java"
        let base = try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path + ".r1"))
        let expected = String(decoding: base, as: UTF8.self)
            .replacingOccurrences(of: "        return input + \"-1\";", with: decision.lines.joined(separator: "\r\n"))
            .replacingOccurrences(of: "-5\";", with: "-5-theirs-only\";")
            .replacingOccurrences(of: "-9\";", with: "-9-mine-only\";")
        let merge = try await openConflict(path, in: copy)
        #expect(merge.conflictCount == 1)
        #expect(merge.automaticCount == 2)
        #expect(merge.remainingCount == 1)
        #expect(!copy.canSaveConflict)
        #expect(copy.saveConflict() == nil)
        if let choice = decision.choice {
            merge.resolve(with: choice)
        } else {
            merge.editBlock()
            merge.setBlockText(decision.lines.joined(separator: "\n"))
            merge.finishBlockEdit()
        }
        #expect(merge.resolvedCount == 1)
        #expect(copy.canSaveConflict)
        await copy.saveConflict()?.value
        #expect(!copy.changes.isConflicted(ChangePath(path)))
        #expect(!merge.isPresented)
        #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path)) == Data(expected.utf8))
        for suffix in [".mine", ".r1", ".r2"] {
            #expect(!FileManager.default.fileExists(atPath: fixture.workingCopy.appendingPathComponent(path + suffix).path))
        }
    }

    @Test func keepsGB18030AndRepositoryCRLF() async throws {
        let fixture = try await Sandbox().fixture(.mergeEncoding)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = "价格规则.txt"
        let merge = try await openConflict(path, in: copy)
        #expect(merge.outputFormat?.encoding == .gb18030)
        #expect(merge.outputFormat?.lineEnding == .crlf)
        #expect(merge.outputFormat?.usesRepositoryLineEnding == true)
        merge.resolve(with: .mine)
        await copy.saveConflict()?.value
        let expected = try Data(contentsOf: fixture.root.appendingPathComponent("expected-merge.txt"))
        #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path)) == expected)
        #expect(!copy.changes.isConflicted(ChangePath(path)))
    }

    @Test(arguments: ["", ".mine", ".r1", ".r2"])
    func refusesSaveWhenWorkingFileOrArtifactChanges(_ suffix: String) async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = "src/Invoice.java"
        let merge = try await openConflict(path, in: copy)
        merge.resolve(with: .mine)
        let file = fixture.workingCopy.appendingPathComponent(path)
        let changed = fixture.workingCopy.appendingPathComponent(path + suffix)
        try Data("external edit\r\n".utf8).write(to: changed, options: .atomic)
        let afterExternalEdit = try Data(contentsOf: file)
        await copy.saveConflict()?.value
        guard case .changedOnDisk = merge.saveProblem else {
            Issue.record("The merge did not report an external change")
            return
        }
        #expect(merge.isPresented)
        #expect(copy.changes.isConflicted(ChangePath(path)))
        #expect(try Data(contentsOf: file) == afterExternalEdit)
    }

    @Test func rejectsRemainingMarkersAndWritesAnEditedResult() async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = "src/Invoice.java"
        let merge = try await openConflict(path, in: copy)
        merge.setMode(.free)
        await merge.waitForEditor()
        let file = fixture.workingCopy.appendingPathComponent(path)
        let original = try Data(contentsOf: file)
        await copy.saveConflict()?.value
        guard case .conflictMarkers = merge.saveProblem else {
            Issue.record("The unedited conflict markers were accepted")
            return
        }
        #expect(try Data(contentsOf: file) == original)
        merge.setFreeText("已检查的结果\n")
        await copy.saveConflict()?.value
        #expect(try Data(contentsOf: file) == Data("已检查的结果\r\n".utf8))
        #expect(!copy.changes.isConflicted(ChangePath(path)))
    }

    @Test func retriesOnlyMarkingAndLeavesAnotherWorkingCopyUsable() async throws {
        let sandbox = try Sandbox()
        async let conflicts = sandbox.fixture(.conflicts)
        async let incoming = sandbox.fixture(.incoming)
        let (fixture, otherFixture) = try await (conflicts, incoming)
        let gate = ResolveGate()
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([fixture, otherFixture].enumerated().map { index, value in
            .init(id: UUID(), path: value.workingCopy.path, name: value.root.lastPathComponent, order: index)
        })
        let client = try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory,
                                   log: DefaultSvnLog(directory: sandbox.paths.logs), runner: gate)
        let app = AppModel(paths: sandbox.paths, client: client, localCommitAuthor: "fixture")
        await app.start()
        let copy = try #require(app.selected)
        let other = try #require(app.workingCopies.last)
        let path = "src/Invoice.java"
        let merge = try await openConflict(path, in: copy)
        merge.resolve(with: .theirs)
        let save = try #require(copy.saveConflict())
        defer { Task { await gate.release() } }
        _ = try await firstEvent(in: gate.arrived)
        #expect(copy.operation?.action == .resolveConflict)
        #expect(!copy.canSaveConflict)
        #expect(other.canUpdate)
        app.select(other.id)
        await other.refresh()
        let otherPath = ChangePath("docs/page1.md")
        other.changes.setSelection([otherPath])
        await other.changes.compare.waitForContent()
        #expect(other.changes.compare.display != nil)
        await other.showHistory()?.value
        #expect(!other.history.revisions.isEmpty)
        other.setMode(.changes)
        let new = ChangePath("review-notes.txt")
        try Data("review notes\n".utf8).write(to: otherFixture.workingCopy.appendingPathComponent(new.value))
        await other.refresh()
        await other.performLocal(.add, at: [new])?.value
        #expect(other.changes.selection == [otherPath])
        #expect(other.changes.sections.contains { $0.rows.contains { $0.path == new && $0.status == .added } })

        await gate.release()
        await save.value
        guard case .writtenNeedsMark = merge.saveProblem else {
            Issue.record("The window must distinguish writing bytes from marking the conflict")
            return
        }
        let resultFile = fixture.workingCopy.appendingPathComponent(path)
        let written = try Data(contentsOf: resultFile)
        #expect(String(decoding: written, as: UTF8.self).contains("// theirs"))
        #expect(!String(decoding: written, as: UTF8.self).contains("<<<<<<<"))
        #expect(try await fixture.svn(["status", "--xml", "--", path]).standardOutputString.contains("conflicted"))
        let identity = try #require(FileManager.default.attributesOfItem(atPath: resultFile.path)[.systemFileNumber] as? NSNumber)
        #expect(copy.canSaveConflict)
        await copy.saveConflict()?.value
        #expect(try Data(contentsOf: resultFile) == written)
        #expect(await gate.inodeAtRetry == identity.uint64Value)
        #expect(!merge.isPresented)
        #expect(!copy.changes.isConflicted(ChangePath(path)))
        #expect(await gate.resolveCalls == 2)
    }

    private func openConflict(_ path: String, in copy: WorkingCopyModel) async throws -> MergeModel {
        copy.showConflict(.init(path))
        await copy.conflict.waitForDescription()
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        _ = try #require(copy.merge.display)
        return copy.merge
    }
}

private actor ResolveGate: ProcessRunning {
    nonisolated let arrived: AsyncStream<Bool>
    private let signal: AsyncStream<Bool>.Continuation
    private var resume: CheckedContinuation<Void, Never>?
    private(set) var resolveCalls = 0
    private(set) var inodeAtRetry: UInt64?

    init() { (arrived, signal) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        guard invocation.arguments.first == "resolve" else { return try await ProcessRunner().run(invocation) }
        resolveCalls += 1
        if resolveCalls == 2, let root = invocation.currentDirectoryURL {
            let path = root.appendingPathComponent("src/Invoice.java").path
            let fields = try FileManager.default.attributesOfItem(atPath: path)
            inodeAtRetry = (fields[.systemFileNumber] as? NSNumber)?.uint64Value
            return try await ProcessRunner().run(invocation)
        }
        await withCheckedContinuation {
            resume = $0
            signal.yield(true)
        }
        return .init(terminationStatus: 1, terminationReason: .exit, standardOutput: Data(),
                     standardError: Data("svn: E155004: fixture could not mark the conflict\n".utf8))
    }

    func release() {
        resume?.resume()
        resume = nil
    }
}
