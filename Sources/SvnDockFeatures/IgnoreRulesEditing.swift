import Foundation
import Observation
import SvnKit

@MainActor
@Observable
public final class CopyIgnoreRulesEditor: Identifiable {
    public enum Content { case loading, loaded(String?), failed }

    public nonisolated let id = UUID()
    /// A nil directory represents inherited rules on the working-copy root.
    public nonisolated let directory: ChangePath?
    public fileprivate(set) var content = Content.loading

    init(directory: ChangePath?) { self.directory = directory }

    fileprivate nonisolated var property: IgnoreProperty { directory == nil ? .inherited : .directory }
    fileprivate nonisolated func relativeDirectory() throws -> RelativePath {
        try directory.map { try RelativePath($0.value) } ?? .root
    }
}

protocol IgnoreRulesEditing: Sendable {
    func readIgnoreRules(_ editor: CopyIgnoreRulesEditor) async throws -> String?
    func saveIgnoreRules(_ text: String, replacing expected: String?, for editor: CopyIgnoreRulesEditor,
                         cancelPendingAdditions: Bool) async throws
}

extension EngineReader: IgnoreRulesEditing {
    func readIgnoreRules(_ editor: CopyIgnoreRulesEditor) async throws -> String? {
        try await workingCopyEngine().ignoreRules(in: editor.relativeDirectory(), property: editor.property)
    }

    func saveIgnoreRules(_ text: String, replacing expected: String?, for editor: CopyIgnoreRulesEditor,
                         cancelPendingAdditions: Bool) async throws {
        try await workingCopyEngine().saveIgnoreRules(text, replacing: expected, in: editor.relativeDirectory(),
                                                      property: editor.property, cancelPendingAdditions: cancelPendingAdditions)
    }
}

extension WorkingCopyModel {
    public var canEditIgnoreRules: Bool {
        isManaged && ignoreRules != nil && info != nil && operation == nil && localConfirmation == nil
    }

    public func canEditParentIgnoreRules(of path: ChangePath) -> Bool {
        canEditIgnoreRules && path.parent != nil && changes.localTarget(at: path) != nil
    }

    public func openIgnoreRules(parentOf path: ChangePath? = nil) {
        guard canEditIgnoreRules, ignoreRulesEditor == nil else { return }
        if let path, !canEditParentIgnoreRules(of: path) { return }
        ignoreRulesEditor = .init(directory: path?.parent)
    }

    public func dismissIgnoreRules() { ignoreRulesEditor = nil }

    public func loadIgnoreRules(_ editor: CopyIgnoreRulesEditor) async {
        guard isManaged, let ignoreRules, ignoreRulesEditor?.id == editor.id else { return }
        if case .loaded = editor.content { return }
        if case .failed = editor.content { editor.content = .loading }
        do {
            let text = try await ignoreRules.readIgnoreRules(editor)
            if !Task.isCancelled, ignoreRulesEditor?.id == editor.id { editor.content = .loaded(text) }
        } catch {
            if !Task.isCancelled, ignoreRulesEditor?.id == editor.id { editor.content = .failed }
        }
    }

    @discardableResult
    public func saveIgnoreRules(_ text: String, for editor: CopyIgnoreRulesEditor,
                                cancelPendingAdditions: Bool) -> Task<Void, Never>? {
        guard canEditIgnoreRules, let ignoreRules, ignoreRulesEditor?.id == editor.id,
              case .loaded(let expected) = editor.content else { return nil }
        return runLocal(.ignore, path: editor.directory) { [weak self] in
            try await ignoreRules.saveIgnoreRules(text, replacing: expected, for: editor,
                                                  cancelPendingAdditions: cancelPendingAdditions)
            if self?.ignoreRulesEditor?.id == editor.id { self?.dismissIgnoreRules() }
        }
    }
}
