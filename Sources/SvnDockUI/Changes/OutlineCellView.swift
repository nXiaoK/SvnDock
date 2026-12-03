import AppKit
import SwiftUI
import SvnDockFeatures

struct OutlineCellContent: View {
    let content: ChangeOutlineNode.Content
    let phase: ChangesModel.Phase
    var selected: Bool
    let flat: Bool
    var toggle: (() -> Void)?
    var quickActions: [FileRowAction] = []
    var resolveInOrder: (() -> Void)?
    var commitGroupOnly: (() -> Void)?
    var increasedContrast: Bool?
    var theme = DesignTheme.native

    var body: some View {
        rowContent
            .environment(\.svndockIncreasedContrast, increasedContrast)
            .environment(\.svndockTheme, theme)
    }

    @ViewBuilder private var rowContent: some View {
        switch content {
        case let .section(kind, count, mark):
            HStack(spacing: DesignMetrics.tight) {
                SectionHeader(kind.title, count: count, check: mark.checkState, note: note(for: kind),
                              processing: kind == .changes && phase == .classifying, conflict: kind == .conflicts,
                              toggle: toggle)
                if kind == .conflicts, let resolveInOrder {
                    Button(ConflictCopy.resolveInOrder, action: resolveInOrder)
                        .buttonStyle(.themedLink)
                        .font(DesignType.secondary)
                }
            }
            .padding(.leading, flat ? DesignMetrics.medium : 0)
            .padding(.trailing, DesignMetrics.small)
            .overlay(alignment: .bottom) { Divider() }
        case let .group(_, name, count, mark):
            HStack(spacing: DesignMetrics.tight) {
                SectionHeader(name, count: count, check: mark.checkState, note: count == 0 ? "拖入文件" : nil,
                              processing: false, conflict: false, toggle: count > 0 ? toggle : nil)
                if count > 0, let commitGroupOnly {
                    Button("仅提交此分组", action: commitGroupOnly)
                        .buttonStyle(.themedLink)
                        .font(DesignType.secondary)
                }
            }
            .padding(.leading, flat ? DesignMetrics.medium : 0)
            .padding(.trailing, DesignMetrics.small)
            .overlay(alignment: .bottom) { Divider() }
        case let .row(row):
            FileRow(name: row.name, directory: row.directory, isDirectory: row.isDirectory,
                    status: row.change?.status.badge, check: row.mark.checkState,
                    note: row.change?.whitespaceOnly == true ? "仅空白" : nil, selected: selected,
                    excluded: row.excluded, toggle: toggle, quickActions: quickActions)
                .padding(.leading, flat ? DesignMetrics.normal : 0)
                .padding(.trailing, DesignMetrics.small)
        }
    }

    private func note(for kind: ChangeSectionKind) -> String? {
        switch kind {
        case .changes: phase == .classifying ? "正在识别实际变更…" : nil
        case .lineEndings: "默认不提交"
        default: nil
        }
    }
}

final class OutlineCellView: NSTableCellView {
    private let hosting: NSHostingView<OutlineCellContent>

    init(_ content: OutlineCellContent) {
        hosting = NSHostingView(rootView: content)
        super.init(frame: .zero)
        clipsToBounds = true
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func render(_ content: OutlineCellContent) { hosting.rootView = content }

    func select(_ selected: Bool) {
        guard hosting.rootView.selected != selected else { return }
        hosting.rootView.selected = selected
    }
}

final class OutlineRowView: ThemedRowView {
    // Use the table's native emphasized selection across panes.
    override var isEmphasized: Bool {
        get { true }
        set { super.isEmphasized = true }
    }

    override var isSelected: Bool {
        didSet {
            if numberOfColumns > 0 { (view(atColumn: 0) as? OutlineCellView)?.select(isSelected) }
        }
    }
}

private extension ChangeMark {
    var checkState: CheckState {
        switch self {
        case .unavailable: .unavailable
        case .unchecked: .unchecked
        case .checked: .checked
        case .mixed: .mixed
        }
    }
}

extension ChangeRow.Status {
    var badge: StatusBadge.Kind {
        switch self {
        case .modified: .modified
        case .added: .added
        case .deleted: .deleted
        case .replaced: .replaced
        case .conflict: .conflict
        case .unversioned: .unversioned
        case .missing: .missing
        case .ignored: .ignored
        }
    }
}
