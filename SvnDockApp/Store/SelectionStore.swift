import Foundation
import Observation

/// Ordered selection values are rebuilt only when their IDs or source entries
/// change. Menus and command validation share this snapshot without sorting.
@MainActor
@Observable
final class SelectionStore {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) { self.workspace = workspace }

    var selectedEntryIDs: Set<SvnDockStatusEntry.ID> = [] {
        didSet {
            if !selectedEntryIDs.isEmpty { presentationGroupPath = nil }
            reconcile(selectedEntryIDs, resolving: workspace.statusEntry(withID:))
            if oldValue != selectedEntryIDs {
                workspace.clearDiff()
                if !selectedEntryIDs.isEmpty, let target = finderSelectedTarget,
                   !selectedEntryIDs.contains(target.entry.id) {
                    finderSelectedTarget = nil
                }
            }
        }
    }

    var finderSelectedTarget: SvnDockFinderTarget?

    var presentationGroupPath: String?

    private(set) var entries: [SvnDockStatusEntry] = []

    func reconcile(_ ids: Set<SvnDockStatusEntry.ID>,
                   resolving entry: (SvnDockStatusEntry.ID) -> SvnDockStatusEntry?) {
        entries = ids.compactMap(entry).sorted { $0.relativePath < $1.relativePath }
    }
}
