import AppKit
import SwiftUI
import SvnDockFeatures
import UniformTypeIdentifiers

@MainActor
struct MainWindow: View {
    private var theme: DesignTheme { DesignTheme.of(model.workspacePreferences.theme) }
    let model: AppModel
    var restoresColumns = false
    var softwareUpdate: SoftwareUpdateModel?
    var openSoftwareUpdate: (@MainActor () -> Void)?
    var openTerminal: @MainActor (String) -> Bool = TerminalCertificateGuide.open
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var outlineFocusedCopyID: UUID?
    @State private var revisionCopy: WorkingCopyModel?
    @State private var choosingFolders = false
    @State private var showsCommandPalette = false
    @FocusState private var searchFocused: Bool

    init(model: AppModel, restoresColumns: Bool = false, softwareUpdate: SoftwareUpdateModel? = nil,
         openSoftwareUpdate: (@MainActor () -> Void)? = nil,
         openTerminal: @escaping @MainActor (String) -> Bool = TerminalCertificateGuide.open,
         showsCommandPaletteInitially: Bool = false) {
        self.model = model
        self.restoresColumns = restoresColumns
        self.softwareUpdate = softwareUpdate
        self.openSoftwareUpdate = openSoftwareUpdate
        self.openTerminal = openTerminal
        _showsCommandPalette = State(initialValue: showsCommandPaletteInitially)
    }

    var body: some View {
        navigation
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: DesignMetrics.windowMinimum.width, minHeight: DesignMetrics.windowMinimum.height)
        .designTheme(model.workspacePreferences)
        .background { HunkUndoRegistration(copy: model.selected, token: model.selected?.hunkUndoID).frame(width: 0, height: 0) }
        .overlay(alignment: .topTrailing) {
            if model.activity.isPanelPresented {
                ZStack(alignment: .topTrailing) {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { model.activity.setPanelPresented(false) }
                        .accessibilityHidden(true)
                    ActivityPanel(center: model.activity, openUpdate: model.openUpdateResult,
                                  canRestore: model.canRestoreSnapshot, restore: { model.restoreSnapshot($0) })
                        .environment(\.svndockTheme, theme)
                        .padding(.top, theme.isNative ? DesignMetrics.small : 12)
                        .padding(.bottom, theme.isNative ? 0 : 12)
                        .padding(.trailing, theme.isNative ? DesignMetrics.searchWidth + DesignMetrics.normal : 12)
                        .onExitCommand { model.activity.setPanelPresented(false) }
                }
            }
        }
        .overlay {
            if showsCommandPalette {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { showsCommandPalette = false }
                        .accessibilityHidden(true)
                    CommandPaletteView(
                        model: model,
                        openUpdateRevision: { revisionCopy = $0 },
                        openSoftwareUpdate: openSoftwareUpdate,
                        dismiss: { showsCommandPalette = false }
                    )
                    .environment(\.svndockTheme, theme)
                    .padding(.top, 56)
                }
            }
        }
        .navigationTitle(model.selected?.name ?? WorkspaceCopy.productName)
        .navigationSubtitle(model.selected.map(WorkspaceCopy.subtitle) ?? "")
        .toolbar { toolbar }
        .focusedSceneValue(\.svndockSearch, focusSearchAction)
        .focusedSceneValue(\.svndockToggleSelection, toggleSelectionAction)
        .focusedSceneValue(\.svndockUpdateRevision, revisionAction)
        .focusedSceneValue(\.svndockChooseFolders, model.canManageCopies ? chooseFolders : nil)
        .focusedSceneValue(\.svndockCommandPalette, { showsCommandPalette.toggle() })
        .fileImporter(isPresented: $choosingFolders, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case let .success(folders) = result { model.addExistingCopies(folders) }
        }
        .sheet(item: $revisionCopy) { UpdateRevisionSheet(copy: $0) }
        .sheet(item: managementSheet) { management($0) }
        .sheet(item: signInPrompt) { SignInSheet(prompt: $0, credentials: model.credentials) }
        .sheet(item: recoverySheet) { recovery($0) }
        .sheet(item: localConfirmation) { request in
            if let copy = model.selected {
                CopyConfirmationSheet(title: "\(LocalEditCopy.verb(request.action)) \(DesignFormat.count(request.itemCount)) 个项目？",
                                      explanation: LocalEditCopy.warning(request.action, includesAdditions: request.includesAdditions),
                                      actionTitle: LocalEditCopy.verb(request.action),
                                      confirm: { copy.confirmLocal(request) }, dismiss: copy.cancelLocalConfirmation)
            }
        }
        .sheet(item: ignoreRulesEditor) { editor in
            if let copy = model.selected { IgnoreRulesSheet(copy: copy, editor: editor) }
        }
        .sheet(item: historyConfirmation) { request in
            if let copy = model.selected {
                CopyConfirmationSheet(title: HistoryWriteCopy.title(request.kind), explanation: HistoryWriteCopy.explanation(request),
                                      actionTitle: HistoryWriteCopy.action(request.kind), confirm: { copy.confirmHistoryWrite(request) },
                                      dismiss: copy.cancelHistoryConfirmation)
            }
        }
    }

    private var showsWelcome: Bool { model.loadState == .ready && model.workingCopies.isEmpty }

    @ViewBuilder
    private var navigation: some View {
        if showsWelcome {
            NavigationSplitView(columnVisibility: $visibility) {
                sidebar
            } detail: {
                VStack(spacing: 0) {
                    workspaceIssues
                    WelcomePane(model: model, chooseFolders: chooseFolders)
                }
            }
        } else {
            NavigationSplitView(columnVisibility: $visibility) {
                sidebar
            } content: {
                VStack(spacing: 0) {
                    workspaceIssues
                    content
                }
                .background {
                    if restoresColumns {
                        ColumnRestoration(widths: model.columnWidths, ready: model.loadState == .ready,
                                          resized: model.rememberColumnWidths)
                    }
                }
                .background(theme.canvas)
                .navigationSplitViewColumnWidth(min: DesignMetrics.contentMinimum, ideal: DesignMetrics.contentIdeal,
                                                max: DesignMetrics.contentMaximum)
            } detail: {
                WorkspaceDetail(model: model)
                    .frame(minWidth: DesignMetrics.detailMinimum)
                    .background(theme.canvas)
            }
        }
    }

    private var sidebar: some View {
        WorkingCopySidebar(model: model, chooseFolders: chooseFolders)
            .navigationSplitViewColumnWidth(min: DesignMetrics.sidebarMinimum, ideal: DesignMetrics.sidebarIdeal,
                                            max: DesignMetrics.sidebarMaximum)
    }

    private func chooseFolders() {
        if model.canManageCopies { choosingFolders = true }
    }

    private var managementSheet: Binding<CopyManagementSheet?> {
        Binding(get: { model.managementSheet }, set: { if $0 == nil { model.dismissManagementSheet() } })
    }

    @ViewBuilder
    private func management(_ sheet: CopyManagementSheet) -> some View {
        switch sheet {
        case .checkout:
            CheckoutSheet(model: model)
        case .relocate(let id):
            if let copy = model.workingCopies.first(where: { $0.id == id }) {
                RelocateCopySheet(model: model, copy: copy)
            }
        case .rename(let id):
            if let copy = model.workingCopies.first(where: { $0.id == id }) {
                RenameCopySheet(model: model, copy: copy)
            }
        case .stopManaging(let id):
            if let copy = model.workingCopies.first(where: { $0.id == id }) {
                CopyConfirmationSheet(title: "停止管理 1 个工作副本？",
                                      explanation: "磁盘上的“\(copy.name)”会保留。SvnDock 将清除它的草稿、缓存和界面状态，草稿无法恢复。",
                                      actionTitle: "停止管理",
                                      confirm: {
                                          if model.stopManaging(id) != nil { model.dismissManagementSheet() }
                                      }, dismiss: model.dismissManagementSheet)
            }
        case .sparseChildren(let id):
            if let copy = model.workingCopies.first(where: { $0.id == id }) {
                SparseChildrenSheet(model: model, copy: copy)
            }
        }
    }

    private var workspaceIssues: some View {
        CopyIssueBanner(issues: model.workspaceIssues, canRecover: { model.canRecover($0) },
                        recover: { model.recover($0, receiveText: WorkspaceCopy.copyToPasteboard) },
                        dismiss: model.dismissWorkspaceIssue)
    }

    private var signInPrompt: Binding<SignInPrompt?> {
        Binding(get: { model.credentials.prompt }, set: { if $0 == nil, model.credentials.prompt != nil { model.credentials.dismiss() } })
    }

    private var recoverySheet: Binding<WorkspaceRecoverySheet?> {
        Binding(get: { model.recoverySheet }, set: { if $0 == nil { model.dismissRecoverySheet() } })
    }

    @ViewBuilder
    private func recovery(_ sheet: WorkspaceRecoverySheet) -> some View {
        switch sheet {
        case .certificate(let help):
            CertificateHelpSheet(model: model, help: help, openTerminal: openTerminal)
        case .svnSettings(let issue):
            SvnSettingsSheet(model: model, issue: issue)
        case .upgrade(let prompt):
            CopyConfirmationSheet(title: "升级 1 个工作副本？",
                                  explanation: "“\(prompt.copyName)”的工作副本格式将升级。此更改无法撤销，旧版 SVN 可能无法再读取它。",
                                  actionTitle: "升级工作副本", confirm: { model.upgrade(prompt) },
                                  dismiss: model.dismissRecoverySheet)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let copy = model.selected {
            if copy.mode == .changes {
                ChangesPane(copy: copy, app: model) { focused in
                    if focused { outlineFocusedCopyID = copy.id }
                    else if outlineFocusedCopyID == copy.id { outlineFocusedCopyID = nil }
                }
                .id(copy.id)
            } else {
                HistoryPane(copy: copy, app: model).id(copy.id)
            }
        } else {
            theme.canvas
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if showsWelcome {
            ToolbarItem(placement: .primaryAction) { activityButton }
        } else {
            copyToolbar
        }
    }

    private var activityButton: some View {
        Button { model.activity.setPanelPresented(!model.activity.isPanelPresented) } label: {
            ActivityToolbarIcon(activity: model.activity)
        }
    }

    @ToolbarContentBuilder
    private var copyToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ThemedSegmentedPicker(
                options: WorkingCopyModel.Mode.allCases.map { ($0, WorkspaceCopy.mode($0)) },
                selection: mode,
                disabled: model.selected == nil
            )
            .environment(\.svndockTheme, theme)
            .fixedSize()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if theme.isNative {
                Button { model.selected?.update() } label: {
                    let count = WorkspaceCopy.incomingCount(model.selected?.incoming)
                    Label {
                        HStack(spacing: DesignMetrics.tight) {
                            Text(WorkspaceCopy.update)
                            if count > 0 {
                                Text(DesignFormat.count(count)).monospacedDigit().foregroundStyle(theme.accent)
                            }
                        }
                    } icon: {
                        Image(systemName: "arrow.down")
                    }
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel(WorkspaceCopy.incomingSummary(model.selected?.incoming).map { "更新，" + $0 } ?? WorkspaceCopy.update)
                }
                .disabled(model.selected?.canUpdate != true)
                .help(WorkspaceCopy.update)
                .accessibilityIdentifier("toolbar-update")
                Button { changes?.requestCommitFocus() } label: {
                    Label(WorkspaceCopy.commit, systemImage: "arrow.up").labelStyle(.titleAndIcon)
                }
                .disabled(changes?.acceptsDraftEdits != true)
                .help(WorkspaceCopy.commit)
                .accessibilityIdentifier("toolbar-commit")
            } else {
                Button { showsCommandPalette.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Text(theme.kind == .raycast ? "搜索命令、文件或修订…" : "搜索文件、修订、命令…")
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        Keycap("⌘K")
                    }
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(theme.surface2, in: .rect(cornerRadius: theme.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .environment(\.svndockTheme, theme)
                .help("打开命令面板 (⌘K)")
                .accessibilityIdentifier("toolbar-command-palette")

                Button { model.selected?.update() } label: {
                    let count = WorkspaceCopy.incomingCount(model.selected?.incoming)
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down").font(.system(size: 11.5))
                        Text(WorkspaceCopy.update)
                        if count > 0 {
                            Text(DesignFormat.count(count))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(theme.kind == .linear ? theme.accent : .primary)
                        }
                    }
                    .fixedSize()
                }
                .buttonStyle(.themedSecondary)
                .environment(\.svndockTheme, theme)
                .disabled(model.selected?.canUpdate != true)
                .help(WorkspaceCopy.update)
                .accessibilityIdentifier("toolbar-update")

                Button {
                    if let copy = model.selected { revisionCopy = copy }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "scope").font(.system(size: 11.5))
                        Text(WorkspaceCopy.updateRevision)
                    }
                    .fixedSize()
                }
                .buttonStyle(.themedSecondary)
                .environment(\.svndockTheme, theme)
                .disabled(model.selected?.canUpdate != true)
                .help(WorkspaceCopy.updateRevision)
                .accessibilityIdentifier("toolbar-update-revision")

                Button { changes?.requestCommitFocus() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up").font(.system(size: 11.5))
                        Text(WorkspaceCopy.commit)
                        Keycap("⌘↩", onAccent: true)
                    }
                    .fixedSize()
                }
                .buttonStyle(.themedPrimary)
                .environment(\.svndockTheme, theme)
                .disabled(changes?.acceptsDraftEdits != true)
                .help(WorkspaceCopy.commit)
                .accessibilityIdentifier("toolbar-commit")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let update = softwareUpdate?.availableUpdate, let openSoftwareUpdate {
                Button(action: openSoftwareUpdate) {
                    let ready: Bool = {
                        if case .readyToRestart = softwareUpdate?.installPhase { return true }
                        return false
                    }()
                    Label(ready ? "重启更新 \(update.version)" : "新版本 \(update.version)",
                          systemImage: ready ? "arrow.clockwise.circle.fill" : "arrow.down.circle")
                        .labelStyle(.titleAndIcon)
                }
                .help("打开软件更新窗口")
                .accessibilityIdentifier("toolbar-software-update")
            }
            Button { model.selected?.requestRefresh() } label: { DesignIcon("arrow.clockwise", label: WorkspaceCopy.refresh) }
                .disabled(model.selected == nil)
            activityButton
            Menu {
                if let copy = model.selected {
                    Button(WorkspaceCopy.checkServer) { copy.checkServer() }
                    Button(WorkspaceCopy.updateRevision) { revisionCopy = copy }.disabled(!copy.canUpdate)
                    Button(LocalEditCopy.title(.cleanup)) { copy.performLocal(.cleanup) }.disabled(!copy.canCleanup)
                    Divider()
                    CopyLocationActions(model: model, copy: copy)
                }
            } label: {
                DesignIcon("ellipsis", label: WorkspaceCopy.more)
            }
            .menuIndicator(.hidden)
            .disabled(model.selected == nil)
        }
        ToolbarItem(placement: .automatic) {
            HStack(spacing: DesignMetrics.tight) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(searchPrompt, text: filter)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel(searchPrompt)
                    .help(history == nil ? WorkspaceCopy.filter : "按回车搜索说明、作者或路径，也可输入修订号")
                    .onSubmit { history?.submitSearch() }
                if !filter.wrappedValue.isEmpty {
                    Button {
                        if let history { history.clearSearch() }
                        else { changes?.setFilter("") }
                    } label: {
                        DesignIcon("xmark.circle.fill", label: history == nil ? "清除筛选" : "清除搜索")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }
            .font(DesignType.toolbar)
            .padding(.horizontal, DesignMetrics.small)
            .padding(.vertical, DesignMetrics.tight)
            .frame(width: DesignMetrics.searchWidth)
            .disabled(changes == nil && history?.isAvailable != true)
        }
    }

    private var changes: ChangesModel? {
        guard let selected = model.selected, selected.mode == .changes else { return nil }
        return selected.changes
    }

    private var history: HistoryModel? {
        guard let selected = model.selected, selected.mode == .history else { return nil }
        return selected.history
    }

    private var focusSearchAction: (@MainActor () -> Void)? {
        guard changes != nil || history?.isAvailable == true else { return nil }
        return { searchFocused = true }
    }

    private var toggleSelectionAction: (@MainActor () -> Void)? {
        guard let outlineFocusedCopyID, outlineFocusedCopyID == model.selectedID,
              let changes, changes.toggleIncludesSelected != nil else { return nil }
        return { changes.toggleCommitPaths(changes.selection) }
    }

    private var revisionAction: (@MainActor () -> Void)? {
        guard let copy = model.selected, copy.canUpdate else { return nil }
        return { revisionCopy = copy }
    }

    private var localConfirmation: Binding<LocalCopyConfirmation?> {
        Binding(get: { model.selected?.localConfirmation }, set: { if $0 == nil { model.selected?.cancelLocalConfirmation() } })
    }

    private var ignoreRulesEditor: Binding<CopyIgnoreRulesEditor?> {
        Binding(get: { model.selected?.ignoreRulesEditor }, set: { if $0 == nil { model.selected?.dismissIgnoreRules() } })
    }

    private var historyConfirmation: Binding<HistoryWriteConfirmation?> {
        Binding(get: { model.selected?.historyConfirmation }, set: { if $0 == nil { model.selected?.cancelHistoryConfirmation() } })
    }

    private var filter: Binding<String> {
        if let history { return Binding(get: { history.searchText }, set: history.setSearchText) }
        return Binding(get: { changes?.filter ?? "" }, set: { changes?.setFilter($0) })
    }

    private var searchPrompt: String {
        model.selected?.mode == .history ? WorkspaceCopy.searchHistory : WorkspaceCopy.filter
    }

    private var mode: Binding<WorkingCopyModel.Mode> {
        Binding(get: { model.selected?.mode ?? .changes }, set: { model.selected?.setMode($0) })
    }
}

@MainActor
private struct WorkspaceDetail: View {
    let model: AppModel

    var body: some View {
        if let copy = model.selected {
            if copy.mode == .changes {
                if let report = copy.updateResults.report {
                    UpdateResultPane(copy: copy, app: model, report: report).id(report.id)
                } else if let summary = copy.shownCommitSummary {
                    CommitResultPane(copy: copy, summary: summary)
                } else if !copy.finderPreviewPaths.isEmpty {
                    FinderSelectionPane(paths: copy.finderPreviewPaths)
                } else {
                    switch copy.changes.selection.count {
                    case 0:
                        OverviewPane(copy: copy, activity: model.activity)
                    case 1:
                        if let path = copy.changes.selection.first, copy.changes.isConflicted(path) {
                            ConflictDetailPane(copy: copy, path: path).id(copy.id)
                        } else {
                            ComparePane(copy: copy, app: model).id(copy.id)
                        }
                    default:
                        MultiSelectionPane(copy: copy)
                    }
                }
            } else {
                RevisionDetailPane(copy: copy, app: model).id(copy.id)
            }
        } else {
            switch model.loadState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("正在读取工作副本")
            case .failed:
                EmptyState("无法读取工作副本", symbol: "exclamationmark.triangle")
            case .ready:
                EmptyState("选择工作副本", symbol: "folder")
            }
        }
    }
}

private struct FinderSelectionPane: View {
    let paths: [ChangePath]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.normal) {
                Text("Finder 中所选项目").font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
                ForEach(paths, id: \.self) { path in
                    Label(path.value, systemImage: "doc")
                        .font(DesignType.body).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            .padding(DesignMetrics.large)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
public struct SvnDockScene: Scene {
    private let lifecycle: SvnDockLifecycle
    private let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var mergeWindows = MergeWindows()
    @State private var softwareUpdate = SoftwareUpdateModel()
    @State private var showsFirstRunGuide = false

    public init(lifecycle: SvnDockLifecycle) {
        self.lifecycle = lifecycle
        model = lifecycle.model
    }

    public var body: some Scene {
        Window(WorkspaceCopy.productName, id: "main") {
            MainWindow(model: model, restoresColumns: true, softwareUpdate: softwareUpdate,
                       openSoftwareUpdate: showSoftwareUpdate)
                .onAppear { [openWindow] in lifecycle.bindMainWindow { openWindow(id: "main") } }
                .onChange(of: model.loadState, initial: true) {
                    if model.claimFirstRunGuide() { showsFirstRunGuide = true }
                }
                .task(id: model.loadState == .ready && model.workspacePreferences.automaticallyChecksForUpdates) {
                    guard model.loadState == .ready, model.workspacePreferences.automaticallyChecksForUpdates else { return }
                    await softwareUpdate.checkAutomaticallyIfNeeded(enabled: true)
                }
                .sheet(isPresented: $showsFirstRunGuide) {
                    FirstRunGuide(systemSettings: lifecycle.systemSettings) { showsFirstRunGuide = false }
                }
                .onChange(of: model.workingCopies.filter { $0.merge.isPresented }.map(\.id), initial: true) {
                    mergeWindows.synchronize(model.workingCopies, app: model)
                }
                .onChange(of: model.workingCopies.map(\.id)) { oldIDs, newIDs in
                    let removed = Set(oldIDs).subtracting(newIDs)
                    for id in removed { DiffInspectorWindows.shared.closeWindows(for: id) }
                }
        }
        .defaultSize(width: DesignMetrics.windowIdeal.width, height: DesignMetrics.windowIdeal.height)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            WorkspaceCommands(model: model, mergeWindows: mergeWindows)
            CommandGroup(after: .appInfo) {
                Button(SoftwareUpdateView.checkTitle, action: showSoftwareUpdate)
            }
        }
        Settings {
            WorkspaceSettingsView(model: model, systemSettings: lifecycle.systemSettings,
                                  checkForSoftwareUpdates: showSoftwareUpdate)
        }
        MenuBarExtra(WorkspaceCopy.productName, systemImage: "square.stack.3d.up", isInserted: menuBarVisible) {
            MenuBarPanel(model: model, openMainWindow: lifecycle.openMainWindow, quit: lifecycle.quit)
                .designTheme(model.workspacePreferences)
        }
        .menuBarExtraStyle(.window)
        Window("软件更新", id: SoftwareUpdateView.windowID) {
            SoftwareUpdateView(
                model: softwareUpdate,
                automaticallyChecks: Binding(
                    get: { model.workspacePreferences.automaticallyChecksForUpdates },
                    set: { value in
                        var preferences = model.workspacePreferences
                        preferences.automaticallyChecksForUpdates = value
                        model.setWorkspacePreferences(preferences)
                    }
                ),
                hasRunningOperations: model.activity.hasRunningOperations
            )
            .designTheme(model.workspacePreferences)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }

    private func showSoftwareUpdate() { openWindow(id: SoftwareUpdateView.windowID) }

    private var menuBarVisible: Binding<Bool> {
        Binding(get: { model.loadState != .loading && model.workspacePreferences.showsMenuBarIcon }, set: { value in
            guard model.loadState != .loading else { return }
            var preferences = model.workspacePreferences
            preferences.showsMenuBarIcon = value
            model.setWorkspacePreferences(preferences)
        })
    }
}
