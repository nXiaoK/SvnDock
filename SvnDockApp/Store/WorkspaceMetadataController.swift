import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceMetadataController {
    var warningsByWorkingCopyID: [UUID: String] = [:]
    @ObservationIgnored private var generations: [UUID: UUID] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    func refresh(_ copy: SvnDockWorkingCopy, service: any SvnDockServicing,
                 apply: @MainActor (SvnDockWorkingCopy) -> Bool,
                 isRegistered: @MainActor (SvnDockWorkingCopy) -> Bool) async {
        let generation = UUID()
        generations[copy.id] = generation
        do {
            let metadata = try await service.refreshWorkingCopyMetadata(for: copy)
            guard generations[copy.id] == generation, apply(metadata) else { return }
            warningsByWorkingCopyID[copy.id] = metadata.metadataWarning
        } catch {
            guard generations[copy.id] == generation, isRegistered(copy) else { return }
            warningsByWorkingCopyID[copy.id] = "仓库信息刷新失败，保留上次读取的信息：\(error.localizedDescription)"
        }
    }

    func start(_ copies: [SvnDockWorkingCopy], service: any SvnDockServicing,
               apply: @escaping @MainActor (SvnDockWorkingCopy) -> Bool,
               isRegistered: @escaping @MainActor (SvnDockWorkingCopy) -> Bool) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                var remaining = copies.makeIterator()
                for _ in 0..<3 {
                    guard let copy = remaining.next() else { break }
                    group.addTask { await self.refresh(copy, service: service, apply: apply, isRegistered: isRegistered) }
                }
                while await group.next() != nil {
                    guard !Task.isCancelled, let copy = remaining.next() else { continue }
                    group.addTask { await self.refresh(copy, service: service, apply: apply, isRegistered: isRegistered) }
                }
            }
        }
    }

    func waitUntilReady() async { await refreshTask?.value }
}
