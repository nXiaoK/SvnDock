import AppKit
import SwiftUI
import SvnDockFeatures
import UniformTypeIdentifiers

typealias CheckoutDirectoryPresenter = @MainActor (NSWindow, URL?, @escaping @MainActor (URL) -> Void) -> Void

struct WorkspaceSettingsView: View {
    enum Page: String, CaseIterable {
        case general, appearance, compare, commit, finder, svn, advanced

        var label: String {
            switch self {
            case .general: "通用"
            case .appearance: "外观"
            case .compare: "比较"
            case .commit: "提交"
            case .finder: "Finder"
            case .svn: "SVN"
            case .advanced: "高级"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .compare: "rectangle.split.2x1"
            case .commit: "arrow.up.document"
            case .finder: "folder"
            case .svn: "terminal"
            case .advanced: "slider.horizontal.3"
            }
        }
    }

    let model: AppModel
    let systemSettings: WorkspaceSystemSettings
    private let checkForSoftwareUpdates: (@MainActor () -> Void)?
    private let presentCheckoutDirectory: CheckoutDirectoryPresenter
    private let openDirectory: @MainActor (URL) -> Bool
    @State private var page: Page
    @State private var executablePath = ""
    @State private var choosingExecutable = false
    @State private var exporting = false
    @State private var confirmingClear = false
    @State private var clearing = false
    @State private var maintenanceStatus: String?

    init(model: AppModel, systemSettings: WorkspaceSystemSettings, initialPage: Page = .general,
         checkForSoftwareUpdates: (@MainActor () -> Void)? = nil,
         presentCheckoutDirectory: @escaping CheckoutDirectoryPresenter = CheckoutDirectoryButton.presentNativePanel,
         openDirectory: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.model = model
        self.systemSettings = systemSettings
        self.checkForSoftwareUpdates = checkForSoftwareUpdates
        self.presentCheckoutDirectory = presentCheckoutDirectory
        self.openDirectory = openDirectory
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        TabView(selection: $page) {
            ForEach(Page.allCases, id: \.self) { item in
                form(for: item)
                    .tabItem { Label(item.label, systemImage: item.symbol) }
                    .tag(item)
            }
        }
        .frame(width: DesignMetrics.settingsSize.width, height: DesignMetrics.settingsSize.height)
        .navigationTitle("设置")
        .onAppear { systemSettings.refresh() }
        .designTheme(model.workspacePreferences)
        .onChange(of: page, initial: true) { _, selected in
            if selected == .svn {
                executablePath = model.workspacePreferences.svn.executablePath
                model.detectSvn()
            }
        }
        .fileImporter(isPresented: $choosingExecutable, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                executablePath = url.path
                applyExecutablePath()
            }
        }
        .fileExporter(isPresented: $exporting, document: DiagnosticFile(records: model.activity.records),
                      contentType: .json, defaultFilename: "SvnDock-Diagnostics") { result in
            if case .failure = result { maintenanceStatus = "无法导出诊断" }
        }
        .confirmationDialog("清除缓存？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清除缓存", role: .destructive, action: clearCache)
            Button("取消", role: .cancel) {}
        } message: {
            Text("下次刷新时会重新读取状态并识别实际变更。")
        }
    }

    @ViewBuilder private func form(for item: Page) -> some View {
        switch item {
        case .general: general
        case .appearance: appearance
        case .compare: compare
        case .commit: commit
        case .finder: finder
        case .svn: svn
        case .advanced: advanced
        }
    }

    private var appearance: some View {
        Form {
            Section {
                Picker("主题", selection: setting(\.theme)) {
                    ForEach(InterfaceTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("interface-theme")
                Picker("外观", selection: setting(\.appearance)) {
                    ForEach(InterfaceAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("interface-appearance")
            } footer: {
                instruction("“系统”主题使用 macOS 的颜色；Linear、Raycast 和 Vercel 只更换底色和强调色，状态颜色保持不变。")
            }
        }
        .formStyle(.grouped)
    }

    private var general: some View {
        Form {
            Section("启动与后台") {
                Toggle("登录时启动", isOn: Binding(get: { systemSettings.requestsLogin }, set: systemSettings.setLoginEnabled))
                    .disabled(!systemSettings.canSetLogin)
                    .accessibilityIdentifier("login-at-start")
                if systemSettings.loginChangeFailed {
                    instruction("无法更改登录项。请检查系统设置中的登录项。")
                } else if systemSettings.login == .requiresApproval {
                    instruction("请在系统设置的登录项中允许 SvnDock。")
                } else if systemSettings.login == .unavailable {
                    instruction("系统目前无法读取此 App 的登录项。")
                }
                Toggle("关闭窗口后继续在后台运行", isOn: setting(\.runsInBackground))
                    .accessibilityIdentifier("keep-in-background")
                Toggle("显示菜单栏图标", isOn: setting(\.showsMenuBarIcon))
                    .accessibilityIdentifier("show-menu-bar-icon")
            }
            Section("刷新") {
                Toggle("文件变化后自动刷新", isOn: setting(\.refreshesAfterFileChanges))
                    .accessibilityIdentifier("file-event-refresh")
            }
            Section("更新") {
                Toggle("自动检查应用更新", isOn: setting(\.automaticallyChecksForUpdates))
                    .accessibilityIdentifier("automatic-software-updates")
                if let checkForSoftwareUpdates {
                    Button(SoftwareUpdateView.checkTitle, action: checkForSoftwareUpdates)
                        .accessibilityIdentifier("check-for-software-updates")
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }

    private var finder: some View {
        Form {
            Section("Finder 扩展") {
                LabeledContent("扩展状态", value: finderStatus)
                if systemSettings.finder == .disabled {
                    instruction(WorkspaceCopy.enableFinderExtension)
                }
                if systemSettings.finder != .missing {
                    Button("打开扩展设置") { systemSettings.openFinderSettings() }
                        .accessibilityIdentifier("show-finder-settings")
                }
            }
            Section("角标") {
                Toggle("为未修改的文件显示对勾", isOn: setting(\.badges.showsClean))
                    .accessibilityIdentifier("show-clean-badges")
                Toggle("仅换行符不同不算修改", isOn: setting(\.badges.ignoresLineEndings))
                    .accessibilityIdentifier("ignore-line-ending-badges")
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }

    private var compare: some View {
        Form {
            Section("显示与比对") {
                Picker("默认视图", selection: comparisonSetting(\.sideBySide)) {
                    Text("并排").tag(true)
                    Text("合并").tag(false)
                }
                Toggle("默认忽略换行符", isOn: comparisonSetting(\.ignoreLineEndings))
                Toggle("默认忽略空白", isOn: comparisonSetting(\.ignoreWhitespace))
                Picker("上下文行数", selection: comparisonSetting(\.context)) {
                    Text("3 行").tag(ComparisonOptions.Context.three)
                    Text("10 行").tag(ComparisonOptions.Context.ten)
                    Text("全部").tag(ComparisonOptions.Context.all)
                }
            }
            Section("代码显示") {
                Picker("字体", selection: comparisonSetting(\.codeFont)) {
                    Text("系统等宽").tag(ComparisonOptions.CodeFont.system)
                    Text("Menlo").tag(ComparisonOptions.CodeFont.menlo)
                    Text("Monaco").tag(ComparisonOptions.CodeFont.monaco)
                }
                Stepper("字号  \(model.comparisonOptions.fontSize) pt", value: comparisonSetting(\.fontSize), in: 10...18)
                Stepper("制表符宽度  \(model.comparisonOptions.tabWidth) 个空格",
                        value: comparisonSetting(\.tabWidth), in: 2...8)
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .accessibilityIdentifier("settings-compare")
    }

    private var commit: some View {
        Form {
            Section("提交默认值") {
                Toggle("默认保持仓库换行符", isOn: setting(\.commit.preservesRepositoryLineEndings))
                Stepper("最近说明保留  \(model.workspacePreferences.commit.recentMessageLimit) 条",
                        value: setting(\.commit.recentMessageLimit), in: 0...100)
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .accessibilityIdentifier("settings-commit")
    }

    private var svn: some View {
        let defaultDirectory = setting(\.defaultCheckoutDirectory)
        return Form {
            Section {
                LabeledContent("默认检出目录") {
                    HStack(spacing: DesignMetrics.small) {
                        let path = defaultDirectory.wrappedValue?.path ?? "未设置"
                        Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                        CheckoutDirectoryButton(directory: defaultDirectory, present: presentCheckoutDirectory).fixedSize()
                        Button("清除") { defaultDirectory.wrappedValue = nil }
                            .accessibilityLabel("清除默认检出目录")
                            .disabled(defaultDirectory.wrappedValue == nil)
                    }
                }
                .accessibilityIdentifier("settings-default-checkout-directory")
            }
            Section("SVN 可执行文件") {
                TextField("可执行文件路径", text: $executablePath, prompt: Text("自动检测"))
                    .onSubmit(applyExecutablePath)
                    .accessibilityIdentifier("settings-svn-path")
                HStack {
                    Button("选择文件…") { choosingExecutable = true }
                    Button("应用路径并检测", action: applyExecutablePath)
                        .disabled(model.svnToolStatus == .checking)
                }
                switch model.svnToolStatus {
                case .checking:
                    ProgressView().controlSize(.small).accessibilityLabel("正在检测 SVN")
                case .available(let path, let version):
                    LabeledContent("检测到的路径", value: path).textSelection(.enabled)
                    LabeledContent("检测到的版本", value: version)
                case .unavailable:
                    instruction("未找到支持的 SVN。请选择 SVN 1.10 或更高版本的可执行文件。")
                }
            }
            Section("网络") {
                Stepper("操作超时  \(model.workspacePreferences.svn.networkTimeoutSeconds) 秒",
                        value: svnTimeout, in: 5...300, step: 5)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings-svn")
    }

    private var advanced: some View {
        Form {
            Section("日志与诊断") {
                Button("打开日志文件夹") { openLogs() }
                Button("导出诊断…") {
                    maintenanceStatus = nil
                    exporting = true
                }
                instruction("诊断包含活动结果、耗时及 SVN 错误码。")
            }
            Section("缓存") {
                Button("清除缓存…") { confirmingClear = true }
                    .disabled(clearing)
                if let maintenanceStatus { instruction(maintenanceStatus) }
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings-advanced")
    }

    private var svnTimeout: Binding<Int> {
        Binding(get: { model.workspacePreferences.svn.networkTimeoutSeconds }, set: { value in
            var preferences = model.workspacePreferences.svn
            preferences.networkTimeoutSeconds = value
            model.setSvnPreferences(preferences)
        })
    }

    private func applyExecutablePath() {
        var preferences = model.workspacePreferences.svn
        preferences.executablePath = executablePath
        model.setSvnPreferences(preferences)
    }

    private func openLogs() {
        Task {
            do {
                maintenanceStatus = try openDirectory(await model.prepareLogsDirectory()) ? nil : "无法打开日志文件夹"
            } catch {
                maintenanceStatus = "无法打开日志文件夹"
            }
        }
    }

    private func clearCache() {
        clearing = true
        Task {
            defer { clearing = false }
            do {
                try await model.clearCaches()
                maintenanceStatus = "缓存已清除"
            } catch {
                maintenanceStatus = "无法清除缓存"
            }
        }
    }

    private var finderStatus: String {
        switch systemSettings.finder {
        case .missing: "此安装未内嵌扩展"
        case .disabled: "未启用"
        case .enabled: "已启用"
        }
    }

    private func setting<Value>(_ key: WritableKeyPath<WorkspacePreferences, Value>) -> Binding<Value> {
        Binding(get: { model.workspacePreferences[keyPath: key] }, set: { value in
            var preferences = model.workspacePreferences
            preferences[keyPath: key] = value
            model.setWorkspacePreferences(preferences)
        })
    }

    private func comparisonSetting<Value>(_ key: WritableKeyPath<ComparisonOptions, Value>) -> Binding<Value> {
        Binding(get: { model.comparisonOptions[keyPath: key] }, set: { value in
            var options = model.comparisonOptions
            options[keyPath: key] = value
            model.setComparisonOptions(options)
        })
    }

    private func instruction(_ text: String) -> some View {
        Text(text).font(DesignType.secondary).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CheckoutDirectoryButton: NSViewRepresentable {
    @Binding var directory: URL?
    let present: CheckoutDirectoryPresenter

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "选择文件夹…", target: context.coordinator,
                              action: #selector(Coordinator.chooseDirectory(_:)))
        button.bezelStyle = .rounded
        button.setAccessibilityIdentifier("choose-default-checkout-directory")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) { context.coordinator.control = self }

    func makeCoordinator() -> Coordinator { Coordinator(control: self) }

    static func presentNativePanel(in window: NSWindow, startingAt directory: URL?,
                                   onSelection: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        panel.prompt = "选择"
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { onSelection(url) }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var control: CheckoutDirectoryButton

        init(control: CheckoutDirectoryButton) { self.control = control }

        @objc func chooseDirectory(_ sender: NSButton) {
            guard let window = sender.window, window.attachedSheet == nil else { return }
            let directory = control.$directory
            control.present(window, directory.wrappedValue) { url in
                directory.wrappedValue = url.standardizedFileURL
            }
        }
    }
}

private extension InterfaceTheme {
    var title: String {
        switch self {
        case .native: "系统"
        case .linear: "Linear"
        case .raycast: "Raycast"
        case .vercel: "Vercel"
        }
    }
}

private extension InterfaceAppearance {
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}
