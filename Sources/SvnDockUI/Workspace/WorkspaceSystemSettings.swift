import AppKit
import FinderSync
import Observation
import ServiceManagement

enum LoginItemState { case off, on, requiresApproval, unavailable }
enum FinderExtensionState { case missing, disabled, enabled }

@MainActor
protocol LoginItemManaging {
    var status: LoginItemState { get }
    func setEnabled(_ enabled: Bool) throws
}

@MainActor
protocol FinderExtensionManaging {
    var status: FinderExtensionState { get }
    func openManagement()
}

@MainActor
@Observable
final class WorkspaceSystemSettings {
    private(set) var login: LoginItemState = .off
    private(set) var finder: FinderExtensionState = .missing
    private(set) var loginChangeFailed = false
    private let loginItems: (any LoginItemManaging)?
    private let finderService: (any FinderExtensionManaging)?

    init(loginItems: (any LoginItemManaging)? = nil, finder: (any FinderExtensionManaging)? = nil) {
        self.loginItems = loginItems
        finderService = finder
    }

    var requestsLogin: Bool { login == .on || login == .requiresApproval }
    var canSetLogin: Bool { loginItems != nil && login != .unavailable }

    func refresh() {
        login = loginItems?.status ?? .unavailable
        finder = finderService?.status ?? .missing
    }

    func setLoginEnabled(_ enabled: Bool) {
        guard canSetLogin, enabled != requestsLogin else { return }
        do {
            try loginItems?.setEnabled(enabled)
            loginChangeFailed = false
        } catch {
            loginChangeFailed = true
        }
        refresh()
    }

    func openFinderSettings() {
        if finder != .missing { finderService?.openManagement() }
    }
}

@MainActor
struct SystemLoginItems: LoginItemManaging {
    var status: LoginItemState {
        switch SMAppService.mainApp.status {
        case .notRegistered: .off
        case .enabled: .on
        case .requiresApproval: .requiresApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }
}

@MainActor
struct SystemFinderExtension: FinderExtensionManaging {
    var status: FinderExtensionState {
        guard FinderExtensionInstallation.isEmbedded else { return .missing }
        return FIFinderSyncController.isExtensionEnabled ? .enabled : .disabled
    }

    func openManagement() { FIFinderSyncController.showExtensionManagementInterface() }
}
