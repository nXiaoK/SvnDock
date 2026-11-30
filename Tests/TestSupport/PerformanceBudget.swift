import Foundation

public enum PerformanceBudget {
    public static let isIsolated = ProcessInfo.processInfo.environment["SVNDOCK_TEST_PERFORMANCE"] == "1"

    public static var usesOptimizedBuild: Bool {
        #if DEBUG || !arch(arm64)
        false
        #else
        isIsolated
        #endif
    }
}
