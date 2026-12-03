import SwiftUI

struct ToggleChip: View {
    @Environment(\.svndockTheme) private var theme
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
            .foregroundStyle(isOn ? theme.accent : .secondary)
            .padding(.horizontal, DesignMetrics.small)
            .frame(height: DesignMetrics.chipHeight)
            .background(isOn ? theme.incomingFill : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? .clear : DesignColor.separator))
            .help(title)
    }
}

struct CompareToolbar<Options: View>: View {
    @Environment(\.svndockTheme) private var theme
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
        .background(theme.paneChrome)
        .overlay(alignment: .bottom) { Divider() }
    }
}
