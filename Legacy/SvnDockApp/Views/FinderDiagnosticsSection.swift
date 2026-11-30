import SwiftUI
import SvnDockCore

struct FinderDiagnosticsSection: View {
    private enum Action: Identifiable {
        case refresh
        case dismiss(FinderCommandDiagnostic)
        case prune

        var id: String {
            switch self {
            case .refresh: "refresh"
            case .dismiss(let record): record.id
            case .prune: "prune"
            }
        }
    }

    @Bindable var store: SvnDockStore
    @State private var records: [FinderCommandDiagnostic] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var resultMessage: String?
    @State private var pendingAction: Action?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("待确认与隔离的 Finder 请求")
                Spacer()
                if isLoading { ProgressView().controlSize(.small) }
                Button("重新读取") { Task { await run(.refresh) } }.disabled(isLoading)
            }
            if records.isEmpty && !isLoading {
                Text("没有待处理的诊断记录").foregroundStyle(.secondary)
            }
            ForEach(records) { record in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(record.kind.displayName, systemImage: record.kind == .uncertain ? "questionmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(SvnDockTheme.modified)
                        Spacer()
                        Button("清除记录…") { pendingAction = .dismiss(record) }.disabled(isLoading)
                    }
                    Text(record.explanation).font(.system(size: 11)).foregroundStyle(.secondary)
                    if let requestID = record.requestID {
                        Text(requestID.uuidString).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                    if let date = record.modifiedAt { Text(date.formatted()).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(SvnDockTheme.red).textSelection(.enabled) }
            if let resultMessage { Text(resultMessage).foregroundStyle(.secondary) }
            Button("清理 30 天前的完成回执…") { pendingAction = .prune }.disabled(isLoading)
                .help("清理旧完成记录；不会让已执行的请求重新运行。")
        }
        .font(.system(size: 12))
        .task { await run(.refresh) }
        .alert(item: $pendingAction) { action in
            Alert(title: Text(action.id == "prune" ? "清理旧完成回执？" : "清除这条诊断？"),
                  message: Text("清除记录不会撤销 SVN 操作，也不会重新执行原请求。结果待确认的操作请先检查本地状态与仓库历史。"),
                  primaryButton: .destructive(Text("清除")) { Task { await run(action) } },
                  secondaryButton: .cancel())
        }
    }

    private func run(_ action: Action) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        resultMessage = nil
        defer { isLoading = false }
        do {
            switch action {
            case .refresh: break
            case .dismiss(let record): try await store.dismissFinderCommandDiagnostic(id: record.id)
            case .prune:
                let count = try await store.pruneFinderCommandReceipts(olderThan: Date().addingTimeInterval(-30 * 86_400))
                resultMessage = "已清理 \(count) 条旧回执"
            }
            let records = try await store.finderCommandDiagnostics()
            guard !Task.isCancelled else { return }
            self.records = records
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}
