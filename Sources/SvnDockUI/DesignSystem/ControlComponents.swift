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
        let radius: CGFloat = theme.isNative || theme.usesCapsuleTabs ? DesignMetrics.chipHeight / 2 : theme.controlRadius
        Toggle(title, isOn: $isOn)
            .toggleStyle(.button)
            .buttonStyle(.plain)
            .controlSize(.small)
            .font(DesignType.secondary)
            .foregroundStyle(isOn ? (theme.isNative || theme.kind == .linear ? theme.accent : .primary) : .secondary)
            .padding(.horizontal, DesignMetrics.small)
            .frame(height: DesignMetrics.chipHeight)
            .background(isOn ? (theme.isNative || theme.kind == .linear ? theme.incomingFill : theme.surface3) : .clear,
                        in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius)
                .strokeBorder(isOn ? (theme.usesUnderlineTabs ? theme.lineStrong : .clear) : theme.line))
            .help(title)
    }
}

/// Theme-styled mode/segmented switcher: native segmented in System, rounded pills in Linear,
/// full capsules in Raycast, and crisp underline tabs in Vercel.
struct ThemedSegmentedPicker<Option: Hashable>: View {
    @Environment(\.svndockTheme) private var theme
    let options: [(value: Option, title: String)]
    @Binding var selection: Option
    var disabled = false

    var body: some View {
        if theme.isNative {
            Picker("", selection: $selection) {
                ForEach(options, id: \.value) { item in
                    Text(item.title).tag(item.value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(disabled)
        } else if theme.usesUnderlineTabs {
            HStack(spacing: 4) {
                ForEach(options, id: \.value) { item in
                    let active = selection == item.value
                    Button {
                        if !disabled { selection = item.value }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 12, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? .primary : .secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(active ? theme.accent : .clear)
                                    .frame(height: 2)
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                }
            }
        } else {
            let outerRadius: CGFloat = theme.usesCapsuleTabs ? 99 : theme.controlRadius
            let innerRadius: CGFloat = theme.usesCapsuleTabs ? 99 : max(4, theme.controlRadius - 2)
            HStack(spacing: 2) {
                ForEach(options, id: \.value) { item in
                    let active = selection == item.value
                    Button {
                        if !disabled { selection = item.value }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(active ? .primary : .secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 22)
                            .background(active ? theme.canvas : .clear,
                                        in: .rect(cornerRadius: innerRadius))
                            .shadow(color: active ? .black.opacity(0.14) : .clear, radius: 1.5, y: 0.5)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                }
            }
            .padding(2)
            .background(theme.surface3, in: .rect(cornerRadius: outerRadius))
            .overlay(RoundedRectangle(cornerRadius: outerRadius).strokeBorder(theme.line, lineWidth: 1))
        }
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
            ThemedSegmentedPicker(options: [(true, "并排"), (false, "合并")], selection: $sideBySide)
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
