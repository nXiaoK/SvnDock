import Foundation
import Observation

/// Preserve every failure in arrival order, including failures reported while
/// another alert is visible. Promotion happens after the prior alert dismisses.
@MainActor
@Observable
final class ErrorPresentationQueue {
    private(set) var current: SvnDockUserFacingError?
    private var pending: [SvnDockUserFacingError] = []
    @ObservationIgnored private var promotionTask: Task<Void, Never>?
    @ObservationIgnored var stateDidChange: @MainActor () -> Void = {}

    var hasErrors: Bool { current != nil || !pending.isEmpty }

    func present(_ error: SvnDockUserFacingError) {
        if current?.id == error.id {
            current = error
        } else if let index = pending.firstIndex(where: { $0.id == error.id }) {
            pending[index] = error
        } else if current == nil, pending.isEmpty {
            current = error
        } else {
            pending.append(error)
        }
        stateDidChange()
    }

    func dismissCurrent() {
        guard current != nil else { return }
        current = nil
        stateDidChange()
        guard !pending.isEmpty, promotionTask == nil else { return }
        promotionTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            promotionTask = nil
            guard current == nil, !pending.isEmpty else { return }
            current = pending.removeFirst()
            stateDidChange()
        }
    }

    func remove(id: UUID) {
        pending.removeAll { $0.id == id }
        if current?.id == id { dismissCurrent() }
        else { stateDidChange() }
    }

    deinit { promotionTask?.cancel() }
}
