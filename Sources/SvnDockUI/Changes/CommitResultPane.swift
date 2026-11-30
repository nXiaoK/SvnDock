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
            Banner(.warning, "无法核对提交结果，请查看历史", actionTitle: "重新核对",
                   action: { copy.recheckCommit() }, actionEnabled: copy.operation == nil)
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
                Button("返回变更", action: copy.dismissCommitSummary).buttonStyle(.link)
            }
            VStack(alignment: .leading, spacing: DesignMetrics.normal) {
                Label(title, systemImage: "checkmark.circle.fill")
                    .font(DesignType.detailTitle)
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
