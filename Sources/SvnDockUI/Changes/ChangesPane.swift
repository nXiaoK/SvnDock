import SwiftUI
import SvnDockFeatures

struct ChangesPane: View {
    private enum GroupSheet: Identifiable {
        case create(Set<ChangePath>)
        case rename(ChangeGroup)

        var id: String {
            switch self {
            case .create: "create"
            case .rename(let group): "rename-\(group.id.uuidString)"
            }
        }
    }

    let copy: WorkingCopyModel
    var app: AppModel?
    var onOutlineFocus: (Bool) -> Void = { _ in }
    @State private var groupSheet: GroupSheet?
    private var model: ChangesModel { copy.changes }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(WorkspaceCopy.changes, subtitle: summary) {
                HStack(spacing: DesignMetrics.small) {
                    Button {
                        groupSheet = .create([])
                    } label: {
                        DesignIcon("folder.badge.plus", label: "新建分组")
                            .font(DesignType.body)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("新建变更分组")
                    .accessibilityIdentifier("new-change-group")
                    options
                }
            }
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
                               onCreateGroup: { groupSheet = .create($0) },
                               onRenameGroup: { groupSheet = .rename($0) },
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
        .sheet(item: $groupSheet) { request in
            switch request {
            case let .create(paths):
                ChangeGroupSheet(title: "新建变更分组", initialName: "", actionTitle: "创建",
                                 subtitle: paths.isEmpty ? "创建后可将变更文件拖入此分组，并按分组勾选或提交。"
                                     : "创建后将自动移入 \(DesignFormat.count(paths.count)) 个已选文件。") { name in
                    model.createGroup(named: name, initialPaths: paths)
                }
            case let .rename(group):
                ChangeGroupSheet(title: "重命名分组", initialName: group.name, actionTitle: "保存",
                                 subtitle: "修改分组名称，分组内的文件保持不变。") { name in
                    model.renameGroup(group.id, to: name)
                }
            }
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
            Button("新建分组…") { groupSheet = .create([]) }
            Divider()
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
        case .missingParent(let parent): "请先勾选复制或替换的上级目录“\(parent.value)”"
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

private struct ChangeGroupSheet: View {
    let title: String
    let actionTitle: String
    let subtitle: String
    let onConfirm: (String) -> Void

    @State private var name: String
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(title: String, initialName: String, actionTitle: String, subtitle: String,
         onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.actionTitle = actionTitle
        self.subtitle = subtitle
        self.onConfirm = onConfirm
        _name = State(initialValue: initialName)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Text(title)
                .font(DesignType.paneTitle)
            Text(subtitle)
                .font(DesignType.secondary)
                .foregroundStyle(.secondary)
            TextField("例如：登录功能、暂不提交", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit(confirm)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle, action: confirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DesignMetrics.large)
        .frame(width: 360)
        .onAppear { fieldFocused = true }
    }

    private func confirm() {
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed)
        dismiss()
    }
}
