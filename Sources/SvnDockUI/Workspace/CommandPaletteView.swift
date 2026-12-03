import SwiftUI
import SvnDockFeatures

@MainActor
struct CommandPaletteAction: Identifiable {
    enum Group: String, CaseIterable {
        case workingCopy = "工作副本操作"
        case snapshot = "会话快照"
        case navigation = "导航与切换"
        case appearance = "主题与外观"
    }

    let id: String
    let group: Group
    let title: String
    let subtitle: String?
    let symbol: String
    let shortcut: String?
    let keywords: [String]
    let perform: @MainActor () -> Void

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if title.localizedStandardContains(trimmed) { return true }
        if let subtitle, subtitle.localizedStandardContains(trimmed) { return true }
        return keywords.contains { $0.localizedStandardContains(trimmed) }
    }
}

@MainActor
struct CommandPaletteView: View {
    @Environment(\.svndockTheme) private var theme
    let model: AppModel
    let openUpdateRevision: @MainActor (WorkingCopyModel) -> Void
    let openSoftwareUpdate: (@MainActor () -> Void)?
    let dismiss: @MainActor () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var queryFocused: Bool

    var body: some View {
        let filtered = filteredActions
        let clampedIndex = filtered.isEmpty ? 0 : min(selectedIndex, filtered.count - 1)
        let radius: CGFloat = theme.isNative ? DesignMetrics.cardRadius : (theme.kind == .raycast ? 14 : theme.cardRadius)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("输入命令、工作副本或主题…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($queryFocused)
                    .onSubmit { execute(filtered, at: clampedIndex) }
                    .accessibilityIdentifier("command-palette-input")
                if !query.isEmpty {
                    Button { query = "" } label: { DesignIcon("xmark.circle.fill", label: "清除搜索") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
                Keycap("ESC")
            }
            .padding(.horizontal, 16)
            .frame(height: 48)

            Rectangle().fill(theme.line).frame(height: 1)

            if filtered.isEmpty {
                Text("没有匹配的命令")
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(grouped(filtered), id: \.group) { section in
                                Text(section.group.rawValue)
                                    .font(theme.eyebrowFont)
                                    .tracking(theme.usesMonoEyebrow ? 0.5 : 0)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, DesignMetrics.small)
                                    .padding(.top, DesignMetrics.small)
                                    .padding(.bottom, 2)
                                ForEach(section.items) { entry in
                                    let selected = entry.index == clampedIndex
                                    row(entry.action, selected: selected)
                                        .id(entry.action.id)
                                        .onTapGesture {
                                            selectedIndex = entry.index
                                            execute(filtered, at: entry.index)
                                        }
                                }
                            }
                        }
                        .padding(DesignMetrics.small)
                    }
                    .frame(maxHeight: 320)
                    .onChange(of: clampedIndex) { _, newIndex in
                        if filtered.indices.contains(newIndex) {
                            proxy.scrollTo(filtered[newIndex].id, anchor: .center)
                        }
                    }
                }
            }

            Rectangle().fill(theme.line).frame(height: 1)

            HStack(spacing: DesignMetrics.normal) {
                HStack(spacing: 5) {
                    Image(systemName: "folder").font(.system(size: 11.5)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(WorkspaceCopy.productName).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text("选择").font(.system(size: 11)).foregroundStyle(.secondary)
                    Keycap("↑")
                    Keycap("↓")
                }
                Rectangle().fill(theme.line).frame(width: 1, height: 14)
                HStack(spacing: 4) {
                    Text("执行").font(.system(size: 11)).foregroundStyle(.secondary)
                    Keycap("↩")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 38)
            .background(theme.isNative ? Color.clear : theme.canvas)
        }
        .frame(width: 580)
        .background {
            if theme.isNative {
                RoundedRectangle(cornerRadius: radius).fill(.regularMaterial)
            } else {
                RoundedRectangle(cornerRadius: radius).fill(theme.kind == .raycast ? theme.surface2 : theme.canvas)
            }
        }
        .clipShape(.rect(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(theme.lineStrong, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.35), radius: 28, y: 12)
        .accessibilityIdentifier("command-palette")
        .onAppear { queryFocused = true }
        .onChange(of: query) { selectedIndex = 0 }
        .onKeyPress(.upArrow) {
            guard !filtered.isEmpty else { return .ignored }
            selectedIndex = (clampedIndex - 1 + filtered.count) % filtered.count
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !filtered.isEmpty else { return .ignored }
            selectedIndex = (clampedIndex + 1) % filtered.count
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func row(_ action: CommandPaletteAction, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: action.symbol)
                .font(.system(size: 12))
                .foregroundStyle(selected ? (theme.kind == .raycast ? theme.highlight : theme.accent) : .secondary)
                .frame(width: 24, height: 24)
                .background(theme.isNative ? Color.clear : theme.surface4, in: .rect(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle = action.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if let shortcut = action.shortcut {
                Keycap(shortcut)
            }
        }
        .padding(.horizontal, DesignMetrics.small)
        .padding(.vertical, 6)
        .background(
            selected ? (theme.isNative ? Color.accentColor.opacity(0.16) : theme.selection) : Color.clear,
            in: .rect(cornerRadius: max(5, theme.rowRadius))
        )
        .overlay(alignment: .leading) {
            if selected && theme.showsSelectionBar {
                RoundedRectangle(cornerRadius: 1)
                    .fill(theme.accent)
                    .frame(width: 2)
                    .padding(.vertical, 4)
            }
        }
        .contentShape(.rect)
    }

    private func execute(_ actions: [CommandPaletteAction], at index: Int) {
        guard actions.indices.contains(index) else { return }
        let action = actions[index]
        dismiss()
        action.perform()
    }

    private struct IndexedAction: Identifiable {
        let index: Int
        let action: CommandPaletteAction
        var id: String { action.id }
    }

    private struct SectionGroup {
        let group: CommandPaletteAction.Group
        let items: [IndexedAction]
    }

    private func grouped(_ actions: [CommandPaletteAction]) -> [SectionGroup] {
        var indexed: [CommandPaletteAction.Group: [IndexedAction]] = [:]
        for (index, action) in actions.enumerated() {
            indexed[action.group, default: []].append(IndexedAction(index: index, action: action))
        }
        return CommandPaletteAction.Group.allCases.compactMap { group in
            guard let items = indexed[group], !items.isEmpty else { return nil }
            return SectionGroup(group: group, items: items)
        }
    }

    private var filteredActions: [CommandPaletteAction] {
        allActions.filter { $0.matches(query) }
    }

    private var allActions: [CommandPaletteAction] {
        var result: [CommandPaletteAction] = []

        if let copy = model.selected {
            if copy.canUpdate {
                result.append(CommandPaletteAction(
                    id: "update", group: .workingCopy, title: WorkspaceCopy.update, subtitle: copy.name,
                    symbol: "arrow.down", shortcut: "⌘U", keywords: ["update", "pull", "svn", "更新"]
                ) { copy.update() })
                result.append(CommandPaletteAction(
                    id: "update-revision", group: .workingCopy, title: WorkspaceCopy.updateRevision, subtitle: copy.name,
                    symbol: "clock.arrow.2.circlepath", shortcut: nil, keywords: ["revision", "rollback", "更新到指定修订"]
                ) { openUpdateRevision(copy) })
                if copy.canManageSparseChildren {
                    result.append(CommandPaletteAction(
                        id: "manage-sparse-children", group: .workingCopy, title: WorkspaceCopy.manageSparseChildren, subtitle: copy.name,
                        symbol: "folder.badge.gearshape", shortcut: nil, keywords: ["sparse", "children", "project", "子项目", "稀疏"]
                    ) { model.presentManagementSheet(.sparseChildren(copy.id)) })
                }
            }
            result.append(CommandPaletteAction(
                id: "check-server", group: .workingCopy, title: WorkspaceCopy.checkServer, subtitle: copy.name,
                symbol: "icloud.and.arrow.down", shortcut: nil, keywords: ["server", "incoming", "检查服务器"]
            ) { copy.checkServer() })
            if copy.changes.acceptsDraftEdits {
                result.append(CommandPaletteAction(
                    id: "focus-commit", group: .workingCopy, title: "聚焦提交说明", subtitle: copy.name,
                    symbol: "arrow.up", shortcut: "⇧⌘↩", keywords: ["commit", "提交"]
                ) {
                    copy.setMode(.changes)
                    copy.changes.requestCommitFocus()
                })
            }
            result.append(CommandPaletteAction(
                id: "refresh", group: .workingCopy, title: WorkspaceCopy.refresh, subtitle: copy.name,
                symbol: "arrow.clockwise", shortcut: "⌘R", keywords: ["refresh", "status", "刷新"]
            ) { copy.requestRefresh() })
            result.append(CommandPaletteAction(
                id: "mode-changes", group: .navigation, title: "切换到「变更」视图", subtitle: copy.name,
                symbol: "doc.badge.gearshape", shortcut: "⌘1", keywords: ["changes", "diff", "变更"]
            ) { copy.setMode(.changes) })
            result.append(CommandPaletteAction(
                id: "mode-history", group: .navigation, title: "切换到「历史」视图", subtitle: copy.name,
                symbol: "clock", shortcut: "⌘2", keywords: ["history", "log", "历史"]
            ) { copy.setMode(.history) })
        }

        if model.workingCopies.count > 1 {
            result.append(CommandPaletteAction(
                id: "update-all", group: .workingCopy, title: WorkspaceCopy.updateAll, subtitle: "\(model.workingCopies.count) 个工作副本",
                symbol: "arrow.down.circle", shortcut: nil, keywords: ["update all", "全部更新"]
            ) { model.updateAll() })
        }

        result.append(CommandPaletteAction(
            id: "toggle-activity", group: .navigation,
            title: model.activity.isPanelPresented ? "关闭活动面板" : "打开活动面板",
            subtitle: model.activity.restorable.isEmpty ? nil : "\(model.activity.restorable.count) 个可恢复快照",
            symbol: "list.bullet.rectangle", shortcut: nil, keywords: ["activity", "snapshot", "活动", "快照"]
        ) { model.activity.setPanelPresented(!model.activity.isPanelPresented) })

        if let openSoftwareUpdate {
            result.append(CommandPaletteAction(
                id: "software-update", group: .workingCopy, title: SoftwareUpdateView.checkTitle, subtitle: nil,
                symbol: "arrow.down.app", shortcut: nil, keywords: ["software", "upgrade", "release", "软件更新"]
            ) { openSoftwareUpdate() })
        }

        for record in model.activity.records.filter(model.canRestoreSnapshot).prefix(4) {
            result.append(CommandPaletteAction(
                id: "restore-\(record.id.uuidString)", group: .snapshot,
                title: "恢复到「\(ActivityCopy.title(record.action))」前",
                subtitle: record.copyName,
                symbol: "clock.arrow.circlepath", shortcut: nil,
                keywords: ["restore", "snapshot", "undo", "恢复", "快照", record.copyName]
            ) { model.activity.setPanelPresented(true) })
        }

        for copy in model.workingCopies where copy.id != model.selected?.id {
            result.append(CommandPaletteAction(
                id: "copy-\(copy.id.uuidString)", group: .navigation,
                title: "切换到工作副本：\(copy.name)",
                subtitle: WorkspaceCopy.branch(copy.info),
                symbol: "folder", shortcut: nil,
                keywords: ["copy", "switch", copy.name, copy.localPath]
            ) { model.select(copy.id) })
        }

        for kind in InterfaceTheme.allCases {
            result.append(CommandPaletteAction(
                id: "theme-\(kind.rawValue)", group: .appearance,
                title: "切换主题：\(themeTitle(kind))",
                subtitle: model.workspacePreferences.theme == kind ? "当前已启用" : nil,
                symbol: "paintpalette", shortcut: nil,
                keywords: ["theme", kind.rawValue, "主题", themeTitle(kind)]
            ) {
                var prefs = model.workspacePreferences
                prefs.theme = kind
                model.setWorkspacePreferences(prefs)
            })
        }

        for mode in InterfaceAppearance.allCases {
            result.append(CommandPaletteAction(
                id: "appearance-\(mode.rawValue)", group: .appearance,
                title: "切换外观：\(appearanceTitle(mode))",
                subtitle: model.workspacePreferences.appearance == mode ? "当前已启用" : nil,
                symbol: "circle.lefthalf.filled", shortcut: nil,
                keywords: ["appearance", "dark", "light", mode.rawValue, "外观", appearanceTitle(mode)]
            ) {
                var prefs = model.workspacePreferences
                prefs.appearance = mode
                model.setWorkspacePreferences(prefs)
            })
        }

        return result
    }

    private func themeTitle(_ kind: InterfaceTheme) -> String {
        switch kind {
        case .native: return "系统"
        case .linear: return "Linear"
        case .raycast: return "Raycast"
        case .vercel: return "Vercel"
        }
    }

    private func appearanceTitle(_ mode: InterfaceAppearance) -> String {
        switch mode {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}
