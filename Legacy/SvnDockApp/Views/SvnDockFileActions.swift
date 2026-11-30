import AppKit

@MainActor
enum SvnDockFileActions {
    @discardableResult
    static func copy(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func focusSearch() {
        guard let window = NSApp.keyWindow,
              let search = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else { return }
        window.makeFirstResponder(search.searchField)
    }
}
