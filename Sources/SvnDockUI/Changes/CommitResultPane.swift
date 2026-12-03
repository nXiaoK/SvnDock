import SwiftUI
import SvnDockFeatures

struct CommitNotice: View {
    let copy: WorkingCopyModel

    var body: some View {
        switch copy.lastCommitResult {
        case .notCommitted(verified: true):
            Banner(.info, "确认没有提交", actionTitle: "关闭", action: copy.dismissCommitNotice)
        case .notCommitted(verified: false) where !copy.issues.contains(where: { $0.action == .commit }):
            Banner(.info, "没有提交", actionTitle: "关闭", action: copy.dismissCommitNotice)
        case .uncertain:
            Banner(.warning, "无法核对提交结果", actionTitle: "查看历史", action: { copy.showHistory() },
                   secondaryAction: copy.operation == nil ? .init(title: "重新核对", perform: { copy.recheckCommit() }) : nil)
        default:
            EmptyView()
        }
    }
}

struct CommitResultPane: View {
    let copy: WorkingCopyModel
    let summary: CommitSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader("提交结果", symbol: "checkmark.circle") {
                Button("返回变更", action: copy.dismissCommitSummary).buttonStyle(.themedLink)
            }
            VStack(alignment: .leading, spacing: DesignMetrics.normal) {
                HStack(spacing: DesignMetrics.small) {
                    Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                    Text(summary.verified ? "已确认提交为" : "已提交为")
                    Button(DesignFormat.revision(summary.revision)) { copy.showHistory(at: summary.revision) }
                        .buttonStyle(.themedLink)
                        .help("查看此修订的历史")
                }
                .font(DesignType.detailTitle)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isHeader)
                Text("已提交 \(DesignFormat.count(summary.count)) 个文件")
                    .font(DesignType.body).foregroundStyle(.secondary)
            }
            .padding(DesignMetrics.large)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("commit-result")
    }

    var title: String {
        let revision = DesignFormat.revision(summary.revision)
        return summary.verified ? "已确认提交为 \(revision)" : "已提交为 \(revision)"
    }
}
