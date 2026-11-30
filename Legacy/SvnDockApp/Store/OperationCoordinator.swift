import Foundation
import Observation

enum SvnDockOperationContext {
    @TaskLocal static var workingCopyID: UUID?
}

/// Own operation lifetimes separately from UI selection. Core still provides
/// the authoritative per-working-copy scheduler and cross-process write lock.
@MainActor
@Observable
final class OperationCoordinator {
    private struct Entry {
        let workingCopyIDs: Set<UUID>
        let state: SvnDockOperationState
    }
    private struct Cancellation {
        let workingCopyIDs: Set<UUID>
        let cancel: @Sendable () -> Void
    }

    private(set) var operationsByWorkingCopyID: [UUID: SvnDockOperationState] = [:]
    private(set) var globalOperation: SvnDockOperationState?
    private(set) var cancellableWorkingCopyIDs: Set<UUID> = []
    @ObservationIgnored private var entries: [UUID: Entry] = [:]
    @ObservationIgnored private var manualStates: [UUID: SvnDockOperationState] = [:]
    @ObservationIgnored private var globalManualState: SvnDockOperationState?
    @ObservationIgnored private var cancellations: [UUID: Cancellation] = [:]
    @ObservationIgnored var stateDidChange: @MainActor () -> Void = {}

    func activeOperation(for selectedID: UUID?) -> SvnDockOperationState? {
        if let selectedID, let operation = operationsByWorkingCopyID[selectedID] { return operation }
        return globalOperation ?? operationsByWorkingCopyID.values.first
    }

    var hasGlobalMutation: Bool { globalOperation?.kind.isMutation == true }
    var hasAnyMutation: Bool {
        hasGlobalMutation || operationsByWorkingCopyID.values.contains { $0.kind.isMutation }
    }

    func isMutating(_ id: UUID?) -> Bool {
        hasGlobalMutation || id.flatMap { operationsByWorkingCopyID[$0]?.kind.isMutation } == true
    }

    func begin(_ kind: SvnDockOperationKind, detail: String?, for ids: Set<UUID>) -> UUID {
        let token = UUID()
        entries[token] = Entry(workingCopyIDs: ids, state: .init(kind: kind, detail: detail))
        rebuild()
        return token
    }

    func finish(_ token: UUID) {
        entries[token] = nil
        rebuild()
    }

    func setManualState(_ state: SvnDockOperationState?, for id: UUID?) {
        if let id { manualStates[id] = state }
        else { globalManualState = state }
        rebuild()
    }

    func cancelActiveOperation(for id: UUID) {
        for cancellation in cancellations.values where cancellation.workingCopyIDs.contains(id) {
            cancellation.cancel()
        }
    }

    func canCancelOperation(for id: UUID) -> Bool {
        cancellableWorkingCopyIDs.contains(id)
    }

    func runCancellable<Value: Sendable>(for ids: Set<UUID>,
                                       operation: @escaping @MainActor () async -> Value) async -> Value {
        let token = UUID()
        let task = Task { await operation() }
        cancellations[token] = Cancellation(workingCopyIDs: ids, cancel: { task.cancel() })
        cancellableWorkingCopyIDs.formUnion(ids)
        defer {
            cancellations[token] = nil
            cancellableWorkingCopyIDs = Set(cancellations.values.flatMap(\.workingCopyIDs))
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func rebuild() {
        var result = manualStates
        var global = globalManualState
        for entry in entries.values {
            if entry.workingCopyIDs.isEmpty {
                if global == nil || entry.state.kind.isMutation { global = entry.state }
            }
            for id in entry.workingCopyIDs {
                if result[id] == nil || entry.state.kind.isMutation { result[id] = entry.state }
            }
        }
        operationsByWorkingCopyID = result
        globalOperation = global
        stateDidChange()
    }
}

extension SvnDockOperationKind {
    var isMutation: Bool {
        switch self {
        case .refreshing, .checkingRemote: false
        default: true
        }
    }
}
