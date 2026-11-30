import Foundation

/// Shared by the context menu and multi-selection inspector so action counts
/// describe the same subset that the store accepts.
struct StatusActionSelection {
    let entries: [SvnDockStatusEntry]
    let addableEntries: [SvnDockStatusEntry]
    let revertibleEntries: [SvnDockStatusEntry]
    let ignorableEntries: [SvnDockStatusEntry]
    let extensionIgnorableEntries: [SvnDockStatusEntry]
    let directoryCount: Int

    init(entries: [SvnDockStatusEntry]) {
        self.entries = entries
        var addable: [Int] = []
        var revertible: [Int] = []
        var ignorable: [Int] = []
        var extensionIgnorable: [Int] = []
        var directoryCount = 0
        for (index, entry) in entries.enumerated() {
            if entry.nodeKind == .directory { directoryCount += 1 }
            if entry.status == .unversioned || (entry.status == .added && entry.nodeKind == .directory) {
                addable.append(index)
            }
            if entry.status.isChange { revertible.append(index) }
            if entry.status == .unversioned {
                ignorable.append(index)
                if entry.nodeKind == .file && !(entry.relativePath as NSString).pathExtension.isEmpty {
                    extensionIgnorable.append(index)
                }
            }
        }
        // Fully eligible selections share the original array instead of copying
        // every large entry into a second allocation for each action group.
        let subset = { (indices: [Int]) in
            indices.count == entries.count ? entries : indices.map { entries[$0] }
        }
        addableEntries = subset(addable)
        revertibleEntries = subset(revertible)
        ignorableEntries = subset(ignorable)
        extensionIgnorableEntries = subset(extensionIgnorable)
        self.directoryCount = directoryCount
    }

    static func context(
        for entry: SvnDockStatusEntry,
        selectedEntries: [SvnDockStatusEntry],
        selectedEntryIDs: Set<SvnDockStatusEntry.ID>? = nil
    ) -> Self {
        let isSelected = selectedEntryIDs?.contains(entry.id)
            ?? selectedEntries.contains(where: { $0.id == entry.id })
        return Self(entries: isSelected ? selectedEntries : [entry])
    }

    var entryIDs: Set<SvnDockStatusEntry.ID> { Set(entries.map(\.id)) }
    var addActionTitle: String {
        if entries.count == 1, addableEntries.first?.status == .added {
            return "添加目录内容到 SVN"
        }
        return "添加 \(countLabel(addableEntries.count)) 到 SVN"
    }

    func countLabel(_ count: Int) -> String {
        count == entries.count ? "\(count) 项" : "\(count) / \(entries.count) 项"
    }
}
