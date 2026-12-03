import AppKit
import Observation
import SwiftUI
import SvnDockFeatures

@MainActor
@Observable
final class DiffInspectorWindows {
    static let shared = DiffInspectorWindows()

    enum Key: Hashable {
        case revision(copyID: UUID, revision: Int)
        case historyFile(copyID: UUID, before: Int?, after: Int?, workingCopy: Bool, path: ChangePath)
        case workingCopyFile(copyID: UUID, path: ChangePath)
    }

    static let defaultSize = CGSize(width: 1280, height: 840)
    static let minimumSize = CGSize(width: 820, height: 560)

    @ObservationIgnored private var windows: [Key: DiffInspectorWindowController] = [:]

    var openWindowCount: Int { windows.count }

    func openRevision(_ revision: Int, in copy: WorkingCopyModel, app: AppModel) {
        let key = Key.revision(copyID: copy.id, revision: revision)
        if let existing = windows[key] {
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        let detail = copy.history.makeStandaloneDetail(revision: revision)
        let title = "\(DesignFormat.revision(revision)) — \(copy.name)"
        let content = StandaloneRevisionWindowView(copy: copy, app: app, detail: detail)
        present(key: key, title: title, rootView: content)
    }

    func openHistoryFile(_ file: RevisionFileChange, from detail: RevisionDetailModel,
                         in copy: WorkingCopyModel, app: AppModel) {
        let workingCopy = detail.usesWorkingCopy(for: file)
        let before = workingCopy ? file.after?.revision : file.before?.revision
        let after = workingCopy ? nil : file.after?.revision
        let key = Key.historyFile(copyID: copy.id, before: before, after: after,
                                  workingCopy: workingCopy, path: file.id)
        if let existing = windows[key] {
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        guard let compare = detail.makeStandaloneFileCompare(for: file) else { return }
        let context = CompareContext.history(before: before, after: after, workingCopy: workingCopy)
        let rangeLabel = "\(context.label(.base)) → \(context.label(.working))"
        let fileName = (file.path.value as NSString).lastPathComponent
        let title = "\(fileName) (\(rangeLabel)) — \(copy.name)"
        let content = StandaloneFileCompareWindowView(copy: copy, app: app, compare: compare,
                                                      context: context, historyFile: file, detail: detail)
        present(key: key, title: title, rootView: content)
    }

    func openWorkingCopyFile(_ path: ChangePath, in copy: WorkingCopyModel, app: AppModel) {
        let key = Key.workingCopyFile(copyID: copy.id, path: path)
        if let existing = windows[key] {
            existing.onReopen?()
            existing.window.makeKeyAndOrderFront(nil)
            return
        }
        guard let compare = copy.changes.makeStandaloneCompare(for: path) else { return }
        let fileName = (path.value as NSString).lastPathComponent
        let title = "\(fileName) — \(copy.name)"
        let content = StandaloneFileCompareWindowView(copy: copy, app: app, compare: compare,
                                                      context: .changes, historyFile: nil)
        present(key: key, title: title, rootView: content, onReopen: { [weak copy] in
            copy?.changes.refreshStandaloneCompare(compare, for: path)
        })
    }

    func closeWindows(for copyID: UUID) {
        let matching = windows.keys.filter { key in
            switch key {
            case .revision(let id, _), .historyFile(let id, _, _, _, _), .workingCopyFile(let id, _):
                id == copyID
            }
        }
        for key in matching {
            windows.removeValue(forKey: key)?.dismiss()
        }
    }

    func closeAll() {
        let all = Array(windows.values)
        windows.removeAll()
        for controller in all { controller.dismiss() }
    }

    private func present<Content: View>(key: Key, title: String, rootView: Content, onReopen: (() -> Void)? = nil) {
        let offset = CGFloat(windows.count % 8) * 24
        let controller = DiffInspectorWindowController(title: title, cascadeOffset: offset, rootView: rootView,
                                                       onReopen: onReopen) { [weak self] in
            self?.windows.removeValue(forKey: key)
        }
        windows[key] = controller
        controller.window.makeKeyAndOrderFront(nil)
    }
}

@MainActor
private final class DiffInspectorWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let onReopen: (() -> Void)?
    private let onClose: () -> Void

    init<Content: View>(title: String, cascadeOffset: CGFloat, rootView: Content,
                        onReopen: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.onReopen = onReopen
        self.onClose = onClose
        let hosting = NSHostingController(rootView: rootView)
        window = NSWindow(contentRect: .init(origin: .zero, size: DiffInspectorWindows.defaultSize),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentViewController = hosting
        window.contentMinSize = DiffInspectorWindows.minimumSize
        window.setFrame(.init(origin: .zero, size: DiffInspectorWindows.defaultSize), display: false)
        window.center()
        if cascadeOffset > 0 {
            var origin = window.frame.origin
            origin.x += cascadeOffset
            origin.y -= cascadeOffset
            window.setFrameOrigin(origin)
        }
        super.init()
        window.delegate = self
    }

    func dismiss() {
        window.delegate = nil
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

struct StandaloneRevisionWindowView: View {
    let copy: WorkingCopyModel
    let app: AppModel
    let detail: RevisionDetailModel

    var body: some View {
        RevisionDetailPane(copy: copy, app: app, detailOverride: detail)
            .designTheme(app.workspacePreferences)
            .onChange(of: app.comparisonOptions) { _, options in
                detail.setComparisonOptions(options)
            }
            .accessibilityIdentifier("standalone-revision-window")
    }
}

struct StandaloneFileCompareWindowView: View {
    let copy: WorkingCopyModel
    let app: AppModel
    let compare: CompareModel
    let context: CompareContext
    let historyFile: RevisionFileChange?
    var detail: RevisionDetailModel?

    var body: some View {
        ComparePane(copy: copy, app: app, context: context,
                    modelOverride: compare, historyFileOverride: historyFile, detailOverride: detail)
            .designTheme(app.workspacePreferences)
            .onChange(of: app.comparisonOptions) { _, options in
                compare.apply(options)
            }
            .accessibilityIdentifier("standalone-file-compare-window")
    }
}
