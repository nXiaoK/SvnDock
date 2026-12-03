import Foundation
import Observation

@MainActor
@Observable
public final class SoftwareUpdateModel {
    public enum Phase: Equatable {
        case idle, checking
        case finished(SoftwareUpdateResult)
        case failed(SoftwareUpdateError)
    }

    public enum InstallPhase: Equatable {
        case idle
        case downloading
        case readyToRestart(StagedSoftwareUpdate)
        case restarting
        case failed(SoftwareUpdateError)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var installPhase: InstallPhase = .idle
    public let service: SoftwareUpdateService

    public init(service: SoftwareUpdateService = SoftwareUpdateService()) { self.service = service }

    public var availableUpdate: SoftwareUpdate? {
        guard case .finished(.available(let update)) = phase else { return nil }
        return update
    }

    public func check() async {
        guard phase != .checking else { return }
        if case .readyToRestart(let staged) = installPhase { service.cleanupStaged(staged) }
        installPhase = .idle
        phase = .checking
        do {
            let result = try await service.check()
            try Task.checkCancellation()
            phase = .finished(result)
        } catch {
            phase = Task.isCancelled ? .idle : .failed(error as? SoftwareUpdateError ?? .unavailable)
        }
    }

    public func checkAutomaticallyIfNeeded(enabled: Bool) async {
        guard enabled, phase == .idle else { return }
        await check()
    }

    public func install(_ update: SoftwareUpdate) async {
        guard installPhase != .downloading, installPhase != .restarting else { return }
        if case .readyToRestart(let staged) = installPhase { service.cleanupStaged(staged) }
        installPhase = .downloading
        do {
            let staged = try await service.stageInstall(update)
            try Task.checkCancellation()
            installPhase = .readyToRestart(staged)
        } catch {
            if Task.isCancelled {
                installPhase = .idle
            } else {
                installPhase = .failed(error as? SoftwareUpdateError ?? .unavailable)
            }
        }
    }

    public func restartToApply(terminationTimeout: Duration = .seconds(5), terminate: () -> Void) {
        guard case .readyToRestart(let staged) = installPhase else { return }
        do {
            try service.launchRestartAndInstall(staged)
            installPhase = .restarting
            terminate()
            Task { [weak self] in
                try? await Task.sleep(for: terminationTimeout)
                guard let self, self.installPhase == .restarting else { return }
                self.installPhase = .readyToRestart(staged)
            }
        } catch {
            installPhase = .failed(error as? SoftwareUpdateError ?? .installFailed)
        }
    }

    public func discardStaged() {
        if case .readyToRestart(let staged) = installPhase { service.cleanupStaged(staged) }
        installPhase = .idle
    }
}
