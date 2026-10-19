import AppKit
import SwiftUI
import SvnDockCore

struct InspectorView: View {
    @Bindable var store: SvnDockStore
    @State private var showsInformation = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SvnDockSegmentedControl(values: [SvnDockInspectorTab.diff, .history], selection: $store.inspectorTab) { $0.displayName }
                Spacer(minLength: 0)
                SvnDockToolbarIconButton(title: "文件信息", symbol: "info.circle") { showsInformation = true }
                    .disabled(store.primarySelectedEntry == nil)
                    .popover(isPresented: $showsInformation) {
                        if let entry = store.primarySelectedEntry {
                            InformationInspector(store: store, entry: entry).frame(width: 420, height: 540)
                        }
                    }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(SvnDockTheme.subtleSurface)

            Divider()

            inspectorContent
        }
        .background(SvnDockTheme.surface)
        .onChange(of: store.inspectorTab) { _, tab in
            if tab == .information { showsInformation = true; store.inspectorTab = .diff }
        }
        .task(id: diffTaskID) {
            guard store.inspectorTab == .diff else { return }
            await store.loadDiffForSelection()
        }
        .task(id: historyTaskID) {
            guard store.inspectorTab == .history else { return }
            await store.ensureHistoryForSelection()
        }
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch store.inspectorTab {
        case .history:
            if store.selectedEntryIDs.count == 1, let entry = store.primarySelectedEntry,
               entry.status == .ignored || entry.status == .unversioned {
                SvnDockEmptyState(symbol: "clock", title: "此项目没有提交历史",
                                  message: "该项目尚未纳入 SVN。可从左侧工作副本的右键菜单查看仓库历史。")
            } else {
                HistoryInspectorView(store: store)
            }
        case .diff, .information:
            fileInspectorContent
        }
    }

    @ViewBuilder
    private var fileInspectorContent: some View {
        if store.selectedEntryIDs.count > 1 {
            SelectionInspector(store: store)
        } else if let entry = store.primarySelectedEntry {
            if entry.status == .ignored && store.inspectorTab == .diff {
                VStack(alignment: .leading, spacing: 16) {
                    Label("此项目已被 SVN 忽略", systemImage: "eye.slash")
                        .font(.headline)
                    Text(entry.relativePath)
                        .textSelection(.enabled)
                    Text("已忽略项目不会出现在待提交列表。取消忽略后，可在“未纳管”中将它添加到 SVN。")
                        .foregroundStyle(.secondary)
                    if entry.nodeKind == .directory {
                        Text("该目录整体被忽略，因此不会展开内部文件。取消目录规则后可查看其内容。")
                            .foregroundStyle(.secondary)
                    }
                    Button("取消忽略…") {
                        Task { await store.requestIgnoreRemoval(for: entry) }
                    }
                    .buttonStyle(SvnDockButtonStyle())
                    .disabled(store.isInteractionBlocked || store.isLoadingIgnoredEntries)
                    Spacer()
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if store.inspectorTab == .diff {
                DiffInspector(store: store, entry: entry)
                    .id(entry.id)
            } else {
                InformationInspector(store: store, entry: entry)
            }
        } else {
            SvnDockEmptyState(
                symbol: "doc.text.magnifyingglass",
                title: "检查文件",
                message: "选择一个文件以查看本地差异或 SVN 信息。"
            )
        }
    }

    private var diffTaskID: String {
        "\(store.inspectorTab.rawValue)::\(store.selectedWorkingCopyID?.uuidString ?? "none")::\(store.selectedEntryIDs.count)::\(store.primarySelectedEntry?.id ?? "none")"
    }

    private var historyTaskID: String {
        let workingCopyID = store.selectedWorkingCopyID?.uuidString ?? "none"
        let entryID = store.primarySelectedEntry?.id ?? "none"
        return "\(store.inspectorTab.rawValue)::\(workingCopyID)::\(store.selectedEntryIDs.count)::\(entryID)"
    }
}

private struct SelectionInspector: View {
    @Bindable var store: SvnDockStore

    private var selection: StatusActionSelection { .init(entries: store.selectedEntries) }

    var body: some View {
        let selection = self.selection
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label("已选择 \(selection.entries.count) 项", systemImage: "square.stack.3d.up")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(SvnDockTheme.text)
                Text("\(selection.entries.count - selection.directoryCount) 个文件 · \(selection.directoryCount) 个目录")
                    .font(.system(size: 13))
                    .foregroundStyle(SvnDockTheme.secondaryText)

                VStack(spacing: 10) {
                    ForEach(SvnDockStatusKind.allCases, id: \.self) { status in
                        let count = selection.entries.filter { $0.status == status }.count
                        if count > 0 {
                            HStack {
                                SvnDockStatusPill(status: status)
                                Spacer()
                                Text("\(count) 项").monospacedDigit()
                            }
                        }
                    }
                }
                .padding(16)
                .svnDockSurface(cornerRadius: 9)

                VStack(alignment: .leading, spacing: 10) {
                    Button(selection.addActionTitle) {
                        let ids = Set(selection.addableEntries.map(\.id))
                        Task { await store.addSelectedEntries(entryIDs: ids) }
                    }
                    .disabled(selection.addableEntries.isEmpty || store.isInteractionBlocked)
                    Text("添加仅处理未纳管项目和已添加目录的内容；目录包含其子项。")
                        .font(.caption)
                        .foregroundStyle(SvnDockTheme.secondaryText)
                    Button("还原 \(selection.countLabel(selection.revertibleEntries.count))…", role: .destructive) {
                        store.requestRevertConfirmation()
                    }
                    .disabled(selection.revertibleEntries.isEmpty || store.isInteractionBlocked)
                    Text("还原仅处理有本地变更的已纳管项目；确认时可检查路径及目录范围。未纳管和未更改项目不受影响。")
                        .font(.caption)
                        .foregroundStyle(SvnDockTheme.secondaryText)
                }
                .buttonStyle(SvnDockButtonStyle())

                Text("选择单个项目可查看内容或属性差异。冲突解决、忽略和历史查询可从对应项目的右键菜单进入。")
                    .font(.system(size: 12))
                    .foregroundStyle(SvnDockTheme.secondaryText)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DiffInspector: View {
    @Bindable var store: SvnDockStore
    let entry: SvnDockStatusEntry
    @StateObject private var presentationModel = DiffPresentationModel()
    @State private var localPreview: LocalFilePreview?
    @State private var previewReload = 0
    @State private var previewEncoding: SVNTextEncoding?
    @State private var decodingError: String?

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Divider()
            if entry.status == .conflicted { conflictBanner; Divider() }
            diffContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("无法切换文本编码", isPresented: Binding(get: { decodingError != nil }, set: { if !$0 { decodingError = nil } })) {
            Button("好", role: .cancel) { decodingError = nil }
        } message: { Text(decodingError ?? "") }
        .onChange(of: store.diffText) { _, text in
            if text.isEmpty { presentationModel.clear() }
        }
        .task(id: "\(entry.id)::\(entry.status.rawValue)::\(entry.fileSize ?? 0)::\(entry.modifiedAt?.timeIntervalSince1970 ?? 0)::\(previewReload)::\(previewEncoding?.rawValue ?? "auto")") {
            guard entry.status == .unversioned, entry.nodeKind != .directory,
                  let rootURL = store.selectedWorkingCopy?.rootURL else { return }
            localPreview = nil
            let relativePath = entry.relativePath
            let encoding = previewEncoding
            let task = Task.detached(priority: .userInitiated) {
                LocalFilePreview.read(relativePath: relativePath, rootURL: rootURL, encoding: encoding)
            }
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled else { return }
            localPreview = result
        }
    }

    @ViewBuilder
    private var diffContent: some View {
        if store.isLoadingDiff {
            ProgressView("正在读取差异…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entry.status == .missing {
            VStack(spacing: 12) {
                SvnDockEmptyState(
                    symbol: "exclamationmark.triangle",
                    title: "项目在本地已不存在",
                    message: missingEntryMessage
                )
                if entry.isMissingVersioned {
                    Button("标记为 SVN 删除…") {
                        store.requestMissingDeletion(for: entry)
                    }
                    .buttonStyle(SvnDockButtonStyle())
                    .disabled(store.isInteractionBlocked)
                    .padding(.bottom, 24)
                } else if entry.isMissingScheduledAddition {
                    Button("清理缺失的添加记录…") {
                        store.requestMissingAdditionCleanup(for: entry)
                    }
                    .buttonStyle(SvnDockButtonStyle())
                    .disabled(store.isInteractionBlocked)
                    .padding(.bottom, 24)
                }
            }
        } else if let error = store.diffLoadError {
            VStack(spacing: 12) {
                SvnDockEmptyState(symbol: "exclamationmark.triangle", title: "无法读取差异", message: error)
                Button("重试") { Task { await store.loadDiffForSelection() } }
                    .buttonStyle(SvnDockButtonStyle())
                    .disabled(store.isReadOnlyInteractionBlocked)
                    .padding(.bottom, 24)
            }
        } else if entry.nodeKind == .directory && store.diffText.isEmpty {
            SvnDockEmptyState(
                symbol: "folder",
                title: entry.status == .unversioned ? "目录尚未纳管" : "目录自身没有属性差异",
                message: entry.status == .unversioned
                    ? "展开目录并选择文件，可以在添加到 SVN 前预览内容。"
                    : "此处只检查目录自身的属性。选择子文件可查看其内容差异。"
            )
        } else if entry.status == .unversioned {
            unversionedContent
        } else if store.diffText.isEmpty {
            SvnDockEmptyState(
                symbol: "doc.text",
                title: "没有文本差异",
                message: "SVN 未返回内容或属性差异。文件可能与基础版本一致；可刷新状态后重新检查。"
            )
        } else {
            DiffContentView(text: store.diffText, presentationModel: presentationModel)
                .id(entry.id)
        }
    }

    private var unversionedContent: some View {
        VStack(spacing: 0) {
            HStack {
                Text("只读预览")
                Spacer()
                Picker("文本编码", selection: $previewEncoding) {
                    Text("自动").tag(nil as SVNTextEncoding?)
                    ForEach(SVNTextEncoding.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                }.fixedSize()
                if case let .encodedText(content) = localPreview { Text(content.encoding.displayName) }
                else if case .text = localPreview { Text("UTF-8") }
            }
            .font(.system(size: 11)).foregroundStyle(SvnDockTheme.secondaryText)
            .padding(.horizontal, 10).frame(height: 28)
            localPreviewContent
        }
    }

    @ViewBuilder
    private var localPreviewContent: some View {
        switch localPreview {
        case nil:
            ProgressView("正在读取文件…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .text(text):
            DiffRawTextView(text: text)
        case let .encodedText(content):
            DiffRawTextView(text: content.text)
        case let .tooLarge(limit):
            SvnDockEmptyState(symbol: "doc", title: "文件过大，未载入预览",
                              message: "只读预览支持不超过 \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)) 的文本。可通过右键菜单在 Finder 中显示文件。")
        case .binary:
            SvnDockEmptyState(symbol: "doc.zipper", title: "二进制内容无法显示为文本",
                              message: "文件包含非文本字节。可在 Finder 中使用合适的应用检查内容。")
        case .unsupportedEncoding:
            SvnDockEmptyState(symbol: "character.textbox", title: "暂不支持此文本编码",
                              message: "请选择 UTF-8、GB18030 / GBK，或在外部编辑器中查看。文件内容未被更改。")
        case .unsupportedType:
            SvnDockEmptyState(symbol: "doc.badge.ellipsis", title: "此项目不支持内容预览",
                              message: "只读预览仅支持普通文件。")
        case let .unavailable(message):
            VStack(spacing: 12) {
                SvnDockEmptyState(symbol: "exclamationmark.triangle", title: "无法读取文件", message: message)
                Button("重试") { previewReload += 1 }
                    .buttonStyle(SvnDockButtonStyle())
                    .padding(.bottom, 24)
            }
        }
    }

    private var missingEntryMessage: String {
        if entry.isMissingVersioned {
            return "这是已经纳管的项目。要从仓库删除，请先标记为 SVN 删除，再提交这次删除；目录包含其子项。若只是误删，可通过右键菜单还原文件。"
        }
        if entry.isMissingScheduledAddition {
            return "这是添加后尚未提交就被删除的项目，可以清理其添加记录。目录会连同缺失子项一起处理。"
        }
        return "此项目的 SVN 状态尚未确认或存在冲突。请刷新状态并检查后再处理。"
    }

    private var inspectorHeader: some View {
        HStack(spacing: 8) {
            SvnDockFileIcon(entry: entry, size: 20)
            Text(entry.fileName).font(.system(size: 14, weight: .semibold))
                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Text(entry.parentPath).font(.system(size: 11)).foregroundStyle(SvnDockTheme.secondaryText)
                .lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            SvnDockStatusBadge(status: entry.status)
            Menu {
                if entry.status != .unversioned {
                    Picker("文本编码：" + (store.diffEncoding?.displayName ?? "自动"), selection: Binding(
                        get: { store.diffEncodingOverride }, set: { encoding in
                            do { try store.setDiffEncoding(encoding) } catch { decodingError = error.localizedDescription }
                        })) {
                        Text("自动").tag(nil as SVNTextEncoding?)
                        ForEach(SVNTextEncoding.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                    }
                }
                Button("重新读取此文件差异") {
                    if entry.status == .unversioned { previewReload += 1 }
                    else { Task { await store.loadDiffForSelection() } }
                }.disabled(store.isLoadingDiff)
                Button("在 Finder 中显示") {
                    if let root = store.selectedWorkingCopy?.rootURL { SvnDockFileActions.reveal(root.appending(path: entry.relativePath)) }
                }
                Button("复制完整路径") {
                    if let root = store.selectedWorkingCopy?.rootURL { SvnDockFileActions.copy(root.appending(path: entry.relativePath).path(percentEncoded: false)) }
                }
                if ![.unversioned, .ignored].contains(entry.status) {
                    Button("查看提交历史") { Task { await store.showHistoryForSelection() } }
                }
            } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
            .menuStyle(.borderlessButton).fixedSize().help("文件操作")
        }
        .padding(.horizontal, 10).frame(height: 28)
        .accessibilityIdentifier("inspector.fileHeader")
        .help(entry.relativePath + (entry.status == .unversioned ? " · 只读预览" : " · BASE → 工作副本"))
    }

    private var conflictBanner: some View {
        HStack(spacing: 8) {
            Label("此项目存在冲突", systemImage: "exclamationmark.triangle.fill")
            Spacer()
            Button("审阅…") { store.requestResolveConfirmation(for: entry) }.disabled(store.isInteractionBlocked)
        }
        .font(.system(size: 11)).foregroundStyle(SvnDockTheme.red)
        .padding(.horizontal, 10).frame(height: 30).background(SvnDockTheme.red.opacity(0.06))
        .help("先处理内容、属性或路径冲突，再在审阅窗口核验并标记已解决。")
    }

}

private struct InformationInspector: View {
    @Bindable var store: SvnDockStore
    let entry: SvnDockStatusEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    SvnDockFileIcon(entry: entry, size: 50)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(entry.fileName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(SvnDockTheme.text)
                        SvnDockStatusPill(status: entry.status)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 18) {
                    InformationRow(title: "相对路径", value: entry.relativePath)
                    if let root = store.selectedWorkingCopy?.rootURL {
                        InformationRow(
                            title: "完整路径",
                            value: root.appending(path: entry.relativePath).path(percentEncoded: false)
                        )
                    }
                    InformationRow(title: "节点类型", value: entry.nodeKind == .directory ? "目录" : "文件")
                    InformationRow(title: "本地状态", value: entry.status.displayName)
                    if let repositoryStatus = entry.repositoryStatus {
                        InformationRow(title: "仓库状态", value: repositoryStatus.displayName)
                    }
                    if let changelist = entry.changelist {
                        InformationRow(title: "变更列表", value: changelist)
                    }
                    if let lockOwner = entry.lockOwner {
                        InformationRow(title: "锁定者", value: lockOwner)
                    }
                    if let fileSize = entry.fileSize {
                        InformationRow(title: "大小", value: ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
                    }
                    if let modifiedAt = entry.modifiedAt {
                        InformationRow(title: "修改时间", value: modifiedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(SvnDockTheme.subtleSurface, in: RoundedRectangle(cornerRadius: 12))

                Divider()

                HStack {
                    Button {
                        reveal()
                    } label: {
                        Label("在 Finder 中显示", systemImage: "folder")
                    }
                    Button {
                        copyPath()
                    } label: {
                        Label("复制路径", systemImage: "doc.on.doc")
                    }
                }
                .buttonStyle(SvnDockButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func reveal() {
        guard let root = store.selectedWorkingCopy?.rootURL else { return }
        SvnDockFileActions.reveal(root.appending(path: entry.relativePath))
    }

    private func copyPath() {
        guard let root = store.selectedWorkingCopy?.rootURL else { return }
        SvnDockFileActions.copy(root.appending(path: entry.relativePath).path(percentEncoded: false))
    }
}

private struct InformationRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(SvnDockTheme.secondaryText)
            Text(value)
                .font(.callout)
                .foregroundStyle(SvnDockTheme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
