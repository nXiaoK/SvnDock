import AppKit
import SvnDockFeatures
import SwiftUI

/// Surface, accent, border, geometry, and component style tokens for the selected interface theme.
/// Status and comparison semantic colors stay in `DesignColor`.
struct DesignTheme: Equatable, Sendable {
    enum Swatch: Equatable, Sendable {
        case window, text, control, accent, separator
        case pair(light: UInt32, dark: UInt32)
        case alphaPair(light: UInt32, lightAlpha: CGFloat, dark: UInt32, darkAlpha: CGFloat)

        var ns: NSColor {
            switch self {
            case .window: .windowBackgroundColor
            case .text: .textBackgroundColor
            case .control: .controlBackgroundColor
            case .accent: .controlAccentColor
            case .separator: .separatorColor
            case let .pair(light, dark):
                NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    return Self.rgb(isDark ? dark : light, alpha: 1)
                }
            case let .alphaPair(light, lightAlpha, dark, darkAlpha):
                NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    return Self.rgb(isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
                }
            }
        }

        private static func rgb(_ hex: UInt32, alpha: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
    }

    let kind: InterfaceTheme
    let windowSwatch: Swatch
    let canvasSwatch: Swatch
    let chromeSwatch: Swatch
    let surface3Swatch: Swatch
    let surface4Swatch: Swatch
    let lineSwatch: Swatch
    let lineStrongSwatch: Swatch
    let accentSwatch: Swatch
    let onAccentSwatch: Swatch
    let highlightSwatch: Swatch
    let selectionSwatch: Swatch

    let cardRadius: CGFloat
    let controlRadius: CGFloat
    let rowRadius: CGFloat
    let fileRowHeight: CGFloat

    var isNative: Bool { kind == .native }
    var usesSoftSelection: Bool { !isNative }
    var usesOutlinedBadges: Bool { kind == .vercel }
    var usesSquarePills: Bool { kind == .vercel }
    var usesCircularAvatar: Bool { kind == .vercel }
    var usesMonoEyebrow: Bool { kind == .vercel }
    var usesUnderlineTabs: Bool { kind == .vercel }
    var usesCapsuleTabs: Bool { kind == .raycast }
    var usesTimelineActivity: Bool { kind == .vercel }
    var showsSelectionBar: Bool { kind == .linear }
    var showsRowHairline: Bool { kind == .vercel }
    var showsKeycaps: Bool { kind == .raycast }

    var window: Color { Color(nsColor: windowSwatch.ns) }
    var canvas: Color { Color(nsColor: canvasSwatch.ns) }
    var paneChrome: Color { Color(nsColor: chromeSwatch.ns) }
    var surface2: Color { paneChrome }
    var surface3: Color { Color(nsColor: surface3Swatch.ns) }
    var surface4: Color { Color(nsColor: surface4Swatch.ns) }
    var line: Color { isNative ? DesignColor.separator : Color(nsColor: lineSwatch.ns) }
    var lineStrong: Color { isNative ? DesignColor.separator : Color(nsColor: lineStrongSwatch.ns) }
    var accent: Color { isNative ? .accentColor : Color(nsColor: accentSwatch.ns) }
    var onAccent: Color { isNative ? .white : Color(nsColor: onAccentSwatch.ns) }
    var highlight: Color { isNative ? .accentColor : Color(nsColor: highlightSwatch.ns) }
    var selection: Color { isNative ? DesignColor.sidebarSelection : Color(nsColor: selectionSwatch.ns) }
    var incomingFill: Color { (kind == .linear || isNative ? accent : highlight).opacity(0.14) }
    var linkColor: Color { isNative ? Color(nsColor: .linkColor) : highlight }

    var eyebrowFont: Font {
        usesMonoEyebrow
            ? Font.system(size: 10.5, weight: .medium, design: .monospaced)
            : DesignType.secondaryHeading
    }

    func blameFill(recency: Double) -> Color {
        let base = isNative || kind == .linear ? accent : highlight
        return base.opacity(0.04 + 0.14 * max(0, min(1, recency)))
    }

    static let native = DesignTheme(
        kind: .native,
        windowSwatch: .window,
        canvasSwatch: .text,
        chromeSwatch: .control,
        surface3Swatch: .control,
        surface4Swatch: .control,
        lineSwatch: .separator,
        lineStrongSwatch: .separator,
        accentSwatch: .accent,
        onAccentSwatch: .pair(light: 0xFFFFFF, dark: 0xFFFFFF),
        highlightSwatch: .accent,
        selectionSwatch: .accent,
        cardRadius: DesignMetrics.cardRadius,
        controlRadius: DesignMetrics.controlRadius,
        rowRadius: 6,
        fileRowHeight: DesignMetrics.fileRowHeight
    )

    static let linear = DesignTheme(
        kind: .linear,
        windowSwatch: .pair(light: 0xF4F5F8, dark: 0x08090A),
        canvasSwatch: .pair(light: 0xFFFFFF, dark: 0x0F1011),
        chromeSwatch: .pair(light: 0xF9F9FB, dark: 0x141516),
        surface3Swatch: .pair(light: 0xEFF0F3, dark: 0x1C1D1F),
        surface4Swatch: .pair(light: 0xE6E7EB, dark: 0x232427),
        lineSwatch: .pair(light: 0xE4E5E9, dark: 0x23252A),
        lineStrongSwatch: .pair(light: 0xD0D2D8, dark: 0x34343A),
        accentSwatch: .pair(light: 0x5E6AD2, dark: 0x5E6AD2),
        onAccentSwatch: .pair(light: 0xFFFFFF, dark: 0xFFFFFF),
        highlightSwatch: .pair(light: 0x5E6AD2, dark: 0x828FFF),
        selectionSwatch: .alphaPair(light: 0x5E6AD2, lightAlpha: 0.11, dark: 0x5E6AD2, darkAlpha: 0.18),
        cardRadius: 12,
        controlRadius: 6,
        rowRadius: 6,
        fileRowHeight: 28
    )

    static let raycast = DesignTheme(
        kind: .raycast,
        windowSwatch: .pair(light: 0xECECEE, dark: 0x07080A),
        canvasSwatch: .pair(light: 0xFAFAFA, dark: 0x0D0D0D),
        chromeSwatch: .pair(light: 0xF3F3F4, dark: 0x101111),
        surface3Swatch: .pair(light: 0xEBEBED, dark: 0x151617),
        surface4Swatch: .pair(light: 0xE2E2E5, dark: 0x1C1D1F),
        lineSwatch: .pair(light: 0xDEDEE1, dark: 0x242728),
        lineStrongSwatch: .alphaPair(light: 0x000000, lightAlpha: 0.16, dark: 0xFFFFFF, darkAlpha: 0.16),
        accentSwatch: .pair(light: 0x111214, dark: 0xFFFFFF),
        onAccentSwatch: .pair(light: 0xFFFFFF, dark: 0x000000),
        highlightSwatch: .pair(light: 0xE5484D, dark: 0xFF6363),
        selectionSwatch: .alphaPair(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.09),
        cardRadius: 10,
        controlRadius: 8,
        rowRadius: 8,
        fileRowHeight: 30
    )

    static let vercel = DesignTheme(
        kind: .vercel,
        windowSwatch: .pair(light: 0xFAFAFA, dark: 0x000000),
        canvasSwatch: .pair(light: 0xFFFFFF, dark: 0x0A0A0A),
        chromeSwatch: .pair(light: 0xFAFAFA, dark: 0x111111),
        surface3Swatch: .pair(light: 0xF2F2F2, dark: 0x1A1A1A),
        surface4Swatch: .pair(light: 0xEBEBEB, dark: 0x222222),
        lineSwatch: .pair(light: 0xEAEAEA, dark: 0x262626),
        lineStrongSwatch: .pair(light: 0xD4D4D4, dark: 0x333333),
        accentSwatch: .pair(light: 0x171717, dark: 0xEDEDED),
        onAccentSwatch: .pair(light: 0xFFFFFF, dark: 0x000000),
        highlightSwatch: .pair(light: 0x0070F3, dark: 0x3291FF),
        selectionSwatch: .pair(light: 0xF2F2F2, dark: 0x1A1A1A),
        cardRadius: 8,
        controlRadius: 6,
        rowRadius: 0,
        fileRowHeight: 28
    )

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

    func themedCard(elevated: Bool = true) -> some View {
        modifier(ThemedCardModifier(elevated: elevated))
    }
}

private struct DesignThemeModifier: ViewModifier {
    let theme: DesignTheme
    let appearance: InterfaceAppearance

    func body(content: Content) -> some View {
        content
            .environment(\.svndockTheme, theme)
            .tint(theme.isNative || theme.kind == .linear ? theme.accent : theme.highlight)
            .preferredColorScheme(appearance.colorScheme)
            .background { WindowBackground(color: theme.isNative ? nil : theme.windowSwatch.ns).frame(width: 0, height: 0) }
    }
}

private struct ThemedCardModifier: ViewModifier {
    @Environment(\.svndockTheme) private var theme
    let elevated: Bool

    func body(content: Content) -> some View {
        let fill = elevated ? (theme.kind == .linear ? theme.surface2 : theme.canvas) : theme.surface2
        content
            .background(fill, in: .rect(cornerRadius: theme.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: theme.cardRadius)
                    .strokeBorder(theme.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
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

/// Table rows that paint theme-aligned selection and dividers instead of harsh solid blocks.
class ThemedRowView: NSTableRowView {
    var theme = DesignTheme.native {
        didSet {
            guard theme != oldValue else { return }
            needsDisplay = true
            let style = interiorBackgroundStyle
            for column in 0..<numberOfColumns {
                (view(atColumn: column) as? NSTableCellView)?.backgroundStyle = style
            }
        }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        theme.usesSoftSelection ? .normal : super.interiorBackgroundStyle
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard theme.showsRowHairline else { return }
        theme.lineSwatch.ns.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard !theme.isNative else { return super.drawSelection(in: dirtyRect) }
        let radius = theme.rowRadius
        let insetX: CGFloat = radius > 0 ? 6 : 0
        let rect = bounds.insetBy(dx: insetX, dy: radius > 0 ? 1 : 0)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        theme.selectionSwatch.ns.setFill()
        path.fill()
        if theme.showsSelectionBar {
            theme.accentSwatch.ns.setFill()
            NSRect(x: rect.minX, y: rect.minY + 3, width: 2, height: max(0, rect.height - 6)).fill()
        }
        if theme.showsRowHairline {
            theme.lineSwatch.ns.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
    }
}

extension NSTableView {
    func applyDesignTheme(_ theme: DesignTheme) {
        let canvas = theme.canvasSwatch.ns
        if backgroundColor != canvas {
            backgroundColor = canvas
            enclosingScrollView?.backgroundColor = canvas
        }
        enumerateAvailableRowViews { row, _ in (row as? ThemedRowView)?.theme = theme }
    }
}

/// Sculpted keyboard shortcut keycap matching the Raycast / Linear / Vercel design language.
struct Keycap: View {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let keys: String
    var onAccent = false

    init(_ keys: String, onAccent: Bool = false) {
        self.keys = keys
        self.onAccent = onAccent
    }

    private var usesAccentChrome: Bool { onAccent && isEnabled }

    var body: some View {
        Text(keys)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(usesAccentChrome ? theme.onAccent.opacity(0.85) : .secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(background, in: .rect(cornerRadius: 4))
            .overlay {
                if !usesAccentChrome {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(theme.line, lineWidth: 1)
                }
            }
            .accessibilityHidden(true)
    }

    private var background: Color {
        if usesAccentChrome {
            return theme.kind == .linear ? .white.opacity(0.18) : Color.gray.opacity(0.24)
        }
        return theme.kind == .raycast ? theme.surface4 : theme.surface3
    }
}

/// A text-only link button tinted with the theme accent; the native theme keeps the system link color.
struct ThemedLinkButtonStyle: ButtonStyle {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? theme.linkColor : .secondary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

/// Primary action button aligned with each theme (Linear indigo, Raycast high-contrast white/black, Vercel solid ink).
struct ThemedPrimaryButtonStyle: ButtonStyle {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(isEnabled ? theme.onAccent : .secondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(isEnabled ? theme.accent : theme.surface3,
                        in: .rect(cornerRadius: theme.controlRadius))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .contentShape(.rect)
    }
}

/// Secondary bordered button aligned with each theme's surface and hairline border.
struct ThemedSecondaryButtonStyle: ButtonStyle {
    @Environment(\.svndockTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(isEnabled ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(theme.surface2, in: .rect(cornerRadius: theme.controlRadius))
            .overlay {
                RoundedRectangle(cornerRadius: theme.controlRadius)
                    .strokeBorder(theme.line, lineWidth: 1)
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == ThemedLinkButtonStyle {
    static var themedLink: ThemedLinkButtonStyle { .init() }
}

extension ButtonStyle where Self == ThemedPrimaryButtonStyle {
    static var themedPrimary: ThemedPrimaryButtonStyle { .init() }
}

extension ButtonStyle where Self == ThemedSecondaryButtonStyle {
    static var themedSecondary: ThemedSecondaryButtonStyle { .init() }
}
