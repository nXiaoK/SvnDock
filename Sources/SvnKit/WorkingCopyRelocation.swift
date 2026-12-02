import Foundation

extension WorkingCopyEngine {
    public func relocate(to address: URL, expecting currentAddress: URL? = nil) async throws {
        let destination = try SVNCheckout.repositoryURL(from: address.absoluteString)
        try await withWrite { info in
            try await self.relocateWithinLease(to: destination, expecting: currentAddress, info: info)
        }
    }

    private func relocateWithinLease(to address: URL, expecting currentAddress: URL?, info: SVNInfo) async throws {
        guard let currentRoot = info.repositoryRootURL, let checkout = info.url, let uuid = info.repositoryUUID,
              currentAddress.map({ Self.sameRepositoryURL($0, checkout) }) != false else {
            throw SvnError(kind: .changedOnDisk)
        }
        let source = try SVNCheckout.repositoryURL(from: currentRoot.absoluteString)
        let path = try Self.repositoryPath(checkout, in: source)
        let revision = info.revision.flatMap { $0 >= 0 ? RevisionSpec.number($0) : nil } ?? .head
        let credentials = await client.session.credential(for: address)
        let target = try await client.repositoryInfo(at: address, revision: revision, directory: copy.localPath,
                                                     credentials: credentials)
        guard target.repositoryUUID == uuid, let reportedRoot = target.repositoryRootURL else {
            throw SvnError(kind: .relocationRepositoryMismatch)
        }
        let destination = try SVNCheckout.repositoryURL(from: reportedRoot.absoluteString)
        guard target.kind == .directory, let resolved = target.url else { throw SvnError(kind: .relocationPathMismatch) }
        let targetPath = try Self.repositoryPath(resolved, in: destination)
        guard targetPath == .root || targetPath == path else { throw SvnError(kind: .relocationPathMismatch) }
        if Self.sameRepositoryURL(source, destination), source.user == destination.user { return }
        let relocatedCheckout = try RepositoryTarget(repositoryRoot: destination, path: path, revision: revision).url
        let latest = try await validateRoot()
        guard latest.revision == info.revision, latest.repositoryRootURL == currentRoot else {
            throw SvnError(kind: .changedOnDisk)
        }
        try Task.checkCancellation()

        let result: Result<Void, SvnError>
        do {
            try await client.relocate(from: source, to: destination, in: copy)
            result = .success(())
        } catch {
            result = .failure(error)
        }

        // A cancelled or timed-out child may have already updated the local metadata.
        // Confirm it without inheriting cancellation while the write lease is held.
        let confirmation = Task { try await confirmRelocation(from: source, to: destination, checkout: relocatedCheckout) }
        let applied: Bool
        do {
            applied = try await confirmation.value
        } catch {
            try result.get()
            throw error
        }
        if applied { return }
        try result.get()
        throw SvnError(kind: .changedOnDisk)
    }
}
