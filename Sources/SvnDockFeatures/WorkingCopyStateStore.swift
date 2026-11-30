import Foundation
import SvnDockShared

struct WorkingCopyState: Codable, Sendable {
    var schemaVersion = 1
    let path: String
    var snapshot: ClassifiedScan?
    var mode: WorkingCopyModel.Mode = .changes
    var incoming: IncomingStatus?
    var changes: ChangesOptions?
}

actor WorkingCopyStateStore {
    private let paths: AppPaths

    init(paths: AppPaths) { self.paths = paths }

    func load(id: UUID, path: String) -> WorkingCopyState? {
        guard let data = try? Data(contentsOf: paths.stateFile(for: id)),
              let state = try? JSONDecoder().decode(WorkingCopyState.self, from: data),
              state.schemaVersion == 1, state.path.utf8.elementsEqual(path.utf8) else { return nil }
        return state
    }

    func load(_ registrations: [RegisteredWorkingCopy]) -> [RestoredCopy] {
        registrations.map { registration in
            let state = load(id: registration.id, path: registration.path) ?? .init(path: registration.path)
            let options = state.changes ?? ChangesOptions()
            let changes = state.snapshot.map {
                ChangesData($0.scan, natures: $0.classification.natures, provisional: false)
            }
            let projection = changes?.project(options: options, filter: ChangesModel.trimmed(options.filter)) ?? .empty
            return RestoredCopy(registration: registration, state: state, changes: changes, projection: projection)
        }
    }

    func save(_ state: WorkingCopyState, id: UUID) throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: paths.state, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: paths.stateFile(for: id), options: .atomic)
    }
}

struct RestoredCopy: Sendable {
    let registration: RegisteredWorkingCopy
    let state: WorkingCopyState
    let changes: ChangesData?
    let projection: ChangesProjection
}
