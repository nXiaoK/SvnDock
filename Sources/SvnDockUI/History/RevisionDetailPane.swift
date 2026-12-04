import SwiftUI
import SvnDockFeatures

struct RevisionDetailPane: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    let app: AppModel
    var detailOverride: RevisionDetailModel?
    @State private var updateRevision: Int?
    private var model: RevisionDetailModel { detailOverride ?? copy.history.detail }

    var body: some View {
        VStack(spacing: 0) {
            if detailOverride == nil, let version = copy.history.blame.version {
                BlamePane(history: copy.history, version: version, options: app.comparisonOptions)
            } else if let entry = model.layoutEntry {
                let replacing = model.entry == nil
                VStack(spacing: 0) {
                    if let row = entry.revision { revisionHeader(row, message: entry.message) }
                    if let range = entry.range { rangeHeader(range) }
                    if detailOverride != nil {
                        HSplitView {
                            RevisionFilesPane(copy: copy, app: app, detailOverride: detailOverride, fillsHeight: true)
                                .frame(minWidth: 240, idealWidth: 300, maxWidth: 440, maxHeight: .infinity)
                            fileComparePane
                                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        GeometryReader { proxy in
                            VStack(spacing: 0) {
                                RevisionFilesPane(copy: copy, app: app, detailOverride: detailOverride,
                                                  fillsHeight: false, availableHeight: proxy.size.height)
                                fileComparePane
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                }
                .allowsHitTesting(!replacing)
                .accessibilityHidden(replacing)
                .overlay(alignment: .topTrailing) {
                    if replacing {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("正在读取修订详情")
                            .padding(DesignMetrics.small)
                            .background(theme.paneChrome, in: .capsule)
                            .padding(DesignMetrics.small)
                    }
                }
            } else if model.isLoading {
                loadingIndicator
            } else if !copy.history.selection.isEmpty {
                EmptyState(copy.history.selection.count == 2 ? "无法读取修订间差异" : "无法读取修订详情",
                           symbol: "exclamationmark.triangle")
            } else {
                EmptyState("选择修订以查看详情", symbol: "clock", description: "按住 ⌘ 选择两个修订，比较其间更改")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("revision-detail")
        .sheet(isPresented: Binding(get: { updateRevision != nil }, set: { if !$0 { updateRevision = nil } })) {
            if let updateRevision {
                UpdateRevisionSheet(copy: copy, revision: updateRevision)
            }
        }
    }

    private var loadingIndicator: some View {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("正在读取修订详情")
    }

    @ViewBuilder
    private var fileComparePane: some View {
        if let file = model.layoutFile {
            let before = model.usesWorkingCopy ? file.after?.revision : file.before?.revision
            let after = model.usesWorkingCopy ? nil : file.after?.revision
            ComparePane(copy: copy, app: app,
                        context: .history(before: before, after: after, workingCopy: model.usesWorkingCopy),
                        modelOverride: detailOverride?.compare,
                        historyFileOverride: detailOverride != nil ? file : nil,
                        detailOverride: detailOverride)
        } else {
            EmptyState("选择文件以查看修订差异", symbol: "arrow.left.and.right.text.vertical")
        }
    }

    private func revisionHeader(_ row: RevisionRow, message text: String) -> some View {
        return VStack(alignment: .leading, spacing: DesignMetrics.small) {
            HStack(spacing: DesignMetrics.small) {
                Text(DesignFormat.revision(row.number))
                    .font(theme.isNative ? DesignType.revision : theme.eyebrowFont)
                    .tracking(theme.usesMonoEyebrow ? 0.5 : 0)
                    .accessibilityAddTraits(.isHeader).fixedSize()
                Text(Self.byline(row)).font(DesignType.secondary).foregroundStyle(.secondary)
                    .lineLimit(1).help(Self.byline(row))
                Spacer(minLength: 0)
                if !theme.isNative {
                    Button("更新到 \(DesignFormat.revision(row.number))") { updateRevision = row.number }
                        .buttonStyle(.themedPrimary)
                        .disabled(!copy.canUpdate).fixedSize()
                }
                Button(model.usesWorkingCopy ? "返回修订比较" : "与工作副本比较", action: model.toggleWorkingCopyComparison)
                    .disabled(!model.canCompareWorkingCopy).fixedSize()
                if detailOverride == nil {
                    Button(HistoryWriteCopy.reverse, action: copy.requestReverseRevision)
                        .disabled(!copy.canReverseRevision).fixedSize()
                    Button {
                        DiffInspectorWindows.shared.openRevision(row.number, in: copy, app: app)
                    } label: {
                        DesignIcon("arrow.up.left.and.arrow.down.right", label: "在新窗口中查看修订")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("在新窗口中查看此修订")
                    .accessibilityIdentifier("open-revision-window")
                }
                Menu {
                    Button("更新到此修订…") { updateRevision = row.number }.disabled(!copy.canUpdate)
                    Divider()
                    Button("复制修订号") { WorkspaceCopy.copyToPasteboard(DesignFormat.revision(row.number)) }
                    Button("复制说明") { WorkspaceCopy.copyToPasteboard(text) }.disabled(text.isEmpty)
                    Button("复制补丁") { model.copyPatch(WorkspaceCopy.copyToPasteboard) }.disabled(!model.canCopyPatch)
                } label: {
                    DesignIcon("ellipsis", label: "修订操作")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .controlSize(.small)
            ViewThatFits(in: .vertical) {
                message(text).fixedSize(horizontal: false, vertical: true)
                ScrollView { message(text).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(maxHeight: DesignMetrics.historyMessageMaximum, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignMetrics.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.line).frame(height: 1) }
    }

    private func rangeHeader(_ range: RevisionRange) -> some View {
        HStack(spacing: DesignMetrics.small) {
            Text("修订间比较").font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
            Text("\(DesignFormat.revision(range.older)) → \(DesignFormat.revision(range.newer))")
                .font(DesignType.revision)
            Spacer()
        }
        .padding(DesignMetrics.normal)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func message(_ text: String) -> some View {
        Text(text.isEmpty ? "无提交说明" : text)
            .font(DesignType.body)
            .foregroundStyle(text.isEmpty ? Color.secondary : Color.primary)
            .textSelection(.enabled)
    }

    private static func byline(_ row: RevisionRow) -> String {
        let date = row.date.map(DesignFormat.historyDate) ?? "未知时间"
        return (row.author ?? "未知作者") + " · " + date
    }
}

struct RevisionFilesLayout {
    static let minimumCompareHeight: CGFloat = 140
    static let fallbackMaximumHeight: CGFloat = 480

    let minimum: CGFloat
    let maximum: CGFloat
    let defaultHeight: CGFloat
    let height: CGFloat

    init(rowCount: Int, rowHeight: CGFloat, availableHeight: CGFloat, rememberedHeight: Double?) {
        let chromeHeight = DesignMetrics.toolbarHeight + DesignMetrics.medium
        let preferredMinimum = rowHeight * 2
        let computedMaximum: CGFloat
        if availableHeight > 0 {
            let maxRoom = availableHeight - chromeHeight - Self.minimumCompareHeight
            computedMaximum = max(rowHeight, maxRoom)
        } else {
            computedMaximum = max(preferredMinimum, Self.fallbackMaximumHeight)
        }
        let minBound = min(preferredMinimum, computedMaximum)
        let maxBound = max(minBound, computedMaximum)
        let natural = rowHeight * CGFloat(min(8, max(2, rowCount)))
        let initial = min(maxBound, max(minBound, natural))
        self.minimum = minBound
        self.maximum = maxBound
        self.defaultHeight = initial
        let requested = rememberedHeight.map { CGFloat($0) } ?? initial
        self.height = min(maxBound, max(minBound, requested))
    }

    func clamped(_ value: CGFloat) -> CGFloat {
        min(maximum, max(minimum, value))
    }
}

private struct RevisionFilesPane: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    let app: AppModel
    var detailOverride: RevisionDetailModel?
    var fillsHeight = false
    var availableHeight: CGFloat = 0
    private var model: RevisionDetailModel { detailOverride ?? copy.history.detail }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader("更改的文件", subtitle: pathsSubtitle) {
                TextField("筛选文件", text: Binding(get: { model.fileFilter }, set: { model.setFileFilter($0) }))
                    .font(DesignType.secondary)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: DesignMetrics.revisionFilterWidth)
                Menu {
                    Picker("布局", selection: Binding(get: { model.style }, set: { model.setStyle($0) })) {
                        Text("平铺").tag(ChangeViewStyle.flat)
                        Text("树形").tag(ChangeViewStyle.tree)
                    }
                } label: {
                    DesignIcon("line.3.horizontal", label: "文件列表布局")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if model.layoutFiles.rowCount > 0 {
                let outline = RevisionPathsOutline(copy: copy, detailOverride: detailOverride, files: model.layoutFiles,
                                                   selected: model.layoutFile?.id, collapsed: model.collapsedGroups,
                                                   statistics: model.fileStatistics, style: model.style,
                                                   onOpenFile: { file in
                                                       DiffInspectorWindows.shared.openHistoryFile(file, from: model, in: copy, app: app)
                                                   })
                if fillsHeight {
                    outline.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let layout = RevisionFilesLayout(
                        rowCount: model.layoutFiles.rowCount,
                        rowHeight: theme.fileRowHeight,
                        availableHeight: availableHeight,
                        rememberedHeight: model.filesHeight
                    )
                    outline.frame(height: layout.height)
                    RevisionFilesResizer(
                        layout: layout,
                        rowHeight: theme.fileRowHeight,
                        resize: model.rememberFilesHeight,
                        reset: model.resetFilesHeight
                    )
                }
            } else {
                Text(model.fileFilter.isEmpty ? "这个修订没有文件变更" : "没有匹配的文件")
                    .font(DesignType.secondary).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: DesignMetrics.sectionHeight)
                Divider()
            }
        }
    }

    private var pathsSubtitle: String {
        let count = DesignFormat.count(model.layoutFiles.pathCount)
        guard !model.layoutFiles.commonDirectory.isEmpty else { return count }
        return count + " · " + model.layoutFiles.commonDirectory
    }
}

private struct RevisionFilesResizer: View {
    @Environment(\.svndockTheme) private var theme
    let layout: RevisionFilesLayout
    let rowHeight: CGFloat
    let resize: (Double) -> Void
    let reset: () -> Void

    var body: some View {
        VerticalResizeHandle(
            currentValue: { layout.height },
            onDrag: { start, deltaDown in
                resize(Double(layout.clamped(start + deltaDown)))
            },
            onReset: reset
        )
        .frame(maxWidth: .infinity)
        .frame(height: DesignMetrics.medium)
        .background(theme.paneChrome, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityLabel("文件列表高度")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: resize(Double(layout.clamped(layout.height + rowHeight)))
            case .decrement: resize(Double(layout.clamped(layout.height - rowHeight)))
            @unknown default: break
            }
        }
        .help("拖动调整文件列表高度，双击恢复默认")
    }
}
