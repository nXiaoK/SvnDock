import SwiftUI
import SvnDockFeatures

struct MenuBarPanel: View {
    @Environment(\.svndockTheme) private var theme
    let model: AppModel
    let openMainWindow: (UUID?) -> Void
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignMetrics.small) {
                Text("工作副本").font(DesignType.paneTitle)
                Spacer()
                columnTitle("变更")
                columnTitle("冲突")
            }
            .padding(DesignMetrics.normal)
            .accessibilityAddTraits(.isHeader)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.workingCopies) { copy in copyRow(copy) }
                    if model.workingCopies.isEmpty {
                        Text("没有工作副本").font(DesignType.body).foregroundStyle(.secondary)
                            .padding(.horizontal, DesignMetrics.normal)
                            .frame(height: DesignMetrics.menuBarRowHeight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(6, CGFloat(max(1, model.workingCopies.count))) * DesignMetrics.menuBarRowHeight)
            Divider()
            HStack(spacing: DesignMetrics.small) {
                Button("退出 \(WorkspaceCopy.productName)", action: quit)
                    .accessibilityIdentifier("menubar-quit")
                Spacer()
                Button("全部更新") { model.updateAll() }
                    .disabled(model.workingCopies.isEmpty || model.isUpdatingAll)
                    .accessibilityIdentifier("menubar-update-all")
                Button("打开主窗口") { openMainWindow(nil) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("menubar-open-main")
            }
            .controlSize(.regular)
            .padding(DesignMetrics.normal)
        }
        .frame(width: DesignMetrics.menuBarPanelWidth, alignment: .topLeading)
        .background(theme.window)
    }

    private func columnTitle(_ title: String) -> some View {
        Text(title).font(DesignType.secondaryHeading).foregroundStyle(.secondary)
            .frame(width: DesignMetrics.menuBarCountWidth)
    }

    private func copyRow(_ copy: WorkingCopyModel) -> some View {
        Button { openMainWindow(copy.id) } label: {
            HStack(spacing: DesignMetrics.small) {
                Label(copy.name, systemImage: "folder")
                    .font(DesignType.rowTitle)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                count(copy.counts?.changes).frame(width: DesignMetrics.menuBarCountWidth)
                Group {
                    if let conflicts = copy.counts?.conflicts, conflicts > 0 {
                        CountPill(.conflict(conflicts))
                    } else {
                        count(copy.counts?.conflicts)
                    }
                }
                .frame(width: DesignMetrics.menuBarCountWidth)
            }
            .padding(.horizontal, DesignMetrics.normal)
            .frame(height: DesignMetrics.menuBarRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copy.name)
        .accessibilityValue(accessibilityCounts(copy.counts))
        .help(copy.name)
    }

    private func accessibilityCounts(_ counts: CopyCounts?) -> String {
        guard let counts else { return "等待读取状态" }
        return "\(DesignFormat.count(counts.changes)) 个实际变更，\(DesignFormat.count(counts.conflicts)) 个冲突"
    }

    private func count(_ value: Int?) -> some View {
        Text(value.map(DesignFormat.count) ?? "—")
            .font(DesignType.body.monospacedDigit()).foregroundStyle(.secondary)
    }
}
