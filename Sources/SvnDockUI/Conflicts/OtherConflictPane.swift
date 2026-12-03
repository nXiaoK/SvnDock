import SwiftUI
import SvnDockFeatures

struct OtherConflictPane: View {
    @Environment(\.svndockTheme) private var theme
    let content: OtherConflictContent
    let model: MergeModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.large) {
                switch content {
                case .binary(let versions):
                    heading(.binary, symbol: "doc.zipper")
                    binary(versions)
                case .properties(let properties):
                    heading(.property, symbol: "list.bullet.rectangle")
                    propertyOptions(properties)
                case .tree(let tree):
                    heading(.tree, symbol: "folder.badge.questionmark")
                    treeOptions(tree)
                }
            }
            .font(DesignType.body)
            .padding(DesignMetrics.large)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvas)
        .disabled(!model.isEditable)
    }

    private func heading(_ kind: ConflictDetails.Kind, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            Label(ConflictCopy.kind(kind), systemImage: symbol)
                .font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
            if let source = model.details?.sources.first(where: { $0.kind == kind }) {
                Text(ConflictCopy.explanation(source))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func binary(_ versions: OtherConflictContent.Versions) -> some View {
        HStack(alignment: .top, spacing: DesignMetrics.medium) {
            VStack(alignment: .leading, spacing: DesignMetrics.small) {
                BinaryVersionCard(title: "我的", file: versions.mine)
                choiceButton("保留我的", selected: model.binaryChoice == .mine) { model.chooseBinary(.mine) }
            }
            VStack(alignment: .leading, spacing: DesignMetrics.small) {
                BinaryVersionCard(title: "他们的", file: versions.theirs)
                choiceButton("使用他们的", selected: model.binaryChoice == .theirs) { model.chooseBinary(.theirs) }
            }
        }
        .accessibilityIdentifier("conflict-binary")
    }

    @ViewBuilder
    private func propertyOptions(_ properties: [OtherConflictContent.Property]) -> some View {
        if properties.isEmpty {
            Text("当前属性值已与其中一个版本一致。可以保留当前值并标记为已解决。")
                .foregroundStyle(.secondary)
        } else {
            ForEach(properties) { property in
                propertyRow(property)
            }
        }
    }

    private func propertyRow(_ property: OtherConflictContent.Property) -> some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            Text(property.name).font(DesignType.paneTitle).accessibilityAddTraits(.isHeader)
            HStack(spacing: DesignMetrics.medium) {
                propertyValue("我的", property.mine)
                propertyValue("他们的", property.theirs)
            }
            Picker("处理 \(property.name)", selection: Binding(get: { model.propertyChoices[property.name] }, set: {
                model.chooseProperty(property.name, as: $0)
            })) {
                Text("选择属性值").tag(nil as ConflictPropertyChoice?)
                Text("采用我的值").tag(ConflictPropertyChoice.mine as ConflictPropertyChoice?)
                Text("采用他们的值").tag(ConflictPropertyChoice.theirs as ConflictPropertyChoice?)
                Text("手工输入").tag(ConflictPropertyChoice.custom as ConflictPropertyChoice?)
            }
            .fixedSize()
            if model.propertyChoices[property.name] == .custom {
                TextField("输入属性值", text: Binding(get: { model.customProperties[property.name] ?? "" }, set: {
                    model.editProperty(property.name, value: $0)
                }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
            }
        }
        .padding(DesignMetrics.medium)
        .themedCard()
        .accessibilityIdentifier("conflict-property")
    }

    private func propertyValue(_ title: String, _ value: ComparedProperty.Value?) -> some View {
        let text = switch value {
        case .text(let string): string.isEmpty ? "空值" : string
        case .binary(let bytes): "二进制（" + CompareCopy.size(bytes.count) + "）"
        case nil: "未设置"
        }
        return VStack(alignment: .leading, spacing: DesignMetrics.tight) {
            Text(title).font(DesignType.secondaryHeading).foregroundStyle(.secondary)
            Text(text).font(DesignType.code).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func treeOptions(_ tree: OtherConflictContent.Tree) -> some View {
        VStack(alignment: .leading, spacing: DesignMetrics.normal) {
            ForEach(tree.choices, id: \.self) { choice in
                switch choice {
                case .keepWorking:
                    treeOption(choice, title: "保留当前工作状态",
                               consequence: tree.isScheduledAddition
                               ? "文件留在此路径，并保留重新加入仓库的本地记录。"
                               : (tree.isPresent ? "保留此路径下的本地内容和现有的 SVN 变更。" : "此路径保持缺失，清除 SVN 的冲突标记。"))
                case .takeIncomingDeletion:
                    treeOption(choice, title: "采用仓库的删除结果",
                               consequence: "删除此路径下的本地文件，并取消将该文件重新加入仓库的记录。")
                case .keepLocalOverIncoming:
                    treeOption(choice, title: "接收仓库新增内容并保留本地文件",
                               consequence: "仓库新增的内容放回此路径；同名的本地文件覆盖其上并显示为修改，仅本地存在的文件保持未纳管。不会在提交时删除仓库中的内容。")
                }
            }
        }
        .accessibilityIdentifier("conflict-tree")
    }

    private func treeOption(_ choice: TreeConflictChoice, title: String, consequence: String) -> some View {
        let selected = model.treeChoice == choice
        return VStack(alignment: .leading, spacing: DesignMetrics.small) {
            choiceButton(title, selected: selected) { model.chooseTree(choice) }
            Text(consequence).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignMetrics.medium)
        .background(theme.isNative ? theme.paneChrome : (theme.kind == .linear ? theme.surface2 : theme.canvas),
                    in: .rect(cornerRadius: theme.cardRadius))
        .overlay {
            if !theme.isNative {
                RoundedRectangle(cornerRadius: theme.cardRadius)
                    .strokeBorder(selected ? (theme.kind == .raycast ? theme.highlight : theme.accent) : theme.line,
                                  lineWidth: selected ? 1.5 : 1)
            }
        }
    }

    private func choiceButton(_ title: String, selected: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: selected ? "largecircle.fill.circle" : "circle")
        }
        .buttonStyle(.bordered)
        .accessibilityValue(selected ? "已选择" : "未选择")
    }
}
