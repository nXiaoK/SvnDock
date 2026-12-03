import SwiftUI
import SvnDockFeatures

struct OverviewPane: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    var activity: ActivityCenter?

    var showsLineEndingTip: Bool { (copy.counts?.lineEndings ?? 0) >= 20 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.large) {
                header
                cards
                server
                recentActivity
                if showsLineEndingTip { lineEndingTip }
                if copy.issues.contains(where: { $0.reason == .workingCopyFormat }) {
                    tip("工作副本需要兼容的 SVN", detail: "使用支持此格式的 SVN，或按仓库维护流程升级工作副本。")
                }
                if let issue = copy.issues.first(where: { $0.reason == .unsupportedVersion || $0.reason == .executableMissing }) {
                    tip(IssueCopy.message(issue), detail: "安装符合版本要求的 Subversion，然后刷新工作副本。")
                }
            }
            .padding(DesignMetrics.large)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("working-copy-overview")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            HStack(spacing: DesignMetrics.normal) {
                Image(systemName: "folder")
                    .foregroundStyle(theme.accent)
                    .frame(width: DesignMetrics.overviewIconSize, height: DesignMetrics.overviewIconSize)
                    .background(theme.incomingFill, in: .rect(cornerRadius: DesignMetrics.controlRadius))
                    .accessibilityHidden(true)
                Text(copy.name)
                    .font(DesignType.detailTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            HStack(spacing: DesignMetrics.small) {
                Text(WorkspaceCopy.branch(copy.info)).foregroundStyle(.secondary)
                if let revision = copy.info?.revision {
                    Text("BASE").font(DesignType.secondary).foregroundStyle(.secondary)
                    Text(DesignFormat.revision(revision)).font(DesignType.monospacedSecondary)
                }
            }
            .font(DesignType.body)
            Grid(alignment: .leading, horizontalSpacing: DesignMetrics.normal, verticalSpacing: DesignMetrics.tight) {
                location("仓库地址", copy.info?.repositoryURL?.absoluteString)
                location("本地路径", copy.localPath)
            }
        }
    }

    private func location(_ title: String, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "—").lineLimit(1).truncationMode(.middle).help(value ?? title)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let value {
                Button { WorkspaceCopy.copyToPasteboard(value) } label: {
                    DesignIcon("document.on.document", label: "复制" + title)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }.font(DesignType.body)
    }

    private var cards: some View {
        HStack(spacing: DesignMetrics.small) {
            card(.changes, label: "实际变更", symbol: "doc.text", count: copy.counts?.changes)
            card(.conflicts, label: "冲突", symbol: "exclamationmark.triangle", count: copy.counts?.conflicts)
            card(.unversioned, label: "未纳管", symbol: "questionmark.circle", count: copy.counts?.unversioned)
            card(.lineEndings, label: "仅换行符不同", symbol: "arrow.turn.down.left", count: copy.counts?.lineEndings)
        }
    }

    private func card(_ section: ChangeSectionKind, label: String, symbol: String, count: Int?) -> some View {
        Button { copy.changes.revealSection(section) } label: {
            VStack(alignment: .leading, spacing: DesignMetrics.small) {
                HStack(spacing: DesignMetrics.tight) {
                    Image(systemName: symbol).accessibilityHidden(true)
                    Text(label).lineLimit(1)
                }
                .font(DesignType.secondary)
                .foregroundStyle(.secondary)
                HStack(spacing: DesignMetrics.tight) {
                    Text(count.map(DesignFormat.count) ?? "—").font(DesignType.overviewCount)
                    Spacer(minLength: 0)
                    if let count, count > 0 {
                        Image(systemName: "chevron.right")
                            .font(DesignType.secondary).foregroundStyle(theme.accent)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .padding(.horizontal, DesignMetrics.normal)
            .frame(maxWidth: .infinity, minHeight: DesignMetrics.overviewCardHeight, alignment: .leading)
            .background(theme.paneChrome, in: .rect(cornerRadius: DesignMetrics.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: DesignMetrics.cardRadius).strokeBorder(DesignColor.separator)
            }
        }
        .buttonStyle(.plain)
        .disabled((count ?? 0) == 0)
        .accessibilityElement(children: .combine)
        .help((count ?? 0) > 0 ? "在变更列表中显示“\(label)”" : label)
    }

    private var server: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            Text("服务器").font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
            HStack(spacing: DesignMetrics.small) {
                if copy.isCheckingServer {
                    OperationSpinner(running: true)
                        .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
                    Text("正在检查").foregroundStyle(.secondary)
                } else {
                    Label(serverStatus, systemImage: serverSymbol).foregroundStyle(.secondary)
                    if let incoming = copy.incoming, incoming.count > 0 {
                        Button(WorkspaceCopy.update) { copy.update() }.disabled(!copy.canUpdate)
                    } else {
                        Button("检查") { copy.checkServer() }
                    }
                }
            }
            .font(DesignType.body)
            .buttonStyle(.themedLink)
            .accessibilityIdentifier("server-status")
        }
    }

    var serverStatus: String {
        guard let incoming = copy.incoming else { return "未检查" }
        let time = incoming.checkedAt.formatted(.dateTime.hour().minute())
        let status = incoming.count > 0 ? "有 \(DesignFormat.count(incoming.count)) 个传入更改" : "已是最新"
        return status + "（" + time + "）"
    }

    private var serverSymbol: String {
        guard let incoming = copy.incoming else { return "circle.dashed" }
        return incoming.count > 0 ? "arrow.down.circle" : "checkmark.circle"
    }

    private var recentActivity: some View {
        let recent = activity?.recent(for: copy.id) ?? []
        return VStack(alignment: .leading, spacing: DesignMetrics.small) {
            Text("最近活动").font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
            if recent.isEmpty {
                Text("没有最近活动").font(DesignType.body).foregroundStyle(.secondary)
            } else {
                ForEach(recent) { record in
                    if let report = record.update {
                        Button { copy.showUpdateResult(report) } label: { ActivityRecordLabel(record: record) }
                            .buttonStyle(.plain).help("查看更新结果")
                    } else {
                        ActivityRecordLabel(record: record).help(record.finishedAt.formatted())
                    }
                }
            }
        }
    }

    private var lineEndingTip: some View {
        tip("\(DesignFormat.count(copy.counts?.lineEndings ?? 0)) 个文件仅换行符不同",
            detail: "这些文件的文本与仓库版本相同。SvnDock 将它们单独列出，默认不纳入提交。")
    }

    private func tip(_ title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: DesignMetrics.small) {
            Image(systemName: "info.circle").foregroundStyle(theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                Text(title).font(DesignType.paneTitle)
                Text(detail).font(DesignType.body).foregroundStyle(.secondary)
            }
        }
        .padding(DesignMetrics.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.paneChrome, in: .rect(cornerRadius: DesignMetrics.cardRadius))
        .accessibilityElement(children: .combine)
    }
}

struct MultiSelectionPane: View {
    @Environment(\.svndockTheme) private var theme
    let copy: WorkingCopyModel
    private var selection: Set<ChangePath> { copy.changes.selection }
    private var summary: [SelectedStatusCount] { copy.changes.selectionSummary }
    private var extraActions: [LocalCopyAction] {
        [.markDeleted, .restoreMissing, .clearMissingAddition, .restoreLineEndings]
            .filter { !copy.localTargets($0, at: selection).isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.large) {
                Text("已选中 \(DesignFormat.count(selection.count)) 个项目")
                    .font(DesignType.detailTitle)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: DesignMetrics.small) {
                    Text("状态分布").font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(summary) { item in
                            if item.id != summary.first?.id { Divider() }
                            HStack(spacing: DesignMetrics.small) {
                                StatusBadge(item.status.badge).accessibilityHidden(true)
                                Text(item.status.badge.title)
                                Spacer()
                                Text(DesignFormat.count(item.count)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(DesignType.body)
                            .padding(.horizontal, DesignMetrics.normal)
                            .frame(minHeight: DesignMetrics.sidebarRowHeight)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .background(theme.paneChrome, in: .rect(cornerRadius: DesignMetrics.cardRadius))
                    .overlay(RoundedRectangle(cornerRadius: DesignMetrics.cardRadius).strokeBorder(DesignColor.separator))
                }
                VStack(alignment: .leading, spacing: DesignMetrics.small) {
                    Text("批量动作").font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
                    HStack(spacing: DesignMetrics.small) {
                        Button("勾选") { copy.changes.setIncluded(true, for: selection) }
                            .disabled(!copy.changes.canSetIncluded(true, for: selection))
                        Button("取消勾选") { copy.changes.setIncluded(false, for: selection) }
                            .disabled(!copy.changes.canSetIncluded(false, for: selection))
                        localButton(.add)
                        localButton(.revert)
                        LocalIgnoreMenu(copy: copy, paths: selection)
                    }
                    .buttonStyle(.bordered)
                    if !extraActions.isEmpty {
                        HStack(spacing: DesignMetrics.small) {
                            ForEach(extraActions, id: \.self) { localButton($0) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(DesignMetrics.large)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("multi-selection-summary")
    }

    private func localButton(_ action: LocalCopyAction) -> some View {
        Button(LocalEditCopy.title(action)) { copy.performLocal(action, at: selection) }
            .disabled(copy.localTargets(action, at: selection).isEmpty)
    }
}
