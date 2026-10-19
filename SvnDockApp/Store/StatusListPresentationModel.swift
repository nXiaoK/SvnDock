import Foundation
import Observation

/// Tree construction depends on the displayed snapshot, never selection,
/// inspector state, hover or focus. Large snapshots build away from MainActor.
@MainActor
@Observable
final class StatusListPresentationModel {
    private var compactTree = SvnDockStatusTree(entries: [])
    private var expandedTree = SvnDockStatusTree(entries: [], compact: false)
    private(set) var isBuilding = false
    private(set) var revision = 0
    @ObservationIgnored private var sourceEntries: [SvnDockStatusEntry] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var buildTask: Task<Void, Never>?

    func tree(compact: Bool) -> SvnDockStatusTree { compact ? compactTree : expandedTree }

    func update(entries: [SvnDockStatusEntry]) {
        guard sourceEntries != entries else { return }
        sourceEntries = entries
        buildTask?.cancel()
        let nextGeneration = UUID()
        generation = nextGeneration
        if entries.count < 1_000 {
            compactTree = SvnDockStatusTree(entries: entries)
            expandedTree = SvnDockStatusTree(entries: entries, compact: false)
            revision += 1
            isBuilding = false
            buildTask = nil
            return
        }
        isBuilding = true
        buildTask = Task { [weak self] in
            let trees = await Task.detached(priority: .userInitiated) {
                (SvnDockStatusTree(entries: entries), SvnDockStatusTree(entries: entries, compact: false))
            }.value
            guard let self, !Task.isCancelled, self.generation == nextGeneration else { return }
            self.compactTree = trees.0
            self.expandedTree = trees.1
            self.revision += 1
            self.isBuilding = false
            self.buildTask = nil
        }
    }

    func waitUntilReady() async { await buildTask?.value }
}
