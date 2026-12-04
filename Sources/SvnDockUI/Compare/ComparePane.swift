import AppKit
import CompareKit
import ImageIO
import SwiftUI
import SvnDockFeatures

enum CompareContext: Equatable, Sendable {
    case changes, update, history(before: Int?, after: Int?, workingCopy: Bool)

    func label(_ side: CompareDisplay.Side) -> String {
        switch (self, side) {
        case (.changes, .base): "仓库版本"
        case (.changes, .working): "工作副本"
        case (.changes, .unified): "仓库版本与工作副本"
        case (.update, .base): "更新前"
        case (.update, .working): "更新后"
        case (.update, .unified): "更新前后"
        case let (.history(before, _, _), .base): before.map(DesignFormat.revision) ?? "修改前"
        case (.history(_, _, true), .working): "工作副本"
        case let (.history(_, after, false), .working): after.map(DesignFormat.revision) ?? "修改后"
        case (.history, .unified): label(.base) + " → " + label(.working)
        case (_, .mine): "我的"
        case (_, .result): "结果"
        case (_, .theirs): "他们的"
        }
    }
}

struct ComparePane: View {
    @Environment(\.svndockTheme) private var theme
    @State private var splitRatio: CGFloat = 0.5
    @State private var hoveringHeaderDivider = false
    let copy: WorkingCopyModel
    let app: AppModel
    var context: CompareContext = .changes
    var modelOverride: CompareModel?
    var historyFileOverride: RevisionFileChange?
    var detailOverride: RevisionDetailModel?
    private var model: CompareModel {
        if let modelOverride { return modelOverride }
        switch context {
        case .changes: return copy.changes.compare
        case .update: return copy.updateResults.compare
        case .history: return copy.history.detail.compare
        }
    }
    private var revisionDetail: RevisionDetailModel { detailOverride ?? copy.history.detail }
    private var isLocalComparison: Bool { context == .changes }
    private var supportsHunkRevert: Bool { isLocalComparison && modelOverride == nil }
    private var historyFile: RevisionFileChange? {
        if let historyFileOverride { return historyFileOverride }
        if case .history = context { return revisionDetail.selectedFile }
        return nil
    }
    private var options: ComparisonOptions { app.comparisonOptions }

    var body: some View {
        VStack(spacing: 0) {
            if let row = model.row {
                header(row)
                if let file = historyFile, let origin = file.origin {
                    originLabel(origin, isMove: file.isMove)
                }
                switch model.content {
                case .loading, .text:
                    if let display = model.layoutDisplay {
                        let loading = model.display == nil
                        text(display, row: row, loading: loading)
                            .allowsHitTesting(!loading)
                            .accessibilityHidden(loading)
                            .overlay(alignment: .topTrailing) {
                                if loading {
                                    Label("正在读取文件…", systemImage: "hourglass")
                                        .font(DesignType.secondary)
                                        .padding(DesignMetrics.small)
                                        .background(theme.paneChrome, in: .capsule)
                                        .padding(DesignMetrics.small)
                                }
                            }
                    } else {
                        loadingLabel
                    }
                case .oversized(let bytes, let lines):
                    let size = CompareCopy.size(bytes)
                    let detail = lines.map { size + " · " + CompareCopy.lines($0) } ?? size
                    Banner(.warning, "文件过大（\(detail)）", actionTitle: "仍然加载", action: model.loadLargeFile)
                    Spacer()
                case .binary(let base, let working):
                    binary(base: base, working: working, row: row)
                case .properties(let properties):
                    ComparedPropertiesTable(properties: properties, context: context)
                case .directory(let directory):
                    if context == .update {
                        EmptyState("目录变更", symbol: "folder")
                    } else {
                        directorySummary(directory, status: row.status)
                    }
                case .unavailable:
                    EmptyState("没有可比较的内容", symbol: "doc")
                case .failed:
                    EmptyState("无法读取比较内容", symbol: "exclamationmark.triangle")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loadingLabel: some View {
        Text("正在读取文件…").font(DesignType.body).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ row: ChangeRow) -> some View {
        let directory: Bool
        if case .directory = model.content { directory = true } else { directory = row.isDirectory }
        let path = headerDirectory(row)
        return PaneHeader(row.path.name, subtitle: path.isEmpty ? nil : path, kind: .file,
                          symbol: directory ? "folder" : "doc") {
            StatusBadge(row.status.badge)
            if isLocalComparison {
                fileAction(.revert, row)
                fileAction(.markDeleted, row)
                fileAction(.restoreMissing, row)
                fileAction(.clearMissingAddition, row)
                if !copy.localTargets(.add, at: [row.path]).isEmpty {
                    Button("添加到 SVN") { copy.performLocal(.add, at: [row.path]) }
                        .controlSize(.small)
                }
            }
            if let file = historyFile, copy.history.scope?.isDirectory == false, !file.isDirectory {
                Button("追溯") { copy.history.showBlame(for: file) }.controlSize(.small).fixedSize()
            }
            if modelOverride == nil {
                if isLocalComparison {
                    Button {
                        DiffInspectorWindows.shared.openWorkingCopyFile(row.path, in: copy, app: app)
                    } label: {
                        DesignIcon("arrow.up.left.and.arrow.down.right", label: "在新窗口中查看差异")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("在新窗口中查看差异")
                    .accessibilityIdentifier("open-file-diff-window")
                } else if let file = historyFile {
                    Button {
                        DiffInspectorWindows.shared.openHistoryFile(file, from: copy.history.detail, in: copy, app: app)
                    } label: {
                        DesignIcon("arrow.up.left.and.arrow.down.right", label: "在新窗口中查看差异")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("在新窗口中查看差异")
                    .accessibilityIdentifier("open-file-diff-window")
                }
            }
            Menu {
                if isLocalComparison && hasWorkingFile(row) {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url(row)]) }
                    Button("用默认应用打开") { NSWorkspace.shared.open(url(row)) }
                }
                if !isLocalComparison {
                    Button("复制相对路径") { WorkspaceCopy.copyToPasteboard(row.path.value) }
                } else {
                    Button("复制路径") { WorkspaceCopy.copyToPasteboard(url(row).path) }
                    if let target = copy.changes.historyRow(for: row.path) {
                        Button("查看历史") { copy.showFileHistory(target.path, isDirectory: target.isDirectory) }
                        if !target.isDirectory {
                            Button("追溯") { copy.showFileHistory(target.path, annotate: true) }
                        }
                    }
                    if copy.canUndoHunk(for: row.path) {
                        Button("撤销还原此块") { copy.undoHunk() }
                    }
                }
                if let file = historyFile, copy.history.scope == nil {
                    Button("查看文件历史") { copy.history.scopeToFile(file) }
                }
            } label: {
                DesignIcon("ellipsis", label: "文件操作")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func headerDirectory(_ row: ChangeRow) -> String {
        guard historyFile != nil else { return row.path.directory }
        let common = copy.history.detail.files.commonDirectory
        if row.path.directory == common { return "" }
        let prefix = common + "/"
        if row.path.directory.hasPrefix(prefix) { return String(row.path.directory.dropFirst(prefix.count)) }
        return row.path.directory
    }

    private func originLabel(_ origin: HistoryFileVersion, isMove: Bool) -> some View {
        let action = isMove ? "移动自" : "复制自"
        let source = "/\(origin.path.value)"
        return HStack(spacing: DesignMetrics.small) {
            Text("\(action) \(DesignFormat.revision(origin.revision))").fixedSize()
            Text(source).truncationMode(.head)
            Spacer(minLength: 0)
        }
        .font(DesignType.secondary)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.comparePaneHeaderHeight)
        .overlay(alignment: .bottom) { Divider() }
        .help("\(action) \(DesignFormat.revision(origin.revision)) · \(source)")
        .accessibilityIdentifier("history-copy-origin")
    }

    @ViewBuilder
    private func fileAction(_ action: LocalCopyAction, _ row: ChangeRow) -> some View {
        if !copy.localTargets(action, at: [row.path]).isEmpty {
            Button(LocalEditCopy.title(action)) { copy.performLocal(action, at: [row.path]) }
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func text(_ display: CompareDisplay, row: ChangeRow, loading: Bool) -> some View {
        let hasBothSides = display.base != nil && display.working != nil
        if hasBothSides {
            CompareToolbar(sideBySide: bind(\.sideBySide), ignoreEndings: bind(\.ignoreLineEndings),
                           ignoreWhitespace: bind(\.ignoreWhitespace), position: changePosition(display),
                           statistics: LineStatistics(added: display.statistics.added, deleted: display.statistics.removed),
                           canGoPrevious: model.canNavigate(-1), canGoNext: model.canNavigate(1),
                           previous: { model.navigate(-1) }, next: { model.navigate(1) }, options: menu)
        }
        if display.lineEndingsOnly {
            EmptyState("内容相同，仅换行符不同", symbol: "arrow.left.and.right.text.vertical",
                       description: endingChange(display), actionTitle: "显示换行符差异", action: showEndings,
                       secondaryAction: restoreEndingsAction(row))
        } else {
            if options.ignoreLineEndings, display.lineEndingsDiffer, let change = endingChange(display) {
                let message = isLocalComparison ? "此文件的换行符与仓库不同（\(change)），已忽略，只显示内容更改。"
                    : "两侧换行符不同（\(change)），已忽略，只显示内容更改。"
                Banner(.info, message,
                       compactMessage: "已忽略换行符差异（\(change)）",
                       actionTitle: "显示换行符差异", action: showEndings)
            }
            if display.columns.count == 2 {
                GeometryReader { proxy in
                    let available = max(0, proxy.size.width - DesignMetrics.paneSeparator)
                    let ratio = AlignedTextGridView.clampedSplitRatio(splitRatio, availableWidth: available)
                    let leftWidth = floor(available * ratio)
                    let rightWidth = max(0, available - leftWidth)
                    let unversioned = row.status == .unversioned || row.status == .ignored
                    HStack(spacing: 0) {
                        compareHeader(display.columns[0].side, unversioned: unversioned)
                            .frame(width: leftWidth)
                        Divider()
                            .frame(width: DesignMetrics.paneSeparator)
                        compareHeader(display.columns[1].side, unversioned: unversioned)
                            .frame(width: rightWidth)
                    }
                    .overlay(alignment: .leading) {
                        Color.clear
                            .frame(width: 8, height: proxy.size.height)
                            .contentShape(Rectangle())
                            .offset(x: max(0, leftWidth - 3))
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .named("compare-header-split"))
                                    .onChanged { value in
                                        guard available > 0 else { return }
                                        splitRatio = AlignedTextGridView.clampedSplitRatio(
                                            (value.location.x - DesignMetrics.paneSeparator / 2) / available,
                                            availableWidth: available
                                        )
                                    }
                            )
                            .onTapGesture(count: 2) { splitRatio = 0.5 }
                            .onHover { hovering in
                                guard hovering != hoveringHeaderDivider else { return }
                                hoveringHeaderDivider = hovering
                                if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .onDisappear {
                                if hoveringHeaderDivider {
                                    hoveringHeaderDivider = false
                                    NSCursor.pop()
                                }
                            }
                    }
                    .coordinateSpace(name: "compare-header-split")
                }
                .padding(.trailing, DesignMetrics.compareRulerWidth)
                .frame(height: DesignMetrics.comparePaneHeaderHeight)
                .overlay(alignment: .bottom) { Divider() }
            } else {
                HStack(spacing: 0) {
                    ForEach(display.columns.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        let side = display.columns[index].side
                        compareHeader(side, unversioned: row.status == .unversioned || row.status == .ignored)
                    }
                }
                .padding(.trailing, DesignMetrics.compareRulerWidth)
                .frame(height: DesignMetrics.comparePaneHeaderHeight)
                .overlay(alignment: .bottom) { Divider() }
            }
            if display.rowCount > 0 {
                AlignedTextGrid(display: display, model: model, options: options, loading: loading,
                                context: context, revertHunk: hunkAction(display), splitRatio: $splitRatio)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyState("文件没有文本内容", symbol: "doc")
            }
        }
        CompareFooter(display: display, model: model, hasRuler: !display.lineEndingsOnly && display.rowCount > 0,
                      context: context)
    }

    private func compareHeader(_ side: CompareDisplay.Side, unversioned: Bool) -> some View {
        HStack(spacing: DesignMetrics.small) {
            Text(context.label(side)).font(DesignType.secondaryHeading)
            if isLocalComparison {
                if side == .base, let revision = model.revision {
                    Text("BASE · \(DesignFormat.revision(revision))").foregroundStyle(.secondary)
                } else if side == .working {
                    Text(unversioned ? "未纳管" : "本地修改").foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .font(DesignType.secondary)
        .lineLimit(1)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func menu() -> some View {
        Picker("上下文行数", selection: bind(\.context)) {
            Text("3 行").tag(ComparisonOptions.Context.three)
            Text("10 行").tag(ComparisonOptions.Context.ten)
            Text("全部").tag(ComparisonOptions.Context.all)
        }
        Toggle("自动换行", isOn: bind(\.wrapsUnified)).disabled(options.sideBySide)
        Toggle("显示不可见字符", isOn: bind(\.showsInvisibles))
        Menu("字号") {
            Button("放大") { changeFont(1) }.disabled(options.fontSize >= 18)
            Button("缩小") { changeFont(-1) }.disabled(options.fontSize <= 10)
            Button("重置为 12 pt") { bind(\.fontSize).wrappedValue = 12 }.disabled(options.fontSize == 12)
        }
        if isLocalComparison {
            Divider()
            if supportsHunkRevert, copy.canRevertHunk, let id = model.display?.id {
                Button("还原当前块") { copy.revertHunk(model.currentChange, from: id) }
            }
            if let row = model.row { fileAction(.restoreLineEndings, row) }
            Button("复制补丁") {
                if model.display != nil { model.copyPatch(WorkspaceCopy.copyToPasteboard) }
            }
            .disabled(!model.canCopyPatch)
        } else if historyFile != nil, revisionDetail.entry?.revision != nil {
            Divider()
            Button("复制修订补丁") { revisionDetail.copyPatch(WorkspaceCopy.copyToPasteboard) }
                .disabled(!revisionDetail.canCopyPatch)
        }
    }

    private func restoreEndingsAction(_ row: ChangeRow) -> FileRowAction? {
        guard isLocalComparison, !copy.localTargets(.restoreLineEndings, at: [row.path]).isEmpty else { return nil }
        return FileRowAction(title: LocalEditCopy.title(.restoreLineEndings)) { copy.performLocal(.restoreLineEndings, at: [row.path]) }
    }

    private func hunkAction(_ display: CompareDisplay) -> ((Int) -> Void)? {
        guard supportsHunkRevert, display.id == model.display?.id, copy.canRevertHunk else { return nil }
        return { copy.revertHunk($0, from: display.id) }
    }

    private func bind<Value>(_ key: WritableKeyPath<ComparisonOptions, Value>) -> Binding<Value> {
        Binding(get: { options[keyPath: key] }, set: { value in
            guard model.display != nil else { return }
            var updated = options
            updated[keyPath: key] = value
            app.setComparisonOptions(updated)
        })
    }

    private func changeFont(_ step: Int) { bind(\.fontSize).wrappedValue += step }
    private func showEndings() { bind(\.ignoreLineEndings).wrappedValue = false }

    private func changePosition(_ display: CompareDisplay) -> String {
        let total = display.changes.count
        let current = total == 0 ? 0 : model.currentChange + 1
        return "更改 \(DesignFormat.count(current)) / \(DesignFormat.count(total))"
    }

    private func endingChange(_ display: CompareDisplay) -> String? {
        guard let base = display.base, let working = display.working else { return nil }
        let left = CompareCopy.endings(base)
        let right = CompareCopy.endings(working)
        if left != right { return "\(left) → \(right)" }
        if base.endsWithNewline != working.endsWithNewline {
            if isLocalComparison { return working.endsWithNewline ? "本地新增末尾换行" : "本地缺少末尾换行" }
            return working.endsWithNewline ? "右侧新增末尾换行" : "右侧缺少末尾换行"
        }
        return "各行换行符不同"
    }

    private func binary(base: ComparedFile?, working: ComparedFile?, row: ChangeRow) -> some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Label("二进制文件", systemImage: "doc.zipper")
                .font(DesignType.windowTitle)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: DesignMetrics.normal) {
                BinaryVersionCard(title: context.label(.base), file: base)
                BinaryVersionCard(title: context.label(.working), file: working)
            }
            if isLocalComparison && hasWorkingFile(row) {
                Button("用默认应用打开") { NSWorkspace.shared.open(url(row)) }
            }
        }
        .padding(DesignMetrics.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func directorySummary(_ directory: ComparedDirectory, status: ChangeRow.Status) -> some View {
        if !directory.properties.isEmpty {
            ComparedPropertiesTable(properties: directory.properties, context: context)
        } else {
            let count = DesignFormat.count(directory.changedItems)
            let (title, description) = switch status {
            case .deleted: ("目录已标记为删除", "删除范围包含 \(count) 个子项目")
            case .missing: ("目录缺失", "包含 \(count) 个缺失子项目")
            default: ("目录变更", "目录内有 \(count) 个变更项目")
            }
            EmptyState(title, symbol: "folder", description: description)
        }
    }

    private func url(_ row: ChangeRow) -> URL { copy.localURL.appendingPathComponent(row.path.value) }

    private func hasWorkingFile(_ row: ChangeRow) -> Bool {
        row.status != .deleted && row.status != .missing
    }
}

struct BinaryVersionCard: View {
    @Environment(\.svndockTheme) private var theme
    let title: String
    let file: ComparedFile?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            Text(title).font(DesignType.paneTitle)
            if let file {
                Text(CompareCopy.size(file.byteCount)).font(DesignType.body.monospacedDigit())
                Text(file.modifiedAt?.formatted(.dateTime.year().month().day().hour().minute()) ?? "修改时间未知")
                    .font(DesignType.secondary).foregroundStyle(.secondary)
                if let bytes = file.bytes, let preview = Self.imagePreview(bytes) {
                    Image(nsImage: preview).resizable().scaledToFit()
                        .frame(maxHeight: DesignMetrics.binaryPreviewMaximum)
                        .accessibilityLabel("\(title)的图片预览")
                }
            } else {
                Text("没有此版本").font(DesignType.body).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(DesignMetrics.medium)
        .background(theme.paneChrome, in: .rect(cornerRadius: DesignMetrics.cardRadius))
    }

    private static func imagePreview(_ bytes: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(DesignMetrics.binaryPreviewMaximum * 2)
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

}

private struct CompareFooter: View {
    @Environment(\.svndockTheme) private var theme
    let display: CompareDisplay
    let model: CompareModel
    let hasRuler: Bool
    let context: CompareContext

    var body: some View {
        HStack(spacing: 0) {
            if let base = display.base { metadata(base, side: .base) }
            if display.base != nil, display.working != nil { Divider() }
            if let working = display.working { metadata(working, side: .working) }
        }
        .font(DesignType.secondary.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.trailing, hasRuler ? DesignMetrics.compareRulerWidth : 0)
        .frame(height: DesignMetrics.footerHeight)
        .background(theme.paneChrome)
        .overlay(alignment: .top) { Divider() }
        .accessibilityIdentifier("compare-footer")
    }

    private func metadata(_ document: TextDocument, side: CompareDisplay.Side) -> some View {
        let title = context.label(side)
        return HStack(spacing: DesignMetrics.small) {
            Menu {
                Button("自动检测") { model.reinterpret(side, as: nil) }
                Divider()
                ForEach(TextDocument.Encoding.allCases, id: \.self) { encoding in
                    Button(CompareCopy.encoding(encoding)) { model.reinterpret(side, as: encoding) }
                }
            } label: {
                Text(CompareCopy.encoding(document.encoding))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("重新解释\(title)的编码")
            Text(CompareCopy.endings(document)).fixedSize()
            Text(CompareCopy.lines(document.lines.count)).fixedSize()
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct ComparedPropertiesTable: View {
    @Environment(\.svndockTheme) private var theme
    let properties: [ComparedProperty]
    let context: CompareContext

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader("属性更改") { EmptyView() }
            if properties.isEmpty {
                EmptyState("没有属性差异", symbol: "list.bullet.rectangle")
            } else {
                fields("属性", context == .changes ? "仓库值" : context.label(.base),
                       context == .changes ? "工作副本值" : context.label(.working))
                    .font(DesignType.secondaryHeading)
                    .foregroundStyle(.secondary)
                    .frame(height: DesignMetrics.sectionHeight)
                    .background(theme.paneChrome)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(properties) { property in
                            fields(property.name, value(property.base), value(property.working))
                                .font(DesignType.body)
                                .textSelection(.enabled)
                                .padding(.vertical, DesignMetrics.small)
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("compare-properties")
    }

    private func fields(_ name: String, _ base: String, _ working: String) -> some View {
        HStack(alignment: .top, spacing: DesignMetrics.normal) {
            ForEach(Array([name, base, working].enumerated()), id: \.offset) { _, value in
                Text(value).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, DesignMetrics.normal)
    }

    private func value(_ property: ComparedProperty.Value?) -> String {
        switch property {
        case .text(let value): value.isEmpty ? "空值" : value
        case .binary(let bytes): "二进制（\(CompareCopy.size(bytes.count))）"
        case nil: "—"
        }
    }
}

enum CompareCopy {
    static func encoding(_ value: TextDocument.Encoding) -> String {
        switch value {
        case .utf8: "UTF-8"
        case .utf8BOM: "UTF-8 BOM"
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .gb18030: "GB18030"
        }
    }

    static func endings(_ document: TextDocument) -> String {
        let profile = document.lineEndings
        switch profile.uniform {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        case nil: return profile.lf + profile.crlf + profile.cr > 0 ? "混合换行" : "无换行"
        }
    }

    static func lines(_ count: Int) -> String { "\(DesignFormat.count(count)) 行" }
    static func fold(_ count: Int) -> String { "展开 \(lines(count))未更改" }
    static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary) }
}
