import CompareKit
import Foundation
import Observation
import SvnKit

public struct BlameRow: Identifiable, Sendable {
    public var id: Int { number }
    public let number: Int
    public let revision: Int?
    public let author: String?
    public let date: Date?
    public let code: String
    public let recency: Double
}

struct BlameRequest: Equatable, Sendable {
    let version: HistoryFileVersion
    let repository: URL
}

public enum BlameContent: Sendable {
    case loading, binary, oversized, failed
    case text([BlameRow])
}

protocol BlameReading: Sendable {
    func readBlame(_ request: BlameRequest) async throws -> BlameContent
}

@MainActor
@Observable
public final class BlameModel {
    public private(set) var version: HistoryFileVersion?
    public private(set) var content: BlameContent = .loading
    public private(set) var textID = UUID()
    public var lines: [BlameRow]? {
        if case .text(let rows) = content { rows } else { nil }
    }

    private let reader: (any BlameReading)?
    private let activity: CopyActivity
    private let task = LatestTask()
    private var request: BlameRequest?
    @ObservationIgnored var onFinished: ((ActivityAction, Result<Void, any Error>) -> Void)?

    init(reader: (any BlameReading)?, activity: CopyActivity) {
        self.reader = reader
        self.activity = activity
    }

    @discardableResult
    func show(_ request: BlameRequest) -> Task<Void, Never>? {
        guard self.request != request else { return nil }
        self.request = request
        version = request.version
        return load(request)
    }

    public func close() {
        guard request != nil else { return }
        task.cancel()
        request = nil
        version = nil
        content = .loading
        onFinished?(.blame, .success(()))
    }

    var canRetry: Bool {
        if case .failed = content { request != nil } else { false }
    }

    func retry() -> Task<Void, Never>? { request.flatMap(load) }

    private func load(_ request: BlameRequest) -> Task<Void, Never>? {
        guard let reader else { return nil }
        content = .loading
        onFinished?(.blame, .success(()))
        return task.start { [weak self] in
            guard let self else { return }
            let stop = task.stopper { [weak self] in self?.close() }
            do {
                let result = try await activity.perform(.blame, stage: .readingBlame, detail: request.version.path.value, stop: stop) {
                    try await reader.readBlame(request)
                }
                try Task.checkCancellation()
                if case .text = result { textID = UUID() }
                content = result
                onFinished?(.blame, .success(()))
            } catch {
                guard !Task.isCancelled else { return }
                content = .failed
                onFinished?(.blame, .failure(error))
            }
        }
    }
}

extension EngineReader: BlameReading {
    func readBlame(_ request: BlameRequest) async throws -> BlameContent {
        let engine = try await workingCopyEngine()
        let target = try RepositoryTarget(repositoryRoot: request.repository, path: RelativePath(request.version.path.value),
                                          revision: .number(request.version.revision))
        let file = try await engine.historyFile(target, limit: 8 * 1024 * 1024)
        if file.isBinary { return .binary }
        guard let bytes = file.data else { return .oversized }
        guard let document = try? TextDocument.decode(bytes) else { return .binary }
        guard document.lines.count <= 200_000 else { return .oversized }
        let annotations = try await engine.blame(target)
        let indexed = Dictionary(annotations.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        let oldest = annotations.compactMap(\.revision).min() ?? request.version.revision
        let span = Double(max(1, request.version.revision - oldest))
        let rows = document.lines.enumerated().map { index, line in
            let number = index + 1
            let info = indexed[number]
            let recency = info?.revision.map { Double($0 - oldest) / span } ?? 0
            return BlameRow(number: number, revision: info?.revision, author: info?.author, date: info?.date,
                            code: String(line), recency: recency)
        }
        return .text(rows)
    }
}
