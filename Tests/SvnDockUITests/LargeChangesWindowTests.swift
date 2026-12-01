import AppKit
import Observation
@testable import SvnDockFeatures
import SvnDockShared
import SvnKit
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct LargeChangesWindowTests {
    @Test func hundredThousandChangesStayVirtualizedWithinMainActorBudget() async throws {
        let sandbox = try Sandbox()
        let registration = RegisteredWorkingCopy(id: UUID(), path: sandbox.root.path, name: "Large status fixture", order: 0)
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([registration])
        let reader = await LargeStatusFixture.make()
        let app = AppModel(paths: sandbox.paths) { _, _ in reader }
        await app.start()
        let copy = try #require(app.selected)
        let model = copy.changes
        let coordinator = ChangesOutline.Coordinator(copy: copy)
        coordinator.measuresPresentationWork = true
        let scroll = coordinator.makeScrollView()
        let window = WindowSnapshot(nativeContent: scroll, appearance: .light,
                                    size: .init(width: DesignMetrics.contentIdeal, height: DesignMetrics.windowMinimum.height))
        defer { window.close() }
        let table = try #require(scroll.documentView as? ChangesOutlineTable)
        let originalTable = table

        func installProjection() {
            coordinator.update(model.outline, phase: model.phase, selection: model.selection, expansion: model.expansion,
                               tree: false, sectionReveal: model.pendingSectionReveal, checksEnabled: model.acceptsDraftEdits,
                               onFocusChanged: { _ in })
        }

        func timed(_ work: () -> Void) -> Duration {
            let start = ContinuousClock.now
            work()
            return start.duration(to: .now)
        }

        installProjection()
        await window.layoutContent()
        #expect(model.counts?.unversioned == 100_000)
        #expect(table.numberOfRows == 1)
        let heartbeat = MainActorHeartbeat()
        await reader.changeOneEntry()
        await model.refresh().value
        coordinator.resetCellWork()
        let nativeRefresh = timed(installProjection)
        await window.layoutContent()
        let refresh = coordinator.updateWork + coordinator.cellWork
        #expect(model.counts?.unversioned == 99_999)

        try await filter("file-99999.txt", in: model)
        coordinator.resetCellWork()
        let nativeFilter = timed(installProjection)
        await window.layoutContent()
        let focused = coordinator.updateWork + coordinator.cellWork
        #expect(table.numberOfRows == 2)
        try await filter("", in: model)
        installProjection()
        let group = try #require(model.outline.node(.section(.unversioned)))
        let children = coordinator.outlineView(table, numberOfChildrenOfItem: group)
        #expect(children == 99_999)
        // AppKit builds its index for the expanded section. Time the same first-party
        // data source calls directly and record the native operation separately.
        let lookup = timed {
            for index in 0..<children {
                let child = coordinator.outlineView(table, child: index, ofItem: group)
                _ = coordinator.outlineView(table, isItemExpandable: child)
                _ = coordinator.outlineView(table, heightOfRowByItem: child)
            }
        }
        let cellsBeforeExpand = coordinator.createdCells
        coordinator.resetCellWork()
        let nativeExpand = timed { table.expandItem(group) }
        #expect(table.numberOfRows == 100_002)
        #expect(model.expansion[.section(.unversioned)] == true)
        await window.layoutContent()
        let expand = lookup + coordinator.cellWork
        coordinator.resetCellWork()
        let nativeBottom = timed { table.scrollRowToVisible(table.numberOfRows - 1) }
        await window.layoutContent()
        let bottom = nativeBottom + coordinator.cellWork
        let visible = table.rows(in: scroll.documentVisibleRect)
        #expect(NSMaxRange(visible) == table.numberOfRows)
        let cells = table.descendants(of: OutlineCellView.self).count
        #expect(cells <= visible.length * 2 + 8)
        #expect(coordinator.createdCells - cellsBeforeExpand <= visible.length * 3 + 8)
        #expect(scroll.documentView === originalTable)
        let longest = try #require(await heartbeat.stop())
        if PerformanceBudget.isIsolated {
            #expect(refresh <= .milliseconds(50))
            #expect(focused <= .milliseconds(50))
            #expect(expand <= .milliseconds(50))
            #expect(bottom <= .milliseconds(50))
        }
        print("M6 100,000 statuses: refresh \(refresh), filter \(focused), expand \(expand), "
              + "scroll to bottom \(bottom); \(cells) cells for \(visible.length) visible rows; longest gap \(longest)")
        print("M6 native outline calls: refresh \(nativeRefresh), filter \(nativeFilter), expand \(nativeExpand), scroll \(nativeBottom)")
    }

    private func filter(_ query: String, in model: ChangesModel) async throws {
        let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        withObservationTracking { _ = model.outline.id } onChange: { changes.continuation.yield(()) }
        model.setFilter(query)
        try await firstEvent(in: changes.stream)
        #expect(model.outline.filter == query)
    }
}

private actor LargeStatusFixture: CopyReader {
    private var entries: [StatusEntry]

    init(_ entries: [StatusEntry]) { self.entries = entries }

    @concurrent static func make() async -> LargeStatusFixture {
        let entries = (0..<100_000).map { index in
            let serial = String(index)
            let name = "file-" + String(repeating: "0", count: 5 - serial.count) + serial + ".txt"
            return StatusEntry(path: name, kind: .file, status: .unversioned)
        }
        return LargeStatusFixture(entries)
    }

    func changeOneEntry() {
        entries[0] = .init(path: entries[0].path, kind: .file, status: .added)
    }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        .init(info: .init(branch: nil, revision: 1, repositoryURL: nil), status: .init(entries: entries, scannedAt: .now))
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification { .init(natures: [:], cache: .init()) }

    func readIncoming() async throws -> IncomingStatus { .init(count: 0, checkedAt: .now) }
}
