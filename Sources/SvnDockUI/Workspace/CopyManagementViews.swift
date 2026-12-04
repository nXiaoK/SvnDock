import SwiftUI
import SvnDockFeatures
import UniformTypeIdentifiers

struct WelcomePane: View {
    @Environment(\.svndockTheme) private var theme
    let model: AppModel
    let chooseFolders: () -> Void

    var body: some View {
        VStack(spacing: DesignMetrics.medium) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: DesignMetrics.welcomeIconSize))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("欢迎使用 SvnDock")
                .font(DesignType.detailTitle)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: DesignMetrics.small) {
                Button(WorkspaceCopy.add, action: chooseFolders)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canManageCopies)
                Button(WorkspaceCopy.checkout) { model.presentManagementSheet(.checkout) }
                    .buttonStyle(.bordered)
                    .disabled(!model.canCheckout)
            }
            Text("也可以把文件夹拖进来")
                .foregroundStyle(.secondary)
        }
        .font(DesignType.body)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvas)
        .accessibilityIdentifier("workspace-welcome")
        .dropDestination(for: URL.self) { urls, _ in model.addExistingCopies(urls) != nil }
    }
}

struct CheckoutSheet: View {
    let model: AppModel
    @State private var address = ""
    @State private var destinationOverride: String?
    @State private var revisionText = ""
    @State private var depth: CopyCheckoutRequest.Depth = .infinity
    @State private var choosingDirectory = false
    @State private var loadedChildren: [RepositoryChildItem]?
    @State private var selectedChildren: Set<String> = []
    @State private var loadingChildren = false
    @State private var childrenError: String?
    @FocusState private var hasAddressFocus: Bool

    private var defaultDirectory: URL? { model.workspacePreferences.defaultCheckoutDirectory }

    private var destination: Binding<String> {
        let suggestedPath = defaultDirectory.flatMap { CopyCheckoutRequest.suggestedDestination(for: address, in: $0) }?.path
        return Binding(get: { destinationOverride ?? suggestedPath ?? "" }, set: {
            destinationOverride = $0.isEmpty ? nil : $0
        })
    }

    private var revision: Int? { UpdateRevisionSheet.revision(revisionText) }
    private var request: CopyCheckoutRequest? {
        guard revisionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || revision != nil else { return nil }
        return CopyCheckoutRequest(repositoryAddress: address, destinationPath: destinationOverride,
                                   defaultDirectory: defaultDirectory, revision: revision, depth: depth,
                                   selectedChildren: selectedChildren.sorted())
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            Text(WorkspaceCopy.checkoutTitle).font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: DesignMetrics.normal, verticalSpacing: DesignMetrics.small) {
                GridRow {
                    Text("仓库地址")
                    HStack(spacing: DesignMetrics.small) {
                        TextField("仓库地址", text: $address, prompt: Text("https://svn.example.test/project"))
                            .labelsHidden().focused($hasAddressFocus)
                            .accessibilityIdentifier("checkout-repository")
                        Button("读取子项目") { Task { await loadChildren() } }
                            .disabled(trimmedAddress.isEmpty || loadingChildren || !model.canManageCopies)
                            .accessibilityIdentifier("checkout-load-children")
                    }
                }
                GridRow {
                    Text("本地位置")
                    let destination = self.destination
                    HStack(spacing: DesignMetrics.small) {
                        TextField("本地位置", text: destination, prompt: Text("输入绝对路径"))
                            .labelsHidden().accessibilityIdentifier("checkout-location")
                            .help(destination.wrappedValue)
                        Button("选择…") { choosingDirectory = true }
                    }
                }
                GridRow {
                    Text("修订号")
                    TextField("修订号", text: $revisionText, prompt: Text("留空使用最新修订"))
                        .labelsHidden().accessibilityIdentifier("checkout-revision")
                }
                GridRow {
                    Text("深度")
                    if selectedChildren.isEmpty {
                        Picker("深度", selection: $depth) {
                            ForEach(CopyCheckoutRequest.Depth.allCases, id: \.self) { depth in
                                Text(title(depth)).tag(depth)
                            }
                        }
                        .labelsHidden().accessibilityIdentifier("checkout-depth")
                    } else {
                        Text("稀疏检出：仅拉取已勾选的 \(selectedChildren.count) 个子项目")
                            .font(DesignType.secondary)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            if !revisionText.isEmpty, revision == nil {
                Text("请填写有效的修订号").font(DesignType.secondary).foregroundStyle(.secondary)
            }
            if loadingChildren {
                HStack(spacing: DesignMetrics.small) {
                    ProgressView().controlSize(.small)
                    Text("正在读取仓库子项目…").font(DesignType.secondary).foregroundStyle(.secondary)
                }
            } else if let childrenError {
                Text(childrenError).font(DesignType.secondary).foregroundStyle(.red)
            } else if let loadedChildren {
                VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                    Text("选择要检出的子项目（不勾选则按上方深度检出）")
                        .font(DesignType.secondary)
                        .foregroundStyle(.secondary)
                    SparseChildChecklistView(
                        items: loadedChildren,
                        selected: $selectedChildren,
                        checkedOut: nil,
                        onLoadChildren: { subpath in
                            try await model.listRepositoryChildren(at: address, subpath: subpath, revision: revision)
                        }
                    )
                }
            }
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("取消", action: model.dismissManagementSheet).keyboardShortcut(.cancelAction)
                Button(selectedChildren.isEmpty ? "检出" : "稀疏检出 (\(selectedChildren.count) 项)") {
                    if let request, model.checkout(request) != nil { model.dismissManagementSheet() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(request == nil || !model.canCheckout)
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: loadedChildren == nil ? DesignMetrics.contentMaximum : 540)
        .accessibilityIdentifier("checkout-sheet")
        .onAppear { hasAddressFocus = true }
        .onChange(of: address) { _, _ in
            loadedChildren = nil
            selectedChildren = []
            childrenError = nil
        }
        .onChange(of: revisionText) { _, _ in
            loadedChildren = nil
            selectedChildren = []
            childrenError = nil
        }
        .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { destinationOverride = url.path }
        }
    }

    @MainActor
    private func loadChildren() async {
        loadingChildren = true
        childrenError = nil
        do {
            loadedChildren = try await model.listRepositoryChildren(at: address, revision: revision)
            selectedChildren = []
        } catch {
            childrenError = error.localizedDescription
        }
        loadingChildren = false
    }

    private func title(_ depth: CopyCheckoutRequest.Depth) -> String {
        switch depth {
        case .infinity: "完整目录"
        case .immediates: "直接子项目"
        case .files: "当前目录及文件"
        case .empty: "仅当前目录"
        }
    }
}

struct RenameCopySheet: View {
    let model: AppModel
    let copy: WorkingCopyModel
    @State private var name: String
    @FocusState private var nameFocused: Bool

    init(model: AppModel, copy: WorkingCopyModel) {
        self.model = model
        self.copy = copy
        _name = State(initialValue: copy.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            Text(WorkspaceCopy.renameTitle).font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            TextField("显示名称", text: $name).textFieldStyle(.roundedBorder).focused($nameFocused)
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("取消", action: model.dismissManagementSheet).keyboardShortcut(.cancelAction)
                Button("保存") {
                    if model.renameCopy(copy.id, to: name) != nil { model.dismissManagementSheet() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || trimmed == copy.name)
            }
        }
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentIdeal)
        .onAppear { nameFocused = true }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct RelocateCopySheet: View {
    let model: AppModel
    let copy: WorkingCopyModel
    @State private var address: String
    @FocusState private var addressFocused: Bool

    init(model: AppModel, copy: WorkingCopyModel) {
        self.model = model
        self.copy = copy
        _address = State(initialValue: copy.info?.repositoryURL?.absoluteString ?? "")
    }

    private var request: CopyRelocationRequest? { CopyRelocationRequest(repositoryAddress: address) }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            Text(WorkspaceCopy.relocateTitle).font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            Text(copy.name).font(DesignType.secondary).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                Text("当前地址")
                Text(copy.info?.repositoryURL?.absoluteString ?? "—")
                    .font(DesignType.code).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                Text("新地址")
                TextField("新地址", text: $address, prompt: Text("https://svn.example.test/project"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused($addressFocused)
                    .accessibilityIdentifier("relocate-repository")
                if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, request == nil {
                    Text("请输入完整的 SVN 仓库地址。").font(DesignType.secondary).foregroundStyle(.secondary)
                }
            }
            Text("填写仓库根地址或当前检出目录的新地址。本地改动和提交草稿会保留。")
                .font(DesignType.secondary).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DesignMetrics.small) {
                Spacer()
                Button("取消", action: model.dismissManagementSheet).keyboardShortcut(.cancelAction)
                Button("修改地址") {
                    if let request, model.relocateCopy(copy.id, to: request) != nil { model.dismissManagementSheet() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(request.map(copy.canRelocateRepository(to:)) != true)
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum)
        .accessibilityIdentifier("relocate-sheet")
        .onAppear { addressFocused = true }
    }
}
