import SwiftUI
import SvnDockFeatures

enum HistoryWriteCopy {
    static let reverse = "撤销此修订…"
    static let restoreBefore = "把此文件恢复到本修订之前…"
    static let restoreAfter = "把此文件恢复到本修订…"

    static func action(_ kind: HistoryWriteKind) -> String {
        switch kind {
        case .reverse: "撤销修订"
        case .restore: "恢复文件"
        }
    }

    static func title(_ kind: HistoryWriteKind) -> String {
        switch kind {
        case .reverse(let revision): "撤销 \(DesignFormat.revision(revision))？"
        case .restore(_, let revision): "把此文件恢复到 \(DesignFormat.revision(revision))？"
        }
    }

    static func explanation(_ confirmation: HistoryWriteConfirmation) -> String {
        let files = "\(DesignFormat.count(confirmation.fileCount)) 个文件"
        let directories = confirmation.directoryCount == 0 ? ""
            : "和 \(DesignFormat.count(confirmation.directoryCount)) 个目录"
        switch confirmation.kind {
        case .reverse:
            return "反向合并这次修订，影响 \(files)\(directories)。更改将留在工作副本中，等待你提交。"
        case .restore(let path, _):
            return "将“\(path.name)”的内容和 SVN 属性恢复到所选版本，影响 \(files)。请先保存或提交该文件的现有更改。"
        }
    }

    static func result(_ notice: HistoryWriteNotice) -> String {
        guard notice.changedCount > 0 else { return "工作副本无需更改" }
        let count = DesignFormat.count(notice.changedCount)
        return switch notice.kind {
        case .reverse(let revision): "已撤销 \(DesignFormat.revision(revision)) · \(count) 个本地更改"
        case .restore(_, let revision): "已恢复到 \(DesignFormat.revision(revision)) · \(count) 个本地更改"
        }
    }
}
