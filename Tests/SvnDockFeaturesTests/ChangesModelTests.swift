import Foundation
import Observation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct ChangesModelTests {
    @Test func fullFixturePreservesChangesAndMeetsRefreshBudget() async throws {
        let sandbox = try Sandbox()
        async let noisy = sandbox.fixture(.eolNoise)
        async let behind = sandbox.fixture(.incoming)
        let (noise, incoming) = try await (noisy, behind)
        let registrations = [
            RegisteredWorkingCopy(id: UUID(), path: noise.workingCopy.path, name: "eol-noise", order: 0),
            RegisteredWorkingCopy(id: UUID(), path: incoming.workingCopy.path, name: "incoming", order: 1)
        ]
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        let log = TestSvnLog()
        let client = try makeClient(sandbox, log: log)
        let app = AppModel(paths: sandbox.paths, client: client)
        let clock = ContinuousClock()
        let heartbeat = MainActorHeartbeat()
        let (registered, announceRegistry) = AsyncStream<Bool>.makeStream()
        withObservationTracking { _ = app.loadState } onChange: { announceRegistry.yield(true) }
        let coldStart = clock.now
        try await registry.save(registrations)
        let firstStartup = Task { await app.start() }
        _ = try await firstEvent(in: registered)
        let copy = try #require(app.selected)
        while copy.phase != .failed && (copy.counts == nil || copy.isRefreshing) {
            let (changed, announce) = AsyncStream<Bool>.makeStream()
            withObservationTracking {
                _ = copy.counts
                _ = copy.phase
            } onChange: {
                announce.yield(true)
            }
            _ = try await firstEvent(in: changed)
        }
        let cold = coldStart.duration(to: clock.now)
        if PerformanceBudget.isIsolated { #expect(cold <= .seconds(4)) }
        try assertEOLSections(copy)
        await firstStartup.value
        let logAfterCold = await log.commands
        #expect(logAfterCold.contains("diff"))
        let selected = try #require(copy.changes.sections.first { $0.kind == .changes }?.rows.first?.path)
        let selectedNode = ChangeNodeID.path(selected)
        let anchor = ChangeScrollAnchor(node: selectedNode, offset: 9)
        copy.changes.setSelection([selected])
        copy.changes.setExpanded(.section(.unversioned), to: false)
        copy.changes.rememberScroll(anchor)
        let sameOutline = copy.changes.outline.id

        for _ in 0..<3 {
            let refresh = copy.changes.refresh()
            #expect(copy.isRefreshing)
            #expect(copy.changes.outline.id == sameOutline)
            #expect(copy.changes.sections.count == 3)
            await refresh.value
            try assertEOLSections(copy)
            #expect(copy.changes.outline.id == sameOutline)
            #expect(copy.changes.selection == [selected])
            #expect(copy.changes.expansion[.section(.unversioned)] == false)
            #expect(copy.changes.scrollAnchor == anchor)
        }
        #expect(await log.commands.dropFirst(logAfterCold.count).allSatisfy { $0 != "diff" })

        let other = try #require(app.workingCopies.last)
        let otherPath = try #require(other.changes.sections.first { $0.kind == .changes }?.rows.first?.path)
        other.setMode(.history)
        other.changes.setSelection([otherPath])
        await copy.changes.compare.waitForContent()
        // Measure switching between cached views after the normal initial history load.
        await other.history.refresh()?.value
        #expect(!other.history.revisions.isEmpty)
        await other.changes.refresh().value
        await copy.waitForCommitOptions()
        await other.waitForCommitOptions()
        let beforeSwitch = await log.commands.count
        for _ in 0..<3 {
            app.select(other.id)
            #expect(app.selected?.mode == .history)
            #expect(app.selected?.changes.selection == [otherPath])
            app.select(copy.id)
            #expect(app.selected?.mode == .changes)
            #expect(app.selected?.changes.selection == [selected])
        }
        await copy.waitForSavedState()
        await other.waitForSavedState()
        #expect(!copy.isRefreshing)
        #expect(!other.isRefreshing)
        let switchCommands = await log.commands.dropFirst(beforeSwitch)
        #expect(switchCommands.isEmpty)

        let reopened = AppModel(paths: sandbox.paths, client: client)
        let (ready, notify) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        withObservationTracking { _ = reopened.loadState } onChange: { notify.yield(true) }
        let warmStart = clock.now
        let startup = Task { await reopened.start() }
        _ = try await firstEvent(in: ready)
        let warm = warmStart.duration(to: clock.now)
        let restored = try #require(reopened.selected)
        try assertEOLSections(restored)
        #expect(restored.changes.selection == [selected])
        #expect(restored.changes.expansion[.section(.unversioned)] == false)
        #expect(restored.changes.scrollAnchor == anchor)
        #expect(reopened.workingCopies.last?.mode == .history)
        await startup.value
        let warmValidated = warmStart.duration(to: clock.now)
        let reopening = await log.commands.dropFirst(beforeSwitch)
        if PerformanceBudget.isIsolated { #expect(warm <= .seconds(1)) }
        #expect(reopening.contains("status"))
        #expect(!reopening.contains("diff"))

        let longest = try #require(await heartbeat.stop())
        if PerformanceBudget.isIsolated { #expect(longest <= .milliseconds(50)) }
        print("M1 eol-noise: cold \(cold); restored \(warm); revalidated \(warmValidated); longest main-actor gap \(longest)")
        print("M1 eol-noise: warm classification processes \(reopening.count { $0 == "diff" }); fresh switch processes \(switchCommands.count)")
    }

    @Test func groupsNoiseAndMissingRootsAndCompactsOnlyDirectoryChains() throws {
        let entries: [StatusEntry] = [
            .init(path: "app/src/core/a.swift", kind: .file, status: .modified),
            .init(path: "app/src/core/b.swift", kind: .file, status: .replaced),
            .init(path: "app/src/core/c.swift", kind: .file, status: .modified),
            .init(path: "conflict.txt", kind: .file, status: .normal, propertyStatus: .conflicted),
            .init(path: "tmp", kind: .directory, status: .unversioned),
            .init(path: "tmp/a", kind: .file, status: .unversioned),
            .init(path: "lib/vendor", kind: .directory, status: .missing),
            .init(path: "lib/vendor/pkg/module.py", kind: .file, status: .missing),
            .init(path: "pending.txt", kind: .file, status: .missing),
            .init(path: "build.log", kind: .file, status: .ignored)
        ]
        let scan = CopyScan(info: .init(branch: "trunk", revision: 7, repositoryURL: nil),
                            status: .init(entries: entries, scannedAt: .now))
        let natures = [try RelativePath("app/src/core/a.swift"): ChangeNature.whitespaceOnly,
                       try RelativePath("app/src/core/c.swift"): .lineEndingsOnly]
        let data = ChangesData(scan, natures: natures, provisional: false)
        let view = data.project(options: .init(style: .tree), filter: "")
        #expect(view.sections.map(\.kind) == [.conflicts, .changes, .lineEndings, .unversioned, .missing])
        #expect(view.sections.first { $0.kind == .unversioned }?.rows.map(\.path.value) == ["tmp"])
        #expect(view.sections.first { $0.kind == .missing }?.rows.map(\.path.value) == ["lib/vendor", "pending.txt"])
        let changeTree = try #require(view.roots.first { $0.id == .section(.changes) })
        #expect(changeTree.children.count == 1)
        let directory = try #require(changeTree.children.first)
        guard case let .row(folder) = directory.content else {
            Issue.record("Expected a directory row")
            return
        }
        #expect(folder.name == "app/src/core")
        #expect(directory.children.count == 2)
        #expect(view.sections.first { $0.kind == .changes }?.rows.first?.whitespaceOnly == true)

        let filtered = data.project(options: .init(showIgnored: true), filter: "BUILD.LOG")
        #expect(filtered.sections.map(\.kind) == [.ignored])
        #expect(filtered.sections.first?.count == 1)
    }

    @Test func projectsUncheckedRowsWhileTheFirstClassificationRuns() async throws {
        let sandbox = try Sandbox()
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: UUID(), path: sandbox.root.path, name: "Fixture", order: 0)])
        let path = try RelativePath("candidate.txt")
        let (calls, notify) = AsyncStream<Int>.makeStream()
        let reader = ClassificationGate(path: path, notify: notify)
        let app = AppModel(paths: sandbox.paths) { _, _ in reader }
        let startup = Task { await app.start() }
        defer { Task { await reader.open() } }

        #expect(try await firstEvent(in: calls) == 1)
        let model = try #require(app.selected?.changes)
        #expect(model.phase == .classifying)
        #expect(model.counts == nil)
        let provisional = try #require(model.outline.roots.first?.children.first)
        guard case let .row(candidate) = provisional.content else {
            Issue.record("Expected a pending file row")
            return
        }
        #expect(candidate.mark == .unchecked)
        #expect(model.sections.first?.kind == .changes)
        model.setSelection([.init(path.value)])
        await reader.release()
        await startup.value
        #expect(model.counts?.lineEndings == 1)
        #expect(model.sections.first?.kind == .lineEndings)
        #expect(model.selection == [.init(path.value)])

        let refresh = model.refresh()
        #expect(try await firstEvent(in: calls) == 2)
        #expect(model.phase == .classifying)
        #expect(model.sections.first?.kind == .lineEndings)
        await reader.release()
        await refresh.value
        #expect(model.selection == [.init(path.value)])
        #expect(model.phase == .idle)
    }

    private func assertEOLSections(_ copy: WorkingCopyModel) throws {
        let sections = copy.changes.sections
        #expect(sections.map(\.kind) == [.changes, .lineEndings, .unversioned])
        let actual = try #require(sections.first)
        #expect(actual.rows.count { $0.status == .modified } == 4)
        #expect(actual.rows.count { $0.status == .added } == 1)
        #expect(actual.count == 5)
        #expect(sections.first { $0.kind == .lineEndings }?.count == 1_970)
        #expect(sections.first { $0.kind == .unversioned }?.count == 1)
        #expect(copy.counts?.changes == 5)
        #expect(copy.changes.expansion[.section(.lineEndings)] == nil)
    }
}

private actor ClassificationGate: CopyReader {
    private let path: RelativePath
    private let notify: AsyncStream<Int>.Continuation
    private var approvals: [CheckedContinuation<Void, Never>] = []
    private var calls = 0
    private var opened = false

    init(path: RelativePath, notify: AsyncStream<Int>.Continuation) {
        self.path = path
        self.notify = notify
    }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        let entry = StatusEntry(path: path.value, kind: .file, status: .modified, revision: 1)
        return .init(info: .init(branch: "trunk", revision: 1, repositoryURL: nil),
                     status: .init(entries: [entry], scannedAt: .now))
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification {
        calls += 1
        notify.yield(calls)
        if !opened { await withCheckedContinuation { approvals.append($0) } }
        return .init(natures: [path: .lineEndingsOnly], cache: .init())
    }

    func readIncoming() async throws -> IncomingStatus { .init(count: 0, checkedAt: .now) }

    func release() { if !approvals.isEmpty { approvals.removeFirst().resume() } }

    func open() {
        opened = true
        for approval in approvals { approval.resume() }
        approvals.removeAll()
    }
}
