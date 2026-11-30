import AppKit
import SwiftUI
import SvnDockFeatures

@MainActor
struct MainWindow: View {
    let model: AppModel
    var restoresColumns = false
    @State private var visibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            WorkingCopySidebar(model: model)
                .navigationSplitViewColumnWidth(min: DesignMetrics.sidebarMinimum, ideal: DesignMetrics.sidebarIdeal,
                                                max: DesignMetrics.sidebarMaximum)
        } content: {
            content
                .background {
                    if restoresColumns { ColumnRestoration() }
                }
                .background(DesignColor.canvas)
                .navigationSplitViewColumnWidth(min: DesignMetrics.contentMinimum, ideal: DesignMetrics.contentIdeal,
                                                max: DesignMetrics.contentMaximum)
        } detail: {
            detail
                .frame(minWidth: DesignMetrics.detailMinimum)
                .background(DesignColor.canvas)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: DesignMetrics.windowMinimum.width, minHeight: DesignMetrics.windowMinimum.height)
        .navigationTitle(model.selected?.name ?? "SvnDock")
        .navigationSubtitle(model.selected.map(WorkspaceCopy.subtitle) ?? "")
        .toolbar { toolbar }
    }

    @ViewBuilder
    private var content: some View {
        if let copy = model.selected {
            VStack(spacing: 0) {
                PaneHeader(WorkspaceCopy.mode(copy.mode)) { EmptyView() }
                if copy.mode == .history {
                    EmptyState("历史暂不可用", symbol: "clock")
                } else if copy.phase == .failed && copy.counts == nil {
                    EmptyState("无法读取变更", symbol: "exclamationmark.triangle",
                               actionTitle: WorkspaceCopy.refresh, action: copy.requestRefresh)
                } else if copy.counts == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("正在读取变更")
                } else {
                    EmptyState(copy.counts?.changes == 0 ? "没有本地更改" : "变更列表暂不可用", symbol: "list.bullet")
                }
            }
        } else {
            DesignColor.canvas
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let copy = model.selected {
            EmptyState(copy.mode == .changes ? "选择文件以查看详情" : "选择修订以查看详情",
                       symbol: copy.mode == .changes ? "doc.text.magnifyingglass" : "clock")
        } else {
            switch model.loadState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("正在读取工作副本")
            case .failed:
                EmptyState("无法读取工作副本", symbol: "exclamationmark.triangle")
            case .ready:
                if model.workingCopies.isEmpty {
                    VStack(spacing: DesignMetrics.small) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: DesignMetrics.emptyIconSize))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("没有工作副本")
                            .font(DesignType.windowTitle)
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: DesignMetrics.small) {
                            Button(WorkspaceCopy.add) {}.buttonStyle(.borderedProminent)
                            Button(WorkspaceCopy.checkout) {}.buttonStyle(.bordered)
                        }
                        .disabled(true)
                        .font(DesignType.body)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyState("选择工作副本", symbol: "folder")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("工作副本视图", selection: mode) {
                ForEach(WorkingCopyModel.Mode.allCases, id: \.self) { mode in
                    Text(WorkspaceCopy.mode(mode)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(model.selected == nil)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {} label: {
                let count = model.selected?.incoming?.count ?? 0
                Label(count > 0 ? "更新 \(DesignFormat.count(count))" : WorkspaceCopy.update, systemImage: "arrow.down")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(true)
            .help(WorkspaceCopy.update)
            Button {} label: {
                Label(WorkspaceCopy.commit, systemImage: "arrow.up").labelStyle(.titleAndIcon)
            }
                .disabled(true)
                .help(WorkspaceCopy.commit)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.selected?.requestRefresh() } label: { DesignIcon("arrow.clockwise", label: WorkspaceCopy.refresh) }
                .disabled(model.selected == nil)
            Button {} label: { DesignIcon("waveform.path", label: WorkspaceCopy.activity) }
                .disabled(true)
            Menu {
                if let copy = model.selected {
                    Button(WorkspaceCopy.checkServer) { copy.checkServer() }
                    Button("更新到指定修订…") {}.disabled(true)
                    Button("清理工作副本") {}.disabled(true)
                    Divider()
                    CopyLocationActions(copy: copy)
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
                TextField(searchPrompt, text: .constant(""))
                    .textFieldStyle(.plain)
            }
            .font(DesignType.toolbar)
            .padding(.horizontal, DesignMetrics.small)
            .padding(.vertical, DesignMetrics.tight)
            .frame(width: DesignMetrics.searchWidth)
            .disabled(true)
        }
    }

    private var searchPrompt: String {
        model.selected?.mode == .history ? WorkspaceCopy.searchHistory : WorkspaceCopy.filter
    }

    private var mode: Binding<WorkingCopyModel.Mode> {
        Binding(get: { model.selected?.mode ?? .changes }, set: { model.selected?.setMode($0) })
    }
}

private struct ColumnRestoration: NSViewRepresentable {
    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {}

    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, split.arrangedSubviews.count == 3 {
                    if split.autosaveName == nil { split.autosaveName = "SvnDock.MainWindow.Columns" }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

@MainActor
public struct SvnDockScene: Scene {
    @State private var model = AppModel.standard()

    public init() {}

    public var body: some Scene {
        Window("SvnDock", id: "main") {
            MainWindow(model: model, restoresColumns: true)
                .task { await model.start() }
        }
        .defaultSize(width: DesignMetrics.windowIdeal.width, height: DesignMetrics.windowIdeal.height)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            WorkspaceCommands(model: model)
        }
    }
}
