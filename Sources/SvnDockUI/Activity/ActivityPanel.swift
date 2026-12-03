import AppKit
import SwiftUI
import SvnDockFeatures
import UniformTypeIdentifiers

struct ActivityToolbarIcon: View {
    let activity: ActivityCenter
    @Environment(\.colorScheme) private var scheme
    @UsesIncreasedContrast private var increasedContrast

    var body: some View {
        let running = activity.hasRunningOperations
        ZStack {
            Image(systemName: "waveform.path").opacity(running ? 0 : 1)
            OperationSpinner(running: running).accessibilityHidden(true)
        }
        .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
        .overlay(alignment: .topTrailing) {
            if activity.hasUnreadFailures {
                Circle()
                    .fill(DesignColor.badge(.conflict, dark: scheme == .dark, increased: increasedContrast).background)
                    .frame(width: DesignMetrics.activityUnreadSize, height: DesignMetrics.activityUnreadSize)
            }
        }
        .accessibilityLabel(WorkspaceCopy.activity)
        .accessibilityValue(activity.hasUnreadFailures ? "有未读失败" : running ? "正在执行操作" : "")
        .help(WorkspaceCopy.activity)
    }
}

struct ActivityPanel: View {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast
    let center: ActivityCenter
    var openUpdate: ((ActivityRecord) -> Void)?
    var canRestore: (ActivityRecord) -> Bool = { _ in false }
    var restore: ((ActivityRecord) -> Void)?
    @State private var exporting = false
    @State private var pendingRestore: ActivityRecord?
    @State private var exportFailed = false

    private var drawerBackground: Color {
        theme.kind == .raycast ? theme.surface2 : theme.canvas
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignMetrics.small) {
                if !theme.isNative {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text("活动")
                    .font(theme.isNative ? DesignType.windowTitle : .system(size: 13.5, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if !theme.isNative {
                    Text("本次运行").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { center.setPanelPresented(false) } label: { DesignIcon("xmark", label: "关闭活动面板") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            .padding(.horizontal, theme.isNative ? DesignMetrics.normal : 14)
            .padding(.vertical, theme.isNative ? DesignMetrics.normal : 12)
            Rectangle().fill(theme.line).frame(height: 1)
            ScrollView {
                if theme.isNative {
                    nativeContent
                } else {
                    drawerContent
                }
            }
            .frame(height: theme.isNative ? DesignMetrics.activityListHeight : nil)
            .frame(minHeight: theme.isNative ? nil : 320, maxHeight: theme.isNative ? nil : .infinity)
            Rectangle().fill(theme.line).frame(height: 1)
            HStack(spacing: DesignMetrics.small) {
                if exportFailed {
                    Text("无法导出诊断").foregroundStyle(.secondary)
                } else if !theme.isNative {
                    Image(systemName: "camera").font(.system(size: 11.5)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("快照只保留在本次运行中，每副本最多 10 个")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if theme.isNative {
                    Button("导出诊断…") { exporting = true }
                        .disabled(center.records.isEmpty)
                } else {
                    drawerActionButton("导出诊断…", disabled: center.records.isEmpty) { exporting = true }
                }
            }
            .font(DesignType.toolbar)
            .padding(.horizontal, theme.isNative ? DesignMetrics.normal : 14)
            .padding(.vertical, theme.isNative ? DesignMetrics.normal : 10)
        }
        .frame(width: theme.isNative ? DesignMetrics.activityPanelWidth : 392)
        .frame(maxHeight: theme.isNative ? nil : .infinity)
        .background {
            if theme.isNative {
                RoundedRectangle(cornerRadius: DesignMetrics.cardRadius).fill(.regularMaterial)
            } else {
                RoundedRectangle(cornerRadius: theme.cardRadius).fill(drawerBackground)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.isNative ? DesignMetrics.cardRadius : theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.isNative ? DesignMetrics.cardRadius : theme.cardRadius)
            .strokeBorder(theme.lineStrong, lineWidth: 1))
        .shadow(color: theme.isNative ? DesignColor.panelShadow : Color.black.opacity(appearance == .dark ? 0.45 : 0.16),
                radius: theme.isNative ? DesignMetrics.controlRadius : 24,
                y: theme.isNative ? DesignMetrics.tight : 10)
        .accessibilityIdentifier("activity-panel")
        .confirmationDialog(ActivityCopy.restoreTitle, isPresented: Binding(get: { pendingRestore != nil },
                                                                           set: { if !$0 { pendingRestore = nil } }),
                            presenting: pendingRestore) { record in
            Button(ActivityCopy.restoreAction, role: .destructive) { restore?(record) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text(ActivityCopy.restoreConsequence)
        }
        .fileExporter(isPresented: $exporting, document: DiagnosticFile(records: center.records),
                      contentType: .json, defaultFilename: "SvnDock-Diagnostics") { result in
            if case .failure = result { exportFailed = true } else { exportFailed = false }
        }
    }

    private var nativeContent: some View {
        LazyVStack(alignment: .leading, spacing: DesignMetrics.normal) {
            if !center.running.isEmpty {
                groupTitle("正在执行")
                // A finished operation keeps its ID as a record; distinct row IDs stop the lazy stack reusing its progress row.
                ForEach(center.running, id: \.runningRowID) { progress($0) }
            }
            if !center.records.isEmpty {
                groupTitle("最近记录")
                ForEach(center.records, id: \.recordRowID) { record($0) }
            } else if center.running.isEmpty {
                Text("没有活动记录").font(DesignType.body).foregroundStyle(.secondary)
            }
        }
        .padding(DesignMetrics.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var drawerContent: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            // A finished operation keeps its ID as a record; distinct row IDs stop the lazy stack reusing its progress row.
            ForEach(center.running, id: \.runningRowID) { drawerProgress($0) }
            ForEach(center.records, id: \.recordRowID) { drawerRecord($0) }
            if center.running.isEmpty && center.records.isEmpty {
                Text("没有活动记录")
                    .font(DesignType.body)
                    .foregroundStyle(.secondary)
                    .padding(14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func drawerProgress(_ activity: ActivityProgress) -> some View {
        drawerRow(timelineIcon: {
            ZStack {
                Circle().fill(theme.accent.opacity(0.16))
                ProgressView().controlSize(.mini).scaleEffect(0.85)
            }
            .frame(width: 22, height: 22)
        }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(ActivityCopy.title(activity.action))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let write = activity.write {
                        Text(ActivityCopy.count(write))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(ActivityCopy.context(activity.copyName, detail: activity.write?.path ?? activity.detail) + " · "
                     + ActivityCopy.stage(activity.stage))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 2)
                GeometryReader { geo in
                    let fraction: CGFloat = {
                        if let write = activity.write, let total = write.total, total > 0 {
                            return min(max(CGFloat(write.processed) / CGFloat(total), 0.12), 1)
                        }
                        return 0.62
                    }()
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.surface4)
                        Capsule()
                            .fill(theme.kind == .raycast ? theme.highlight : theme.accent)
                            .frame(width: geo.size.width * fraction)
                    }
                }
                .frame(height: 3)
                .padding(.top, 8)
                HStack(spacing: 6) {
                    drawerActionButton("停止", disabled: activity.write?.canStop == false) {
                        center.stop(activity.id)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func drawerRecord(_ item: ActivityRecord) -> some View {
        let isExpanded = center.expanded.contains(item.id)
        let isRestorable = restore != nil && center.restorable.contains(item.id)
        return drawerRow(timelineIcon: {
            let badge = drawerStatusBadge(for: item)
            Image(systemName: badge.symbol)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(badge.palette.foreground)
                .frame(width: 22, height: 22)
                .background(badge.palette.background, in: Circle())
                .accessibilityHidden(true)
        }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ActivityCopy.label(item))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ActivityCopy.duration(item.duration))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(drawerSubtitle(for: item))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(.top, 2)
                HStack(spacing: 6) {
                    if isRestorable {
                        drawerActionButton(ActivityCopy.restoreAction, symbol: "arrow.counterclockwise",
                                           disabled: !canRestore(item)) {
                            pendingRestore = item
                        }
                    }
                    if item.update != nil, let openUpdate {
                        drawerActionButton("查看结果") { openUpdate(item) }
                    }
                    if let commit = item.commit {
                        drawerActionButton("复制修订号") {
                            WorkspaceCopy.copyToPasteboard(DesignFormat.revision(commit.revision))
                        }
                    }
                    drawerActionButton(isExpanded ? "收起" : "详情") {
                        center.setExpanded(item.id, expanded: !isExpanded)
                    }
                }
                .padding(.top, 8)
                if item.commit != nil {
                    Text("提交改变了仓库历史，无法在本地恢复")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                if isExpanded {
                    recordDetails(item)
                        .padding(.top, 8)
                }
            }
        }
    }

    private func drawerRow<Icon: View, Content: View>(
        @ViewBuilder timelineIcon: () -> Icon,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            timelineIcon()
                .overlay {
                    if theme.usesTimelineActivity {
                        Circle().stroke(drawerBackground, lineWidth: 4)
                    }
                }
                .padding(.top, 1)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(alignment: .leading) {
            if theme.usesTimelineActivity {
                Rectangle()
                    .fill(theme.line)
                    .frame(width: 1)
                    .padding(.leading, 24.5)
            }
        }
        .overlay(alignment: .bottom) {
            if !theme.usesTimelineActivity {
                Rectangle().fill(theme.line).frame(height: 1)
            }
        }
    }

    private func drawerActionButton(_ title: String, symbol: String? = nil, disabled: Bool = false,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                }
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .foregroundStyle(disabled ? Color.secondary.opacity(0.6) : Color.primary)
            .background(theme.surface2, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.lineStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func drawerStatusBadge(for item: ActivityRecord) -> (symbol: String, palette: DesignColor.Palette) {
        let dark = appearance == .dark
        switch item.result {
        case .succeeded:
            if let update = item.update, update.conflictCount > 0 || update.skippedCount > 0 {
                return ("exclamationmark.triangle", DesignColor.badge(.modified, dark: dark, increased: increasedContrast))
            }
            return ("checkmark", DesignColor.badge(.added, dark: dark, increased: increasedContrast))
        case .failed:
            return ("xmark", DesignColor.badge(.deleted, dark: dark, increased: increasedContrast))
        case .cancelled:
            return ("exclamationmark.triangle", DesignColor.badge(.modified, dark: dark, increased: increasedContrast))
        }
    }

    private func drawerSubtitle(for item: ActivityRecord) -> String {
        let parts = [item.copyName, ActivityCopy.result(item.result), ActivityCopy.note(item)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(theme.eyebrowFont)
            .tracking(theme.usesMonoEyebrow ? 0.5 : 0)
            .foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }

    private func progress(_ activity: ActivityProgress) -> some View {
        HStack(spacing: DesignMetrics.small) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignMetrics.groupSpacing) {
                Text(ActivityCopy.title(activity.action)).font(DesignType.paneTitle)
                Text(ActivityCopy.context(activity.copyName, detail: activity.write?.path ?? activity.detail) + " · "
                     + ActivityCopy.stage(activity.stage))
                    .font(DesignType.secondary).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let write = activity.write {
                Text(ActivityCopy.count(write)).font(DesignType.secondary.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button("停止") { center.stop(activity.id) }.controlSize(.small)
                .disabled(activity.write?.canStop == false)
        }
    }

    private func record(_ item: ActivityRecord) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { center.expanded.contains(item.id) },
                                             set: { center.setExpanded(item.id, expanded: $0) })) {
            recordDetails(item)
        } label: {
            ActivityRecordLabel(record: item, includeCopy: true)
        }
    }

    private func recordDetails(_ item: ActivityRecord) -> some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            if theme.isNative {
                if item.update != nil, let openUpdate {
                    Button("查看更新结果") { openUpdate(item) }.buttonStyle(.themedLink).font(DesignType.toolbar)
                }
                if restore != nil, center.restorable.contains(item.id) {
                    Button(ActivityCopy.restoreAction + "…") { pendingRestore = item }
                        .buttonStyle(.themedLink).font(DesignType.toolbar)
                        .disabled(!canRestore(item))
                }
            }
            if item.action == .archiveLegacyData, let directory = item.detail {
                Text("备份目录").font(DesignType.secondaryHeading)
                Text(directory).textSelection(.enabled)
            } else if item.commands.isEmpty {
                Text("没有 svn 命令").foregroundStyle(.secondary)
            } else {
                ForEach(item.commands) { command in
                    VStack(alignment: .leading, spacing: DesignMetrics.groupSpacing) {
                        Text(ActivityCopy.command(command)).lineLimit(2).truncationMode(.middle)
                        if !command.outputTail.isEmpty {
                            Text(command.outputTail).lineLimit(4).truncationMode(.head)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
            Button("复制详情") { WorkspaceCopy.copyToPasteboard(ActivityCopy.details(item)) }
                .buttonStyle(.themedLink)
                .font(DesignType.toolbar)
        }
        .font(DesignType.monospacedSecondary)
        .padding(DesignMetrics.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.paneChrome, in: .rect(cornerRadius: theme.controlRadius))
        .overlay {
            if !theme.isNative {
                RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.line, lineWidth: 1)
            }
        }
    }
}

struct ActivityRecordLabel: View {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast
    let record: ActivityRecord
    var includeCopy = false

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            if theme.isNative {
                Image(systemName: ActivityCopy.icon(record.result)).foregroundStyle(.secondary).accessibilityHidden(true)
            } else {
                let badge = statusPalette
                Image(systemName: statusGlyph)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(badge.foreground)
                    .frame(width: 22, height: 22)
                    .background(badge.background, in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: DesignMetrics.groupSpacing) {
                Text(ActivityCopy.label(record)).font(DesignType.rowTitle)
                if includeCopy || ActivityCopy.note(record) != nil {
                    Text(ActivityCopy.context(includeCopy ? record.copyName : nil, detail: ActivityCopy.note(record)))
                        .font(DesignType.secondary).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            Text(ActivityCopy.result(record.result)).foregroundStyle(.secondary)
            Text(ActivityCopy.duration(record.duration)).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(DesignType.secondary)
        .accessibilityElement(children: .combine)
    }

    private var statusGlyph: String {
        switch record.result {
        case .succeeded: "checkmark"
        case .failed: "xmark"
        case .cancelled: "exclamationmark.triangle"
        }
    }

    private var statusPalette: DesignColor.Palette {
        let dark = appearance == .dark
        switch record.result {
        case .succeeded: return DesignColor.badge(.added, dark: dark, increased: increasedContrast)
        case .failed: return DesignColor.badge(.deleted, dark: dark, increased: increasedContrast)
        case .cancelled: return DesignColor.badge(.modified, dark: dark, increased: increasedContrast)
        }
    }
}

enum ActivityCopy {
    static func title(_ action: ActivityAction) -> String {
        switch action {
        case .refresh: "刷新变更"
        case .history: "读取历史"
        case .revisionDetail: "读取修订详情"
        case .revisionRange: "比较两个修订"
        case .historyComparison: "比较历史文件"
        case .revisionPatch: "复制修订补丁"
        case .blame: "追溯文件"
        case .reverseRevision: "撤销修订"
        case .restoreHistoryFile: "恢复文件的历史版本"
        case .restoreSnapshot: "恢复到操作前"
        case .checkServer: WorkspaceCopy.checkServer
        case .compare: "读取比较"
        case .copyPatch: "复制补丁"
        case .readConflict: "读取冲突说明"
        case .resolveConflict: "解决冲突"
        case .commit: WorkspaceCopy.commit
        case .update: WorkspaceCopy.update
        case .add: "添加到 SVN"
        case .revert: "还原"
        case .markDeleted: "标记为删除"
        case .restoreMissing: "从磁盘恢复"
        case .clearMissingAddition: "清理缺失的新增记录"
        case .ignore: "忽略"
        case .restoreLineEndings: "恢复仓库换行符"
        case .cleanup: "清理工作副本"
        case .revertHunk: "还原此块"
        case .undoHunk: "撤销还原此块"
        case .registerCopy: "添加工作副本"
        case .checkout: "检出"
        case .relocate: WorkspaceCopy.relocateTitle
        case .stopManaging: "停止管理"
        case .upgrade: "升级工作副本"
        case .finderCommand: "已丢弃 Finder 命令"
        case .archiveLegacyData: "归档旧版数据"
        }
    }

    static func stage(_ stage: ActivityStage) -> String {
        switch stage {
        case .readingStatus: "读取状态"
        case .readingHistory: "读取修订历史"
        case .readingBlame: "读取逐行历史"
        case .classifying: "识别实际变更"
        case .checkingServer: "读取传入更改"
        case .readingFile: "读取文件内容"
        case .comparing: "计算差异"
        case .readingPatch: "读取补丁"
        case .preparingCommit: "准备提交"
        case .preparingUpdate: "准备更新"
        case .preparingCheckout: "准备检出"
        case .sendingFiles: "正在发送文件"
        case .updatingFiles: "正在更新文件"
        case .checkingOutFiles: "正在检出文件"
        case .transferring: "正在传输数据"
        case .awaitingServer: "等待服务器"
        case .editingWorkingCopy: "正在修改工作副本"
        case .stopping: "正在停止"
        case .verifyingCommit: "正在核对提交结果"
        case .refreshingAfterWrite: "正在刷新变更"
        case .savingSnapshot: "正在保存操作前快照"
        }
    }

    static func label(_ record: ActivityRecord) -> String {
        if let result = record.update { return UpdateCopy.title(result) }
        guard let commit = record.commit else { return title(record.action) }
        let revision = DesignFormat.revision(commit.revision)
        return commit.verified ? "已确认提交为 \(revision)" : "提交 \(revision)"
    }

    static let restoreTitle = "恢复到此操作前？"
    static let restoreAction = "恢复到此操作前"
    static let restoreConsequence = "工作副本（包括 SVN 记录）将恢复到此操作开始前的状态，之后的所有本地修改都会被替换，包括在其他编辑器中所做的修改。恢复前会自动保存当前状态，可在活动中再次恢复。已提交到仓库的内容不受影响。快照仅在本次运行期间保留。"

    static func count(_ write: CopyWriteProgress) -> String {
        let processed = DesignFormat.count(write.processed)
        if let total = write.total { return "\(processed) / \(DesignFormat.count(total))" }
        return "\(processed) 个文件"
    }

    static func result(_ value: ActivityResult) -> String {
        switch value {
        case .succeeded: "完成"
        case .failed: "失败"
        case .cancelled: "已停止"
        }
    }

    static func icon(_ value: ActivityResult) -> String {
        switch value {
        case .succeeded: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .cancelled: "stop.circle"
        }
    }

    static func duration(_ time: TimeInterval) -> String {
        if time < 1 { return "\(DesignFormat.count(Int((time * 1_000).rounded()))) 毫秒" }
        return time.formatted(.number.precision(.fractionLength(1))) + " 秒"
    }

    static func context(_ name: String?, detail: String?) -> String {
        [name, detail].compactMap { $0 }.joined(separator: " · ")
    }

    static func note(_ record: ActivityRecord) -> String? {
        switch record.finderRejection {
        case .expired: "命令已过期"
        case .outsideRoot: "目标超出所登记的工作副本"
        case .tooLarge: "命令超过 256 KiB"
        case .unregisteredRoot: "工作副本未登记"
        case .invalidDocument: "无法读取命令"
        case .unavailable: "当前状态无法执行此动作"
        case nil: record.detail
        }
    }

    static func command(_ command: ActivityCommand) -> String {
        let invocation = (["svn", command.command] + command.arguments.map {
            $0.contains(where: \.isWhitespace) ? String(reflecting: $0) : $0
        }).joined(separator: " ")
        let codes = command.errorCodes.map { "E" + String(format: "%06d", $0) }.joined(separator: ", ")
        let exit = command.exitCode.map { "退出码 \($0)" } ?? "未取得退出码"
        return [invocation, duration(command.duration), exit, codes].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func details(_ record: ActivityRecord) -> String {
        let heading = [label(record), context(record.copyName, detail: note(record)), result(record.result),
                       duration(record.duration)].joined(separator: " · ")
        let commands = record.commands.map { item in
            [command(item), item.outputTail].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return ([heading, record.finishedAt.formatted()] + commands).joined(separator: "\n\n")
    }
}

struct DiagnosticFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    private let records: [Record]

    init(records: [ActivityRecord]) {
        self.records = records.map { record in
            Record(action: record.action, result: record.result, finishedAt: record.finishedAt, duration: record.duration,
                   commands: record.commands.compactMap(Command.init))
        }
    }

    init(configuration: ReadConfiguration) throws {
        let data = configuration.file.regularFileContents ?? Data()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = try decoder.decode([Record].self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try data())
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(records)
    }

    private struct Record: Codable, Sendable {
        let action: ActivityAction
        let result: ActivityResult
        let finishedAt: Date
        let duration: TimeInterval
        let commands: [Command]
    }

    private struct Command: Codable, Sendable {
        enum Name: String, Codable, Sendable {
            case add, blame, cat, checkout, cleanup, commit, delete, diff, info, log
            case propdel, proplist, propset, relocate, resolve, resolved, revert, status, update, upgrade, version
        }

        let command: Name
        let duration: TimeInterval
        let exitCode: Int32?
        let errorCodes: [Int]

        init?(_ entry: ActivityCommand) {
            guard let command = Name(rawValue: entry.command) else { return nil }
            self.command = command
            duration = entry.duration
            exitCode = entry.exitCode
            errorCodes = entry.errorCodes
        }
    }
}

private enum ActivityRowID: Hashable {
    case running(UUID), record(UUID)
}

private extension ActivityProgress {
    var runningRowID: ActivityRowID { .running(id) }
}

private extension ActivityRecord {
    var recordRowID: ActivityRowID { .record(id) }
}
