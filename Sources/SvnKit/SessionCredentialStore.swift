import Foundation

/// A successful session-only login applies within that repository's URL.
actor SessionCredentialStore {
    private struct Scope: Hashable {
        let scheme: String
        let host: String
        let port: Int?
        let path: String
        let user: String?

        init?(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme != "file", let host = url.host?.lowercased(),
                  !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
            self.scheme = scheme
            self.host = host
            port = url.port
            user = url.user
            path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        }

        func includes(_ endpoint: Scope) -> Bool {
            scheme == endpoint.scheme && host == endpoint.host && port == endpoint.port && user == endpoint.user
                && SVNPath.contains(endpoint.path, under: path)
        }
    }

    private struct Login {
        let username: String
        let credential: SvnCredentials?
    }

    private var logins: [Scope: Login] = [:]

    func rememberLogin(_ credentials: SvnCredentials, cachedBySVN: Bool, at repository: URL) {
        guard let scope = Scope(repository) else { return }
        logins[scope] = Login(username: credentials.username, credential: cachedBySVN ? nil : credentials)
    }

    func credential(for endpoint: URL?) -> SvnCredentials? { login(for: endpoint)?.credential }
    func username(for endpoint: URL?) -> String? { login(for: endpoint)?.username }

    private func login(for endpoint: URL?) -> Login? {
        guard let endpoint, let scope = Scope(endpoint),
              let match = logins.keys.filter({ $0.includes(scope) })
                  .max(by: { $0.path.utf8.count < $1.path.utf8.count }) else { return nil }
        return logins[match]
    }
}
