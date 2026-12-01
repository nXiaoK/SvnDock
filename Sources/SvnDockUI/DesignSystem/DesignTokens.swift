import AppKit
import SvnDockFeatures
import SwiftUI

extension EnvironmentValues {
    @Entry var svndockIncreasedContrast: Bool? = nil
}

@propertyWrapper
struct UsesIncreasedContrast: DynamicProperty {
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.svndockIncreasedContrast) private var override

    var wrappedValue: Bool { override ?? (systemContrast == .increased) }
}

enum DesignMetrics {
    static let tight: CGFloat = 4
    static let small: CGFloat = 8
    static let normal: CGFloat = 12
    static let medium: CGFloat = 16
    static let large: CGFloat = 24

    static let windowIdeal = CGSize(width: 1440, height: 900)
    static let windowMinimum = CGSize(width: 1080, height: 680)
    static let sidebarMinimum: CGFloat = 200
    static let sidebarIdeal: CGFloat = 220
    static let sidebarMaximum: CGFloat = 300
    static let contentMinimum: CGFloat = 300
    static let contentIdeal: CGFloat = 348
    static let contentMaximum: CGFloat = 520
    static let detailMinimum: CGFloat = 480

    static let fileRowHeight: CGFloat = 26
    static let sidebarRowHeight: CGFloat = 42
    static let historyRowHeight: CGFloat = 44
    static let historyAvatarSize: CGFloat = 22
    static let historyTextSpacing: CGFloat = 2
    static let historyFilterWidth: CGFloat = 260
    static let historyMessageMaximum: CGFloat = 115
    static let revisionFilterWidth: CGFloat = 126
    static let blameLineNumberWidth: CGFloat = 26
    static let blameRevisionWidth: CGFloat = 48
    static let blameAuthorWidth: CGFloat = 48
    static let blameDateWidth: CGFloat = 102
    static let sectionHeight: CGFloat = 28
    static let toolbarHeight: CGFloat = 34
    static let fileHeaderHeight: CGFloat = 40
    static let footerHeight: CGFloat = 22
    static let codeLineHeight: CGFloat = 20
    static let comparePaneHeaderHeight: CGFloat = 24
    static let compareNumberWidth: CGFloat = 45
    static let compareSignWidth: CGFloat = 14
    static let compareRulerWidth: CGFloat = 12
    static let mergeGutterWidth: CGFloat = 30
    static let mergeFooterHeight: CGFloat = 50
    static let paneSeparator: CGFloat = 1
    static let rulerMinimumMark: CGFloat = 3
    static let hatchStep: CGFloat = 8
    static let hatchStroke: CGFloat = 2
    static let codeRightPadding: CGFloat = 24
    static let maximumWrapIndent: CGFloat = 160
    static let binaryPreviewMaximum: CGFloat = 220
    static let synchronousGridRows = 64
    static let overviewCardHeight: CGFloat = 80
    static let overviewIconSize: CGFloat = 34
    static let updatePathsMaximumHeight: CGFloat = 246
    static let activityPanelWidth: CGFloat = 460
    static let activityListHeight: CGFloat = 300
    static let activityUnreadSize: CGFloat = 6
    static let menuBarPanelWidth: CGFloat = 370
    static let menuBarRowHeight: CGFloat = 32
    static let menuBarCountWidth: CGFloat = 48
    static let settingsSize = CGSize(width: 560, height: 400)
    static let badgeSize: CGFloat = 16
    static let checkSize: CGFloat = 14
    static let iconSize: CGFloat = 15
    static let sidebarIconSize: CGFloat = 18
    static let emptyIconSize: CGFloat = 28
    static let welcomeIconSize: CGFloat = 40

    static let smallRadius: CGFloat = 4
    static let controlRadius: CGFloat = 8
    static let cardRadius: CGFloat = 12
    static let pillHeight: CGFloat = 16
    static let chipHeight: CGFloat = 20
    static let pillInset: CGFloat = 6
    static let groupSpacing: CGFloat = 2
    static let minimumDirectoryWidth: CGFloat = 24
    static let messageHeight: CGFloat = 76
    static let composerEditorMinimum: CGFloat = 56
    static let composerEditorMaximum: CGFloat = 280
    static let composerGrabberWidth: CGFloat = 24
    static let composerGrabberHeight: CGFloat = 3
    static let composerMinimumHeight: CGFloat = 120
    static let emptyExampleHeight: CGFloat = 150
    static let searchWidth: CGFloat = 190
}

enum DesignType {
    static let secondarySize: CGFloat = 11
    static let body = Font.system(size: 13)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let secondary = Font.system(size: secondarySize)
    static let secondaryHeading = Font.system(size: 11, weight: .semibold)
    static let toolbar = Font.system(size: 12)
    static let windowTitle = Font.system(size: 15, weight: .semibold)
    static let detailTitle = Font.system(size: 22, weight: .semibold)
    static let overviewCount = Font.system(size: 22, weight: .semibold).monospacedDigit()
    static let paneTitle = Font.system(size: 13, weight: .semibold)
    static let revision = Font.system(size: 17, weight: .semibold, design: .monospaced)
    static let monospacedSecondary = Font.system(size: 11, design: .monospaced)
    static let badge = Font.system(size: 10, weight: .bold, design: .monospaced)
    static let code = Font.system(size: 12, design: .monospaced)
    @MainActor static let appKitSecondary = NSFont.systemFont(ofSize: secondarySize)
    @MainActor static let appKitSecondaryHeading = NSFont.systemFont(ofSize: secondarySize, weight: .semibold)
    @MainActor static let appKitBody = NSFont.systemFont(ofSize: 13)
    @MainActor static let appKitNumbers = NSFont.monospacedDigitSystemFont(ofSize: secondarySize, weight: .regular)

    static func appKitCode(_ size: Int, family: ComparisonOptions.CodeFont = .system) -> NSFont {
        let name: String? = switch family {
        case .system: nil
        case .menlo: "Menlo-Regular"
        case .monaco: "Monaco"
        }
        return name.flatMap { NSFont(name: $0, size: CGFloat(size)) }
            ?? NSFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    static func codeHeight(_ size: Int) -> CGFloat { (CGFloat(size) * 1.65).rounded() }
}

enum DesignColor {
    static let window = Color(nsColor: .windowBackgroundColor)
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let paneChrome = Color(nsColor: .controlBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let neutralPill = Color(nsColor: .quaternaryLabelColor)
    static let sidebarSelection = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
    static let selectedLabel = Color(nsColor: .alternateSelectedControlTextColor)
    static let selectedSecondary = selectedLabel.opacity(0.85)
    static let selectedBadge = selectedLabel.opacity(0.24)
    static let incomingFill = Color.accentColor.opacity(0.12)
    static let panelShadow = Color.black.opacity(0.18)

    static func blameFill(recency: Double) -> Color {
        Color.accentColor.opacity(0.04 + 0.14 * max(0, min(1, recency)))
    }

    struct Palette: Equatable {
        let foreground: Color
        let background: Color
    }

    static func badge(_ kind: StatusBadge.Kind, dark: Bool, increased: Bool) -> Palette {
        switch kind {
        case .modified:
            tint(dark ? (increased ? 0xFFD083 : 0xF5B544) : (increased ? 0x743C00 : 0xA35700),
                 0xF59E0B, 0.22)
        case .added:
            tint(dark ? (increased ? 0x8FE5AA : 0x57D283) : (increased ? 0x11552A : 0x17783A),
                 0x22C55E, dark ? 0.22 : 0.20)
        case .deleted, .missing:
            tint(dark ? (increased ? 0xFFADA8 : 0xFF8078) : (increased ? 0x8B1820 : 0xB4232A),
                 0xEF4444, dark ? 0.22 : 0.16)
        case .replaced:
            tint(dark ? (increased ? 0xCFC0FF : 0xB39CFF) : (increased ? 0x4D22AA : 0x6B3FD4),
                 0x8B5CF6, dark ? 0.24 : 0.16)
        case .unversioned, .ignored:
            tint(dark ? (increased ? 0xD0D4DB : 0xA7ADB8) : (increased ? 0x414750 : 0x5B616B),
                 dark ? 0x9CA3AF : 0x6B7280, dark ? 0.20 : 0.16)
        case .conflict:
            Palette(foreground: .white, background: rgb(dark ? (increased ? 0xBB3025 : 0xD33F32)
                                                              : (increased ? 0xB5261B : 0xD92D20)))
        }
    }

    enum ComparisonSurface {
        case added, addedInline, deleted, deletedInline, automatic, conflict, resolved, folded, alignment
    }

    static func comparison(_ role: ComparisonSurface, dark: Bool, increased: Bool) -> Color {
        switch role {
        case .added: dark ? rgb(0x2EA043, opacity: increased ? 0.24 : 0.16) : rgb(increased ? 0xD9F0E0 : 0xE8F6EC)
        case .addedInline: dark ? rgb(0x2EA043, opacity: increased ? 0.48 : 0.44) : rgb(increased ? 0xA2D8B1 : 0xB3E2BF)
        case .deleted: dark ? rgb(0xF85149, opacity: increased ? 0.22 : 0.14) : rgb(increased ? 0xF8DCDC : 0xFDEDED)
        case .deletedInline: dark ? rgb(0xF85149, opacity: increased ? 0.46 : 0.42) : rgb(increased ? 0xEEACAD : 0xF5BDBE)
        case .automatic: dark ? rgb(0x2B8CFF, opacity: increased ? 0.21 : 0.13) : rgb(increased ? 0xDAE8FF : 0xEAF2FF)
        case .conflict: dark ? rgb(0xF59E0B, opacity: increased ? 0.22 : 0.14) : rgb(increased ? 0xFFE7C8 : 0xFFF2E2)
        case .resolved: dark ? rgb(0x2EA043, opacity: increased ? 0.21 : 0.13) : rgb(increased ? 0xD9F0E0 : 0xEAF7EE)
        case .folded: dark ? rgb(increased ? 0x333339 : 0x28282C) : rgb(increased ? 0xE5E7EB : 0xF3F4F6)
        case .alignment: dark ? .white.opacity(increased ? 0.08 : 0.045) : .black.opacity(increased ? 0.08 : 0.04)
        }
    }

    private static func tint(_ foreground: UInt32, _ background: UInt32, _ opacity: Double) -> Palette {
        Palette(foreground: rgb(foreground), background: rgb(background, opacity: opacity))
    }

    private static func rgb(_ hex: UInt32, opacity: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

enum DesignFormat {
    static func count(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "zh_CN")))
    }

    static func revision(_ value: Int) -> String { "r" + String(value) }

    static func historyDate(_ value: Date) -> String {
        value.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute()
            .locale(Locale(identifier: "zh_CN")))
    }
}
