import Foundation
import SvnKit

public struct CertificateHelp: Identifiable, Sendable {
    public let id: UUID
    public let server: String
    public let detail: String
    fileprivate let repository: URL
}

public struct CopyUpgradePrompt: Identifiable, Sendable {
    public let id: UUID
    public let copyID: UUID
    public let copyName: String
}

public enum WorkspaceRecoverySheet: Identifiable, Sendable {
    case certificate(CertificateHelp), svnSettings(CopyIssue), upgrade(CopyUpgradePrompt)

    public var id: UUID {
        switch self {
        case .certificate(let help): help.id
        case .svnSettings(let issue): issue.id
        case .upgrade(let prompt): prompt.id
        }
    }
}

public enum SvnToolStatus: Sendable, Equatable {
    case checking, available(path: String, version: String), unavailable(String)
}

protocol SvnToolInspecting: Sendable {
    func inspectTool() async throws -> (path: String, version: String)
    func trustInstructions(for repository: URL) async throws -> [String]
}

extension EngineWorkspace: SvnToolInspecting {
    func inspectTool() async throws -> (path: String, version: String) {
        let client = try await session.client()
        let version = try await client.version()
        return (client.executableURL.path, version.description)
    }

    func trustInstructions(for repository: URL) async throws -> [String] {
        try await session.client().interactiveRepositoryInfo(at: repository)
    }
}

enum WorkspaceRetry {
    case checkout(CopyCheckoutRequest), addCopies([URL])

    var repository: URL? {
        if case .checkout(let checkout) = self { checkout.request.repository } else { nil }
    }
}

extension AppModel {
    private var svnTool: (any SvnToolInspecting)? { copyManager as? any SvnToolInspecting }

    public func canRecover(_ issue: CopyIssue, for copy: WorkingCopyModel? = nil) -> Bool {
        guard (copy?.issues ?? workspaceIssues).contains(where: { $0.id == issue.id }) else { return false }
        switch issue.recovery {
        case .signIn, .switchAccount:
            return credentials.service != nil && endpoint(for: issue, copy: copy) != nil
                && (copy?.canResumeIssue(issue) ?? canResumeWorkspace(issue))
        case .certificateHelp:
            return svnTool != nil && endpoint(for: issue, copy: copy) != nil
        case .settings:
            return svnTool != nil
        case .upgradeWorkingCopy:
            return copy?.canUpgrade == true
        case .copyDetails:
            return true
        case .retry where copy == nil:
            return canResumeWorkspace(issue)
        default:
            return copy?.canRecover(issue) == true
        }
    }

    @discardableResult
    public func recover(_ issue: CopyIssue, for copy: WorkingCopyModel? = nil,
                        receiveText: (@MainActor (String) -> Void)? = nil) -> Task<Void, Never>? {
        guard canRecover(issue, for: copy) else { return nil }
        switch issue.recovery {
        case .signIn, .switchAccount:
            presentSignIn(issue, for: copy)
        case .certificateHelp:
            if let repository = endpoint(for: issue, copy: copy), let server = RepositoryDisplay.server(repository) {
                recoverySheet = .certificate(.init(id: issue.id, server: server, detail: issue.detail,
                                                   repository: repository))
                certificateLaunchFailed = false
            }
        case .settings:
            recoverySheet = .svnSettings(issue)
            retryAfterSettings = { [weak self, weak copy] in
                self?.resumeIssue(issue, for: copy, receiveText: receiveText)
            }
            return detectSvn()
        case .upgradeWorkingCopy:
            if let copy {
                recoverySheet = .upgrade(.init(id: issue.id, copyID: copy.id, copyName: copy.name))
            }
        case .copyDetails:
            receiveText?(issue.detail.isEmpty ? issue.codes.map { String(format: "E%06d", $0) }.joined(separator: ", ") : issue.detail)
        case .retry where copy == nil:
            return resumeIssue(issue, for: nil, receiveText: receiveText)
        default:
            return copy?.retry(issue, receivePatch: receiveText)
        }
        return nil
    }

    public func dismissRecoverySheet() {
        recoverySheet = nil
        certificateLaunchFailed = false
        retryAfterSettings = nil
        recoveryTask.cancel()
    }

    @discardableResult
    public func detectSvn() -> Task<Void, Never>? {
        guard let svnTool else { return nil }
        svnToolStatus = .checking
        return recoveryTask.start { [weak self] in
            do {
                let tool = try await svnTool.inspectTool()
                if !Task.isCancelled { self?.svnToolStatus = .available(path: tool.path, version: tool.version) }
            } catch {
                if !Task.isCancelled { self?.svnToolStatus = .unavailable((error as? SvnError)?.detail ?? "") }
            }
        }
    }

    @discardableResult
    public func retryFromSvnSettings() -> Task<Void, Never>? {
        guard case .available = svnToolStatus, let retryAfterSettings else { return nil }
        dismissRecoverySheet()
        return retryAfterSettings()
    }

    @discardableResult
    public func upgrade(_ prompt: CopyUpgradePrompt) -> Task<Void, Never>? {
        guard recoverySheet?.id == prompt.id,
              let copy = workingCopies.first(where: { $0.id == prompt.copyID }),
              let issue = copy.issues.first(where: { $0.id == prompt.id }),
              let task = copy.upgradeAndRetry(issue) else { return nil }
        dismissRecoverySheet()
        return task
    }

    @discardableResult
    public func launchCertificateGuide(_ help: CertificateHelp, openTerminal: @escaping @MainActor (String) -> Bool)
        -> Task<Void, Never>? {
        guard recoverySheet?.id == help.id, let svnTool else { return nil }
        certificateLaunchFailed = false
        return recoveryTask.start { [weak self] in
            do {
                let command = try await svnTool.trustInstructions(for: help.repository)
                guard let self, !Task.isCancelled, recoverySheet?.id == help.id else { return }
                let line = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
                certificateLaunchFailed = !openTerminal(line)
            } catch {
                if !Task.isCancelled { self?.certificateLaunchFailed = true }
            }
        }
    }

    func offerAuthentication(_ issue: CopyIssue, for copy: WorkingCopyModel? = nil) {
        guard issue.reason == .authentication, copy == nil || copy?.id == selectedID else { return }
        presentSignIn(issue, for: copy)
    }

    private func presentSignIn(_ issue: CopyIssue, for copy: WorkingCopyModel?) {
        guard let repository = endpoint(for: issue, copy: copy) else { return }
        let copyID = copy?.id
        credentials.present(for: issue, repository: repository) { [weak self, weak copy] in
            guard copyID == nil || copy != nil else { return nil }
            guard let self else { return nil }
            return Task {
                if let copy { await copy.waitForWrite() }
                else { await self.checkoutWrite.task?.value }
                await self.resumeIssue(issue, for: copy)?.value
            }
        }
    }

    private func endpoint(for issue: CopyIssue, copy: WorkingCopyModel?) -> URL? {
        if let repository = issue.recoveryRepository, RepositoryDisplay.server(repository) != nil { return repository }
        let target = copy?.info?.repositoryRootURL ?? copy?.info?.repositoryURL ?? workspaceRetries[issue.id]?.repository
        guard let endpoint = RepositoryDisplay.withoutUserInfo(target), RepositoryDisplay.server(endpoint) != nil else { return nil }
        return endpoint
    }

    private func canResumeWorkspace(_ issue: CopyIssue) -> Bool {
        switch workspaceRetries[issue.id] {
        case .checkout: canCheckout
        case .addCopies: canManageCopies
        case nil: false
        }
    }

    private func resumeIssue(_ issue: CopyIssue, for copy: WorkingCopyModel?, receiveText: (@MainActor (String) -> Void)? = nil)
        -> Task<Void, Never>? {
        if let copy { return copy.resumeIssue(issue, receivePatch: receiveText) }
        guard canResumeWorkspace(issue), let operation = workspaceRetries[issue.id] else { return nil }
        dismissWorkspaceIssue(issue)
        switch operation {
        case .checkout(let request): return checkout(request)
        case .addCopies(let folders): return addExistingCopies(folders)
        }
    }
}
