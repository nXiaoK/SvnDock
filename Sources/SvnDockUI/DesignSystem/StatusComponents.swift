import AppKit
import SwiftUI

struct StatusBadge: View {
    enum Kind: CaseIterable, Hashable {
        case modified, added, deleted, replaced, conflict, unversioned, missing, ignored

        var letter: String {
            switch self {
            case .modified: "M"
            case .added: "A"
            case .deleted: "D"
            case .replaced: "R"
            case .conflict: "C"
            case .unversioned: "?"
            case .missing: "!"
            case .ignored: "I"
            }
        }

        var title: String {
            switch self {
            case .modified: "已修改"
            case .added: "已新增"
            case .deleted: "已删除"
            case .replaced: "已替换"
            case .conflict: "冲突"
            case .unversioned: "未纳管"
            case .missing: "缺失"
            case .ignored: "已忽略"
            }
        }
    }

    let kind: Kind
    var selected: Bool

    @Environment(\.svndockTheme) private var theme
    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast

    init(_ kind: Kind, selected: Bool = false) {
        self.kind = kind
        self.selected = selected
    }

    var body: some View {
        let palette = DesignColor.badge(kind, dark: appearance == .dark, increased: increasedContrast)
        let invert = selected && !theme.usesSoftSelection
        let radius: CGFloat = theme.isNative || theme.usesOutlinedBadges ? DesignMetrics.smallRadius : 5
        Text(kind.letter)
            .font(DesignType.badge)
            .foregroundStyle(invert ? DesignColor.selectedLabel : (theme.usesOutlinedBadges && kind == .conflict ? palette.background : palette.foreground))
            .frame(width: DesignMetrics.badgeSize, height: DesignMetrics.badgeSize)
            .background(
                invert ? DesignColor.selectedBadge : (theme.usesOutlinedBadges ? .clear : palette.background),
                in: .rect(cornerRadius: radius)
            )
            .overlay {
                if theme.usesOutlinedBadges && !invert {
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(kind == .conflict ? palette.background : palette.foreground, lineWidth: 1)
                }
            }
            .help(kind.title)
            .accessibilityLabel(kind.title)
    }
}

struct CountPill: View {
    @Environment(\.svndockTheme) private var theme
    enum Kind {
        case count(Int), conflict(Int), incoming(Int), behind(Int), unread, working
    }

    let kind: Kind

    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast

    init(_ kind: Kind) { self.kind = kind }

    var body: some View {
        Group {
            switch kind {
            case .count(0):
                Text("—").foregroundStyle(.secondary).accessibilityLabel("没有实际变更")
            case .count(let count):
                pill(text: DesignFormat.count(count), label: "\(DesignFormat.count(count)) 个实际变更",
                     foreground: .secondary, background: theme.isNative ? DesignColor.neutralPill : theme.surface3)
            case .conflict(let count):
                let palette = DesignColor.badge(.conflict, dark: appearance == .dark, increased: increasedContrast)
                pill(text: DesignFormat.count(count), label: "\(DesignFormat.count(count)) 个冲突",
                     icon: "exclamationmark.triangle",
                     foreground: theme.isNative ? palette.foreground : palette.background,
                     background: theme.isNative ? palette.background : palette.background.opacity(0.16))
            case .incoming(let count):
                pill(text: DesignFormat.count(count), label: "\(DesignFormat.count(count)) 个传入更改",
                     icon: "arrow.down",
                     foreground: theme.kind == .linear || theme.isNative ? theme.accent : .primary,
                     background: theme.incomingFill)
            case .behind(let count):
                pill(text: DesignFormat.count(count), label: "落后 \(DesignFormat.count(count)) 个版本",
                     icon: "arrow.down",
                     foreground: theme.kind == .linear || theme.isNative ? theme.accent : .primary,
                     background: theme.incomingFill)
            case .unread:
                DesignIcon("circle", label: "尚未读取").font(DesignType.secondary)
            case .working:
                OperationSpinner(running: true)
                    .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
                    .accessibilityLabel("正在执行操作")
            }
        }
        .font(DesignType.secondaryHeading.monospacedDigit())
        .frame(minWidth: DesignMetrics.pillHeight, minHeight: DesignMetrics.pillHeight,
               maxHeight: DesignMetrics.pillHeight)
    }

    private func pill(text: String, label: String, icon: String? = nil,
                      foreground: Color, background: Color) -> some View {
        HStack(spacing: DesignMetrics.groupSpacing) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, DesignMetrics.pillInset)
        .frame(height: DesignMetrics.pillHeight)
        .background(background, in: .rect(cornerRadius: theme.usesSquarePills ? DesignMetrics.smallRadius : DesignMetrics.pillHeight / 2))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .help(label)
    }
}

struct OperationSpinner: NSViewRepresentable {
    let running: Bool

    final class Coordinator {
        var running = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        return spinner
    }

    func updateNSView(_ spinner: NSProgressIndicator, context: Context) {
        guard context.coordinator.running != running else { return }
        context.coordinator.running = running
        if running { spinner.startAnimation(nil) }
        else { spinner.stopAnimation(nil) }
    }
}

struct DesignIcon: View {
    let symbol: String
    let label: String

    init(_ symbol: String, label: String) {
        self.symbol = symbol
        self.label = label
    }

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel(label)
            .help(label)
    }
}

struct LineStatistics: Equatable {
    var added: Int
    var deleted: Int
}

struct LineStatisticsLabel: View {
    @Environment(\.svndockTheme) private var theme
    let statistics: LineStatistics
    var selected = false

    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast

    var body: some View {
        HStack(spacing: DesignMetrics.tight) {
            if statistics.added > 0 {
                Text("+\(DesignFormat.count(statistics.added))")
                    .foregroundStyle(color(.added))
            }
            if statistics.deleted > 0 {
                Text("−\(DesignFormat.count(statistics.deleted))")
                    .foregroundStyle(color(.deleted))
            }
        }
        .font(DesignType.monospacedSecondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("新增 \(statistics.added) 行，删除 \(statistics.deleted) 行")
    }

    private func color(_ kind: StatusBadge.Kind) -> Color {
        selected && !theme.usesSoftSelection ? DesignColor.selectedSecondary :
            DesignColor.badge(kind, dark: appearance == .dark, increased: increasedContrast).foreground
    }
}

enum CheckState {
    case unavailable, unchecked, checked, mixed

    var value: NSControl.StateValue {
        switch self {
        case .unavailable, .unchecked: .off
        case .checked: .on
        case .mixed: .mixed
        }
    }
}

struct CommitCheckbox: NSViewRepresentable {
    var state: CheckState
    var action: (() -> Void)?

    @MainActor
    final class Coordinator: NSObject {
        var state: CheckState = .unavailable
        var action: (() -> Void)?

        @objc func activate(_ button: NSButton) {
            button.state = state.value
            action?()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.activate(_:)))
        button.controlSize = .small
        button.allowsMixedState = true
        button.setAccessibilityLabel("纳入提交")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.state = state
        context.coordinator.action = action
        button.state = state.value
        button.isEnabled = action != nil
    }
}

struct SectionHeader: View {
    @Environment(\.svndockTheme) private var theme
    let title: String
    let count: Int
    var check: CheckState = .unavailable
    var note: String?
    var processing = false
    var conflict = false
    var toggle: (() -> Void)?

    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast

    init(_ title: String, count: Int, check: CheckState = .unavailable,
         note: String? = nil, processing: Bool = false, conflict: Bool = false, toggle: (() -> Void)? = nil) {
        self.title = title
        self.count = count
        self.check = check
        self.note = note
        self.processing = processing
        self.conflict = conflict
        self.toggle = toggle
    }

    var body: some View {
        HStack(spacing: DesignMetrics.tight) {
            if check != .unavailable {
                CommitCheckbox(state: check, action: toggle)
                    .disabled(toggle == nil)
                    .frame(width: DesignMetrics.checkSize, height: DesignMetrics.checkSize)
            }
            Text(title).font(theme.eyebrowFont)
                .tracking(theme.usesMonoEyebrow ? 0.5 : 0)
                .foregroundStyle(conflict ? conflictTitle : .secondary)
                .accessibilityAddTraits(.isHeader)
            Text(DesignFormat.count(count))
                .font(DesignType.secondary.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let note {
                Text(note)
                    .font(DesignType.secondary)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            if processing {
                ProgressView().controlSize(.small)
                    .frame(width: DesignMetrics.pillHeight, height: DesignMetrics.pillHeight)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: DesignMetrics.sectionHeight)
        .accessibilityElement(children: .contain)
    }

    private var conflictTitle: Color {
        DesignColor.badge(.deleted, dark: appearance == .dark, increased: increasedContrast).foreground
    }
}

struct FileRowAction: Identifiable {
    var id: String { title }
    let title: String
    let perform: () -> Void
}

struct FileRow: View {
    @Environment(\.svndockTheme) private var theme
    let name: String
    var directory: String = ""
    var isDirectory = false
    var status: StatusBadge.Kind?
    var check: CheckState = .unavailable
    var note: String?
    var statistics: LineStatistics?
    var selected = false
    var excluded = false
    var toggle: (() -> Void)?
    var quickActions: [FileRowAction] = []
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            Group {
                if check == .unavailable {
                    Color.clear.accessibilityHidden(true)
                } else {
                    CommitCheckbox(state: check, action: toggle).disabled(toggle == nil)
                }
            }
            .frame(width: DesignMetrics.checkSize, height: DesignMetrics.checkSize)
            Image(systemName: isDirectory ? "folder" : "doc")
                .font(DesignType.body)
                .foregroundStyle(secondary)
                .frame(width: DesignMetrics.iconSize)
                .accessibilityHidden(true)
            Text(name)
                .font(DesignType.body)
                .foregroundStyle(invertSelection ? DesignColor.selectedLabel : .primary)
                .truncationMode(.middle)
                .layoutPriority(1)
            if !directory.isEmpty {
                Text(directory)
                    .font(DesignType.secondary)
                    .foregroundStyle(secondary)
                    .truncationMode(.head)
                    .frame(minWidth: DesignMetrics.minimumDirectoryWidth, alignment: .leading)
            }
            Spacer(minLength: 0)
            if hovering {
                ForEach(quickActions) { action in
                    Button(action.title, action: action.perform)
                        .buttonStyle(.borderless)
                        .font(DesignType.secondary)
                        .foregroundStyle(invertSelection ? DesignColor.selectedLabel : theme.linkColor)
                        .fixedSize()
                }
            }
            if excluded { tag("不提交") }
            if let note { tag(note) }
            if let statistics { LineStatisticsLabel(statistics: statistics, selected: selected) }
            if let status { StatusBadge(status, selected: selected) }
        }
        .lineLimit(1)
        .frame(height: theme.fileRowHeight)
        .contentShape(Rectangle())
        .onHover { if !quickActions.isEmpty || hovering { hovering = $0 } }
        .accessibilityElement(children: .contain)
        .help(directory.isEmpty ? name : directory + "/" + name)
    }

    private var invertSelection: Bool { selected && !theme.usesSoftSelection }
    private var secondary: Color { invertSelection ? DesignColor.selectedSecondary : .secondary }

    private func tag(_ title: String) -> some View {
        Text(title)
            .font(DesignType.secondary)
            .foregroundStyle(secondary)
            .padding(.horizontal, DesignMetrics.tight)
            .background(invertSelection ? DesignColor.selectedBadge : (theme.isNative ? DesignColor.neutralPill : theme.surface3),
                        in: .rect(cornerRadius: DesignMetrics.smallRadius))
            .fixedSize()
    }
}
