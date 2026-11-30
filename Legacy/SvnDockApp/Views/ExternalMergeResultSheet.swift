import SwiftUI
import SvnDockCore

struct ExternalMergeResultSheet: View {
    private enum Display: String, CaseIterable {
        case diff = "结果差异"
        case text = "完整结果"
    }

    @Bindable var store: SvnDockStore
    let session: SVNExternalMergeSession
    let workingCopy: SvnDockWorkingCopy
    let applied: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: SVNExternalMergePreview?
    @State private var display = Display.diff
    @State private var isLoading = false
    @State private var isApplying = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("审阅 Beyond Compare 合并结果").font(.headline)
                Spacer()
                if let preview { Text(preview.encoding.displayName).font(.system(size: 11)).foregroundStyle(.secondary) }
                SvnDockSegmentedControl(values: Display.allCases, selection: $display) { $0.rawValue }
            }.padding(14)
            Text(session.relativePath).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 10)
            Divider()
            if isLoading {
                ProgressView("正在核验并读取输出…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let preview {
                if display == .text { DiffRawTextView(text: preview.text) }
                else if preview.hasChanges {
                    DiffContentView(text: preview.diffText, oldTitle: "当前工作副本", newTitle: "Beyond Compare 合并结果")
                } else {
                    ContentUnavailableView("合并输出没有变化", systemImage: "doc.on.doc",
                                           description: Text("当前工作副本保持原样，可关闭后继续审阅冲突。"))
                }
            } else {
                ContentUnavailableView("输出尚未载入", systemImage: "exclamationmark.triangle",
                                       description: Text("重新读取并检查合并结果后再应用。"))
            }
            if let errorMessage {
                Text(errorMessage).font(.system(size: 12)).foregroundStyle(SvnDockTheme.red)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            Divider()
            HStack(spacing: 12) {
                Text("应用只保存本地文件；随后仍需审阅并标记冲突已解决。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("重新读取") { Task { await load() } }.disabled(isLoading || isApplying)
                Button("放弃本次输出", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(isApplying)
                Button(isApplying ? "正在应用…" : "应用到工作副本") { Task { await apply() } }
                    .buttonStyle(SvnDockButtonStyle(primary: true))
                    .disabled(isLoading || isApplying || preview?.hasChanges != true)
            }.padding(14)
        }
        .background(SvnDockTheme.surface).foregroundStyle(SvnDockTheme.text)
        .frame(minWidth: 900, idealWidth: 1100, maxWidth: .infinity,
               minHeight: 600, idealHeight: 720, maxHeight: .infinity)
        .interactiveDismissDisabled(isApplying)
        .task { await load() }
        .onDisappear {
            let store = store, id = session.id
            Task { try? await store.cancelExternalMerge(id: id) }
        }
    }

    private func load() async {
        guard !isLoading, !isApplying else { return }
        isLoading = true
        preview = nil
        errorMessage = nil
        defer { isLoading = false }
        do {
            let preview = try await store.previewExternalMerge(id: session.id)
            guard !Task.isCancelled else { return }
            self.preview = preview
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func apply() async {
        guard !isApplying, !isLoading, preview?.hasChanges == true else { return }
        isApplying = true
        errorMessage = nil
        defer { isApplying = false }
        do {
            try await store.applyExternalMerge(session, in: workingCopy)
            applied()
            dismiss()
        } catch {
            preview = nil
            errorMessage = error.localizedDescription
        }
    }
}
