import Darwin
import Foundation
@testable import SvnKit
import Testing
import TestSupport

struct WorkingCopyEngineWriteTests {
    @Test func selectedCommitIncludesRequiredParentsAndPreservesOtherEdits() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let engine = try makeWriteEngine(fixture)
        let directory = try RelativePath("pending")
        let first = try RelativePath("pending/selected@name.txt")
        let second = try RelativePath("pending/unselected.txt")
        try FileManager.default.createDirectory(at: fixture.file(directory), withIntermediateDirectories: false)
        try Data("one\n".utf8).write(to: fixture.file(first))
        try Data("two\n".utf8).write(to: fixture.file(second))
        try await engine.add([directory])
        let outcome = await engine.commit(.init(paths: [first], message: "selected fixture add", author: "fixture"))
        guard case let .committed(revision) = outcome else { Issue.record("\(outcome)"); return }
        #expect(revision == 2)
        let detail = try await engine.revision(revision)
        #expect(Set(detail.entry.changedPaths.map(\.path)) == ["/pending", "/pending/selected@name.txt"])
        let entries = try await engine.status().entries
        #expect(entries.first { $0.relativePath == second }?.status == .added)
        #expect(entries.contains { $0.status == .modified })
    }

    @Test func outOfDateIsADefiniteFailure() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let engine = try makeWriteEngine(fixture)
        let outcome = await engine.commit(.init(paths: [try RelativePath("docs/page0.md")], message: "stale fixture",
                                                author: "fixture"))
        guard case let .failed(error) = outcome else { Issue.record("\(outcome)"); return }
        #expect(error.kind == .outOfDate)
    }

    @Test func missingDeletionAndRevertUseTheVerifiedScheduleAndDepth() async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let engine = try makeWriteEngine(fixture)
        let directory = try RelativePath("lib/vendor")
        let pending = try RelativePath("pending.txt")
        await withSvnError(.changedOnDisk) { try await engine.scheduleDelete([pending]) }
        try await engine.scheduleDelete([directory])
        let entries = try await engine.status().entries
        #expect(entries.first { $0.relativePath == directory }?.status == .deleted)
        try await engine.revert(.init(paths: [directory, pending]))
        #expect(FileManager.default.fileExists(atPath: fixture.workingCopy.appendingPathComponent("lib/vendor/pkg00/module00.py").path))
        #expect(try await engine.status().entries.isEmpty)
        try await engine.cleanup()
    }

    @Test func upgradesOnlyWhenSVNReportsAnUnsupportedFormatAndRechecksTheRoot() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let runner = UpgradeFixtureRunner()
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log, runner: runner)
        let engine = WorkingCopyEngine(root: fixture.workingCopy, id: UUID(), client: client)
        let localEdit = fixture.workingCopy.appendingPathComponent("at@sign.txt")
        let bytes = try Data(contentsOf: localEdit)
        try await engine.upgrade()
        try await engine.upgrade()
        #expect(try await engine.info().revision == 1)
        #expect(await log.entries().map(\.command) == ["info", "upgrade", "info", "info", "info"])
        #expect(try Data(contentsOf: localEdit) == bytes)
    }

    @Test func ignoreAndShallowDirectoryRevertPreserveUnrelatedChildren() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let engine = try makeWriteEngine(fixture)
        let docs = try RelativePath("docs")
        let target = try RelativePath("docs/temp[1].tmp")
        let sibling = try RelativePath("docs/temp1.tmp")
        try Data("new\n".utf8).write(to: fixture.file(target))
        try Data("leave\n".utf8).write(to: fixture.file(sibling))
        try await engine.ignore(.init(path: target, scope: .item))
        let entries = try await engine.status(includeIgnored: true).entries
        #expect(entries.first { $0.relativePath == target }?.status == .ignored)
        #expect(entries.first { $0.relativePath == sibling }?.status == .unversioned)
        try await engine.revert(.init(paths: [docs]))
        let reverted = try await engine.status().entries
        #expect(reverted.first { $0.path == "docs/page0.md" }?.status == .modified)
        #expect(reverted.first { $0.relativePath == target }?.status == .unversioned)
        await withSvnError(.changedOnDisk) { try await engine.revert(.init(paths: [docs])) }
    }

    @Test func inheritedIgnoreRulesApplyAtEveryDepthAndCanCancelOnlyPlainAdditions() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let engine = try makeWriteEngine(fixture)
        let project = try RelativePath("project")
        let log = try RelativePath("project/src/cache1.log")
        let plain = try RelativePath("project/src/a.tmp")
        let multibyte = try RelativePath("project/src/测试.tmp")
        let generated = try RelativePath("project/src/build output")
        let payload = try RelativePath(generated.value + "/keep.data")
        let tracked = try RelativePath("at@sign.txt")
        let copied = try RelativePath("project/src/copied.log")
        let content = Data("local fixture content\n".utf8)
        for path in [log, plain, multibyte, payload, tracked] {
            let url = fixture.file(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url)
        }
        try await engine.add([project])
        _ = try await fixture.svn(["copy", "--", "at@sign.txt@", copied.value])

        let property = IgnoreProperty.inherited
        #expect(try await engine.ignoreRules(in: .root, property: property) == nil)
        _ = try await fixture.svn(["propset", property.rawValue, "external.tmp", "."])
        let rules = "cache[0-9].log\r\ncopied.log\r\n?.tmp\r\nbuild output\r\nat@sign.txt"
        await withSvnError(.changedOnDisk) {
            try await engine.saveIgnoreRules(rules, replacing: nil, in: .root, property: property, cancelPendingAdditions: true)
        }
        #expect(try await engine.ignoreRules(in: .root, property: property) == "external.tmp\n")
        #expect(try await engine.status().entries.first { $0.relativePath == log }?.status == .added)

        try await engine.saveIgnoreRules(rules, replacing: "external.tmp\n", in: .root, property: property,
                                         cancelPendingAdditions: false)
        #expect(try await engine.status().entries.first { $0.relativePath == log }?.status == .added)
        let nextProject = try RelativePath("next-project")
        let nextLog = try RelativePath("next-project/nested/cache2.log")
        try FileManager.default.createDirectory(at: fixture.file(nextLog).deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: fixture.file(nextLog))
        try await engine.add([nextProject])

        let saved = "cache[0-9].log\ncopied.log\n?.tmp\nbuild output\nat@sign.txt\n"
        #expect(try await engine.ignoreRules(in: .root, property: property) == saved)
        try await engine.saveIgnoreRules(saved, replacing: saved, in: .root, property: property, cancelPendingAdditions: true)
        let entries = try await engine.status(includeIgnored: true).entries
        for path in [log, plain, generated, nextLog] {
            #expect(entries.first { $0.relativePath == path }?.status == .ignored)
        }
        #expect(entries.first { $0.relativePath == multibyte }?.status == .added)
        #expect(entries.first { $0.relativePath == copied }?.isCopied == true)
        #expect(entries.first { $0.relativePath == tracked }?.status == .modified)
        for path in [log, plain, multibyte, payload, tracked, copied, nextLog] {
            #expect(try Data(contentsOf: fixture.file(path)) == content)
        }
        let commit = await engine.commit(.init(paths: [.root], message: "fixture ignore rules", author: "fixture"))
        guard case .committed(let revision) = commit else { Issue.record("Root ignore rules did not commit: \(commit)"); return }
        let detail = try await engine.revision(revision)
        #expect(detail.entry.changedPaths.map(\.path) == ["/"])

        try await engine.saveIgnoreRules("", replacing: saved, in: .root, property: property, cancelPendingAdditions: false)
        #expect(try await engine.ignoreRules(in: .root, property: property) == nil)
        #expect(try await engine.status().entries.first { $0.relativePath == generated }?.status == .unversioned)
    }

    @Test func ignoringAPendingDirectoryWithACopyLeavesAllSelectedAdditionsIntact() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let engine = try makeWriteEngine(fixture)
        let directory = try RelativePath("added-directory")
        let other = try RelativePath("other.txt")
        let copied = try RelativePath(directory.value + "/copy.txt")
        try FileManager.default.createDirectory(at: fixture.file(directory), withIntermediateDirectories: false)
        try Data("other\n".utf8).write(to: fixture.file(other))
        try await engine.add([directory, other])
        _ = try await fixture.svn(["copy", "--", "at@sign.txt@", copied.value])
        let bytes = try Data(contentsOf: fixture.file(copied))

        await withSvnError(.changedOnDisk) {
            try await engine.ignore([directory, other].map { .init(path: $0, scope: .item, cancelsAddition: true) })
        }
        #expect(try await engine.ignoreRules(in: .root, property: .directory) == nil)
        let entries = try await engine.status().entries
        for path in [directory, other, copied] {
            #expect(entries.first { $0.relativePath == path }?.status == .added)
        }
        #expect(try Data(contentsOf: fixture.file(copied)) == bytes)
    }

    @Test func checkoutUpdateAndReverseMergeReportChangedItems() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log)
        let destination = fixture.sandbox.root.appendingPathComponent("new-checkout")
        let root = try await WorkingCopyEngine.checkout(.init(repository: fixture.repository, destination: destination,
                                                               revision: .number(1)), client: client)
        let engine = WorkingCopyEngine(root: root, id: UUID(), client: client)
        #expect(try await engine.info().revision == 1)
        let result = try await engine.update(to: .head)
        #expect(result.revision == 2)
        #expect(result.items.contains { $0.path.value == "docs/page0.md" && $0.action == .updated })
        #expect(result.items.contains { $0.path.value == "docs/page9.md" && $0.action == .added })
        #expect(result.items.contains { $0.path.value == "docs/page5.md" && $0.action == .deleted })
        let reverse = try await engine.reverseMerge(revision: 2)
        #expect(reverse.items.contains { $0.path.value == "docs/page9.md" && $0.action == .deleted })
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("docs/page5.md").path))
    }

    @Test func keepsLocalObstructionsWithoutSchedulingIncomingAdditionsForDeletion() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let engine = try makeWriteEngine(fixture)
        let other = fixture.root.appendingPathComponent("other", isDirectory: true)
        let assets = other.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets.appendingPathComponent("nested"), withIntermediateDirectories: true)
        for name in ["a.txt", "b.txt", "nested/c.txt"] {
            try Data("incoming \(name)\n".utf8).write(to: assets.appendingPathComponent(name))
        }
        _ = try await fixture.sandbox.svn(["add", "-q", "--", "assets"], in: other)
        _ = try await fixture.sandbox.svn(["commit", "-q", "-m", "incoming assets", "--", "assets"], in: other)
        let file = try RelativePath("docs/page9.md")
        let directory = try RelativePath("assets")
        let local: [String: String] = ["docs/page9.md": "local page\n", "assets/a.txt": "local a\n",
                                       "assets/nested/c.txt": "local c\n", "assets/u.txt": "only local\n"]
        try FileManager.default.createDirectory(at: fixture.workingCopy.appendingPathComponent("assets/nested"),
                                                withIntermediateDirectories: true)
        for (path, text) in local { try Data(text.utf8).write(to: fixture.workingCopy.appendingPathComponent(path)) }

        let result = try await engine.update(to: .head)
        #expect(result.items.contains { $0.path == file && $0.action == .conflicted })
        #expect(result.items.contains { $0.path == directory && $0.action == .conflicted })
        for path in [file, directory] {
            guard case let .tree(snapshot) = try await engine.conflictForResolution(at: path) else {
                Issue.record("Expected a tree conflict at \(path.value)"); return
            }
            #expect(snapshot.isLocalObstruction)
            await withSvnError(.conflicted) { try await engine.resolve(.init(path: path, choice: .tree(snapshot, .keepWorking))) }
            try await engine.resolve(.init(path: path, choice: .tree(snapshot, .keepLocalOverIncoming)))
        }

        let entries = try await engine.status().entries
        let states = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in entry.relativePath.map { ($0.value, entry.status) } })
        #expect(states["docs/page9.md"] == .modified)
        #expect(states["assets/a.txt"] == .modified)
        #expect(states["assets/nested/c.txt"] == .modified)
        #expect(states["assets/u.txt"] == .unversioned)
        #expect(states["assets/b.txt"] == nil)
        #expect(!entries.contains { $0.status == .deleted || $0.isTreeConflicted })
        #expect(!entries.contains { $0.relativePath?.value.contains(".svndock-local-") == true })
        for (path, text) in local {
            #expect(try String(contentsOf: fixture.workingCopy.appendingPathComponent(path), encoding: .utf8) == text)
        }
        #expect(try String(contentsOf: fixture.workingCopy.appendingPathComponent("assets/b.txt"), encoding: .utf8)
                == "incoming b.txt\n")
    }

    @Test func refusesToKeepLocalObstructionsWhoseNodeKindsDiffer() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let engine = try makeWriteEngine(fixture)
        let other = fixture.root.appendingPathComponent("other", isDirectory: true)
        let kinds = other.appendingPathComponent("kinds", isDirectory: true)
        try FileManager.default.createDirectory(at: kinds.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("incoming f\n".utf8).write(to: kinds.appendingPathComponent("f"))
        try Data("incoming g\n".utf8).write(to: kinds.appendingPathComponent("sub/g"))
        _ = try await fixture.sandbox.svn(["add", "-q", "--", "kinds"], in: other)
        _ = try await fixture.sandbox.svn(["commit", "-q", "-m", "incoming kinds", "--", "kinds"], in: other)
        let local = fixture.workingCopy.appendingPathComponent("kinds", isDirectory: true)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("f"), withIntermediateDirectories: true)
        try Data("local inside f\n".utf8).write(to: local.appendingPathComponent("f/x"))
        try Data("local sub\n".utf8).write(to: local.appendingPathComponent("sub"))
        let path = try RelativePath("kinds")

        _ = try await engine.update(to: .head)
        guard case let .tree(snapshot) = try await engine.conflictForResolution(at: path) else {
            Issue.record("Expected a tree conflict"); return
        }
        #expect(snapshot.isLocalObstruction)
        await withSvnError(.conflicted) { try await engine.resolve(.init(path: path, choice: .tree(snapshot, .keepLocalOverIncoming))) }
        let entries = try await engine.status().entries
        #expect(entries.contains { $0.relativePath == path && $0.isTreeConflicted })
        #expect(!entries.contains { $0.relativePath?.value.contains(".svndock-local-") == true })
        #expect(try String(contentsOf: local.appendingPathComponent("f/x"), encoding: .utf8) == "local inside f\n")
        #expect(try String(contentsOf: local.appendingPathComponent("sub"), encoding: .utf8) == "local sub\n")
    }

    @Test func reportsNodesThatUpdateSkipsWhileTheyRemainConflicted() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let engine = try makeWriteEngine(fixture)
        let page = try RelativePath("docs/page0.md")
        let first = try await engine.update(to: .head)
        #expect(first.items.contains { $0.path == page && $0.action == .conflicted })
        let other = fixture.root.appendingPathComponent("other", isDirectory: true)
        try Data("# page 0\n\nchanged upstream again\n".utf8).write(to: other.appendingPathComponent(page.value))
        _ = try await fixture.sandbox.svn(["commit", "-q", "-m", "second upstream edit"], in: other)
        let second = try await engine.update(to: .head)
        #expect(second.revision == 3)
        #expect(second.items.contains { $0.path == page && $0.action == .skipped })
    }

    @Test func relocatesABranchAfterTheOldAddressIsGoneAndPreservesLocalChanges() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let branchName = "fixture branch"
        let originalBranch = fixture.repository.appendingPathComponent(branchName)
        let docs = fixture.repository.appendingPathComponent("docs")
        _ = try await fixture.svn(["copy", "-m", "fixture branch", "--", docs.absoluteString + "@2", originalBranch.absoluteString])
        let runner = RelocationCompletionProbe()
        let client = try makeClient(fixture.sandbox, log: DefaultSvnLog(directory: fixture.sandbox.paths.logs), runner: runner)
        let destination = fixture.sandbox.root.appendingPathComponent("branch-copy")
        let localRoot = try await WorkingCopyEngine.checkout(.init(repository: originalBranch, destination: destination),
                                                             client: client)
        let engine = WorkingCopyEngine(root: localRoot, id: UUID(), client: client)
        let source = try await engine.info()
        let file = try RelativePath("page0.md")
        let added = try RelativePath("pending.txt")
        let bytes = Data("local fixture edit\n".utf8)
        try bytes.write(to: localRoot.appendingPathComponent(file.value))
        try bytes.write(to: localRoot.appendingPathComponent(added.value))
        try await engine.add([added])

        let moved = fixture.root.appendingPathComponent("relocated repo@fixture")
        try FileManager.default.moveItem(at: fixture.repository, to: moved)
        #expect(!FileManager.default.fileExists(atPath: fixture.repository.path))
        let foreign = try await Sandbox().fixture(.history, small: true)
        await withSvnError(.relocationRepositoryMismatch) { try await engine.relocate(to: foreign.repository) }
        await withSvnError(.relocationPathMismatch) { try await engine.relocate(to: moved.appendingPathComponent("docs")) }
        #expect(try await engine.info().url == source.url)

        try await engine.relocate(to: moved)
        let newAddress = try #require(try await engine.info().url)
        #expect(newAddress.path == moved.appendingPathComponent(branchName).path)
        #expect(try await engine.info().revision == source.revision)
        let final = fixture.root.appendingPathComponent("final repo")
        try FileManager.default.moveItem(at: moved, to: final)
        await runner.interruptNextRelocation()
        try await engine.relocate(to: final.appendingPathComponent(branchName), expecting: newAddress)
        #expect(await runner.didInterrupt)
        #expect(try await engine.info().url?.path == final.appendingPathComponent(branchName).path)
        #expect(try await engine.info().repositoryUUID == source.repositoryUUID)

        let entries = try await engine.status().entries
        #expect(entries.first { $0.relativePath == file }?.status == .modified)
        #expect(entries.first { $0.relativePath == added }?.status == .added)
        for path in [file, added] {
            #expect(try Data(contentsOf: localRoot.appendingPathComponent(path.value)) == bytes)
        }
        #expect(try await engine.update(to: .head).revision == source.revision)
        let outcome = await engine.commit(.init(paths: [file, added], message: "fixture relocated commit", author: "fixture"))
        guard case .committed(let revision) = outcome else { Issue.record("Relocated commit failed: \(outcome)"); return }
        #expect(try await engine.revision(revision).entry.changedPaths.map(\.path).sorted() ==
            ["/\(branchName)/page0.md", "/\(branchName)/pending.txt"])
    }

    @Test func hunkWritesAndUndoValidateExpectedBytesAndPreserveMetadata() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let engine = try makeWriteEngine(fixture)
        let path = try RelativePath("at@sign.txt")
        let file = fixture.file(path)
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        #expect(file.path.withCString { setxattr($0, "com.example.fixture", [0x76], 1, 0, 0) } == 0)
        let token = try await engine.revertHunk(.init(path: path, expected: original, range: 1..<2,
                                                      replacement: Data("1".utf8)))
        #expect(try Data(contentsOf: file) == Data("v1\n".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o640)
        #expect(file.path.withCString { getxattr($0, "com.example.fixture", nil, 0, 0, 0) } == 1)
        try await engine.undo(token)
        #expect(try Data(contentsOf: file) == original)
        await withSvnError(.changedOnDisk) { try await engine.undo(token) }
    }

    @Test func resolvesAllFourKindsAndRechecksTheWorkingCopy() async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let engine = try makeWriteEngine(fixture)
        let text = try RelativePath("src/Invoice.java")
        let source = try await engine.fileConflict(at: text)
        try await engine.resolve(.init(path: text, choice: .merged(source, result: try #require(source.mine.bytes))))
        try await engine.resolve(.init(path: RelativePath("assets/logo.bin"), choice: .accept(.theirsFull)))
        try await engine.resolve(.init(path: RelativePath("config/app.properties"), choice: .properties([
            .init(name: "owner", value: "team-merged")
        ])))
        try await engine.resolve(.init(path: RelativePath("src/Removed.java"), choice: .accept(.working)))
        let remaining = try await engine.status().entries
        #expect(!remaining.contains { $0.status == .conflicted || $0.propertyStatus == .conflicted || $0.isTreeConflicted })
        let property = try await fixture.svn(["propget", "--strict", "owner", "--", "config/app.properties"])
        #expect(property.standardOutputString == "team-merged")
    }

    @Test func preservesRepositoryCRLFAndRestoresExactWorkingBytes() async throws {
        struct Expected: Decodable { let contentChanged: [String] }
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let engine = try makeWriteEngine(fixture)
        let expected: Expected = try fixture.expected()
        let path = try RelativePath(try #require(expected.contentChanged.first))
        let working = try Data(contentsOf: fixture.file(path))
        let outcome = await engine.commit(.init(paths: [path], message: "preserve fixture line endings",
                                                author: "fixture", keepRepositoryLineEndings: true))
        guard case let .committed(revision) = outcome else { Issue.record("\(outcome)"); return }
        let committed = try await engine.content(of: .init(repositoryRoot: fixture.repository, path: path,
                                                             revision: .number(revision)))
        #expect(committed.contains(0x0d))
        #expect(committed.indices.filter { committed[$0] == 0x0a }.allSatisfy {
            $0 > committed.startIndex && committed[$0 - 1] == 0x0d
        })
        #expect(String(decoding: committed, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n") ==
                String(decoding: working, as: UTF8.self))
        let diff = try await fixture.svn(["diff", "--internal-diff", "-x", "-u", "-c", String(revision),
                                          "--", path.value])
        let lines = diff.standardOutput.split(separator: 0x0a).map { String(decoding: $0, as: UTF8.self) }
        #expect(lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count == 1)
        #expect(lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count == 1)
        #expect(try Data(contentsOf: fixture.file(path)) == working)
    }

    @Test func startupRecoversJournalAndRetainsBackupForAnExternalEdit() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let id = UUID()
        let engine = try makeWriteEngine(fixture, id: id)
        let uuid = try #require(try await engine.info().repositoryUUID)
        let journal = LineEndingJournal(directory: fixture.journal, workingCopyID: id, repositoryUUID: uuid,
                                        root: fixture.workingCopy)
        let recoverable = try RelativePath("at@sign.txt")
        let edited = try RelativePath("semi;colon.txt")
        let first = try Data(contentsOf: fixture.file(recoverable))
        let second = try Data(contentsOf: fixture.file(edited))
        _ = try journal.prepare(path: recoverable, original: first, replacement: Data("v2\r\n".utf8))
        _ = try journal.prepare(path: edited, original: second, replacement: Data("v2\r\n".utf8))
        let external = Data("external edit\n".utf8)
        try external.write(to: fixture.file(edited))
        let reopened = try makeWriteEngine(fixture, id: id)
        let recovered = try await reopened.recoverLineEndings()
        #expect(recovered.count == 2)
        #expect(recovered.first { $0.path == recoverable }?.outcome == .restored)
        let retained = try #require(recovered.first { $0.path == edited })
        #expect(retained.outcome == .backupRetained)
        #expect(try Data(contentsOf: #require(retained.backup)) == second)
        #expect(try Data(contentsOf: fixture.file(recoverable)) == first)
        #expect(try Data(contentsOf: fixture.file(edited)) == external)
        #expect(try await reopened.recoverLineEndings().isEmpty)
    }

    @Test(arguments: ["pre-commit", "post-commit"])
    func verifiesAnInterruptedTransaction(_ hook: String) async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let engine = try makeWriteEngine(fixture)
        let hooks = fixture.repository.appendingPathComponent("hooks")
        let hookFile = hooks.appendingPathComponent(hook)
        let fifo = hooks.appendingPathComponent("signal")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let script = """
        #!/bin/sh
        printf ready > "$(dirname "$0")/signal"
        exec /bin/sleep 30
        """
        try Data(script.utf8).write(to: hookFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hookFile.path)

        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let notification = Task {
            _ = try await ProcessRunner().run(.init(executableURL: URL(fileURLWithPath: "/bin/cat"),
                                                     arguments: [fifo.path], currentDirectoryURL: hooks)) { chunk in
                if chunk.stream == .standardOutput { signal.yield(()) }
            }
        }
        let path = try RelativePath("at@sign.txt")
        let request = CommitRequest(paths: [path], message: "interrupted fixture", author: "fixture")
        let commit = Task { await engine.commit(request) }
        defer { notification.cancel(); commit.cancel() }
        _ = try await firstEvent(in: events)
        commit.cancel()
        guard case .uncertain = await commit.value else { Issue.record("Expected uncertain transaction"); return }
        try await notification.value
        guard case .uncertain = await engine.commit(request) else {
            Issue.record("An unresolved request must not be sent again")
            return
        }
        let result = await engine.verifyUncertainCommit(request, since: 1)
        #expect(result == (hook == "post-commit" ? .committed(revision: 2) : .notCommitted))
    }

    @Test func sessionLoginEnablesAuthenticatedCheckoutHistoryAndCommit() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log)
        try await fixture.withSvnserve { repository in
            _ = try await client.login(at: repository, credentials: .init(username: "fixture", password: "fixture-password"),
                                       remember: false, directory: fixture.sandbox.root)
            let request = CheckoutRequest(repository: repository, destination: fixture.sandbox.root.appendingPathComponent("authenticated"))
            let root = try await WorkingCopyEngine.checkout(request, client: client)
            let engine = WorkingCopyEngine(root: root, id: UUID(), client: client)
            #expect(try await engine.log(.init()).entries.map(\.revision) == [1])
            let path = try RelativePath("at@sign.txt")
            try Data("authenticated edit\n".utf8).write(to: root.appendingPathComponent(path.value))
            let outcome = await engine.commit(.init(paths: [path], message: "session fixture"))
            guard case .committed(revision: 2) = outcome else { Issue.record("\(outcome)"); return }
            #expect(try await engine.log(.init()).entries.first?.author == "fixture")
        }
        let entries = await log.entries()
        let command = try #require(entries.first { $0.command == "commit" })
        #expect(command.arguments.contains("--password-from-stdin"))
        #expect(command.arguments.contains("<private file>"))
        #expect(!command.arguments.contains("fixture-password"))
    }
}

private actor RelocationCompletionProbe: ProcessRunning {
    private var interrupt = false
    private(set) var didInterrupt = false

    func interruptNextRelocation() { interrupt = true }

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        let result = try await ProcessRunner().run(invocation)
        if invocation.arguments.first == "relocate", result.succeeded, interrupt {
            interrupt = false
            didInterrupt = true
            throw CancellationError()
        }
        return result
    }
}

private actor UpgradeFixtureRunner: ProcessRunning {
    private var needsUpgrade = true

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        if invocation.arguments.first == "info", needsUpgrade {
            return .init(terminationStatus: 1, terminationReason: .exit, standardOutput: Data(),
                         standardError: Data("svn: E155036: Fixture format requires upgrade\n".utf8))
        }
        let result = try await ProcessRunner().run(invocation)
        if invocation.arguments.first == "upgrade", result.succeeded { needsUpgrade = false }
        return result
    }
}

private extension Fixture {
    func file(_ path: RelativePath) -> URL { workingCopy.appendingPathComponent(path.value) }
    var journal: URL { sandbox.paths.state.appendingPathComponent("eol-journal", isDirectory: true) }
}

private func makeWriteEngine(_ fixture: Fixture, id: UUID = UUID()) throws -> WorkingCopyEngine {
    try WorkingCopyEngine(root: fixture.workingCopy, id: id,
                          client: makeClient(fixture.sandbox, log: DefaultSvnLog(directory: fixture.sandbox.paths.logs)),
                          journalDirectory: fixture.journal)
}
