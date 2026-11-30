import SwiftUI

struct ToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.button)
            .buttonStyle(.plain)
            .controlSize(.small)
            .font(DesignType.secondary)
            .foregroundStyle(isOn ? Color.accentColor : .secondary)
            .padding(.horizontal, DesignMetrics.small)
            .frame(height: DesignMetrics.chipHeight)
            .background(isOn ? DesignColor.incomingFill : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? .clear : DesignColor.separator))
            .help(title)
    }
}

struct CompareToolbar<Options: View>: View {
    @Binding var sideBySide: Bool
    @Binding var ignoreEndings: Bool
    @Binding var ignoreWhitespace: Bool
    var position: String
    var statistics: LineStatistics?
    var canGoPrevious = true
    var canGoNext = true
    var previous: () -> Void
    var next: () -> Void
    @ViewBuilder var options: () -> Options

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            Picker("比较视图", selection: $sideBySide) {
                Text("并排").tag(true)
                Text("合并").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            ToggleChip("忽略换行符", isOn: $ignoreEndings)
            ToggleChip("忽略空白", isOn: $ignoreWhitespace)
            Spacer(minLength: 0)
            Group {
                Button(action: previous) { DesignIcon("chevron.up", label: "上一处更改") }
                    .disabled(!canGoPrevious)
                Text(position).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize()
                Button(action: next) { DesignIcon("chevron.down", label: "下一处更改") }
                    .disabled(!canGoNext)
            }
            .buttonStyle(.borderless)
            Spacer(minLength: 0)
            if let statistics { LineStatisticsLabel(statistics: statistics) }
            Menu(content: options) { DesignIcon("ellipsis", label: "比较选项") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
        }
        .controlSize(.small)
        .font(DesignType.secondary)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: DesignMetrics.toolbarHeight)
        .background(DesignColor.paneChrome)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct CommitComposer: View {
    @Binding var message: String
    var checkedCount: Int
    var disabledReason: String?
    var commit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            ZStack(alignment: .topLeading) {
                if message.isEmpty {
                    Text("提交说明")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, DesignMetrics.tight)
                        .padding(.vertical, DesignMetrics.small)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $message)
                    .font(DesignType.body)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("提交说明")
            }
            .frame(height: DesignMetrics.messageHeight)
            .background(DesignColor.canvas, in: .rect(cornerRadius: DesignMetrics.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: DesignMetrics.controlRadius).strokeBorder(DesignColor.separator))

            HStack(spacing: DesignMetrics.small) {
                if let disabledReason {
                    Text(disabledReason).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                let count = DesignFormat.count(checkedCount)
                Text("已勾选 \(count) 个文件")
                    .font(DesignType.secondary.monospacedDigit()).foregroundStyle(.secondary)
                Button("提交 \(count) 个文件", action: commit)
                    .buttonStyle(.borderedProminent)
                    .disabled(disabledReason != nil)
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.normal)
        .frame(minHeight: DesignMetrics.composerMinimumHeight)
        .overlay(alignment: .top) { Divider() }
    }
}
