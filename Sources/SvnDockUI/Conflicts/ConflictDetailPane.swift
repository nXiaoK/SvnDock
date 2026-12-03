import SwiftUI
import SvnDockFeatures

struct ConflictDetailPane: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    let path: ChangePath

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(path.name, subtitle: path.directory, kind: .file, symbol: "doc") {
                StatusBadge(.conflict)
            }
            if copy.conflict.description?.path == path, let details = copy.conflict.description {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignMetrics.large) {
                        ForEach(details.sources) { source in
                            VStack(alignment: .leading, spacing: DesignMetrics.small) {
                                Text(ConflictCopy.kind(source.kind)).font(DesignType.windowTitle)
                                    .accessibilityAddTraits(.isHeader)
                                Text(ConflictCopy.origin(source)).font(DesignType.secondary).foregroundStyle(.secondary)
                                Text(ConflictCopy.explanation(source)).font(DesignType.body)
                            }
                        }
                        Button(ConflictCopy.resolve, action: copy.openConflictResolution)
                            .buttonStyle(.borderedProminent)
                            .disabled(copy.merge.isPresented)
                            .accessibilityIdentifier("open-conflict-resolution")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DesignMetrics.large)
                }
            } else if let issue = copy.conflict.issue, issue.path == path {
                EmptyState("无法读取冲突说明", symbol: "exclamationmark.triangle",
                           description: IssueCopy.message(issue), actionTitle: "重试", action: { copy.conflict.retry() })
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("正在读取冲突说明")
            }
        }
        .background(theme.canvas)
        .accessibilityIdentifier("conflict-description")
    }
}

enum ConflictCopy {
    static let resolve = "解决冲突…"
    static let resolveInOrder = "逐个解决"

    static func kind(_ kind: ConflictDetails.Kind) -> String {
        switch kind {
        case .text: "文本冲突"
        case .binary: "二进制冲突"
        case .property: "属性冲突"
        case .tree: "树冲突"
        }
    }

    static func origin(_ source: ConflictDetails.Source) -> String {
        let operation = switch source.operation {
        case .update: "更新"
        case .merge: "合并"
        case .switched: "切换"
        case nil: "冲突来源"
        }
        let revisions = [source.baseRevision, source.incomingRevision].compactMap { $0 }.map(DesignFormat.revision)
        return revisions.isEmpty ? operation : operation + " " + revisions.joined(separator: " → ")
    }

    static func explanation(_ source: ConflictDetails.Source) -> String {
        switch source.kind {
        case .text: "你和仓库分别修改了文件中的同一处文本。"
        case .binary: "你和仓库分别修改了此文件的内容。"
        case .property: "你和仓库分别更改了此项目的 SVN 属性。"
        case .tree: "你在本地\(change(source.localChange))，而仓库\(change(source.incomingChange))。"
        }
    }

    private static func change(_ change: ConflictDetails.Change?) -> String {
        switch change {
        case .edit: "修改了此项目"
        case .add: "添加了此项目"
        case .delete: "删除或移走了此项目"
        case .replace: "替换了此项目"
        case .missing: "缺少此项目"
        case .obstruction: "已有项目占用此路径"
        case .unversioned: "有未纳管的项目占用此路径"
        case .movedAway: "移走了此项目"
        case .movedHere: "将项目移到了这里"
        case nil: "更改了此路径"
        }
    }
}
