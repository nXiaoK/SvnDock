import Foundation
import os

public enum SvnActivityScope {
    @TaskLocal public static var id: UUID?
}

public struct SvnLogEntry: Codable, Sendable {
    public let id: UUID
    public let workingCopyID: UUID?
    public let command: String
    public let arguments: [String]
    public let startedAt: Date
    public let duration: TimeInterval
    public let exitCode: Int32?
    public let codes: [Int]
    public let kind: SvnError.Kind?
    public let activityID: UUID?
    public let standardOutputTail: String?
    public let standardErrorTail: String?
}

public protocol SvnLog: Sendable {
    func record(_ entry: SvnLogEntry) async
}

public actor DefaultSvnLog: SvnLog {
    private let directory: URL
    private let maximumFileSize: UInt64
    private let logger: Logger
    private let encoder = JSONEncoder()
    private var recent: [SvnLogEntry] = []

    public init(directory: URL, subsystem: String = Bundle.main.bundleIdentifier ?? "SvnDock") {
        self.init(directory: directory, maximumFileSize: 2 * 1024 * 1024, subsystem: subsystem)
    }

    init(directory: URL, maximumFileSize: UInt64, subsystem: String = Bundle.main.bundleIdentifier ?? "SvnDock") {
        self.directory = directory
        self.maximumFileSize = maximumFileSize
        logger = Logger(subsystem: subsystem, category: "svn")
        encoder.dateEncodingStrategy = .iso8601
    }

    public func entries() -> [SvnLogEntry] { recent }

    public func record(_ entry: SvnLogEntry) {
        recent.append(entry)
        if recent.count > 500 { recent.removeFirst() }

        do {
            let data = try encoder.encode(entry)
            logger.info("\(String(decoding: data, as: UTF8.self), privacy: .private)")
            try append(data + [0x0a])
        } catch {
            logger.error("Unable to append SVN invocation \(entry.id, privacy: .public)")
        }
    }

    private func append(_ data: Data) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let active = file(0)
        let size = (try? files.attributesOfItem(atPath: active.path)[.size] as? UInt64) ?? 0
        if size > 0 && size + UInt64(data.count) > maximumFileSize {
            let oldest = file(4)
            if files.fileExists(atPath: oldest.path) { try files.removeItem(at: oldest) }
            for index in (0..<4).reversed() where files.fileExists(atPath: file(index).path) {
                try files.moveItem(at: file(index), to: file(index + 1))
            }
        }
        if !files.fileExists(atPath: active.path) {
            try Data().write(to: active, options: .withoutOverwriting)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: active.path)
        }
        let handle = try FileHandle(forWritingTo: active)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func file(_ index: Int) -> URL {
        directory.appendingPathComponent(index == 0 ? "svn.log" : "svn.log.\(index)")
    }
}
