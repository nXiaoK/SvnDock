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
            guard oldValue != selectedEntryIDs else { return }
            let removed = oldValue.subtracting(selectedEntryIDs)
            let added = selectedEntryIDs.subtracting(oldValue)
            if !entries.isEmpty, removed.count + added.count <= 64 {
                if !removed.isEmpty { entries.removeAll { removed.contains($0.id) } }
                for id in added {
                    guard let value = workspace.statusEntry(withID: id) else { continue }
                    var lower = 0
                    var upper = entries.count
                    while lower < upper {
                        let middle = lower + (upper - lower) / 2
                        if entries[middle].relativePath < value.relativePath { lower = middle + 1 }
                        else { upper = middle }
                    }
                    entries.insert(value, at: lower)
                }
            } else {
                reconcile(selectedEntryIDs, resolving: workspace.statusEntry(withID:))
            }
            workspace.clearDiff()
            if !selectedEntryIDs.isEmpty, let target = finderSelectedTarget,
               !selectedEntryIDs.contains(target.entry.id) {
                finderSelectedTarget = nil
            }
            workspace.inspector.selectionDidChange()
        }
    }

    var finderSelectedTarget: SvnDockFinderTarget? {
        didSet {
            let wasSelected = oldValue.map { selectedEntryIDs.contains($0.entry.id) } ?? false
            let isSelected = finderSelectedTarget.map { selectedEntryIDs.contains($0.entry.id) } ?? false
            if wasSelected || isSelected {
                reconcile(selectedEntryIDs, resolving: workspace.statusEntry(withID:))
            }
        }
    }

    var presentationGroupPath: String?

    private(set) var entries: [SvnDockStatusEntry] = []

    func reconcile(_ ids: Set<SvnDockStatusEntry.ID>,
                   resolving entry: (SvnDockStatusEntry.ID) -> SvnDockStatusEntry?) {
        guard !ids.isEmpty else { entries = []; return }
        if ids.count <= 64 {
            entries = ids.compactMap(entry).sorted { $0.relativePath < $1.relativePath }
            return
        }
        let snapshot = workspace.statusSnapshot
        var ordered: [SvnDockStatusEntry] = []
        ordered.reserveCapacity(ids.count)
        for id in snapshot.pathIndex.orderedEntryIDs where ids.contains(id) {
            if let value = snapshot.entry(withID: id) { ordered.append(value) }
        }
        // Lazy unversioned children, ignored items and Finder targets may live
        // outside the authoritative sparse status snapshot.
        if ordered.count == ids.count { entries = ordered; return }
        let additional = ids.filter { !snapshot.containsEntry(withID: $0) }.compactMap(entry)
        if additional.isEmpty { entries = ordered }
        else { entries = (ordered + additional).sorted { $0.relativePath < $1.relativePath } }
    }
}
