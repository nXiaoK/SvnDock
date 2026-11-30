import AppKit
import Foundation
import Observation
import SvnDockFeatures
import SvnDockShared
@testable import SvnDockUI
import SwiftUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct MainWindowTests {
    @Test func emptyWindow() async throws {
        let sandbox = try Sandbox()
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        #expect(app.workingCopies.isEmpty)
        #expect(app.selectedID == nil)
        for appearance in WindowSnapshot.Appearance.allCases {
            let snapshot = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { snapshot.close() }
            try await snapshot.save("main-empty")
            try assertColumns(snapshot)
        }
    }

    @Test func sidebarWithFixtureCounts() async throws {
        let sandbox = try Sandbox()
        let app = try await fixtureApp(sandbox, start: false)
        try await assertRefreshPerformance(app)
        let incoming = try #require(app.workingCopies.first { $0.name == "incoming" })
        let conflicts = try #require(app.workingCopies.first { $0.name == "conflicts" })
        #expect(app.workingCopies.map(\.name) == ["eol-noise", "conflicts", "incoming", "missing"])
        #expect(app.selected?.counts?.changes == 5)
        #expect(conflicts.counts?.conflicts == 4)
        await incoming.checkServer().value
        #expect(incoming.incoming?.count == 3)
        #expect(app.selected?.mode == .changes)
        let copy = try #require(app.selected)
        for appearance in WindowSnapshot.Appearance.allCases {
            await copy.changes.setStyle(.flat)?.value
            copy.changes.setExpanded(.section(.lineEndings), to: false)
            copy.changes.setSelection([])
            copy.changes.rememberScroll(nil)
            let snapshot = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { snapshot.close() }
            try await snapshot.save("main-sidebar")
            try assertColumns(snapshot)
            let toolbar = try #require(snapshot.window.toolbar)
            #expect(toolbar.items.count >= 5)
            #expect(snapshot.window.title == "eol-noise")
            #expect(snapshot.window.subtitle.contains("r1"))
            try await assertAndCaptureChanges(copy, in: snapshot, appearance: appearance)
            if appearance == .dark { try await assertReclassifiedSelection(copy, sandbox: sandbox, in: snapshot) }
            snapshot.window.setFrame(NSRect(origin: snapshot.window.frame.origin, size: DesignMetrics.windowMinimum),
                                     display: true)
            await snapshot.layout()
            try assertColumns(snapshot)
        }
    }

    private func assertRefreshPerformance(_ app: AppModel) async throws {
        let window = WindowSnapshot(RefreshOutline(app: app), appearance: .light, orderForCapture: false)
        defer { window.close() }
        await window.layoutContent()
        await app.start()
        let copy = try #require(app.selected)
        copy.changes.setExpanded(.section(.lineEndings), to: true)
        await window.layoutContent()
        let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
        let scroll = try #require(outline.enclosingScrollView)
        #expect(outline.numberOfRows == 1_979)
        #expect(!window.window.isVisible)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: 150).minY + 7))
        scroll.reflectScrolledClipView(scroll.contentView)
        await window.layoutContent()
        let heartbeat = MainActorHeartbeat()
        let refresh = copy.changes.refresh()
        #expect(copy.isRefreshing)
        #expect(outline.isEnabled)
        let initialOrigin = scroll.documentVisibleRect.origin
        scroll.contentView.scroll(to: NSPoint(x: 0, y: initialOrigin.y + DesignMetrics.fileRowHeight))
        scroll.reflectScrolledClipView(scroll.contentView)
        let origin = scroll.documentVisibleRect.origin
        #expect(origin.y > initialOrigin.y)
        await refresh.value
        await window.layoutContent()
        let maxGap = try #require(await heartbeat.stop())
        if PerformanceBudget.isIsolated { #expect(maxGap <= .milliseconds(50)) }
        #expect(scroll.documentVisibleRect.origin == origin)
        print("M1 native outline during refresh: longest main-actor gap \(maxGap)")
    }

    private func assertAndCaptureChanges(_ copy: WorkingCopyModel, in snapshot: WindowSnapshot,
                                         appearance: WindowSnapshot.Appearance) async throws {
        let content = try #require(snapshot.window.contentView)
        let outline = try #require(content.descendants(of: ChangesOutlineTable.self).first)
        #expect(outline.numberOfRows == 9)
        #expect(outline.allowsMultipleSelection)
        let viewport = try #require(outline.enclosingScrollView)
        #expect(viewport.frame.height + DesignMetrics.composerMinimumHeight <= content.bounds.height)
        #expect(outline.rect(ofRow: 0).height == DesignMetrics.sectionHeight)
        #expect(outline.rect(ofRow: 1).height == DesignMetrics.fileRowHeight)
        let actualSection = try #require(outline.item(atRow: 0))
        let endingsSection = try #require(outline.item(atRow: 6))
        #expect(outline.isItemExpanded(actualSection))
        #expect(!outline.isItemExpanded(endingsSection))

        let firstModified = try #require(copy.changes.sections.first?.rows.first { $0.status == .modified })
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        #expect(copy.changes.selection == [firstModified.path])
        await copy.changes.compare.waitForContent()
        try await snapshot.save("changes-eol-noise")

        outline.expandItem(endingsSection)
        await snapshot.layout()
        #expect(copy.changes.expansion[.section(.lineEndings)] == true)
        #expect(outline.numberOfRows == 1_979)
        #expect(content.descendants(of: OutlineCellView.self).count < 100)
        try await snapshot.save("changes-eol-expanded")

        if appearance == .light {
            let scroll = try #require(outline.enclosingScrollView)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: 150).minY + 7))
            scroll.reflectScrolledClipView(scroll.contentView)
            await snapshot.layout()
            let anchor = try #require(copy.changes.scrollAnchor)
            let origin = scroll.documentVisibleRect.origin
            let unchangedItem = try #require(outline.item(atRow: 150) as AnyObject?)
            await copy.refresh()
            await snapshot.layout()
            #expect(copy.changes.scrollAnchor == anchor)
            #expect(scroll.documentVisibleRect.origin == origin)
            #expect(outline.item(atRow: 150) as AnyObject? === unchangedItem)
            #expect(outline.selectedRow == 2)

            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            let nextFile = try #require(copy.changes.sections.first?.rows.dropFirst(2).first)
            let refresh = copy.changes.refresh()
            #expect(copy.isRefreshing)
            outline.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
            #expect(copy.changes.selection == [nextFile.path])
            await refresh.value
            await snapshot.layout()
            #expect(outline.selectedRow == 3)
            #expect(copy.changes.selection == [nextFile.path])
            outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            try await filter(copy.changes, to: "NewFeature", in: snapshot)
            #expect(outline.numberOfRows == 2)
            #expect(copy.changes.selection == [firstModified.path])
            #expect(outline.selectedRow == -1)
            try await filter(copy.changes, to: "", in: snapshot)
            #expect(outline.numberOfRows == 1_979)
            #expect(outline.selectedRow == 2)

            let noise = try #require(copy.changes.sections.first { $0.kind == .lineEndings }?.rows.first)
            let noiseGroup = try #require(outline.item(atRow: 6))
            outline.selectRowIndexes(IndexSet(integer: 7), byExtendingSelection: false)
            outline.collapseItem(noiseGroup)
            await snapshot.layout()
            #expect(copy.changes.selection == [noise.path])
            #expect(outline.selectedRow == -1)
            outline.expandItem(noiseGroup)
            await snapshot.layout()
            #expect(outline.selectedRow == 7)
            outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        }

        let visibleEndingsSection = try #require(outline.item(atRow: 6))
        outline.collapseItem(visibleEndingsSection)
        await copy.changes.setStyle(.tree)?.value
        await snapshot.layout()
        #expect(copy.changes.expansion[.section(.lineEndings)] == false)
        #expect(outline.indentationPerLevel == DesignMetrics.medium)
        let scroll = try #require(outline.enclosingScrollView)
        #expect(outline.tableColumns[0].width <= scroll.contentSize.width)
        #expect(outline.numberOfRows < 20)
        #expect(outline.selectedRow >= 0)
        #expect(copy.changes.selection == [firstModified.path])
        await copy.changes.compare.waitForContent()
        try await snapshot.save("changes-tree")
    }

    private func assertReclassifiedSelection(_ copy: WorkingCopyModel, sandbox: Sandbox,
                                             in snapshot: WindowSnapshot) async throws {
        let content = try #require(snapshot.window.contentView)
        let outline = try #require(content.descendants(of: ChangesOutlineTable.self).first)
        let noise = try #require(copy.changes.sections.first { $0.kind == .lineEndings }?.rows.first)
        await copy.changes.setStyle(.flat)?.value
        copy.changes.setExpanded(.section(.lineEndings), to: true)
        copy.changes.setSelection([noise.path])
        await snapshot.layout()
        #expect(outline.selectedRow == 7)

        let file = copy.localURL.appendingPathComponent(noise.path.value).resolvingSymlinksInPath()
        try #require(file.pathComponents.starts(with: sandbox.root.pathComponents))
        var bytes = try Data(contentsOf: file)
        bytes.append(Data("// fixture content change\n".utf8))
        try bytes.write(to: file, options: .atomic)
        await copy.refresh()
        await snapshot.layout()
        #expect(copy.counts?.changes == 6)
        #expect(copy.counts?.lineEndings == 1_969)
        #expect(copy.changes.selection == [noise.path])
        #expect(outline.selectedRow == 2)
    }

    private func filter(_ model: ChangesModel, to query: String, in snapshot: WindowSnapshot) async throws {
        let (events, notify) = AsyncStream<Bool>.makeStream()
        withObservationTracking { _ = model.outline.id } onChange: { notify.yield(true) }
        model.setFilter(query)
        _ = try await firstEvent(in: events)
        await snapshot.layout()
    }

    private func assertColumns(_ snapshot: WindowSnapshot) throws {
        let content = try #require(snapshot.window.contentView)
        let split = try #require(content.descendants(of: NSSplitView.self).first { $0.arrangedSubviews.count == 3 })
        #expect(split.arrangedSubviews.allSatisfy { !$0.isHidden })
        #expect((DesignMetrics.sidebarMinimum...DesignMetrics.sidebarMaximum).contains(split.arrangedSubviews[0].frame.width))
        let columns = split.arrangedSubviews.map(\.frame)
        // macOS 26 extends the middle pane beneath the floating sidebar.
        let visibleContentWidth = columns[1].maxX - max(columns[0].maxX, columns[1].minX)
        #expect((DesignMetrics.contentMinimum...DesignMetrics.contentMaximum).contains(visibleContentWidth))
        #expect(split.arrangedSubviews[2].frame.width >= DesignMetrics.detailMinimum)
    }
}

@MainActor
private struct RefreshOutline: View {
    let app: AppModel

    var body: some View {
        if let copy = app.selected {
            ChangesPane(copy: copy).frame(width: DesignMetrics.contentIdeal)
        }
    }
}

@MainActor
func fixtureApp(_ sandbox: Sandbox, start: Bool = true) async throws -> AppModel {
    async let eol = sandbox.fixture(.eolNoise)
    async let conflicts = sandbox.fixture(.conflicts)
    async let incoming = sandbox.fixture(.incoming)
    async let missing = sandbox.fixture(.missing)
    return try await appWithFixtures([eol, conflicts, incoming, missing], start: start)
}

@MainActor
func appWithFixtures(_ fixtures: [Fixture], start: Bool = true) async throws -> AppModel {
    let sandbox = try #require(fixtures.first?.sandbox)
    let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
    try await registry.save(fixtures.enumerated().map { index, fixture in
        .init(id: UUID(), path: fixture.workingCopy.path, name: fixture.root.lastPathComponent, order: index)
    })
    let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, localCommitAuthor: "fixture")
    if start { await app.start() }
    return app
}
