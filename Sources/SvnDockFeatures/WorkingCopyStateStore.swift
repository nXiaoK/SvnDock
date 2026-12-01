import Foundation
import SvnDockShared
import SvnKit

public struct WorkspaceColumnWidths: Codable, Equatable, Sendable {
    public let sidebar: Double
    public let content: Double

    public init(sidebar: Double, content: Double) {
        self.sidebar = sidebar
        self.content = content
    }

    var isValid: Bool { sidebar.isFinite && content.isFinite && sidebar > 0 && content > 0 }
}

struct WorkingCopyState: Codable, Sendable {
    var schemaVersion = 1
    let path: String
    var snapshot: ClassifiedScan?
    var mode: WorkingCopyModel.Mode = .changes
    var incoming: IncomingStatus?
    var changes: ChangesOptions?
    var draft: CommitDraft?
    var history: HistoryPreferences?
}

actor WorkingCopyStateStore {
    private let paths: AppPaths

    init(paths: AppPaths) { self.paths = paths }

    func load(id: UUID, path: String) -> WorkingCopyState? {
        guard let data = try? Data(contentsOf: paths.stateFile(for: id)),
              var state = try? JSONDecoder().decode(WorkingCopyState.self, from: data),
              state.schemaVersion == 1, state.path.utf8.elementsEqual(path.utf8) else { return nil }
        if let status = state.snapshot?.scan.status, status.conflictArtifactsExcluded != true,
           status.entries.contains(where: \.hasConflict) {
            // Old conflicted snapshots cannot distinguish artifacts from ordinary unversioned files.
            state.snapshot = nil
        }
        return state
    }

    func load(_ registrations: [RegisteredWorkingCopy]) -> [RestoredCopy] {
        registrations.map { registration in
            let state = load(id: registration.id, path: registration.path) ?? .init(path: registration.path)
            let options = state.changes ?? ChangesOptions()
            let changes = state.snapshot.map {
                ChangesData($0.scan, natures: $0.classification.natures, provisional: false)
            }
            let projection = changes?.project(options: options, filter: ChangesModel.trimmed(options.filter),
                                              draft: state.draft ?? .init()) ?? .empty
            return RestoredCopy(registration: registration, state: state, changes: changes, projection: projection)
        }
    }

    func save(_ state: WorkingCopyState, id: UUID) throws {
        try write(state, to: paths.stateFile(for: id))
    }

    func prepareLogsDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: paths.logs, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return paths.logs
    }

    func removeCopyState(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: paths.stateFile(for: id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    func loadComparisonOptions() -> ComparisonOptions {
        guard let data = try? Data(contentsOf: comparisonFile),
              let options = try? JSONDecoder().decode(ComparisonOptions.self, from: data) else { return .init() }
        return options.clamped
    }

    func saveComparisonOptions(_ options: ComparisonOptions) throws {
        try write(options, to: comparisonFile)
    }

    func loadActivity() -> ActivitySnapshot {
        guard let data = try? Data(contentsOf: activityFile),
              let activity = try? JSONDecoder().decode(ActivitySnapshot.self, from: data),
              activity.schemaVersion == 1 else { return .init() }
        return activity
    }

    func saveActivity(_ snapshot: ActivitySnapshot) throws {
        try write(snapshot, to: activityFile)
    }

    nonisolated func updateArchive(_ id: UUID) -> URL {
        paths.state.appendingPathComponent("update-results", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func saveUpdateResult(_ result: UpdateResult, id: UUID) -> CopyUpdateReport {
        let report = CopyUpdateReport(id: id, result: result)
        let directory = updateArchive(id)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try write(result.comparisons, to: directory.appendingPathComponent("files.json"))
        } catch {
            discardUpdateArchive(id)
        }
        return report
    }

    func discardUpdateArchive(_ id: UUID) {
        try? FileManager.default.removeItem(at: updateArchive(id))
    }

    func discardUnlistedUpdateArchive(_ id: UUID) {
        if !loadActivity().records.contains(where: { $0.update?.id == id }) { discardUpdateArchive(id) }
    }

    func loadColumnWidths() -> WorkspaceColumnWidths? {
        guard let data = try? Data(contentsOf: windowFile),
              let widths = try? JSONDecoder().decode(WorkspaceColumnWidths.self, from: data), widths.isValid else { return nil }
        return widths
    }

    func saveColumnWidths(_ widths: WorkspaceColumnWidths) throws {
        try write(widths, to: windowFile)
    }

    func loadWorkspacePreferences() -> WorkspacePreferences {
        guard let data = try? Data(contentsOf: workspacePreferencesFile),
              let document = try? JSONDecoder().decode(WorkspacePreferencesDocument.self, from: data),
              document.schemaVersion == 1 else { return .init() }
        return document.preferences
    }

    func saveWorkspacePreferences(_ preferences: WorkspacePreferences) throws {
        try write(WorkspacePreferencesDocument(schemaVersion: 1, preferences: preferences), to: workspacePreferencesFile)
    }

    private var comparisonFile: URL { paths.state.appendingPathComponent("comparison.json") }
    private var activityFile: URL { paths.state.appendingPathComponent("activity.json") }
    private var windowFile: URL { paths.state.appendingPathComponent("window.json") }
    private var workspacePreferencesFile: URL { paths.state.appendingPathComponent("workspace.json") }

    private func write(_ state: some Encodable, to file: URL) throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: paths.state, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}

struct RestoredCopy: Sendable {
    let registration: RegisteredWorkingCopy
    let state: WorkingCopyState
    let changes: ChangesData?
    let projection: ChangesProjection
}
