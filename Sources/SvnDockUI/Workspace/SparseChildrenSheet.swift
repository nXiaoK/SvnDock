import SwiftUI
import SvnDockFeatures

struct SparseChildChecklistView: View {
    @Environment(\.svndockTheme) private var theme
    let items: [RepositoryChildItem]
    @Binding var selected: Set<String>
    let checkedOut: Set<String>?
    @State private var query = ""

    private var filtered: [RepositoryChildItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            HStack(spacing: DesignMetrics.small) {
                TextField("筛选子项目…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("sparse-children-search")
                Button("全选") {
                    for item in filtered { selected.insert(item.name) }
                }
                .disabled(filtered.isEmpty)
                Button("清空") {
                    for item in filtered { selected.remove(item.name) }
                }
                .disabled(filtered.isEmpty)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if filtered.isEmpty {
                        Text(items.isEmpty ? "该目录下没有可选择的子项目" : "没有匹配的子项目")
                            .font(DesignType.secondary)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, DesignMetrics.large)
                    } else {
                        ForEach(filtered) { item in
                            row(item)
                        }
                    }
                }
                .padding(DesignMetrics.tight)
            }
            .frame(minHeight: 150, maxHeight: 220)
            .background(theme.isNative ? Color(nsColor: .textBackgroundColor) : theme.surface2,
                        in: RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                    .strokeBorder(theme.isNative ? Color.secondary.opacity(0.25) : theme.line, lineWidth: 1)
            )
            HStack {
                Text("已选 \(selected.count) / \(items.count) 项")
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
                Spacer()
                if let checkedOut {
                    let added = selected.subtracting(checkedOut).count
                    let removed = checkedOut.subtracting(selected).count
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

    private func row(_ item: RepositoryChildItem) -> some View {
        let isSelected = selected.contains(item.name)
        let wasCheckedOut = checkedOut?.contains(item.name) ?? false
        return Button {
            if isSelected { selected.remove(item.name) } else { selected.insert(item.name) }
        } label: {
            HStack(spacing: DesignMetrics.small) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? theme.accent : .secondary)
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
                    } else if wasCheckedOut && !isSelected {
                        badge("将排除", tint: .orange)
                    } else if wasCheckedOut {
                        badge("已检出", tint: .secondary)
                    }
                }
                if let revision = item.revision {
                    Text(DesignFormat.revision(revision))
                        .font(DesignType.monospacedSecondary)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, DesignMetrics.small)
            .padding(.vertical, 5)
            .background(isSelected ? theme.selection : Color.clear,
                        in: RoundedRectangle(cornerRadius: theme.rowRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sparse-child-\(item.name)")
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
    @State private var checkedOut: Set<String> = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var errorMessage: String?

    private var toInclude: [String] { selected.subtracting(checkedOut).sorted() }
    private var toExclude: [String] { checkedOut.subtracting(selected).sorted() }
    private var hasChanges: Bool { !toInclude.isEmpty || !toExclude.isEmpty }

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
                SparseChildChecklistView(items: items, selected: $selected, checkedOut: checkedOut)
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
        .frame(width: 520)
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
            checkedOut = result.checkedOut
            selected = result.checkedOut
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}
