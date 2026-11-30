import Foundation

/// Relative status paths are indexed once with the snapshot. Finder routing
/// then performs bounded prefix searches without creating one URL per entry.
struct SvnDockStatusPathIndex: Sendable {
    private let idsByPath: [String: SvnDockStatusEntry.ID]
    private let paths: [String]
    let orderedEntryIDs: [SvnDockStatusEntry.ID]

    init(entries: [SvnDockStatusEntry]) {
        let idsByPath = Dictionary(entries.map { ($0.relativePath, $0.id) }, uniquingKeysWith: { first, _ in first })
        self.idsByPath = idsByPath
        let paths = idsByPath.keys.sorted()
        self.paths = paths
        orderedEntryIDs = paths.compactMap { idsByPath[$0] }
    }

    func exactID(for relativePath: String) -> SvnDockStatusEntry.ID? { idsByPath[relativePath] }

    func entryIDs(under relativePaths: [String]) -> Set<SvnDockStatusEntry.ID> {
        if relativePaths.contains(".") { return Set(idsByPath.values) }
        var result = Set<SvnDockStatusEntry.ID>()
        let selectedPaths = Set(relativePaths)
        for path in selectedPaths {
            var parent = path[...]
            var hasSelectedAncestor = false
            while let separator = parent.lastIndex(of: "/") {
                parent = parent[..<separator]
                if selectedPaths.contains(String(parent)) { hasSelectedAncestor = true; break }
            }
            if hasSelectedAncestor { continue }
            if let id = idsByPath[path] { result.insert(id) }
            let prefix = path + "/"
            var index = lowerBound(prefix)
            while index < paths.count, paths[index].hasPrefix(prefix) {
                if let id = idsByPath[paths[index]] { result.insert(id) }
                index += 1
            }
        }
        return result
    }

    private func lowerBound(_ path: String) -> Int {
        var lower = 0
        var upper = paths.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if paths[middle] < path { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
}
