import SwiftUI
import SvnDockFeatures

struct UpdateRevisionSheet: View {
    let copy: WorkingCopyModel
    @Environment(\.dismiss) private var dismiss
    @State private var input: String
    @FocusState private var focused: Bool

    init(copy: WorkingCopyModel, revision: Int? = nil) {
        self.copy = copy
        _input = State(initialValue: revision.map(DesignFormat.revision) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            Text(WorkspaceCopy.updateRevision).font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            Text(copy.name).font(DesignType.secondary).foregroundStyle(.secondary)
            TextField("修订号", text: $input, prompt: Text("例如 r11851"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            if !input.isEmpty, Self.revision(input) == nil {
                Text("请填写有效的修订号").font(DesignType.secondary).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(WorkspaceCopy.update) {
                    if let revision = Self.revision(input), copy.update(to: revision) != nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Self.revision(input) == nil || !copy.canUpdate)
            }
        }
        .padding(DesignMetrics.large)
        .frame(minWidth: DesignMetrics.contentIdeal)
        .onAppear { focused = true }
    }

    static func revision(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.first == "r" || value.first == "R" ? value.dropFirst() : value[...]
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(digits)
    }
}
