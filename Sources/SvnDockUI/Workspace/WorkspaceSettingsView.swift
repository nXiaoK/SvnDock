import SwiftUI
import SvnDockFeatures

struct WorkspaceSettingsView: View {
    enum Page { case general, finder }

    let model: AppModel
    let systemSettings: WorkspaceSystemSettings
    @State private var page: Page

    init(model: AppModel, systemSettings: WorkspaceSystemSettings, initialPage: Page = .general) {
        self.model = model
        self.systemSettings = systemSettings
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        TabView(selection: $page) {
            general
                .tabItem { Label("通用", systemImage: "gearshape") }
                .tag(Page.general)
            finder
                .tabItem { Label("Finder", systemImage: "folder") }
                .tag(Page.finder)
        }
        .frame(width: DesignMetrics.settingsSize.width, height: DesignMetrics.settingsSize.height)
        .navigationTitle("设置")
        .onAppear { systemSettings.refresh() }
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
                    instruction("请在系统设置的登录项中允许 SvnDock Preview。")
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
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }

    private var finder: some View {
        Form {
            Section("Finder 扩展") {
                LabeledContent("扩展状态", value: finderStatus)
                if systemSettings.finder == .disabled {
                    instruction("打开扩展设置，在 Finder 扩展列表中启用“SvnDock Preview”。")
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

    private var finderStatus: String {
        switch systemSettings.finder {
        case .missing: "此安装未内嵌扩展"
        case .disabled: "未启用"
        case .enabled: "已启用"
        }
    }

    private func setting(_ key: WritableKeyPath<WorkspacePreferences, Bool>) -> Binding<Bool> {
        Binding(get: { model.workspacePreferences[keyPath: key] }, set: { value in
            var preferences = model.workspacePreferences
            preferences[keyPath: key] = value
            model.setWorkspacePreferences(preferences)
        })
    }

    private func instruction(_ text: String) -> some View {
        Text(text).font(DesignType.secondary).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
