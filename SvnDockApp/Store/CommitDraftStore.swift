import CryptoKit
import Foundation

/// Application-private editing state. These paths describe inclusion choices;
/// they do not stage or freeze the contents of working-copy files.
struct SvnDockCommitDraft: Codable, Equatable, Sendable {
    var message: String
    var includedRelativePaths: Set<String>
    var previewRelativePath: String?

    func includedEntryIDs(in entries: [SvnDockStatusEntry]) -> Set<SvnDockStatusEntry.ID> {
        Set(entries.lazy.filter { includedRelativePaths.contains($0.relativePath) }.map(\.id))
    }

    static func initialIncludedEntryIDs(
        entries: [SvnDockStatusEntry],
        selectedEntryIDs: Set<SvnDockStatusEntry.ID>,
        savedDraft: Self?,
        explicitEntryIDs: Set<SvnDockStatusEntry.ID>? = nil,
        excludedEntryIDs: Set<SvnDockStatusEntry.ID> = []
    ) -> Set<SvnDockStatusEntry.ID> {
        if let explicitEntryIDs {
            // Finder freezes the current selection independently of the saved
            // draft's scope. The draft can still supply the commit message.
            return explicitEntryIDs.intersection(Set(entries.map(\.id)))
        }
        if let savedDraft {
            // An explicitly empty saved selection is meaningful. Do not select
            // newly changed files just because an older draft has no matches.
            return savedDraft.includedEntryIDs(in: entries).subtracting(excludedEntryIDs)
        }
        let availableIDs = Set(entries.map(\.id))
        let included = selectedEntryIDs.isEmpty ? availableIDs : selectedEntryIDs.intersection(availableIDs)
        return included.subtracting(excludedEntryIDs)
    }
}

@MainActor
final class SvnDockCommitDraftStore {
    private struct Document: Codable {
        var schemaVersion = 1
        let draft: SvnDockCommitDraft
    }

    private struct MessageHistory: Codable {
        var schemaVersion = 1
        let messages: [String]
    }

    private struct PendingSave {
        let workingCopy: SvnDockWorkingCopy
        let makeDraft: @MainActor () -> SvnDockCommitDraft
        let task: Task<Void, Never>
    }

    private let defaults: UserDefaults
    private let directoryURL: URL
    private var pendingSaves: [String: PendingSave] = [:]

    init(defaults: UserDefaults = .standard, directoryURL: URL? = nil) {
        self.defaults = defaults
        self.directoryURL = directoryURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SvnDock/CommitDrafts", isDirectory: true)
    }

    func draft(for workingCopy: SvnDockWorkingCopy) throws -> SvnDockCommitDraft? {
        if let pending = pendingSaves[storageKey(for: workingCopy)] { return pending.makeDraft() }
        let url = fileURL(for: workingCopy)
        if FileManager.default.fileExists(atPath: url.path) {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            guard document.schemaVersion == 1 else {
                throw CocoaError(.fileReadUnknownStringEncoding)
            }
            return document.draft
        }
        guard let data = defaults.data(forKey: storageKey(for: workingCopy)) else { return nil }
        let legacy = try JSONDecoder().decode(SvnDockCommitDraft.self, from: data)
        // Remove the legacy value only after the replacement is durable.
        try save(legacy, for: workingCopy)
        return legacy
    }

    func scheduleSave(
        for workingCopy: SvnDockWorkingCopy,
        makeDraft: @escaping @MainActor () -> SvnDockCommitDraft,
        onError: @escaping @MainActor (Error) -> Void = { _ in }
    ) {
        let key = storageKey(for: workingCopy)
        pendingSaves[key]?.task.cancel()
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
                try self?.flush(for: workingCopy)
            } catch is CancellationError {
                return
            } catch {
                onError(error)
            }
        }
        pendingSaves[key] = PendingSave(workingCopy: workingCopy, makeDraft: makeDraft,
                                        task: task)
    }

    func flush(for workingCopy: SvnDockWorkingCopy) throws {
        let key = storageKey(for: workingCopy)
        guard let pending = pendingSaves[key] else { return }
        let draft = pending.makeDraft()
        try save(draft, for: pending.workingCopy)
    }

    func save(_ draft: SvnDockCommitDraft, for workingCopy: SvnDockWorkingCopy) throws {
        let data = try JSONEncoder().encode(Document(draft: draft))
        try write(data, to: fileURL(for: workingCopy))
        let key = storageKey(for: workingCopy)
        pendingSaves.removeValue(forKey: key)?.task.cancel()
        defaults.removeObject(forKey: key)
    }

    func recentMessages(for workingCopy: SvnDockWorkingCopy) throws -> [String] {
        let url = messageHistoryURL(for: workingCopy)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let history = try JSONDecoder().decode(MessageHistory.self, from: Data(contentsOf: url))
        guard history.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return Array(history.messages.prefix(20))
    }

    func recordCommittedMessage(_ message: String, for workingCopy: SvnDockWorkingCopy) throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        let previous = try recentMessages(for: workingCopy)
        let history = MessageHistory(messages: [message] + previous.filter { $0 != message }.prefix(19))
        try write(JSONEncoder().encode(history), to: messageHistoryURL(for: workingCopy))
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Call only after a confirmed commit success, an explicit discard, or
    /// unregistering this working copy. Uncertain results retain the draft.
    func remove(for workingCopy: SvnDockWorkingCopy, includingMessageHistory: Bool = false) {
        let key = storageKey(for: workingCopy)
        pendingSaves.removeValue(forKey: key)?.task.cancel()
        defaults.removeObject(forKey: key)
        try? FileManager.default.removeItem(at: fileURL(for: workingCopy))
        if includingMessageHistory { try? FileManager.default.removeItem(at: messageHistoryURL(for: workingCopy)) }
    }

    private func messageHistoryURL(for workingCopy: SvnDockWorkingCopy) -> URL {
        fileURL(for: workingCopy).deletingPathExtension().appendingPathExtension("messages.json")
    }

    private func fileURL(for workingCopy: SvnDockWorkingCopy) -> URL {
        let digest = SHA256.hash(data: Data(workingCopy.rootURL.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directoryURL.appendingPathComponent("\(workingCopy.id.uuidString)-\(digest).json")
    }

    private func storageKey(for workingCopy: SvnDockWorkingCopy) -> String {
        // Include the root as well as the registration ID. Reusing an ID at a
        // different location must never apply another copy's commit choices.
        let root = Data(workingCopy.rootURL.standardizedFileURL.path.utf8).base64EncodedString()
        return "SvnDock.commitDraft.v1.\(workingCopy.id.uuidString).\(root)"
    }
}
