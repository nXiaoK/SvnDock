import SwiftUI
import SvnDockFeatures

private struct SearchCommandKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

extension FocusedValues {
    var svndockSearch: (@MainActor () -> Void)? {
        get { self[SearchCommandKey.self] }
        set { self[SearchCommandKey.self] = newValue }
    }

    var svndockToggleSelection: (@MainActor () -> Void)? {
        get { self[ToggleSelectionCommandKey.self] }
        set { self[ToggleSelectionCommandKey.self] = newValue }
    }

    var svndockUpdateRevision: (@MainActor () -> Void)? {
        get { self[UpdateRevisionCommandKey.self] }
        set { self[UpdateRevisionCommandKey.self] = newValue }
    }

    var svndockChooseFolders: (@MainActor () -> Void)? {
        get { self[ChooseFoldersCommandKey.self] }
        set { self[ChooseFoldersCommandKey.self] = newValue }
    }

    var svndockCommandPalette: (@MainActor () -> Void)? {
        get { self[CommandPaletteCommandKey.self] }
        set { self[CommandPaletteCommandKey.self] = newValue }
    }
}

private struct CommandPaletteCommandKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct ToggleSelectionCommandKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct UpdateRevisionCommandKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct ChooseFoldersCommandKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

enum WorkspaceShortcut {
    static let changes = KeyboardShortcut("1")
    static let history = KeyboardShortcut("2")
    static let previousCopy = KeyboardShortcut("[", modifiers: [.option, .command])
    static let nextCopy = KeyboardShortcut("]", modifiers: [.option, .command])
    static let update = KeyboardShortcut("u")
    static let focusCommit = KeyboardShortcut(.return, modifiers: [.command, .shift])
    static let commit = KeyboardShortcut(.return)
    static let resolve = KeyboardShortcut("c", modifiers: [.command, .shift])
}

struct WorkspaceCommands: Commands {
    let model: AppModel
    var mergeWindows: MergeWindows?
    @FocusedValue(\.svndockSearch) private var search
    @FocusedValue(\.svndockToggleSelection) private var toggleSelection
    @FocusedValue(\.svndockUpdateRevision) private var updateRevision
    @FocusedValue(\.svndockChooseFolders) private var chooseFolders
    @FocusedValue(\.svndockCommandPalette) private var commandPalette

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(WorkspaceCopy.add) { chooseFolders?() }
                .keyboardShortcut("o")
                .disabled(chooseFolders == nil || !model.canManageCopies)
            Button(WorkspaceCopy.checkout) { model.presentManagementSheet(.checkout) }
                .keyboardShortcut("n")
                .disabled(!model.canCheckout)
        }
        CommandMenu("工作副本") {
            Button("命令面板…") { commandPalette?() }
                .keyboardShortcut("k")
                .disabled(commandPalette == nil)
            Divider()
            Button(WorkspaceCopy.changes) { model.selected?.setMode(.changes) }
                .keyboardShortcut(merge == nil ? WorkspaceShortcut.changes : nil)
                .disabled(model.selected == nil || merge != nil)
            Button(WorkspaceCopy.history) { model.selected?.setMode(.history) }
                .keyboardShortcut(merge == nil ? WorkspaceShortcut.history : nil)
                .disabled(model.selected == nil || merge != nil)
            Divider()
            Button(WorkspaceCopy.refresh) { model.selected?.requestRefresh() }
                .keyboardShortcut("r")
                .disabled(model.selected == nil)
            Button(WorkspaceCopy.checkServer) { model.selected?.checkServer() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selected == nil)
            Button(WorkspaceCopy.update) { model.selected?.update() }
                .keyboardShortcut(WorkspaceShortcut.update)
                .disabled(model.selected?.canUpdate != true)
            Button(WorkspaceCopy.updateAll) { model.updateAll() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(model.workingCopies.isEmpty || model.isUpdatingAll)
            Button(WorkspaceCopy.updateRevision) { updateRevision?() }
                .disabled(updateRevision == nil)
            Button(LocalEditCopy.title(.cleanup)) { model.selected?.performLocal(.cleanup) }
                .disabled(model.selected?.canCleanup != true)
            if let copy = model.selected {
                CopyLocationActions(model: model, copy: copy, includeLocalPath: true)
                Button(WorkspaceCopy.manageSparseChildren) { model.presentManagementSheet(.sparseChildren(copy.id)) }
                    .disabled(!model.canManageCopies || !copy.canManageSparseChildren)
                Button(WorkspaceCopy.rename) { model.presentManagementSheet(.rename(copy.id)) }
                    .disabled(!model.canManageCopies)
                Button(WorkspaceCopy.stopManaging) { model.presentManagementSheet(.stopManaging(copy.id)) }
                    .disabled(!model.canManageCopies || !copy.canStopManaging)
            }
            Divider()
            Button("上一个工作副本") { model.selectNeighbor(-1) }
                .keyboardShortcut(WorkspaceShortcut.previousCopy)
                .disabled(!model.canSelectNeighbor(-1))
            Button("下一个工作副本") { model.selectNeighbor(1) }
                .keyboardShortcut(WorkspaceShortcut.nextCopy)
                .disabled(!model.canSelectNeighbor(1))
        }
        CommandMenu("变更") {
            Button("搜索或筛选") { search?() }
                .keyboardShortcut("f")
                .disabled(search == nil)
            Button(WorkspaceCopy.activity) { model.activity.setPanelPresented(!model.activity.isPanelPresented) }
            Divider()
            Button(WorkspaceCopy.commit) { model.selected?.commit() }
                .keyboardShortcut(WorkspaceShortcut.commit)
                .disabled(changes == nil || model.selected?.canCommit != true)
            Button("聚焦提交说明") { changes?.requestCommitFocus() }
                .keyboardShortcut(WorkspaceShortcut.focusCommit)
                .disabled(changes?.acceptsDraftEdits != true)
            Button("勾选或取消勾选所选") { toggleSelection?() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(toggleSelection == nil)
            Button("仅提交所选…") {
                if let changes { changes.onlyCommitPaths(changes.selection) }
            }
            .disabled(changes?.toggleIncludesSelected == nil)
            Button("添加所选") { performLocal(.add) }
                .keyboardShortcut("a", modifiers: [.option, .command])
                .disabled(!canPerformLocal(.add))
            Button("还原所选…") { performLocal(.revert) }
                .keyboardShortcut(.delete)
                .disabled(!canPerformLocal(.revert))
            ForEach([LocalCopyAction.markDeleted, .restoreMissing, .clearMissingAddition, .restoreLineEndings], id: \.self) { action in
                Button(LocalEditCopy.title(action)) { performLocal(action) }
                    .disabled(!canPerformLocal(action))
            }
            if let copy = model.selected, let changes {
                LocalIgnoreMenu(copy: copy, paths: changes.selection)
                Button(IgnoreRulesSheet.projectTitle) { copy.openIgnoreRules() }
                    .disabled(!copy.canEditIgnoreRules)
                if changes.selection.count == 1, let path = changes.selection.first, changes.isConflicted(path) {
                    Button(ConflictCopy.resolve, action: copy.openConflictResolution)
                        .keyboardShortcut(WorkspaceShortcut.resolve)
                        .disabled(copy.merge.isPresented)
                }
            }
        }
        CommandMenu(WorkspaceCopy.history) {
            Button("查看所选的历史") { showSelectedHistory?() }
                .keyboardShortcut("y")
                .disabled(showSelectedHistory == nil)
            Button("显示整个工作副本的历史") { model.selected?.history.clearScope() }
                .disabled(model.selected?.mode != .history || model.selected?.history.scope == nil)
            Button("追溯") {
                if let copy = model.selected, let file = copy.history.detail.selectedFile {
                    copy.history.showBlame(for: file)
                }
            }
            .disabled(model.selected?.mode != .history || model.selected?.history.scope?.isDirectory != false
                      || revisionFiles?.selectedFile?.isDirectory != false)
            Divider()
            Button(HistoryWriteCopy.reverse) { model.selected?.requestReverseRevision() }
                .disabled(model.selected?.canReverseRevision != true)
            if let copy = model.selected, let file = revisionFiles?.selectedFile {
                Button(HistoryWriteCopy.restoreBefore) { copy.requestHistoryRestore(file, before: true) }
                    .disabled(!copy.canRestoreHistoryFile(file, before: true))
                Button(HistoryWriteCopy.restoreAfter) { copy.requestHistoryRestore(file, before: false) }
                    .disabled(!copy.canRestoreHistoryFile(file, before: false))
            }
        }
        CommandMenu("比较") {
            Button("下一处更改") { compare?.navigate(1) }
                .keyboardShortcut(merge == nil ? KeyboardShortcut(.downArrow, modifiers: [.option, .command]) : nil)
                .disabled(compare?.canNavigate(1) != true)
            Button("上一处更改") { compare?.navigate(-1) }
                .keyboardShortcut(merge == nil ? KeyboardShortcut(.upArrow, modifiers: [.option, .command]) : nil)
                .disabled(compare?.canNavigate(-1) != true)
            Button("下一个文件") { revisionFiles?.selectNeighbor(1) }
                .keyboardShortcut(.downArrow, modifiers: [.control, .command])
                .disabled(revisionFiles?.canSelectNeighbor(1) != true)
            Button("上一个文件") { revisionFiles?.selectNeighbor(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.control, .command])
                .disabled(revisionFiles?.canSelectNeighbor(-1) != true)
            Divider()
            Button("放大比较字号") { setFont(model.comparisonOptions.fontSize + 1) }
                .keyboardShortcut("+").disabled(compare == nil || model.comparisonOptions.fontSize >= 18)
            Button("缩小比较字号") { setFont(model.comparisonOptions.fontSize - 1) }
                .keyboardShortcut("-").disabled(compare == nil || model.comparisonOptions.fontSize <= 10)
            Button("重置比较字号") { setFont(12) }
                .keyboardShortcut("0").disabled(compare == nil || model.comparisonOptions.fontSize == 12)
        }
        CommandMenu("合并") {
            mergeChoice(.mine)
            mergeChoice(.theirs)
            mergeChoice(.mineThenTheirs)
            mergeChoice(.theirsThenMine)
            Divider()
            Button(MergeCopy.previous) { merge?.navigate(-1) }
                .keyboardShortcut(merge == nil ? nil : KeyboardShortcut(.upArrow, modifiers: [.option, .command]))
                .disabled(merge?.canNavigate(-1) != true)
            Button(MergeCopy.next) { merge?.navigate(1) }
                .keyboardShortcut(merge == nil ? nil : KeyboardShortcut(.downArrow, modifiers: [.option, .command]))
                .disabled(merge?.canNavigate(1) != true)
            Button(MergeCopy.allMine) { merge?.resolveAll(with: .mine) }
                .disabled(merge?.canChooseBlocks != true || merge?.conflictCount ?? 0 == 0)
            Button(MergeCopy.allTheirs) { merge?.resolveAll(with: .theirs) }
                .disabled(merge?.canChooseBlocks != true || merge?.conflictCount ?? 0 == 0)
            Button("编辑所选块…") { merge?.editBlock() }
                .disabled(merge?.canChooseBlocks != true || merge?.currentBlock == nil)
            Button(merge.map(MergeCopy.saveTitle) ?? MergeCopy.save) {
                mergeWindows?.activeCopy?.saveConflict()
            }
            .keyboardShortcut(merge == nil ? nil : KeyboardShortcut("s"))
            .disabled(mergeWindows?.activeCopy?.canSaveConflict != true)
        }
    }

    private var merge: MergeModel? { mergeWindows?.active }

    private func mergeChoice(_ choice: MergeChoice) -> some View {
        Button(MergeCopy.choice(choice)) { merge?.resolve(with: choice) }
            .keyboardShortcut(merge == nil ? nil : MergeCopy.shortcut(choice))
            .disabled(merge?.canResolve(merge?.currentBlock) != true)
    }

    private var changes: ChangesModel? {
        guard let copy = model.selected, copy.mode == .changes else { return nil }
        return copy.changes
    }

    private var compare: CompareModel? {
        guard let copy = model.selected else { return nil }
        if copy.mode == .history { return revisionFiles?.compare }
        if copy.updateResults.report != nil { return copy.updateResults.compare }
        return copy.shownCommitSummary == nil && copy.changes.selection.count == 1 ? copy.changes.compare : nil
    }

    private var revisionFiles: RevisionDetailModel? {
        guard let copy = model.selected, copy.mode == .history, copy.history.blame.version == nil,
              copy.history.detail.selectedFile != nil else { return nil }
        return copy.history.detail
    }

    private var showSelectedHistory: (@MainActor () -> Void)? {
        guard let copy = model.selected else { return nil }
        if let changes, changes.selection.count == 1, let path = changes.selection.first, let row = changes.historyRow(for: path) {
            return { copy.showFileHistory(path, isDirectory: row.isDirectory) }
        }
        if let file = revisionFiles?.selectedFile { return { copy.history.scopeToFile(file) } }
        return nil
    }

    private func setFont(_ size: Int) {
        var options = model.comparisonOptions
        options.fontSize = size
        model.setComparisonOptions(options)
    }

    private func canPerformLocal(_ action: LocalCopyAction) -> Bool {
        guard let changes, let copy = model.selected else { return false }
        return !copy.localTargets(action, at: changes.selection).isEmpty
    }

    private func performLocal(_ action: LocalCopyAction) {
        if let changes { model.selected?.performLocal(action, at: changes.selection) }
    }

}
