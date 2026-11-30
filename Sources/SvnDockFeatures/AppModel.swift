import Foundation
import Observation
import SvnDockShared
import SvnKit

@MainActor
@Observable
public final class AppModel {
    public enum LoadState { case loading, ready, failed }

    public private(set) var workingCopies: [WorkingCopyModel] = []
    public private(set) var selectedID: UUID?
    public private(set) var loadState: LoadState = .loading
    public var selected: WorkingCopyModel? { workingCopies.first { $0.id == selectedID } }

    private let registry: WorkingCopyRegistry
    private let store: WorkingCopyStateStore
    private let slots = RefreshSlots()
    private let makeReader: (RegisteredWorkingCopy, ClassificationCache?) -> any StatusReading & ChangeClassifying
    private var starting = false

    public static func standard() -> AppModel { AppModel(paths: .standard()) }

    public convenience init(paths: AppPaths, svnConfigDirectory: URL? = nil) {
        let log = DefaultSvnLog(directory: paths.logs)
        let directory = svnConfigDirectory?.deletingLastPathComponent()
        self.init(paths: paths, session: SvnSession {
            try await SvnClient.detect(configDirectory: svnConfigDirectory, log: log, directory: directory)
        })
    }

    convenience init(paths: AppPaths, client: SvnClient) {
        self.init(paths: paths, session: SvnSession { client })
    }

    private convenience init(paths: AppPaths, session: SvnSession) {
        self.init(paths: paths) { registration, cache in
            EngineReader(root: URL(fileURLWithPath: registration.path, isDirectory: true), id: registration.id,
                         session: session, cache: cache)
        }
    }

    init(paths: AppPaths, makeReader: @escaping (RegisteredWorkingCopy, ClassificationCache?)
         -> any StatusReading & ChangeClassifying) {
        registry = WorkingCopyRegistry(location: .init(paths: paths))
        store = WorkingCopyStateStore(paths: paths)
        self.makeReader = makeReader
    }

    public func start() async {
        guard loadState != .ready, !starting else { return }
        starting = true
        defer { starting = false }
        do {
            let registrations = try await registry.loadOrImport()
            let restored = await store.load(registrations)
            try Task.checkCancellation()
            workingCopies = restored.map { copy in
                let reader = makeReader(copy.registration, copy.state.snapshot?.classification.cache)
                return WorkingCopyModel(restored: copy, reader: reader, store: store, slots: slots)
            }
            selectedID = workingCopies.first?.id
            loadState = .ready
        } catch {
            if !Task.isCancelled { loadState = .failed }
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for copy in workingCopies {
                group.addTask { await copy.refresh() }
            }
        }
    }

    public func select(_ id: UUID?) {
        guard id != selectedID, id == nil || workingCopies.contains(where: { $0.id == id }) else { return }
        selectedID = id
        if !starting { selected?.refreshIfStale() }
    }
}
