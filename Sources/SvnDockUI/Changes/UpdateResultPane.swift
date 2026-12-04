import SwiftUI
import SvnDockFeatures

struct UpdateResultBanner: View {
    let copy: WorkingCopyModel

    var body: some View {
        if let result = copy.latestUpdate {
            Banner(result.conflictCount > 0 || result.skippedCount > 0 ? .warning : .info, UpdateCopy.summary(result),
                   actionTitle: "查看", action: { copy.showUpdateResult(result) })
                .accessibilityIdentifier("update-result-banner")
        }
    }
}

struct UpdateResultPane: View {
    let copy: WorkingCopyModel
    let app: AppModel
    let report: CopyUpdateReport
    @Environment(\.svndockTheme) private var theme

    private var model: UpdateResultsModel { copy.updateResults }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader("更新结果", subtitle: UpdateCopy.summary(report), symbol: "arrow.down") {
                Button("返回变更", action: copy.dismissUpdateResult).buttonStyle(.themedLink)
            }
            if report.groups.isEmpty {
                EmptyState("这次更新没有文件变更", symbol: "checkmark.circle")
            } else {
                paths
                Divider()
                if let path = model.selectedConflict, copy.changes.isConflicted(path) {
                    PaneHeader("此文件有冲突", symbol: "exclamationmark.triangle") {
                        Button(ConflictCopy.resolve) { copy.showConflict(path) }.buttonStyle(.themedLink)
                    }
                }
                if model.selectedPath != nil {
                    ComparePane(copy: copy, app: app, context: .update)
                } else {
                    EmptyState("选择文件以比较更新前后", symbol: "arrow.left.and.right.text.vertical")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("update-result")
    }

    @ViewBuilder
    private var paths: some View {
        let height = min(DesignMetrics.updatePathsMaximumHeight,
                         Double(report.groups.count) * DesignMetrics.sectionHeight
                         + Double(report.count) * theme.fileRowHeight + DesignMetrics.medium)
        Group {
            if theme.isNative {
                List(selection: Binding(get: { model.selectedPath }, set: model.select)) {
                    pathSections
                }
                .listStyle(.plain)
            } else {
                List {
                    pathSections
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(theme.canvas)
            }
        }
        .frame(height: height)
        .accessibilityLabel("本次更新的文件")
        .accessibilityIdentifier("update-result-files")
    }

    private var pathSections: some View {
        ForEach(report.groups) { group in
            Section {
                ForEach(group.items) { item in
                    let isSelected = model.selectedPath == item.path
                    FileRow(name: item.path.name, directory: item.path.directory, isDirectory: item.isDirectory,
                            status: UpdateCopy.badge(item.action), selected: isSelected)
                        .padding(.horizontal, theme.isNative ? 0 : DesignMetrics.small)
                        .background(
                            !theme.isNative && isSelected ? theme.selection : Color.clear,
                            in: .rect(cornerRadius: theme.rowRadius)
                        )
                        .overlay(alignment: .leading) {
                            if !theme.isNative && isSelected && theme.showsSelectionBar {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(theme.accent)
                                    .frame(width: 2)
                                    .padding(.vertical, 3)
                            }
                        }
                        .tag(item.path)
                        .listRowInsets(.init(top: 0, leading: theme.isNative ? DesignMetrics.normal : DesignMetrics.small,
                                             bottom: 0, trailing: theme.isNative ? DesignMetrics.normal : DesignMetrics.small))
                        .onTapGesture {
                            if !theme.isNative { model.select(item.path) }
                        }
                }
            } header: {
                Text(UpdateCopy.action(group.action) + " · " + DesignFormat.count(group.items.count))
                    .font(DesignType.secondaryHeading)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

enum UpdateCopy {
    static func title(_ result: CopyUpdateReport) -> String {
        result.revision.map { "已更新到 " + DesignFormat.revision($0) } ?? "更新完成"
    }

    static func summary(_ result: CopyUpdateReport) -> String {
        let count = "\(DesignFormat.count(result.count)) 个文件"
        let suffix = result.conflictCount > 0 ? " · \(DesignFormat.count(result.conflictCount)) 个冲突" : ""
        let skipped = result.skippedCount > 0 ? " · \(DesignFormat.count(result.skippedCount)) 个未更新（仍有冲突）" : ""
        return title(result) + " · " + count + suffix + skipped
    }

    static func action(_ action: CopyUpdateAction) -> String {
        switch action {
        case .conflicted: "冲突"
        case .skipped: "未更新（仍有冲突）"
        case .obstructed: "受阻"
        case .updated: "已更新"
        case .merged: "已合并"
        case .added: "已新增"
        case .deleted: "已删除"
        case .replaced: "已替换"
        }
    }

    static func badge(_ action: CopyUpdateAction) -> StatusBadge.Kind {
        switch action {
        case .conflicted, .skipped, .obstructed: .conflict
        case .updated, .merged: .modified
        case .added: .added
        case .deleted: .deleted
        case .replaced: .replaced
        }
    }
}
