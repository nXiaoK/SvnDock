import SwiftUI
import SvnDockFeatures

struct HistoryPane: View {
    let copy: WorkingCopyModel
    let app: AppModel
    private var history: HistoryModel { copy.history }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(WorkspaceCopy.history, subtitle: "整个工作副本") { EmptyView() }
            CopyIssueBanner(copy: copy, app: app)
            if let count = history.incomingCount, count > 0 {
                Banner(.info, "服务器上有 \(DesignFormat.count(count)) 个新修订", symbol: "arrow.down")
            }
            if history.items.isEmpty {
                empty
            } else {
                HistoryList(model: history, items: history.items, listID: history.listID, selection: history.selection)
                if history.isLoading { progress.frame(height: DesignMetrics.toolbarHeight) }
                if history.canRetryPage, !copy.issues.contains(where: { $0.action == .history }) {
                    Button("重试") { history.retryPage() }
                        .buttonStyle(.link)
                        .frame(height: DesignMetrics.toolbarHeight)
                }
            }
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
            EmptyState(history.isAvailable ? "没有修订记录" : "无法读取修订历史", symbol: "clock")
        }
    }

    private var progress: some View {
        ProgressView().controlSize(.small).accessibilityLabel("正在读取历史")
    }
}
