import CryptoKit
import Foundation

public enum SoftwareReleaseFixture: String, Sendable {
    case available, noRelease, prerelease, rateLimited, foreignReleasePage, invalidManifest, missingChecksum, invalidArchive

    public static let version = "1.0.10"
    public static let archiveName = "SvnDock-1.0.10-abcdef0-arm64.zip"
    public static let archive = Data([0x50, 0x4b, 0x05, 0x06] + Array(repeating: 0, count: 18))

    public func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReleaseFixtureProtocol.self]
        configuration.httpAdditionalHeaders = ["X-SvnDock-Release-Fixture": rawValue]
        return URLSession(configuration: configuration)
    }

    fileprivate func response(to request: URLRequest, at url: URL) throws -> (url: URL, status: Int, data: Data) {
        switch (url.host, url.lastPathComponent) {
        case ("github.com", "latest"):
            guard request.httpMethod == "HEAD" else { return (url, 405, Data()) }
            if self == .noRelease { return (url, 404, Data()) }
            if self == .rateLimited { return (url, 429, Data()) }
            if self == .foreignReleasePage { return (URL(string: "https://example.test/releases/tag/v1.0.10")!, 200, Data()) }
            let tag = "v" + Self.version + (self == .prerelease ? "-rc.1" : "")
            let page = url.deletingLastPathComponent().appendingPathComponent("tag").appendingPathComponent(tag)
            return (page, 200, Data())
        case ("github.com", "package.json"):
            let manifest = try JSONSerialization.data(withJSONObject: [
                "version": self == .invalidManifest ? "1.0.11" : Self.version,
                "architecture": "arm64", "archive": Self.archiveName,
                "sourceRevision": "abcdef0123456789abcdef0123456789abcdef01", "minimumMacOS": "14.0"
            ])
            return (url, 200, manifest)
        case ("github.com", "SHA256SUMS"):
            let digest = SHA256.hash(data: Self.archive).map { String(format: "%02x", $0) }.joined()
            let name = self == .missingChecksum ? "different.zip" : Self.archiveName
            return (url, 200, Data("\(digest)  \(name)\n".utf8))
        case ("github.com", Self.archiveName):
            return (url, 200, self == .invalidArchive ? corrupted(Self.archive) : Self.archive)
        default:
            return (url, 404, Data())
        }
    }

    private func corrupted(_ data: Data) -> Data {
        var modified = data
        modified[modified.startIndex] ^= 1
        return modified
    }
}

// URLSession drives each fixture protocol with an immutable request and no shared state.
private final class ReleaseFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let url = request.url, let rawValue = request.value(forHTTPHeaderField: "X-SvnDock-Release-Fixture"),
                  let fixture = SoftwareReleaseFixture(rawValue: rawValue) else { throw URLError(.badURL) }
            let reply = try fixture.response(to: request, at: url)
            let response = HTTPURLResponse(url: reply.url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
