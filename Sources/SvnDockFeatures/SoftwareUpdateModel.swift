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

    public private(set) var phase: Phase = .idle
    public let service: SoftwareUpdateService

    public init(service: SoftwareUpdateService = SoftwareUpdateService()) { self.service = service }

    public func check() async {
        guard phase != .checking else { return }
        phase = .checking
        do {
            let result = try await service.check()
            try Task.checkCancellation()
            phase = .finished(result)
        } catch {
            phase = Task.isCancelled ? .idle : .failed(error as? SoftwareUpdateError ?? .unavailable)
        }
    }
}
