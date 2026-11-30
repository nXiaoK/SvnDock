import SwiftUI
import SvnDockFeatures

struct BlamePane: View {
    let history: HistoryModel
    let version: HistoryFileVersion

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(version.path.name, subtitle: "追溯 · " + DesignFormat.revision(version.revision),
                       kind: .file, symbol: "clock.arrow.circlepath") {
                Button("返回修订详情", action: history.blame.close).buttonStyle(.link)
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
                    table(rows)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("history-blame")
    }

    private func table(_ rows: [BlameRow]) -> some View {
        Table(rows, selection: Binding<Int?>(get: { nil }, set: { selected in
            guard let selected, rows.indices.contains(selected - 1) else { return }
            history.followBlame(rows[selected - 1])
        })) {
            TableColumn("行") { row in
                Text(DesignFormat.count(row.number))
                    .font(DesignType.monospacedSecondary)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(DesignMetrics.blameLineNumberWidth)
            TableColumn("修订") { row in
                if let revision = row.revision {
                    let label = DesignFormat.revision(revision)
                    Button(label) { history.followBlame(row) }
                        .buttonStyle(.link)
                        .font(DesignType.monospacedSecondary)
                        .padding(.horizontal, DesignMetrics.tight)
                        .background(DesignColor.blameFill(recency: row.recency),
                                    in: .rect(cornerRadius: DesignMetrics.smallRadius))
                        .help("跳到 \(label)")
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .width(DesignMetrics.blameRevisionWidth)
            TableColumn("作者") { row in
                let author = row.author ?? "未知作者"
                Text(author).font(DesignType.secondary).lineLimit(1).help(author)
            }
            .width(DesignMetrics.blameAuthorWidth)
            TableColumn("时间") { row in
                let date = row.date.map(DesignFormat.historyDate) ?? "未知时间"
                Text(date).font(DesignType.secondary).lineLimit(1).help(date)
            }
            .width(DesignMetrics.blameDateWidth)
            TableColumn("文件内容") { row in
                Text(row.code).font(DesignType.code).lineLimit(1).help(row.code)
            }
            .width(min: DesignMetrics.minimumDirectoryWidth)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .accessibilityLabel("逐行历史")
    }
}
