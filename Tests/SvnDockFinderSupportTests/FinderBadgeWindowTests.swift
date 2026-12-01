import AppKit
@testable import SvnDockFinderSupport
import SvnDockShared
import SwiftUI
import Testing
import TestSupport

@MainActor
struct FinderBadgeWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesSixFinderBadges(_ dark: Bool) async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.conflicts)
        let root = fixture.workingCopy.standardizedFileURL
        let registration = RegisteredWorkingCopy(id: UUID(), path: root.path, name: "Finder 角标", order: 0)
        let examples: [(String, BadgeStatus?)] = [
            ("fixture-clean.txt", nil), ("src/Invoice.java", .modified), ("fixture-added.txt", .added),
            ("fixture-deleted.txt", .deleted), ("conflict-example.txt", .conflict), ("fixture-unversioned.txt", .unversioned)
        ]
        let snapshot = BadgeSnapshot(workingCopyID: registration.id, root: root.path, generatedAt: .now,
                                     items: examples.compactMap { name, status in status.map { BadgeItem(name, $0) } }, opaque: [])
        let index = FinderIndex(copies: [(registration, snapshot)])
        let badges = try examples.map { name, _ in try #require(index.lookup(root.appendingPathComponent(name).path)?.badge) }
        #expect(badges == FinderBadge.allCases)
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        let images = try badges.map { try #require(FinderBadgeImages.image(for: $0, appearance: appearance)) }
        for (badge, image) in zip(badges, images) {
            #expect(image.accessibilityDescription == badge.label)
            #expect(!image.isTemplate)
            let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
            #expect(bitmaps.map(\.pixelsWide) == [16, 32])
            #expect(bitmaps.map(\.pixelsHigh) == [16, 32])
            let bitmap = try #require(bitmaps.last)
            #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
            let luminance = FinderBadgeImages.luminance(badge.fill(dark: dark, highContrast: false))
            #expect(max((luminance + 0.05) / 0.05, 1.05 / (luminance + 0.05)) >= 4.5)
            let solidPixels = (0..<bitmap.pixelsWide).flatMap { x in (0..<bitmap.pixelsHigh).compactMap { y in
                bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
            } }.filter { $0.alphaComponent > 0.95 }
            #expect(solidPixels.count > 100)
            let levels = solidPixels.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 }
            #expect((levels.max() ?? 0) - (levels.min() ?? 1) > 0.28)
        }

        let content = HStack(spacing: 0) {
            ForEach(badges.indices, id: \.self) { index in
                VStack(spacing: 12) {
                    Image(nsImage: images[index]).resizable().interpolation(.none)
                        .frame(width: 32, height: 32).accessibilityHidden(true)
                    Text(badges[index].label).font(.system(size: 13)).fixedSize()
                }
                .frame(width: 84)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(registration.name)
        let size = NSSize(width: 544, height: 126)
        let window = WindowSnapshot(content, appearance: dark ? .dark : .light, size: size)
        defer { window.close() }
        let file = try await window.save("finder-badges", milestone: "M5")
        let png = try #require(NSBitmapImageRep(data: try Data(contentsOf: file)))
        let scale = window.window.backingScaleFactor
        #expect(png.pixelsWide == Int(window.window.frame.width * scale))
        #expect(png.pixelsHigh == Int(window.window.frame.height * scale))
        #expect(6 * 84 + 2 * 16 <= size.width)
    }
}
