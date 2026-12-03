import SwiftUI
import SvnDockFeatures

struct HistoryPane: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    let app: AppModel
    @State private var showsFilters = false
    private var history: HistoryModel { copy.history }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(WorkspaceCopy.history, subtitle: scopeLabel) {
                if history.scope != nil {
                    Button { history.clearScope() } label: {
                        DesignIcon("xmark.circle.fill", label: "显示整个工作副本的历史")
                    }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
                Button { showsFilters.toggle() } label: {
                    DesignIcon("line.3.horizontal.decrease", label: "筛选历史")
                        .foregroundStyle(history.filters.isEmpty ? Color.secondary : theme.accent)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $showsFilters, arrowEdge: .bottom) {
                    HistoryFilterPopover(filters: history.filters, scopeToSelection: scopeToSelection) { filters in
                        showsFilters = false
                        history.setFilters(filters)
                    }
                }
            }
            CopyIssueBanner(copy: copy, app: app)
            if let notice = copy.historyWriteNotice {
                Banner(.info, HistoryWriteCopy.result(notice), actionTitle: "查看变更", action: {
                    copy.dismissHistoryWriteNotice()
                    copy.setMode(.changes)
                }, secondaryAction: .init(title: "关闭", perform: copy.dismissHistoryWriteNotice))
            }
            if let missing = history.missingRevision {
                queryHeader("此范围内没有 \(DesignFormat.revision(missing))", action: "返回最新记录") { history.clearSearch() }
            } else if let revision = history.startingRevision {
                queryHeader("从 \(DesignFormat.revision(revision)) 浏览", action: "返回最新记录") { history.clearSearch() }
            } else if !history.activeSearch.isEmpty || !history.filters.isEmpty {
                queryHeader(resultTitle, action: "清除") { history.clearQuery() }
            }
            if let count = history.incomingCount, count > 0 {
                Banner(.info, "服务器上有 \(DesignFormat.count(count)) 个新修订", symbol: "arrow.down")
            }
            if history.items.isEmpty {
                empty
            } else {
                HistoryList(model: history, items: history.items, listID: history.listID, selection: history.selection,
                            reveal: history.pendingReveal,
                            onOpenRevision: { revision in
                                DiffInspectorWindows.shared.openRevision(revision, in: copy, app: app)
                            })
                    .overlay(alignment: .bottomTrailing) { pageStatus }
            }
        }
    }

    @ViewBuilder
    private var pageStatus: some View {
        if history.isLoading {
            progress.padding(DesignMetrics.small)
                .background(.regularMaterial, in: .rect(cornerRadius: DesignMetrics.controlRadius))
                .padding(DesignMetrics.small)
                .allowsHitTesting(false)
        } else if history.canRetryPage, !copy.issues.contains(where: { $0.action == .history }) {
            Button("重试") { history.retryPage() }
                .padding(DesignMetrics.small)
                .background(.regularMaterial, in: .rect(cornerRadius: DesignMetrics.controlRadius))
                .padding(DesignMetrics.small)
        }
    }

    private var scopeLabel: String {
        guard let scope = history.scope else { return "整个工作副本" }
        return (scope.isDirectory ? "目录：" : "文件：") + scope.path.name
    }

    private var scopeToSelection: (() -> Void)? {
        guard let selected = history.detail.selectedFile else { return nil }
        return {
            showsFilters = false
            history.scopeToFile(selected)
        }
    }

    @ViewBuilder
    private var empty: some View {
        if history.isLoading {
            progress.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if history.canRetryPage {
            if copy.issues.contains(where: { $0.action == .history }) {
                EmptyState("无法读取修订历史", symbol: "clock")
            } else {
                EmptyState("无法读取修订历史", symbol: "clock", actionTitle: "重试", action: { history.retryPage() })
            }
        } else {
            let filtered = !history.activeSearch.isEmpty || !history.filters.isEmpty
            EmptyState(filtered ? "没有匹配的修订" : history.isAvailable ? "没有修订记录" : "无法读取修订历史",
                       symbol: filtered ? "magnifyingglass" : "clock")
        }
    }

    private var resultTitle: String {
        var parts: [String] = []
        if !history.activeSearch.isEmpty { parts.append("“\(history.activeSearch)”") }
        if let author = history.filters.author { parts.append(author) }
        if history.filters.from != nil || history.filters.before != nil { parts.append("按日期") }
        let count = DesignFormat.count(history.revisions.count)
        let result = history.hasMore ? "已加载 \(count) 条" : "\(count) 条结果"
        if !history.isLoading { parts.append(result) }
        return parts.joined(separator: " · ")
    }

    private func queryHeader(_ title: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: DesignMetrics.small) {
            Text(title).foregroundStyle(.secondary).lineLimit(1).help(title)
            Spacer(minLength: 0)
            Button(action, action: perform).buttonStyle(.themedLink).fixedSize()
        }
        .font(DesignType.secondary)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.sectionHeight)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var progress: some View {
        ProgressView().controlSize(.small).accessibilityLabel("正在读取历史")
    }
}

private struct HistoryFilterPopover: View {
    @State private var author: String
    @State private var filtersFrom: Bool
    @State private var filtersThrough: Bool
    @State private var from: Date
    @State private var through: Date
    let scopeToSelection: (() -> Void)?
    let apply: (HistoryFilters) -> Void

    init(filters: HistoryFilters, scopeToSelection: (() -> Void)?, apply: @escaping (HistoryFilters) -> Void) {
        _author = State(initialValue: filters.author ?? "")
        _filtersFrom = State(initialValue: filters.from != nil)
        _filtersThrough = State(initialValue: filters.before != nil)
        _from = State(initialValue: filters.from ?? .now)
        _through = State(initialValue: filters.before?.addingTimeInterval(-1) ?? .now)
        self.scopeToSelection = scopeToSelection
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            TextField("作者（完整用户名）", text: $author)
                .accessibilityLabel("作者")
            HStack {
                Toggle("开始日期", isOn: $filtersFrom)
                Spacer()
                DatePicker("开始日期", selection: $from, displayedComponents: .date)
                    .labelsHidden().disabled(!filtersFrom)
            }
            HStack {
                Toggle("结束日期", isOn: $filtersThrough)
                Spacer()
                DatePicker("结束日期", selection: $through, displayedComponents: .date)
                    .labelsHidden().disabled(!filtersThrough)
            }
            HStack {
                Button("清除筛选") { apply(.init()) }
                Spacer()
                Button("应用") { applyFilters() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(filtersFrom && filtersThrough && Calendar.current.startOfDay(for: from) > through)
            }
            if let scopeToSelection {
                Divider()
                Button("只看影响所选路径的修订", action: scopeToSelection)
            }
        }
        .padding(DesignMetrics.medium)
        .frame(width: DesignMetrics.historyFilterWidth)
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private func applyFilters() {
        let calendar = Calendar.current
        let start = filtersFrom ? calendar.startOfDay(for: from) : nil
        let end = filtersThrough ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through)) : nil
        apply(.init(author: author, from: start, before: end))
    }
}
