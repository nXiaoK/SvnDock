import SwiftUI
import SvnDockFeatures

struct IgnoreRulesSheet: View {
    @Environment(\.svndockTheme) private var theme
    static let projectTitle = "编辑项目忽略规则…"
    static let parentTitle = "编辑父目录忽略规则…"

    let copy: WorkingCopyModel
    let editor: CopyIgnoreRulesEditor
    @State private var loadingAttempt = 0
    @State private var draft = ""
    @State private var cancelPendingAdditions = false
    @State private var saving = false
    @State private var saveFailed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            Text(editor.directory == nil ? "项目忽略规则" : "目录忽略规则")
                .font(DesignType.windowTitle)
                .accessibilityAddTraits(.isHeader)
            Text(location)
                .font(DesignType.secondary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(location)
            switch editor.content {
            case .loading:
                ProgressView("正在读取忽略规则…")
                    .frame(maxWidth: .infinity, minHeight: DesignMetrics.emptyExampleHeight)
            case .failed:
                VStack(spacing: DesignMetrics.small) {
                    Text("无法读取此目录的忽略规则")
                    Button("重新读取") { loadingAttempt += 1 }
                }
                .frame(maxWidth: .infinity, minHeight: DesignMetrics.emptyExampleHeight)
            case .loaded:
                rulesForm
            }
            HStack {
                if saving { ProgressView().controlSize(.small).accessibilityLabel("正在保存") }
                Spacer()
                Button("取消", action: copy.dismissIgnoreRules)
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button(cancelPendingAdditions ? "保存并应用" : "保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum)
        .accessibilityIdentifier("ignore-rules-sheet")
        .task(id: loadingAttempt) { await load() }
    }

    private var rulesForm: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            Text(instructions)
                .font(DesignType.body)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $draft)
                .font(DesignType.code)
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .padding(DesignMetrics.tight)
                .frame(height: DesignMetrics.emptyExampleHeight)
                .background(theme.canvas, in: .rect(cornerRadius: DesignMetrics.smallRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignMetrics.smallRadius).strokeBorder(DesignColor.separator)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("忽略规则，每行一条")
                .focused($focused)
            Toggle("同时取消添加匹配的新增项目", isOn: $cancelPendingAdditions)
            if cancelPendingAdditions {
                Text("匹配的新增文件和文件夹会保留在磁盘上。")
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
            }
            Text("规则作为 SVN 目录属性，提交后与团队共享。")
                .font(DesignType.secondary)
                .foregroundStyle(.secondary)
            if saveFailed {
                let issue = copy.issues.first { $0.action == .ignore && $0.path == editor.directory }
                Text(issue.map(IssueCopy.message) ?? "保存未完成，请重试。")
                    .font(DesignType.secondary)
                    .foregroundStyle(.red)
            }
        }
        .disabled(saving)
    }

    private var location: String {
        guard let directory = editor.directory, directory.value != "." else { return copy.name }
        return copy.name + " / " + directory.value
    }

    private var instructions: String {
        let scope = editor.directory == nil ? "匹配项目内各层的文件和文件夹名称" : "匹配此目录下一层的文件和文件夹名称"
        return "每行一条规则，\(scope)。例如 *.log 或 node_modules。"
    }

    private var canSave: Bool {
        guard case .loaded = editor.content else { return false }
        return copy.canEditIgnoreRules && !saving && !draft.utf8.contains(0)
    }

    private func load() async {
        await copy.loadIgnoreRules(editor)
        if !Task.isCancelled, case .loaded(let text) = editor.content {
            draft = text ?? ""
            focused = true
        }
    }

    private func save() {
        guard let write = copy.saveIgnoreRules(draft, for: editor,
                                              cancelPendingAdditions: cancelPendingAdditions) else { return }
        saving = true
        saveFailed = false
        Task {
            await write.value
            saving = false
            saveFailed = copy.ignoreRulesEditor?.id == editor.id
        }
    }
}
