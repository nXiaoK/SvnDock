import SwiftUI
import Testing
import TestSupport
@testable import SvnDockFeatures
@testable import SvnDockUI

@MainActor
struct SparseCheckoutWindowTests {
    @Test func capturesSparseChecklistInLinearAndVercelThemes() async throws {
        let items: [RepositoryChildItem] = [
            .init(name: "JGBAPPKpbxt XC", isDirectory: true, revision: 128),
            .init(name: "zzxs验收测试版本", isDirectory: true, revision: 142),
            .init(name: "jgb-admin-web", isDirectory: true, revision: 115),
            .init(name: "jgb-mobile-app", isDirectory: true, revision: 139),
            .init(name: "README.md", isDirectory: false, revision: 90),
        ]
        let selected: Set<String> = ["JGBAPPKpbxt XC", "zzxs验收测试版本"]
        let checkedOut: Set<String> = ["JGBAPPKpbxt XC", "jgb-admin-web"]

        for (theme, appearance) in [(InterfaceTheme.linear, WindowSnapshot.Appearance.dark),
                                    (InterfaceTheme.vercel, WindowSnapshot.Appearance.light)] {
            let view = VStack(alignment: .leading, spacing: DesignMetrics.medium) {
                Text(WorkspaceCopy.manageSparseChildrenTitle)
                    .font(DesignType.windowTitle)
                SparseChildChecklistView(items: items, selected: .constant(selected), checkedOut: checkedOut)
            }
            .padding(DesignMetrics.large)
            .frame(width: 520, height: 340)
            .environment(\.svndockTheme, DesignTheme.of(theme))
            let snapshot = WindowSnapshot(view, appearance: appearance, size: CGSize(width: 520, height: 340))
            defer { snapshot.close() }
            await snapshot.layout()
            try await snapshot.save("sparse-checklist-\(theme.rawValue)", milestone: "SparseCheckout")
        }
    }
}
