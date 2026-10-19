import Foundation
import Observation

/// Ordered selection values are rebuilt only when their IDs or source entries
/// change. Menus and command validation share this snapshot without sorting.
@MainActor
@Observable
final class SelectionStore {
    var presentationGroupPath: String?

    private(set) var entries: [SvnDockStatusEntry] = []

    func reconcile(_ ids: Set<SvnDockStatusEntry.ID>,
                   resolving entry: (SvnDockStatusEntry.ID) -> SvnDockStatusEntry?) {
        entries = ids.compactMap(entry).sorted { $0.relativePath < $1.relativePath }
    }
}
