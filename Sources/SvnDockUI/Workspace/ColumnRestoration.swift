import AppKit
import SwiftUI
import SvnDockFeatures

struct ColumnRestoration: NSViewRepresentable {
    let widths: WorkspaceColumnWidths?
    let ready: Bool
    let resized: (WorkspaceColumnWidths) -> Void

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ marker: Marker, context: Context) {
        marker.configure(widths: widths, ready: ready, resized: resized)
    }

    final class Marker: NSView {
        private weak var split: NSSplitView?
        private var widths: WorkspaceColumnWidths?
        private var resized: ((WorkspaceColumnWidths) -> Void)?
        private var ready = false
        private var scheduled = false
        private var restored = false
        private var applying = false

        func configure(widths: WorkspaceColumnWidths?, ready: Bool, resized: @escaping (WorkspaceColumnWidths) -> Void) {
            self.widths = widths
            self.ready = ready
            self.resized = resized
            connect()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                window.isRestorable = false
                if !window.frameAutosaveName.isEmpty { _ = window.setFrameAutosaveName("") }
            }
            connect()
        }

        override func layout() {
            super.layout()
            connect()
        }

        private func connect() {
            let candidate = window == nil ? nil : workspaceSplit()
            if let candidate, split !== candidate {
                NotificationCenter.default.removeObserver(self)
                split = candidate
                restored = false
                NotificationCenter.default.addObserver(self, selector: #selector(didResize),
                                                       name: NSSplitView.didResizeSubviewsNotification, object: candidate)
            } else if candidate == nil, split != nil {
                NotificationCenter.default.removeObserver(self)
                split = nil
                restored = false
            }
            guard ready, !restored, !scheduled, let split, split.bounds.width > 0 else { return }
            scheduled = true
            // Apply saved dividers after SwiftUI lays out the split for the first time.
            DispatchQueue.main.async { [weak self] in self?.restore() }
        }

        private func workspaceSplit() -> NSSplitView? {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, split.arrangedSubviews.count == 3 { return split }
                ancestor = view.superview
            }
            return nil
        }

        private func restore() {
            scheduled = false
            guard !restored, let split, split.arrangedSubviews.allSatisfy({ !$0.isHidden && $0.frame.width > 0 }) else { return }
            restored = true
            guard let widths else { return }
            applying = true
            defer { applying = false }
            let frames = split.arrangedSubviews.map(\.frame)
            let sidebar = frames[0].minX + widths.sidebar
            let content = sidebar + widths.content
            // Moving the sidebar can also move the content divider.
            split.setPosition(sidebar, ofDividerAt: 0)
            split.setPosition(content, ofDividerAt: 1)
        }

        @objc private func didResize() {
            guard restored, !applying, let split,
                  split.arrangedSubviews.count == 3, split.arrangedSubviews.allSatisfy({ !$0.isHidden }) else { return }
            let frames = split.arrangedSubviews.map(\.frame)
            let sidebar = frames[0].width
            let content = frames[1].maxX - max(frames[0].maxX, frames[1].minX)
            if sidebar >= DesignMetrics.sidebarMinimum, content >= DesignMetrics.contentMinimum {
                resized?(WorkspaceColumnWidths(sidebar: sidebar, content: content))
            }
        }
    }
}
