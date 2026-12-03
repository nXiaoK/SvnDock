import AppKit
import SvnDockFeatures
import SwiftUI

/// Surface and accent colors for the selected interface theme. Status and comparison colors stay in `DesignColor`.
struct DesignTheme: Equatable, Sendable {
    enum Swatch: Equatable, Sendable {
        case window, text, control, accent
        case pair(light: UInt32, dark: UInt32)

        var ns: NSColor {
            switch self {
            case .window: .windowBackgroundColor
            case .text: .textBackgroundColor
            case .control: .controlBackgroundColor
            case .accent: .controlAccentColor
            case let .pair(light, dark):
                NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    return Self.rgb(isDark ? dark : light)
                }
            }
        }

        private static func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    let kind: InterfaceTheme
    let windowSwatch: Swatch
    let canvasSwatch: Swatch
    let chromeSwatch: Swatch
    let accentSwatch: Swatch

    var isNative: Bool { kind == .native }
    var window: Color { Color(nsColor: windowSwatch.ns) }
    var canvas: Color { Color(nsColor: canvasSwatch.ns) }
    var paneChrome: Color { Color(nsColor: chromeSwatch.ns) }
    var accent: Color { isNative ? .accentColor : Color(nsColor: accentSwatch.ns) }
    var incomingFill: Color { accent.opacity(0.12) }

    func blameFill(recency: Double) -> Color {
        accent.opacity(0.04 + 0.14 * max(0, min(1, recency)))
    }

    static let native = DesignTheme(kind: .native, windowSwatch: .window, canvasSwatch: .text,
                                    chromeSwatch: .control, accentSwatch: .accent)
    static let linear = DesignTheme(kind: .linear, windowSwatch: .pair(light: 0xF4F5F8, dark: 0x08090A),
                                    canvasSwatch: .pair(light: 0xFFFFFF, dark: 0x0F1011),
                                    chromeSwatch: .pair(light: 0xF7F8FA, dark: 0x16171A),
                                    accentSwatch: .pair(light: 0x5E6AD2, dark: 0x6C78E0))
    static let raycast = DesignTheme(kind: .raycast, windowSwatch: .pair(light: 0xECECEE, dark: 0x07080A),
                                     canvasSwatch: .pair(light: 0xFAFAFA, dark: 0x0D0D0D),
                                     chromeSwatch: .pair(light: 0xF1F1F2, dark: 0x151617),
                                     accentSwatch: .pair(light: 0xE5484D, dark: 0xFF6363))
    static let vercel = DesignTheme(kind: .vercel, windowSwatch: .pair(light: 0xFAFAFA, dark: 0x000000),
                                    canvasSwatch: .pair(light: 0xFFFFFF, dark: 0x0A0A0A),
                                    chromeSwatch: .pair(light: 0xFAFAFA, dark: 0x111111),
                                    accentSwatch: .pair(light: 0x0070F3, dark: 0x3291FF))

    static func of(_ kind: InterfaceTheme) -> DesignTheme {
        switch kind {
        case .native: .native
        case .linear: .linear
        case .raycast: .raycast
        case .vercel: .vercel
        }
    }
}

extension EnvironmentValues {
    @Entry var svndockTheme = DesignTheme.native
}

extension InterfaceAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension View {
    /// Applies the interface theme and appearance chosen in Settings to a window's content.
    func designTheme(_ preferences: WorkspacePreferences) -> some View {
        modifier(DesignThemeModifier(theme: .of(preferences.theme), appearance: preferences.appearance))
    }
}

private struct DesignThemeModifier: ViewModifier {
    let theme: DesignTheme
    let appearance: InterfaceAppearance

    func body(content: Content) -> some View {
        content
            .environment(\.svndockTheme, theme)
            .tint(theme.accent)
            .preferredColorScheme(appearance.colorScheme)
            .background { WindowBackground(color: theme.isNative ? nil : theme.windowSwatch.ns).frame(width: 0, height: 0) }
    }
}

/// Paints the window behind the toolbar and split view so a theme reaches the title bar.
private struct WindowBackground: NSViewRepresentable {
    let color: NSColor?

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.color = color
        probe.apply()
    }

    final class Probe: NSView {
        var color: NSColor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            window?.backgroundColor = color ?? .windowBackgroundColor
        }
    }
}

/// Table rows that paint selection with the theme accent instead of the system accent.
class ThemedRowView: NSTableRowView {
    var theme = DesignTheme.native {
        didSet { if theme != oldValue { needsDisplay = true } }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard !theme.isNative else { return super.drawSelection(in: dirtyRect) }
        theme.accentSwatch.ns.setFill()
        bounds.fill()
    }
}

extension NSTableView {
    func applyDesignTheme(_ theme: DesignTheme) {
        let canvas = theme.canvasSwatch.ns
        guard backgroundColor != canvas else { return }
        backgroundColor = canvas
        enclosingScrollView?.backgroundColor = canvas
        enumerateAvailableRowViews { row, _ in (row as? ThemedRowView)?.theme = theme }
    }
}

/// A text-only link button tinted with the theme accent; the native theme keeps the system link color.
struct ThemedLinkButtonStyle: ButtonStyle {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? (theme.isNative ? Color(nsColor: .linkColor) : theme.accent) : .secondary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == ThemedLinkButtonStyle {
    static var themedLink: ThemedLinkButtonStyle { .init() }
}
