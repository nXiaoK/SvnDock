import AppKit
import SwiftUI
import SvnDockFeatures

enum WorkspaceCopy {
    static let productName = "SvnDock"
    static let enableFinderExtension = "打开扩展设置，在 Finder 扩展列表中启用“\(productName)”。"
    static let changes = "变更"
    static let history = "历史"
    static let add = "添加已有工作副本…"
    static let checkout = "从仓库检出…"
    static let checkoutTitle = "从仓库检出"
    static let relocateTitle = "修改仓库地址"
    static let relocate = "修改仓库地址…"
    static let manageSparseChildren = "管理包含的子项目…"
    static let manageSparseChildrenTitle = "管理包含的子项目"
    static let renameTitle = "重命名显示名称"
    static let rename = "重命名显示名称…"
    static let stopManaging = "停止管理…"
    static let refresh = "刷新"
    static let checkServer = "检查服务器"

    /// The number shown beside an update control: revisions behind, or incoming paths when the log gave no count.
    static func incomingCount(_ incoming: IncomingStatus?) -> Int {
        guard let incoming, incoming.count > 0 else { return 0 }
        return incoming.pendingRevisions ?? incoming.count
    }

    static func incomingSummary(_ incoming: IncomingStatus?) -> String? {
        guard let incoming, incoming.count > 0 else { return nil }
        let changes = "\(DesignFormat.count(incoming.count)) 个传入更改"
        guard let revisions = incoming.pendingRevisions else { return "有 " + changes }
        return "落后 \(DesignFormat.count(revisions)) 个版本，" + changes
    }
    static let update = "更新"
    static let updateRevision = "更新到指定修订…"
    static let updateAll = "全部更新"
    static let commit = "提交"
    static let activity = "活动"
    static let more = "更多"
    static let filter = "筛选文件"
    static let searchHistory = "搜索历史或输入修订号"

    @MainActor static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func mode(_ mode: WorkingCopyModel.Mode) -> String {
        mode == .changes ? changes : history
    }

    static func branch(_ info: CopyInfo?) -> String {
        guard let branch = info?.branch else { return "—" }
        return branch.isEmpty ? "仓库根目录" : branch
    }

    @MainActor static func subtitle(_ copy: WorkingCopyModel) -> String {
        var parts = [branch(copy.info)]
        if let revision = copy.info?.revision { parts.append(DesignFormat.revision(revision)) }
        if copy.isRefreshing {
            parts.append("正在刷新…")
        } else if let date = copy.lastRefreshed {
            parts.append(Date.now.timeIntervalSince(date) < 60 ? "刚刚刷新" :
                         "刷新于 " + date.formatted(.dateTime.hour().minute()))
        }
        return parts.joined(separator: " · ")
    }
}

struct CopyLocationActions: View {
    let model: AppModel
    let copy: WorkingCopyModel
    var includeLocalPath = false

    var body: some View {
        Button("在 Finder 中显示") {
            NSWorkspace.shared.activateFileViewerSelecting([copy.localURL])
        }
        Button("在终端中打开") {
            let workspace = NSWorkspace.shared
            if let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                workspace.open([copy.localURL], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            }
        }
        if includeLocalPath {
            Button("复制本地路径") { WorkspaceCopy.copyToPasteboard(copy.localPath) }
        }
        Button("复制仓库地址") {
            if let url = copy.info?.repositoryURL { WorkspaceCopy.copyToPasteboard(url.absoluteString) }
        }
        .disabled(copy.info?.repositoryURL == nil)
        Button(WorkspaceCopy.relocate) { model.presentManagementSheet(.relocate(copy.id)) }
            .disabled(!model.canManageCopies || !copy.canRelocateRepository)
    }

}
