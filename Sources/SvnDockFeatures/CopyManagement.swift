import Foundation
import SvnDockShared
import SvnKit

public enum SparseChildrenError: LocalizedError, Sendable {
    case workspaceNotReady
    case invalidRepositoryURL
    case unsupported

    public var errorDescription: String? {
        switch self {
        case .workspaceNotReady: "工作区未就绪"
        case .invalidRepositoryURL: "请输入有效的仓库地址"
        case .unsupported: "当前工作副本不支持子项目管理"
        }
    }
}

public struct RepositoryChildItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let revision: Int?
    public let author: String?
    public let date: Date?

    init(_ entry: SVNListEntry, parentPath: String? = nil) {
        name = entry.name
        path = if let parentPath, !parentPath.isEmpty { "\(parentPath)/\(entry.name)" } else { entry.name }
        isDirectory = entry.kind == .directory
        revision = entry.revision
        author = entry.author
        date = entry.date
    }

    public init(name: String, path: String? = nil, isDirectory: Bool,
                revision: Int? = nil, author: String? = nil, date: Date? = nil) {
        self.name = name
        self.path = path ?? name
        self.isDirectory = isDirectory
        self.revision = revision
        self.author = author
        self.date = date
    }
}

public struct CopyCheckoutRequest: Sendable {
    public enum Depth: String, CaseIterable, Sendable {
        case infinity, immediates, files, empty
    }

    let request: CheckoutRequest

    public init?(repositoryAddress: String, destinationPath: String?, defaultDirectory: URL? = nil,
                 revision: Int? = nil, depth: Depth = .infinity, selectedChildren: [String] = []) {
        guard let repository = try? SVNCheckout.repositoryURL(from: repositoryAddress),
              let svnDepth = SVNDepth(rawValue: depth.rawValue), revision.map({ $0 >= 0 }) != false,
              let children = try? SVNCheckout.validatedChildNames(selectedChildren) else { return nil }
        let destination: URL
        if let destinationPath {
            let path = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
            destination = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        } else if let defaultDirectory, let suggestion = Self.suggestedDestination(for: repository, in: defaultDirectory) {
            destination = suggestion
        } else {
            return nil
        }
        guard destination.path != "/" else { return nil }
        request = CheckoutRequest(repository: repository, destination: destination,
                                  revision: revision.map(RevisionSpec.number) ?? .head,
                                  depth: svnDepth, selectedChildren: children)
    }

    public static func suggestedDestination(for repositoryAddress: String, in directory: URL) -> URL? {
        guard let repository = try? SVNCheckout.repositoryURL(from: repositoryAddress) else { return nil }
        return suggestedDestination(for: repository, in: directory)
    }

    private static func suggestedDestination(for repository: URL, in directory: URL) -> URL? {
        guard directory.isFileURL, directory.path.hasPrefix("/"), !directory.path.contains("\0"),
              let name = URLComponents(url: repository, resolvingAgainstBaseURL: false)?.percentEncodedPath
                .split(separator: "/").last?.removingPercentEncoding,
              name != ".", name != "..", !name.contains("/"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return directory.standardizedFileURL.appendingPathComponent(name, isDirectory: true)
    }
}

public enum CopyManagementSheet: Identifiable, Hashable {
    case checkout, relocate(UUID), rename(UUID), stopManaging(UUID), sparseChildren(UUID)

    public var id: Self { self }
}

protocol WorkingCopyManaging: Sendable {
    func root(of directory: URL) async throws -> URL
    func checkout(_ request: CheckoutRequest, events: @escaping @Sendable (TransferEvent) -> Void) async throws -> URL
    func listChildren(at repository: URL, revision: RevisionSpec) async throws -> [SVNListEntry]
}

extension WorkingCopyManaging {
    func listChildren(at repository: URL, revision: RevisionSpec) async throws -> [SVNListEntry] { [] }
}

struct EngineWorkspace: WorkingCopyManaging {
    let session: SvnSession

    func root(of directory: URL) async throws -> URL {
        try await session.client().workingCopyRoot(at: directory)
    }

    func checkout(_ request: CheckoutRequest, events: @escaping @Sendable (TransferEvent) -> Void) async throws -> URL {
        let client = try await session.client()
        return try await WorkingCopyEngine.checkout(request, client: client, events: events)
    }

    func listChildren(at repository: URL, revision: RevisionSpec) async throws -> [SVNListEntry] {
        try await session.client().listChildren(at: repository, revision: revision)
    }
}

extension AppModel {
    public var canManageCopies: Bool { loadState == .ready && copyManager != nil }
    public var canCheckout: Bool { canManageCopies && checkoutWrite.progress == nil }

    public func listRepositoryChildren(at address: String, subpath: String? = nil,
                                       revision: Int? = nil) async throws -> [RepositoryChildItem] {
        guard let copyManager else { throw SparseChildrenError.workspaceNotReady }
        guard var repository = try? SVNCheckout.repositoryURL(from: address) else {
            throw SparseChildrenError.invalidRepositoryURL
        }
        let validatedSubpath: String?
        if let subpath, !subpath.isEmpty {
            validatedSubpath = try SVNCheckout.validatedChildNames([subpath]).first
            if let validatedSubpath {
                for segment in validatedSubpath.split(separator: "/") {
                    repository = repository.appendingPathComponent(String(segment), isDirectory: true)
                }
            }
        } else {
            validatedSubpath = nil
        }
        let spec: RevisionSpec = revision.map(RevisionSpec.number) ?? .head
        do {
            return try await copyManager.listChildren(at: repository, revision: spec)
                .map { RepositoryChildItem($0, parentPath: validatedSubpath) }
        } catch {
            if let issue = CopyIssue(error: error, action: .checkout,
                                     recoveryRepository: RepositoryDisplay.withoutUserInfo(repository)) {
                offerAuthentication(issue)
            }
            throw error
        }
    }

    public func presentManagementSheet(_ sheet: CopyManagementSheet) {
        guard canManageCopies else { return }
        switch sheet {
        case .checkout: guard canCheckout else { return }
        case .relocate(let id):
            guard workingCopies.contains(where: { $0.id == id && $0.canRelocateRepository }) else { return }
        case .rename(let id): guard workingCopies.contains(where: { $0.id == id }) else { return }
        case .stopManaging(let id): guard workingCopies.contains(where: { $0.id == id && $0.canStopManaging }) else { return }
        case .sparseChildren(let id):
            guard workingCopies.contains(where: { $0.id == id && $0.canManageSparseChildren }) else { return }
        }
        managementSheet = sheet
    }

    public func dismissManagementSheet() { managementSheet = nil }
    public func dismissWorkspaceIssue(_ issue: CopyIssue) {
        workspaceIssues.removeAll { $0.id == issue.id }
        workspaceRetries[issue.id] = nil
    }

    @discardableResult
    public func addExistingCopies(_ directories: [URL]) -> Task<Void, Never>? {
        guard canManageCopies, let copyManager, !directories.isEmpty else { return nil }
        return Task {
            var roots: [URL] = []
            for directory in directories {
                do {
                    roots.append(try await copyManager.root(of: directory))
                } catch let error as SvnError where [.notAWorkingCopy, .pathNotFound].contains(error.kind) {
                    insertWorkspaceIssue(.init(action: .registerCopy, reason: .registrationNotWorkingCopy,
                                               detail: directory.lastPathComponent))
                } catch {
                    addWorkspaceFailure(error, action: .registerCopy, retry: .addCopies([directory]))
                }
            }
            guard !roots.isEmpty else { return }
            var added: [WorkingCopyModel] = []
            await enqueueRegistryChange {
                do { added = try await self.register(roots.map { ($0, UUID()) }) }
                catch { self.addWorkspaceFailure(error, action: .registerCopy) }
            }.value
            await self.refreshNewCopies(added)
        }
    }

    @discardableResult
    public func checkout(_ checkout: CopyCheckoutRequest) -> Task<Void, Never>? {
        guard canCheckout, let copyManager else { return nil }
        let request = checkout.request
        let copyID = UUID()
        let scope = activity.scope(copyID: copyID, name: request.destination.lastPathComponent)
        activity.setPanelPresented(true)
        return checkoutWrite.start(.checkout) {
            guard let progress = self.checkoutWrite.progress else { return }
            await scope.recordWrite(progress, stop: self.checkoutWrite.stop) {
                let result: Result<URL, any Error> = await self.checkoutWrite.transfer(activity: scope) { events in
                    do { return .success(try await copyManager.checkout(request, events: events)) }
                    catch { return .failure(error) }
                }
                switch result {
                case .success(let root):
                    return await self.finishCheckout(root, id: copyID, activity: scope)
                case .failure(let error):
                    if error is CancellationError || (error as? SvnError)?.kind == .cancelled { return (.cancelled, nil) }
                    self.addWorkspaceFailure(error, action: .checkout, retry: .checkout(checkout))
                    return (.failed, nil)
                }
            }
        } didFinish: {}
    }

    private func finishCheckout(_ root: URL, id: UUID, activity scope: CopyActivity) async -> (ActivityResult, ActivityWriteDetail?) {
        checkoutWrite.setStage(.refreshingAfterWrite, activity: scope)
        var registered: [WorkingCopyModel]?
        await enqueueRegistryChange {
            do {
                registered = try await self.register([(root, id)])
                for issue in self.workspaceIssues where issue.action == .checkout { self.dismissWorkspaceIssue(issue) }
            } catch {
                self.addWorkspaceFailure(error, action: .registerCopy)
            }
        }.value
        guard let registered else { return (.failed, nil) }
        await refreshNewCopies(registered)
        return (.succeeded, nil)
    }

    @discardableResult
    public func renameCopy(_ id: UUID, to input: String) -> Task<Void, Never>? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("\0"), let copy = workingCopies.first(where: { $0.id == id }),
              copy.name != name else { return nil }
        return enqueueRegistryChange {
            guard self.workingCopies.contains(where: { $0.id == id }) else { return }
            do {
                let entries = self.registrationEntries().map { entry in
                    entry.id == id ? RegisteredWorkingCopy(id: id, path: entry.path, name: name, order: entry.order) : entry
                }
                try await self.registry.save(entries)
                copy.rename(to: name)
                self.activity.renameCopy(id, to: name)
            } catch {
                self.addWorkspaceFailure(error, action: .registerCopy)
            }
        }
    }

    @discardableResult
    public func stopManaging(_ id: UUID) -> Task<Void, Never>? {
        guard let copy = workingCopies.first(where: { $0.id == id }), copy.canStopManaging else { return nil }
        return enqueueRegistryChange {
            guard self.workingCopies.contains(where: { $0.id == id }), copy.canStopManaging else { return }
            copy.setManaged(false)
            do {
                try await self.registry.save(self.registrationEntries().filter { $0.id != id })
            } catch {
                copy.setManaged(true)
                self.addWorkspaceFailure(error, action: .stopManaging)
                return
            }
            if self.selectedID == id {
                let replacement = self.workingCopies.drop(while: { $0.id != id }).dropFirst().first
                    ?? self.workingCopies.last(where: { $0.id != id })
                self.select(replacement?.id)
            }
            self.workingCopies.removeAll { $0.id == id }
            self.configureFinderRoots()
            await copy.finishStoppingManagement()
            await self.badgePublisher?.remove(id: id)
            do { try await self.store.removeCopyState(id) }
            catch { self.addWorkspaceFailure(error, action: .stopManaging) }
        }
    }

    func registrationEntries() -> [RegisteredWorkingCopy] {
        workingCopies.enumerated().map { order, copy in
            RegisteredWorkingCopy(id: copy.id, path: copy.localPath, name: copy.name, order: order)
        }
    }

    @discardableResult
    func enqueueRegistryChange(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let preceding = registryTask
        let task = Task {
            await preceding?.value
            await operation()
        }
        registryTask = task
        return task
    }

    private func register(_ roots: [(URL, UUID)]) async throws -> [WorkingCopyModel] {
        var entries = registrationEntries()
        var added: [RegisteredWorkingCopy] = []
        var selected: UUID?
        for (root, id) in roots {
            let path = root.standardizedFileURL.path
            if let existing = entries.first(where: { $0.path.utf8.elementsEqual(path.utf8) }) {
                selected = existing.id
            } else {
                let entry = RegisteredWorkingCopy(id: id, path: path, name: root.lastPathComponent,
                                                  order: entries.count)
                entries.append(entry)
                added.append(entry)
                selected = id
            }
        }
        guard !added.isEmpty else {
            if let selected { select(selected) }
            return []
        }
        try await registry.save(entries)
        let copies = added.map { entry in
            makeCopy(.init(registration: entry, state: .init(path: entry.path), changes: nil, projection: .empty))
        }
        workingCopies.append(contentsOf: copies)
        configureFinderRoots()
        if let selected { select(selected, refresh: false) }
        return copies
    }

    private func refreshNewCopies(_ copies: [WorkingCopyModel]) async {
        await withTaskGroup(of: Void.self) { group in
            for copy in copies { group.addTask { await copy.refresh() } }
        }
    }

    func insertWorkspaceIssue(_ issue: CopyIssue, retry: WorkspaceRetry? = nil) {
        for existing in workspaceIssues where existing.action == issue.action && existing.reason == issue.reason
            && existing.detail == issue.detail {
            dismissWorkspaceIssue(existing)
        }
        workspaceRetries[issue.id] = retry
        workspaceIssues.insert(issue, at: 0)
        offerAuthentication(issue)
    }

    func addWorkspaceFailure(_ error: any Error, action: ActivityAction, retry: WorkspaceRetry? = nil) {
        if let issue = CopyIssue(error: error, action: action) { insertWorkspaceIssue(issue, retry: retry) }
    }
}
