import AppKit
import SvnDockFeatures
import SvnDockShared
@testable import SvnDockUI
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
        let app = try await fixtureApp(sandbox)
        let incoming = try #require(app.workingCopies.first { $0.name == "incoming" })
        let conflicts = try #require(app.workingCopies.first { $0.name == "conflicts" })
        #expect(app.workingCopies.map(\.name) == ["eol-noise", "conflicts", "incoming", "missing"])
        #expect(app.selected?.counts?.changes == 5)
        #expect(conflicts.counts?.conflicts == 4)
        await incoming.checkServer().value
        #expect(incoming.incoming?.count == 3)
        #expect(app.selected?.mode == .changes)
        for appearance in WindowSnapshot.Appearance.allCases {
            let snapshot = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { snapshot.close() }
            try await snapshot.save("main-sidebar")
            try assertColumns(snapshot)
            let toolbar = try #require(snapshot.window.toolbar)
            #expect(toolbar.items.count >= 5)
            #expect(snapshot.window.title == "eol-noise")
            #expect(snapshot.window.subtitle.contains("r1"))
            snapshot.window.setFrame(NSRect(origin: snapshot.window.frame.origin, size: DesignMetrics.windowMinimum), display: true)
            await snapshot.layout()
            try assertColumns(snapshot)
        }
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
func fixtureApp(_ sandbox: Sandbox) async throws -> AppModel {
    async let eol = sandbox.fixture(.eolNoise)
    async let conflicts = sandbox.fixture(.conflicts)
    async let incoming = sandbox.fixture(.incoming)
    async let missing = sandbox.fixture(.missing)
    let copies = try await [(FixtureScenario.eolNoise, eol), (.conflicts, conflicts), (.incoming, incoming), (.missing, missing)]
    let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
    try await registry.save(copies.enumerated().map { index, copy in
        .init(id: UUID(), path: copy.1.workingCopy.path, name: copy.0.rawValue, order: index)
    })
    let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
    await app.start()
    return app
}
