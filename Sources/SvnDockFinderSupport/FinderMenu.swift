import AppKit
import SvnDockShared

public enum FinderMenuContext {
    case items, container, sidebar, toolbar, unsupported

    func urls(selected: [URL], target: URL?) -> [URL] {
        let targeted = target.map { [$0] } ?? []
        let candidates: [URL] = switch self {
        case .items: selected
        case .container, .sidebar: targeted
        case .toolbar: selected.isEmpty ? targeted : selected
        case .unsupported: []
        }
        var seen: Set<SharedPathKey> = []
        return candidates.filter { url in
            url.isFileURL && SharedPath.isAbsolute(url.path) && seen.insert(.init(url.path)).inserted
        }
    }
}

struct FinderSelection: Equatable, Sendable {
    let root: RegisteredWorkingCopy?
    let paths: [String]
}

struct FinderMenuAction: Equatable, Sendable {
    let kind: FinderCommand.Kind
    var ignoreBy: FinderCommand.IgnoreBy?

    var title: String {
        switch kind {
        case .commit: "提交…"
        case .update: "更新"
        case .compare: "比较差异"
        case .history: "查看历史"
        case .revert: "还原…"
        case .add: "添加"
        case .ignore: ignoreBy == .fileExtension ? "按扩展名忽略…" : "按名称忽略…"
        case .resolve: "解决冲突…"
        case .open: "在 SvnDock 中显示"
        case .refresh: "刷新"
        }
    }
}

enum FinderMenuRow: Equatable {
    case summary(String)
    case command(FinderMenuAction, enabled: Bool)
    case ignore([FinderCommand.IgnoreBy])

    static func action(_ kind: FinderCommand.Kind, enabled: Bool = true) -> Self {
        .command(.init(kind: kind), enabled: enabled)
    }
}

struct FinderMenuModel {
    let selection: FinderSelection
    let rows: [FinderMenuRow]

    init(index: FinderIndex, urls: [URL]) {
        let paths = urls.map(\.path)
        let matches = paths.compactMap(index.lookup)
        guard let first = matches.first, matches.count == urls.count,
              matches.allSatisfy({ $0.registration.id == first.registration.id }) else {
            selection = .init(root: nil, paths: [])
            rows = [.action(.open)]
            return
        }
        selection = .init(root: first.registration, paths: matches.map(\.path))

        let hasCommitScope = matches.contains { ($0.status?.aggregatePriority ?? 0) >= 2 }
        let unversioned = matches.contains { $0.status == .unversioned }
        var rows: [FinderMenuRow] = [
            .summary("\(first.registration.name) · \(first.summary)"),
            .action(.commit, enabled: hasCommitScope), .action(.update)
        ]
        if urls.count == 1, let url = urls.first {
            if first.status == .modified, !first.isDirectory, !url.hasDirectoryPath { rows.append(.action(.compare)) }
            if first.isVersioned { rows.append(.action(.history)) }
        }
        if matches.contains(where: { [.modified, .added, .deleted, .replaced, .missing].contains($0.status) }) {
            rows.append(.action(.revert))
        }
        if unversioned { rows.append(.action(.add)) }
        if urls.count == 1, let url = urls.first, unversioned {
            let hasExtension = !first.isDirectory && !url.hasDirectoryPath && !url.pathExtension.isEmpty
            rows.append(.ignore(hasExtension ? [.name, .fileExtension] : [.name]))
        }
        if matches.contains(where: { $0.status == .conflict }) { rows.append(.action(.resolve)) }
        rows.append(.action(.open))
        self.rows = rows
    }
}

@MainActor
final class FinderMenuTokens {
    struct Payload {
        let action: FinderMenuAction
        let selection: FinderSelection
        let menu: UUID
        let createdAt: ContinuousClock.Instant
    }

    private static let prefix = "SvnDock.Finder."
    private let capacity: Int
    private let lifetime: Duration
    private var order: [Int] = []
    private var payloads: [Int: Payload] = [:]

    init(capacity: Int = 256, lifetime: Duration = .seconds(120)) {
        self.capacity = max(1, capacity)
        self.lifetime = lifetime
    }

    static func identifier(for token: Int) -> String { prefix + String(token) }

    func retain(_ action: FinderMenuAction, selection: FinderSelection, menu: UUID, at now: ContinuousClock.Instant) -> Int {
        remove(where: { $0.createdAt.duration(to: now) >= lifetime })
        if order.count == capacity { payloads.removeValue(forKey: order.removeFirst()) }
        var token: Int
        repeat { token = Int.random(in: 1...Int(Int32.max)) } while payloads[token] != nil
        order.append(token)
        payloads[token] = Payload(action: action, selection: selection, menu: menu, createdAt: now)
        return token
    }

    func take(tag: Int, identifier: String?, at now: ContinuousClock.Instant) -> Payload? {
        remove(where: { $0.createdAt.duration(to: now) >= lifetime })
        let tagToken = tag > 0 ? tag : nil
        let identifierToken = identifier.flatMap { value in
            value.hasPrefix(Self.prefix) ? Int(value.dropFirst(Self.prefix.count)) : nil
        }
        if let tagToken, let identifierToken, tagToken != identifierToken { return nil }
        guard let token = identifierToken ?? tagToken, let payload = payloads[token] else { return nil }
        remove(where: { $0.menu == payload.menu })
        return payload
    }

    private func remove(where predicate: (Payload) -> Bool) {
        order.removeAll { token in
            guard let payload = payloads[token], predicate(payload) else { return false }
            payloads.removeValue(forKey: token)
            return true
        }
    }
}
