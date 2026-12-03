import SwiftUI
import SvnDockFeatures

struct BlamePane: View {
    let history: HistoryModel
    let version: HistoryFileVersion
    let options: ComparisonOptions

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(version.path.name, subtitle: "追溯 · " + DesignFormat.revision(version.revision),
                       kind: .file, symbol: "clock.arrow.circlepath") {
                Button("返回修订详情", action: history.blame.close).buttonStyle(.themedLink)
            }
            switch history.blame.content {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("正在追溯文件")
            case .binary:
                EmptyState("二进制文件没有逐行历史", symbol: "doc.zipper")
            case .oversized:
                EmptyState("文件过大，无法显示逐行历史", symbol: "doc.text")
            case .failed:
                EmptyState("无法读取逐行历史", symbol: "exclamationmark.triangle")
            case .text(let rows):
                if rows.isEmpty {
                    EmptyState("文件没有文本内容", symbol: "doc")
                } else {
                    BlameTable(rows: rows, contentID: history.blame.textID, options: options) { history.followBlame($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("history-blame")
    }

}
