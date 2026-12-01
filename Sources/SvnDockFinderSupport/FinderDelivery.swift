import Foundation
import SvnDockShared

@MainActor
public protocol FinderURLOpening {
    func open(_ url: URL) -> Bool
}

actor FinderDelivery {
    private let inbox: FinderInbox

    init(location: SharedLocation) { inbox = FinderInbox(location: location) }

    func deliver(_ action: FinderMenuAction, selection: FinderSelection) throws -> FinderRoute {
        guard let root = selection.root else { return .open(nil) }
        let canonicalRoot = URL(fileURLWithPath: root.path, isDirectory: true).standardizedFileURL.path
        let command = FinderCommand(kind: action.kind, root: canonicalRoot, paths: selection.paths, ignoreBy: action.ignoreBy)
        do {
            try inbox.write(command)
            return .command(command.id)
        } catch FinderInbox.Failure.tooLarge {
            return .open(root.id)
        }
    }
}
