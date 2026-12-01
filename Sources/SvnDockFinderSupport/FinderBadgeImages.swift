import AppKit

extension FinderBadge {
    public var label: String {
        switch self {
        case .clean: "未修改"
        case .modified: "已修改"
        case .added: "已新增"
        case .deleted: "已删除或缺失"
        case .conflict: "冲突"
        case .unversioned: "未纳管"
        }
    }

    var symbol: String {
        switch self {
        case .clean: "checkmark.circle.fill"
        case .modified: "pencil.circle.fill"
        case .added: "plus.circle.fill"
        case .deleted: "minus.circle.fill"
        case .conflict: "exclamationmark.octagon.fill"
        case .unversioned: "questionmark.circle.fill"
        }
    }

    func fill(dark: Bool, highContrast: Bool) -> UInt32 {
        switch self {
        case .clean, .added:
            dark ? (highContrast ? 0x8EEDAF : 0x57D283) : (highContrast ? 0x085725 : 0x17783A)
        case .modified:
            dark ? (highContrast ? 0xFFD782 : 0xF5B544) : (highContrast ? 0x783900 : 0xA35700)
        case .deleted:
            dark ? (highContrast ? 0xFFA5A0 : 0xFF8078) : (highContrast ? 0x83171E : 0xB4232A)
        case .conflict:
            dark ? (highContrast ? 0xFF7E73 : 0xD33F32) : (highContrast ? 0x96221B : 0xD92D20)
        case .unversioned:
            dark ? (highContrast ? 0xC6CBD5 : 0xA7ADB8) : (highContrast ? 0x383E49 : 0x5B616B)
        }
    }
}

@MainActor
public enum FinderBadgeImages {
    public static let size = CGSize(width: 16, height: 16)

    public static func image(for badge: FinderBadge, appearance: NSAppearance) -> NSImage? {
        let match = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
        let dark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
        let highContrast = match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua
        let fill = badge.fill(dark: dark, highContrast: highContrast)
        let glyph: NSColor = luminance(fill) >= 0.179 ? .black : .white
        guard let symbol = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: badge.label)?
            .withSymbolConfiguration(.init(paletteColors: [glyph, color(fill)])),
              symbol.size.width > 0, symbol.size.height > 0 else { return nil }
        symbol.isTemplate = false
        let image = NSImage(size: size)
        image.accessibilityDescription = badge.label
        for scale in [1, 2] {
            guard let bitmap = bitmap(for: symbol, scale: scale) else { return nil }
            image.addRepresentation(bitmap)
        }
        image.isTemplate = false
        return image
    }

    static func luminance(_ rgb: UInt32) -> Double {
        let (r, g, b) = components(rgb)
        func linear(_ channel: CGFloat) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private static func components(_ rgb: UInt32) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat((rgb >> 16) & 255) / 255, CGFloat((rgb >> 8) & 255) / 255, CGFloat(rgb & 255) / 255)
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        let (r, g, b) = components(rgb)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    private static func bitmap(for symbol: NSImage, scale: Int) -> NSBitmapImageRep? {
        let width = Int(size.width) * scale
        let height = Int(size.height) * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let factor = min(size.width / symbol.size.width, size.height / symbol.size.height)
        let widthInPoints = symbol.size.width * factor
        let heightInPoints = symbol.size.height * factor
        let rect = CGRect(x: (size.width - widthInPoints) / 2, y: (size.height - heightInPoints) / 2,
                          width: widthInPoints, height: heightInPoints)
        symbol.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: false,
                    hints: [.interpolation: NSImageInterpolation.high])
        context.flushGraphics()
        return bitmap
    }
}
