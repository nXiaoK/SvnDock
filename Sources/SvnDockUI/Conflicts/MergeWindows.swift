import AppKit
import Observation
import SwiftUI
import SvnDockFeatures

@MainActor
@Observable
final class MergeWindows {
    private(set) var activeCopy: WorkingCopyModel?
    var active: MergeModel? { activeCopy?.merge }
    @ObservationIgnored private var windows: [UUID: MergeWindowController] = [:]

    func synchronize(_ copies: [WorkingCopyModel], app: AppModel) {
        let presented = copies.filter { $0.merge.isPresented }
        let ids = Set(presented.map(\.id))
        for id in Set(windows.keys).subtracting(ids) {
            if let removed = windows.removeValue(forKey: id) { removed.dismiss() }
        }
        for copy in presented where windows[copy.id] == nil {
            let controller = MergeWindowController(copy: copy, app: app) { [weak self, weak copy] isKey in
                guard let self, let copy else { return }
                if isKey { activeCopy = copy }
                else if activeCopy === copy { activeCopy = nil }
            }
            windows[copy.id] = controller
            controller.window.makeKeyAndOrderFront(nil)
        }
    }
}

@MainActor
private final class MergeWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let model: MergeModel
    private let becameKey: (Bool) -> Void

    init(copy: WorkingCopyModel, app: AppModel, becameKey: @escaping (Bool) -> Void) {
        model = copy.merge
        self.becameKey = becameKey
        let hosting = NSHostingController(rootView: ThemedMergeContent(copy: copy, app: app))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        window = NSWindow(contentRect: .init(origin: .zero, size: DesignMetrics.windowIdeal),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.contentMinSize = DesignMetrics.windowMinimum
        window.setFrame(.init(origin: .zero, size: DesignMetrics.windowIdeal), display: false)
        window.center()
        super.init()
        window.delegate = self
    }

    func dismiss() {
        window.delegate = nil
        if window.isKeyWindow { becameKey(false) }
        window.close()
    }

    func windowDidBecomeKey(_ notification: Notification) { becameKey(true) }
    func windowDidResignKey(_ notification: Notification) { becameKey(false) }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.undoManager }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.requestClose()
        return false
    }
}

private struct ThemedMergeContent: View {
    let copy: WorkingCopyModel
    let app: AppModel

    var body: some View {
        MergeWindowContent(copy: copy).designTheme(app.workspacePreferences)
    }
}
