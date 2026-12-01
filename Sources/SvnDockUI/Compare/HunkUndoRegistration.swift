import AppKit
import SwiftUI
import SvnDockFeatures

struct HunkUndoRegistration: NSViewRepresentable {
    let copy: WorkingCopyModel?
    let token: UUID?

    func makeNSView(context: Context) -> Bridge { Bridge() }

    func updateNSView(_ bridge: Bridge, context: Context) { bridge.update(copy, token: token) }

    static func dismantleNSView(_ bridge: Bridge, coordinator: ()) { bridge.update(nil, token: nil) }

    final class Bridge: NSView {
        private weak var copy: WorkingCopyModel?
        private weak var manager: UndoManager?
        private var token: UUID?
        private var registered: UUID?

        override func viewDidMoveToWindow() { sync() }

        func update(_ copy: WorkingCopyModel?, token: UUID?) {
            self.copy = copy
            self.token = token
            sync()
        }

        private func sync() {
            let windowManager = window?.undoManager
            guard manager !== windowManager || registered != token else { return }
            manager?.removeAllActions(withTarget: self)
            manager = windowManager
            registered = nil
            guard let token, let manager else { return }
            manager.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated {
                    if target.copy?.hunkUndoID == token { target.copy?.undoHunk() }
                }
            }
            manager.setActionName("还原此块")
            registered = token
        }
    }
}
