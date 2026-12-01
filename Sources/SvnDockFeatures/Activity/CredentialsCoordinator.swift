import Foundation
import Observation
import SvnKit

public struct SignInPrompt: Identifiable, Sendable {
    public let id: UUID
    public let server: String
    public let realm: String?
    public let isSwitchingAccount: Bool
}

public enum SignInFailure: Sendable, Equatable {
    case credentialsRejected, forbidden, unavailable(String)
}

protocol RepositorySigningIn: Sendable {
    func signIn(to repository: URL, credentials: SvnCredentials, remember: Bool) async throws
}

extension EngineWorkspace: RepositorySigningIn {
    func signIn(to repository: URL, credentials: SvnCredentials, remember: Bool) async throws {
        _ = try await session.client().login(at: repository, credentials: credentials, remember: remember)
    }
}

@MainActor
@Observable
public final class CredentialsCoordinator {
    public private(set) var prompt: SignInPrompt?
    public private(set) var failure: SignInFailure?
    public private(set) var isSigningIn = false

    let service: (any RepositorySigningIn)?
    private let attempt = LatestTask()
    @ObservationIgnored private var pending: Pending?

    private struct Pending {
        let repository: URL
        let retry: @MainActor () -> Task<Void, Never>?
    }

    init(service: (any RepositorySigningIn)?) { self.service = service }

    func present(for issue: CopyIssue, repository: URL, retry: @escaping @MainActor () -> Task<Void, Never>?) {
        guard service != nil, prompt == nil, let server = RepositoryDisplay.server(repository) else { return }
        pending = Pending(repository: repository, retry: retry)
        prompt = SignInPrompt(id: issue.id, server: server, realm: issue.authenticationRealm,
                              isSwitchingAccount: issue.reason == .forbidden)
        failure = nil
    }

    public func dismiss() {
        attempt.cancel()
        clear()
    }

    public static func admits(username: String, password: String) -> Bool {
        let invalid = CharacterSet(charactersIn: "\r\n\0")
        return !username.isEmpty && !password.isEmpty && username.rangeOfCharacter(from: invalid) == nil
            && password.rangeOfCharacter(from: invalid) == nil
    }

    @discardableResult
    public func submit(username: String, password: String, remember: Bool) -> Task<Void, Never>? {
        guard !isSigningIn, let service, let pending, let id = prompt?.id,
              Self.admits(username: username, password: password) else { return nil }
        failure = nil
        isSigningIn = true
        let credentials = SvnCredentials(username: username, password: password)
        return attempt.start { [weak self] in
            do {
                try await service.signIn(to: pending.repository, credentials: credentials, remember: remember)
                guard let self, !Task.isCancelled, prompt?.id == id else { return }
                clear()
                await pending.retry()?.value
            } catch {
                guard let self, !Task.isCancelled, prompt?.id == id else { return }
                isSigningIn = false
                if let error = error as? SvnError {
                    failure = switch error.kind {
                    case .authenticationFailed, .authenticationRequired: .credentialsRejected
                    case .forbidden: .forbidden
                    default: .unavailable(error.detail)
                    }
                } else {
                    failure = .unavailable("")
                }
            }
        }
    }

    private func clear() {
        prompt = nil
        failure = nil
        isSigningIn = false
        pending = nil
    }
}

enum RepositoryDisplay {
    static func withoutUserInfo(_ url: URL?) -> URL? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.user = nil
        components.password = nil
        return components.url
    }

    static func server(_ url: URL) -> String? {
        guard !url.isFileURL, let host = url.host, !host.isEmpty else { return nil }
        let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return displayHost + (url.port.map { ":\($0)" } ?? "")
    }
}
