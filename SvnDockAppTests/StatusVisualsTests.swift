import AppKit
import XCTest
@testable import SvnDockApp

final class StatusVisualsTests: XCTestCase {
    @MainActor
    func testStatusTextContrastAcrossAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                for status in SvnDockStatusKind.allCases {
                    let color = NSColor(status.tint).usingColorSpace(.deviceRGB)!
                    let surface = NSColor(SvnDockTheme.surface).usingColorSpace(.deviceRGB)!
                    let foreground = [color.redComponent, color.greenComponent, color.blueComponent]
                    let background = zip(foreground, [surface.redComponent, surface.greenComponent, surface.blueComponent])
                        .map { $0 * 0.1 + $1 * 0.9 }
                    func luminance(_ components: [CGFloat]) -> CGFloat {
                        let linear = components.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
                        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
                    }
                    let a = luminance(foreground), b = luminance(background)
                    XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5,
                                                "\(status) in \(name.rawValue)")
                }
            }
        }
    }
}
