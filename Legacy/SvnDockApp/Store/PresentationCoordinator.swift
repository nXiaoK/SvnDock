import Foundation
import Observation

enum SvnDockActivePresentation: Hashable, CaseIterable, Sendable {
    case commit, checkout, fileImporter, unscheduleAdd, missingDeletion
    case fileRestore, revert, removal, resolve, ignoreRecommendations
    case ignore, ignoreRemoval

    var isNativeAlert: Bool {
        switch self {
        case .unscheduleAdd, .missingDeletion, .revert, .removal, .ignore, .ignoreRemoval: true
        default: false
        }
    }
}

/// Confirmation payloads remain in their domain stores. This coordinator is
/// the single authority for which primary presentation currently owns the UI.
@MainActor
@Observable
final class PresentationCoordinator {
    private(set) var active: SvnDockActivePresentation?
    private var pendingDismissals: [SvnDockActivePresentation: UUID] = [:]
    @ObservationIgnored var willPresent: @MainActor () -> Void = {}
    @ObservationIgnored var didDismiss: @MainActor (SvnDockActivePresentation) -> Void = { _ in }
    @ObservationIgnored var stateDidChange: @MainActor () -> Void = {}

    var isBlocking: Bool { active != nil || !pendingDismissals.isEmpty }

    func set(_ presentation: SvnDockActivePresentation, isPresented: Bool) {
        if isPresented {
            guard !isBlocking else { return }
            willPresent()
            active = presentation
        } else {
            guard active == presentation else { return }
            active = nil
            if presentation.isNativeAlert {
                // SwiftUI may clear the alert binding before calling its
                // button action. Keep the captured request through that turn.
                let generation = UUID()
                pendingDismissals[presentation] = generation
                Task { [weak self] in
                    await Task.yield()
                    guard let self, pendingDismissals[presentation] == generation else { return }
                    completeDismissal(presentation)
                }
            } else {
                didDismiss(presentation)
            }
        }
        stateDidChange()
    }

    func completeDismissal(_ presentation: SvnDockActivePresentation) {
        guard pendingDismissals.removeValue(forKey: presentation) != nil else { return }
        didDismiss(presentation)
        stateDidChange()
    }
}
