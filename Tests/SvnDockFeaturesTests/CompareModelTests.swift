import CompareKit
import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct CompareModelTests {
    @Test func readsBaseWhenTheSelectedPropertyChangeGainsTextEdits() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let path = ChangePath("docs/page3.md")
        _ = try await fixture.svn(["propset", "team", "example", "--", path.value])
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let compare = copy.changes.compare
        copy.changes.setSelection([path])
        await compare.waitForContent()
        guard case .properties = compare.content else {
            Issue.record("Expected only a property change before editing the file")
            return
        }

        try Data("# page 3\n\nnew line\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(path.value))
        await copy.refresh()
        await compare.waitForContent()
        let display = try #require(compare.display)
        #expect(display.columns.map(\.side) == [.base, .working])
        #expect(display.statistics.added == 1)
        #expect(display.statistics.removed == 1)
        #expect(copy.canRevertHunk)
        await copy.refresh()
        await compare.waitForContent()
        #expect(compare.display?.id == display.id)
    }

    @Test func comparesFixtureBytesAndReusesThemAcrossOptionsAndRefresh() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let log = TestSvnLog()
        let client = try makeClient(sandbox, log: log)
        let id = UUID()
        let engine = EngineReader(root: fixture.workingCopy, id: id, session: SvnSession { client }, cache: nil,
                                  journalDirectory: sandbox.paths.state.appendingPathComponent("eol-journal"))
        // Count reads owned by the comparison. The commit composer can also read BASE.
        let reader = SelectionReader(engine: engine)
        let app = AppModel(paths: sandbox.paths) { _, _ in reader }
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: id, path: fixture.workingCopy.path, name: "eol-noise", order: 0)])
        await app.start()
        let copy = try #require(app.selected)
        let changed = try #require(copy.changes.sections.first { $0.kind == .changes }?.rows.first { $0.status == .modified })
        copy.changes.setSelection([changed.path])
        let model = copy.changes.compare
        await model.waitForContent()
        let display = try #require(model.display)
        #expect(display.statistics.added == 1)
        #expect(display.statistics.removed == 1)
        #expect(display.lineEndingsDiffer)
        #expect(display.columns.count == 2)
        #expect(display.columns.flatMap(\.cells).contains { !$0.inline.isEmpty })
        #expect(display.columns[0].cells.contains { if case .fold = $0.kind { true } else { false } })
        let commands = await log.commands
        #expect(await reader.baseReads == 1)
        #expect(commands.count { $0 == "cat" } == 1)

        var options = app.comparisonOptions
        options.ignoreLineEndings = false
        app.setComparisonOptions(options)
        await model.waitForContent()
        let exact = try #require(model.display)
        #expect(exact.statistics.added == exact.working?.lines.count)
        #expect(exact.statistics.removed == exact.base?.lines.count)
        #expect(await log.commands == commands)
        for _ in 0..<3 { await copy.refresh(); await model.waitForContent() }
        #expect(model.display?.id == exact.id)
        #expect(await reader.baseReads == 1)

        let file = fixture.workingCopy.appendingPathComponent(changed.path.value)
        let updated = try Data(contentsOf: file) + Data("// another local edit\n".utf8)
        try updated.write(to: file, options: .atomic)
        await copy.refresh()
        await model.waitForContent()
        #expect(model.display?.id != exact.id)
        #expect(model.display?.working?.lines.last == "// another local edit")
        #expect(await reader.baseReads == 1)

        let previous = try #require(model.display)
        let noise = try #require(copy.changes.sections.first { $0.kind == .lineEndings }?.rows.first)
        copy.changes.setSelection([noise.path])
        #expect(model.display == nil)
        #expect(model.layoutDisplay?.id == previous.id)
        await model.waitForContent()
        #expect(model.row?.path == noise.path)
        #expect(model.display?.id != previous.id)
    }

    @Test func cancelsNineteenObsoleteReadsAndShowsOnlyTheTwentiethSelection() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let entry = RegisteredWorkingCopy(id: UUID(), path: fixture.workingCopy.path, name: "eol-noise", order: 0)
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([entry])
        let client = try makeClient(sandbox, log: TestSvnLog())
        let engine = EngineReader(root: fixture.workingCopy, id: entry.id, session: SvnSession { client }, cache: nil,
                                  journalDirectory: sandbox.paths.state.appendingPathComponent("eol-journal"))
        let (starts, started) = AsyncStream<ChangePath>.makeStream()
        let (cancellations, cancelled) = AsyncStream<ChangePath>.makeStream()
        let probe = SelectionReader(engine: engine, started: started, cancelled: cancelled)
        let app = AppModel(paths: sandbox.paths) { _, _ in probe }
        await app.start()
        let copy = try #require(app.selected)
        let paths = try #require(copy.changes.sections.first { $0.kind == .lineEndings }?.rows.prefix(20).map(\.path))
        try #require(paths.count == 20)
        let final = try #require(paths.last)
        await probe.allowCompletion(of: final)
        var startsIterator = starts.makeAsyncIterator()
        var cancelledIterator = cancellations.makeAsyncIterator()
        let model = copy.changes.compare
        for (index, path) in paths.enumerated() {
            copy.changes.setSelection([path])
            #expect(await startsIterator.next() == path)
            if index > 0 { #expect(await cancelledIterator.next() == paths[index - 1]) }
            if path != final {
                #expect(model.display == nil)
                #expect(model.row?.path == path)
            }
        }
        await model.waitForContent()
        #expect(model.row?.path == final)
        #expect(model.display?.lineEndingsOnly == true)
        #expect(model.display?.base?.lines.contains { $0.contains(final.name.dropLast(5)) } == true)
        print("M1 rapid file selection: 20 requests, 19 cancelled reads, only the final result displayed")
    }

    @Test func rendersDeletedFilesDirectoriesUnversionedTextAndOversizedContent() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.incoming)
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: UUID(), path: fixture.workingCopy.path, name: "incoming", order: 0)])
        _ = try await fixture.svn(["delete", "--", "docs/page5.md"])
        let unversioned = fixture.workingCopy.appendingPathComponent("scratch.txt")
        try Data("未纳管的夹具文本\n".utf8).write(to: unversioned)
        let large = fixture.workingCopy.appendingPathComponent("large.bin")
        let bytes = 8 * 1_024 * 1_024 + 1
        try Data(repeating: 0, count: bytes).write(to: large)

        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let copy = try #require(app.selected)
        let model = copy.changes.compare
        copy.changes.setSelection([ChangePath("docs/page5.md")])
        await model.waitForContent()
        #expect(model.display?.columns.map(\.side) == [.base])
        #expect(model.display?.base?.lines.first == "# page 5")

        copy.changes.setSelection([ChangePath("scratch.txt")])
        await model.waitForContent()
        #expect(model.display?.columns.map(\.side) == [.working])
        #expect(model.display?.working?.lines.first == "未纳管的夹具文本")

        copy.changes.setSelection([ChangePath("large.bin")])
        await model.waitForContent()
        guard case let .oversized(count, nil) = model.content else {
            Issue.record("Expected the size limit before opening the binary file")
            return
        }
        #expect(count == bytes)
        model.loadLargeFile()
        await model.waitForContent()
        guard case let .binary(nil, file) = model.content else {
            Issue.record("Expected explicit loading to reach the binary branch")
            return
        }
        #expect(file?.bytes?.count == bytes)

        _ = try await fixture.svn(["delete", "--force", "--", "docs"])
        await copy.refresh()
        copy.changes.setSelection([ChangePath("docs")])
        await model.waitForContent()
        guard case let .directory(directory) = model.content else {
            Issue.record("Expected scheduled deletion of a directory to show its scope")
            return
        }
        #expect(directory.changedItems == 6)
    }
}

private actor SelectionReader: CopyReader, ContentReading {
    private let engine: EngineReader
    private let started: AsyncStream<ChangePath>.Continuation?
    private let cancelled: AsyncStream<ChangePath>.Continuation?
    private var allowed: ChangePath?
    private var waiting: [ChangePath: CheckedContinuation<ComparedFile, Never>] = [:]
    private(set) var baseReads = 0

    init(engine: EngineReader, started: AsyncStream<ChangePath>.Continuation? = nil,
         cancelled: AsyncStream<ChangePath>.Continuation? = nil) {
        self.engine = engine
        self.started = started
        self.cancelled = cancelled
    }

    func allowCompletion(of path: ChangePath) { allowed = path }
    func readStatus(includeIgnored: Bool) async throws -> CopyScan { try await engine.readStatus(includeIgnored: includeIgnored) }
    func classify(_ scan: CopyScan) async throws -> CopyClassification { try await engine.classify(scan) }
    func readIncoming() async throws -> IncomingStatus { try await engine.readIncoming() }
    func readKind(_ path: ChangePath) async throws -> CompareTarget.Kind { try await engine.readKind(path) }
    func readDescendantCount(_ path: ChangePath) async throws -> Int { try await engine.readDescendantCount(path) }
    func readProperties(_ target: CompareTarget, mimeOnly: Bool) async throws -> [ComparedProperty] {
        try await engine.readProperties(target, mimeOnly: mimeOnly)
    }
    func readPatch(_ path: ChangePath) async throws -> Data { try await engine.readPatch(path) }

    func readBase(_ target: CompareTarget, limit: Int?) async throws -> ComparedFile {
        baseReads += 1
        let path = target.row.path
        guard let started else { return try await engine.readBase(target, limit: limit) }
        if path == allowed {
            started.yield(path)
            return try await engine.readBase(target, limit: limit)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting[path] = continuation
                started.yield(path)
            }
        } onCancel: {
            Task { await self.finishObsoleteRead(path) }
        }
    }

    private func finishObsoleteRead(_ path: ChangePath) {
        let data = Data("obsolete".utf8)
        waiting.removeValue(forKey: path)?.resume(returning: .init(bytes: data, byteCount: data.count, modifiedAt: nil))
        cancelled?.yield(path)
    }
}
