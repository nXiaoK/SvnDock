import SwiftUI
import SvnDockFeatures

struct CopyIssueBanner: View {
    let issues: [CopyIssue]
    let canRecover: (CopyIssue) -> Bool
    let recover: (CopyIssue) -> Void
    let dismiss: (CopyIssue) -> Void
    @State private var showAll = false
    @State private var details: Set<UUID> = []
    @Environment(\.colorScheme) private var scheme
    @UsesIncreasedContrast private var increasedContrast

    init(copy: WorkingCopyModel, app: AppModel? = nil) {
        self.init(issues: copy.issues,
                  canRecover: { app?.canRecover($0, for: copy) ?? copy.canRecover($0) },
                  recover: { issue in
                      if let app { app.recover(issue, for: copy, receiveText: WorkspaceCopy.copyToPasteboard) }
                      else { copy.retry(issue, receivePatch: WorkspaceCopy.copyToPasteboard) }
                  }, dismiss: copy.dismissIssue)
    }

    init(issues: [CopyIssue], canRecover: @escaping (CopyIssue) -> Bool, recover: @escaping (CopyIssue) -> Void,
         dismiss: @escaping (CopyIssue) -> Void) {
        self.issues = issues
        self.canRecover = canRecover
        self.recover = recover
        self.dismiss = dismiss
    }

    var body: some View {
        if let first = issues.first {
            VStack(spacing: 0) {
                banner(first)
                if showAll {
                    ForEach(issues.dropFirst()) { issue in banner(issue) }
                }
                if issues.count > 1 {
                    Button(showAll ? "收起其它问题" : "还有 \(DesignFormat.count(issues.count - 1)) 条") {
                        showAll.toggle()
                    }
                    .buttonStyle(.themedLink)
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
                       action: { recover(issue) },
                       actionEnabled: canRecover(issue), tintsBackground: false)
                Button(details.contains(issue.id) ? "收起" : "详情") { toggle(issue.id) }
                    .buttonStyle(.themedLink).fixedSize()
                Button { dismiss(issue) } label: { DesignIcon("xmark", label: "关闭问题") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, DesignMetrics.small)
            }
            .font(DesignType.toolbar)
            .background(DesignColor.badge(.deleted, dark: scheme == .dark, increased: increasedContrast).background,
                        ignoresSafeAreaEdges: [])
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
        switch issue.reason {
        case .outOfDate: "仓库中有更新版本"
        case .conflicted(let count): "需先解决 \(DesignFormat.count(count)) 个冲突"
        case .authentication: "服务器需要登录"
        case .forbidden: "当前账号没有权限"
        case .changedOnDisk: issue.action == .commit ? "请重新核对提交范围" : "磁盘上的文件已更改"
        case .workingCopyFormat: "工作副本格式不兼容"
        case .executableMissing: "未找到 SVN（需 1.10+）"
        case .unsupportedVersion: issue.detail.isEmpty ? "需要 SVN 1.10+" : "SVN \(issue.detail) · 需 1.10+"
        default: nil
        }
    }

    static func message(_ issue: CopyIssue) -> String {
        switch issue.reason {
        case .outOfDate:
            issue.action == .restoreHistoryFile ? "请先更新工作副本，再恢复到较新的修订" : "这些文件在仓库里有更新的版本"
        case .conflicted(let count): "有 \(DesignFormat.count(count)) 个冲突需要先解决"
        case .authentication: "服务器需要用户名和密码"
        case .forbidden: "当前账号没有权限执行此操作"
        case .untrustedCertificate: "服务器证书未被信任"
        case .network: "无法连接服务器"
        case .timeout: "连接服务器超时"
        case .workingCopyLocked: "上一次操作被中断"
        case .hookRejected: issue.hookOutput ?? (issue.detail.isEmpty ? "提交被仓库钩子拒绝" : issue.detail)
        case .lockedByOther: issue.lockOwner.map { "“\($0)”持有文件锁" }
            ?? (issue.detail.isEmpty ? "文件被他人锁定" : issue.detail)
        case .other:
            issue.detail.isEmpty ? "无法完成操作" : issue.detail
        case .workingCopyUnavailable: "工作副本目录不可用"
        case .fileUnavailable: issue.action == .relocate ? "无法读取新仓库地址，请检查地址和路径" : "无法读取所选文件"
        case .changedOnDisk: issue.action == .commit ? "变更状态已改变，请重新核对提交范围" : "文件或工作副本已在磁盘上更改"
        case .relocationRepositoryMismatch: "新地址指向另一个 SVN 仓库"
        case .relocationPathMismatch: "新地址指向仓库内的其它目录。请输入仓库根地址或当前检出目录的新地址。"
        case .cannotEncodeHunk: "仓库内容无法用工作文件的编码写入"
        case .lineEndingRecovery: "原文件的换行符未能恢复，已保留备份"
        case .executableMissing: "未找到 SVN，需要 1.10 或更高版本"
        case .unsupportedVersion:
            issue.detail.isEmpty ? "需要 SVN 1.10 或更高版本" : "需要 SVN 1.10 或更高版本（检测到 \(issue.detail)）"
        case .workingCopyFormat: "当前 SVN 无法读取此工作副本格式"
        case .registrationNotWorkingCopy: "“\(issue.detail)”不是工作副本"
        case .checkoutLocation(.invalid): "检出的本地位置不可用"
        case .checkoutLocation(.parentMissing): "检出位置的父目录不存在"
        case .checkoutLocation(.notEmpty): "请选择一个空目录或尚不存在的位置"
        case .checkoutLocation(.changed): "检出位置已在磁盘上更改"
        case .checkoutLocation(.cannotPublish): "无法写入检出位置"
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
