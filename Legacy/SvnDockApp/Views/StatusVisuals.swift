import SwiftUI

/// Shared native surfaces and controls, based on the light blue workspace design.
enum SvnDockTheme {
    static let accent = adaptive(0x2B66FF, dark: 0x8AAEFF)
    static let onAccent = adaptive(0xFFFFFF, dark: 0x152440)
    static let green = adaptive(0x087B2E, dark: 0x64D98B, contrastLight: 0x065B22, contrastDark: 0x8CF0A9)
    static let red = adaptive(0xC63333, dark: 0xFF827C, contrastLight: 0x9B1824, contrastDark: 0xFFB4AE)
    static let modified = adaptive(0x915700, dark: 0xF2B54A, contrastLight: 0x744200, contrastDark: 0xFFD280)
    static let replaced = adaptive(0x5856D6, dark: 0xA5A3FF, contrastLight: 0x3936AB, contrastDark: 0xCDCBFF)
    static let unversioned = adaptive(0x5F6673, dark: 0xB3BBCA, contrastLight: 0x374151, contrastDark: 0xE5E7EB)
    static let text = adaptive(0x202940, dark: 0xE8EDF8)
    static let secondaryText = adaptive(0x5F6C85, dark: 0xA4AFC4)
    static let border = adaptive(0xE4E9F3, dark: 0x353E52)
    static let surface = adaptive(0xFFFFFF, dark: 0x1D2330)
    static let subtleSurface = adaptive(0xF6F8FC, dark: 0x252D3E)
    static let sidebar = adaptive(0xEDF2FA, dark: 0x202838)
    static let selection = adaptive(0xE3ECFF, dark: 0x283F69)

    private static func adaptive(_ light: UInt32, dark: UInt32,
                                 contrastLight: UInt32? = nil, contrastDark: UInt32? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let darkMode = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = appearance.name == .accessibilityHighContrastAqua
                || appearance.name == .accessibilityHighContrastDarkAqua
                || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let value = highContrast ? (darkMode ? contrastDark ?? dark : contrastLight ?? light)
                : (darkMode ? dark : light)
            return NSColor(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

struct SvnDockButtonStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        SvnDockButtonBody(label: configuration.label, primary: primary, isPressed: configuration.isPressed)
    }
}

private struct SvnDockButtonBody<Label: View>: View {
    let label: Label
    let primary: Bool
    let isPressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minWidth: 34, minHeight: 34)
            .contentShape(.interaction, RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(primary ? SvnDockTheme.onAccent : SvnDockTheme.text)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(primary ? SvnDockTheme.accent : SvnDockTheme.surface)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .fill(SvnDockTheme.accent.opacity(isEnabled ? (isPressed ? 0.16 : isHovered ? 0.07 : 0) : 0))
                    .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(primary ? SvnDockTheme.accent.opacity(0.4)
                                  : isHovered && isEnabled ? SvnDockTheme.accent.opacity(0.4) : SvnDockTheme.border)
                    .allowsHitTesting(false)
            }
            .shadow(color: primary ? SvnDockTheme.accent.opacity(0.13) : .clear, radius: 4, y: 2)
            .opacity(!isEnabled ? 0.42 : isPressed ? 0.8 : 1)
            .onHover { isHovered = $0 }
    }
}

/// Keep bespoke label layouts, but make their complete bounds interactive.
struct SvnDockPlainButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        SvnDockPlainButtonBody(label: configuration.label, cornerRadius: cornerRadius,
                               isPressed: configuration.isPressed)
    }
}

private struct SvnDockPlainButtonBody<Label: View>: View {
    let label: Label
    let cornerRadius: CGFloat
    let isPressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        label
            .contentShape(.interaction, Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(SvnDockTheme.accent.opacity(isEnabled ? (isPressed ? 0.14 : isHovered ? 0.07 : 0) : 0))
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func svnDockSurface(cornerRadius: CGFloat = 10) -> some View {
        background(SvnDockTheme.surface, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(SvnDockTheme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct SvnDockFileIcon: View {
    let entry: SvnDockStatusEntry
    var size: CGFloat = 42

    private var isImage: Bool {
        ["svg", "png", "jpg", "jpeg", "gif", "webp", "icns", "pdf"].contains(
            (entry.relativePath as NSString).pathExtension.lowercased()
        )
    }

    private var tint: Color {
        entry.nodeKind == .directory ? SvnDockTheme.accent : isImage ? .purple : SvnDockTheme.accent
    }

    var body: some View {
        Image(systemName: entry.nodeKind == .directory ? "folder.fill" : isImage ? "photo" : "doc.text")
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.065), in: RoundedRectangle(cornerRadius: size * 0.24))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.24)
                    .strokeBorder(tint.opacity(0.05))
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

struct SvnDockFolderIcon: View {
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(SvnDockTheme.accent)
            .accessibilityHidden(true)
    }
}

struct SvnDockStatusPill: View {
    let status: SvnDockStatusKind

    var body: some View {
        Text(status.displayName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(status.tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(status.tint.opacity(0.10), in: Capsule())
            .fixedSize()
    }
}

extension SvnDockStatusKind {
    var letter: String {
        switch self {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .missing: "!"
        case .replaced: "R"
        case .conflicted: "C"
        case .obstructed: "~"
        case .unversioned: "?"
        case .ignored: "I"
        case .external: "X"
        case .clean: "✓"
        }
    }

    var tint: Color {
        switch self {
        case .modified: SvnDockTheme.modified
        case .added: SvnDockTheme.green
        case .deleted, .missing: SvnDockTheme.red
        case .replaced: SvnDockTheme.replaced
        case .conflicted, .obstructed: SvnDockTheme.red
        case .unversioned: SvnDockTheme.unversioned
        case .ignored, .external: SvnDockTheme.unversioned
        case .clean: SvnDockTheme.green
        }
    }
}

struct SvnDockStatusBadge: View {
    let status: SvnDockStatusKind

    var body: some View {
        Text(verbatim: status.letter)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(status.tint)
            .frame(width: 20, height: 20)
            .background(status.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
            .help(status.displayName)
            .accessibilityLabel(status.displayName)
    }
}

struct SvnDockSegmentedControl<Value: Hashable>: View {
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                Button { selection = value } label: {
                    Text(title(value))
                        .font(.system(size: 11, weight: selection == value ? .semibold : .regular))
                        .foregroundStyle(selection == value ? SvnDockTheme.accent : SvnDockTheme.secondaryText)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(selection == value ? SvnDockTheme.accent.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(SvnDockPlainButtonStyle(cornerRadius: 6))
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(SvnDockTheme.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
    }
}

struct SvnDockToolbarIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(SvnDockPlainButtonStyle(cornerRadius: 6))
        .help(title)
        .accessibilityLabel(title)
    }
}

struct SvnDockBanner<Actions: View>: View {
    let message: String
    var symbol = "exclamationmark.triangle"
    var tint: Color = SvnDockTheme.modified
    let dismiss: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            Label(message, systemImage: symbol).lineLimit(1).help(message)
            Spacer(minLength: 0)
            actions().buttonStyle(.borderless)
            SvnDockToolbarIconButton(title: "收起提示", symbol: "xmark", action: dismiss)
        }
        .font(.system(size: 11))
        .foregroundStyle(tint)
        .padding(.leading, 10)
        .frame(height: 32)
        .background(tint.opacity(0.06))
    }
}

struct SvnDockEmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(SvnDockTheme.accent.opacity(0.75))
                .frame(width: 82, height: 82)
                .background(SvnDockTheme.selection.opacity(0.6), in: RoundedRectangle(cornerRadius: 24))
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(SvnDockTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .foregroundStyle(SvnDockTheme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
