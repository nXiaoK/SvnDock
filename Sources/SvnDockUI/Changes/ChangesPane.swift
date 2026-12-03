import SwiftUI
import SvnDockFeatures

struct ChangesPane: View {
    let copy: WorkingCopyModel
    var app: AppModel?
    var onOutlineFocus: (Bool) -> Void = { _ in }
    private var model: ChangesModel { copy.changes }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(WorkspaceCopy.changes, subtitle: summary) { options }
            CopyIssueBanner(copy: copy, app: app)
            CommitNotice(copy: copy)
            UpdateResultBanner(copy: copy)
            if model.hasIncompleteUpdate {
                Banner(.warning, "上次更新没有完成", actionTitle: "继续更新",
                       action: { copy.update() }, actionEnabled: copy.canUpdate)
                    .accessibilityIdentifier("incomplete-update")
            }
            ZStack {
                ChangesOutline(copy: copy, projection: model.outline, phase: model.phase,
                               selection: model.selection, expansion: model.expansion, sectionReveal: model.pendingSectionReveal,
                               checksEnabled: model.acceptsDraftEdits, onFocusChanged: onOutlineFocus,
                               onOpenFile: { path in
                                   guard let app else { return }
                                   DiffInspectorWindows.shared.openWorkingCopyFile(path, in: copy, app: app)
                               })
                if model.outline.roots.isEmpty { empty }
            }
            CommitComposer(message: Binding(get: { model.commitMessage }, set: model.setCommitMessage),
                           checkedCount: model.checkedCount, disabledReason: commitDisabledReason,
                           recovery: copy.commitConflictCount > 0
                               ? .init(title: "解决冲突") { copy.showConflicts(preferred: model.selection.first) } : nil,
                           recentMessages: model.recentCommitMessages, requiredParentCount: model.requiredParentCount,
                           lineEndingPreview: copy.lineEndingPreview,
                           keepLineEndings: Binding(get: { model.keepsRepositoryLineEndings },
                                                    set: model.setKeepsRepositoryLineEndings),
                           isEditable: model.acceptsDraftEdits,
                           progress: copy.operation?.action == .commit ? copy.operation : nil, stop: copy.stopWrite,
                           editorHeight: model.composerEditorHeight ?? DesignMetrics.messageHeight,
                           resize: { model.rememberComposerEditorHeight(Double($0)) }, focusRequest: model.commitFocusRequest,
                           didFocus: model.didFocusCommitMessage, commit: { copy.commit() })
        }
    }

    private var commitDisabledReason: String? {
        if copy.commitConflictCount > 0 { return "有冲突需要解决" }
        if let block = model.commitBlock { return block.title }
        if copy.hasUnconfirmedDraft { return "请先核对上次提交" }
        return copy.canCommit ? nil : "暂时无法提交"
    }

    private var summary: String? {
        guard let counts = model.counts else { return nil }
        let changes = "\(DesignFormat.count(counts.changes)) 个实际变更"
        guard counts.conflicts > 0 else { return changes }
        return changes + " · \(DesignFormat.count(counts.conflicts)) 个冲突"
    }

    private var options: some View {
        Menu {
            Picker("布局", selection: Binding(get: { model.style }, set: { model.setStyle($0) })) {
                Text("平铺").tag(ChangeViewStyle.flat)
                Text("树形").tag(ChangeViewStyle.tree)
            }
            Toggle("显示已忽略", isOn: Binding(get: { model.showIgnored }, set: model.setShowIgnored))
            Button(IgnoreRulesSheet.projectTitle) { copy.openIgnoreRules() }
                .disabled(!copy.canEditIgnoreRules)
            Picker("排序", selection: Binding(get: { model.sort }, set: { model.setSort($0) })) {
                Text("按路径").tag(ChangeSortOrder.path)
                Text("按文件名").tag(ChangeSortOrder.name)
            }
        } label: {
            DesignIcon("ellipsis", label: "变更视图选项")
                .font(DesignType.body)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private var empty: some View {
        if !model.outline.filter.isEmpty {
            EmptyState("没有匹配“\(model.outline.filter)”的文件", symbol: "magnifyingglass",
                       actionTitle: "清除筛选", action: { model.setFilter("") })
        } else if model.counts != nil {
            EmptyState("没有本地更改", symbol: "checkmark.circle")
        } else if model.phase == .failed {
            EmptyState("无法读取变更", symbol: "exclamationmark.triangle",
                       actionTitle: WorkspaceCopy.refresh, action: copy.requestRefresh)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("正在读取变更")
        }
    }
}

private extension CommitBlock {
    var title: String {
        switch self {
        case .nothingChecked: "没有勾选任何文件"
        case .missingMessage: "请填写提交说明"
        case .operationRunning: "正在执行其它操作"
        case .scopeUpdating: "正在更新勾选范围"
        }
    }
}

extension ChangeSectionKind {
    var title: String {
        switch self {
        case .conflicts: "冲突"
        case .changes: "变更"
        case .lineEndings: "仅换行符不同"
        case .unversioned: "未纳管"
        case .missing: "缺失"
        case .ignored: "已忽略"
        }
    }
}
