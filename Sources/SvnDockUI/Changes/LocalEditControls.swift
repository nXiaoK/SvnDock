import SwiftUI
import SvnDockFeatures

enum LocalEditCopy {
    static func title(_ action: LocalCopyAction, multiple: Bool = false) -> String {
        switch action {
        case .add: "添加"
        case .revert: "还原…"
        case .markDeleted: "标记为删除…"
        case .restoreMissing: "从磁盘恢复…"
        case .clearMissingAddition: "清理缺失的新增记录…"
        case .ignoreItem: multiple ? "所选项目" : "此项目"
        case .ignoreExtension: multiple ? "所选扩展名" : "此扩展名"
        case .ignoreDirectory: multiple ? "所选文件夹" : "整个文件夹"
        case .restoreLineEndings: "恢复为仓库换行符…"
        case .cleanup: "清理工作副本"
        }
    }

    static func verb(_ action: LocalCopyAction) -> String {
        switch action {
        case .ignoreItem, .ignoreExtension, .ignoreDirectory: "忽略"
        default: String(title(action).dropLast(title(action).hasSuffix("…") ? 1 : 0))
        }
    }

    static func warning(_ action: LocalCopyAction, includesAdditions: Bool = false) -> String {
        switch action {
        case .revert:
            "选中项目的本地内容与属性更改会丢失，且无法撤销。"
                + (includesAdditions ? "新增文件仍保留在磁盘上，其添加计划将被清除。" : "")
        case .markDeleted:
            "缺失的项目会加入删除计划，只有提交后才会从仓库删除。你可以在提交前还原此计划。"
        case .restoreMissing:
            "将仓库版本写回磁盘。文件缺失前尚未提交的内容无法找回。"
        case .clearMissingAddition:
            "将清除这些项目的添加计划。文件已从磁盘消失，之前未提交的内容无法找回。"
        case .restoreLineEndings:
            "将重新确认所选文件只有换行符不同，再恢复仓库换行符。被替换的本地换行符无法撤销。"
        case .ignoreItem, .ignoreDirectory:
            additionNotice(includesAdditions) + "将把所选项目的名称添加到父目录的 SVN 忽略规则。"
        case .ignoreExtension:
            additionNotice(includesAdditions) + "将把所选文件的扩展名规则添加到父目录的 SVN 忽略规则。"
        default: ""
        }
    }

    private static func additionNotice(_ includesAdditions: Bool) -> String {
        includesAdditions ? "将取消所选新增项目及其子项的添加安排，文件保留在磁盘上。" : ""
    }
}

struct CopyConfirmationSheet: View {
    let title: String
    let explanation: String
    let actionTitle: String
    let confirm: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(DesignType.windowTitle)
                .accessibilityAddTraits(.isHeader)
            Text(explanation).font(DesignType.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
                Button(actionTitle, role: .destructive, action: confirm)
            }
        }
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum)
        .accessibilityIdentifier("copy-confirmation")
    }
}

struct LocalIgnoreMenu: View {
    let copy: WorkingCopyModel
    let paths: Set<ChangePath>

    var body: some View {
        Menu("忽略") {
            ForEach([LocalCopyAction.ignoreItem, .ignoreExtension, .ignoreDirectory], id: \.self) { action in
                Button(LocalEditCopy.title(action, multiple: paths.count > 1)) { copy.performLocal(action, at: paths) }
                    .disabled(copy.localTargets(action, at: paths).isEmpty)
            }
        }
        .disabled(copy.localTargets(.ignoreItem, at: paths).isEmpty)
    }
}
