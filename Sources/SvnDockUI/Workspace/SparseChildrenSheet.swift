import SwiftUI
import SvnDockFeatures

struct SparseChildChecklistView: View {
    @Environment(\.svndockTheme) private var theme
    let items: [RepositoryChildItem]
    @Binding var selected: Set<String>
    let checkedOut: Set<String>?
    var partialCheckedOut: Set<String> = []
    var onLoadChildren: ((String) async throws -> [RepositoryChildItem])?
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var childrenByPath: [String: [RepositoryChildItem]] = [:]
    @State private var loadingPaths: Set<String> = []
    @State private var errorByPath: [String: String] = [:]

    private struct VisibleRow: Identifiable {
        enum Kind {
            case item(RepositoryChildItem)
            case loading(parentPath: String)
            case empty(parentPath: String)
            case error(parentPath: String, message: String)
        }

        let id: String
        let depth: Int
        let kind: Kind
    }

    private enum SelectionState {
        case unchecked, mixed, checked
    }

    private var needle: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleRows: [VisibleRow] {
        var rows: [VisibleRow] = []
        appendRows(items, depth: 0, into: &rows)
        return rows
    }

    private var visibleItems: [RepositoryChildItem] {
        visibleRows.compactMap { row in
            if case let .item(item) = row.kind { return item }
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            HStack(spacing: DesignMetrics.small) {
                TextField("筛选子项目…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("sparse-children-search")
                Button("全选") {
                    for item in items where matchesSearch(item) {
                        selectPath(item.path)
                    }
                }
                .disabled(visibleItems.isEmpty)
                Button("清空") {
                    if needle.isEmpty {
                        selected.removeAll()
                    } else {
                        for item in visibleItems {
                            deselectPath(item.path)
                        }
                    }
                }
                .disabled(visibleItems.isEmpty)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if visibleRows.isEmpty {
                        Text(items.isEmpty ? "该目录下没有可选择的子项目" : "没有匹配的子项目")
                            .font(DesignType.secondary)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, DesignMetrics.large)
                    } else {
                        ForEach(visibleRows) { entry in
                            switch entry.kind {
                            case let .item(item):
                                row(item, depth: entry.depth)
                            case .loading:
                                HStack(spacing: DesignMetrics.small) {
                                    ProgressView().controlSize(.mini)
                                    Text("正在读取子目录…")
                                        .font(DesignType.secondary)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.leading, indent(for: entry.depth) + 20)
                                .padding(.vertical, 4)
                            case .empty:
                                Text("（空目录）")
                                    .font(DesignType.secondary)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, indent(for: entry.depth) + 20)
                                    .padding(.vertical, 4)
                            case let .error(parentPath, message):
                                HStack(spacing: DesignMetrics.small) {
                                    Text(message)
                                        .font(DesignType.secondary)
                                        .foregroundStyle(.red)
                                        .lineLimit(1)
                                    Button("重试") { Task { await loadChildren(for: parentPath) } }
                                        .buttonStyle(.link)
                                        .font(DesignType.secondary)
                                }
                                .padding(.leading, indent(for: entry.depth) + 20)
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
                .padding(DesignMetrics.tight)
            }
            .frame(minHeight: 160, maxHeight: 260)
            .background(theme.isNative ? Color(nsColor: .textBackgroundColor) : theme.surface2,
                        in: RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                    .strokeBorder(theme.isNative ? Color.secondary.opacity(0.25) : theme.line, lineWidth: 1)
            )
            HStack {
                Text("已选 \(selected.count) 项")
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
                if onLoadChildren != nil {
                    Text("· 点击目录左侧箭头可逐级展开")
                        .font(DesignType.secondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let checkedOut {
                    let added = selected.filter { !isCovered($0, by: checkedOut) }.count
                    let removed = checkedOut.filter { !isCovered($0, by: selected) && !hasSelectedDescendant($0) }.count
                    if added > 0 || removed > 0 {
                        Text("新增 \(added) 项 · 排除 \(removed) 项")
                            .font(DesignType.secondary)
                            .foregroundStyle(theme.accent)
                    } else {
                        Text("无变更")
                            .font(DesignType.secondary)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func indent(for depth: Int) -> CGFloat {
        CGFloat(depth) * 18
    }

    private func appendRows(_ nodes: [RepositoryChildItem], depth: Int, into rows: inout [VisibleRow]) {
        for item in nodes {
            guard matchesSearch(item) else { continue }
            rows.append(VisibleRow(id: item.path, depth: depth, kind: .item(item)))
            guard item.isDirectory, expanded.contains(item.path) else { continue }
            if loadingPaths.contains(item.path) {
                rows.append(VisibleRow(id: "loading:\(item.path)", depth: depth + 1, kind: .loading(parentPath: item.path)))
            } else if let message = errorByPath[item.path] {
                rows.append(VisibleRow(id: "error:\(item.path)", depth: depth + 1,
                                       kind: .error(parentPath: item.path, message: message)))
            } else if let children = childrenByPath[item.path] {
                if children.isEmpty {
                    rows.append(VisibleRow(id: "empty:\(item.path)", depth: depth + 1, kind: .empty(parentPath: item.path)))
                } else {
                    appendRows(children, depth: depth + 1, into: &rows)
                }
            }
        }
    }

    private func matchesSearch(_ item: RepositoryChildItem) -> Bool {
        guard !needle.isEmpty else { return true }
        if item.name.localizedCaseInsensitiveContains(needle) || item.path.localizedCaseInsensitiveContains(needle) {
            return true
        }
        if let children = childrenByPath[item.path] {
            return children.contains { matchesSearch($0) }
        }
        return false
    }

    private func selectionState(for path: String) -> SelectionState {
        if isCovered(path, by: selected) { return .checked }
        if hasSelectedDescendant(path) { return .mixed }
        if partialCheckedOut.contains(path) { return .mixed }
        return .unchecked
    }

    private func isCovered(_ path: String, by set: Set<String>) -> Bool {
        if set.contains(path) { return true }
        var current = path
        while let slash = current.lastIndex(of: "/") {
            current = String(current[..<slash])
            if set.contains(current) { return true }
        }
        return false
    }

    private func hasSelectedDescendant(_ path: String) -> Bool {
        let prefix = path + "/"
        return selected.contains { $0.hasPrefix(prefix) }
    }

    private func toggleSelection(for item: RepositoryChildItem) {
        switch selectionState(for: item.path) {
        case .checked:
            deselectPath(item.path)
        case .unchecked, .mixed:
            selectPath(item.path)
        }
    }

    private func selectPath(_ path: String) {
        let prefix = path + "/"
        selected = selected.filter { !$0.hasPrefix(prefix) }
        selected.insert(path)
    }

    private func deselectPath(_ path: String) {
        if selected.contains(path) {
            selected.remove(path)
            return
        }
        // If an ancestor was selected as a whole, split it down to the deselected child.
        let segments = path.split(separator: "/").map(String.init)
        var ancestor: String?
        var current = ""
        for segment in segments.dropLast() {
            current = current.isEmpty ? segment : "\(current)/\(segment)"
            if selected.contains(current) {
                ancestor = current
                break
            }
        }
        guard let ancestor else { return }
        selected.remove(ancestor)
        var walk = ancestor
        let ancestorCount = ancestor.split(separator: "/").count
        for index in ancestorCount..<segments.count {
            let nextSegment = segments[index]
            let nextPath = "\(walk)/\(nextSegment)"
            if let siblings = childrenByPath[walk] {
                for sibling in siblings where sibling.path != nextPath {
                    selected.insert(sibling.path)
                }
            }
            walk = nextPath
        }
    }

    private func toggleExpand(_ item: RepositoryChildItem) {
        guard item.isDirectory, onLoadChildren != nil else { return }
        if expanded.contains(item.path) {
            expanded.remove(item.path)
            return
        }
        expanded.insert(item.path)
        if childrenByPath[item.path] == nil && !loadingPaths.contains(item.path) {
            Task { await loadChildren(for: item.path) }
        }
    }

    @MainActor
    private func loadChildren(for path: String) async {
        guard let onLoadChildren else { return }
        loadingPaths.insert(path)
        errorByPath[path] = nil
        do {
            let loaded = try await onLoadChildren(path)
            childrenByPath[path] = loaded
        } catch {
            errorByPath[path] = error.localizedDescription
        }
        loadingPaths.remove(path)
    }

    private func row(_ item: RepositoryChildItem, depth: Int) -> some View {
        let state = selectionState(for: item.path)
        let isSelected = state == .checked
        let wasCheckedOut = checkedOut.map { isCovered(item.path, by: $0) } ?? false
        let isPartial = partialCheckedOut.contains(item.path)
        let isExpanded = expanded.contains(item.path)
        let isLoading = loadingPaths.contains(item.path)
        let checkSymbol: String = switch state {
        case .checked: "checkmark.square.fill"
        case .mixed: "minus.square.fill"
        case .unchecked: "square"
        }

        return HStack(spacing: DesignMetrics.tight) {
            if onLoadChildren != nil {
                if item.isDirectory {
                    Button {
                        toggleExpand(item)
                    } label: {
                        Group {
                            if isLoading {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 16, height: 18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sparse-expand-\(item.path)")
                    .accessibilityLabel(isExpanded ? "收起 \(item.name)" : "展开 \(item.name)")
                } else {
                    Color.clear.frame(width: 16, height: 18)
                }
            }
            Button {
                toggleSelection(for: item)
            } label: {
                HStack(spacing: DesignMetrics.small) {
                    Image(systemName: checkSymbol)
                        .foregroundStyle(state == .unchecked ? .secondary : theme.accent)
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.text")
                        .foregroundStyle(item.isDirectory ? theme.accent.opacity(0.85) : .secondary)
                        .frame(width: 16)
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: DesignMetrics.small)
                    if checkedOut != nil {
                        if !wasCheckedOut && isSelected {
                            badge("将拉取", tint: theme.accent)
                        } else if wasCheckedOut && state == .unchecked {
                            badge("将排除", tint: .orange)
                        } else if wasCheckedOut {
                            badge("已检出", tint: .secondary)
                        } else if isPartial || state == .mixed {
                            badge("部分检出", tint: .secondary)
                        }
                    } else if state == .mixed {
                        badge("部分选中", tint: theme.accent)
                    }
                    if let revision = item.revision {
                        Text(DesignFormat.revision(revision))
                            .font(DesignType.monospacedSecondary)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sparse-child-\(item.path)")
        }
        .padding(.leading, DesignMetrics.small + indent(for: depth))
        .padding(.trailing, DesignMetrics.small)
        .padding(.vertical, 5)
        .background(isSelected ? theme.selection : Color.clear,
                    in: RoundedRectangle(cornerRadius: theme.rowRadius, style: .continuous))
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

struct SparseChildrenSheet: View {
    let model: AppModel
    let copy: WorkingCopyModel
    @State private var items: [RepositoryChildItem] = []
    @State private var loadedPaths: Set<String> = []
    @State private var checkedOut: Set<String> = []
    @State private var partialCheckedOut: Set<String> = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var errorMessage: String?

    private var toInclude: [String] {
        selected.filter { !isCovered($0, by: checkedOut) }.sorted()
    }

    private var toExclude: [String] {
        let candidates = checkedOut.union(loadedPaths).filter { path in
            isCovered(path, by: checkedOut)
                && !isCovered(path, by: selected)
                && !selected.contains { $0.hasPrefix(path + "/") }
        }
        return candidates.filter { path in
            !hasProperAncestor(path, in: candidates)
        }.sorted()
    }

    private func hasProperAncestor(_ path: String, in set: Set<String>) -> Bool {
        var current = path
        while let slash = current.lastIndex(of: "/") {
            current = String(current[..<slash])
            if set.contains(current) { return true }
        }
        return false
    }

    private var hasChanges: Bool { !toInclude.isEmpty || !toExclude.isEmpty }

    private func isCovered(_ path: String, by set: Set<String>) -> Bool {
        if set.contains(path) { return true }
        var current = path
        while let slash = current.lastIndex(of: "/") {
            current = String(current[..<slash])
            if set.contains(current) { return true }
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            VStack(alignment: .leading, spacing: 4) {
                Text(WorkspaceCopy.manageSparseChildrenTitle)
                    .font(DesignType.windowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(copy.info?.repositoryURL?.absoluteString ?? copy.name)
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if loading {
                HStack(spacing: DesignMetrics.small) {
                    ProgressView().controlSize(.small)
                    Text("正在读取仓库子项目…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: DesignMetrics.small) {
                    Text(errorMessage).foregroundStyle(.red)
                    Button("重试") { Task { await load() } }
                }
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
            } else {
                SparseChildChecklistView(
                    items: items,
                    selected: $selected,
                    checkedOut: checkedOut,
                    partialCheckedOut: partialCheckedOut,
                    onLoadChildren: { subpath in
                        try await loadSubpath(subpath)
                    }
                )
                if !toExclude.isEmpty {
                    Text("排除前会检查本地未提交修改和未纳管文件，有未保存更改时会自动阻止。")
                        .font(DesignType.secondary)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("取消", action: model.dismissManagementSheet).keyboardShortcut(.cancelAction)
                Button("应用变更") {
                    if copy.updateSparseChildren(include: toInclude, exclude: toExclude) != nil {
                        model.activity.setPanelPresented(true)
                        model.dismissManagementSheet()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(loading || errorMessage != nil || !hasChanges || !copy.canManageSparseChildren)
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: 540)
        .accessibilityIdentifier("sparse-children-sheet")
        .task { await load() }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let result = try await copy.loadSparseChildren()
            items = result.items
            loadedPaths = Set(result.items.map(\.path))
            checkedOut = result.checkedOut
            partialCheckedOut = result.partial
            selected = result.checkedOut
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    @MainActor
    private func loadSubpath(_ subpath: String) async throws -> [RepositoryChildItem] {
        let result = try await copy.loadSparseChildren(at: subpath)
        loadedPaths.formUnion(result.items.map(\.path))
        checkedOut.formUnion(result.checkedOut)
        partialCheckedOut.formUnion(result.partial)
        // Pre-select newly discovered checked-out children unless their parent was already toggled.
        if !isCovered(subpath, by: selected) {
            for path in result.checkedOut {
                selected.insert(path)
            }
        }
        return result.items
    }
}
