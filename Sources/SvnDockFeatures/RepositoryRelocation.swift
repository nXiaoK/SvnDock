import Foundation
import SvnKit

public struct CopyRelocationRequest: Sendable {
    let address: URL

    public init?(repositoryAddress: String) {
        guard let address = try? SVNCheckout.repositoryURL(from: repositoryAddress) else { return nil }
        self.address = address
    }
}

protocol RepositoryRelocating: Sendable {
    func relocateRepository(to address: URL, expecting currentAddress: URL) async throws
}

extension EngineReader: RepositoryRelocating {
    func relocateRepository(to address: URL, expecting currentAddress: URL) async throws {
        try await workingCopyEngine().relocate(to: address, expecting: currentAddress)
    }
}

extension WorkingCopyModel {
    public var canRelocateRepository: Bool {
        isManaged && relocator != nil && info?.repositoryURL != nil && operation == nil
    }

    public func canRelocateRepository(to request: CopyRelocationRequest) -> Bool {
        canRelocateRepository && info?.repositoryURL != request.address && info?.repositoryRootURL != request.address
    }

    func relocateRepository(to request: CopyRelocationRequest) -> Task<Void, Never>? {
        guard canRelocateRepository(to: request), let relocator, let current = info?.repositoryURL else { return nil }
        return runLocal(.relocate, retryAuthentication: true, recoveryRepository: request.address) { [weak self] in
            try await relocator.relocateRepository(to: request.address, expecting: current)
            self?.didRelocateRepository()
        }
    }
}

extension AppModel {
    @discardableResult
    public func relocateCopy(_ id: UUID, to request: CopyRelocationRequest) -> Task<Void, Never>? {
        guard canManageCopies, let copy = workingCopies.first(where: { $0.id == id }),
              let task = copy.relocateRepository(to: request) else { return nil }
        select(id, refresh: false)
        activity.setPanelPresented(true)
        return task
    }
}
