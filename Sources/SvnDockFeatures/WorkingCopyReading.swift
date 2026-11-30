import Foundation
import SvnKit

public struct CopyInfo: Codable, Equatable, Sendable {
    public let branch: String?
    public let revision: Int?
    public let repositoryURL: URL?
}

public struct CopyCounts: Equatable, Sendable {
    public var changes = 0
    public var conflicts = 0
    public var lineEndings = 0
    public var unversioned = 0
}

public struct IncomingStatus: Codable, Equatable, Sendable {
    public let count: Int
    public let checkedAt: Date
}

struct CopyScan: Codable, Sendable {
    let info: CopyInfo
    let status: StatusSnapshot
}

struct CopyClassification: Codable, Sendable {
    let natures: [RelativePath: ChangeNature]
    let cache: ClassificationCache
}

struct ClassifiedScan: Codable, Sendable {
    let scan: CopyScan
    let classification: CopyClassification

    func counts() -> CopyCounts {
        var counts = CopyCounts()
        for item in scan.status.entries where item.isFileExternal != true && item.status != .external {
            if item.hasConflict {
                counts.conflicts += 1
            } else if item.status == .unversioned {
                counts.unversioned += 1
            } else if item.isActualChange {
                if let path = item.relativePath, classification.natures[path] == .lineEndingsOnly {
                    counts.lineEndings += 1
                } else {
                    counts.changes += 1
                }
            }
        }
        return counts
    }
}

extension StatusEntry {
    var hasConflict: Bool { isTreeConflicted || status == .conflicted || propertyStatus == .conflicted }

    var isActualChange: Bool {
        switch status {
        case .modified, .added, .deleted, .replaced, .merged: true
        case .normal, .none: propertyStatus == .modified
        default: false
        }
    }

    var needsClassification: Bool {
        status == .modified && kind == .file && !hasConflict && isFileExternal != true
    }
}

protocol StatusReading: Sendable {
    func readStatus(includeIgnored: Bool) async throws -> CopyScan
}

protocol ChangeClassifying: Sendable {
    func classify(_ scan: CopyScan) async throws -> CopyClassification
}

protocol IncomingReading: Sendable {
    func readIncoming() async throws -> IncomingStatus
}

typealias CopyReader = StatusReading & ChangeClassifying & IncomingReading

actor EngineReader: CopyReader {
    private let root: URL
    private let id: UUID
    private let session: SvnSession
    private let cache: ClassificationCache?
    private var engine: WorkingCopyEngine?

    init(root: URL, id: UUID, session: SvnSession, cache: ClassificationCache?) {
        self.root = root
        self.id = id
        self.session = session
        self.cache = cache
    }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        let result = try await workingCopyEngine().statusWithInfo(includeIgnored: includeIgnored)
        let info = result.info
        let url = info.url.flatMap { url -> URL? in
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.user = nil
            components?.password = nil
            return components?.url
        }
        let branch = url.flatMap { url in info.repositoryRootURL.map { Self.branch(url, below: $0) } }
        return .init(info: .init(branch: branch, revision: info.revision, repositoryURL: url), status: result.snapshot)
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification {
        let paths = scan.status.entries.lazy.filter(\.needsClassification).compactMap(\.relativePath)
        let result = try await workingCopyEngine().classify(Array(paths), observing: scan.status.scannedAt)
        return .init(natures: result.natures.filter { $0.value != .unknown }, cache: result.cache)
    }

    func readIncoming() async throws -> IncomingStatus {
        let summary = try await workingCopyEngine().incoming()
        return IncomingStatus(count: summary.entries.count, checkedAt: .now)
    }

    private func workingCopyEngine() async throws -> WorkingCopyEngine {
        if let engine { return engine }
        let client = try await session.client()
        if let engine { return engine }
        let newEngine = WorkingCopyEngine(root: root, id: id, client: client, classificationCache: cache)
        engine = newEngine
        return newEngine
    }

    private static func branch(_ checkout: URL, below repositoryRoot: URL) -> String {
        guard let child = URLComponents(url: checkout, resolvingAgainstBaseURL: false)?.path,
              let root = URLComponents(url: repositoryRoot, resolvingAgainstBaseURL: false)?.path else { return "" }
        let components = child.split(separator: "/")
        let rootComponents = root.split(separator: "/")
        guard components.starts(with: rootComponents) else { return "" }
        return components.dropFirst(rootComponents.count).joined(separator: "/")
    }
}

actor SvnSession {
    private let detect: @Sendable () async throws -> SvnClient
    private var detection: Task<SvnClient, any Error>?

    init(detect: @escaping @Sendable () async throws -> SvnClient) { self.detect = detect }

    func client() async throws -> SvnClient {
        if let detection { return try await detection.value }
        let detection = Task { try await detect() }
        self.detection = detection
        do {
            return try await detection.value
        } catch {
            self.detection = nil
            throw error
        }
    }
}
