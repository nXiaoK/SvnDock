import SwiftUI
import SvnDockFeatures

struct CopyIssueBanner: View {
    let copy: WorkingCopyModel
    @State private var showAll = false
    @State private var details: Set<UUID> = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let first = copy.issues.first {
            VStack(spacing: 0) {
                banner(first)
                if showAll {
                    ForEach(copy.issues.dropFirst()) { issue in banner(issue) }
                }
                if copy.issues.count > 1 {
                    Button(showAll ? "收起其它问题" : "还有 \(DesignFormat.count(copy.issues.count - 1)) 条") {
                        showAll.toggle()
                    }
                    .buttonStyle(.link)
                    .font(DesignType.secondary)
                    .padding(.horizontal, DesignMetrics.normal)
                    .padding(.vertical, DesignMetrics.tight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
            .accessibilityIdentifier("working-copy-issue")
        }
    }

    private func banner(_ issue: CopyIssue) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: DesignMetrics.small) {
                Banner(.error, IssueCopy.message(issue), compactMessage: IssueCopy.compactMessage(issue),
                       actionTitle: issue.recovery.map(IssueCopy.recovery),
                       action: { copy.retry(issue, receivePatch: WorkspaceCopy.copyToPasteboard) },
                       actionEnabled: copy.canRecover(issue), tintsBackground: false)
                Button(details.contains(issue.id) ? "收起" : "详情") { toggle(issue.id) }
                    .buttonStyle(.link).fixedSize()
                Button { copy.dismissIssue(issue) } label: { DesignIcon("xmark", label: "关闭问题") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, DesignMetrics.small)
            }
            .font(DesignType.toolbar)
            .background(DesignColor.badge(.deleted, dark: scheme == .dark, increased: contrast == .increased).background)
            .overlay(alignment: .bottom) { Divider() }
            if details.contains(issue.id) {
                VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                    if let path = issue.path { Text(path.value).lineLimit(1).truncationMode(.middle) }
                    if !issue.codes.isEmpty {
                        Text(issue.codes.map { "E" + String(format: "%06d", $0) }.joined(separator: ", "))
                    }
                    Text(issue.detail.isEmpty ? IssueCopy.message(issue) : issue.detail)
                        .textSelection(.enabled).lineLimit(5).truncationMode(.tail)
                }
                .font(DesignType.secondary)
                .foregroundStyle(.secondary)
                .padding(DesignMetrics.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    private func toggle(_ id: UUID) {
        if details.remove(id) == nil { details.insert(id) }
    }
}

enum IssueCopy {
    static func compactMessage(_ issue: CopyIssue) -> String? {
        issue.reason == .outOfDate ? "仓库中有更新版本" : nil
    }

    static func message(_ issue: CopyIssue) -> String {
        switch issue.reason {
        case .outOfDate: "这些文件在仓库里有更新的版本"
        case .conflicted(let count): "有 \(DesignFormat.count(count)) 个冲突需要先解决"
        case .authentication: "服务器需要用户名和密码"
        case .forbidden: "当前账号没有权限执行此操作"
        case .untrustedCertificate: "服务器证书未被信任"
        case .network: "无法连接服务器"
        case .timeout: "连接服务器超时"
        case .workingCopyLocked: "上一次操作被中断"
        case .hookRejected, .lockedByOther, .other:
            issue.detail.isEmpty ? "无法完成操作" : issue.detail
        case .workingCopyUnavailable: "工作副本目录不可用"
        case .fileUnavailable: "无法读取所选文件"
        case .changedOnDisk: "文件或工作副本已在磁盘上更改"
        case .cannotEncodeHunk: "仓库内容无法用工作文件的编码写入"
        case .lineEndingRecovery: "原文件的换行符未能恢复，已保留备份"
        case .executableMissing: "未找到 SVN，需要 1.10 或更高版本"
        case .unsupportedVersion:
            issue.detail.isEmpty ? "需要 SVN 1.10 或更高版本" : "需要 SVN 1.10 或更高版本（检测到 \(issue.detail)）"
        case .workingCopyFormat: "当前 SVN 无法读取此工作副本格式"
        }
    }

    static func recovery(_ recovery: CopyIssue.Recovery) -> String {
        switch recovery {
        case .updateAndRetry: "更新后重试"
        case .resolveConflicts: "解决冲突"
        case .signIn: "登录…"
        case .switchAccount: "换账号登录…"
        case .certificateHelp: "查看处理方法"
        case .retry: "重试"
        case .cleanupAndRetry: "清理并重试"
        case .editAndRetry: "修改后重试"
        case .settings: "打开设置"
        case .upgradeWorkingCopy: "升级工作副本"
        case .copyDetails: "复制详情"
        }
    }
}
