import Foundation

public enum FinderRoute: Equatable, Sendable {
    case command(UUID)
    case open(UUID?)

    public init?(url: URL, identity: SvnDockIdentity) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == identity.urlScheme, parts.user == nil, parts.password == nil,
              parts.port == nil, parts.fragment == nil else { return nil }
        switch parts.host {
        case "command":
            guard parts.query == nil, parts.path.hasPrefix("/"),
                  let id = UUID(uuidString: String(parts.path.dropFirst())) else { return nil }
            self = .command(id)
        case "open":
            guard parts.path.isEmpty else { return nil }
            if parts.query == nil { self = .open(nil); return }
            guard let query = parts.queryItems, query.count == 1, query[0].name == "root",
                  let value = query[0].value, let id = UUID(uuidString: value) else { return nil }
            self = .open(id)
        default:
            return nil
        }
    }

    public func url(using identity: SvnDockIdentity) -> URL? {
        var parts = URLComponents()
        parts.scheme = identity.urlScheme
        switch self {
        case .command(let id):
            parts.host = "command"
            parts.path = "/" + id.uuidString
        case .open(let id):
            parts.host = "open"
            parts.queryItems = id.map { [URLQueryItem(name: "root", value: $0.uuidString)] }
        }
        return parts.url
    }
}
