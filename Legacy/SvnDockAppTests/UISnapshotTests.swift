import AppKit
import SwiftUI
import XCTest
@testable import SvnDockApp

/// Opt-in captures use the real AppKit-backed lists and split views. ImageRenderer
/// alone omits these native controls, so whole-window captures use NSHostingView.
final class UISnapshotTests: XCTestCase {
    @MainActor
    func testWorkspaceCommitAndRevisionAppearances() async throws {
        guard let path = ProcessInfo.processInfo.environment["SVNDOCK_UI_SNAPSHOTS_DIR"] else {
            throw XCTSkip("Set SVNDOCK_UI_SNAPSHOTS_DIR to capture UI baselines")
        }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "SvnDock.UISnapshots.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SvnDockStore(service: MockSvnDockService.preview(),
                                 commitDraftStore: SvnDockCommitDraftStore(defaults: defaults, directoryURL: output.appendingPathComponent("drafts")))
        await store.startIfNeeded()
        let entry = try XCTUnwrap(store.entries.first { $0.status == .modified })
        store.selectedEntryIDs = [entry.id]
        await store.loadDiffForSelection()
        let copy = try XCTUnwrap(store.selectedWorkingCopy)
        for (name, appearance, scheme) in [
            ("light", NSAppearance.Name.aqua, ColorScheme.light),
            ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark)
        ] {
            try await capture(SvnDockRootView(store: store).environment(\.colorScheme, scheme),
                              name: "workspace-\(name)", size: .init(width: 1400, height: 860),
                              appearance: appearance, output: output)
            try await capture(CommitSheet(store: store).environment(\.colorScheme, scheme),
                              name: "commit-\(name)", size: .init(width: 1040, height: 800),
                              appearance: appearance, output: output)
            let request = SvnDockRevisionRequest(workingCopyID: copy.id, revision: 1842)
            try await capture(HistoryRevisionView(store: store, request: request, expanded: true)
                .environment(\.colorScheme, scheme), name: "revision-\(name)",
                size: .init(width: 1240, height: 800), appearance: appearance, output: output)
        }
    }

    @MainActor
    private func capture<Content: View>(_ content: Content, name: String, size: NSSize,
                                       appearance: NSAppearance.Name, output: URL) async throws {
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height).background(SvnDockTheme.surface))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(origin: .zero, size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        window.setContentSize(size)
        window.orderFront(nil)
        defer { window.close() }
        // Let .task loaders and AppKit's deferred table layout finish.
        try await Task.sleep(for: .seconds(1))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 5_000, "Capture must contain rendered controls")
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }
}
