import SwiftUI

struct SvnDockFileNavigationActions {
    let previous: () -> Void
    let next: () -> Void
    let canPrevious: Bool
    let canNext: Bool
}

private struct SvnDockFileNavigationKey: FocusedValueKey {
    typealias Value = SvnDockFileNavigationActions
}

extension FocusedValues {
    var svnDockFileNavigation: SvnDockFileNavigationActions? {
        get { self[SvnDockFileNavigationKey.self] }
        set { self[SvnDockFileNavigationKey.self] = newValue }
    }
}
