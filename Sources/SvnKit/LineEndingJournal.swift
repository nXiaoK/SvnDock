import CoreFoundation
import CryptoKit
import Darwin
import Foundation

struct LineEndingJournal: Sendable {
    struct Entry: Codable, Sendable {
        let id: UUID
        let workingCopyID: WorkingCopyID
        let repositoryUUID: String
        let path: RelativePath
        let originalHash: Data
        let replacementHash: Data
    }

    let directory: URL
    let workingCopyID: WorkingCopyID
    let repositoryUUID: String
    let root: URL

    func prepare(path: RelativePath, original: Data, replacement: Data) throws -> Entry {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let entry = Entry(id: UUID(), workingCopyID: workingCopyID, repositoryUUID: repositoryUUID, path: path,
                          originalHash: Self.hash(original), replacementHash: Self.hash(replacement))
        let backup = backupURL(entry.id)
        let staging = directory.appendingPathComponent(entry.id.uuidString + ".new")
        let record = recordURL(entry.id)
        defer { try? FileManager.default.removeItem(at: staging) }
        var published = false
        do {
            try Self.writePrivate(original, at: backup)
            try Self.writePrivate(JSONEncoder().encode(entry), at: staging)
            try FileManager.default.moveItem(at: staging, to: record)
            published = true
            try synchronizeDirectory()
            try SafeFileWriter.replace(path, in: root, expected: original, with: replacement)
            return entry
        } catch {
            if published {
                // The journal is durable before the file can change. Restore
                // it even if the failure occurs after its record was published.
                _ = restore(entry)
            } else {
                try? FileManager.default.removeItem(at: backup)
            }
            throw error
        }
    }

    func recover() throws -> [LineEndingRecovery] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.workingCopyID == workingCopyID, entry.repositoryUUID == repositoryUUID,
                  file.lastPathComponent == recordURL(entry.id).lastPathComponent else { return nil }
            return restore(entry)
        }
    }

    func restore(_ entry: Entry) -> LineEndingRecovery {
        let backup = backupURL(entry.id)
        let file = recordURL(entry.id)
        do {
            let original = try Data(contentsOf: backup)
            guard Self.hash(original) == entry.originalHash else {
                return .init(path: entry.path, outcome: .deferred, backup: backup)
            }
            let current: Data
            do {
                current = try SafeFileWriter.read(entry.path, in: root)
            } catch let error as SvnError where error.kind == .changedOnDisk {
                try FileManager.default.removeItem(at: file)
                return .init(path: entry.path, outcome: .backupRetained, backup: backup)
            }
            let hash = Self.hash(current)
            let outcome: LineEndingRecovery.Outcome
            if hash == entry.replacementHash {
                try SafeFileWriter.replace(entry.path, in: root, expected: current, with: original)
                outcome = .restored
            } else if hash == entry.originalHash {
                outcome = .alreadyRestored
            } else {
                try FileManager.default.removeItem(at: file)
                return .init(path: entry.path, outcome: .backupRetained, backup: backup)
            }
            try FileManager.default.removeItem(at: file)
            try synchronizeDirectory()
            try? FileManager.default.removeItem(at: backup)
            return .init(path: entry.path, outcome: outcome, backup: nil)
        } catch {
            return .init(path: entry.path, outcome: .deferred, backup: backup)
        }
    }

    private func recordURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    private func backupURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".original") }

    private static func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    private static func writePrivate(_ bytes: Data, at file: URL) throws {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
    }

    private func synchronizeDirectory() throws {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.failure() }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw Self.failure() }
    }

    private static func failure() -> SvnError { .init(kind: .other, detail: "journal file system error \(errno)") }
}

enum LineEndingConversion {
    private enum Ending: Equatable {
        case lf, crlf, cr
        var bytes: [UInt8] {
            switch self {
            case .lf: [0x0a]
            case .crlf: [0x0d, 0x0a]
            case .cr: [0x0d]
            }
        }
    }

    static func preserving(base: Data, working: Data) -> Data? {
        guard isConvertibleText(base), isConvertibleText(working),
              let baseEnding = uniformEnding(in: base), let workingEnding = uniformEnding(in: working),
              baseEnding != workingEnding else { return nil }
        let converted = convert(working, to: baseEnding)
        guard converted != base, convert(converted, to: workingEnding) == working else { return nil }
        return converted
    }

    // This byte-only conversion supports the same encodings as before. Leave
    // binary files and multibyte line separators outside the conversion.
    private static func isConvertibleText(_ data: Data) -> Bool {
        guard !data.prefix(65_536).contains(0) else { return false }
        if String(data: data, encoding: .utf8) != nil { return true }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return data.split(separator: 0x0A).allSatisfy { line in
            String(data: line, encoding: .utf8) != nil || String(data: line, encoding: gb18030) != nil
        }
    }

    private static func uniformEnding(in data: Data) -> Ending? {
        var index = data.startIndex
        var style: Ending?
        while index < data.endIndex {
            let byte = data[index]
            index += 1
            guard let ending = ending(at: byte, in: data, next: &index) else { continue }
            if let style, style != ending { return nil }
            style = ending
        }
        return style
    }

    private static func convert(_ data: Data, to target: Ending) -> Data {
        var index = data.startIndex
        var result = Data(capacity: data.count)
        while index < data.endIndex {
            let byte = data[index]
            index += 1
            if ending(at: byte, in: data, next: &index) != nil {
                result.append(contentsOf: target.bytes)
            } else {
                result.append(byte)
            }
        }
        return result
    }

    private static func ending(at byte: UInt8, in data: Data, next: inout Data.Index) -> Ending? {
        if byte == 0x0a { return .lf }
        guard byte == 0x0d else { return nil }
        guard next < data.endIndex, data[next] == 0x0a else { return .cr }
        next += 1
        return .crlf
    }
}
