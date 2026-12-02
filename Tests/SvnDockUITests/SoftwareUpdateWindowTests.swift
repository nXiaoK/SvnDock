import AppKit
@testable import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct SoftwareUpdateWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAvailableSoftwareUpdate(_ dark: Bool) async throws {
        let session = SoftwareReleaseFixture.available.session()
        defer { session.invalidateAndCancel() }
        let service = SoftwareUpdateService(currentVersion: "1.0.9", architecture: "arm64",
                                            macOSVersion: .init(majorVersion: 14, minorVersion: 0, patchVersion: 0),
                                            session: session)
        let model = SoftwareUpdateModel(service: service)
        await model.check()
        guard case .finished(.available(let update)) = model.phase else {
            Issue.record("Expected the verified software update to be available.")
            return
        }
        #expect(update.version == SoftwareReleaseFixture.version)
        #expect(update.archiveName == SoftwareReleaseFixture.archiveName)
        let window = WindowSnapshot(SoftwareUpdateView(model: model), appearance: dark ? .dark : .light,
                                    size: CGSize(width: DesignMetrics.contentMaximum, height: 200))
        defer { window.close() }
        let path = try await window.save("software-update-available", milestone: "M6b")
        let bitmap = try #require(NSBitmapImageRep(data: try Data(contentsOf: path)))
        #expect(bitmap.pixelsWide == Int(window.window.frame.width * window.window.backingScaleFactor))
        #expect(bitmap.pixelsHigh == Int(window.window.frame.height * window.window.backingScaleFactor))
    }
}
